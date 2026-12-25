--!strict
--- The compiler's own range type. Deliberately NOT Roblox's `NumberRange` userdata: the CLI runs on
--- Lune where that global does not exist, and every range in the AST is a plain table.
export type NumberRange = { Min: number, Max: number }
local NumberRange = {
	new = function(Min: number, Max: number?): NumberRange
		return {
			Min = Min,
			Max = Max or Min,
		}
	end,
}

export type Case = "Camel" | "Snake" | "Pascal"
export type Cases = {
	Fire: string,
	FireAll: string,
	FireList: string,
	FireExcept: string,
	On: string,
	Invoke: string,
	Predict: string,
	StepReplication: string,
	SetRateLimitHandler: string,
	SetDecodeErrorHandler: string,
	SetPacketDropHandler: string,
	SetListenerErrorHandler: string,
	Remotes: string,
	Start: string,
	Connected: string,
	GetTrafficStats: string,
	ResetTrafficStats: string,
	Next: string,
	Iter: string,
	Read: string,
	Write: string,
	Set: string,
	Clear: string,
	Urgent: string,
	SetFast: string,
	Add: string,
	Update: string,
	Remove: string,
	Audience: string,
	OnAdded: string,
	OnChanged: string,
	OnRemoved: string,
	Get: string,
	Group: string,
}

export type Primitive = {
	Bounds: NumberRange?,
	Integer: boolean?,
	Component: boolean,
	AllowsRange: boolean,
	AllowsOptional: boolean,
	AllowedComponents: number,

	--- Bytes this primitive occupies on the wire when its size is FIXED. Zero means the size is not
	--- a property of the primitive alone: `string` and `buffer` depend on their range, `vector` and
	--- `CFrame` on their component types, and `Instance`/`unknown` occupy no buffer bytes at all --
	--- they ride the remote's second argument. `src/Modules/Size.luau` handles those cases and reads
	--- this field for everything else.
	---
	--- It lives here rather than next to the prefabs that emit the writes because the Studio plugin
	--- cannot reach `src/Generator/Prefabs/` -- it never loads `Blocks` -- and the size analysis
	--- has to run in the editor for the oversize-unreliable diagnostic to appear there.
	Bytes: number,
	--- The most bytes, for a primitive whose size varies within a bound the primitive fixes itself: a
	--- ColorSequence holds 2 to 20 keypoints. Absent means `Bytes`.
	MaxBytes: number?,
}

local Indexes: { [string]: number } = {
	Pascal = 1,
	Camel = 2,
	Snake = 3,
}

local Cases: { [string]: { string } } = {
	On = { "On", "on", "on" },
	Invoke = { "Invoke", "invoke", "invoke" },
	Predict = { "Predict", "predict", "predict" },
	Fire = { "Fire", "fire", "fire" },
	FireAll = { "FireAll", "fireAll", "fire_all" },
	FireList = { "FireList", "fireList", "fire_list" },
	FireExcept = { "FireExcept", "fireExcept", "fire_except" },
	StepReplication = { "StepReplication", "stepReplication", "step_replication" },
	SetRateLimitHandler = { "SetRateLimitHandler", "setRateLimitHandler", "set_rate_limit_handler" },
	SetDecodeErrorHandler = { "SetDecodeErrorHandler", "setDecodeErrorHandler", "set_decode_error_handler" },
	SetPacketDropHandler = { "SetPacketDropHandler", "setPacketDropHandler", "set_packet_drop_handler" },
	SetListenerErrorHandler = {
		"SetListenerErrorHandler",
		"setListenerErrorHandler",
		"set_listener_error_handler",
	},
	Remotes = { "Remotes", "remotes", "remotes" },
	Start = { "Start", "start", "start" },
	Connected = { "Connected", "connected", "connected" },
	GetTrafficStats = { "GetTrafficStats", "getTrafficStats", "get_traffic_stats" },
	ResetTrafficStats = { "ResetTrafficStats", "resetTrafficStats", "reset_traffic_stats" },
	Next = { "Next", "next", "next" },
	Iter = { "Iter", "iter", "iter" },
	Read = { "Read", "read", "read" },
	Write = { "Write", "write", "write" },
	Set = { "Set", "set", "set" },
	Clear = { "Clear", "clear", "clear" },
	Urgent = { "Urgent", "urgent", "urgent" },
	SetFast = { "SetFast", "setFast", "set_fast" },
	Add = { "Add", "add", "add" },
	Update = { "Update", "update", "update" },
	Remove = { "Remove", "remove", "remove" },
	Audience = { "Audience", "audience", "audience" },
	OnAdded = { "OnAdded", "onAdded", "on_added" },
	OnChanged = { "OnChanged", "onChanged", "on_changed" },
	OnRemoved = { "OnRemoved", "onRemoved", "on_removed" },
	Get = { "Get", "get", "get" },
	Group = { "Group", "group", "group" },
}

local Primitives: { [string]: Primitive } = {
	u8 = {
		Bounds = NumberRange.new(0, 255),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 1,
	},
	u16 = {
		Bounds = NumberRange.new(0, 65535),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 2,
	},
	u24 = {
		Bounds = NumberRange.new(0, 16777215),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 3,
	},
	u32 = {
		Bounds = NumberRange.new(0, 4294967295),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 4,
	},
	i8 = {
		Bounds = NumberRange.new(-128, 127),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 1,
	},
	i16 = {
		Bounds = NumberRange.new(-32768, 32767),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 2,
	},
	i24 = {
		Bounds = NumberRange.new(-8388608, 8388607),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 3,
	},
	i32 = {
		Bounds = NumberRange.new(-2147483648, 2147483647),
		Integer = true,
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 4,
	},
	f16 = {
		Bounds = NumberRange.new(-65504, 65504),
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 2,
	},
	--> Three bytes: a sign, six bits of exponent and seventeen of mantissa. The largest finite value is
	--> (2 - 2^-17) * 2^31, and anything that rounds past it is infinity, as in f16.
	f24 = {
		Bounds = NumberRange.new(-4294950912, 4294950912),
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 3,
	},
	--> Floats are bounded by infinity, not by the range of exact integers: an open side of `f32(0..)`
	--> used to be filled with 2^24, which emitted a check refusing every value above it at runtime.
	f32 = {
		Bounds = NumberRange.new(-math.huge, math.huge),
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 4,
	},
	f64 = {
		Bounds = NumberRange.new(-math.huge, math.huge),
		Component = true,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 8,
	},
	--> A rotation encoding, not a number: valid only as a CFrame component, where `CFrame<quat>`
	--> writes the rotation as a unit quaternion's three smallest components -- a u8 naming the one
	--> left out, then three i16. `src/Analysis.luau` refuses it anywhere else.
	quat = {
		Component = true,
		AllowsRange = false,
		AllowsOptional = false,
		AllowedComponents = 0,
		Bytes = 7,
	},
	boolean = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		--> Zero because a boolean is not measured in bytes at all: it takes one bit of the enclosing
		--> block's bitfield, and `src/Modules/Size.luau` counts it there.
		Bytes = 0,
	},
	--> Variable-length whole numbers: one byte per seven bits, 1 to 8 bytes, below 2^53 exact.
	vlq = {
		Integer = true,
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 1,
		MaxBytes = 8,
	},
	--> The same with a sign, in zigzag form; magnitude stays below 2^52.
	vli = {
		Integer = true,
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 1,
		MaxBytes = 8,
	},
	string = {
		Bounds = NumberRange.new(0, 4294967295),
		Integer = true,
		Component = false,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 0,
	},
	vector = {
		--> A vector's range bounds its magnitude, which is never negative.
		Bounds = NumberRange.new(0, math.huge),
		Component = false,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 1,
		Bytes = 0,
	},
	buffer = {
		Bounds = NumberRange.new(0, 4294967295),
		Integer = true,
		Component = false,
		AllowsRange = true,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 0,
	},
	Color3 = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 3,
	},
	CFrame = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 2,
		Bytes = 0,
	},
	Instance = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 0,
	},
	BrickColor = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 2,
	},
	unknown = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = false,
		AllowedComponents = 0,
		Bytes = 0,
	},
	DateTime = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 8,
	},
	DateTimeMillis = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 8,
	},
	--> Two f32.
	Vector2 = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 8,
	},
	--> Scale as f32, Offset as i32; UDim2 is two of them.
	UDim = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 8,
	},
	UDim2 = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 16,
	},
	--> Min and Max as f32.
	NumberRange = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 8,
	},
	--> A u8 count of 2 to 20 keypoints, each a f32 time and three u8 channels.
	ColorSequence = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 15,
		MaxBytes = 141,
	},
	--> Time, RepeatCount and DelayTime; EasingStyle and EasingDirection by Value, Reverses as a byte.
	TweenInfo = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 15,
	},
	--> A u8 count of 2 to 20 keypoints, each a f32 time, value and envelope.
	NumberSequence = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 25,
		MaxBytes = 241,
	},
	--> Density, Friction, Elasticity, FrictionWeight, ElasticityWeight and AcousticAbsorption as f32.
	PhysicalProperties = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 24,
	},
	--> Min and Max, two f32 each.
	Rect = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 16,
	},
	--> The two corners, three f32 each.
	Region3 = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 24,
	},
	--> Origin and Direction, three f32 each.
	Ray = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 24,
	},
	--> `Enum(Material)`: the item's Value as u16, the enum named by the class after it.
	Enum = {
		Component = false,
		AllowsRange = false,
		AllowsOptional = true,
		AllowedComponents = 0,
		Bytes = 2,
	},
}

return {
	--> The parser builds its ranges through this too, so there is one constructor for the one type.
	NumberRange = NumberRange,

	Keywords = {
		map = true,
		set = true,
		type = true,
		enum = true,
		struct = true,

		event = true,
		["function"] = true,
		state = true,
		alphabet = true,
		converter = true,

		scope = true,
		option = true,

		export = true,
	} :: { [string]: boolean },

	Primtives = Primitives,

	--> Exported so the parser can reject a bad `option Casing` against the same table this reads,
	--> rather than keeping a second list that drifts from it.
	Casings = Indexes,

	--> `option PackedBooleanReader`: see Generator/PackedBooleans.luau.
	PackedBooleanReaders = { Auto = true, Bits = true, Rows = true } :: { [string]: boolean },

	--> `option VectorPacking`: a run of three `f32` fields through `buffer.writevectorf32x3`, which
	--> Luau 0.747 adds behind a Roblox flag. Auto keeps the run when the VM has the call and falls
	--> back to three writes when it does not; see Generator/Serde.luau.
	VectorPackings = { Auto = true, Off = true, On = true } :: { [string]: boolean },

	GetCasing = function(Case: Case): Cases
		local Index = Indexes[Case]
		if not Index then
			--> Unreachable from a schema: Parser.Options rejects an unknown casing where the token
			--> still exists, so it can point at the word. This stays as a guard for a caller inside
			--> the compiler, which is why it is a plain error and not a diagnostic -- there is no
			--> source span to render by the time the generator asks.
			error(`Unknown casing "{Case}", expected one of "Pascal", "Camel" or "Snake"`)
		end

		local Casing: any = {}
		for Key, Options in Cases do
			Casing[Key] = Options[Index]
		end
		return Casing
	end,
}
