--> Scenarios.blink's events and state sets as Lync definitions, behind the API Rivals.luau
--> drives. Lync is a runtime library: the schema is defined here, `Lync.start()` opens it, and
--> its flush runs on Heartbeat as a game's would. The per-flush state budget is raised so state is
--> not deferred, as every other tool's limits are lifted.
local Link = require("../../../packages/lync/channel/Link")
local Lync = require("../../../packages/lync")
local Sync = require("../../../packages/lync/state/Sync")
local RunService = game:GetService("RunService")
local IsServer = RunService:IsServer()

local function Unit(Newest: boolean)
	return Lync.struct({
		id = Lync.int(0, 65535),
		x = if Newest then Lync.f32():newest(1000000) else Lync.f32(),
		y = Lync.f32(),
		z = Lync.f32(),
		health = Lync.int(0, 255),
		moving = Lync.bool(),
		crouched = Lync.bool(),
	})
end

local Namespace = Lync.define("scenarios", {
	Snapshot = Lync.packet(Unit(false)),
	Input = Lync.packet(Lync.struct({
		move = Lync.int(0, 255),
		turn = Lync.int(-32768, 32767),
		jump = Lync.bool(),
		sprint = Lync.bool(),
	})):unreliable(),
	Touch = Lync.packet(Lync.struct({
		part = Lync.inst(),
		force = Lync.int(0, 255),
	})),
	WorldState = Lync.packet(Lync.array(Unit(false), 0, 16)):unreliable(),
	SelfState = Lync.packet(Unit(false)):unreliable(),
	Units = Lync.replicate(Unit(false)),
	FastUnits = Lync.replicate(Unit(true)),
})

Lync.start()
RunService.Heartbeat:Connect(function()
	Lync.flush(1e9)
end)

if IsServer then
	--> A real place has every player's client complete the handshake. The bench mounts one client
	--> module for the whole crowd, so admit the roster's other players as their clients would be,
	--> and seed each set's backlog for them, before any scenario runs.
	local Session = Namespace.Snapshot.live.session
	for _, Player in game:GetService("Players"):GetPlayers() do
		if not Session.link.ready[Player] then
			Link.admit(Session.link, Player)
			for _, Id in Session.order do
				Sync.joined(Session.sets[Id], Player)
			end
		end
	end

	local function OnServer(Event: any)
		return function(Callback)
			Event:onServer(function(Value, Player)
				Callback(Player, Value)
			end)
		end
	end
	local function FireAll(Event: any)
		return function(Value)
			Event:fireClient(Lync.all, Value)
		end
	end
	return {
		StepReplication = function()
			Lync.flush(1e9)
		end,
		Snapshot = {
			FireAll = FireAll(Namespace.Snapshot),
		},
		Input = {
			On = OnServer(Namespace.Input),
		},
		Touch = {
			On = OnServer(Namespace.Touch),
		},
		WorldState = {
			FireAll = FireAll(Namespace.WorldState),
		},
		SelfState = {
			Fire = function(Player, Value)
				Namespace.SelfState:fireClient(Player, Value)
			end,
		},
		Units = {
			Add = function(Id, Value)
				Namespace.Units:add(Id, Value)
			end,
			Update = function(Id, Value)
				Namespace.Units:update(Id, Value)
			end,
			OnAdded = function(Callback)
				Namespace.Units:onAdded(Callback)
			end,
			OnChanged = function(Callback)
				Namespace.Units:onChanged(Callback)
			end,
		},
		FastUnits = {
			Add = function(Id, Value)
				Namespace.FastUnits:add(Id, Value)
			end,
			Update = function(Id, Value)
				Namespace.FastUnits:update(Id, Value)
			end,
			OnAdded = function(Callback)
				Namespace.FastUnits:onAdded(Callback)
			end,
			OnChanged = function(Callback)
				Namespace.FastUnits:onChanged(Callback)
			end,
		},
	}
end

return {
	Snapshot = {
		On = function(Callback)
			Namespace.Snapshot:onClient(function(Value)
				Callback(Value)
			end)
		end,
	},
	Input = {
		Fire = function(Value)
			Namespace.Input:fireServer(Value)
		end,
	},
	Touch = {
		Fire = function(Part, Force)
			Namespace.Touch:fireServer({ part = Part, force = Force })
		end,
	},
	WorldState = {
		On = function(Callback)
			Namespace.WorldState:onClient(function(Value)
				Callback(Value)
			end)
		end,
	},
	SelfState = {
		On = function(Callback)
			Namespace.SelfState:onClient(function(Value)
				Callback(Value)
			end)
		end,
	},
	Units = {
		OnChanged = function(Callback)
			Namespace.Units:onChanged(Callback)
		end,
	},
	FastUnits = {
		OnChanged = function(Callback)
			Namespace.FastUnits:onChanged(Callback)
		end,
	},
}
