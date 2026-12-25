--!strict
--- The `state` runtime, spliced into a module only when its schema declares a state.
---
--- The server owns each set's records and audiences. A state remote carries the server's changes
--- and the client's one-time ready notice. The wire format is a sequence of sections, one per set:
--- set id, then ops (1 add, 2 update, 3 remove), then 0. A section is only written when it has at
--- least one op.
return {
	Server = [[
--> STATES. Server-owned record sets replicated to the clients that may see them.
local StateRemote: RemoteEvent? = nil
local StateReady: {[Player]: boolean} = {}
local StateSets: {any} = {}
local StateNeedsFlush = false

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

local function StateCreateSet(Index: number, Name: string, KeyOf: ((any) -> any)?, Diff: (any, any) -> number, WriteFull: (any) -> (), WriteDelta: (any, number) -> ()): any
    local Set = {
        Index = Index,
        Name = Name,
        KeyOf = KeyOf,
        Diff = Diff,
        WriteFull = WriteFull,
        WriteDelta = WriteDelta,
        Records = {},
        Added = {},
        Changed = {},
        Removed = {},
        Dirty = {},
        Audiences = {},
        Known = {},
        Count = 0,
    }
    StateSets[Index] = Set
    return Set
end

local function StateMark(Set: any, Id: number)
    Set.Dirty[Id] = true
    StateNeedsFlush = true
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
    Set.Added[Id] = true
    Set.Changed[Id] = nil
    StateMark(Set, Id)
end

local function StateUpdate(Set: any, Id: number, Value: any)
    StateCheckId(Set, Id)
    local Old = Set.Records[Id]
    if Old == nil then
        error(`[BlinkBlox]: State "{Set.Name}" has no record {Id} to update.`, 3)
    end
    StateValidate(Set.WriteFull, Value)
    local Mask = Set.Diff(Old, Value)
    if Mask == 0 then
        return
    end
    Set.Records[Id] = Value
    if not Set.Added[Id] then
        Set.Changed[Id] = bit32.bor(Set.Changed[Id] or 0, Mask)
    end
    StateMark(Set, Id)
end

local function StateRemove(Set: any, Id: number)
    StateCheckId(Set, Id)
    if Set.Records[Id] == nil then
        error(`[BlinkBlox]: State "{Set.Name}" has no record {Id} to remove.`, 3)
    end
    Set.Records[Id] = nil
    if Set.Added[Id] and not Set.Removed[Id] then
        Set.Added[Id] = nil
        Set.Changed[Id] = nil
        Set.Dirty[Id] = nil
        return
    end
    Set.Added[Id] = nil
    Set.Changed[Id] = nil
    Set.Removed[Id] = true
    StateMark(Set, Id)
end

local function StateClear(Set: any)
    for Id in Set.Records do
        Set.Records[Id] = nil
        Set.Added[Id] = nil
        Set.Changed[Id] = nil
        Set.Removed[Id] = true
        StateMark(Set, Id)
    end
end

local function StateAudience(Set: any, Key: any, To: any)
    local KeyOf = Set.KeyOf
    if KeyOf == nil then
        error(`[BlinkBlox]: State "${Set.Name}" has no KeyBy, so Audience does not apply.`, 3)
    end
    if To == nil then
        Set.Audiences[Key] = nil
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
                elseif Second then
                    Audience[First] = true
                end
            end
        end
        Set.Audiences[Key] = Audience
    end
    for Id, Record in Set.Records do
        if (KeyOf :: any)(Record) == Key then
            StateMark(Set, Id)
        end
    end
end

local function StateGet(Set: any, Id: number): any
    return Set.Records[Id]
end

local function StateSee(Set: any, Player: Player, Record: any): boolean
    local KeyOf = Set.KeyOf
    if KeyOf == nil then
        return true
    end
    local Audience = Set.Audiences[(KeyOf :: any)(Record)]
    return Audience ~= nil and Audience[Player] == true
end

local function StateFlushPlayer(Player: Player)
    local Saved = Save()
    LoadScratch()
    local Total = 0

    for _, Set in StateSets do
        local KnownSet = Set.Known[Player]
        local New = KnownSet == nil
        if New then
            KnownSet = {}
            Set.Known[Player] = KnownSet
        end

        local SectionStart = SendCursor
        local At = Allocate(1)
        buffer.writeu8(SendBuffer, At, Set.Index)
        local Count = 0

        local function Op(Kind: number)
            local Here = Allocate(1)
            buffer.writeu8(SendBuffer, Here, Kind)
            Count += 1
        end

        local function PutId(Id: number)
            local Here = Allocate(4)
            buffer.writeu32(SendBuffer, Here, Id)
        end

        if New then
            for Id, Record in Set.Records do
                if StateSee(Set, Player, Record) then
                    Op(1)
                    PutId(Id)
                    Set.WriteFull(Record)
                    KnownSet[Id] = true
                end
            end
        else
            for Id in Set.Dirty do
                local Record = Set.Records[Id]
                local Known = KnownSet[Id] == true
                if Set.Removed[Id] then
                    if Known then
                        Op(3)
                        PutId(Id)
                        KnownSet[Id] = nil
                        Known = false
                    end
                end
                if Set.Added[Id] then
                    if Record ~= nil and StateSee(Set, Player, Record) then
                        Op(1)
                        PutId(Id)
                        Set.WriteFull(Record)
                        KnownSet[Id] = true
                    end
                elseif not Set.Removed[Id] and Record ~= nil then
                    if StateSee(Set, Player, Record) then
                        if Known then
                            local Mask = Set.Changed[Id] or 0
                            if Mask ~= 0 then
                                Op(2)
                                PutId(Id)
                                local Where = Allocate(4)
                                buffer.writeu32(SendBuffer, Where, Mask)
                                Set.WriteDelta(Record, Mask)
                            end
                        else
                            Op(1)
                            PutId(Id)
                            Set.WriteFull(Record)
                            KnownSet[Id] = true
                        end
                    elseif Known then
                        Op(3)
                        PutId(Id)
                        KnownSet[Id] = nil
                    end
                end
            end
        end

        if Count == 0 then
            SendCursor = SectionStart
        else
            local EndAt = Allocate(1)
            buffer.writeu8(SendBuffer, EndAt, 0)
            Total = SendCursor
        end
    end

    if Total > 0 and StateRemote ~= nil then
        local Packet = buffer.create(Total)
        buffer.copy(Packet, 0, SendBuffer, 0, Total)
        StateRemote:FireClient(Player, Packet, SendInstances)
    end
    KeepScratch()
    Load(Saved)
end

local function StateFlush()
    if not StateNeedsFlush or StateRemote == nil then
        return
    end
    StateNeedsFlush = false

    for Player in StateReady do
        StateFlushPlayer(Player)
    end

    for _, Set in StateSets do
        table.clear(Set.Added)
        table.clear(Set.Changed)
        table.clear(Set.Removed)
        table.clear(Set.Dirty)
    end
end

local function StateStart()
    if StateRemote ~= nil then
        return
    end
    local Remote = Instance.new("RemoteEvent")
    Remote.Name = BASE_EVENT_NAME .. "_STATE_REMOTE"
    Remote.Archivable = false
    Remote.OnServerEvent:Connect(function(Player: Player, Payload: any)
        if Payload == "ready" then
            StateReady[Player] = true
            StateNeedsFlush = true
        end
    end)
    Remote.Parent = ReplicatedStorage
    StateRemote = Remote
end

Players.PlayerRemoving:Connect(function(Player: Player)
    StateReady[Player] = nil
    for _, Set in StateSets do
        Set.Known[Player] = nil
        for _, Audience in Set.Audiences do
            Audience[Player] = nil
        end
    end
end)

local StateStepBefore = StepReplication
StepReplication = function()
    StateFlush()
    StateStepBefore()
end
]],

	Client = [[
--> STATES. Client mirrors of the server-owned record sets.
local StateClientSets: {any} = {}
local StateHooks: any = {}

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

local function StateClientCreate(Index: number, Name: string, ReadFull: () -> any, ReadDelta: (any, number) -> ())
    local Set = {
        Index = Index,
        Name = Name,
        ReadFull = ReadFull,
        ReadDelta = ReadDelta,
        Records = {},
        Added = {},
        Changed = {},
        Removed = {},
    }
    StateClientSets[Index] = Set
    return Set
end

local function StateClientGet(Set: any, Id: number): any
    return Set.Records[Id]
end

local function StateClientListen(Set: any, Kind: string, Fn: (any, any, any) -> ()): () -> ()
    if type(Fn) ~= "function" then
        error(`[BlinkBlox]: State "${Set.Name}" listener must be a function.`, 3)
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

local function StateClientDecode(Packet: buffer, Refs: any)
    local PreviousBuffer = RecieveBuffer
    local PreviousCursor = RecieveCursor
    local PreviousInstances = RecieveInstances
    local PreviousInstanceCursor = RecieveInstanceCursor

    RecieveBuffer = Packet
    RecieveCursor = 0
    RecieveInstances = if type(Refs) == "table" then Refs else {}
    RecieveInstanceCursor = 0

    local Pending = {}
    local Length = buffer.len(Packet)
    local Decoded = true

    local function ReadByte(): number
        local Value = buffer.readu8(Packet, RecieveCursor)
        RecieveCursor += 1
        return Value
    end

    local function ReadId(): number
        local Value = buffer.readu32(Packet, RecieveCursor)
        RecieveCursor += 4
        return Value
    end

    local Ok, Failure = pcall(function()
        while RecieveCursor < Length do
            local Set = StateClientSets[ReadByte()]
            if Set == nil then
                error("state section named an unknown set")
            end
            while true do
                local Op = ReadByte()
                if Op == 0 then
                    break
                elseif Op == 1 then
                    local Id = ReadId()
                    local Record = Set.ReadFull()
                    do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end
                    local Old = Set.Records[Id]
                    Set.Records[Id] = Record
                    if Old == nil then
                        table.insert(Pending, { Set, "Added", Id, Record, nil })
                    else
                        table.insert(Pending, { Set, "Changed", Id, Record, Old })
                    end
                elseif Op == 2 then
                    local Id = ReadId()
                    local Mask = buffer.readu32(Packet, RecieveCursor)
                    RecieveCursor += 4
                    local Record = Set.Records[Id]
                    if Record == nil then
                        error("state update named a record this client does not hold")
                    end
                    local Old = StateCopy(Record)
                    Set.ReadDelta(Record, Mask)
                    do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end
                    table.insert(Pending, { Set, "Changed", Id, Record, Old })
                elseif Op == 3 then
                    local Id = ReadId()
                    local Old = Set.Records[Id]
                    Set.Records[Id] = nil
                    if Old ~= nil then
                        table.insert(Pending, { Set, "Removed", Id, "removed", nil })
                    end
                else
                    error(`state op {Op} is not known`)
                end
            end
        end
    end)

    RecieveBuffer = PreviousBuffer
    RecieveCursor = PreviousCursor
    RecieveInstances = PreviousInstances
    RecieveInstanceCursor = PreviousInstanceCursor
    do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end

    if not Ok then
        Decoded = false
        warn(`[BlinkBlox]: A state packet could not be read: {Failure}`)
    end
    if Decoded then
        for _, Entry in Pending do
            StateClientFire(Entry[1], Entry[2], Entry[3], Entry[4], Entry[5])
        end
    end
end

local function StateStart()
    local Remote = ReplicatedStorage:WaitForChild(BASE_EVENT_NAME .. "_STATE_REMOTE") :: RemoteEvent
    Remote.OnClientEvent:Connect(function(Packet: any, Refs: any)
        if typeof(Packet) == "buffer" then
            StateClientDecode(Packet, Refs)
        end
    end)
    Remote:FireServer("ready")
end
]],
}
