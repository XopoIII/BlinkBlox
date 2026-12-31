--!strict
--- Client half of the `state` runtime, spliced into a module only when its schema declares a state.
return [[
--> STATES. Client mirrors of the server-owned record sets.
local StateClientSets: {any} = {}
local StateHooks: any = {}
local StateDummy: any = {}
local StateIds: {number} = {}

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

local function StateClientCreate(Index: number, Name: string, ReadFull: () -> any, ReadColumns: (any, {number}, number, number, {any}?) -> ())
    local Set = {
        Index = Index,
        Name = Name,
        ReadFull = ReadFull,
        ReadColumns = ReadColumns,
        Records = {},
        Added = {},
        Changed = {},
        Removed = {},
        Seqs = {},
    }
    StateClientSets[Index] = Set
    return Set
end

local function StateClientGet(Set: any, Id: number): any
    return Set.Records[Id]
end

local function StateClientListen(Set: any, Kind: string, Fn: (any, any, any) -> ()): () -> ()
    if type(Fn) ~= "function" then
        error(`[BlinkBlox]: State "{Set.Name}" listener must be a function.`, 3)
    end
    local List = Set[Kind]
    table.insert(List, Fn)
    local Active = true
    return function()
        if not Active then
            return
        end
        Active = false
        for Index, Other in List do
            if Other == Fn then
                table.remove(List, Index)
                return
            end
        end
    end
end

local function StateClientFire(Set: any, Kind: string, A: any, B: any, C: any)
    for _, Fn in Set[Kind] do
        local Ok, Failure = pcall(Fn, A, B, C)
        if not Ok then
            warn(`[BlinkBlox]: A listener of state "{Set.Name}" errored: {Failure}`)
        end
    end
end

local function StateReadVarint(): number
    local Value = 0
    local Shift = 1
    --> Every value on the wire is a u32: ids, masks and counts. A sixth byte cannot name a
    --> legitimate value, so it is a malformed packet and not another shift.
    for _ = 1, 5 do
        local Byte = buffer.readu8(RecieveBuffer, RecieveCursor)
        RecieveCursor += 1
        Value += (Byte % 128) * Shift
        if Byte < 128 then
            if Value > 0xFFFFFFFF then
                error("state varint is malformed", 0)
            end
            return Value
        end
        Shift *= 128
    end
    error("state varint is malformed", 0)
end

--> Reads a compact sorted id list into `Ids` and returns its count. See StateWriteIds.
local function StateClientReadIds(Ids: {number}): number
    local Header = buffer.readu8(RecieveBuffer, RecieveCursor)
    RecieveCursor += 1
    local Count: number
    local Width: number
    if Header == 255 then
        Count = StateReadVarint()
        Width = buffer.readu8(RecieveBuffer, RecieveCursor)
        RecieveCursor += 1
    else
        Count = math.floor(Header / 4)
        Width = Header % 4
    end
    --> A dense list (`Width == 0`) spends no bytes per id, so the count is the only ceiling: a
    --> hostile count would otherwise make the loop below build an arbitrarily large table from a
    --> handful of bytes. No honest flush puts anything near this many records in one packet.
    if Count < 1 or Width > 32 or Count > 65535 then
        error("state id list is malformed", 0)
    end
    local First = StateReadVarint()
    Ids[1] = First
    if Width > 0 then
        local Steps = RecieveCursor
        local Bytes = math.floor(((Count - 1) * Width + 7) / 8)
        if Bytes > buffer.len(RecieveBuffer) - Steps then
            error("state id list is malformed", 0)
        end
        RecieveCursor += Bytes
        local Bit = 0
        for Place = 2, Count do
            local Value = 0
            for Shift = 0, Width - 1 do
                local At = Bit + Shift
                local Byte = buffer.readu8(RecieveBuffer, Steps + math.floor(At / 8))
                if bit32.btest(Byte, 2 ^ (At % 8)) then
                    Value += 2 ^ Shift
                end
            end
            Ids[Place] = Ids[Place - 1] + Value + 1
            Bit += Width
        end
    else
        for Place = 2, Count do
            Ids[Place] = Ids[Place - 1] + 1
        end
    end
    return Count
end

local function StateClientDecode()
    local Pending = {}

    local Sections = buffer.readu8(RecieveBuffer, RecieveCursor)
    RecieveCursor += 1
    for _ = 1, Sections do
        local Set = StateClientSets[buffer.readu8(RecieveBuffer, RecieveCursor)]
        RecieveCursor += 1
        if Set == nil then
            error("state section named an unknown set")
        end
        while true do
            local Op = buffer.readu8(RecieveBuffer, RecieveCursor)
            RecieveCursor += 1
            if Op == 0 then
                break
            elseif Op == 1 then
                local Id = buffer.readu32(RecieveBuffer, RecieveCursor)
                RecieveCursor += 4
                local Record = Set.ReadFull()
                do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end
                local Old = Set.Records[Id]
                Set.Records[Id] = Record
                Set.Seqs[Id] = nil
                if Old == nil then
                    table.insert(Pending, { Set, "Added", Id, Record, nil })
                elseif not StateEqual(Old, Record) then
                    table.insert(Pending, { Set, "Changed", Id, Record, Old })
                end
            elseif Op == 3 then
                local Id = buffer.readu32(RecieveBuffer, RecieveCursor)
                RecieveCursor += 4
                local Old = Set.Records[Id]
                Set.Records[Id] = nil
                Set.Seqs[Id] = nil
                if Old ~= nil then
                    table.insert(Pending, { Set, "Removed", Id, "removed", nil })
                end
            elseif Op == 4 or Op == 0x84 then
                local Count = StateClientReadIds(StateIds)
                local Mask = StateReadVarint()
                for Place = 1, Count do
                    local Id = StateIds[Place]
                    local Record = Set.Records[Id]
                    if Record == nil then
                        error("state update named a record this client does not hold")
                    end
                    table.insert(Pending, { Set, "Changed", Id, Record, StateCopy(Record) })
                end
                Set.ReadColumns(Set.Records, StateIds, Count, Mask, nil)
                do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end
                if Op == 0x84 then
                    break
                end
            else
                error(`state op {Op} is not known`)
            end
        end
    end

    for _, Entry in Pending do
        StateClientFire(Entry[1], Entry[2], Entry[3], Entry[4], Entry[5])
    end
end

local function StateClientDecodeNewest()
    local Set = StateClientSets[buffer.readu8(RecieveBuffer, RecieveCursor)]
    RecieveCursor += 1
    if Set == nil then
        error("state lossy section named an unknown set")
    end
    local Mask = StateReadVarint()
    local Seq = buffer.readu16(RecieveBuffer, RecieveCursor)
    RecieveCursor += 2
    local Ids: {number} = {}
    local Count = StateClientReadIds(Ids)
    local Old: {any} = {}
    for Place = 1, Count do
        local Id = Ids[Place]
        local Record = Set.Records[Id]
        if Record ~= nil then
            local Seqs: any = Set.Seqs[Id]
            local Last: any = if Seqs ~= nil then Seqs[Mask] else nil
            if Last == nil or ((Seq - Last) % 65536) < 32768 then
                if Seqs == nil then
                    Seqs = {}
                    Set.Seqs[Id] = Seqs
                end
                Seqs[Mask] = Seq
                Old[Place] = StateCopy(Record)
            end
        end
    end
    Set.ReadColumns(Set.Records, Ids, Count, Mask, Old)
    do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end
    for Place = 1, Count do
        local Previous = Old[Place]
        if Previous ~= nil then
            local Id = Ids[Place]
            StateClientFire(Set, "Changed", Id, Set.Records[Id], Previous)
        end
    end
end

local function StateStart()
    local Ready = buffer.create(1)
    buffer.writeu8(Ready, 0, %STATE_RELIABLE_INDEX%)
    Reliable:FireServer(Ready, {})
end
]]
