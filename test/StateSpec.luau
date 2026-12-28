--!strict
--- Specs for `state`: server-owned record sets, field deltas and audiences, driven through the
--- generated server and client modules over mocked remotes.
local Assertions = require("./Assertions")
local Generator = require("@compiler/Generator")
local Isolated = require("./Isolated")
local Shared = require("./Shared")
local WorldModule = require("./World")
local fs = require("@lune/fs")

local RunClosure = Assertions.RunClosure

local SCHEMA = [[
option StateBytesPerSecond = 1024

state Fighters {
	KeyBy: Team,
	Record: struct {
		Name: string(1..20),
		Team: enum { "red", "blue" },
		Hp: u8(0..100)
	}
}

state Scores {
	Newest: { Points: 1000000 },
	Record: struct {
		Points: u16(0..1000),
		Tag: string(1..8)
	}
}

event Ping {
	From: Server,
	Type: Reliable,
	Call: SingleSync,
	Data: u8
}
]]

local Built = 0

local function NewPair(Ready: boolean?): (any, any, any)
	Built += 1
	local Tree = Isolated.Parse(`option RemoteScope = "STATE{Built}"\n{SCHEMA}`)
	local ServerPath, ClientPath = `../Network/StateSpec{Built}Server.luau`, `../Network/StateSpec{Built}Client.luau`
	fs.writeFile(ServerPath, Generator.Generate("Server", Tree))
	fs.writeFile(ClientPath, Generator.Generate("Client", Tree))
	local World = WorldModule.new()
	local Server = WorldModule.Load(World, ServerPath, "Server")
	local Client = if Ready == false then nil else WorldModule.Load(World, ClientPath, "Client")
	return Server, Client, World
end

local function Step(Server: any)
	Server.StepReplication()
end

local function Expect(Condition: any, Message: string)
	if not Condition then
		error(Message, 2)
	end
end

RunClosure("State add, delta update, remove and clear", function()
	local Server, Client, _World = NewPair()
	local Added, Changed, Removed = {}, {}, {}
	Client.Fighters.OnAdded(function(Id, Record)
		table.insert(Added, { Id, Record.Name, Record.Hp })
	end)
	Client.Fighters.OnChanged(function(Id, Record, Old)
		table.insert(Changed, { Id, Old.Hp, Record.Hp })
	end)
	Client.Fighters.OnRemoved(function(Id, Cause)
		table.insert(Removed, { Id, Cause })
	end)

	Server.Fighters.Audience("red", {})
	Server.Fighters.Add(7, { Name = "Ann", Team = "red", Hp = 50 })
	Step(Server)
	Expect(#Added == 0, "an unaudienced key reaches nobody")

	Server.Fighters.Audience("red", { Shared.Player })
	Step(Server)
	Expect(#Added == 1 and Added[1][1] == 7 and Added[1][3] == 50, "a record reaches its audience")
	Expect(Client.Fighters.Get(7).Hp == 50, "client holds the record")

	Server.Fighters.Update(7, { Name = "Ann", Team = "red", Hp = 40 })
	Step(Server)
	Expect(#Changed == 1 and Changed[1][2] == 50 and Changed[1][3] == 40, "a delta reports old and new")
	Expect(Client.Fighters.Get(7).Hp == 40, "client applied the delta")

	Server.Fighters.Update(7, { Name = "Ann", Team = "red", Hp = 40 })
	Step(Server)
	Expect(#Changed == 1, "an unchanged record sends nothing")

	Server.Fighters.Remove(7)
	Step(Server)
	Expect(#Removed == 1 and Removed[1][1] == 7, "remove reaches the client")
	Expect(Client.Fighters.Get(7) == nil, "removed from the mirror")

	Server.Fighters.Add(1, { Name = "A", Team = "red", Hp = 1 })
	Step(Server)
	Server.Fighters.Clear()
	Step(Server)
	Expect(Client.Fighters.Get(1) == nil and #Removed == 2, "clear removes visible records")
end)

RunClosure("State keyed audience and key changes", function()
	local Server, Client, _World = NewPair()
	local Events = {}
	Client.Fighters.OnAdded(function(Id, Record)
		table.insert(Events, `add {Id} {Record.Team}`)
	end)
	Client.Fighters.OnChanged(function(Id, Record)
		table.insert(Events, `change {Id} {Record.Team}`)
	end)
	Client.Fighters.OnRemoved(function(Id)
		table.insert(Events, `remove {Id}`)
	end)

	local Player = Shared.Player
	Server.Fighters.Audience("red", { Player })
	Server.Fighters.Add(3, { Name = "Kid", Team = "red", Hp = 10 })
	Step(Server)
	Expect(table.concat(Events, ",") == "add 3 red", "added to the visible key")

	Server.Fighters.Audience("blue", { Player })
	Server.Fighters.Audience("red", {})
	Step(Server)
	Expect(table.concat(Events, ",") == "add 3 red,remove 3", "leaving an audience removes")

	Server.Fighters.Audience("red", { Player })
	Server.Fighters.Audience("blue", {})
	Step(Server)
	Expect(table.concat(Events, ",") == "add 3 red,remove 3,add 3 red", "gaining an audience adds")

	Server.Fighters.Audience("blue", { Player })
	Step(Server)
	Server.Fighters.Update(3, { Name = "Kid", Team = "blue", Hp = 10 })
	Step(Server)
	Expect(
		table.concat(Events, ",") == "add 3 red,remove 3,add 3 red,change 3 blue",
		"a key change moves between audiences"
	)
	Server.Fighters.Audience("red", {})
	Step(Server)
	Expect(
		table.concat(Events, ",") == "add 3 red,remove 3,add 3 red,change 3 blue",
		"losing the old audience after a move keeps the record"
	)
	Server.Fighters.Audience("blue", {})
	Step(Server)
	Expect(
		table.concat(Events, ",") == "add 3 red,remove 3,add 3 red,change 3 blue,remove 3",
		"losing the last audience removes the record"
	)
end)

RunClosure("State unkeyed set reaches everyone and late clients get the backlog", function()
	local Server, _Client, World = NewPair(false)
	Server.Scores.Add(1, { Points = 10, Tag = "a" })
	Server.Scores.Add(2, { Points = 20, Tag = "b" })
	Step(Server)

	local Client = WorldModule.Load(World, `../Network/StateSpec{Built}Client.luau`, "Client")
	local Seen = {}
	Client.Scores.OnAdded(function(Id, Record)
		Seen[Id] = Record.Points
	end)
	Step(Server)
	Expect(Seen[1] == 10 and Seen[2] == 20, "a joining client receives every record")

	Server.Scores.Update(2, { Points = 25, Tag = "b" })
	Step(Server)
	Expect(Client.Scores.Get(2).Points == 25, "updates arrive after the backlog")
end)

RunClosure("State budget spreads a backlog across flushes without losing anything", function()
	local Server, Client = NewPair()
	local Seen = 0
	Client.Scores.OnAdded(function()
		Seen += 1
	end)
	for Index = 1, 200 do
		Server.Scores.Add(Index, { Points = Index, Tag = "t" .. Index })
	end

	local Flushes = 1
	Step(Server)
	Expect(Seen > 0 and Seen < 200, "the first flush sends only what the budget allows")
	while Seen < 200 and Flushes < 20 do
		Step(Server)
		Flushes += 1
	end
	Expect(Seen == 200, "later flushes deliver the rest")
	Expect(Flushes > 1, "the backlog took more than one flush")
end)

RunClosure("Groups hold players and serve as state audiences", function()
	local Server, Client = NewPair()
	local Group = Server.Group()
	Group:Add(Shared.Player)
	Expect(Group:Has(Shared.Player), "Has sees an added player")
	Expect(#Group == 1, "a group is a list of its members")
	local Added = false
	Client.Fighters.OnAdded(function()
		Added = true
	end)
	Server.Fighters.Audience("red", Group)
	Server.Fighters.Add(1, { Name = "G", Team = "red", Hp = 10 })
	Step(Server)
	Expect(Added, "a group works as an audience")
	Group:Remove(Shared.Player)
	Expect(not Group:Has(Shared.Player) and #Group == 0, "Remove takes a player out")
end)

RunClosure("State shares the reliable packet with events and creates no state remote", function()
	local Server, Client, World = NewPair()
	local Added = 0
	Client.Scores.OnAdded(function()
		Added += 1
	end)
	local Reliable = World.Children[`STATE{Built}_BLINK_RELIABLE_REMOTE`]
	local Before = #Reliable.Sent
	Server.Ping.Fire(Shared.Player, 7)
	Server.Scores.Add(1, { Points = 10, Tag = "a" })
	Step(Server)
	Expect(Added == 1, "the state record reached the client")
	Expect(#Reliable.Sent == Before + 1, "the event and the state section travelled in one reliable packet")
	Expect(#World.Created == 2, "only the two common remotes were created")
	Expect(World.Children[`STATE{Built}_BLINK_STATE_REMOTE`] == nil, "no state remote exists")
end)

RunClosure("State Newest fields update over the shared unreliable batch", function()
	local Server, Client = NewPair()
	Server.Scores.Add(1, { Points = 10, Tag = "a" })
	Step(Server)
	Expect(Client.Scores.Get(1).Points == 10, "the initial record arrives")
	Server.Scores.Update(1, { Points = 25, Tag = "a" })
	Step(Server)
	Expect(Client.Scores.Get(1).Points == 25, "a newest-only change arrives over the unreliable channel")
end)

RunClosure("State service indices count against channel capacity", function()
	local Reliable = {}
	for Index = 1, 255 do
		table.insert(Reliable, "event R" .. Index .. " { From: Server, Type: Reliable, Call: SingleSync, Data: u8 }")
	end
	table.insert(Reliable, "state S { Record: struct { A: u8 } }")
	local Ok, Thrown = pcall(Isolated.Parse, table.concat(Reliable, "\n"))
	Expect(
		not Ok and string.find(tostring(Thrown), "[E3030]", 1, true) ~= nil,
		"a full reliable channel refuses the state slot"
	)

	local Unreliable = {}
	for Index = 1, 255 do
		table.insert(
			Unreliable,
			"event U" .. Index .. " { From: Server, Type: Unreliable, Call: SingleSync, Data: u8 }"
		)
	end
	table.insert(Unreliable, "state S { Newest: { A: 10 }, Record: struct { A: u8 } }")
	Ok, Thrown = pcall(Isolated.Parse, table.concat(Unreliable, "\n"))
	Expect(
		not Ok and string.find(tostring(Thrown), "[E3030]", 1, true) ~= nil,
		"a full unreliable channel refuses the newest slot"
	)
end)

RunClosure("State handles thousands of records under a small budget", function()
	local Server, Client = NewPair()
	local Seen = 0
	Client.Scores.OnAdded(function()
		Seen += 1
	end)
	for Index = 1, 2000 do
		Server.Scores.Add(Index, { Points = Index % 1000, Tag = "t" .. (Index % 90) })
	end
	local Flushes = 0
	repeat
		Step(Server)
		Flushes += 1
	until Seen >= 2000 or Flushes >= 100
	Expect(Seen == 2000, "every record arrives under the budget")
	Expect(Flushes > 5, "delivery was spread across many flushes")
	Expect(Client.Scores.Get(2000).Tag == "t20", "the last record carries its value")
end)

RunClosure("State validates records at the call", function()
	local Server = NewPair()
	Server.Fighters.Audience("red", { Shared.Player })
	Server.Fighters.Add(1, { Name = "A", Team = "red", Hp = 5 })
	local Ok = pcall(function()
		Server.Fighters.Add(2, { Name = "B", Team = "red", Hp = 500 })
	end)
	Expect(not Ok, "a value outside its range is refused")
	local Again = pcall(function()
		Server.Fighters.Add(1, { Name = "A", Team = "red", Hp = 5 })
	end)
	Expect(not Again, "a duplicate id is refused")
	local Missing = pcall(function()
		Server.Fighters.Update(9, { Name = "A", Team = "red", Hp = 5 })
	end)
	Expect(not Missing, "updating a missing record is refused")
end)

RunClosure("State shared deltas skip unready joining players until they report ready", function()
	local Server, Client, World = NewPair()
	local Reliable = World.Children[`STATE{Built}_BLINK_RELIABLE_REMOTE`]
	local Unreliable = World.Children[`STATE{Built}_BLINK_UNRELIABLE_REMOTE`]

	Server.Scores.Add(1, { Points = 10, Tag = "a" })
	Step(Server)
	Expect(Client.Scores.Get(1).Tag == "a", "ready player receives initial record")

	-- A second player joins Players:GetPlayers() before sending StateReady.
	local JoiningParent = { Name = "Players" }
	local Joining = newproxy(true)
	local Meta = getmetatable(Joining)
	Meta.__tostring = function()
		return "Joining"
	end
	Meta.__index = function(_self, Key: string)
		if Key == "Parent" then
			return JoiningParent
		elseif Key == "Name" then
			return "Joining"
		elseif Key == "IsDescendantOf" then
			return function()
				return true
			end
		end
		return nil
	end
	table.insert(World.Players, Joining)

	local BeforeReliable = #Reliable.SentTo
	local BeforeUnreliable = #Unreliable.SentTo
	Server.Scores.Update(1, { Points = 25, Tag = "b" })
	Step(Server)

	Expect(Client.Scores.Get(1).Tag == "b" and Client.Scores.Get(1).Points == 25, "ready player receives delta")
	Expect(#Reliable.SentTo == BeforeReliable + 1, "reliable delta went out once")
	Expect(Reliable.SentTo[#Reliable.SentTo].Player == Shared.Player, "reliable delta targeted only the ready player")
	Expect(#Unreliable.SentTo == BeforeUnreliable + 1, "unreliable newest update went out once")
	Expect(
		Unreliable.SentTo[#Unreliable.SentTo].Player == Shared.Player,
		"unreliable newest update targeted only the ready player"
	)

	-- Once the joining player sends StateReady, everyone is ready and the full snapshot broadcasts.
	local ReadyPacket = buffer.create(1)
	buffer.writeu8(ReadyPacket, 0, 1) -- Ping is index 0; State reliable channel is index 1
	Reliable.OnServerEvent:Fire(Joining, ReadyPacket, {})
	local BeforeReady = #Reliable.SentTo
	Step(Server)
	Expect(#Reliable.SentTo == BeforeReady + 1, "snapshot sent after second player became ready")
	Expect(Reliable.SentTo[#Reliable.SentTo].Player == nil, "all-ready flush uses shared broadcast again")
	Expect(#World.Warnings == 0, "no warnings raised")
end)

RunClosure("State delta clears optional fields back to nil", function()
	Built += 1
	local OptSchema = `option RemoteScope = "STATE{Built}"\noption StateBytesPerSecond = 1024\n`
		.. [[
state Jobs {
	Newest: { Progress: 1000000 },
	Record: struct {
		Label: string(1..32)?,
		Slot: u8(0..255)?,
		Progress: u8(0..100)?
	}
}
]]
	local Tree = Isolated.Parse(OptSchema)
	local ServerPath, ClientPath = `../Network/StateSpec{Built}Server.luau`, `../Network/StateSpec{Built}Client.luau`
	fs.writeFile(ServerPath, Generator.Generate("Server", Tree))
	fs.writeFile(ClientPath, Generator.Generate("Client", Tree))
	local World = WorldModule.new()
	local Server = WorldModule.Load(World, ServerPath, "Server")
	local Client = WorldModule.Load(World, ClientPath, "Client")

	local Changes = {}
	Client.Jobs.OnChanged(function(Id, Record, Old)
		table.insert(Changes, {
			id = Id,
			oldLabel = Old.Label,
			newLabel = Record.Label,
			oldSlot = Old.Slot,
			newSlot = Record.Slot,
			oldProgress = Old.Progress,
			newProgress = Record.Progress,
		})
	end)

	Server.Jobs.Add(1, { Label = "meal", Slot = 3, Progress = 50 })
	Step(Server)
	local Got = Client.Jobs.Get(1)
	Expect(Got.Label == "meal" and Got.Slot == 3 and Got.Progress == 50, "initial optional values arrive")
	table.clear(Changes)

	-- Clearing reliable optional fields to nil must wipe them on the client record.
	Server.Jobs.Update(1, { Label = nil, Slot = nil, Progress = 50 })
	Step(Server)
	Got = Client.Jobs.Get(1)
	Expect(Got.Label == nil, "reliable optional string cleared to nil")
	Expect(Got.Slot == nil, "reliable optional u8 cleared to nil")
	Expect(Got.Progress == 50, "unchanged newest field stays intact")
	Expect(#Changes == 1, "OnChanged fired once for reliable optional clear")
	Expect(Changes[1].oldLabel == "meal" and Changes[1].newLabel == nil, "OnChanged saw meal -> nil")
	Expect(Changes[1].oldSlot == 3 and Changes[1].newSlot == nil, "OnChanged saw 3 -> nil")

	-- Clearing unreliable Newest optional field to nil must wipe it too.
	Server.Jobs.Update(1, { Label = nil, Slot = nil, Progress = nil })
	Step(Server)
	Got = Client.Jobs.Get(1)
	Expect(Got.Progress == nil, "newest optional u8 cleared to nil")
	Expect(#Changes == 2, "OnChanged fired for newest optional clear")
	Expect(Changes[2].oldProgress == 50 and Changes[2].newProgress == nil, "OnChanged saw 50 -> nil")

	-- Setting optional fields back after nil works cleanly.
	Server.Jobs.Update(1, { Label = "second", Slot = 7, Progress = 10 })
	Step(Server)
	Got = Client.Jobs.Get(1)
	Expect(Got.Label == "second" and Got.Slot == 7 and Got.Progress == 10, "optional fields can be set again after nil")
	Expect(#World.Warnings == 0, "no warnings raised")
end)
