--!strict
return [[local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

-- SPLIT --
if not RunService:IsServer() then
    error("Server network module can only be required from the server.")
end

-- REMOTES --
local Reliable: RemoteEvent = ReplicatedStorage:FindFirstChild(BASE_EVENT_NAME .. "_RELIABLE_REMOTE") :: RemoteEvent
if not Reliable then
    local RemoteEvent = Instance.new("RemoteEvent")
    RemoteEvent.Name = BASE_EVENT_NAME .. "_RELIABLE_REMOTE"
    --> A place saved while running -- SavePlaceAsync, a plugin, Studio's own save during a test --
    --> would otherwise keep the remote, and the next server would find one it did not make.
    RemoteEvent.Archivable = false
    --> Set BEFORE parenting, and that ordering is the whole trick. An attribute written on an
    --> unparented instance replicates atomically with the instance itself; one written afterwards is
    --> a separate replication event with no ordering guarantee against the client's WaitForChild
    --> returning. Doing it here removes the race rather than papering over it with a wait.
    RemoteEvent:SetAttribute("SchemaSignature", SCHEMA_SIGNATURE)
    RemoteEvent.Parent = ReplicatedStorage
    Reliable = RemoteEvent
else
    --> The remote already existed -- planted by Rojo, or left by an earlier build. Here the attribute
    --> IS a separate replication event, so the client tolerates arriving before it.
    Reliable:SetAttribute("SchemaSignature", SCHEMA_SIGNATURE)
end

local Unreliable: UnreliableRemoteEvent = ReplicatedStorage:FindFirstChild(BASE_EVENT_NAME .. "_UNRELIABLE_REMOTE") :: UnreliableRemoteEvent
if not Unreliable then
    local UnreliableRemoteEvent = Instance.new("UnreliableRemoteEvent")
    UnreliableRemoteEvent.Name = BASE_EVENT_NAME .. "_UNRELIABLE_REMOTE"
    UnreliableRemoteEvent.Archivable = false
    UnreliableRemoteEvent.Parent = ReplicatedStorage
    Unreliable = UnreliableRemoteEvent
end

--> The server creates these when they are missing, but FindFirstChild above may have matched an
--> instance of a different class that a plugin or an earlier build left behind. Failing loudly at
--> require time beats failing per packet, forever, at runtime.
assert(Reliable:IsA("RemoteEvent"), "[BlinkBlox]: The reliable remote is not a RemoteEvent.")
assert(Unreliable:IsA("UnreliableRemoteEvent"), "[BlinkBlox]: The unreliable remote is not an UnreliableRemoteEvent.")

--> ONE MODULE PER REMOTE. The `_G` guard above is per Luau VM, and every Actor is a VM of its own: a
--> second copy required from an Actor passed it, found these remotes already made, and connected to
--> them too. Every packet was then decoded twice and every listener called twice, each copy kept its
--> own inbound budget -- so a client had twice the allowance -- and a player's sends were split across
--> two batches with no order between them. The DataModel is what the VMs share, so the claim is kept
--> there. It is never cleared: a server does not unload its network module.
if Reliable:GetAttribute("BlinkBloxServer") then
    error(`[BlinkBlox]: A server module using the remote "{BASE_EVENT_NAME}_RELIABLE_REMOTE" is already running in another Luau VM, such as an Actor's. Require it from one VM only, and hand work to Actors with messages or SharedTables.`)
end
Reliable:SetAttribute("BlinkBloxServer", true)
-- REMOTES --

local PlayersMap: {[Player]: BLINK_BUFFER_SAVE} = {}

--> THE BROADCAST BATCH. A reliable FireAll is written once, here, and sent at the flush in one
--> FireAllClients, where it used to be copied into every player's batch: fifty players made a FireAll
--> fifty copies and the flush fifty remote calls.
-->
--> A player's own writes still go to their own batch, and the order they and the broadcasts were
--> made in has to survive. A player's first write of their own since a broadcast DIVERGES them: their
--> batch takes a copy of the broadcast batch so far, then their write, and every later broadcast is
--> appended to it as well. At the flush a diverged player is sent their batch alone; everyone else is
--> sent the broadcast batch, after anything of their own that came before the first broadcast. With
--> nobody diverged, that is one FireAllClients.
local SharedSize = 64
local SharedCursor = 0
local SharedBuffer = buffer.create(64)
local SharedInstances: {Instance} = {}
local SharedUnderused = 0
local Diverged: {[Player]: true} = {}

--> A FireAll writes straight into the broadcast batch above, one copy fewer an event than writing
--> it in the scratch buffer and appending that. A write that throws is undone lazily, as the
--> client's batch is (Begin and Settle in the base template): SharedCursor only moves on a commit,
--> so the bytes a failed write left past it are never read, and only the Instances it appended must
--> be taken back. Whatever touches the batch next -- the next FireAll, a player's own send, or the
--> flush -- takes them back first.
-->
--> The generated FireAll loads and commits the batch inline rather than through calls: it is the
--> hottest send the module has, and a call is most of an event's fire. `CommitDiverged` is the one
--> piece left as a function, and it runs only while a player has a batch of their own in flight.
local PendingShared = -1
--> Whether anyone in `Diverged` is there at all, kept so a FireAll does not walk an empty table
--> through `next` on every event. Cleared with the table, at the flush.
local AnyDiverged = false

local function RollbackShared()
    if PendingShared >= 0 then
        for Index = #SharedInstances, PendingShared + 1, -1 do
            SharedInstances[Index] = nil
        end
        PendingShared = -1
    end
end

--> How many rows a polled event's queue holds on the server before it stops taking more. Clients fill
--> it, and a game that polls an event rarely, or has not got round to polling it at all, would let
--> them grow it without end -- each row pinning its Player. A game that drains its queues every
--> frame never comes near this, however full the server is.
local MAX_POLLED = 256 * math.max(Players.MaxPlayers, 1)

--> Whether a queued row belongs to a player who is no longer in the game. Rows wait for a listener
--> and for a poll, and a session that ended while they waited must not reach a game handler.
local function PlayerGone(Player: Player): boolean
    return not Player:IsDescendantOf(Players)
end

--> Drops one player's rows from one pending queue: the arrays listener events and function calls
--> wait in, or the linked list a polled event waits in.
local function ClearPendingQueue(Pending: any, Player: Player)
    if Pending.count ~= nil then
        local Entry: any = Pending.head
        local Previous: any = nil
        while Entry ~= nil do
            local Next: any = Entry.next
            if Entry.value[1] == Player then
                Pending.count -= 1
                Entry.next = nil
                if Previous == nil then
                    Pending.head = Next
                else
                    Previous.next = Next
                end
                if Next == nil then
                    Pending.tail = Previous
                end
            else
                Previous = Entry
            end
            Entry = Next
        end
    else
        local Count = #Pending
        local Keep = 0
        for Read = 1, Count do
            local Row: any = Pending[Read]
            if Row[1] ~= Player then
                Keep += 1
                Pending[Keep] = Row
            end
        end
        for Index = Keep + 1, Count do
            Pending[Index] = nil
        end
    end
end

--> Clears every pending queue on PlayerRemoving, so a gone player's rows are freed without waiting
--> for a listener or a poll that may never come.
local function ClearPlayerQueues(Player: Player)
    for _, Channel: any in { Queue.Reliable, Queue.Unreliable } do
        for _, Pending: any in pairs(Channel) do
            ClearPendingQueue(Pending, Player)
        end
    end
end

-- SPLIT --

--> INVOCATION STATE FOR FUNCTIONS THE SERVER CALLS, one set per player rather than the single set
--> Base.luau gives a client. Three separate reasons, and the second is the one that matters.
-->
--> Capacity: that set holds thirty-two outstanding calls in total. A server asking every client a
--> question would exhaust it on the thirty-third player and stay exhausted.
-->
--> Identity: the invocation id is a u8, and the reply carries it back. With one id space shared
--> across players, a reply from player A tagged with an id belonging to a call made to player B would
--> resume B's caller with A's data -- a client choosing which of the server's suspended threads to
--> answer, and what to tell it. Keying by player makes that impossible rather than merely checked:
--> an id from A can only ever be looked up in A's own set.
-->
--> Lifetime: a player who leaves owes an answer to every call outstanding to them, and those callers
--> have to be failed rather than left to sit out the timeout.
local PlayerInvocations: {[Player]: BLINK_INVOCATIONS} = {}

local function InvokePlayer(Player: Player, Index: number): number
-- STARTED --
    --> Checked before an id is claimed. A player who already left gets no answer from anyone, and
    --> PlayerRemoving has cleared their set, so claiming here would put back a set nothing removes
    --> again and park the caller for the whole timeout to learn what is already known.
    if not Player:IsDescendantOf(Players) then
        error(`[BlinkBlox]: Cannot invoke {Player.Name}, they are no longer in the game.`)
    end

    local State = PlayerInvocations[Player]
    if not State then
        State = CreateInvocations()
        PlayerInvocations[Player] = State
    end

    return ClaimInvocation(State, Index)
end

--> The per-player TimeoutInvocation. A call made while the player was on their way out -- from a
--> PlayerRemoving handler, or a caller retrying the failure it was just handed -- recreates a set
--> PlayerRemoving has already cleared, and nothing else would ever remove it. The timer is the one
--> thing certain to run afterwards, so it is what lets go.
local function ReleaseGonePlayer(Player: Player, State: BLINK_INVOCATIONS)
    if not Player:IsDescendantOf(Players) and PlayerInvocations[Player] == State then
        PlayerInvocations[Player] = nil
    end
end

local function TimeoutPlayerInvocation(Player: Player, Identifier: number, Seconds: number, Name: string)
    local State = PlayerInvocations[Player]
    if State then
        TimeoutInvocation(State, Identifier, Seconds, Name, Player, ReleaseGonePlayer)
    end
end

Players.PlayerRemoving:Connect(function(Player)
    PlayersMap[Player] = nil
    Diverged[Player] = nil
    RateBuckets[Player] = nil
    InboundBudgets[Player] = nil
    Reports[Player] = nil
    Drops[Player] = nil
    ListenerErrors[Player] = nil
    InFlight[Player] = nil
    InFlightRefused[Player] = nil
    ClearPlayerQueues(Player)

    --> Every call outstanding to this player is now unanswerable. Failing them here rather than
    --> leaving them to time out matters because the thread on the other end is game code holding a
    --> lock, a queue slot or a yielded request handler. Their timers go with them.
    local State = PlayerInvocations[Player]
    PlayerInvocations[Player] = nil

    if State then
        local Threads = table.clone(State.Threads)
        for Identifier in table.clone(State.Claimed) do
            ReleaseInvocation(State, Identifier)
        end

        for _, Thread in Threads do
            if coroutine.status(Thread) == "suspended" then
                task.spawn(Thread, false)
            end
        end
    end
end)

--> Writing a player's buffer back is only safe while that player is still in the game.
--> A listener can yield between Load and Save -- a datastore call, a task.wait, any async work --
--> and the player may leave inside that window. PlayerRemoving has already cleared their entry by
--> then, so a plain `PlayersMap[Player] = Save()` puts back an entry that nothing will ever remove
--> again: StepReplication would allocate a buffer and fire a remote at a player who is gone, on
--> every Heartbeat, for the lifetime of the server.
-->
--> Only a new entry needs the check. An entry that exists has not been through PlayerRemoving yet,
--> and one written in its narrow window is dropped by StepReplication; asking the DataModel on every
--> send cost a reflected call per player per event, which is most of what a FireAll cost.
-->
--> `WarnIfGone` is passed by a send the game made. A reply or a refusal passes nothing: a player
--> leaving while an invocation is in flight is normal, and not a mistake the game made.
local function SavePlayerBuffer(Player: Player, WarnIfGone: boolean?)
-- STARTED --
    --> Written into the entry the player already has, rather than a new one each time: this runs on
    --> every reliable send to a player, and the entry also carries its shrink count.
    local Entry = PlayersMap[Player]
    if Entry == nil then
        --> Checked here, where a player's first send lands, rather than on every send: a call made with
        --> `:` -- `Net.Event:Fire(...)` -- passes the event's table as the player, and failed in the
        --> line below as "attempt to call a nil value".
        if type(Player) == "table" then
            error("[BlinkBlox]: Expected a Player to send to, got a table instead. Call a send with '.', as Net.Event.Fire(Player, ...), not with ':'.", 3)
        end
        if Player:IsDescendantOf(Players) then
            PlayersMap[Player] = Save()
            if SharedCursor > 0 then
                Diverged[Player] = true
                AnyDiverged = true
            end
        elseif WarnIfGone then
            warn(`[BlinkBlox]: Cannot fire {Player.Name}, they have already left the server.`)
        end
        return
    end

    if SharedCursor > 0 then
        Diverged[Player] = true
        AnyDiverged = true
    end

    Entry.Size = SendSize
    Entry.Cursor = SendCursor
    Entry.Buffer = SendBuffer
    Entry.Instances = SendInstances
end

--> Loads `Player`'s batch for a write of their own, diverging them first when a broadcast is pending;
--> see the broadcast batch above. The SavePlayerBuffer that follows marks them diverged. `Upto` and
--> `UptoInstances` bound that catch-up to a prefix of the broadcast batch: a FireAll that writes
--> into it appends the event itself afterwards, and copying the whole batch would carry it twice.
local function LoadPlayer(Player: Player, Upto: number?, UptoInstances: number?)
    --> A FireAll's write that threw still holds Instances of an event that never happened; they are
    --> taken back before this copies the batch they sit in.
    RollbackShared()
    Load(PlayersMap[Player])
    local Shared = Upto or SharedCursor
    if Shared > 0 and not Diverged[Player] then
        local Position = Allocate(Shared)
        buffer.copy(SendBuffer, Position, SharedBuffer, 0, Shared)
        table.move(SharedInstances, 1, UptoInstances or #SharedInstances, #SendInstances + 1, SendInstances)
    end
end

--> Appends `Size` bytes of `Buffer` from `Offset`, and Instances from `First` on, to one player's
--> batch: a FireList or FireExcept, and a broadcast to a player who has diverged. The event being
--> appended may itself sit in the broadcast batch, so the catch-up stops where it starts (`CatchUp`,
--> which defaults to the whole batch). A player with a batch of their own and nothing to catch up on
--> gets it straight into it; any other goes the long way, through LoadPlayer and SavePlayerBuffer.
local function AppendRange(
    Player: Player,
    Buffer: buffer,
    Offset: number,
    Size: number,
    Instances: {Instance},
    First: number,
    CatchUp: number?,
    WarnIfGone: boolean?
)
    local Entry = PlayersMap[Player]
    local UpTo = CatchUp or SharedCursor
    if Entry == nil or (UpTo > 0 and not Diverged[Player]) then
        LoadPlayer(Player, UpTo, First - 1)
        local Position = Allocate(Size)
        buffer.copy(SendBuffer, Position, Buffer, Offset, Size)
        table.move(Instances, First, #Instances, #SendInstances + 1, SendInstances)
        SavePlayerBuffer(Player, WarnIfGone)
        return
    end

    local Cursor = Entry.Cursor
    local InUse = Cursor + Size
    local Target = Entry.Buffer
    if InUse > Entry.Size then
        local Grown = Entry.Size
        while InUse > Grown do
            Grown *= 1.5
        end

        local Resized = buffer.create(Grown)
        buffer.copy(Resized, 0, Target, 0, Cursor)
        Target = Resized
        Entry.Buffer = Resized
        Entry.Size = Grown
    end

    buffer.copy(Target, Cursor, Buffer, Offset, Size)
    Entry.Cursor = InUse

    local Count = #Instances
    if Count >= First then
        local List = Entry.Instances
        table.move(Instances, First, Count, #List + 1, List)
    end
end

--> The generated FireList and FireExcept append the whole of what they wrote in the scratch buffer.
local function AppendPlayer(Player: Player, Buffer: buffer, Size: number, Instances: {Instance})
    AppendRange(Player, Buffer, 0, Size, Instances, 1, nil, true)
end

--> Appends the FireAll just committed -- `Size` bytes from `Before`, Instances from
--> `BeforeInstances + 1` -- to the batch of every player who has diverged: each needs the event
--> whole, after their own. Called only while one exists; see `AnyDiverged`.
local function CommitDiverged(Before: number, BeforeInstances: number, Size: number)
    for Player in Diverged do
        AppendRange(Player, SharedBuffer, Before, Size, SharedInstances, BeforeInstances + 1, Before)
    end

    if next(Diverged) == nil then
        AnyDiverged = false
    end
end

local function StepReplication()
    --> Undoes a FireAll's write that threw before the half-written event is sent.
    RollbackShared()

    local Shared = SharedCursor
    for Player, Send in PlayersMap do
        --> Second line of defence. An entry can still be stale if it was written inside the narrow
        --> window of PlayerRemoving itself, before the player was detached; dropping it here makes
        --> the leak self-healing instead of permanent.
        if not Player:IsDescendantOf(Players) then
            PlayersMap[Player] = nil
            continue
        end

        --> Everything of this player's own came before the first broadcast, so the broadcast batch
        --> follows it in their packet rather than going in one of its own.
        if Shared > 0 and Send.Cursor > 0 and not Diverged[Player] then
            Load(Send)
            local Position = Allocate(Shared)
            buffer.copy(SendBuffer, Position, SharedBuffer, 0, Shared)
            table.move(SharedInstances, 1, #SharedInstances, #SendInstances + 1, SendInstances)
            Send.Size = SendSize
            Send.Cursor = SendCursor
            Send.Buffer = SendBuffer
            Diverged[Player] = true
            AnyDiverged = true
        end

        local Used = Send.Cursor
        if Used > 0 then
            local Buffer = buffer.create(Used)
            buffer.copy(Buffer, 0, Send.Buffer, 0, Used)
            Reliable:FireClient(Player, Buffer, Send.Instances)

            Send.Cursor = 0
            table.clear(Send.Instances)
        end

        --> The buffer this player's writes grew is kept for the next frame rather than regrown from
        --> 64 bytes every Heartbeat: only the exact-size copy above goes on the wire, and every writer
        --> writes whole bytes, so what is left past the cursor is never read. One that has sat mostly
        --> empty for a second is let go, so a burst is not held for the rest of the session; see
        --> ShouldShrink.
        local Shrink, Underused = ShouldShrink(Send.Size, Used, Send.Underused or 0)
        Send.Underused = Underused
        if Shrink then
            Send.Size = 64
            Send.Buffer = buffer.create(64)
        end
    end

    if Shared > 0 then
        local Buffer = buffer.create(Shared)
        buffer.copy(Buffer, 0, SharedBuffer, 0, Shared)
        if next(Diverged) == nil then
            Reliable:FireAllClients(Buffer, SharedInstances)
        else
            for _, Player in Players:GetPlayers() do
                if not Diverged[Player] then
                    Reliable:FireClient(Player, Buffer, SharedInstances)
                end
            end
        end

        SharedCursor = 0
        table.clear(SharedInstances)
        table.clear(Diverged)
        AnyDiverged = false
    end

    local Shrink
    Shrink, SharedUnderused = ShouldShrink(SharedSize, Shared, SharedUnderused)
    if Shrink then
        SharedSize = 64
        SharedBuffer = buffer.create(64)
    end
end
]]
