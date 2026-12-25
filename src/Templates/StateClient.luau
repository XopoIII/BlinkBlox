--!strict
--- Client half of the `state` runtime, spliced into a module only when its schema declares a state.
return [[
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
                    Set.Seqs[Id] = nil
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
                    Set.Seqs[Id] = nil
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

local function StateClientDecodeNewest(Packet: buffer, Refs: any)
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

    local Ok, Failure = pcall(function()
        while RecieveCursor < Length do
            local Set = StateClientSets[buffer.readu8(Packet, RecieveCursor)]
            RecieveCursor += 1
            if Set == nil then
                error("state lossy section named an unknown set")
            end
            local Op = buffer.readu8(Packet, RecieveCursor)
            RecieveCursor += 1
            if Op ~= 4 then
                error(`state lossy op {Op} is not known`)
            end
            local Id = buffer.readu32(Packet, RecieveCursor)
            local Mask = buffer.readu32(Packet, RecieveCursor + 4)
            local Seq = buffer.readu16(Packet, RecieveCursor + 8)
            RecieveCursor += 10
            local Record = Set.Records[Id]
            if Record ~= nil then
                local Seqs = Set.Seqs[Id]
                if Seqs == nil then
                    Seqs = {}
                    Set.Seqs[Id] = Seqs
                end
                local Last = Seqs[Mask]
                if Last == nil or ((Seq - Last) % 65536) < 32768 then
                    Seqs[Mask] = Seq
                    local Old = StateCopy(Record)
                    Set.ReadDelta(Record, Mask)
                    do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end
                    table.insert(Pending, { Set, Id, Record, Old })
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
        warn(`[BlinkBlox]: A state lossy packet could not be read: {Failure}`)
    else
        for _, Entry in Pending do
            StateClientFire(Entry[1], "Changed", Entry[2], Entry[3], Entry[4])
        end
    end
end

local function StateStart()
    local Remote = ReplicatedStorage:WaitForChild(BASE_EVENT_NAME .. "_STATE_REMOTE") :: RemoteEvent
    local Lossy = ReplicatedStorage:WaitForChild(BASE_EVENT_NAME .. "_STATE_LOSSY_REMOTE") :: UnreliableRemoteEvent
    Remote.OnClientEvent:Connect(function(Packet: any, Refs: any)
        if typeof(Packet) == "buffer" then
            %STATE_TRAFFIC_RECV_RELIABLE%
            StateClientDecode(Packet, Refs)
        end
    end)
    Lossy.OnClientEvent:Connect(function(Packet: any, Refs: any)
        if typeof(Packet) == "buffer" then
            %STATE_TRAFFIC_RECV_LOSSY%
            StateClientDecodeNewest(Packet, Refs)
        end
    end)
    Remote:FireServer("ready")
end
]]
