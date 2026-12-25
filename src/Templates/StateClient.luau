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
]]
