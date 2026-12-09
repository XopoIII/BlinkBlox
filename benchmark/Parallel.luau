--!strict
--- Runs benchmark cells as separate processes, several at a time, and takes the median of the
--- rounds. Every benchmark script already runs one cell per process; this only changes how many are
--- in flight and how their rows are gathered.
---
---     Parallel.Run(Jobs, { Script = "Runtime", Workers = 6, Rounds = 3, Cpus = { 0, 2, 4, 6, 8, 10 }, Decimals = { 3, 3, 3, 3, 3, 2, 2 } })
---
--- `Cpus` are zero-based logical processor numbers. On Windows each child is launched through
--- `start /affinity` at high priority; on Linux through `taskset`; elsewhere the list is ignored.
--- The caller keeps `Workers` at or below `#Cpus` so no two children share a core.
local process = require("@lune/process")
local runtime = require("../.lune/libs/runtime")
local task = require("@lune/task")

export type Job = {
	Args: { string },
}

export type Options = {
	Script: string,
	Workers: number,
	Rounds: number,
	Cpus: { number }?,
	--> Decimal places for every column after the first two (the labels), in table order.
	Decimals: { number },
}

local Parallel = {}

local function Trimmed(Line: string): string
	return (string.gsub(Line, "^%s*(.-)%s*$", "%1"))
end

--> The last Markdown row a child printed. A warning on stdout cannot hide it.
local function Row(Output: string): { string }
	local Found: { string }? = nil
	for Line in string.gmatch(Output, "[^\r\n]+") do
		local Pattern = Trimmed(Line)
		if string.sub(Pattern, 1, 1) == "|" and string.sub(Pattern, -1) == "|" then
			local Cells = string.split(Pattern, "|")
			table.remove(Cells, 1)
			table.remove(Cells)
			Found = Cells
		end
	end

	assert(Found, `The child printed no row:\n{Output}`)
	return Found :: { string }
end

local function Median(Samples: { number }): number
	table.sort(Samples)
	return Samples[math.max(1, math.ceil(#Samples * 0.5))]
end

local function Aggregate(Rows: { { string } }, Decimals: { number }): { string }
	local Result = table.clone(Rows[1])
	for Column = 3, #Result do
		local Samples = {}
		for _, Cells in Rows do
			local Value = tonumber(Cells[Column])
			assert(Value, `Column {Column} is not a number: {Cells[Column]}`)
			table.insert(Samples, Value)
		end

		local Places = Decimals[Column - 2] or 3
		Result[Column] = string.format(`%.{Places}f`, Median(Samples))
	end
	return Result
end

--> The command that runs one cell, wrapped in the platform's affinity launcher when asked.
local function Command(Script: string, Args: { string }, Cpu: number?): (string, { string })
	local Full: { string } = { "run", Script, "--" }
	for _, Argument in Args do
		table.insert(Full, Argument)
	end

	if Cpu ~= nil and process.os == "windows" then
		local Wrapped = {
			"/c",
			"start",
			"",
			"/affinity",
			string.format("0x%X", bit32.lshift(1, Cpu)),
			"/high",
			"/b",
			"/wait",
			runtime.command,
		}
		for _, Argument in Full do
			table.insert(Wrapped, Argument)
		end
		return "cmd", Wrapped
	elseif Cpu ~= nil and process.os == "linux" then
		local Wrapped = { "-c", tostring(Cpu), runtime.command }
		for _, Argument in Full do
			table.insert(Wrapped, Argument)
		end
		return "taskset", Wrapped
	end

	return runtime.command, Full
end

--- Runs every job `Options.Rounds` times and returns one row per job, in the order given.
function Parallel.Run(Jobs: { Job }, Options: Options): { { string } }
	if Options.Workers < 1 then
		error("--workers must be at least 1", 0)
	end
	if Options.Rounds < 1 then
		error("--rounds must be at least 1", 0)
	end
	if Options.Cpus and #Options.Cpus < Options.Workers then
		error(`--workers {Options.Workers} needs {Options.Workers} CPUs; --cpus has {#Options.Cpus}`, 0)
	end

	local Tasks = {}
	for Index, Job in Jobs do
		for _ = 1, Options.Rounds do
			table.insert(Tasks, { Job = Index, Args = Job.Args })
		end
	end

	local Results: { [number]: { { string } } } = {}
	for Index = 1, #Jobs do
		Results[Index] = {}
	end

	local Free = if Options.Cpus then table.clone(Options.Cpus) else {}
	local Active: { { Child: any, Job: number, Cpu: number? } } = {}
	local Next = 1

	local function Start()
		if Next > #Tasks then
			return
		end

		local Task = Tasks[Next]
		Next += 1
		local Cpu = if Options.Cpus then table.remove(Free, 1) else nil
		local Program, Arguments = Command(Options.Script, Task.Args, Cpu)
		local Child = process.create(Program, Arguments, { cwd = process.cwd })
		table.insert(Active, { Child = Child, Job = Task.Job, Cpu = Cpu })
	end

	for _ = 1, math.min(Options.Workers, #Tasks) do
		Start()
	end

	while #Active > 0 do
		local Entry = table.remove(Active, 1)
		--> Read both streams at once: a failing child can fill its stderr pipe while the parent is
		--> still waiting for stdout to close, and then neither side can move.
		local Errors = ""
		task.spawn(function()
			Errors = Entry.Child.stderr:readToEnd()
		end)
		local Output = Entry.Child.stdout:readToEnd()
		task.wait(0)
		local Status = Entry.Child:status()
		if not Status.ok then
			error(`{Options.Script} exited with {Status.code}:\n{Errors}{Output}`, 0)
		end

		table.insert(Results[Entry.Job], Row(Output))
		if Entry.Cpu ~= nil then
			table.insert(Free, Entry.Cpu)
		end
		Start()
	end

	local Rows = {}
	for Index = 1, #Jobs do
		Rows[Index] = if Options.Rounds == 1 then Results[Index][1] else Aggregate(Results[Index], Options.Decimals)
	end
	return Rows
end

return Parallel
