--!strict
--- Alphabet strings and external converters: the two type kinds whose wire code is mostly emitted
--- as generated text. Split out of Serde.luau to keep that module under the size limit.
local Blocks = require("./Blocks")
local Parser = require("../Parser")
local State = require("./State")

local SerdeExtras = {}

type Emit = (Declaration: Parser.TypeNode, Read: Blocks.Block, Write: Blocks.Block, Variable: string?) -> ()

function SerdeExtras.Alphabet(Declaration: Parser.Alphabet, Read: Blocks.Block, Write: Blocks.Block, Variable: string)
	local Value = Declaration.Value
	local Symbols = Value.Symbols
	local Count = #Symbols
	local Width = 0
	local Capacity = 1
	while Capacity < Count do
		Capacity *= 2
		Width += 1
	end
	if Width == 0 then
		Width = 1
	end
	local Alphabet = string.format("%q", table.concat(Symbols))
	local Min, Max = Value.Range.Min, Value.Range.Max

	local function EmitLines(Target: Blocks.Block, Lines: { string })
		for _, Line in Lines do
			Target:Line(Line)
		end
	end

	EmitLines(Write, {
		`local AlphabetValue = {Variable}`,
		`local AlphabetText = {Alphabet}`,
		`local AlphabetLength = #AlphabetValue`,
		`if AlphabetLength < {Min} or AlphabetLength > {Max} then error("Expected length of an alphabet string to be between {Min} and {Max}, got " .. tostring(AlphabetLength) .. " instead.") end`,
		`local AlphabetLengthAt = Allocate(2)`,
		`buffer.writeu16(SendBuffer, AlphabetLengthAt, AlphabetLength)`,
		`local AlphabetBytes = math.ceil(AlphabetLength * {Width} / 8)`,
		`local AlphabetAt = Allocate(AlphabetBytes)`,
		`for AlphabetByte = 0, AlphabetBytes - 1 do buffer.writeu8(SendBuffer, AlphabetAt + AlphabetByte, 0) end`,
		`local AlphabetBit = 0`,
		`for AlphabetIndex = 1, AlphabetLength do`,
		`\tlocal AlphabetChar = string.sub(AlphabetValue, AlphabetIndex, AlphabetIndex)`,
		`\tlocal AlphabetSpot = string.find(AlphabetText, AlphabetChar, 1, true)`,
		`\tif AlphabetSpot == nil then error("Expected an alphabet string to use only its declared characters, got " .. AlphabetChar .. " instead.") end`,
		`\tlocal AlphabetCode = AlphabetSpot - 1`,
		`\tfor AlphabetBitIndex = 0, {Width} - 1 do`,
		`\t\tif math.floor(AlphabetCode / 2 ^ AlphabetBitIndex) % 2 == 1 then`,
		`\t\t\tlocal AlphabetByteAt = AlphabetAt + math.floor(AlphabetBit / 8)`,
		`\t\t\tbuffer.writeu8(SendBuffer, AlphabetByteAt, buffer.readu8(SendBuffer, AlphabetByteAt) + 2 ^ (AlphabetBit % 8))`,
		`\t\tend`,
		`\t\tAlphabetBit += 1`,
		`\tend`,
		`end`,
	})

	EmitLines(Read, {
		`local AlphabetText = {Alphabet}`,
		`local AlphabetCount = {Count}`,
		`local AlphabetLengthAt = RecieveCursor`,
		`local AlphabetLength = buffer.readu16(RecieveBuffer, AlphabetLengthAt)`,
		`RecieveCursor += 2`,
		`if AlphabetLength < {Min} or AlphabetLength > {Max} then error("Expected length of an alphabet string to be between {Min} and {Max}, got " .. tostring(AlphabetLength) .. " instead.") end`,
		`local AlphabetBytes = math.ceil(AlphabetLength * {Width} / 8)`,
		`if RecieveCursor + AlphabetBytes > buffer.len(RecieveBuffer) then error("Expected an alphabet string to fit in the bytes left in the packet.") end`,
		`local AlphabetAt = RecieveCursor`,
		`RecieveCursor += AlphabetBytes`,
		`local AlphabetChars = table.create(AlphabetLength)`,
		`local AlphabetBit = 0`,
		`for AlphabetIndex = 1, AlphabetLength do`,
		`\tlocal AlphabetCode = 0`,
		`\tfor AlphabetBitIndex = 0, {Width} - 1 do`,
		`\t\tlocal AlphabetByte = buffer.readu8(RecieveBuffer, AlphabetAt + math.floor(AlphabetBit / 8))`,
		`\t\tif math.floor(AlphabetByte / 2 ^ (AlphabetBit % 8)) % 2 == 1 then AlphabetCode += 2 ^ AlphabetBitIndex end`,
		`\t\tAlphabetBit += 1`,
		`\tend`,
		`\tif AlphabetCode >= AlphabetCount then error("Alphabet code " .. tostring(AlphabetCode) .. " is out of range.") end`,
		`\tAlphabetChars[AlphabetIndex] = string.sub(AlphabetText, AlphabetCode + 1, AlphabetCode + 1)`,
		`end`,
		`{Read:Declare(Variable)} = table.concat(AlphabetChars)`,
	})
end

function SerdeExtras.Converter(
	Emit: Emit,
	Declaration: Parser.Converter,
	Read: Blocks.Block,
	Write: Blocks.Block,
	Variable: string
)
	--> References are shallow-cloned with the using declaration's Name; the token keeps the real name.
	local Name = Declaration.Tokens.Identifier.Value
	local Wire = Declaration.Value.Wire
	if not State.UsesCodecs then
		State.UsesCodecs = true
		State.CodecsPath = State.Options.Codecs
	end

	Emit(Wire, Read, Blocks.Block(), "CodecWire")
	Read:Line(`{Read:Declare(Variable)} = Codecs.{Name}.Lift(CodecWire)`)

	Write:Line(`local CodecWire = Codecs.{Name}.Lower({Variable})`)
	Emit(Wire, Blocks.Block(), Write, "CodecWire")
end

return SerdeExtras
