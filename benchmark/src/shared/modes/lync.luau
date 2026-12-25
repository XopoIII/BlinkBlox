--> Definition.blink's benches as Lync packets, each behind `Fire` and `On` as BlinkBlox's are.
--> Lync is a runtime library: the schema is built when both sides require this module, and its
--> flush runs on Heartbeat as a game's would. Its per-flush state budget is raised to the harness's
--> budget, though these benches send packets rather than sets.
local Lync = require("../../../packages/lync")
local RunService = game:GetService("RunService")

local Entity = Lync.struct({
	id = Lync.int(0, 255),
	x = Lync.int(0, 255),
	y = Lync.int(0, 255),
	z = Lync.int(0, 255),
	orientation = Lync.int(0, 255),
	animation = Lync.int(0, 255),
})

local Namespace = Lync.define("bench", {
	Booleans = Lync.packet(Lync.array(Lync.bool(), 0, 1000)),
	Entities = Lync.packet(Lync.array(Entity, 0, 1000)),
	BooleansRandom = Lync.packet(Lync.array(Lync.bool(), 0, 1000)),
	EntitiesRandom = Lync.packet(Lync.array(Entity, 0, 1000)),
	Tiny = Lync.packet(Lync.int(0, 255)),
})

Lync.start()
RunService.Heartbeat:Connect(function()
	Lync.flush(1e9)
end)

local Events = {}
for Name, Packet in Namespace do
	Events[Name] = {
		Fire = function(Value)
			Packet:fireServer(Value)
		end,
		On = function(Callback)
			Packet:onServer(function(Value, Player)
				Callback(Player, Value)
			end)
		end,
	}
end

return Events
