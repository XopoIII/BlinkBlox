--!strict
--- Server half of the `state` runtime, spliced into a module only when its schema declares a state.
---
--- Each set keeps its records and per-key audiences; each client gets a mirror of what was last
--- sent to it. A flush walks the records against that mirror, emits only the differences and stops
--- at the per-client state budget, leaving the rest for the next flush.
return [[
--> STATES. Server-owned record sets replicated to the clients that may see them.
--> State sections ride a reserved event index in the reliable batch; newest fields ride one in the
--> unreliable batch. See Generator/States.luau and Generator/Batches.luau.
local StateStarted = false
local StateReady: {[Player]: boolean} = {}
local StateReadyCount = 0
local StateSets: {any} = {}
local StateNeedsFlush = false
local StateRate = %STATE_RATE%
local StateFloor = 1024
local StateBudgetAt = os.clock()
local StateHasShared = false
local StateHasKeyed = false
local StateHasSharedNewest = false
local StateHasKeyedNewest = false

local function StateCopy(Value: any): any
    if type(Value) ~= "table" then
        if typeof(Value) == "buffer" then
            local Copy = buffer.create(buffer.len(Value))
            buffer.copy(Copy, 0, Value)
            return Copy
        end
        return Value
    end
    local Copy = {}
    for Key, Item in Value do
        Copy[Key] = StateCopy(Item)
    end
    return Copy
end

local function StateEqual(A: any, B: any): boolean
    if A == B then
        return true
    end
    if type(A) ~= "table" or type(B) ~= "table" then
        return false
    end
    for Key, Value in A do
        if not StateEqual(Value, B[Key]) then
            return false
        end
    end
    for Key in B do
        if A[Key] == nil then
            return false
        end
    end
    return true
end

local function StateValidate(Writer: any, Value: any)
    local Saved = Save()
    LoadScratch()
    local Ok: boolean, Failure: any = pcall(Writer, Value)
    Load(Saved)
    if not Ok then
        error(Failure, 4)
    end
end

--> A length as a varint: seven bits a byte, the top bit saying another byte follows.
local function StateWriteVarint(Value: number)
    while Value >= 128 do
        local At = Allocate(1)
        buffer.writeu8(SendBuffer, At, Value % 128 + 128)
        Value = math.floor(Value / 128)
    end
    local At = Allocate(1)
    buffer.writeu8(SendBuffer, At, Value)
end

--> A sorted id list: consecutive ids take a header, the first id and nothing per step; any other
--> gap is bit-packed at the width that holds the largest delta minus one. The common short dense
--> list fits one header byte (count * 4 + width) and escapes to a count varint and a width byte
--> past 31 records or a three-bit width.
local function StateWriteIds(Ids: {number}, Count: number)
    local Top = 1
    for Index = 2, Count do
        local Delta = Ids[Index] - Ids[Index - 1]
        if Delta > Top then
            Top = Delta
        end
    end
    local Width = 0
    local Bits = Top - 1
    while Bits > 0 do
        Width += 1
        Bits = bit32.rshift(Bits, 1)
    end
    if Count <= 31 and Width <= 3 then
        local At = Allocate(1)
        buffer.writeu8(SendBuffer, At, Count * 4 + Width)
    else
        local At = Allocate(1)
        buffer.writeu8(SendBuffer, At, 255)
        StateWriteVarint(Count)
        At = Allocate(1)
        buffer.writeu8(SendBuffer, At, Width)
    end
    StateWriteVarint(Ids[1])
    if Width > 0 then
        local Steps = Count - 1
        local Bytes = math.floor((Steps * Width + 7) / 8)
        local Base = Allocate(Bytes)
        for Offset = 0, Bytes - 1 do
            buffer.writeu8(SendBuffer, Base + Offset, 0)
        end
        local Bit = 0
        for Index = 2, Count do
            local Value = Ids[Index] - Ids[Index - 1] - 1
            for Shift = 0, Width - 1 do
                if bit32.btest(Value, 2 ^ Shift) then
                    local At = Base + math.floor(Bit / 8)
                    buffer.writeu8(SendBuffer, At, buffer.readu8(SendBuffer, At) + 2 ^ (Bit % 8))
                end
                Bit += 1
            end
        end
    end
end

local function StateCreateSet(Index: number, Name: string, KeyOf: ((any) -> any)?, Diff: (any, any) -> number, WriteFull: (any) -> (), WriteColumns: (any, {number}, number, number) -> (), Newest: {any}?, NewestMask: number?, SameField: any): any
    local Mask = NewestMask or 0
    local Shared = KeyOf == nil
    local Set = {
        Index = Index,
        Name = Name,
        KeyOf = KeyOf,
        Diff = Diff,
        WriteFull = WriteFull,
        WriteColumns = WriteColumns,
        Shared = Shared,
        Records = {},
        Audiences = {},
        Sent = {},
        SharedSent = nil,
        Newest = Newest or {},
        NewestMask = Mask,
        ReliableMask = bit32.bxor(Mask, 0xFFFFFFFF),
        SameField = SameField,
        NewestSent = {},
        SharedNewestSent = nil,
        NewestSeq = {},
    }
    StateSets[Index] = Set
    if Shared then
        StateHasShared = true
    else
        StateHasKeyed = true
    end
    if #Set.Newest > 0 then
        if Shared then
            StateHasSharedNewest = true
        else
            StateHasKeyedNewest = true
        end
    end
    return Set
end

local function StateCheckId(Set: any, Id: any)
    if type(Id) ~= "number" or Id % 1 ~= 0 or Id < 0 or Id > 4294967295 then
        error(`[BlinkBlox]: State "{Set.Name}" ids are whole numbers from 0 to 4294967295.`, 3)
    end
end

local function StateAdd(Set: any, Id: number, Value: any)
    StateCheckId(Set, Id)
    if Set.Records[Id] ~= nil then
        error(`[BlinkBlox]: State "{Set.Name}" already holds record {Id}.`, 3)
    end
    StateValidate(Set.WriteFull, Value)
    Set.Records[Id] = Value
    StateNeedsFlush = true
end

local function StateUpdate(Set: any, Id: number, Value: any)
    StateCheckId(Set, Id)
    if Set.Records[Id] == nil then
        error(`[BlinkBlox]: State "{Set.Name}" has no record {Id} to update.`, 3)
    end
    StateValidate(Set.WriteFull, Value)
    Set.Records[Id] = Value
    StateNeedsFlush = true
end

local function StateRemove(Set: any, Id: number)
    StateCheckId(Set, Id)
    if Set.Records[Id] == nil then
        error(`[BlinkBlox]: State "{Set.Name}" has no record {Id} to remove.`, 3)
    end
    Set.Records[Id] = nil
    StateNeedsFlush = true
end

local function StateClear(Set: any)
    table.clear(Set.Records)
    StateNeedsFlush = true
end

local function StateAudience(Set: any, Key: any, To: any)
    local KeyOf = Set.KeyOf
    if KeyOf == nil then
        error(`[BlinkBlox]: State "${Set.Name}" has no KeyBy, so Audience does not apply.`, 3)
    end
    if To == nil then
        Set.Audiences[Key] = nil
    elseif To == "all" then
        Set.Audiences[Key] = "all"
    else
        local Audience = {}
        if typeof(To) == "Instance" then
            Audience[To] = true
        elseif type(To) == "table" then
            for First, Second in To do
                if type(First) == "number" then
                    if Second ~= nil then
                        Audience[Second] = true
                    end
                elseif type(First) == "userdata" and Second then
                    Audience[First] = true
                end
            end
        end
        Set.Audiences[Key] = Audience
    end
    StateNeedsFlush = true
end

local function StateGet(Set: any, Id: number): any
    return Set.Records[Id]
end

local function StateSee(Set: any, Player: Player?, Record: any): boolean
    local KeyOf = Set.KeyOf
    if KeyOf == nil then
        return true
    end
    local Audience = Set.Audiences[(KeyOf :: any)(Record)]
    if Audience == "all" then
        return true
    end
    return Audience ~= nil and Audience[Player] == true
end

--> An unkeyed set is identical for every client, so it keeps one shared mirror and resets it when
--> a new client becomes ready -- the next flush rebroadcasts the backlog to everyone in one packet.
local function StateReadyPlayer(Player: Player)
    if StateReady[Player] == nil then
        StateReady[Player] = true
        StateReadyCount += 1
        if StateHasShared then
            for _, Set in StateSets do
                if Set.Shared then
                    Set.SharedSent = nil
                    Set.SharedNewestSent = nil
                end
            end
        end
        StateNeedsFlush = true
    end
end

--> Server reliable broadcast run framing: consecutive FireAll events of one index share the 3-byte
--> 255/index/count header instead of a byte of index each, unless a player has diverged -- their
--> batch already copied the run's earlier bytes, so later broadcasts stay raw for that frame.
local SharedRunIndex = -1
local SharedRunCount = 0
local SharedRunHead = 0
local SharedRunTail = 0
local SharedRunFirst = 0
local SharedRunSecond = 0
local SharedRunThird = 0

local function FrameShared(Start: number, Index: number)
    if Index ~= SharedRunIndex or Start ~= SharedRunTail or SharedRunCount == 256 then
        SharedRunIndex = Index
        SharedRunCount = 1
        SharedRunHead = Start
        SharedRunFirst = Start
        SharedRunSecond = 0
        SharedRunThird = 0
    elseif SharedRunCount < 3 then
        if SharedRunCount == 1 then
            SharedRunSecond = Start
        else
            SharedRunThird = Start
        end
        SharedRunCount += 1
    elseif SharedRunCount == 3 then
        local End = SendCursor
        local First = SharedRunSecond - SharedRunFirst - 1
        local Second = SharedRunThird - SharedRunSecond - 1
        local Third = Start - SharedRunThird - 1
        local Fourth = End - Start - 1
        buffer.copy(SendBuffer, SharedRunHead + 3 + First + Second + Third, SendBuffer, Start + 1, Fourth)
        buffer.copy(SendBuffer, SharedRunHead + 3 + First, SendBuffer, SharedRunSecond + 1, Second)
        buffer.copy(SendBuffer, SharedRunHead + 3, SendBuffer, SharedRunHead + 1, First)
        buffer.writeu8(SendBuffer, SharedRunHead, 255)
        buffer.writeu8(SendBuffer, SharedRunHead + 1, Index)
        buffer.writeu8(SendBuffer, SharedRunHead + 2, 3)
        SendCursor = SharedRunHead + 3 + First + Second + Third + Fourth
        SharedRunCount = 4
    else
        local End = SendCursor
        local Body = End - Start - 1
        if Body == 1 then
            buffer.writeu8(SendBuffer, SharedRunTail, buffer.readu8(SendBuffer, Start + 1))
        elseif Body == 2 then
            buffer.writeu16(SendBuffer, SharedRunTail, buffer.readu16(SendBuffer, Start + 1))
        elseif Body == 4 then
            buffer.writeu32(SendBuffer, SharedRunTail, buffer.readu32(SendBuffer, Start + 1))
        else
            buffer.copy(SendBuffer, SharedRunTail, SendBuffer, Start + 1, Body)
        end
        buffer.writeu8(SendBuffer, SharedRunHead + 2, SharedRunCount)
        SendCursor = SharedRunTail + Body
        SharedRunCount += 1
    end
    SharedRunTail = SendCursor
end
]]
