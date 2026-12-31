# Satset Studio benchmark audit

This directory reproduces and audits `rbx-collective/satset` Benchmark `v0.7.0` (commit
`806129613f536581be536b0be65ea40ad11b151e`, 2026-12-31). The published capture is preserved in
`results/baseline/`; nothing in Satset's adapter or payloads was changed.

## What the published capture says

`results/normalized.md` is generated from the two baseline JSON files. BlinkBlox's published row is
15.7x Satset's moving geometric mean and 105.3x its static geometric mean. `results/normalized.json`
also records calls per frame: BlinkBlox is at 2,400-40,200 calls per 600 frames while Satset is at 600
commits. The Markdown and chart show Satset's 600 sends and hide BlinkBlox's send count.

Two harness issues explain most of that gap:

1. `schema/Bench.published.blink` sets no packet limits, so BlinkBlox uses its defaults of 64 events
   and 8,192 bytes per packet. Satset's run-day patch raised only BlinkBlox's inbound byte budget.
   BlinkBlox v1.3.6 already had `MaxPacketSize`, `MaxEventsPerPacket`, `InboundBytesPerSecond` and
   `InboundBurst` schema options.
2. Vectors use `vector` (three f32, 12 bytes) while Satset uses `Vector3F16` (6 bytes) and Ion's adapter
   uses `vec3f16`. BlinkBlox v1.3.6 already supports `vector<f16>`.

`results/headless-comparison.md` holds the corrected comparison.

## Files

- `schema/Bench.published.blink` -- Satset's schema, copied unchanged.
- `schema/Bench.fixed.blink` -- the same payloads with raised limits, fixed-length arrays,
  `vector<f16>` for Vectors and Mixed, and `option ReliableDelta = "Auto"`.
- `scripts/normalize.py` -- baseline JSON to `results/normalized.{json,md}`.
- `scripts/headless_capture.py` -- runs the six payloads in Satset's own headless Luau environment with
  mocked Roblox services, swaps in generated BlinkBlox modules, captures every real RemoteEvent buffer,
  and reports zstd-3 bytes per event and KB/s. It is a fast iteration proxy, not the published score.
- `scripts/compare.py` -- joins the published Studio capture with the headless captures.
- `scripts/studio_summary.py` -- medians of the three corrected Studio runs.
- `results/headless-fixed.json` -- raised limits + f16, no delta, 600 frames x 200 events.
- `results/headless-final.json` -- the headless delta capture before fixed arrays/empty-table omission.
- `results/studio-{moving,static}-run{1,2,3}.json` -- the three corrected Roblox Studio captures.
- `results/studio-comparison.md` -- the Studio three-run medians that the guide page publishes.
- `../prototype/zstd_transforms.py` -- the transform prototype that chose the delta rules on captured
  packets (raw / XOR / transposed XOR / transposed subtract).

## Reproduce headless

Requirements: Python 3 with `zstandard` (`pip install zstandard`), Luau CLI 0.751, a Satset `v0.7.0`
checkout, and the generated modules from `Bench.fixed.blink`.

```powershell
# From the BlinkBlox repository root
$root = "C:\Users\TempAdmin\AppData\Local\Temp\opencode\satset-audit"
git clone --branch v0.7.0 https://github.com/rbx-collective/satset.git "$root\satset"

# Generate the corrected schema into the Satset mode folder
Copy-Item benchmark\audit\satset\schema\Bench.fixed.blink `
  "$root\satset\benchmarks\src\shared\modes\blinkblox_gen\Bench.fixed.blink"
luneblox run src/CLI/init.luau -- `
  "$root\satset\benchmarks\src\shared\modes\blinkblox_gen\Bench.fixed.blink" --yes

python benchmark\audit\satset\scripts\headless_capture.py `
  --satset "$root\satset" `
  --generated "$root\satset\benchmarks\src\shared\modes\blinkblox_gen" `
  --luau "$root\bin\luau.exe" `
  --out "$root\headless-final" --frames 600 --variant both --no-packets

Copy-Item "$root\headless-final\summary.json" benchmark\audit\satset\results\headless-final.json
python benchmark\audit\satset\scripts\normalize.py
python benchmark\audit\satset\scripts\compare.py
```

`--generated` expects a directory containing `Client.luau` and `Server.luau`. To measure the fixed
baseline instead, compile the same schema without the `ReliableDelta` line and pass that directory.

## Corrected Studio capture

`results/studio-{moving,static}-run{1,2,3}.json` are three full Studio passes per variant. They were
taken on the Satset v0.7.0 default project built with Rojo:

1. `Bench.fixed.blink` generated with the current BlinkBlox compiler into
   `benchmarks/src/shared/modes/blinkblox_gen/`.
2. The generated client counts the real `Reliable:FireServer` call in
   `_G.__BLINKBLOX_BENCH_SENDS` / `__BLINKBLOX_BENCH_BYTES`; `modes/blinkblox.luau` returns those
   counters from `getDebugStats` instead of the old 64/8192 estimates.
3. `BenchmarkConfig.luau` selects only `blinkblox` and `satset`, all six benches, 600 frames, 200
   events, `groupSmokeTest = false`, `payloadVariant = "moving"` then `"static"`.
4. `rojo build benchmarks/default.project.json -o built.rbxl`; one local player; wait for
   `Generated results`; read `game.Result.Value` from the server DataModel.

`scripts/studio_summary.py` computes `results/studio-comparison.md` (three-run medians and ranges).
Summary of medians:

| Moving | BlinkBlox | Satset | Blink/Satset | Blink GC | Satset GC |
|---|---:|---:|---:|---:|---:|
| Vectors | 891.46 | 1293.68 | 0.689x | 24.90 | 24.71 |
| Booleans | 15.35 | 14.87 | 1.032x | 19.81 | 15.81 |
| Mixed | 41.88 | 47.68 | 0.878x | 21.64 | 19.81 |
| Entities | 69.82 | 400.44 | 0.174x | 30.67 | 24.27 |
| SingleValue | 2.82 | 6.75 | 0.418x | 16.48 | 17.52 |
| Strings | 122.06 | 1366.20 | 0.089x | 36.59 | 36.04 |

Moving geometric mean: **0.400x**. Static geometric mean: **0.993x** (all rows at the 2.4-3.6 KB/s
Roblox floor). Booleans moving and the static Mixed/Entities rows are inside run spread; the other
moving rows are large, stable wins. Static and GC are not claimed as strict wins. Details and the
three-run values are in `results/studio-comparison.md`.

The headless captures remain in `results/headless-*.json` as the fast iteration loop; they are not the
published comparison. The delta CPU cost measured there is small for most rows, about a third more for
Entities and about 2.3x for the 443 KB Strings frame (2.1 to 4.8 ms).

The Satset server only compares the first payload of each row. For a correctness check add a content
hash over every received payload (the headless harness compares the first and last, and
`test/ReliableDelta.luau` checks decoding per frame).

