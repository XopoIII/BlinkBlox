--!strict
--- Specs for `Concurrency` on Async events: how many Async listener deliveries one player may have
--- in flight at once. Rate bounds how often events start; a listener that waits can still pile up
--- without this, exactly as a function's calls can.
local Assertions = require("./Assertions")
local Harness = require("./Harness")
local Isolated = require("./Isolated")
local Shared = require("./Shared")
local task = require("@lune/task")

local RunClosure = Assertions.RunClosure

local SCHEMA = [[
event Work {
    From: Client,
    Type: Reliable,
    Call: SingleAsync,
    Concurrency: 2,
    Data: u8
}

event Fanout {
    From: Client,
    Type: Reliable,
    Call: ManyAsync,
    Concurrency: 1,
    Data: u8
}

event UnreliableWork {
    From: Client,
    Type: Unreliable,
    Call: SingleAsync,
    Concurrency: 1,
    Data: u8
}
]]

local Pair = Isolated.Build(Isolated.Parse(SCHEMA), "EVENTCONCURRENCY")
local Server = Pair.Server
local Client = Pair.Client

local function Expect(Condition: boolean, Message: string)
	if not Condition then
		Harness.ErrorPrint(Message)
	end
end

local function Send(Fire: (...any) -> (), ...: any)
	table.clear(Pair.Sent)
	table.clear(Pair.SentUnreliable)
	Fire(...)
	Client.StepReplication()
	for _, Packet in Pair.Sent do
		Pair.Feed(true, Packet.Buffer, Packet.Instances)
	end
	for _, Packet in Pair.SentUnreliable do
		Pair.Feed(false, Packet.Buffer, Packet.Instances)
	end
	task.wait(0.02)
end

RunClosure("An Async event runs at most its Concurrency per player at once", function()
	Shared.SetPlayerInGame(true)
	Shared.AdvanceClock(10)
	Shared.DrainWarnings()

	local Active, MaxActive, Finished = 0, 0, 0
	local Open = false
	local Disconnect = Server.Work.On(function(_Player: any, _Value: number)
		Active += 1
		if Active > MaxActive then
			MaxActive = Active
		end
		while not Open do
			task.wait()
		end
		Active -= 1
		Finished += 1
	end)

	for Value = 1, 4 do
		Send(Client.Work.Fire, Value)
	end
	task.wait(0.1)
	Expect(Active == 2, `{Active} callbacks active, expected 2`)
	Expect(MaxActive == 2, `max active {MaxActive}, expected 2`)

	Open = true
	task.wait(0.1)
	Expect(Finished == 2, `{Finished} callbacks finished, expected 2`)

	--> Both slots came back, so two more are accepted and run.
	for Value = 5, 6 do
		Send(Client.Work.Fire, Value)
	end
	task.wait(0.1)
	Expect(Finished == 4, `{Finished} callbacks finished after refilling, expected 4`)

	Disconnect()
	Shared.DrainWarnings()
end)

RunClosure("A ManyAsync delivery holds its slot until every listener finishes", function()
	Shared.SetPlayerInGame(true)
	Shared.AdvanceClock(10)
	Shared.DrainWarnings()

	local OpenFirst, OpenSecond = false, false
	local FirstSeen, SecondSeen = {}, {}
	local DisconnectFirst = Server.Fanout.On(function(_Player: any, Value: number)
		table.insert(FirstSeen, Value)
		while not OpenFirst do
			task.wait()
		end
	end)
	local DisconnectSecond = Server.Fanout.On(function(_Player: any, Value: number)
		table.insert(SecondSeen, Value)
		while not OpenSecond do
			task.wait()
		end
	end)

	Send(Client.Fanout.Fire, 1)
	task.wait(0.1)
	Expect(#FirstSeen == 1 and #SecondSeen == 1, "the first delivery did not reach both listeners")

	--> The slot is still held by the first delivery while both listeners wait.
	Send(Client.Fanout.Fire, 2)
	task.wait(0.05)
	Expect(#FirstSeen == 1 and #SecondSeen == 1, "a second delivery entered while the first was running")

	--> Finishing one listener is not enough: the other still holds the event's slot.
	OpenFirst = true
	task.wait(0.1)
	Send(Client.Fanout.Fire, 3)
	task.wait(0.05)
	Expect(#FirstSeen == 1 and #SecondSeen == 1, "the slot was released before every listener finished")

	OpenSecond = true
	task.wait(0.1)
	Send(Client.Fanout.Fire, 4)
	task.wait(0.1)
	Expect(FirstSeen[2] == 4 and SecondSeen[2] == 4, "the slot was not released after both listeners finished")

	DisconnectFirst()
	DisconnectSecond()
	Shared.DrainWarnings()
end)

RunClosure("Reliable and unreliable events use separate concurrency slots", function()
	Shared.SetPlayerInGame(true)
	Shared.AdvanceClock(10)
	Shared.DrainWarnings()

	local Open = false
	local Entered = {}
	local DisconnectWork = Server.Work.On(function(_Player: any, Value: number)
		table.insert(Entered, { Kind = "work", Value = Value })
		while not Open do
			task.wait()
		end
	end)
	local DisconnectUnreliable = Server.UnreliableWork.On(function(_Player: any, Value: number)
		table.insert(Entered, { Kind = "unreliable", Value = Value })
	end)

	--> Reliable and unreliable event indices both start at 0; their slots must not collide.
	Send(Client.Work.Fire, 1)
	Send(Client.Work.Fire, 2)
	Send(Client.UnreliableWork.Fire, 3)
	task.wait(0.1)

	local Unreliable = 0
	for _, Entry in Entered do
		if Entry.Kind == "unreliable" and Entry.Value == 3 then
			Unreliable += 1
		end
	end
	Expect(Unreliable == 1, "a full reliable concurrency slot blocked an unreliable event")

	Open = true
	task.wait(0.1)
	DisconnectWork()
	DisconnectUnreliable()
	Shared.DrainWarnings()
end)

return {}
