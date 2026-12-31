--!strict
--- Everything one generation run builds up, in one table.
---
--- These were module-level locals of Generator/init.luau, and several of them are REASSIGNED while
--- a run is under way -- the decode functions are swapped in once the connections are open. A local is
--- an upvalue of the file that declares it, so no other file could take part in generating. Held as
--- fields of one shared table, the event, function and type generators can live in files of their
--- own and still read and write the same values.
---
--- A run starts with `State.Reset`, then sets `Context`, `Options` and `Casing` from the schema.
local Blocks = require("./Blocks")
local Builder = require("../Modules/Builder")
local Parser = require("../Parser")
local Prefabs = require("./Prefabs")
local Settings = require("../Settings")

export type Context = "Client" | "Server" | "Shared"

--- One declaration's branch of a channel's decode loop, by the index it is sent under.
export type Branch = { Index: number, Block: Blocks.Block }

export type State = {
	--- The scope whose declarations are being generated; swapped on the way into a nested scope.
	Scope: Parser.Scope,
	Context: Context,
	Casing: Settings.Cases,
	Options: Parser.Options,

	--- The edit-mode stub table, the events table, the serdes of named types, their Luau types,
	--- and the public API table.
	Noop: Builder.Builder,
	Events: Builder.Builder,
	UserTypes: Builder.Builder,
	LuauTypes: Builder.Builder,
	Return: Builder.Builder,
	--- Each stream's scheduler entry and the send it calls, emitted after the stream runtime.
	Streams: Builder.Builder,
	--- Generated state helpers (serialisers, diff and key functions) and their registrations.
	States: Builder.Builder,
	--- How many `state` declarations have been generated so far; their set id.
	StateCount: number,
	--- Set when the schema declares at least one `state`, so its runtime is spliced in.
	UsesStates: boolean,
	--- The reserved reliable channel index state payloads travel under, and the unreliable one
	--- newest fields travel under; nil until States.Reserve.
	StateReliableIndex: number?,
	StateUnreliableIndex: number?,
	--- Set when a state declares Newest fields, so the unreliable slot and its decoder exist.
	HasNewest: boolean,
	--- Set when a `converter` was generated, so the module requires option Codecs once.
	UsesCodecs: boolean,
	CodecsPath: string?,
	--- Set when a `Validate` hook is generated, so the module requires option Validators once.
	UsesValidators: boolean,
	ValidatorsPath: string?,

	--- Each channel's decode function, which its branches are nested in; see Decode.Close.
	Reliables: Blocks.Block,
	Unreliables: Blocks.Block,

	--- Set when the schema declares at least one OrderedUnreliable event, so the sequence
	--- bookkeeping is emitted only where something uses it.
	UsesOrdering: boolean,

	--- Set when the schema declares a stream, so the stream runtime (Templates/Stream.luau) is
	--- emitted only where something uses it.
	UsesStreams: boolean,
	--- Whether this side batches any unreliable event it sends; see Batches.luau.
	UsesBatches: boolean,

	--- Set when this side sends or receives a stamped event, so the stamp runtime
	--- (Templates/Stamp.luau) is emitted only where something uses it.
	UsesStamps: boolean,

	--- Set when the module this build is writes events into a batch it flushes as packets and can
	--- frame runs of consecutive same-index events under a shared header; see Writes.luau and the
	--- client template's Frame. Only a client that fires a reliable event needs it.
	UsesFraming: boolean,

	--- Set when this side's module sends an unreliable event from the client, which the compact
	--- one-byte run framing in Batches.luau and the server's uncompressed unreliable decoder cover.
	UsesClientUnreliable: boolean,
	--- Set when this side's module invokes a function whose Yield is Future or Promise -- only the
	--- invoking side does -- so the library is required only by a module that calls into it. A
	--- require nothing used was a lint warning in every listening module.
	UsesFuture: boolean,
	UsesPromise: boolean,

	--- One entry per rate-limited event or function, in the order they were generated. Each takes
	--- four consecutive numbers in the per-player bucket, so the entry at index N starts at slot
	--- (N - 1) * 4 + 1.
	RateSlots: { { Rate: number, Burst: number } },

	--- How many per-player concurrency slots declarations have claimed. Rate buckets and
	--- concurrency counts are keyed by distinct generated slots so an unreliable event index
	--- cannot collide with a reliable one in the same table.
	ConcurrencySlots: number,

	--- How many events each channel carries, the decode branch of each declaration this side listens
	--- for on it (none means this side receives nothing there), and whether any of them reads an
	--- Instance or runs a loop, which keeps the channel's decoder a function `DecodeLoop` calls once an
	--- event rather than one holding the loop (Packets.CloseDecode).
	Channels: { [string]: { Count: number, Branches: { Branch }, Called: boolean } },

	--- Reliable client event index to compression profile (0 general, 1 text, 2 bit-packed
	--- booleans), filled while events are generated for `option ReliableDelta`.
	ReliableProfiles: { [number]: number },

	--- What a decode branch writes to leave its event and go on with the packet's next one. The
	--- channel's decoder turns it into `return` or `continue` when it is closed, as its shape needs.
	NEXT_EVENT: string,

	Reset: () -> (),
}

local State: State = {
	Scope = nil :: any,
	Context = "Shared",
	Casing = nil :: any,
	Options = nil :: any,

	Noop = Builder.new(),
	Events = Builder.new(),
	UserTypes = Builder.new(),
	LuauTypes = Builder.new(),
	Return = Builder.new(),
	Streams = Builder.new(),
	States = Builder.new(),
	ReliableProfiles = {},
	StateCount = 0,
	UsesStates = false,
	StateReliableIndex = nil,
	StateUnreliableIndex = nil,
	HasNewest = false,
	UsesCodecs = false,
	CodecsPath = nil,
	UsesValidators = false,
	ValidatorsPath = nil,

	Reliables = nil :: any,
	Unreliables = nil :: any,

	UsesOrdering = false,
	UsesStreams = false,
	UsesBatches = false,
	UsesStamps = false,
	UsesFraming = false,
	UsesClientUnreliable = false,
	UsesFuture = false,
	UsesPromise = false,
	RateSlots = {},
	ConcurrencySlots = 0,
	Channels = {
		Reliable = { Count = 0, Branches = {}, Called = false },
		Unreliable = { Count = 0, Branches = {}, Called = false },
	},

	NEXT_EVENT = "return --[[next event]]",

	Reset = nil :: any,
}

function State.Reset()
	State.Noop = Builder.new()
	State.Events = Builder.new()
	State.UserTypes = Builder.new()
	State.LuauTypes = Builder.new()
	State.Return = Builder.new()
	State.Streams = Builder.new()
	State.States = Builder.new()
	State.ReliableProfiles = {}
	State.StateCount = 0
	State.UsesStates = false
	State.StateReliableIndex = nil
	State.StateUnreliableIndex = nil
	State.HasNewest = false
	State.UsesCodecs = false
	State.CodecsPath = nil
	State.UsesValidators = false
	State.ValidatorsPath = nil

	table.clear(State.RateSlots)
	State.ConcurrencySlots = 0
	table.clear(Prefabs.Required)
	Prefabs.Missing.Count = 0
	Prefabs.Present.Value = false
	State.UsesOrdering = false
	State.UsesStreams = false
	State.UsesBatches = false
	State.UsesStamps = false
	State.UsesFraming = false
	State.UsesClientUnreliable = false
	State.UsesFuture = false
	State.UsesPromise = false

	for _, Channel in State.Channels do
		Channel.Count = 0
		table.clear(Channel.Branches)
		Channel.Called = false
	end
end

return State
