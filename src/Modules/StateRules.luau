--!strict
--- Semantic checks for `state` declarations.
local Error = require("./Error")
local Size = require("./Size")
local Walk = require("./Walk")

local StateRules = {}

local MAX_FIELDS = 32
local MAX_RECORD_BYTES = 1_000_000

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

function StateRules.Check(Source: string, File: string?, Declarations: { any })
	local Count = 0
	local First: any = nil

	Walk.Declarations(Declarations, function(Declaration: any)
		if Declaration.Type ~= "State" then
			return
		end

		Count += 1
		First = First or Declaration
		local Identifier = Declaration.Tokens.Identifier
		local Value = Declaration.Value
		local Record = Value.Record
		local Fields = Record.Value.Values

		if #Fields == 0 then
			Error.new(Error.AnalyzeInvalidState, Source, `State "{Declaration.Name}" has no fields`, File)
				:Primary(Identifier, "Add fields to its Record")
				:Emit()
		end

		if #Fields > MAX_FIELDS then
			Error.new(Error.AnalyzeInvalidState, Source, `State "{Declaration.Name}" has too many fields`, File)
				:Primary(Identifier, `This record has {#Fields} fields; a state record holds at most {MAX_FIELDS}`)
				:Note("A delta names its changed fields in one 32-bit mask.")
				:Emit()
		end

		if Value.KeyBy then
			local Found: any = nil
			for _, Field in Fields do
				if Field.Name == Value.KeyBy then
					Found = Field
					break
				end
			end

			if not Found then
				Error.new(
					Error.AnalyzeInvalidState,
					Source,
					`State "{Declaration.Name}" has no field "{Value.KeyBy}"`,
					File
				)
					:Primary(Identifier, `KeyBy names "{Value.KeyBy}", which its Record does not hold`)
					:Note("Name a top-level field of the Record.")
					:Emit()
			elseif not KeyEligible(Found) then
				Error.new(
					Error.AnalyzeInvalidState,
					Source,
					`State "{Declaration.Name}" cannot key by "${Value.KeyBy}"`,
					File
				)
					:Primary(Identifier, "A key must be a bool, integer, string or enum")
					:Note("Key by an exact, scalar field so both sides agree on who sees the record.")
					:Emit()
			end
		end

		local Measured = Size.Sealed(Record)
		if Measured.Unbounded or Measured.Max > MAX_RECORD_BYTES then
			Error.new(Error.AnalyzeInvalidState, Source, `State "{Declaration.Name}" has an unbounded record`, File)
				:Primary(Identifier, `Worst-case record size is over {MAX_RECORD_BYTES} bytes or unbounded`)
				:Note("Bound variable-length fields with ranges, such as string(1..64) or u8[..16].")
				:Emit()
		end
	end)

	if Count > 254 then
		Error.new(Error.AnalyzeInvalidState, Source, "Too many state declarations", File)
			:Primary(First.Tokens.Identifier, `There are {Count} states; at most 254 fit the state header`)
			:Emit()
	end
end

return StateRules
