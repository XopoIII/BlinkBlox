--!strict
--!native
--!optimize 2

--- The server's sends to more than one player -- FireAll, FireList, FireExcept -- and the pieces
--- they share with a send to one: the loop over recipients and the per-recipient sequence stamp.
---
--- Moved out of Event.luau when that file reached its size cap.
local Batches = require("./Batches")
local Blocks = require("./Blocks")
local Fragments = require("./Fragments")
local Outbound = require("./Outbound")
local State = require("./State")
local Traffic = require("./Traffic")

local RELIABLE_BODY = Fragments.RELIABLE_BODY
local UNRELIABLE_BODY = Fragments.UNRELIABLE_BODY

local Send = {}

--- What a server send needs to know about the event it sends. `Ordered` is the event's index when it
--- is an ordered unreliable one, whose sequence number each send stamps per recipient. `Traffic` is
--- where its counters start under `option TrafficStats`, and nil otherwise.
export type Send = {
	IsReliable: boolean,
	WriteEvent: string,
	Name: string,
	Index: number,
	Ordered: number?,
	Traffic: number?,
	--> A stream's scheduled send rather than the game's Fire; see CheckSize.
	Stream: boolean?,
	--> A stream held per player; see Batched.
	PerPlayer: boolean?,
	--> Whether the event can carry an Instance; a batched write that cannot counts none.
	Instances: boolean?,
	--> Left out of a send to a player whose outbound budget is spent; see Outbound.luau.
	Low: boolean?,
	--> The write's body, spliced into a reliable FireAll inside `do ... end` in place of the call:
	--> the call was the one left on the hottest send the module has, and the block keeps its locals
	--> to the write's own scope. nil when the write names values the FireAll does not take.
	WriteBody: { string }?,
	--> The line that binds the write's positional names to the values FireAll took, first inside
	--> the block; nil when the payload's names already agree.
	WriteBinding: string?,
}

--- Stamps the recipient's own sequence number into an ordered packet. An unreliable server send always
--- starts from a fresh buffer, so the event sits at offset 0 and its sequence at offset 1.
function Send.StampOrder(Target: Blocks.Block, Event: Send)
	if Event.Ordered then
		Target:Line(`buffer.writeu16(Buffer, 1, NextOrder(Player, {Event.Ordered}))`)
	end
end

--- Refuses a packet past the unreliable limit. An event's send drops it and warns, as it always has.
--- A stream's send throws instead: SendStream then reports it once and stops the stream until the
--- game sets another state. Dropped quietly, it was counted as sent, so the stream went on believing
--- the players had a state they never got, and warned at every step it was due.
local function CheckSize(Fire: Blocks.Block, Event: Send)
	if Event.Stream then
		Fire:Line("local Bytes = SendCursor + #SendInstances * UNRELIABLE_INSTANCE_BYTES")
		Fire:Line(
			`if Bytes > MAX_UNRELIABLE_SIZE then error(\`\{Bytes} bytes exceeds the \{MAX_UNRELIABLE_SIZE} byte limit.\`) end`
		)
		return
	end

	Fire:Line(`if not CheckUnreliableSize("{Event.Name}") then return end`)
end

--- Charges an unbatched unreliable send to `Player`, or to everyone when it is nil, against the
--- outbound budget. A batched one is charged when its batch is sent.
local function Charge(Target: Blocks.Block, Player: string?)
	if not Outbound.Enabled() then
		return
	end

	Target:Line(if Player then `OutboundCharge({Player}, SendCursor)` else "OutboundShared += SendCursor")
end

--- Whether this send goes to a batch rather than straight out: a stream's to everyone always, an
--- event's send to many, unless `option BatchUnreliable = false`. A send to ONE player never does;
--- see Send.One. See Batches.luau.
local function Batched(Event: Send): boolean
	local Batch = (Event.Stream == true and not Event.PerPlayer) or (Event.Stream ~= true and Batches.Events())
	if Batch then
		State.UsesBatches = true
	end
	return Batch
end

--- Appends the event in the scratch buffer to `Player`'s batch, stamping an ordered event's sequence.
local function AppendTo(Target: Blocks.Block, Event: Send)
	if Event.Ordered then
		Target:Line(`AppendOrdered(Player, {Event.Ordered})`)
	else
		Target:Line("AppendUnreliable(Player)")
	end
end

--- A batched send to one batch -- `Recipient`'s, or everyone's when it is `nil` -- written straight
--- into it rather than into the scratch buffer and copied. The event alone is held to the unreliable
--- limit, as a send of its own would be. `Reached` counts a broadcast's traffic per player.
local function WriteBatched(Fire: Blocks.Block, Event: Send, Recipient: string, Reached: boolean)
	Fire:Line(`local BATCH = LoadBatch({Recipient})`)
	Fire:Line(Event.WriteEvent)
	Fire:Line(
		if Event.Instances
			then "local EVENT_BYTES = SendCursor - BatchStart + (#SendInstances - BatchInstances) * UNRELIABLE_INSTANCE_BYTES"
			else "local EVENT_BYTES = SendCursor - BatchStart"
	)
	if Event.Stream then
		Fire:Line(
			`if EVENT_BYTES > MAX_UNRELIABLE_SIZE then error(\`\{EVENT_BYTES} bytes exceeds the \{MAX_UNRELIABLE_SIZE} byte limit.\`) end`
		)
	else
		Fire:Line("if EVENT_BYTES > MAX_UNRELIABLE_SIZE then")
		Fire:Line(
			`\twarn(\`[BlinkBlox]: Dropped unreliable event "{Event.Name}", \{EVENT_BYTES} bytes exceeds the \{MAX_UNRELIABLE_SIZE} byte limit.\`)`
		)
		Fire:Line("\treturn")
		Fire:Line("end")
	end

	if Reached and Event.Traffic then
		Fire:Line("local Reached = #Players:GetPlayers()")
		Traffic.Sent(Fire, Event.Traffic, "(SendCursor - BatchStart)", true, "Reached")
	else
		Traffic.Sent(Fire, Event.Traffic, "(SendCursor - BatchStart)", true)
	end
	Fire:Line(
		`CommitBatch(BATCH, {Recipient}, {if Event.Ordered then Event.Ordered else "nil"}, {if Event.Instances
			then "true"
			else "false"})`
	)
end

--- An unreliable server send to one player, `Player`: the unreliable `Fire`, and a `Per: Player`
--- stream's send. Leaves the function open for the caller to end.
function Send.One(Fire: Blocks.Block, Event: Send): Blocks.Block
	--> A low stream held per player is held back before its step instead, so its state is not
	--> counted as sent; see Outbound.luau.
	if Event.Low and not Event.Stream then
		Fire:Line("if OutboundSpent(Player) then return end")
	end

	--> Sent at once, whatever the option: a send to one player is one event of that player's own,
	--> and measured on `Rivals`' `SelfState` -- a frame's one event a player -- gathering it cost
	--> 0.018 ms a frame natively against a direct send's 0.015, the batch's bookkeeping with
	--> nothing to gather. The events that gather are a client's own fires and a server's sends to
	--> everyone.
	Fire:Line("LoadScratch()")
	Fire:Line(Event.WriteEvent)
	CheckSize(Fire, Event)

	Fire:Lines(UNRELIABLE_BODY, 1)
	Send.StampOrder(Fire, Event)
	Fire:Line("Unreliable:FireClient(Player, Buffer, SendInstances)")
	Charge(Fire, "Player")
	Traffic.Sent(Fire, Event.Traffic, "SendCursor", true)
	return Fire
end

--- The loop over the players a send reaches, leaving out `Except` when asked to, and a player whose
--- outbound budget is spent when the send is low.
local function EachRecipient(
	Target: Blocks.Block,
	Recipients: string,
	SkipExcept: boolean?,
	Low: boolean?
): Blocks.Block
	local Loop = Target:Iterator("_", "Player", Recipients)
	if Recipients == "List" then
		Loop = Loop:Line('if type(Player) == "function" then continue end')
	end
	if SkipExcept then
		Loop = Loop:Compare("Player", "Except", "Equals"):Line("continue"):End()
	end
	if Low then
		Loop = Loop:Line("if OutboundSpent(Player) then continue end")
	end

	return Loop
end

--- A server send to more than one player: FireAll, FireList and FireExcept. Each writes the event
--- once into a fresh buffer and hands it to every recipient; they differ only in who that is. An
--- unreliable FireAll hands it to `FireAllClients` instead of looping.
---
--- Traffic is counted per recipient, since each is sent the bytes: a FireAll to twenty players counts
--- twenty events. `FireAllClients` counts the players in the game when it is called.
function Send.Broadcast(
	Fire: Blocks.Block,
	Event: Send,
	Recipients: string,
	Options: { AllClients: boolean?, SkipExcept: boolean? }
): Blocks.Block
	--> A low send goes player by player, since some may be left out; one call to everyone cannot.
	local AllClients = Options.AllClients and not Event.Low

	--> An unordered event to everyone goes into the batch everyone shares, written there directly.
	if not Event.IsReliable and AllClients and not Event.Ordered and Batched(Event) then
		WriteBatched(Fire, Event, "nil", true)
		return Fire:End()
	end

	--> A reliable send to everyone is written straight into the broadcast batch too: it used to be
	--> written into the scratch buffer and copied out of it, and the copy is most of what a FireAll
	--> cost. The batch is loaded and committed inline, and the write with it, as the hottest send the
	--> module has.
	if Event.IsReliable and AllClients then
		--> An unstarted server -- `option AutoStart = false` -- sends nothing, and queues nothing:
		--> the event is dropped before its write, as a send to one player is at SavePlayerBuffer.
		if State.Options.AutoStart == false then
			Fire:Line("if not Started then")
			Fire:Line("\tDropBeforeStart()")
			Fire:Line("\treturn")
			Fire:Line("end")
		end

		--> A write that threw before this one left Instances of an event that never happened; they
		--> are taken back first (RollbackShared).
		Fire:Line("if PendingShared >= 0 then RollbackShared() end")
		Fire:Line("local BEFORE = SharedCursor")
		Fire:Line("local BEFORE_INSTANCES = #SharedInstances")
		Fire:Line("PendingShared = BEFORE_INSTANCES")
		Fire:Line("SendSize = SharedSize")
		Fire:Line("SendCursor = BEFORE")
		Fire:Line("SendOffset = BEFORE")
		Fire:Line("SendBuffer = SharedBuffer")
		Fire:Line("SendInstances = SharedInstances")
		--> The write's body, inline: the one function call a FireAll still paid, and most of what it
		--> cost. Its own block, so its locals stay the write's and never meet the send's; the binding,
		--> when the payload's names differ, is the block's first line.
		if Event.WriteBody then
			Fire:Line("do")
			if Event.WriteBinding then
				Fire:Line(Event.WriteBinding)
			end
			Fire:Lines(Event.WriteBody, 1)
			Fire:Line("end")
		else
			Fire:Line(Event.WriteEvent)
		end
		if State.UsesStates then
			Fire:Line("if not AnyDiverged then")
			Fire:Line(`\tFrameShared(BEFORE, {Event.Index})`)
			Fire:Line("end")
		end
		Fire:Line("SharedBuffer = SendBuffer")
		Fire:Line("SharedSize = SendSize")
		Fire:Line("SharedCursor = SendCursor")
		Fire:Line("PendingShared = -1")
		Fire:Line("if AnyDiverged then CommitDiverged(BEFORE, BEFORE_INSTANCES, SharedCursor - BEFORE) end")
		if Event.Traffic then
			Fire:Line("local Reached = #Players:GetPlayers()")
			Traffic.Sent(Fire, Event.Traffic, "(SharedCursor - BEFORE)", false, "Reached")
		end
		return Fire:End()
	end

	Fire:Line("LoadScratch()")
	Fire:Line(Event.WriteEvent)

	if Event.IsReliable then
		Fire:Lines(RELIABLE_BODY.Header, 1)
		local Loop = EachRecipient(Fire, Recipients, Options.SkipExcept):Lines(RELIABLE_BODY.Body, 2)
		Traffic.Sent(Loop, Event.Traffic, "Size", false)
		Loop:End()
	elseif Batched(Event) then
		CheckSize(Fire, Event)

		--> Written once, into the scratch buffer, and copied into each player's batch: an ordered
		--> event's sequence is each player's own.
		local Loop = EachRecipient(Fire, Recipients, Options.SkipExcept, Event.Low)
		AppendTo(Loop, Event)
		Traffic.Sent(Loop, Event.Traffic, "SendCursor", true)
		Loop:End()
		Fire:Line("KeepScratch()")
	else
		CheckSize(Fire, Event)
		Fire:Lines(UNRELIABLE_BODY, 1)

		--> An ordered packet carries a different number to each player, so it is sent one by one.
		if AllClients and not Event.Ordered then
			Fire:Line("Unreliable:FireAllClients(Buffer, SendInstances)")
			Charge(Fire, nil)
			if Event.Traffic then
				Fire:Line("local Reached = #Players:GetPlayers()")
				Traffic.Sent(Fire, Event.Traffic, "SendCursor", true, "Reached")
			end
		else
			local Loop = EachRecipient(Fire, Recipients, Options.SkipExcept, Event.Low)
			Send.StampOrder(Loop, Event)
			Loop:Line("Unreliable:FireClient(Player, Buffer, SendInstances)")
			Charge(Loop, "Player")
			Traffic.Sent(Loop, Event.Traffic, "SendCursor", true)
			Loop:End()
		end
	end

	return Fire:End()
end

return Send
