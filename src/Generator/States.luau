--!strict
--!native
--!optimize 2

--- Emits one `state` declaration: the generated per-field serialisers, diff and key functions, the
--- registry entry, and the public table the game drives the set with.
---
--- Adds `State` to the Serde table, which the declaration walk in Generators.luau dispatches through.
local Blocks = require("./Blocks")
local Builder = require("../Modules/Builder")
local Generators = require("./Generators")
local Parser = require("../Parser")
local Prefabs = require("./Prefabs")
local Serde = require("./Serde")
local State = require("./State")
local Util = require("./Util")

type Type = Parser.TypeNode

local Declarations = Serde

local function PushCode(Text: string)
	for _, Line in string.split(Text, "\n") do
		State.States.Push(Line)
	end
end

local function Bit(Index: number): string
	return string.format("0x%x", 2 ^ (Index - 1))
end

local function Literal(Text: string): string
	return `"{Text}"`
end

local function IsBoolean(Field: Type): boolean
	return Field.Type == "Primitive" and Field.Tokens.Primitive.Value == "boolean"
end

--- The write and diff helpers the server needs for one state set.
local function ServerHelpers(Pad: string, Record: Parser.Struct, Fields: { Type }, KeyBy: string?)
	local Paths = {}
	for Index, Field in Fields do
		Paths[Index] = Util.FormatIndex(Field.Name)
	end

	--> WriteFull: every field of a record, into the current SendBuffer.
	local WriteFull = Blocks.Function(`{Pad}_WriteFull`, "Value: any", "()", false, true)
	Generators.UserType(Record :: any, Blocks.Block(), WriteFull, "Value")
	WriteFull:FlushBits()
	State.States.PushLines(WriteFull:End().Content, 0)

	--> A batch update writes one column per changed field over all the records it names, so the
	--> record writer/reader helpers no longer carry a per-record opcode and mask. Records were
	--> validated when stored, so the column writer skips the write-side checks a full write sends.
	local Validations = State.Options.WriteValidations
	State.Options.WriteValidations = false
	for Index, Field in Fields do
		local Path = Paths[Index]
		if IsBoolean(Field) then
			PushCode(table.concat({
				`local function {Pad}_CW_{Index}(Records: any, Ids: any, Count: number): ()`,
				"\tlocal Bytes = math.ceil(Count / 8)",
				"\tlocal At = Allocate(Bytes)",
				"\tfor Byte = 0, Bytes - 1 do",
				"\t\tbuffer.writeu8(SendBuffer, At + Byte, 0)",
				"\tend",
				"\tfor Place = 1, Count do",
				"\t\tlocal Value = Records[Ids[Place]]",
				`\t\tif type(Value{Path}) ~= "boolean" then`,
				`\t\t\terror("Expected Value{Path} to be of type boolean, got " .. type(Value{Path}) .. " instead.")`,
				"\t\tend",
				`\t\tif Value{Path} then`,
				"\t\t\tlocal Bit = Place - 1",
				"\t\t\tlocal ByteAt = At + math.floor(Bit / 8)",
				"\t\t\tbuffer.writeu8(SendBuffer, ByteAt, buffer.readu8(SendBuffer, ByteAt) + 2 ^ (Bit % 8))",
				"\t\tend",
				"\tend",
				"end",
			}, "\n"))
		else
			local WriteField = Blocks.Function(`{Pad}_W_{Index}`, "Value: any", "()", false, true)
			Serde.Emit(Field, Blocks.Block(), WriteField, "Value" .. Path)
			WriteField:FlushBits()
			State.States.PushLines(WriteField:End().Content, 0)
			PushCode(table.concat({
				`local function {Pad}_CW_{Index}(Records: any, Ids: any, Count: number): ()`,
				"\tfor Place = 1, Count do",
				`\t\t{Pad}_W_{Index}(Records[Ids[Place]])`,
				"\tend",
				"end",
			}, "\n"))
		end
	end
	State.Options.WriteValidations = Validations

	local Dispatch = { `local function {Pad}_WriteColumns(Records: any, Ids: any, Count: number, Mask: number): ()` }
	for Index in Fields do
		table.insert(Dispatch, `\tif bit32.btest(Mask, {Bit(Index)}) then {Pad}_CW_{Index}(Records, Ids, Count) end`)
	end
	table.insert(Dispatch, "end")
	PushCode(table.concat(Dispatch, "\n"))

	--> Diff: a mask of the fields whose value differs between Old and New.
	local Diff = { `local function {Pad}_Diff(Old: any, New: any): number`, "\tlocal Mask = 0" }
	for Index in Fields do
		local FieldPath = Paths[Index]
		table.insert(Diff, `\tif not StateEqual(Old{FieldPath}, New{FieldPath}) then Mask += {2 ^ (Index - 1)} end`)
	end
	table.insert(Diff, "\treturn Mask")
	table.insert(Diff, "end")
	PushCode(table.concat(Diff, "\n"))

	if KeyBy then
		PushCode(`local function {Pad}_KeyOf(Value: any): any\n\treturn Value{Util.FormatIndex(KeyBy)}\nend`)
	end
end

--- The read helpers the client needs for one state set. Every column reader consumes all
--- `Count` values even when a record is missing or stale, writing those into StateDummy.
local function ClientHelpers(Pad: string, Record: Parser.Struct, Fields: { Type }, RecordType: string)
	local Paths = {}
	for Index, Field in Fields do
		Paths[Index] = Util.FormatIndex(Field.Name)
	end

	local ReadFull = Blocks.Function(`{Pad}_ReadFull`, "", `({RecordType})`, false, true)
	Generators.UserType(Record :: any, ReadFull, Blocks.Block(), "Value")
	ReadFull:FlushBits()
	ReadFull:Return("Value")
	State.States.PushLines(ReadFull:End().Content, 0)

	for Index, Field in Fields do
		local Path = Paths[Index]
		if IsBoolean(Field) then
			PushCode(table.concat({
				`local function {Pad}_CR_{Index}(Records: any, Ids: any, Count: number, Apply: any): ()`,
				"\tlocal At = RecieveCursor",
				"\tRecieveCursor += math.ceil(Count / 8)",
				"\tfor Place = 1, Count do",
				"\t\tlocal Bit = Place - 1",
				"\t\tlocal Value = Records[Ids[Place]]",
				"\t\tif Value ~= nil and (Apply == nil or Apply[Place]) then",
				`\t\t\tValue{Path} = bit32.btest(buffer.readu8(RecieveBuffer, At + math.floor(Bit / 8)), 2 ^ (Bit % 8))`,
				"\t\tend",
				"\tend",
				"end",
			}, "\n"))
		else
			local ReadField = Blocks.Function(`{Pad}_R_{Index}`, "Value: any", "()", false, true)
			if Field.Type == "Optional" then
				ReadField:Line(`Value{Path} = nil`)
			end
			Serde.Emit(Field, ReadField, Blocks.Block(), "Value" .. Path)
			ReadField:FlushBits()
			State.States.PushLines(ReadField:End().Content, 0)
			PushCode(table.concat({
				`local function {Pad}_CR_{Index}(Records: any, Ids: any, Count: number, Apply: any): ()`,
				"\tfor Place = 1, Count do",
				"\t\tlocal Value = Records[Ids[Place]]",
				"\t\tif Value == nil or (Apply ~= nil and not Apply[Place]) then",
				"\t\t\tValue = StateDummy",
				"\t\tend",
				`\t\t{Pad}_R_{Index}(Value)`,
				"\tend",
				"end",
			}, "\n"))
		end
	end

	local Dispatch =
		{ `local function {Pad}_ReadColumns(Records: any, Ids: any, Count: number, Mask: number, Apply: any): ()` }
	for Index in Fields do
		table.insert(
			Dispatch,
			`\tif bit32.btest(Mask, {Bit(Index)}) then {Pad}_CR_{Index}(Records, Ids, Count, Apply) end`
		)
	end
	table.insert(Dispatch, "end")
	PushCode(table.concat(Dispatch, "\n"))
end

local function MarkNewest(Fields: { Type }, Newest: { [string]: number }?)
	if not Newest then
		return
	end
	for _, Field in Fields do
		if Newest[Field.Name] ~= nil then
			State.HasNewest = true
			return
		end
	end
end

local function PushMember(Body: Builder.Builder, Stubs: Builder.Builder, Indent: number, Line: string, Stub: string)
	Body.Push(Line, 0, Indent)
	Stubs.Push(Stub, 0, Indent)
end

function Declarations.State(Declaration: Parser.StateNode)
	local Value = Declaration.Value
	local Record = Value.Record
	local Fields = Record.Value.Values
	local KeyBy = Value.KeyBy

	local Index = State.StateCount + 1
	State.StateCount = Index
	State.UsesStates = true
	MarkNewest(Fields :: any, Value.Newest)

	local Pad = `STATE_{Index}`
	local RecordType = select(1, Generators.LuauType(Record :: any, true))

	local Body = Builder.new()
	local Indent = Util.GetScopeIndent(State.Scope)
	Body.Push(`{Declaration.Name} = \{`, 0, Indent)
	State.Noop.Push(`{Declaration.Name} = \{`, 0, Indent)
	local MemberIndent = Indent + 1
	local Casing = State.Casing

	if State.Context == "Server" then
		-- Every helper of one state lives in a function of its own: a large schema with several
		-- states otherwise reaches Luau's 200-local limit in the generated module.
		State.States.Push(`local {Pad} = (function()`)
		local PreviousValidations = State.Options.WriteValidations
		State.Options.WriteValidations = true
		ServerHelpers(Pad, Record, Fields :: any, KeyBy)
		State.Options.WriteValidations = PreviousValidations

		local Newest = Value.Newest
		local NewestEntries: { string } = {}
		local NewestMask = 0
		local SameFieldName = "nil"
		if Newest then
			local Lines = { `local function {Pad}_SameField(Mask: number, A: any, B: any): boolean` }
			for FieldIndex, Field in Fields do
				if Newest[Field.Name] ~= nil then
					local BitValue = 2 ^ (FieldIndex - 1)
					NewestMask += BitValue
					table.insert(NewestEntries, `\{ Mask = {BitValue}, Hz = {Newest[Field.Name]} \}`)
					local Path = Util.FormatIndex(Field.Name)
					table.insert(Lines, `\tif Mask == {BitValue} then return StateEqual(A{Path}, B{Path}) end`)
				end
			end
			if #NewestEntries > 0 then
				SameFieldName = `{Pad}_SameField`
				table.insert(Lines, "\treturn true")
				table.insert(Lines, "end")
				PushCode(table.concat(Lines, "\n"))
			else
				SameFieldName = "nil"
			end
		end
		local NewestTable = if #NewestEntries > 0 then `\{ {table.concat(NewestEntries, ", ")} \}` else "nil"
		local KeyOf = if KeyBy then `{Pad}_KeyOf` else "nil"
		State.States.Push(
			`return StateCreateSet({Index}, {Literal(Declaration.Name)}, {KeyOf}, {Pad}_Diff, {Pad}_WriteFull, {Pad}_WriteColumns, {NewestTable}, {NewestMask}, {SameFieldName})`
		)
		State.States.Push("end)()")

		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.Add} = function(Id: number, Value: {RecordType}): () StateAdd({Pad}, Id, Value) end,`,
			`{Casing.Add} = NOOP,`
		)
		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.Update} = function(Id: number, Value: {RecordType}): () StateUpdate({Pad}, Id, Value) end,`,
			`{Casing.Update} = NOOP,`
		)
		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.Remove} = function(Id: number): () StateRemove({Pad}, Id) end,`,
			`{Casing.Remove} = NOOP,`
		)
		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.Clear} = function(): () StateClear({Pad}) end,`,
			`{Casing.Clear} = NOOP,`
		)
		if KeyBy then
			local KeyField: any = nil
			for _, Field in Fields do
				if Field.Name == KeyBy then
					KeyField = Field
					break
				end
			end
			local KeyType = if KeyField then select(1, Generators.LuauType(KeyField, true)) else "any"
			PushMember(
				Body,
				State.Noop,
				MemberIndent,
				`{Casing.Audience} = function(Key: {KeyType}, To: any): () StateAudience({Pad}, Key, To) end,`,
				`{Casing.Audience} = NOOP,`
			)
		end
		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.Get} = function(Id: number): {RecordType}? return StateGet({Pad}, Id) end,`,
			`{Casing.Get} = function(): nil return nil end,`
		)
	elseif State.Context == "Client" then
		State.States.Push(`local {Pad} = (function()`)
		local MissingBefore = Prefabs.Missing.Count
		ClientHelpers(Pad, Record, Fields :: any, RecordType)
		if Prefabs.Missing.Count > MissingBefore then
			PushCode("StateHooks.ResetMissing = function()\n\tMissingInstance = false\nend")
		end
		State.States.Push(
			`return StateClientCreate({Index}, {Literal(Declaration.Name)}, {Pad}_ReadFull, {Pad}_ReadColumns)`
		)
		State.States.Push("end)()")

		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.Get} = function(Id: number): {RecordType}? return StateClientGet({Pad}, Id) end,`,
			`{Casing.Get} = function(): nil return nil end,`
		)
		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.OnAdded} = function(Fn: (number, {RecordType}) -> ()): () -> () return StateClientListen({Pad}, "Added", Fn) end,`,
			`{Casing.OnAdded} = function(): () -> () return NOOP end,`
		)
		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.OnChanged} = function(Fn: (number, {RecordType}, {RecordType}) -> ()): () -> () return StateClientListen({Pad}, "Changed", Fn) end,`,
			`{Casing.OnChanged} = function(): () -> () return NOOP end,`
		)
		PushMember(
			Body,
			State.Noop,
			MemberIndent,
			`{Casing.OnRemoved} = function(Fn: (number, string) -> ()): () -> () return StateClientListen({Pad}, "Removed", Fn) end,`,
			`{Casing.OnRemoved} = function(): () -> () return NOOP end,`
		)
	end

	Body.Push(`\},`, 0, Indent)
	State.Noop.Push(`\},`, 0, Indent)
	State.Return.PushLines(Body.DumpLines(), 0)
end

return Declarations
