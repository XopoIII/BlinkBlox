<div align="center">
  <img src="https://raw.githubusercontent.com/XopoIII/BlinkBlox/main/docs/src/assets/logo.png" alt="BlinkBlox logo" width="160">

# BlinkBlox

**An IDL compiler for Roblox buffer networking whose generated server is safe to point at the open internet.**

[![License](https://img.shields.io/github/license/XopoIII/BlinkBlox?style=flat-square&color=%23a350af)](LICENSE)
[![Release](https://img.shields.io/github/v/release/XopoIII/BlinkBlox?style=flat-square&color=%23a350af)](https://github.com/XopoIII/BlinkBlox/releases/latest)
[![Docs](https://img.shields.io/badge/docs-xopoiii.github.io-a350af?style=flat-square)](https://xopoiii.github.io/BlinkBlox/)

[Documentation](https://xopoiii.github.io/BlinkBlox/) ·
[Quick start](https://xopoiii.github.io/BlinkBlox/getting-started/quick-start/) ·
[Changelog](CHANGELOG.md)

</div>

You describe your events and functions, and what they carry, in a `.blink` schema. The compiler
generates a server module and a client module in plain Luau: functions and `buffer` calls, with no
metatables and no runtime library beside them. They pack every call into one buffer per frame, check
everything a client sends before your code sees it, and keep working when a client is hostile.

```blink
event Damage {
	From: Client,
	Type: Reliable,
	Call: SingleSync,
	Rate: 10,
	Data: struct { Target: Instance(Humanoid), Amount: u8(1..100) }
}
```

```luau
-- Server: the listener runs only after the rate limit has passed and Amount is 1..100.
Net.Damage.On(function(Player, Hit)
	Combat.Apply(Player, Hit.Target, Hit.Amount)
end)

-- Client
Net.Damage.Fire({ Target = Humanoid, Amount = 25 })
```

## Why BlinkBlox

- **Bounded inbound traffic.** Packet size, the number of events in a packet and the number of
  instance references are capped before anything is parsed. Each player also gets a byte budget.
- **Rate limits per player and per event.** Set `Rate` and `Burst` on an event, or a default for
  the whole schema, and `Concurrency` on a function to bound the calls still running. Refused events
  go to a handler you provide, and nobody is kicked automatically.
- **Hostile input costs the attacker, not the server.** Every length is checked before the read and
  the allocation it pays for. A malformed event ends its packet without throwing: the events
  before it are delivered, and the failure goes to a handler you provide.
- **A missing Instance costs one event, not the packet.** Under StreamingEnabled an Instance the
  sender had often is not there on arrival. That event alone is refused and reported; the rest of the
  packet is still read, at no cost to decoding when everything arrives.
- **Mistakes other libraries leave silent are named.** A second copy of the module in an Actor errors
  at require, a send made with `:` instead of `.` says so, a function's listener replaced by a second
  `.On` warns, a reliable send to a player who has already left says so, a client left waiting for a
  server that never started says why, and a file of events imported twice warns at compile time. The
  client's queues are capped as the server's are.
- **Mismatched builds refuse each other.** A client and a server built from different schemas stop
  at startup instead of decoding one event as another.
- **The Roblox types games send.** `Vector2`, `UDim`, `UDim2`, `NumberRange`, `ColorSequence`,
  `NumberSequence`, `TweenInfo`, `PhysicalProperties`, `Rect`, `Region3`, `Ray`, and a Roblox
  enum's items as `Enum(Material)` -- sent by `Value`, never by list position, which can differ
  between client and server during an engine rollout. What a constructor would throw on, or let a
  NaN through, is refused on arrival.
- **Small on the wire.** Booleans, optional flags, enum values and tags share a bitfield, and
  `boolean[]` packs eight to a byte. A length is sent relative to its range, a short one in a single
  varint byte, `CFrame<quat>` fits a rotation in 7 bytes, and
  `u24`, `i24` and `f24` fill the gap between 16 and 32 bits, so `vector<f24>` is 9 bytes instead of
  12. A float with a step and a range is quantized: `f32<0.01>(-1..1)` is one byte. An unreliable event
  that cannot fit is refused at compile time.
- **Few remote calls.** A `FireAll` goes to every player in one `FireAllClients`, streams to
  everyone share one packet a frame, and `BatchUnreliable` gathers a frame's unreliable events the
  same way. A client cuts its batch to fit the server's limits, so an honest player is never refused,
  and sends at most 60 times a second, since every remote call costs about 11 bytes of its own.
- **An outbound budget.** Give each player a byte budget for what the server sends, and mark the
  events and streams that may wait with `Priority: Low`; nothing else is ever held back.
- **Tooling.** The CLI has watch mode and `@profile` builds that keep debug remotes out of release,
  `--check --json` reports every diagnostic as JSON for editors and AI assistants, and `--verify`
  fails a pre-commit hook or CI step when the committed modules no longer match the schema. The generated
  modules pass their own `--!strict`, and keep their types under the new type solver however many
  events the schema has. You also get TypeScript definitions and a Studio plugin with
  live diagnostics.

## Performance

Speed is not the reason to choose BlinkBlox. A reader written by hand for one event can be as fast as
anything generated for it, and
[Compared with hand-written buffers](https://xopoiii.github.io/BlinkBlox/guides/hand-written-buffers/)
says when that is the better choice. The numbers are here to compare tools that do the same job, and
to hold each release to the one before it: nothing may get slower.

Each tool fires 1000 events a frame from client to server, on
[LuneBlox](https://github.com/XopoIII/LuneBlox) -- the Luau version and flags Roblox runs, without
Roblox -- on an Intel Core i7-13700K, with BlinkBlox 1.9.1, on 2026-12-25 on LuneBlox 0.16.0 (Luau
0.751). Each figure is the median of three runs of 200 frames, every tool in a process of its own,
each cell pinned to one performance core at high priority, six at a time. Blink is the original
project BlinkBlox forked from, at its last release, 0.18.9, Lync is v4.0.3 and NetRay Compile is
v0.2.1. "Send" is a frame's thousand fires and the flush into a packet, interpreted, as most
players' clients run it; "decode" is the server decoding them, natively compiled, as a Roblox server
runs it; bytes are one event before compression.

| Tool | 1000 booleans: send / decode | 100 entities: send / decode | Bytes, booleans / entities |
|---|---|---|---|
| **BlinkBlox** | 15.1 / 6.8 ms | 14.2 / 4.2 ms | 127 / 601 |
| Blink | 30.4 / 12.3 ms | 14.6 / 25.9 ms | 1003 / 603 |
| zap | 74.4 / 13.6 ms | 37.9 / 27.9 ms | 1003 / 603 |
| ByteNet | 61.6 / 60 ms | 50 / 50.3 ms | 1003 / 603 |
| Packet | 60 / 57.9 ms | 46.5 / 62.7 ms | 1003 / 603 |
| QuickNet | 18.5 / 7 ms | 19.5 / 12.3 ms | 128 / 603 |
| Warp | 44.4 / 13.2 ms | 77 / 35 ms | 128 / 602 |
| Satset | 44.2 / 10 ms | 51.9 / 45.3 ms | 127 / 602 |
| Lync | 38.9 / 27.3 ms | 114.8 / 31.6 ms | 127 / 603 |
| NetRay | 18.2 / 9.6 ms | 13.9 / 11.9 ms | 127 / 602 |

[^netray]: NetRay's arena write keeps its interpreted fire ahead on Entities (13.9 to BlinkBlox's
    14.2 ms), and its native fire is a hair ahead on both benches (1.62 to 1.66 on Entities, 2.02
    to 2.19 on Booleans), while BlinkBlox decodes natively in a third to three quarters of its time
    (4.2 against 11.9 on Entities, 6.8 against 9.6 on Booleans) and saves a byte an event on
    Entities. NetRay's smallest-payload lead is published, with the measurements behind it, in
    [`benchmark/Benchmarks.md`](benchmark/Benchmarks.md).

BlinkBlox packs a frame's consecutive events of one id under a shared three-byte header instead of a
byte of index each, which is where the smallest packets' last spare byte was going: a thousand
booleans cost 127.01 bytes an event to Satset's 127.01 and NetRay's 127.00, a hundred entities
601.01 where every other tool pays 602 or 603, and a run of events carrying Instances costs three
bytes of header where Blink, zap, Packet and Warp pay a byte of index each. Lync's bit-packed wire
stays within 0.03 of a byte on booleans and 1.99 on entities, 127.03 and 603.00.

Two rows read faster than they run on a player's device. **Blink, zap and NetRay generate their
client modules with `--!native`**, and a client that can compile natively runs them that way;
BlinkBlox's generated client asks for no such thing, because Roblox compiles client code natively on
Android alone, and every other device logs `Native code generation is not supported on this device`
once per module that asks. Most players' clients run code interpreted, so BlinkBlox's client figures
are what a player's device actually pays, while Blink's, zap's and NetRay's native rows assume an
Android client. Interpreted, BlinkBlox sends fastest on the boolean benches (15.1 against QuickNet's
18.5 and NetRay's 18.2) and Lync trails both by 2.6 times (38.9), while NetRay leads the interpreted
entity sends by a hair (13.9 to BlinkBlox's 14.2, and 14.9 to 15.6 on random entities) and
Booleans natively (2.02 to BlinkBlox's 2.19). BlinkBlox's server module does ask for native
compilation, as every Roblox server supports it, which is what the decode column runs. **Warp
encodes nothing when an event is fired** -- it queues the value and serialises the whole queue at
its flush, so its send cost is in the flush column the table folds in, and its near-zero fire time
is not a faster encoder.

The gap depends on the payload: against zap the server decodes 2.0 times faster on booleans and
6.6 times on entities; against NetRay it decodes 2.8 times faster on Entities natively (4.2 against
11.9 ms) and 1.25 times interpreted (14.9 against 18.6), while on EntitiesRandom the native gap is
2.8 times as well. Lync's runtime tables cost it three times to eight times more to fire and decode
than BlinkBlox's compiled structs. NetRay's rows and its opt-in validation and compression are
measured in [Benchmarks](https://xopoiii.github.io/BlinkBlox/guides/benchmarks/).

The frame rates in Studio (including Lync's 51, 20, 38 and 20 FPS from a separate 2026-12-25 Studio
run), a server sending to fifty players, unreliable inputs, a schema of 128
events, the bandwidth and the methodology are in
[Benchmarks](https://xopoiii.github.io/BlinkBlox/guides/benchmarks/) and
[`benchmark/Benchmarks.md`](benchmark/Benchmarks.md). Release highlights are in
[What's new](https://xopoiii.github.io/BlinkBlox/guides/whats-new/). The published Satset Studio
capture and a corrected headless comparison using `option ReliableDelta` are audited in
[How the Satset benchmark measures](https://xopoiii.github.io/BlinkBlox/guides/benchmark-methodology/).

### Against Lync

Lync 4.0.3 is a runtime networking library rather than an IDL compiler: both sides require it and
build the schema in memory at `Lync.start()`. On the same schemas and LuneBlox harness, three runs on
2026-12-25 on an Intel Core i7-13700K with LuneBlox 0.16.0 (Luau 0.751), BlinkBlox 1.9.1 and Lync
v4.0.3, every cell in its own process pinned to one performance core at high priority, six workers
at a time, medians of three runs:

| Bench | BlinkBlox native fire / decode | Lync native fire / decode | BlinkBlox interpreted fire / decode | Lync interpreted fire / decode | Bytes/event, BlinkBlox / Lync |
|---|---|---|---|---|---|
| Booleans | **2.174** / **6.827** | 19.577 / 27.289 | **15.071** / **15.109** | 38.831 / 35.486 | 127.01 / 127.03 |
| Entities | **1.618** / **4.210** | 26.447 / 31.638 | **14.132** / **14.936** | 114.449 / 107.561 | 601.01 / 603.00 |
| BooleansRandom | **5.606** / **6.831** | 28.082 / 34.236 | **19.216** / **15.458** | 47.388 / 42.438 | 127.01 / 127.03 |
| EntitiesRandom | **2.589** / **3.931** | 27.157 / 30.604 | **15.530** / **13.903** | 116.925 / 109.155 | 601.01 / 603.00 |
| Tiny | **0.048** / **0.059** | 0.379 / 0.381 | **0.254** / **0.192** | 0.498 / 0.456 | 1.01 / 1.03 |

Lync's runtime tables cost it several times to an order of magnitude more to fire and decode than
BlinkBlox's compiled structs, while its bit-packed wire stays within two bytes of BlinkBlox's. On
replicated state (16 records updated every frame for 50 players, `Rivals -- State`):

| Scenario | BlinkBlox native fire / flush / decode, calls, bytes | Lync native fire / flush / decode, calls, bytes |
|---|---|---|
| State | **0.004** / **0.014** / **0.025** ms, **1 call**, **7,750 B** | 0.054 / 0.063 / 0.033 ms, 1 call, 7,800 B |
| StateNewest | **0.004** / **0.026** / **0.045** ms, **2 calls**, **8,100 B** | 0.056 / 0.071 / 0.050 ms, 2 calls, 8,350 B |

Both broadcast unkeyed sets' shared sections in one remote call per channel; BlinkBlox's compact
state wire now sends fewer bytes and flushes and decodes faster than Lync on both, while its
per-player `StateBytesPerSecond` budget and keyed `Audience` still apply per client. State-bearing
schemas also frame reliable broadcast runs and client unreliable runs, cutting `Broadcast` to
80,150 bytes a frame (Lync 80,200) and `UnreliableInput` to 33 bytes (Lync 33). Full tables,
interpreted rows and caveats are in
[Benchmarks](https://xopoiii.github.io/BlinkBlox/guides/benchmarks/#lync) and
[`benchmark/Benchmarks.md`](benchmark/Benchmarks.md#lync).

## Where it comes from

BlinkBlox is a maintained fork of [Blink](https://github.com/1Axen/blink). Upstream froze this line
of the compiler and began a rewrite. It left reported defects open, including an unbounded parse of
a hostile client buffer. This fork fixes them and continues from `v0.18.8`. See
[Migrating from Blink](https://xopoiii.github.io/BlinkBlox/guides/migrating-from-blink/).

## Install

```sh
rokit add XopoIII/BlinkBlox blinkblox             # CLI through Rokit
pesde add xopoiii/blinkblox --dev --target lune   # or through pesde
```

Binaries for every platform, and the Studio plugin (`blinkblox-plugin.rbxm`), are attached to each
[release](https://github.com/XopoIII/BlinkBlox/releases/latest). The plugin is also on the Creator
Store as **BlinkBlox Editor**. Code that runs the compiler inside Roblox -- a plugin, an in-Studio
build step -- can take it from Wally as `xopoiii/blinkblox`. See [Installation](https://xopoiii.github.io/BlinkBlox/getting-started/installation/).

## Contributing

```sh
rokit install              # toolchain
sh scripts/run-tests.sh    # test suite
cd docs && npm install && npm run dev   # documentation site
```

`AGENTS.md` describes the architecture and the gates that CI and the git hooks run.

## License

MIT. See [LICENSE](LICENSE). Originally written by [Axen](https://github.com/1Axen); this fork
continues from v0.18.8 and keeps the upstream copyright.
