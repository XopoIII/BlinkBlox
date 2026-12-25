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
                else
                    table.insert(Pending, { Set, "Changed", Id, Record, Old })
                end
            elseif Op == 2 then
                local Id = buffer.readu32(RecieveBuffer, RecieveCursor)
                RecieveCursor += 4
                local Mask = buffer.readu32(RecieveBuffer, RecieveCursor)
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
                local Id = buffer.readu32(RecieveBuffer, RecieveCursor)
                RecieveCursor += 4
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
    local Op = buffer.readu8(RecieveBuffer, RecieveCursor)
    RecieveCursor += 1
    if Op ~= 4 then
        error(`state lossy op {Op} is not known`)
    end
    local Id = buffer.readu32(RecieveBuffer, RecieveCursor)
    local Mask = buffer.readu32(RecieveBuffer, RecieveCursor + 4)
    local Seq = buffer.readu16(RecieveBuffer, RecieveCursor + 8)
    RecieveCursor += 10
    local Record = Set.Records[Id]
    local Apply = false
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
            StateClientFire(Set, "Changed", Id, Record, Old)
            Apply = true
        end
    end
    if not Apply then
        Set.ReadDelta({}, Mask)
        do local ResetMissing: any = StateHooks.ResetMissing; if ResetMissing ~= nil then (ResetMissing :: () -> ())() end end
    end
end

local function StateStart()
    local Ready = buffer.create(1)
    buffer.writeu8(Ready, 0, %STATE_RELIABLE_INDEX%)
    Reliable:FireServer(Ready, {})
end
]]
