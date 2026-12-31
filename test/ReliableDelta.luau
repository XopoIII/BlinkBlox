--!strict
--- Specs for `option ReliableDelta`: reliable client packets gain a one-byte mode and may
--- travel as XOR against the previous packet or as XOR plus a transposed payload matrix.
local Assertions = require("./Assertions")
local Isolated = require("./Isolated")
local Signature = require("@compiler/Modules/Signature")
local StreamSupport = require("./StreamSupport")

local Expect = StreamSupport.Expect
local RunClosure = Assertions.RunClosure

local Built = 0

local function Build(Schema: string, Extra: string?): Isolated.Pair
	Built += 1
	return Isolated.Build(Isolated.Parse((Extra or "") .. "\n" .. Schema), `DELTA{Built}`)
end

local function Flush(Pair: Isolated.Pair): { Isolated.Packet }
	local Start = #Pair.Sent
	Pair.Client.StepReplication()
	return { table.unpack(Pair.Sent, Start + 1) }
end

local function Mode(Packet: Isolated.Packet): number
	return buffer.readu8(Packet.Buffer, 0)
end

--- Fires 200 events into one frame's batch and returns the packets sent at flush.
local function FireMany(Pair: Isolated.Pair, Name: string, Count: number, Make: (number) -> any): { Isolated.Packet }
	for Index = 1, Count do
		Pair.Client[Name].Fire(Make(Index))
	end
	return Flush(Pair)
end

local BASE = [[
option MaxPacketSize = 1048576
option MaxEventsPerPacket = 4096
option InboundBytesPerSecond = 1073741824
option InboundBurst = 1073741824

event Values { From: Client, Type: Reliable, Call: SingleSync, Data: u8[] }
event Flags { From: Client, Type: Reliable, Call: SingleSync, Data: boolean[] }
event Text { From: Client, Type: Reliable, Call: SingleSync, Data: string(0..32)[] }

struct Row {
	A: u32,
	B: u32
}

event Rows { From: Client, Type: Reliable, Call: SingleSync, Data: Row[] }
]]

local function U8Values(Frame: number, Count: number): { number }
	local Values = table.create(Count)
	for Index = 1, Count do
		Values[Index] = (Frame + Index * 3) % 251
	end
	return Values
end

local function Rows(Frame: number, Count: number): { any }
	local Values = table.create(Count)
	for Index = 1, Count do
		Values[Index] = { A = Index * 100 + Frame, B = Frame * 1000 + Index }
	end
	return Values
end

local function Template(Frame: number, Index: number): { string }
	local Values = table.create(20)
	for Slot = 1, 20 do
		Values[Slot] = `abcdefghijklmno{Index % 10}{Frame % 10}`
	end
	return Values
end

RunClosure("Off is the old wire, Auto adds a mode byte and round-trips", function()
	local Plain = Build(BASE)
	local Delta = Build(BASE, 'option ReliableDelta = "Auto"')

	local PlainHeard, DeltaHeard = 0, 0
	local PlainLast, DeltaLast = 0, 0
	Plain.Server.Values.On(function(_Player, Value)
		PlainHeard += 1
		PlainLast = Value[#Value]
	end)
	Delta.Server.Values.On(function(_Player, Value)
		DeltaHeard += 1
		DeltaLast = Value[#Value]
	end)

	for Frame = 1, 3 do
		local Values = U8Values(Frame, 200)
		local PlainPackets = FireMany(Plain, "Values", 200, function()
			return Values
		end)
		assert(#PlainPackets == 1, "Off must still send one packet")
		assert(buffer.readu8(PlainPackets[1].Buffer, 0) == 255, "Off must keep the run header")
		Plain.Feed(true, PlainPackets[1].Buffer, PlainPackets[1].Instances)
		assert(PlainLast == Values[#Values], `Off frame {Frame}: got {PlainLast}, expected {Values[#Values]}`)

		local DeltaPackets = FireMany(Delta, "Values", 200, function()
			return Values
		end)
		assert(#DeltaPackets == 1, "Auto must send one packet")
		assert(buffer.len(DeltaPackets[1].Buffer) == buffer.len(PlainPackets[1].Buffer) + 1, "Auto adds one mode byte")
		assert(Mode(DeltaPackets[1]) == (if Frame == 1 then 0 else 3), "Auto values: raw then transposed subtract")
		Delta.Feed(true, DeltaPackets[1].Buffer, DeltaPackets[1].Instances)
		assert(DeltaLast == Values[#Values], `Auto frame {Frame}: got {DeltaLast}, expected {Values[#Values]}`)
	end

	assert(PlainHeard == 600 and DeltaHeard == 600, `heard plain {PlainHeard}/600, delta {DeltaHeard}/600`)
end)

RunClosure("Fixed-width structs transpose on Auto", function()
	local Pair = Build(BASE, 'option ReliableDelta = "Auto"')
	local Heard = {}
	Pair.Server.Rows.On(function(_Player, Value)
		Heard[#Heard + 1] = `{Value[1].A}:{Value[#Value].B}`
	end)

	for Frame = 1, 3 do
		local Packets = FireMany(Pair, "Rows", 200, function()
			return Rows(Frame, 200)
		end)
		assert(#Packets == 1, "expected one packet per frame")
		local ExpectedMode = if Frame == 1 then 0 else 3
		assert(Mode(Packets[1]) == ExpectedMode, `frame {Frame}: mode {Mode(Packets[1])}, expected {ExpectedMode}`)
		Pair.Feed(true, Packets[1].Buffer, Packets[1].Instances)
	end

	assert(#Heard == 600, `heard {#Heard}/600`)
	Expect("transposed rows", { Heard[1], Heard[200], Heard[201], Heard[400], Heard[600] }, {
		"101:1200",
		"101:1200",
		"102:2200",
		"102:2200",
		"103:3200",
	})
end)

RunClosure("Bit-packed boolean arrays transpose when fixed-width", function()
	local Pair = Build(BASE, 'option ReliableDelta = "Auto"')
	local Count = 0
	Pair.Server.Flags.On(function(_Player, Value)
		Count += 1
		assert(#Value == 64 and Value[1] == true and Value[64] == false, "boolean array changed")
	end)

	local Flags = table.create(64)
	for Index = 1, 64 do
		Flags[Index] = Index % 2 == 1
	end

	for Frame = 1, 3 do
		for _ = 1, 200 do
			Pair.Client.Flags.Fire(Flags)
		end
		local Packets = Flush(Pair)
		local ExpectedMode = if Frame == 1 then 0 else 2
		assert(Mode(Packets[1]) == ExpectedMode, `mode {Mode(Packets[1])}, expected {ExpectedMode}`)
		Pair.Feed(true, Packets[1].Buffer, Packets[1].Instances)
	end
	assert(Count == 600, `received {Count}/600`)
end)

RunClosure("Text: static XORs, changing repeated templates transpose, random text stays raw", function()
	local Static = Build(BASE, 'option ReliableDelta = "Auto"')
	local StaticHeard = 0
	Static.Server.Text.On(function(_Player, Value)
		StaticHeard += 1
		assert(#Value == 20 and Value[1] == "abcdefghijklmno00", "static text changed")
	end)
	for Frame = 1, 3 do
		for _ = 1, 200 do
			Static.Client.Text.Fire(Template(0, 0))
		end
		local Packets = Flush(Static)
		local ExpectedMode = if Frame == 1 then 0 else 1
		assert(Mode(Packets[1]) == ExpectedMode, `static text mode {Mode(Packets[1])}`)
		Static.Feed(true, Packets[1].Buffer, Packets[1].Instances)
	end
	assert(StaticHeard == 600, `static text heard {StaticHeard}/600`)

	local Moving = Build(BASE, 'option ReliableDelta = "Auto"')
	local MovingHeard = {}
	Moving.Server.Text.On(function(_Player, Value)
		table.insert(MovingHeard, Value[20])
	end)
	for Frame = 0, 2 do
		for Index = 1, 200 do
			Moving.Client.Text.Fire(Template(Frame, Index))
		end
		local Packets = Flush(Moving)
		local ExpectedMode = if Frame == 0 then 0 else 3
		assert(Mode(Packets[1]) == ExpectedMode, `moving template mode {Mode(Packets[1])}, expected {ExpectedMode}`)
		Moving.Feed(true, Packets[1].Buffer, Packets[1].Instances)
	end
	assert(MovingHeard[1] == "abcdefghijklmno10" and MovingHeard[400] == "abcdefghijklmno01", "template values changed")
	assert(MovingHeard[600] == "abcdefghijklmno02", "last template value wrong")

	local Random = Build(BASE, 'option ReliableDelta = "Auto"')
	local RandomHeard = 0
	Random.Server.Text.On(function(_Player, Value)
		RandomHeard += 1
		assert(#Value == 2 and #Value[1] == 16 and #Value[2] == 16, "random text changed")
	end)
	for Frame = 0, 2 do
		for Index = 1, 200 do
			local A = string.rep(string.char(65 + (Index + Frame) % 26), 16)
			local B = string.rep(string.char(97 + (Index * 7 + Frame * 3) % 26), 16)
			Random.Client.Text.Fire({ A, B })
		end
		local Packets = Flush(Random)
		assert(Mode(Packets[1]) == 0, `random text mode {Mode(Packets[1])}, expected raw`)
		Random.Feed(true, Packets[1].Buffer, Packets[1].Instances)
	end
	assert(RandomHeard == 600, `random text heard {RandomHeard}/600`)
end)

RunClosure("A size change falls back to raw, then delta resumes", function()
	local Pair = Build(BASE, 'option ReliableDelta = "Auto"')
	local Heard = 0
	Pair.Server.Values.On(function()
		Heard += 1
	end)

	local Counts = { 200, 200, 199, 200, 200 }
	local Modes = { 0, 3, 0, 0, 3 }
	for Frame, Count in Counts do
		local Packets = FireMany(Pair, "Values", Count, function()
			return U8Values(Frame, 200)
		end)
		assert(Mode(Packets[1]) == Modes[Frame], `frame {Frame}: mode {Mode(Packets[1])}, expected {Modes[Frame]}`)
		Pair.Feed(true, Packets[1].Buffer, Packets[1].Instances)
	end
	assert(Heard == 999, `heard {Heard}/999`)
end)

RunClosure("A malformed mode is dropped without poisoning the next packet", function()
	local Pair = Build(BASE, 'option ReliableDelta = "Auto"')
	local Heard = {}
	Pair.Server.Values.On(function(_Player, Value)
		table.insert(Heard, Value[#Value])
	end)

	local First = FireMany(Pair, "Values", 200, function()
		return U8Values(1, 200)
	end)[1]
	Pair.Feed(true, First.Buffer, First.Instances)

	local Second = FireMany(Pair, "Values", 200, function()
		return U8Values(2, 200)
	end)[1]
	assert(Mode(Second) == 3, "second packet must be transposed subtract for the malformed test to mean anything")
	local Broken = buffer.create(buffer.len(Second.Buffer))
	buffer.copy(Broken, 0, Second.Buffer, 0, buffer.len(Second.Buffer))
	buffer.writeu8(Broken, 0, 9)
	Pair.Feed(true, Broken, Second.Instances)

	Pair.Feed(true, Second.Buffer, Second.Instances)
	assert(#Heard == 400, `heard {#Heard}/400, the malformed packet must not reach a listener`)
	Expect("valid packets around a malformed one", { Heard[1], Heard[200], Heard[201], Heard[400] }, {
		U8Values(1, 200)[200],
		U8Values(1, 200)[200],
		U8Values(2, 200)[200],
		U8Values(2, 200)[200],
	})
end)

RunClosure("Xor and Transpose modes are explicit, invalid values are rejected", function()
	local Xor = Build(BASE, 'option ReliableDelta = "Xor"')
	for Frame = 1, 2 do
		local Packet = FireMany(Xor, "Text", 200, function()
			return Template(0, 0)
		end)[1]
		assert(Mode(Packet) == (if Frame == 1 then 0 else 1), "Xor mode must use XOR even for text")
		Xor.Feed(true, Packet.Buffer, Packet.Instances)
	end

	local Transpose = Build(BASE, 'option ReliableDelta = "Transpose"')
	local Heard = 0
	Transpose.Server.Rows.On(function()
		Heard += 1
	end)
	for Frame = 1, 2 do
		local Packet = FireMany(Transpose, "Rows", 200, function()
			return Rows(Frame, 200)
		end)[1]
		assert(Mode(Packet) == (if Frame == 1 then 0 else 2), "Transpose mode must transpose eligible rows")
		Transpose.Feed(true, Packet.Buffer, Packet.Instances)
	end
	assert(Heard == 400, `transposed rows not delivered: {Heard}/400`)

	local Ok = pcall(function()
		Isolated.Parse([[option ReliableDelta = "Bogus"
event Ping { From: Client, Type: Reliable, Call: SingleSync, Data: u8 }
]])
	end)
	assert(not Ok, "an unknown ReliableDelta value must be rejected")
end)

RunClosure("ReliableDelta is part of the schema signature", function()
	local Off = Isolated.Parse(BASE)
	local Auto = Isolated.Parse('option ReliableDelta = "Auto"\n' .. BASE)
	local AutoAgain = Isolated.Parse('option ReliableDelta = "Auto"\n' .. BASE)
	local Xor = Isolated.Parse('option ReliableDelta = "Xor"\n' .. BASE)

	assert(Signature.Of(Off) ~= Signature.Of(Auto), "Off and Auto must disagree on signature")
	assert(Signature.Of(Auto) == Signature.Of(AutoAgain), "the same option must be stable")
	assert(Signature.Of(Auto) ~= Signature.Of(Xor), "Auto and Xor must disagree on signature")
end)
