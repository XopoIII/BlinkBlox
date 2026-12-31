--!strict
--- Specs for hostile state packets and per-player cleanup on leave: a malformed id list, varint
--- or step span must be refused before it allocates or loops, and a player who leaves must not
--- leave delivery state behind.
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

local function NewPair(): (any, any, any)
	Built += 1
	local Tree = Isolated.Parse(`option RemoteScope = "STATE{Built}"\n{SCHEMA}`)
	local ServerPath, ClientPath =
		`../Network/StateInbound{Built}Server.luau`, `../Network/StateInbound{Built}Client.luau`
	fs.writeFile(ServerPath, Generator.Generate("Server", Tree))
	fs.writeFile(ClientPath, Generator.Generate("Client", Tree))
	local World = WorldModule.new()
	local Server = WorldModule.Load(World, ServerPath, "Server")
	local Client = WorldModule.Load(World, ClientPath, "Client")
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

local function HostilePacket(ChannelIndex: number, Bytes: { number }): buffer
	local Payload = buffer.create(#Bytes + 1)
	buffer.writeu8(Payload, 0, ChannelIndex)
	for Index, Byte in Bytes do
		buffer.writeu8(Payload, Index, Byte)
	end
	return Payload
end

local function RaisedWarning(World: any, Fragment: string): boolean
	for _, Message in World.Warnings do
		if string.find(Message, Fragment, 1, true) ~= nil then
			return true
		end
	end
	return false
end

RunClosure("State rejects a dense id list whose count no packet could carry", function()
	local _, _, World = NewPair()
	local Reliable = World.Children[`STATE{Built}_BLINK_RELIABLE_REMOTE`]

	-- State reliable channel is index 1 (Ping is 0); sections=1, set=1 (Fighters), op=4 (delta),
	-- escaped id header, count varint 1000000.
	local Before = os.clock()
	Reliable.OnClientEvent:Fire(HostilePacket(1, { 1, 1, 4, 255, 0xC0, 0x84, 0x3D, 0 }), {})
	local Elapsed = os.clock() - Before

	Expect(RaisedWarning(World, "state id list is malformed"), "a huge dense count is refused as malformed")
	Expect(Elapsed < 0.5, `a malformed count took {Elapsed}s instead of failing at once`)
end)

RunClosure("State rejects a bit-packed id list longer than the packet", function()
	local _, _, World = NewPair()
	local Reliable = World.Children[`STATE{Built}_BLINK_RELIABLE_REMOTE`]

	-- sections=1, set=1, op=4, escaped header, count=32, width=32, first id=1, no step bits.
	Reliable.OnClientEvent:Fire(HostilePacket(1, { 1, 1, 4, 255, 32, 32, 1 }), {})

	Expect(RaisedWarning(World, "state id list is malformed"), "step bits past the buffer are refused as malformed")
end)

RunClosure("State rejects an overlong or oversized varint", function()
	local _, _, World = NewPair()
	local Reliable = World.Children[`STATE{Built}_BLINK_RELIABLE_REMOTE`]

	-- Six continuation bytes cannot name a u32.
	Reliable.OnClientEvent:Fire(HostilePacket(1, { 1, 1, 4, 255, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01 }), {})
	Expect(RaisedWarning(World, "state varint is malformed"), "a sixth varint byte is refused")

	table.clear(World.Warnings)
	-- Five bytes whose top bits exceed 32 bits.
	Reliable.OnClientEvent:Fire(HostilePacket(1, { 1, 1, 4, 255, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F }), {})
	Expect(RaisedWarning(World, "state varint is malformed"), "a varint above 32 bits is refused")
end)

RunClosure("State rejects a hostile count on the unreliable Newest channel too", function()
	local _, _, World = NewPair()
	local Unreliable = World.Children[`STATE{Built}_BLINK_UNRELIABLE_REMOTE`]

	-- Unreliable state channel is index 0; set=2 (Scores), mask=1, seq=0, escaped id list,
	-- count varint 1000000.
	Unreliable.OnClientEvent:Fire(HostilePacket(0, { 2, 1, 0, 0, 255, 0xC0, 0x84, 0x3D, 0 }), {})
	Expect(RaisedWarning(World, "state id list is malformed"), "a huge dense count on Newest is refused")

	-- A packet that survives the id list but runs out of step bits is refused as well.
	Unreliable.OnClientEvent:Fire(HostilePacket(0, { 2, 1, 0, 0, 255, 2, 32, 1 }), {})
	Expect(RaisedWarning(World, "state id list is malformed"), "missing step bits on Newest are refused")
end)

RunClosure("A malformed state packet leaves a healthy client working", function()
	local Server, Client, World = NewPair()
	local Reliable = World.Children[`STATE{Built}_BLINK_RELIABLE_REMOTE`]

	Reliable.OnClientEvent:Fire(HostilePacket(1, { 1, 1, 4, 255, 0xC0, 0x84, 0x3D, 0 }), {})
	Expect(RaisedWarning(World, "state id list is malformed"), "the hostile packet is dropped")

	Server.Scores.Add(5, { Points = 77, Tag = "ok" })
	Step(Server)
	Expect(Client.Scores.Get(5) ~= nil and Client.Scores.Get(5).Points == 77, "the next honest update still arrives")
end)

RunClosure("State frees per-player delivery state when a player leaves", function()
	local Server, Client, World = NewPair()
	local Reliable = World.Children[`STATE{Built}_BLINK_RELIABLE_REMOTE`]
	Server.Scores.Add(1, { Points = 10, Tag = "a" })
	Step(Server)
	Expect(Client.Scores.Get(1) ~= nil and Client.Scores.Get(1).Tag == "a", "the ready player holds the record")

	-- The player leaves: the server clears the ready flag, per-player Sent mirrors and audiences.
	for Index, Player in World.Players do
		if Player == Shared.Player then
			table.remove(World.Players, Index)
			break
		end
	end
	World.PlayerRemoving:Fire(Shared.Player)

	local BeforeLeaveFlush = #Reliable.SentTo
	Server.Scores.Update(1, { Points = 20, Tag = "b" })
	Step(Server)
	Expect(#Reliable.SentTo == BeforeLeaveFlush, "nothing is sent to a player who has left")
	Expect(#World.Warnings == 0, "a flush after a leave raises no warning")

	-- The same player comes back: no stale per-player mirror survives, so the record is sent again.
	table.insert(World.Players, Shared.Player)
	local Ready = buffer.create(1)
	buffer.writeu8(Ready, 0, 1) -- Ping is index 0; State reliable channel is index 1
	Reliable.OnServerEvent:Fire(Shared.Player, Ready, {})
	Step(Server)
	Expect(
		Client.Scores.Get(1) ~= nil and Client.Scores.Get(1).Points == 20,
		"the rejoined player gets the current record"
	)
	Expect(#World.Warnings == 0, "rejoining raises no warning")
end)
