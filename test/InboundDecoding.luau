--!strict
--- Specs for hostile lengths and truncated packets: a decoder must reject what it cannot finish
--- before it reserves memory or walks a loop the packet cannot pay for.
---

local Assertions = require("./Assertions")
local Isolated = require("./Isolated")
local Modules = require("./Modules")

local RunClosure = Assertions.RunClosure

local SCHEMA = [[
export type ShortStrings = string(0..255)[]
export struct Records {
    Name: string(1..20),
    Hp: u8?
}[]
export struct Mixed {
    A: u8,
    B: string(0..8),
    C: boolean
}[0..16]
]]

local Pair = Isolated.Build(Isolated.Parse(SCHEMA), "Inbound")
local Client = Pair.Client

local function Expect(Value: any, Message: string)
	if not Value then
		error(Message, 2)
	end
end

--- The shortest form of the varint a length prefix uses when the array is unbounded.
local function Varint(Value: number, Extra: number?): buffer
	local Bytes = {}
	repeat
		local Low = Value % 0x80
		Value //= 0x80
		table.insert(Bytes, if Value > 0 then Low + 0x80 else Low)
	until Value == 0

	local Payload = buffer.create(#Bytes + (Extra or 0))
	for Index, Byte in Bytes do
		buffer.writeu8(Payload, Index - 1, Byte)
	end

	return Payload
end

RunClosure("A string array count past the packet is refused before allocation", function()
	local _ = Pair

	local Payload = Varint(65535, 0)
	local Success, Thrown = pcall(Client.ShortStrings.Read, Payload)
	Expect(not Success, "an array of 65535 strings decoded out of an empty packet")
	Expect(
		string.find(tostring(Thrown), "bytes left in the packet", 1, true) ~= nil,
		`the refusal should name the packet, got "{tostring(Thrown)}"`
	)
end)

RunClosure("An array of records with optional fields is refused when its count cannot fit", function()
	local _ = Pair

	local Payload = Varint(65535, 0)
	local Success, Thrown = pcall(Client.Records.Read, Payload)
	Expect(not Success, "an array of 65535 records decoded out of an empty packet")
	Expect(
		string.find(tostring(Thrown), "bytes left in the packet", 1, true) ~= nil,
		`the refusal should name the packet, got "{tostring(Thrown)}"`
	)
end)

RunClosure("An honest array of records with an optional field still round-trips", function()
	local _ = Pair

	local Value = { { Name = "one", Hp = nil }, { Name = "two", Hp = 7 } }
	local Encoded = Client.Records.Write(Value)
	local Decoded = Client.Records.Read(Encoded)
	Expect(#Decoded == 2, "two records should come back")
	Expect(Decoded[1].Name == "one" and Decoded[1].Hp == nil, "the first record should keep a nil optional")
	Expect(Decoded[2].Name == "two" and Decoded[2].Hp == 7, "the second record should keep its optional")
end)

RunClosure("A bounded array longer than its bound is refused", function()
	local _ = Pair

	local Value = {}
	for Index = 1, 17 do
		Value[Index] = { A = Index, B = "b", C = true }
	end
	local Success = pcall(Client.Mixed.Write, Value)
	Expect(not Success, "a 17-element array passed a 16-element bound")
end)

RunClosure("Every truncated prefix of an encoded value is refused", function()
	local Cases: { { Name: string, Value: any } } = {
		{ Name = "OffsetArray", Value = table.create(300, 1) },
		{ Name = "MultiDimensionalArray", Value = { { { 1, 2 }, { 3 } }, { { 4 } } } },
		{ Name = "PackedNested", Value = { { true, false, true }, { true } } },
		{ Name = "SizeMap", Value = { [1] = 2, [3] = 4 } },
		{ Name = "SizeStruct", Value = { A = 1, B = true, C = 2 } },
		{ Name = "BitsMixed", Value = { A = true, B = 3, C = false, D = 4 } },
	}

	for _, Case in Cases do
		local Type = (Modules.Client :: any)[Case.Name]
		Expect(Type ~= nil, `the test schema is missing exported type "{Case.Name}"`)

		local Encoded = Type.Write(Case.Value)
		local Full = pcall(Type.Read, Encoded)
		Expect(Full, `the full payload of "{Case.Name}" should decode`)

		for Length = 0, buffer.len(Encoded) - 1 do
			local Prefix = buffer.create(Length)
			if Length > 0 then
				buffer.copy(Prefix, 0, Encoded, 0, Length)
			end
			local Success = pcall(Type.Read, Prefix)
			if Success then
				error(`"{Case.Name}" decoded a packet truncated to {Length} of {buffer.len(Encoded)} bytes`, 2)
			end
		end
	end
end)
