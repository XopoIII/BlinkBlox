--!strict
--- Scenarios.luau's paths, run on every tool the benchmark compares. Run from this directory, after
--- `luneblox run build --download` has fetched the tools and packages:
---
---     luneblox run Rivals                      every scenario and tool, natively compiled and interpreted
---     luneblox run Rivals -- Broadcast         only the scenarios whose name contains "Broadcast"
---     luneblox run Rivals -- --frames 50       fewer frames
---     luneblox run Rivals -- --tools blink,zap only these tools
---     luneblox run Rivals -- --no-batch      BlinkBlox with option BatchUnreliable = false
---     luneblox run Rivals -- --workers 6 --rounds 3 --cpus 0,2,4,6,8,10
---                                            six cells in parallel, three rounds, a P-core each
---
--- Every tool loads through World.luau here, BlinkBlox included, so each pays for the same mocks: a
--- remote call costs the same whoever makes it. Each flushes on its own Heartbeat, as it would in a
--- game. The events are definitions/Scenarios.blink's, declared for each tool in
--- definitions/Scenarios.zap, definitions/Scenarios.upstream.blink and runtime/rivals/modes.
--- BlinkBlox sends state here as plain unreliable events, as the others must: its streams have no
--- counterpart to compare with, and Scenarios.luau times them.
---
--- Packet has no unreliable channel, so it runs only the reliable scenarios, and a scenario a tool
--- cannot run is left out of its rows rather than run another way.
local fs = require("@lune/fs")
local process = require("@lune/process")
local runtime = require("../.lune/libs/runtime")
runtime.ballast()
runtime.quiet()

local Apis = require("./runtime/rivals/Apis")
local Attributes = require("../src/Modules/Attributes")
local Generator = require("../src/Generator")
local Names = require("./Names")
local Parallel = require("./Parallel")
local Parser = require("../src/Parser")
local Tools = require("./runtime/Tools")
local Version = require("../src/Modules/Version")
local World = require("./runtime/World")

local WARMUP_FRAMES = 10
--> What each Heartbeat tells the tools a frame took; see the same constant in runtime/Tools.luau.
local FRAME = 1 / 30

local ORDER = {
	"blink",
	"upstream",
	"zap",
	"bytenet",
	"packet",
	"quicknet",
	"warp",
	"satset",
	"lync",
	"netray",
	"netray-checked",
	"netray-fields",
}
local REQUIRES: { [string]: { string } } = {
	upstream = { "runtime/rivals/upstream/Server.luau" },
	zap = { "runtime/rivals/zap/Server.luau" },
	bytenet = { "packages/bytenet/init.luau" },
	packet = { "packages/packet/init.luau" },
	quicknet = { "packages/quicknet/init.luau" },
	warp = { "packages/warp/init.luau" },
	satset = { "packages/satset/init.luau" },
	lync = { "packages/lync/init.luau" },
	netray = { "runtime/rivals/netray/Server.luau", "runtime/rivals/netray/Types.luau" },
	["netray-checked"] = { "runtime/rivals/netray-checked/Server.luau", "runtime/rivals/netray-checked/Types.luau" },
	["netray-fields"] = { "runtime/rivals/netray-fields/Server.luau", "runtime/rivals/netray-fields/Types.luau" },
}

local Frames = 200
--> `--no-batch`: BlinkBlox built with `option BatchUnreliable = false`. The option defaults to true,
--> which gathers a frame's unreliable events; this is the row for a schema that turns that off.
local Batch = true
local Filter: string? = nil
local Only: { string }? = nil
local Workers = 1
local Rounds = 1
local Cpus: { number }? = nil
--> Internal: one scenario, mode and tool, printed as a row. The parallel parent sets it.
local Cell: { Scenario: string, Native: boolean, Tool: string }? = nil
do
	local Index = 1
	while Index <= #process.args do
		local Argument = process.args[Index]
		if Argument == "--" then
			--> What `luneblox run Rivals -- ...` passes through ahead of the arguments.
		elseif Argument == "--no-batch" then
			Batch = false
		elseif Argument == "--frames" then
			Frames = assert(tonumber(process.args[Index + 1]), "--frames takes a number")
			Index += 1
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
				Scenario = assert(process.args[Index + 1], "--cell takes a scenario, a mode and a tool"),
				Native = process.args[Index + 2] == "native",
				Tool = assert(process.args[Index + 3], "--cell takes a scenario, a mode and a tool"),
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

--> BlinkBlox's modules, compiled from this tree into the directory its mode requires. A parallel
--> child reads the files its parent wrote; writing them from every child would race.
if not Cell then
	local Source = fs.readFile("./definitions/Scenarios.blink")
	local Tree = Parser.new("./definitions/", "Scenarios.blink", nil, Attributes.new(nil)):Parse(Source)
	Tree.Value.Options.BatchUnreliable = Batch
	fs.writeDir("./runtime/rivals/blink")
	fs.writeFile("./runtime/rivals/blink/Server.luau", Generator.Generate("Server", Tree))
	fs.writeFile("./runtime/rivals/blink/Client.luau", Generator.Generate("Client", Tree))
end

local function Missing(Name: string): string?
	for _, Path in REQUIRES[Name] or {} do
		if not fs.isFile(Path) then
			return `{Path} is missing; run \`luneblox run build --download\` first`
		end
	end
	return nil
end

local function Median(Samples: { number }): number
	table.sort(Samples)
	return Samples[math.clamp(math.ceil(#Samples * 0.5), 1, #Samples)]
end

type Result = { Fire: number, Flush: number, Decode: number, Calls: number, Bytes: number }

local function Run(Tool: string, Scenario: any, Api: Apis.Api, Native: boolean): Result
	--> Every Rivals scenario runs with the mock's `typeof` answering "Instance": its players and
	--> parts are instances, and a tool that type-checks what it is handed -- NetRay does, on every
	--> send -- must be answered as Roblox would answer. The replaced builtin is no longer a fastcall,
	--> so each tool pays the mock's closure once per query, the same as the others; scenarios used to
	--> turn it on one at a time, and the first two that needed it found out the hard way.
	local Universe = World.Universe(Native, Tools.Mounts(), Scenario.Players, true)
	local Parts = {}
	for Index = 1, 16 do
		Parts[Index] = World.Part(`Part{Index}`)
	end
	(Universe :: any).Parts = Parts

	local Mode = `runtime/rivals/modes/{Tool}.luau`
	local ServerWorld = World.new(Universe, true)
	local Server = ServerWorld.Require(Mode)
	local ClientWorld = World.new(Universe, false)
	local Client = ClientWorld.Require(Mode)
	World.Settle(Universe)

	if Api.Setup then
		Api.Setup(Server, Client, Universe)
	end

	--> The harness mounts one client module for a crowd of fifty server players. NetRay's compressed
	--> FireAll sends one packet only after every player has asked for its history, so prime the other
	--> forty-nine with the same nil request a real client sends, before the timed frames.
	if (Tool == "netray-checked" or Tool == "netray-fields") and Scenario.Name == "Broadcast" then
		local Reliable = Universe.ReplicatedStorage:FindFirstChild("NetRay_RELIABLE")
		if Reliable then
			for _, Player in Universe.Crowd do
				Reliable.OnServerEvent:Fire(Player, nil)
			end
			table.clear(Universe.Outbox)
			table.clear(Universe.Inbox)
			Universe.Calls, Universe.Bytes = 0, 0
		end
	end

	local Received = 0
	Api.Listen(Server, Client, function()
		Received += 1
	end)

	local FireTimes, FlushTimes, DecodeTimes = {}, {}, {}
	local Calls, Bytes = 0, 0
	local Sender = if Scenario.FromServer then ServerWorld else ClientWorld

	runtime.collect()
	for Frame = 1, WARMUP_FRAMES + Frames do
		table.clear(Universe.Outbox)
		table.clear(Universe.Inbox)
		Universe.Calls = 0
		Universe.Bytes = 0
		Received = 0

		local Start = os.clock()
		Api.Fire(Server, Client, Universe, Frame)
		local Fired = os.clock()
		Sender.Heartbeat:Fire(FRAME)
		World.Drain(Universe)
		local Flushed = os.clock()

		if Scenario.FromServer then
			for _, Packet in Universe.Inbox do
				(Packet :: any).Remote.OnClientEvent:Fire(Packet.Buffer, Packet.Instances, World.Rest(Packet))
			end
		else
			for _, Packet in Universe.Outbox do
				(Packet :: any).Remote.OnServerEvent:Fire(
					Universe.Player,
					Packet.Buffer,
					Packet.Instances,
					World.Rest(Packet)
				)
			end
		end
		World.Drain(Universe)
		local Decoded = os.clock()

		assert(
			Received == Scenario.Expected,
			`{Tool} {Scenario.Name}: frame {Frame} decoded {Received} events, expected {Scenario.Expected}`
		)

		if Frame > WARMUP_FRAMES then
			table.insert(FireTimes, (Fired - Start) * 1000)
			table.insert(FlushTimes, (Flushed - Fired) * 1000)
			table.insert(DecodeTimes, (Decoded - Flushed) * 1000)
			Calls += Universe.Calls
			Bytes += Universe.Bytes
		end

		--> A compressed server event asks the server for its history the first time it arrives, and
		--> NetRay sends one packet to everyone only once every client has answered. That request is
		--> sent while the packet is decoded; delivering it here, after the frame has been timed,
		--> completes the handshake without charging the scenario for a reply it is not measuring.
		if Scenario.FromServer then
			for _, Packet in Universe.Outbox do
				(Packet :: any).Remote.OnServerEvent:Fire(
					Universe.Player,
					Packet.Buffer,
					Packet.Instances,
					World.Rest(Packet)
				)
			end
			table.clear(Universe.Outbox)
			World.Drain(Universe)
		end
	end

	return {
		Fire = Median(FireTimes),
		Flush = Median(FlushTimes),
		Decode = Median(DecodeTimes),
		Calls = Calls / Frames,
		Bytes = Bytes / Frames,
	}
end

local function Row(Tool: string, Scenario: any, Api: Apis.Api, Native: boolean): string
	local Result = Run(Tool, Scenario, Api, Native)
	local Cells: { string } = {
		Names.Display(Tool),
		if Native then "native" else "interpreted",
		string.format("%.3f", Result.Fire),
		string.format("%.3f", Result.Flush),
		string.format("%.3f", Result.Decode),
		string.format("%.1f", Result.Calls),
		string.format("%.1f", Result.Bytes),
	}
	return `|{table.concat(Cells, "|")}|`
end

if Cell then
	local Scenario: any = nil
	for _, Candidate in Apis.SCENARIOS do
		if Candidate.Name == Cell.Scenario then
			Scenario = Candidate
			break
		end
	end
	assert(Scenario, `No scenario named {Cell.Scenario}`)

	local Tool = assert(Apis.APIS[Cell.Tool], `No tool named {Cell.Tool}`)
	local Api = assert(Tool[Cell.Scenario], `{Cell.Tool} does not run {Cell.Scenario}`)
	print(Row(Cell.Tool, Scenario, Api, Cell.Native))
	return
end

local Selected: { string } = {}
for _, Name in ORDER do
	if Only and not table.find(Only, Name) then
		continue
	end
	local Reason = Missing(Name)
	if Reason then
		print(`Skipping {Name}: {Reason}`)
	else
		table.insert(Selected, Name)
	end
end

runtime.notice("These timings")
print(
	`BlinkBlox {Version.Current}, {Frames} frames, times in ms per frame, {Apis.CROWD} players where a crowd, on {runtime.description}`
)
print(Tools.LIFTED)

local Keys: { string } = {}
local Jobs: { { Args: { string } } } = {}
for _, Scenario in Apis.SCENARIOS do
	if Filter and not string.find(Scenario.Name, Filter, 1, true) then
		continue
	end

	for _, Native in { true, false } do
		local Mode = if Native then "native" else "interpreted"
		for _, Tool in Selected do
			if not Apis.APIS[Tool][Scenario.Name] then
				continue
			end

			local Arguments: { string } = { "--cell", Scenario.Name, Mode, Tool, "--frames", tostring(Frames) }
			if not Batch then
				table.insert(Arguments, "--no-batch")
			end
			table.insert(Keys, `{Scenario.Name}|{Mode}|{Tool}`)
			table.insert(Jobs, { Args = Arguments })
		end
	end
end

local Rows = Parallel.Run(Jobs, {
	Script = "Rivals",
	Workers = Workers,
	Rounds = Rounds,
	Cpus = Cpus,
	Decimals = { 3, 3, 3, 1, 1 },
})

local ByKey: { [string]: { string } } = {}
for Index, Key in Keys do
	ByKey[Key] = Rows[Index]
end

for _, Scenario in Apis.SCENARIOS do
	if Filter and not string.find(Scenario.Name, Filter, 1, true) then
		continue
	end

	print("")
	print(`### {Scenario.Name}`)
	print("")
	print("|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|")
	print("|---|---|---|---|---|---|---|")

	for _, Native in { true, false } do
		local Mode = if Native then "native" else "interpreted"
		for _, Tool in Selected do
			if not Apis.APIS[Tool][Scenario.Name] then
				continue
			end

			local Row = assert(ByKey[`{Scenario.Name}|{Mode}|{Tool}`], `{Tool} has no row on {Scenario.Name}`)
			print(`|{table.concat(Row, "|")}|`)
		end
	end
end

runtime.notice("These timings")
