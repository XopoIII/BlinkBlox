--!strict
--- Semantic checks for `state` declarations.
local Error = require("./Error")
local Grammar = require("./Grammar")
local Size = require("./Size")
local Walk = require("./Walk")

local StateRules = {}

local MAX_FIELDS = 32
local MAX_RECORD_BYTES = 1_000_000
--> Set id, op, id, mask, sequence and the reserved event index the update rides after.
local NEWEST_HEADER = 13

local KEY_PRIMITIVES: { [string]: boolean } = {
	boolean = true,
	string = true,
	u8 = true,
	u16 = true,
	u24 = true,
	u32 = true,
	i8 = true,
	i16 = true,
	i24 = true,
	i32 = true,
}

local function KeyEligible(Field: any): boolean
	if Field.Type == "Enum" then
		return true
	end
	if Field.Type == "Primitive" then
		return KEY_PRIMITIVES[Field.Tokens.Primitive.Value] == true
	end
	return false
end

local function Invalid(Source: string, File: string?, Identifier: any, Message: string, Label: string, Note: string?)
	local Diagnostic = Error.new(Error.AnalyzeInvalidState, Source, Message, File):Primary(Identifier, Label)
	if Note then
		Diagnostic:Note(Note)
	end
	Diagnostic:Emit()
end

local function FindField(Fields: { any }, Name: string): any
	for _, Field in Fields do
		if Field.Name == Name then
			return Field
		end
	end
	return nil
end

local function CheckKey(Source: string, File: string?, Declaration: any, Fields: { any })
	local KeyBy = Declaration.Value.KeyBy
	if not KeyBy then
		return
	end
	local Identifier = Declaration.Tokens.Identifier
	local Found = FindField(Fields, KeyBy)
	if not Found then
		Invalid(
			Source,
			File,
			Identifier,
			`State "{Declaration.Name}" has no field "{KeyBy}"`,
			`KeyBy names "{KeyBy}", which its Record does not hold`,
			"Name a top-level field of the Record."
		)
	elseif not KeyEligible(Found) then
		Invalid(
			Source,
			File,
			Identifier,
			`State "{Declaration.Name}" cannot key by "{KeyBy}"`,
			"A key must be a bool, integer, string or enum",
			"Key by an exact, scalar field so both sides agree on who sees the record."
		)
	end
end

local function CheckNewestField(
	Source: string,
	File: string?,
	Declaration: any,
	Field: any,
	Measured: any,
	Limit: number,
	InstanceBytes: number
)
	local Identifier = Declaration.Tokens.Identifier
	if Field.Name == Declaration.Value.KeyBy then
		Invalid(
			Source,
			File,
			Identifier,
			`State "{Declaration.Name}" cannot send its key field as Newest`,
			`"${Field.Name}" is the KeyBy field`,
			"The key decides visibility and must arrive reliably."
		)
	end
	if Measured.Unbounded or NEWEST_HEADER + Measured.Max + Measured.Refs * InstanceBytes > Limit then
		Invalid(
			Source,
			File,
			Identifier,
			`State "{Declaration.Name}" Newest field "${Field.Name}" may exceed the packet limit`,
			`Its worst case is over {Limit} bytes including the header`,
			"Bound the field: an unreliable update holds at most one record's newest field."
		)
	end
end

local function CheckNewest(
	Source: string,
	File: string?,
	Declaration: any,
	Fields: { any },
	Limit: number,
	InstanceBytes: number
)
	local Newest = Declaration.Value.Newest
	if not Newest then
		return
	end

	local Matched = 0
	for _, Field in Fields do
		local Hz = Newest[Field.Name]
		if Hz ~= nil then
			Matched += 1
			CheckNewestField(Source, File, Declaration, Field, Size.Sealed(Field), Limit, InstanceBytes)
		end
	end

	local Wanted = 0
	for _ in Newest do
		Wanted += 1
	end
	if Matched == Wanted then
		return
	end
	for Name in Newest do
		if not FindField(Fields, Name) then
			Invalid(
				Source,
				File,
				Declaration.Tokens.Identifier,
				`State "{Declaration.Name}" Newest names "{Name}", which its Record does not hold`,
				"Name a top-level field of the Record"
			)
		end
	end
end

local function CheckState(Source: string, File: string?, Declaration: any, Limit: number, InstanceBytes: number)
	local Identifier = Declaration.Tokens.Identifier
	local Value = Declaration.Value
	local Record = Value.Record
	local Fields = Record.Value.Values

	if #Fields == 0 then
		Invalid(Source, File, Identifier, `State "{Declaration.Name}" has no fields`, "Add fields to its Record")
	end
	if #Fields > MAX_FIELDS then
		Invalid(
			Source,
			File,
			Identifier,
			`State "{Declaration.Name}" has too many fields`,
			`This record has {#Fields} fields; a state record holds at most {MAX_FIELDS}`,
			"A delta names its changed fields in one 32-bit mask."
		)
	end

	CheckKey(Source, File, Declaration, Fields)
	CheckNewest(Source, File, Declaration, Fields, Limit, InstanceBytes)

	local Measured = Size.Sealed(Record)
	if Measured.Unbounded or Measured.Max > MAX_RECORD_BYTES then
		Invalid(
			Source,
			File,
			Identifier,
			`State "{Declaration.Name}" has an unbounded record`,
			`Worst-case record size is over {MAX_RECORD_BYTES} bytes or unbounded`,
			"Bound variable-length fields with ranges, such as string(1..64) or u8[..16]."
		)
	end
end

function StateRules.Check(Source: string, File: string?, Declarations: { any }, Options: any)
	local Count = 0
	local First: any = nil
	local Limit = (Options and Options.MaxUnreliableSize) or Grammar.DEFAULTS.MaxUnreliableSize
	local InstanceBytes = Grammar.DEFAULTS.UnreliableInstanceBytes

	Walk.Declarations(Declarations, function(Declaration: any)
		if Declaration.Type ~= "State" then
			return
		end
		Count += 1
		First = First or Declaration
		CheckState(Source, File, Declaration, Limit, InstanceBytes)
	end)

	if Count > 254 then
		Invalid(
			Source,
			File,
			First.Tokens.Identifier,
			"Too many state declarations",
			`There are {Count} states; at most 254 fit the state header`
		)
	end
end

return StateRules
