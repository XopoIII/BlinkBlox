# Corrected Satset Studio benchmark: three-run medians

Each run is one local player, 600 frames x 200 events, 60 FPS, on the Satset v0.7.0 place built
with `Bench.fixed.blink` (raised limits, fixed-length arrays, `vector<f16>`, `ReliableDelta = "Auto"`,
and real send counters). Medians are over Run 1, Run 2 and Run 3.

## Moving

| Payload | BlinkBlox Kbps | Satset Kbps | Blink/Satset | Blink GC | Satset GC | Calls | Drain B/S | Min FPS |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Vectors | 891.46 | 1293.68 | 0.689x | 24.90 | 24.71 | 600 | 7.68 / 9.96 | 60 |
| Booleans | 15.35 | 14.87 | 1.032x | 19.81 | 15.81 | 600 | 4.45 / 5.02 | 60 |
| Mixed | 41.88 | 47.68 | 0.878x | 21.64 | 19.81 | 600 | 5.28 / 5.55 | 60 |
| Entities | 69.82 | 400.44 | 0.174x | 30.67 | 24.27 | 600 | 6.45 / 7.42 | 60 |
| SingleValue | 2.82 | 6.75 | 0.418x | 16.48 | 17.52 | 600 | 6.00 / 6.13 | 60 |
| Strings | 122.06 | 1366.20 | 0.089x | 36.59 | 36.04 | 600 | 6.68 / 8.23 | 60 |

Geometric mean BlinkBlox / Satset: **0.400x**

## Static

| Payload | BlinkBlox Kbps | Satset Kbps | Blink/Satset | Blink GC | Satset GC | Calls | Drain B/S | Min FPS |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Vectors | 2.81 | 3.00 | 0.936x | 24.25 | 23.10 | 600 | 4.00 / 5.72 | 60 |
| Booleans | 2.77 | 2.77 | 1.000x | 23.65 | 18.38 | 600 | 3.40 / 5.57 | 60 |
| Mixed | 2.63 | 2.57 | 1.025x | 22.72 | 18.31 | 600 | 3.53 / 5.45 | 60 |
| Entities | 3.01 | 2.75 | 1.093x | 29.85 | 17.99 | 600 | 3.48 / 5.52 | 60 |
| SingleValue | 2.54 | 2.64 | 0.962x | 18.40 | 18.07 | 600 | 3.47 / 5.42 | 60 |
| Strings | 3.37 | 3.55 | 0.949x | 34.01 | 37.82 | 600 | 3.58 / 5.43 | 60 |

Geometric mean BlinkBlox / Satset: **0.993x**

