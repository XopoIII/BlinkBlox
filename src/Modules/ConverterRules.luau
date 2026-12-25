--!strict
--- Checks for `converter` declarations.
local Error = require("./Error")
local Walk = require("./Walk")

local ConverterRules = {}

function ConverterRules.Check(Source: string, File: string?, Declarations: { any }, Options: any)
	Walk.Declarations(Declarations, function(Declaration: any)
		if Declaration.Type ~= "Converter" then
			return
		end
		if not Options.Codecs then
			Error.new(Error.AnalyzeMissingCodecs, Source, `Converter "{Declaration.Name}" needs option Codecs`, File)
				:Primary(Declaration.Tokens.Identifier, 'Add option Codecs = "path.to.module" at the top of the file')
				:Note("The generated code requires that module for the converter's Lift and Lower functions.")
				:Emit()
		end
	end)
end

return ConverterRules
