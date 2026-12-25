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
local Scope = require("./Scope")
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

--- The write and diff helpers the server needs for one state set.
local function ServerHelpers(Pad: string, Record: Parser.Struct, Fields: { Type }, KeyBy: string?)
	--> WriteFull: every field of a record, into the current SendBuffer.
	local WriteFull = Blocks.Function(`{Pad}_WriteFull`, "Value: any", "()", false, true)
	Generators.UserType(Record :: any, Blocks.Block(), WriteFull, "Value")
	WriteFull:FlushBits()
	State.States.PushLines(WriteFull:End().Content, 0)

	--> WriteDelta: only the fields whose bit is set in Mask.
	local WriteDelta = Blocks.Function(`{Pad}_WriteDelta`, "Value: any, Mask: number", "()", false, true)
	for Index, Field in Fields do
		local Branch = WriteDelta:Compare(`bit32.btest(Mask, {Bit(Index)})`, "true", "Equals")
		Scope(Branch, function()
			Serde.Emit(Field, Blocks.Block(), Branch, "Value" .. Util.FormatIndex(Field.Name))
		end)
		Branch:End()
	end
	WriteDelta:FlushBits()
	State.States.PushLines(WriteDelta:End().Content, 0)

	--> Diff: a mask of the fields whose value differs between Old and New.
	local Diff = { `local function {Pad}_Diff(Old: any, New: any): number`, "\tlocal Mask = 0" }
	for Index, Field in Fields do
		local FieldPath = Util.FormatIndex(Field.Name)
		table.insert(Diff, `\tif not StateEqual(Old{FieldPath}, New{FieldPath}) then Mask += {2 ^ (Index - 1)} end`)
	end
	table.insert(Diff, "\treturn Mask")
	table.insert(Diff, "end")
	PushCode(table.concat(Diff, "\n"))

	if KeyBy then
		PushCode(`local function {Pad}_KeyOf(Value: any): any\n\treturn Value{Util.FormatIndex(KeyBy)}\nend`)
	end
end

--- The read helpers the client needs for one state set.
local function ClientHelpers(Pad: string, Record: Parser.Struct, Fields: { Type }, RecordType: string)
	local ReadFull = Blocks.Function(`{Pad}_ReadFull`, "", `({RecordType})`, false, true)
	Generators.UserType(Record :: any, ReadFull, Blocks.Block(), "Value")
	ReadFull:FlushBits()
	ReadFull:Return("Value")
	State.States.PushLines(ReadFull:End().Content, 0)

	local ReadDelta = Blocks.Function(`{Pad}_ReadDelta`, "Value: any, Mask: number", "()", false, true)
	for Index, Field in Fields do
		local Branch = ReadDelta:Compare(`bit32.btest(Mask, {Bit(Index)})`, "true", "Equals")
		local Target = "Value" .. Util.FormatIndex(Field.Name)
		if Field.Type == "Optional" then
			Branch:Line(`{Target} = nil`)
		end
		Scope(Branch, function()
			Serde.Emit(Field, Branch, Blocks.Block(), Target)
		end)
		Branch:End()
	end
	ReadDelta:FlushBits()
	State.States.PushLines(ReadDelta:End().Content, 0)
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
			`local {Pad} = StateCreateSet({Index}, {Literal(Declaration.Name)}, {KeyOf}, {Pad}_Diff, {Pad}_WriteFull, {Pad}_WriteDelta, {NewestTable}, {NewestMask}, {SameFieldName})`
		)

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
		local MissingBefore = Prefabs.Missing.Count
		ClientHelpers(Pad, Record, Fields :: any, RecordType)
		if Prefabs.Missing.Count > MissingBefore then
			PushCode("StateHooks.ResetMissing = function()\n\tMissingInstance = false\nend")
		end
		State.States.Push(
			`local {Pad} = StateClientCreate({Index}, {Literal(Declaration.Name)}, {Pad}_ReadFull, {Pad}_ReadDelta)`
		)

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
