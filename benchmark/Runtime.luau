--!strict
--- What each tool's modules cost, measured without Roblox. Run from this directory:
---
---     luneblox run Runtime                   every bench, natively compiled and interpreted
---     luneblox run Runtime -- Entities       only the benches whose name contains "Entities"
---     luneblox run Runtime -- --frames 50    fewer frames, for a quick look
---     luneblox run Runtime -- --tools blink,zap  only these tools
---     luneblox run Runtime -- --traffic      BlinkBlox built with option TrafficStats, to price it
---     luneblox run Runtime -- --validations  BlinkBlox built with option WriteValidations, to price it
---     luneblox run Runtime -- --workers 6 --rounds 3 --cpus 0,2,4,6,8,10
---                                            six cells in parallel, three rounds, a P-core each
---
--- Studio's own benchmark (run.luau, generate.luau) reports frame rate and bandwidth, and neither
--- isolates a tool's own work: Studio caps the frame rate at 60, and Roblox compresses each packet
--- before counting its bytes. This one times the three things a tool does -- a frame's thousand
--- Fires, the flush that turns them into packets, and the server decoding those packets and calling
--- its listener -- each on its own, and counts the bytes each event cost: as the encoder wrote them,
--- and after zstd, which is what Roblox compresses a remote's packets with.
---
--- It runs every tool Studio compares -- BlinkBlox, Blink, zap, ByteNet, Packet, QuickNet, Warp, Satset -- on the same pools, so
--- the tools can be compared where Studio cannot: interpreted, as most Roblox clients run code, and
--- decoding, which Studio does not time. See runtime/Tools.luau for how each is loaded.
---
--- Each bench runs twice per tool. `native` is what a Roblox server runs: modules that declare
--- `--!native` natively compiled, and the rest interpreted -- Packet declares it nowhere, so its two
--- rows are both interpreted. `interpreted` is what most players' clients run.
local fs = require("@lune/fs")
local process = require("@lune/process")
local runtime = require("../.lune/libs/runtime")
runtime.ballast()
runtime.quiet()
local serde = require("@lune/serde")

local Attributes = require("../src/Modules/Attributes")
local Generator = require("../src/Generator")
local Names = require("./Names")
local Parallel = require("./Parallel")
local Parser = require("../src/Parser")
local Tools = require("./runtime/Tools")
local Version = require("../src/Modules/Version")

local EVENTS_PER_FRAME = 1000
local WARMUP_FRAMES = 10
local BENCHES = { "Booleans", "Entities", "BooleansRandom", "EntitiesRandom", "Tiny" }
--> Benches only this file runs, and the tools whose modes declare them. The rest are Studio's, shared
--> with it. Satset and NetRay declare Tiny because it frames a run of one event apart from the rest.
local LOCAL_BENCHES: { [string]: { [string]: boolean } } =
	{ Tiny = { blink = true, satset = true, lync = true, netray = true, ["netray-checked"] = true } }

local Frames = 200
local Filter: string? = nil
local Only: { string }? = nil
local Traffic = false
local Validations = false
local SourcesDirectory: string? = nil
local Workers = 1
local Rounds = 1
local Cpus: { number }? = nil
--> Set in a child: the one bench, mode and tool it times; see the loop at the end.
local Cell: { Bench: string, Native: boolean, Name: string }? = nil
do
	local Index = 1
	while Index <= #process.args do
		local Argument = process.args[Index]
		if Argument == "--" then
			--> What `luneblox run Runtime -- ...` passes through ahead of the arguments.
		elseif Argument == "--frames" then
			Frames = assert(tonumber(process.args[Index + 1]), "--frames takes a number")
			Index += 1
		elseif Argument == "--sources" then
			SourcesDirectory = assert(process.args[Index + 1], "--sources takes a directory")
			Index += 1
		elseif Argument == "--traffic" then
			Traffic = true
		elseif Argument == "--validations" then
			Validations = true
		elseif Argument == "--workers" then
			Workers = assert(tonumber(process.args[Index + 1]), "--workers takes a number")
			Index += 1
		elseif Argument == "--rounds" then
			Rounds = assert(tonumber(process.args[Index + 1]), "--rounds takes a number")
			Index += 1
		elseif Argument == "--cpus" then
			Cpus = {}
			for Cpu in string.gmatch(assert(process.args[Index + 1], "--cpus takes a list"), "[^,]+") do
				Cpus[#Cpus + 1] = assert(tonumber(Cpu), "--cpus takes a list of numbers")
			end
			Index += 1
		elseif Argument == "--cell" then
			Cell = {
				Bench = assert(process.args[Index + 1], "--cell takes a bench, a mode and a tool"),
				Native = process.args[Index + 2] == "native",
				Name = assert(process.args[Index + 3], "--cell takes a bench, a mode and a tool"),
			}
			Index += 3
		elseif Argument == "--tools" then
			Only = string.split(assert(process.args[Index + 1], "--tools takes a list"), ",")
			Index += 1
		else
			Filter = Argument
		end
		Index += 1
	end
end

--> The schema Studio's benchmark compiles, with the client flushing when told to rather than on a
--> Heartbeat that does not exist here.
local function Generate(): (string, string)
	--> Another version's modules, generated from the same schema with `option ManualReplication = true`:
	--> the only way to time two versions in one harness.
	if SourcesDirectory then
		return fs.readFile(`{SourcesDirectory}/Server.luau`), fs.readFile(`{SourcesDirectory}/Client.luau`)
	end
	local Source = fs.readFile("./definitions/Definition.blink")
	local Tree = Parser.new("./definitions/", "Definition.blink", nil, Attributes.new(nil)):Parse(Source)
	Tree.Value.Options.ManualReplication = true
	Tree.Value.Options.TrafficStats = Traffic
	Tree.Value.Options.WriteValidations = Validations

	return Generator.Generate("Server", Tree), Generator.Generate("Client", Tree)
end

local function LoadPool(Name: string): { any }
	--> As benches/init.luau does in Studio, so each pool is the same on every run.
	math.randomseed(0)
	local Directory = if LOCAL_BENCHES[Name] then "./runtime/benches" else "./src/shared/benches"
	return (require :: any)(`{Directory}/{Name}`)
end

local function Percentile(Sorted: { number }, Percent: number): number
	return Sorted[math.clamp(math.ceil(#Sorted * Percent), 1, #Sorted)]
end

type Summary = { Median: number, P90: number, P99: number }

local function Summarise(Samples: { number }): Summary
	table.sort(Samples)
	return {
		Median = Percentile(Samples, 0.5),
		P90 = Percentile(Samples, 0.9),
		P99 = Percentile(Samples, 0.99),
	}
end

type Result = {
	Fire: Summary,
	Flush: Summary,
	Decode: Summary,
	Bytes: number,
	Compressed: number,
}

--> Roblox compresses what a remote sends with zstd at a level it does not document. Lune's own
--> default is the highest, which finds three-byte repeats Roblox does not: it took BlinkBlox's index
--> and length back from every random boolean array, 125.82 bytes an event where Studio measured
--> 128.26. Every level from 1 to 9 gives 128.01 here and matches Studio on all four benches, so this
--> is zstd's own default, 3.
local ZSTD_LEVEL = 3

local function Compressed(Packets: { Tools.Sent }): number
	local Total = 0
	for _, Packet in Packets do
		Total += #serde.compress("zstd", buffer.tostring(Packet.Buffer), ZSTD_LEVEL)
	end
	return Total
end

local function Run(Tool: Tools.Tool, Bench: string, Pool: { any }): Result
	local Fire = Tool.Fire
	local Flush = Tool.Flush
	local Deliver = Tool.Deliver

	local Received = 0
	local First: any = nil
	Tool.Listen(function(Value)
		Received += 1
		if First == nil then
			First = Value
		end
	end)

	local FireTimes, FlushTimes, DecodeTimes = {}, {}, {}
	local Bytes, CompressedBytes, Compressions = 0, 0, 0
	local PoolSize = #Pool
	local Sent = 0

	runtime.collect()
	for Frame = 1, WARMUP_FRAMES + Frames do
		local Start = os.clock()
		for _ = 1, EVENTS_PER_FRAME do
			Fire(Pool[Sent % PoolSize + 1])
			Sent += 1
		end
		local Fired = os.clock()
		local Packets = Flush()
		local Flushed = os.clock()
		assert(#Packets > 0, `{Bench}: the client flushed nothing`)

		local DecodeStart = os.clock()
		Deliver(Packets)
		local Decoded = os.clock()

		if Frame > WARMUP_FRAMES then
			table.insert(FireTimes, (Fired - Start) * 1000)
			table.insert(FlushTimes, (Flushed - Fired) * 1000)
			table.insert(DecodeTimes, (Decoded - DecodeStart) * 1000)
			for _, Packet in Packets do
				Bytes += buffer.len(Packet.Buffer)
			end
			--> Compressing every frame would take longer than the run; a tenth of them is plenty.
			if Frame % 10 == 0 then
				Compressions += 1
				CompressedBytes += Compressed(Packets)
			end
		end
	end

	--> A benchmark of a codec that decodes the wrong thing measures nothing.
	assert(Received == Sent, `{Bench}: the server received {Received} of {Sent} events`)
	if type(First) == "table" then
		assert(#First == #Pool[1], `{Bench}: the first event decoded to a different length`)
	else
		assert(First == Pool[1], `{Bench}: the first event decoded to a different value`)
	end

	return {
		Fire = Summarise(FireTimes),
		Flush = Summarise(FlushTimes),
		Decode = Summarise(DecodeTimes),
		Bytes = Bytes / (Frames * EVENTS_PER_FRAME),
		Compressed = CompressedBytes / (Compressions * EVENTS_PER_FRAME),
	}
end

local function Format(Value: number): string
	return string.format("%.3f", Value)
end

--- One tool's row for one bench and mode.
local function Row(Bench: string, Native: boolean, Name: string): string
	local ServerSource, ClientSource = Generate()
	local Sources = { Server = ServerSource, Client = ClientSource }
	--> A fresh load per run: listeners, buffers and the inbound budget start from nothing.
	local Result = Run(Tools.Load(Name, Native, Bench, Sources), Bench, LoadPool(Bench))
	local Cells: { string } = {
		Names.Display(Name),
		if Native then "native" else "interpreted",
		Format(Result.Fire.Median),
		Format(Result.Fire.P99),
		Format(Result.Flush.Median),
		Format(Result.Decode.Median),
		Format(Result.Decode.P99),
		string.format("%.2f", Result.Bytes),
		string.format("%.2f", Result.Compressed),
	}
	return `|{table.concat(Cells, "|")}|`
end

if Cell then
	print(Row(Cell.Bench, Cell.Native, Cell.Name))
	return
end

local Selected: { string } = {}
for _, Name in Tools.ORDER do
	if Only and not table.find(Only, Name) then
		continue
	end
	local Missing = Tools.Missing(Name)
	if Missing then
		print(`Skipping {Name}: {Missing}`)
	else
		table.insert(Selected, Name)
	end
end

runtime.notice("These timings")
local Label = if SourcesDirectory then `modules from {SourcesDirectory}` else Version.Current
local Built = `{if Traffic then " with TrafficStats" else ""}{if Validations then " with WriteValidations" else ""}`
print(
	`BlinkBlox {Label}{Built}, {Frames} frames of {EVENTS_PER_FRAME} events, times in ms per frame, on {runtime.description}`
)
print(Tools.LIFTED)

local Extra: { string } = {}
if SourcesDirectory then
	table.insert(Extra, "--sources")
	table.insert(Extra, SourcesDirectory)
end
if Traffic then
	table.insert(Extra, "--traffic")
end
if Validations then
	table.insert(Extra, "--validations")
end

--> Each row in a process of its own. In one process every tool inherited the heap and the
--> allocator's state the ones before it left, and the first paid for growing them: BlinkBlox,
--> always first, decoded Booleans natively in 6.5 ms, and in 2.9 when it ran last, where QuickNet
--> took 3.6 in sixth place and 7.4 in first. Every row now starts from the same process.
local Keys: { string } = {}
local Jobs: { { Args: { string } } } = {}
for _, Bench in BENCHES do
	if Filter and not string.find(Bench, Filter, 1, true) then
		continue
	end

	for _, Native in { true, false } do
		local Mode = if Native then "native" else "interpreted"
		for _, Name in Selected do
			if LOCAL_BENCHES[Bench] and not LOCAL_BENCHES[Bench][Name] then
				continue
			end

			local Arguments: { string } = { "--cell", Bench, Mode, Name, "--frames", tostring(Frames) }
			for _, Argument in Extra do
				table.insert(Arguments, Argument)
			end
			table.insert(Keys, `{Bench}|{Mode}|{Name}`)
			table.insert(Jobs, { Args = Arguments })
		end
	end
end

local Rows = Parallel.Run(Jobs, {
	Script = "Runtime",
	Workers = Workers,
	Rounds = Rounds,
	Cpus = Cpus,
	Decimals = { 3, 3, 3, 3, 3, 2, 2 },
})

local ByKey: { [string]: { string } } = {}
for Index, Key in Keys do
	ByKey[Key] = Rows[Index]
end

for _, Bench in BENCHES do
	if Filter and not string.find(Bench, Filter, 1, true) then
		continue
	end

	print("")
	print(`### {Bench}`)
	print("")
	print("|Tool|Code|Fire median|Fire p99|Flush median|Decode median|Decode p99|Bytes/event|zstd bytes/event|")
	print("|---|---|---|---|---|---|---|---|---|")

	for _, Native in { true, false } do
		local Mode = if Native then "native" else "interpreted"
		for _, Name in Selected do
			if LOCAL_BENCHES[Bench] and not LOCAL_BENCHES[Bench][Name] then
				continue
			end

			local Row = assert(ByKey[`{Bench}|{Mode}|{Name}`], `{Name} has no row on {Bench}`)
			print(`|{table.concat(Row, "|")}|`)
		end
	end
end

runtime.notice("These timings")
