--!strict
--!native
--!optimize 2

--- Luau types and serialisers for type declarations, the per-event read and write functions, and the
--- walk over a schema's declarations that dispatches each one to its generator.
local Blocks = require("./Blocks")
local Builder = require("../Modules/Builder")
local Fragments = require("./Fragments")
local Parser = require("../Parser")
local Prefabs = require("./Prefabs")
local Serde = require("./Serde")
local Size = require("../Modules/Size")
local State = require("./State")
local Util = require("./Util")

type Type = Parser.TypeNode

local IGNORED_TYPES_IN_SHARED = Fragments.IGNORED_TYPES_IN_SHARED
local Types = Prefabs.Types
local Primitives = Prefabs.Primitives
local Declarations = Serde

local Generators = {}

--- Dispatches a node to the serde function for its kind. Serde.Emit points back here so that a
--- struct, an array or a map can emit whatever it contains without either file requiring the other.
function Generators.UserType(Declaration: Type, Read: Blocks.Block, Write: Blocks.Block, Variable: string?)
	local Name = Declaration.Name
	local Target = Variable or "Value"

	if not _G.RELEASE then
		Read:Comment(`{Target}: {Name}`)
		Write:Comment(`{Target}: {Name}`)
	end

	if Declaration.Type == "Primitive" then
		local Kind = (Declaration :: Parser.Primitive).Tokens.Primitive.Value
		if Kind == "Instance" then
			Read:Line("RecieveInstanceCursor += 1")
		end

		Declarations.Primitive(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Set" then
		Declarations.Set(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Map" then
		Declarations.Map(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Enum" then
		Declarations.Enum(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Struct" then
		Declarations.Struct(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Tuple" then
		Declarations.Tuple(Declaration, Read, Write)
	elseif Declaration.Type == "TagEnum" then
		Declarations.TagEnum(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Array" then
		Declarations.Array(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Optional" then
		Declarations.Optional(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Alphabet" then
		Declarations.Alphabet(Declaration, Read, Write, Target)
	elseif Declaration.Type == "Converter" then
		Declarations.Converter(Declaration, Read, Write, Target)
	end
end

--> A pack's type, its annotated parameters and the variables they name.
local function TupleType(Declaration: Parser.Tuple, Prefix: string, Positional: boolean?): (string, string, string)
	local Value = (Declaration :: Parser.Tuple).Value

	local TupleTypes = { "nil" }
	local Variables = { "Value" }
	local AnnotatedVariables = { "Value: nil" }

	--> The prefix applies to a named element too: a function's Data and Return packs share a scope
	--> in the generated body, so it is what keeps `(id: u8)` and `(id: string)` from colliding.
	for Index, TupleValue in Value.Values do
		local Name = if Positional then nil else Value.Names[Index]
		local Variable = `{Prefix}{Name or `Value{Index}`}`
		local ValueType = Generators.LuauType(TupleValue)

		TupleTypes[Index] = ValueType
		Variables[Index] = Variable
		AnnotatedVariables[Index] = `{Variable}: {ValueType}`
	end

	return table.concat(TupleTypes, ", "), table.concat(AnnotatedVariables, ", "), table.concat(Variables, ", ")
end

--- `Positional` names a pack's elements `Value1`, `Value2`... whatever the schema called them. The
--- names a schema gives belong in what the game sees -- a Fire's parameters, a listener's type -- and
--- nowhere else: inside a serialiser, a decode branch or a listener's reply they shared a scope with
--- the generated code's own locals, and `(s: string, Length: u16)` wrote `#s` as the u16.
--> See the reader in Generators.Event.
local READ_LOCAL = "local RecieveBuffer = RecieveBuffer"

local function LateLuauType(Declaration: Type): string
	if Declaration.Type == "Array" then
		return `\{ {Generators.LuauType(Declaration.Value.Of)} }`
	elseif Declaration.Type == "Optional" then
		return `{Generators.LuauType(Declaration.Value.Of)}?`
	elseif Declaration.Type == "Alphabet" then
		return "string"
	elseif Declaration.Type == "Converter" then
		return "any"
	end
	return "nil"
end

function Generators.LuauType(
	Declaration: Type,
	UseTypeAsValue: boolean?,
	Prefix: string?,
	Positional: boolean?
): (string, string, string, string)
	Prefix = Prefix or ""

	local Type = "nil"
	local Export = Util.GetExportName(Declaration.Name, State.Scope)

	if Declaration.Type == "Tuple" then
		local TupleTypes, Values, Returns = TupleType(Declaration :: Parser.Tuple, Prefix :: string, Positional)
		return TupleTypes, Values, Export, Returns
	elseif Declaration.Type == "Primitive" then
		local Tokens = (Declaration :: Parser.Primitive).Tokens
		local Primitive = Primitives[Tokens.Primitive.Value]
		if type(Primitive.Type) == "function" then
			Type = Primitive.Type(Declaration :: Parser.Primitive)
		else
			Type = Primitive.Type
		end
	elseif Declaration.Type == "Set" then
		Type = Util.SetType((Declaration :: Parser.Set).Value.Values)
	elseif Declaration.Type == "Enum" then
		local Value = (Declaration :: Parser.Enum).Value
		Type = `({Util.GenerateEnumLiterals(Value.Values)})`
	elseif Declaration.Type == "TagEnum" then
		local Value = (Declaration :: Parser.TagEnum).Value
		Type = Util.TagEnumType(Value.Tag, Value.Values, function(Variant)
			return (Generators.LuauType(Variant))
		end)
	elseif Declaration.Type == "Map" then
		local MapValue = (Declaration :: Parser.Map).Value
		local Key = Generators.LuauType(MapValue.Values[1])
		local Value = Generators.LuauType(MapValue.Values[2])
		Type = `\{[{Key}]: {Value}\}`
	elseif Declaration.Type == "Struct" then
		Type = Util.StructType(Declaration.Value.Values, function(Field)
			return (Generators.LuauType(Field))
		end, false)
	elseif Declaration.Type == "Generic" then
		Type = `{Declaration.Value.Generic}`
	else
		Type = LateLuauType(Declaration)
	end

	--> Generalized type generation, works for everything except tuples
	return Type, `{Prefix}Value: {UseTypeAsValue and Type or Export}`, Export, `{Prefix}Value`
end

function Generators.Type(Declaration: Type)
	local Value = Declaration.Value
	local Type, _, Export = Generators.LuauType(Declaration)

	local Generics = Util.GenericsHeader(Value.Generics)

	--> Write luau export
	State.LuauTypes.PushMultiline(`export type {Export}{Generics} = {Type}`, 1, 0)
end

function Generators.Export(Declaration: Type)
	local Name = Declaration.Name
	local _, Values, Export, Returns = Generators.LuauType(Declaration)

	local Read = Blocks.Function(State.Casing.Read, "Buffer: buffer", `({Export})`, true)
	local Write = Blocks.Function(State.Casing.Write, `{Values}`, `(buffer)`, true)

	local Body = Builder.new()
	local Indent = Util.GetScopeIndent(State.Scope)
	Body.Push(`{Name} = \{`, 0, Indent)

	--> The serialiser runs against the module's own cursors, swapped out for the call and swapped back
	--> after. Protected, because a value that fails validation throws part way through: before, the
	--> swap back was skipped, so a failed Write left its scratch buffer installed as the outgoing one
	--> -- the batch already queued was gone, and the next flush sent the half-written value instead --
	--> and a failed Read left the receive cursors pointing into the caller's buffer, under a decode
	--> loop that would carry on reading from it.
	local Reader = Blocks.Function("", "", `({Export})`)
	Reader:Line(READ_LOCAL)
	local Writer = Blocks.Function("", "", "(buffer)")

	local MissingBefore = Prefabs.Missing.Count
	Generators.UserType(Declaration, Reader, Writer)

	--> The payload is complete, so any half-filled bitfield has to reach the buffer BEFORE the trim
	--> and the return below. Left to `End`, it would be emitted after the return.
	Reader:FlushBits()
	Writer:FlushBits()

	--> A read that found no Instance raises the flag rather than throwing (see Decode.MissingGuard).
	--> There is no event here to refuse, so the call fails -- and the flag is cleared, where it would
	--> otherwise refuse the first such event of the next packet.
	if Prefabs.Missing.Count > MissingBefore then
		Reader:Compare("MissingInstance", "true", "Equals")
			:Line("MissingInstance = false")
			:Line(`error(\`Could not read "{Name}". \{MISSING_INSTANCE}\`, 0)`)
			:End()
	end

	Writer:Line("local Result = buffer.create(SendCursor)")
	Writer:Line("buffer.copy(Result, 0, SendBuffer, 0, SendCursor)")

	Reader:Return(Returns)
	Writer:Return("Result")

	Read:Lines({
		"local PreviousCursor = RecieveCursor\n",
		"local PreviousBuffer = RecieveBuffer\n",
		"local PreviousInstanceCursor = RecieveInstanceCursor\n",
		"RecieveCursor = 0\n",
		"RecieveBuffer = Buffer\n",
	}, 1)
	Read:Lines(Reader:End():Wrap("local Success, Result = pcall(", ")").Content, 1)
	Read:Lines({
		"RecieveCursor = PreviousCursor\n",
		"RecieveBuffer = PreviousBuffer\n",
		"RecieveInstanceCursor = PreviousInstanceCursor\n",
	}, 1)

	Write:Lines({
		"local Previous = Save()\n",
		"Load()\n",
	}, 1)
	Write:Lines(Writer:End():Wrap("local Success, Result = pcall(", ")").Content, 1)
	Write:Line("Load(Previous)")

	Read:Compare("Success", "true", "Not"):Line("error(Result, 0)"):End()
	Write:Compare("Success", "true", "Not"):Line("error(Result, 0)"):End()
	--> A cast, because pcall widens what it passes through: an enum read returns its literal, and
	--> strict mode sees the result as `string` rather than the enum's union of literals.
	Read:Return(`Result :: {Export}`)
	Write:Return("Result")

	Read:End():Wrap("", ",")
	Write:End()

	Body.PushLines(Read.Content, 0, Indent + 1)
	Body.PushLines(Write.Content, 0, Indent + 1)
	Body.Push(`\},`, 0, Indent)

	local BodyLines = Body.DumpLines()

	State.Noop.PushLines(table.clone(BodyLines), 0, 0)
	State.Return.PushLines(BodyLines, 0, 0)
end

--- Whether every read in a payload of this type is one from the block its reader reserves up front,
--- and every Instance in it takes one slot in order: primitives of a fixed size other than strings and
--- buffers, and structs, packs and enums of them. Nothing optional, repeated or tagged.
local function IsFlat(Node: Type): boolean
	local Kind = Node.Type
	if Kind == "Primitive" then
		local Name = (Node :: Parser.Primitive).Tokens.Primitive.Value
		return Name ~= "string" and Name ~= "buffer"
	elseif Kind == "Enum" then
		return true
	elseif Kind == "Struct" or Kind == "Tuple" then
		for _, Field in (Node :: any).Value.Values do
			if not IsFlat(Field) then
				return false
			end
		end
		return true
	end

	return false
end

--> The reads a reader may make, found in its text: the reserving of a block, and the lines that step
--> the Instance cursor. See RaiseWhereMissing.
local BLOCK_READ = "local BLOCK_START = Read%("
local INSTANCE_STEP = "RecieveInstanceCursor %+= 1"

--> How many Instances a flat reader steps over, or nil where its text is not what RaiseWhereMissing
--> can rewrite: it reads past its one block, moves a cursor itself, or loops.
local function InstanceSteps(Content: { string }): number?
	local Reserved, Steps = 0, 0
	for _, Line in Content do
		if string.find(Line, BLOCK_READ) then
			if Steps > 0 then
				return nil
			end
			Reserved += 1
		elseif string.find(Line, "%f[%w_]Read%(") or string.find(Line, "RecieveCursor") then
			return nil
		elseif string.find(Line, "RecieveInstanceCursor %-= ") or string.find(Line, "^%s*for ") then
			return nil
		elseif string.find(Line, INSTANCE_STEP) then
			Steps += 1
		end
	end

	return if Reserved > 1 then nil else Steps
end

--- For an event whose payload is flat (IsFlat) and whose reader reserves its bytes in one block before
--- it reads any Instance, a missing Instance can refuse the event where it is found, and the reader
--- needs no check at its end -- which is what that check costs every event that does arrive whole.
--- Its bytes are already behind the cursor, so the Instance cursor is moved past the event's remaining
--- slots and the signal raised at once. Both conditions are confirmed on the text the reader was
--- emitted as, so that a change to how a type is read can only fall back to the flag, never leave the
--- cursor inside an event. Returns whether it rewrote the reader.
local function RaiseWhereMissing(Data: Type, Content: { string }): boolean
	if not IsFlat(Data) or Size.Sealed(Data :: any).Min ~= Size.Sealed(Data :: any).Max then
		return false
	end

	local Steps = InstanceSteps(Content)
	if not Steps then
		return false
	end

	local Seen = 0
	for Index, Line in Content do
		if string.find(Line, INSTANCE_STEP) then
			Seen += 1
		elseif string.find(Line, "MissingInstance = true", 1, true) then
			local Remaining = Steps - Seen
			local Raise = if Remaining > 0
				then `RecieveInstanceCursor += {Remaining}; error(MISSING_SIGNAL, 0)`
				else "error(MISSING_SIGNAL, 0)"
			Content[Index] = string.gsub(Line, "MissingInstance = true", Raise)
		end
	end

	return true
end

function Generators.Event(
	Data: Type?,
	Index: number,
	Identifier: string,
	Function: ("Data" | "Return")?,
	Ordered: boolean?
): ({ string }, { string })
	local Type, Values, _, Returns = "nil", "Value: nil", nil, "nil"
	if Data then
		Type, Values, _, Returns = Generators.LuauType(Data, true, nil, true)

		--> An empty pack, `Data: ()`, names the placeholder `Value` for its parameter lists, where it
		--> is declared. The reader has no such parameter, so returning it read an undeclared global:
		--> nil at runtime, and a type error in the `--!strict` module a game's editor checks.
		if Data.Type == "Tuple" and #(Data :: Parser.Tuple).Value.Values == 0 then
			Returns = "nil"
		end
	end

	local Arguments = `{Values}{Function and ", InvocationIdentifier: number" or ""}`
	local Read = Blocks.Function(Util.GetPath(Identifier, false, State.Scope), "", `({Type})`)
	local Write = Blocks.Function(Util.GetPath(Identifier, true, State.Scope), Arguments, "()")

	--> The packet being read is an upvalue, and every read in the function fetched it again; a local
	--> of the same name is read from a register. Nothing replaces the packet while a reader runs. The
	--> writers get no such local: Allocate replaces SendBuffer whenever it grows it.
	Read:Line(READ_LOCAL)

	if not _G.RELEASE then
		Write:Comment(`{Identifier} ({Index})`)
	end

	--> The event index is a literal in the generated code; the writers take the text form.
	Types.u8.Write(tostring(Index), Write)

	--> An ordered event carries a per-event sequence number after its index. It wraps at 65536, and
	--> the receiver's comparison is written to tolerate that.
	--> On the server the sequence is per recipient, so the writer leaves a placeholder that each send
	--> stamps with its own recipient's number; see the ordering body in Generator/init.luau.
	if Ordered then
		if State.Context == "Server" then
			Types.u16.Write("0", Write)
		else
			Write:Line(`local OrderIdentifier = ((OrderOut[{Index}] or 0) + 1) % 65536`)
			Write:Line(`OrderOut[{Index}] = OrderIdentifier`)
			Types.u16.Write("OrderIdentifier", Write)
		end
	end
	--> A reply carries a flag after its id: 1 when the payload follows, 0 when the call failed and
	--> nothing does. The flag is read by the reply branch, not here -- a failure reply is three bytes
	--> long, and a reader that took the flag inside the payload's block had already skipped past the
	--> payload's size before it learnt there was none, landing in the middle of the next event.
	if Function then
		Types.u8.Write("InvocationIdentifier", Write)
		if Function == "Return" then
			Types.u8.Write("1", Write)
		end
	end

	local MissingBefore = Prefabs.Missing.Count
	if Data then
		Generators.UserType(Data, Read, Write)
	end

	Read:FlushBits()
	Write:FlushBits()

	--> An event's reader refuses the event itself, by raising MISSING_SIGNAL once the event is read
	--> to its end: the decode loop's pcall catches it with the cursor at the next event, reports the
	--> event and goes on (see CloseDecode in Generator/init.luau). A function's readers leave the flag
	--> to their branch, which has a caller to answer.
	if Function == nil and Prefabs.Missing.Count > MissingBefore then
		if not RaiseWhereMissing(Data :: Type, Read.Content) then
			--> The check sits here, in a function that already holds the flag as an upvalue: in the
			--> decode branch it cost a hundred events carrying a part 4% more to decode.
			Read:Compare("MissingInstance", "true", "Equals")
				:Line("MissingInstance = false")
				:Line("error(MISSING_SIGNAL, 0)")
				:End()
		end
	end

	return Read:Return(Returns):End().Content, Write:End().Content
end

function Generators.Scope(Declaration: Parser.ScopeNode)
	local Name = Declaration.Name
	local Value = Declaration.Value

	local Parent = State.Scope
	local NewScope = Value.Scope

	local Path = Util.GetScopePrefix(NewScope, true, State.Scope)
	local Indent = (#string.split(Path, ".") - 1)
	Path = string.sub(Path, 1, #Path - 1)

	State.Scope = NewScope
	State.Noop.Push(`{Name} = \{`, 0, Indent)
	State.Return.Push(`{Name} = \{`, 0, Indent)

	Generators.AbstractSyntaxTree(Value.Values)

	State.Noop.Push(`},`, 0, Indent)
	State.Return.Push(`},`, 0, Indent)
	State.Scope = Parent
end

function Generators.AbstractSyntaxTree(Tree: { Parser.Declaration })
	for _, Declaration in Tree do
		if State.Context == "Shared" and IGNORED_TYPES_IN_SHARED[Declaration.Type] then
			continue
		end

		if Declaration.Type == "Scope" then
			Generators.Scope(Declaration :: Parser.ScopeNode)
		elseif Declaration.Type == "Event" then
			Declarations.Event(Declaration :: Parser.Event)
		elseif Declaration.Type == "Function" then
			Declarations.Function(Declaration :: Parser.Function)
		elseif Declaration.Type == "State" then
			Declarations.State(Declaration :: Parser.StateNode)
		else
			if Declaration.Value.Export then
				Generators.Export(Declaration :: Type)
			end

			Generators.Type(Declaration :: Type)
		end
	end
end

return Generators
