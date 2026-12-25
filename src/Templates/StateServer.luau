--!strict
--- Server half of the `state` runtime, spliced into a module only when its schema declares a state.
---
--- Each set keeps its records and per-key audiences; each client gets a mirror of what was last
--- sent to it. A flush walks the records against that mirror, emits only the differences and stops
--- at the per-client state budget, leaving the rest for the next flush.
return [[
--> STATES. Server-owned record sets replicated to the clients that may see them.
local StateRemote: RemoteEvent? = nil
local StateReady: {[Player]: boolean} = {}
local StateSets: {any} = {}
local StateNeedsFlush = false
local StateRate = %STATE_RATE%
local StateFloor = 1024
local StateBudgetAt = os.clock()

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

local function StateCreateSet(Index: number, Name: string, KeyOf: ((any) -> any)?, Diff: (any, any) -> number, WriteFull: (any) -> (), WriteDelta: (any, number) -> ()): any
    local Set = {
        Index = Index,
        Name = Name,
        KeyOf = KeyOf,
        Diff = Diff,
        WriteFull = WriteFull,
        WriteDelta = WriteDelta,
        Records = {},
        Audiences = {},
        Sent = {},
    }
    StateSets[Index] = Set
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
    StateNeedsFlush = true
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

local function StateFlushPlayer(Player: Player, Budget: number): boolean
    local Saved = Save()
    LoadScratch()
    local Total = 0
    local More = false

    local function PutId(Id: number)
        local Here = Allocate(4)
        buffer.writeu32(SendBuffer, Here, Id)
    end

    for _, Set in StateSets do
        local Known = Set.Sent[Player]
        if Known == nil then
            Known = {}
            Set.Sent[Player] = Known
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

        local function Rollback(Start: number, Instances: number)
            SendCursor = Start
            for Index = #SendInstances, Instances + 1, -1 do
                SendInstances[Index] = nil
            end
            More = true
        end

        for Id, Record in Set.Records do
            if More then
                break
            end
            local Old = Known[Id]
            local Visible = StateSee(Set, Player, Record)
            if Visible and Old == nil then
                local Start, Instances = SendCursor, #SendInstances
                Op(1)
                PutId(Id)
                Set.WriteFull(Record)
                local Bytes = SendCursor - Start
                if Total > 0 and Total + Bytes > Budget then
                    Rollback(Start, Instances)
                else
                    Total += Bytes
                    Known[Id] = StateCopy(Record)
                end
            elseif Visible then
                local Mask = Set.Diff(Old, Record)
                if Mask ~= 0 then
                    local Start, Instances = SendCursor, #SendInstances
                    Op(2)
                    PutId(Id)
                    local Where = Allocate(4)
                    buffer.writeu32(SendBuffer, Where, Mask)
                    Set.WriteDelta(Record, Mask)
                    local Bytes = SendCursor - Start
                    if Total > 0 and Total + Bytes > Budget then
                        Rollback(Start, Instances)
                    else
                        Total += Bytes
                        Known[Id] = StateCopy(Record)
                    end
                end
            elseif Old ~= nil then
                local Start, Instances = SendCursor, #SendInstances
                Op(3)
                PutId(Id)
                local Bytes = SendCursor - Start
                if Total > 0 and Total + Bytes > Budget then
                    Rollback(Start, Instances)
                else
                    Total += Bytes
                    Known[Id] = nil
                end
            end
        end

        local KnownIds = {}
        for Id in Known do
            table.insert(KnownIds, Id)
        end
        for _, Id in KnownIds do
            if More then
                break
            end
            if Set.Records[Id] == nil and Known[Id] ~= nil then
                local Start, Instances = SendCursor, #SendInstances
                Op(3)
                PutId(Id)
                local Bytes = SendCursor - Start
                if Total > 0 and Total + Bytes > Budget then
                    Rollback(Start, Instances)
                else
                    Total += Bytes
                    Known[Id] = nil
                end
            end
        end

        if Count == 0 then
            SendCursor = SectionStart
        else
            local EndAt = Allocate(1)
            buffer.writeu8(SendBuffer, EndAt, 0)
        end
        if More then
            break
        end
    end

    local Length = SendCursor
    if Length > 0 and StateRemote ~= nil then
        local Packet = buffer.create(Length)
        buffer.copy(Packet, 0, SendBuffer, 0, Length)
        StateRemote:FireClient(Player, Packet, SendInstances)
    end
    KeepScratch()
    Load(Saved)
    return More
end

local function StateFlush()
    if not StateNeedsFlush or StateRemote == nil then
        return
    end
    StateNeedsFlush = false

    local Now = os.clock()
    local Budget = math.max(math.floor(StateRate * (Now - StateBudgetAt)), StateFloor)
    StateBudgetAt = Now

    local More = false
    for Player in StateReady do
        if StateFlushPlayer(Player, Budget) then
            More = true
        end
    end
    if More then
        StateNeedsFlush = true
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
        if Payload == "ready" and StateReady[Player] == nil then
            StateReady[Player] = true
            StateNeedsFlush = true
        end
    end)
    Remote.Parent = ReplicatedStorage
    StateRemote = Remote
    StateBudgetAt = os.clock()
end

Players.PlayerRemoving:Connect(function(Player: Player)
    StateReady[Player] = nil
    for _, Set in StateSets do
        Set.Sent[Player] = nil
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
]]
