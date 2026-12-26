--!strict
--- Queues waiting for a listener, a poll or a handler must not deliver a session that has ended.
---
--- PlayerRemoving sweeps a player's rows from every pending queue, and the replay, Iter and
--- function flush paths also skip a row whose player is already gone if a row slipped past the
--- sweep. The two-player cases below check both: A's rows disappear without waiting for a listener,
--- B's order is untouched, and a row whose player left during the window is filtered at delivery.
local Assertions = require("./Assertions")
local Harness = require("./Harness")
local Isolated = require("./Isolated")
local ServerEnvironment = require("./Server")
local task = require("@lune/task")

local RunClosure = Assertions.RunClosure

local SCHEMA = [[
option InvocationTimeout = 1

event LateMany {
    From: Client,
    Type: Reliable,
    Call: ManySync,
    Data: u16
}

event Polled {
    From: Client,
    Type: Reliable,
    Call: Polling,
    Data: u16
}

function Ask {
    Yield: Coroutine,
    Data: u16,
    Return: u16
}
]]

local SCOPE = "PLAYERQUEUES"
local Pair = Isolated.Build(Isolated.Parse(SCHEMA), SCOPE)
local Server = Pair.Server
local Client = Pair.Client
local Remote = ServerEnvironment.Instances[`{SCOPE}_BLINK_RELIABLE_REMOTE`]
local PlayerRemoving = ServerEnvironment.Services.Players.PlayerRemoving

local function Expect(Condition: boolean, Message: string)
	if not Condition then
		Harness.ErrorPrint(Message)
	end
end

--- A player the generated code can ask about, with a live flag a spec controls. A userdata like
--- Shared.Player, since SavePlayerBuffer refuses a table as "a send called with ':'".
local function NewPlayer(Name: string): any
	local Player = newproxy(true)
	local Meta = getmetatable(Player)
	local State = { Name = Name, Parent = { Name = "Players" }, Live = true }
	Meta.__tostring = function()
		return Name
	end
	Meta.__index = function(_self: any, Key: string)
		if Key == "IsDescendantOf" then
			return function()
				return State.Live
			end
		end
		if Key == "Parent" then
			return if State.Live then State.Parent else nil
		end
		return State[Key]
	end
	Meta.__newindex = function(_self: any, Key: string, Value: any)
		State[Key] = Value
	end
	return Player
end

--- Fires one client event as `Player` by feeding the packet the client module produced.
local function FireAs(Player: any, Fire: (...any) -> (), ...: any)
	table.clear(Pair.Sent)
	Fire(...)
	Client.StepReplication()
	for _, Packet in Pair.Sent do
		Remote.OnServerEvent:Fire(Player, Packet.Buffer, Packet.Instances)
	end
	task.wait(0.02)
end

--- Starts one client invocation as `Player`; the caller's reply is not needed here.
local function InvokeAs(Player: any, Value: number)
	table.clear(Pair.Sent)
	task.spawn(function()
		pcall(Client.Ask.Invoke, Value)
	end)
	task.wait(0.02)
	Client.StepReplication()
	for _, Packet in Pair.Sent do
		Remote.OnServerEvent:Fire(Player, Packet.Buffer, Packet.Instances)
	end
	task.wait(0.02)
end

local function Leave(Player: any)
	Player.Live = false
	PlayerRemoving:Fire(Player)
	task.wait(0.05)
end

RunClosure("PlayerRemoving clears queued listener events and leaves another player's rows intact", function()
	local First = NewPlayer("First")
	local Second = NewPlayer("Second")

	FireAs(First, Client.LateMany.Fire, 1)
	FireAs(Second, Client.LateMany.Fire, 2)
	FireAs(First, Client.LateMany.Fire, 3)

	Leave(First)

	local Received = {}
	local Disconnect = Server.LateMany.On(function(Player: any, Value: number)
		table.insert(Received, { Player = Player, Value = Value })
	end)
	task.wait(0.05)
	Disconnect()

	Expect(#Received == 1, `{#Received} listener rows replayed after the first player left, expected 1`)
	Expect(
		#Received == 1 and Received[1].Player == Second and Received[1].Value == 2,
		"the remaining listener row was not the second player's event in order"
	)
end)

RunClosure("PlayerRemoving frees queued listener capacity without waiting for a listener", function()
	local First = NewPlayer("First")
	local Second = NewPlayer("Second")

	table.clear(Pair.Sent)
	for Value = 1, 256 do
		Client.LateMany.Fire(Value)
	end
	Client.StepReplication()
	for _, Packet in Pair.Sent do
		Remote.OnServerEvent:Fire(First, Packet.Buffer, Packet.Instances)
	end
	task.wait(0.05)

	Leave(First)

	table.clear(Pair.Sent)
	for Value = 101, 356 do
		Client.LateMany.Fire(Value)
	end
	Client.StepReplication()
	for _, Packet in Pair.Sent do
		Remote.OnServerEvent:Fire(Second, Packet.Buffer, Packet.Instances)
	end
	task.wait(0.05)

	local Received = {}
	local Disconnect = Server.LateMany.On(function(Player: any, Value: number)
		if Player == Second then
			table.insert(Received, Value)
		end
	end)
	task.wait(0.05)
	Disconnect()

	Expect(#Received == 256, `{#Received} rows of the second player survived, expected 256`)
	Expect(
		#Received == 256 and Received[1] == 101 and Received[256] == 356,
		"the second player's queued rows were dropped or reordered"
	)
end)

RunClosure("Polling drops rows from a player who left and skips a row whose session ended late", function()
	local First = NewPlayer("First")
	local Second = NewPlayer("Second")
	local Late = NewPlayer("Late")

	FireAs(First, Client.Polled.Fire, 10)
	FireAs(Second, Client.Polled.Fire, 20)
	Leave(First)

	local Values = {}
	for _, Player, Value in Server.Polled.Iter() do
		table.insert(Values, { Player = Player, Value = Value })
	end
	Expect(#Values == 1 and Values[1].Player == Second and Values[1].Value == 20, "polling yielded a gone player's row")

	--> A player detached without the sweep having run yet: the Iter itself must filter the row.
	FireAs(Late, Client.Polled.Fire, 30)
	Late.Live = false
	FireAs(Second, Client.Polled.Fire, 40)

	local After = {}
	for _, Player, Value in Server.Polled.Iter() do
		table.insert(After, { Player = Player, Value = Value })
	end
	Expect(
		#After == 1 and After[1].Player == Second and After[1].Value == 40,
		"polling delivered a row for a player that was already gone"
	)
end)

RunClosure("Queued function calls from a departed player are not replayed", function()
	local First = NewPlayer("First")
	local Second = NewPlayer("Second")
	local Late = NewPlayer("Late")

	InvokeAs(First, 1)
	InvokeAs(Second, 2)
	Leave(First)

	--> Late leaves without firing PlayerRemoving, so the flush loop itself has to skip its row.
	InvokeAs(Late, 3)
	Late.Live = false

	local Called = {}
	Server.Ask.On(function(Player: any, Value: number): number
		table.insert(Called, { Player = Player, Value = Value })
		return Value
	end)
	task.wait(0.1)

	Expect(#Called == 1, `{#Called} queued calls reached the listener, expected 1`)
	Expect(
		#Called == 1 and Called[1].Player == Second and Called[1].Value == 2,
		"the queued call from the live player was not the one replayed"
	)
	--> Let the abandoned callers time out before the next spec starts.
	task.wait(1.1)
end)

return {}
