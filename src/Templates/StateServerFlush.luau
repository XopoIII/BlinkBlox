--!strict
--- The flush half of the server `state` runtime: reliable sections (shared for unkeyed sets, one
--- per player for keyed ones), newest fields in the shared or per-player unreliable batch, and the
--- StepReplication wrapper that runs them before the batches go out.
return [[

local function StateAllPlayersReady(): boolean
    for _, Each in Players:GetPlayers() do
        if StateReady[Each] == nil then
            return false
        end
    end
    return true
end

local function StateAppendPlayer(Target: Player, Buffer: buffer, Size: number, List: {Instance}, Instances: number)
    LoadPlayer(Target)
    local Position = Allocate(Size)
    buffer.copy(SendBuffer, Position, Buffer, 0, Size)
    if Instances > 0 then
        table.move(List, 1, Instances, #SendInstances + 1, SendInstances)
    end
    SavePlayerBuffer(Target, false)
end

local function StateFlushSets(Player: Player?, Budget: number, Shared: boolean, InitialTotal: number): (boolean, number)
    local Saved = Save()
    LoadScratch()
    local IndexAt = Allocate(1)
    buffer.writeu8(SendBuffer, IndexAt, %STATE_RELIABLE_INDEX%)
    local CountAt = Allocate(1)
    buffer.writeu8(SendBuffer, CountAt, 0)
    local Sections = 0
    local Total = InitialTotal
    local More = false

    for _, Set in StateSets do
        if More then
            break
        end
        if Set.Shared ~= Shared then
            continue
        end

        local Known: {[number]: any}
        if Shared then
            Known = Set.SharedSent
            if Known == nil then
                Known = {}
                Set.SharedSent = Known
            end
        else
            Known = Set.Sent[Player]
            if Known == nil then
                Known = {}
                Set.Sent[Player] = Known
            end
        end

        local SectionStart = SendCursor
        local At = Allocate(1)
        buffer.writeu8(SendBuffer, At, Set.Index)
        local Ops = 0
        local OnlyBulk = false
        local Updated: {number} = {}
        local Union = 0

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
                At = Allocate(1)
                buffer.writeu8(SendBuffer, At, 1)
                local IdAt = Allocate(4)
                buffer.writeu32(SendBuffer, IdAt, Id)
                Set.WriteFull(Record)
                local Bytes = SendCursor - Start
                if Total > 0 and Total + Bytes > Budget then
                    Rollback(Start, Instances)
                else
                    Total += Bytes
                    Ops += 1
                    Known[Id] = StateCopy(Record)
                end
            elseif Visible then
                local Mask = bit32.band(Set.Diff(Old, Record), Set.ReliableMask)
                if Mask ~= 0 then
                    Updated[#Updated + 1] = Id
                    Union = bit32.bor(Union, Mask)
                end
            elseif Old ~= nil then
                local Start, Instances = SendCursor, #SendInstances
                At = Allocate(1)
                buffer.writeu8(SendBuffer, At, 3)
                local IdAt = Allocate(4)
                buffer.writeu32(SendBuffer, IdAt, Id)
                local Bytes = SendCursor - Start
                if Total > 0 and Total + Bytes > Budget then
                    Rollback(Start, Instances)
                else
                    Total += Bytes
                    Ops += 1
                    Known[Id] = nil
                end
            end
        end

        if not More then
            local Removed: {number} = {}
            for Id in Known do
                if Set.Records[Id] == nil then
                    Removed[#Removed + 1] = Id
                end
            end
            for _, Id in Removed do
                if More then
                    break
                end
                local Start, Instances = SendCursor, #SendInstances
                At = Allocate(1)
                buffer.writeu8(SendBuffer, At, 3)
                local IdAt = Allocate(4)
                buffer.writeu32(SendBuffer, IdAt, Id)
                local Bytes = SendCursor - Start
                if Total > 0 and Total + Bytes > Budget then
                    Rollback(Start, Instances)
                else
                    Total += Bytes
                    Ops += 1
                    Known[Id] = nil
                end
            end
        end

        if not More and #Updated > 0 then
            table.sort(Updated)
            local TotalUpdated = #Updated
            local Count = TotalUpdated
            local BulkStart, BulkInstances = SendCursor, #SendInstances
            local Failed = false
            while true do
                SendCursor = BulkStart
                for Index = #SendInstances, BulkInstances + 1, -1 do
                    SendInstances[Index] = nil
                end
                local OpAt = Allocate(1)
                buffer.writeu8(SendBuffer, OpAt, 4)
                StateWriteIds(Updated, Count)
                StateWriteVarint(Union)
                Set.WriteColumns(Set.Records, Updated, Count, Union)
                local Bytes = SendCursor - BulkStart
                local Limit = Budget - Total
                if Bytes > Limit then
                    if Total == 0 and Count == 1 then
                        break
                    end
                    if Count == 1 then
                        Failed = true
                        break
                    end
                    local Target = if Limit > 0 then math.floor(Count * Limit / Bytes) else 0
                    if Target < 1 then
                        Target = 1
                    end
                    if Target >= Count then
                        Target = Count - 1
                    end
                    Count = Target
                else
                    break
                end
            end
            if Failed then
                SendCursor = BulkStart
                for Index = #SendInstances, BulkInstances + 1, -1 do
                    SendInstances[Index] = nil
                end
                More = true
            else
                Total += SendCursor - BulkStart
                Ops += 1
                for Place = 1, Count do
                    local Id = Updated[Place]
                    Known[Id] = StateCopy(Set.Records[Id])
                end
                if Count < TotalUpdated then
                    More = true
                end
                if Ops == 1 then
                    OnlyBulk = true
                    buffer.writeu8(SendBuffer, BulkStart, 0x84)
                end
            end
        end

        if Ops == 0 then
            SendCursor = SectionStart
        else
            if not OnlyBulk then
                At = Allocate(1)
                buffer.writeu8(SendBuffer, At, 0)
            end
            Sections += 1
        end
        if More then
            break
        end
    end

    if Sections > 0 then
        buffer.writeu8(SendBuffer, CountAt, Sections)
    end
    local Size = SendCursor
    local Buffer = SendBuffer
    local List = SendInstances
    local Instances = #List
    KeepScratch()
    if Sections > 0 then
        if Shared then
            if StateAllPlayersReady() then
                RollbackShared()
                local Before = SharedCursor
                local BeforeInstances = #SharedInstances
                local InUse = Before + Size
                if InUse > SharedSize then
                    local Grown = SharedSize
                    while InUse > Grown do
                        Grown *= 1.5
                    end
                    local Resized = buffer.create(Grown)
                    buffer.copy(Resized, 0, SharedBuffer, 0, Before)
                    SharedBuffer = Resized
                    SharedSize = Grown
                end
                buffer.copy(SharedBuffer, Before, Buffer, 0, Size)
                SharedCursor = InUse
                if Instances > 0 then
                    table.move(List, 1, Instances, #SharedInstances + 1, SharedInstances)
                end
                if AnyDiverged then
                    CommitDiverged(Before, BeforeInstances, Size)
                end
            else
                for Target in StateReady do
                    if Target:IsDescendantOf(Players) then
                        StateAppendPlayer(Target, Buffer, Size, List, Instances)
                    end
                end
            end
        else
            StateAppendPlayer(Player :: Player, Buffer, Size, List, Instances)
        end
    end
    Load(Saved)
    return More, Total
end

local function StateFlush()
    if not StateNeedsFlush or not StateStarted then
        return
    end
    StateNeedsFlush = false

    local Now = os.clock()
    local Budget = math.max(math.floor(StateRate * (Now - StateBudgetAt)), StateFloor)
    StateBudgetAt = Now

    local More = false
    local SharedBytes = 0
    if StateReadyCount > 0 then
        if StateHasShared then
            local SharedMore, Used = StateFlushSets(nil, Budget, true, 0)
            if SharedMore then
                More = true
            end
            SharedBytes = Used
        end
        if StateHasKeyed then
            for Player in StateReady do
                if not Player:IsDescendantOf(Players) then
                    continue
                end
                if StateFlushSets(Player, Budget, false, SharedBytes) then
                    More = true
                end
            end
        end
    end
    if More then
        StateNeedsFlush = true
    end
end

local StateAppendUnreliable = %STATE_APPEND_UNRELIABLE%

local function StateNewestSeq(Set: any, Mask: number): number
    local Seq = (Set.NewestSeq[Mask] or 0) + 1
    if Seq >= 65536 then
        Seq = 0
    end
    Set.NewestSeq[Mask] = Seq
    return Seq
end

local function StateSendNewest(Set: any, Mask: number, Ids: {number}, Now: number, Sent: any, Player: Player?)
    local Total = #Ids
    local Offset = 1
    while Offset <= Total do
        local Count = Total - Offset + 1
        while true do
            local Chunk: {number} = {}
            for Place = 1, Count do
                Chunk[Place] = Ids[Offset + Place - 1]
            end
            local Saved = Save()
            LoadScratch()
            local At = Allocate(1)
            buffer.writeu8(SendBuffer, At, %STATE_UNRELIABLE_INDEX%)
            At = Allocate(1)
            buffer.writeu8(SendBuffer, At, Set.Index)
            StateWriteVarint(Mask)
            local SeqAt = Allocate(2)
            buffer.writeu16(SendBuffer, SeqAt, 0)
            StateWriteIds(Chunk, Count)
            Set.WriteColumns(Set.Records, Chunk, Count, Mask)
            local Length = SendCursor
            local Instances = #SendInstances
            if Length + Instances * UNRELIABLE_INSTANCE_BYTES <= MAX_UNRELIABLE_SIZE or Count == 1 then
                local Seq = StateNewestSeq(Set, Mask)
                buffer.writeu16(SendBuffer, SeqAt, Seq)
                %STATE_TRAFFIC_SEND_LOSSY%
                if Player == nil and not StateAllPlayersReady() then
                    for Target in StateReady do
                        if Target:IsDescendantOf(Players) then
                            StateAppendUnreliable(Target)
                        end
                    end
                else
                    StateAppendUnreliable(Player)
                end
                KeepScratch()
                Load(Saved)
                for Place = 1, Count do
                    local Id = Chunk[Place]
                    Sent[Id][Mask] = { At = Now, Seq = Seq, Record = StateCopy(Set.Records[Id]) }
                end
                Offset += Count
                break
            end
            Load(Saved)
            local Room = MAX_UNRELIABLE_SIZE - Instances * UNRELIABLE_INSTANCE_BYTES
            local Target = if Room > 0 then math.floor(Count * Room / Length) else 0
            if Target < 1 then
                Target = 1
            end
            if Target >= Count then
                Target = Count - 1
            end
            Count = Target
        end
    end
end

local function StateFlushNewestShared(Now: number)
    for _, Set in StateSets do
        if not Set.Shared or #Set.Newest == 0 then
            continue
        end
        local Sent = Set.SharedNewestSent
        if Sent == nil then
            Sent = {}
            Set.SharedNewestSent = Sent
        end
        for _, Entry in Set.Newest do
            local Mask = Entry.Mask
            local Ids: {number} = {}
            for Id, Record in Set.Records do
                local RecordSent = Sent[Id]
                if RecordSent == nil then
                    RecordSent = {}
                    Sent[Id] = RecordSent
                end
                local Last = RecordSent[Mask]
                if
                    (Last == nil or Now - Last.At >= 1 / Entry.Hz - 1e-6)
                    and (Last == nil or not Set.SameField(Mask, Last.Record, Record))
                then
                    Ids[#Ids + 1] = Id
                end
            end
            if #Ids > 0 then
                table.sort(Ids)
                StateSendNewest(Set, Mask, Ids, Now, Sent, nil)
            end
        end
    end
end

local function StateFlushNewestPlayer(Player: Player, Now: number)
    for _, Set in StateSets do
        if Set.Shared or #Set.Newest == 0 then
            continue
        end
        local PlayerSent = Set.NewestSent[Player]
        if PlayerSent == nil then
            PlayerSent = {}
            Set.NewestSent[Player] = PlayerSent
        end
        for _, Entry in Set.Newest do
            local Mask = Entry.Mask
            local Ids: {number} = {}
            for Id, Record in Set.Records do
                if not StateSee(Set, Player, Record) then
                    PlayerSent[Id] = nil
                else
                    local RecordSent = PlayerSent[Id]
                    if RecordSent == nil then
                        RecordSent = {}
                        PlayerSent[Id] = RecordSent
                    end
                    local Last = RecordSent[Mask]
                    if
                        (Last == nil or Now - Last.At >= 1 / Entry.Hz - 1e-6)
                        and (Last == nil or not Set.SameField(Mask, Last.Record, Record))
                    then
                        Ids[#Ids + 1] = Id
                    end
                end
            end
            if #Ids > 0 then
                table.sort(Ids)
                StateSendNewest(Set, Mask, Ids, Now, PlayerSent, Player)
            end
        end
    end
end

local function StateFlushNewest()
    if not StateStarted then
        return
    end
    local Now = os.clock()
    if StateHasSharedNewest and StateReadyCount > 0 then
        StateFlushNewestShared(Now)
    end
    if StateHasKeyedNewest then
        for Player in StateReady do
            if not Player:IsDescendantOf(Players) then
                continue
            end
            StateFlushNewestPlayer(Player, Now)
        end
    end
end

local function StateStart()
    if StateStarted then
        return
    end
    StateStarted = true
    StateBudgetAt = os.clock()
end

Players.PlayerRemoving:Connect(function(Player: Player)
    if StateReady[Player] ~= nil then
        StateReady[Player] = nil
        StateReadyCount -= 1
    end
    for _, Set in StateSets do
        Set.Sent[Player] = nil
        Set.NewestSent[Player] = nil
        for _, Audience in Set.Audiences do
            if type(Audience) == "table" then
                Audience[Player] = nil
            end
        end
    end
end)

local StateStepBefore = StepReplication
StepReplication = function()
    StateFlush()
    StateFlushNewest()
    StateStepBefore()
end
]]
