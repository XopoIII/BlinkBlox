--!strict
--!native
--!optimize 2

--- The `state` declaration: a table of records the server owns and the client mirrors.
---
--- Part of the parser: every file in src/Parser/ adds methods to the one class in Class.luau,
--- so a method here calls any other through `self` as if they shared a file.

local Error = require("../Modules/Error")
local Grammar = require("../Modules/Grammar")
local ParserClass = require("./Class")

type Parser = ParserClass.Parser
type Token = ParserClass.Token
type StateNode = ParserClass.StateNode
type TypeNode = ParserClass.TypeNode

local Parser = ParserClass.Class

function Parser.State(self: Parser, Name: Token): StateNode
	local Structure = self:Structure(Name, Grammar.STATE)
	local Record = Structure.Record :: TypeNode

	if Record.Type ~= "Struct" then
		self:Diagnostic(Error.AnalyzeInvalidState, "A state's Record must be a struct")
			:Primary(Name, "Declare Record: struct { ... } inline")
			:Note("The state needs every field inline to build the field mask it sends deltas with.")
			:Emit()
	end

	return {
		Type = "State",
		Name = Name.Value,
		Value = {
			Record = Record :: ParserClass.Struct,
			KeyBy = Structure.KeyBy,
		},
		Tokens = {
			Identifier = Name,
		},
	}
end

return Parser
