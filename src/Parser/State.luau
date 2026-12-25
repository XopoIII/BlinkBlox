--!strict
--!native
--!optimize 2

--- The `state` declaration: a table of records the server owns and the client mirrors.
---
--- Part of the parser: every file in src/Parser/ adds methods to the one class in Class.luau,
--- so a method here calls any other through `self` as if they shared a file.

local Error = require("../Modules/Error")
local ParserClass = require("./Class")

type Parser = ParserClass.Parser
type Token = ParserClass.Token
type StateNode = ParserClass.StateNode
type TypeNode = ParserClass.TypeNode

local Parser = ParserClass.Class

function Parser.State(self: Parser, Name: Token): StateNode
	local Record: TypeNode? = nil
	local KeyBy: string? = nil
	local Newest: { [string]: number }? = nil
	local Seen: { [string]: boolean } = {}

	local function Duplicate(Token: Token)
		self:Diagnostic(Error.AnalyzeDuplicateField, `Field "{Token.Value}" was already specified`)
			:Primary(Token, "Already specified earlier in the structure")
			:Emit()
	end

	local function InvalidHz(Token: Token)
		self:Diagnostic(Error.ParserUnknownOption, `Invalid value for "Newest"`)
			:Primary(Token, "Expected a number greater than zero")
			:Emit()
	end

	self:List("OpenBraces", "CloseBraces", function()
		local Field = self:ConsumeText()
		self:Consume("FieldAssign")

		if Seen[Field.Value] then
			Duplicate(Field)
		end
		Seen[Field.Value] = true

		if Field.Value == "Record" then
			Record = self:Type(Name, nil, true)
		elseif Field.Value == "KeyBy" then
			KeyBy = self:ConsumeText().Value
		elseif Field.Value == "Newest" then
			local Rates: { [string]: number } = {}
			self:List("OpenBraces", "CloseBraces", function()
				local FieldName = self:ConsumeText()
				self:Consume("FieldAssign")
				local HzToken = self:Consume("Number")
				local Hz = tonumber(HzToken.Value)
				if not Hz or Hz <= 0 or Hz ~= Hz or Hz == math.huge then
					InvalidHz(HzToken)
				end
				if Rates[FieldName.Value] ~= nil then
					Duplicate(FieldName)
				end
				Rates[FieldName.Value] = Hz :: number
			end)
			Newest = Rates
		else
			self:Diagnostic(Error.ParserUnknownOption, `Unknown option "{Field.Value}"`)
				:Primary(Field, 'Expected one of "Record" or "KeyBy" or "Newest"')
				:Emit()
		end
	end)

	if Record == nil then
		self:Diagnostic(Error.ParserExpectedExtraToken, 'Field "Record" is missing')
			:Primary(Name, 'Add the missing field "Record"')
			:Emit()
	end
	local Chosen = Record :: TypeNode
	if Chosen.Type ~= "Struct" then
		self:Diagnostic(Error.AnalyzeInvalidState, "A state's Record must be a struct")
			:Primary(Name, "Declare Record: struct { ... } inline")
			:Note("The state needs every field inline to build the field mask it sends deltas with.")
			:Emit()
	end

	return {
		Type = "State",
		Name = Name.Value,
		Value = {
			Record = Chosen :: ParserClass.Struct,
			KeyBy = KeyBy,
			Newest = Newest,
		},
		Tokens = {
			Identifier = Name,
		},
	}
end

return Parser
