# Published Satset Studio vs corrected BlinkBlox (headless zstd-3 proxy)

The corrected runs use one BlinkBlox commit per frame, 200 events per frame, matching f16 vectors,
and (for `final`) `option ReliableDelta = "Auto"`. Their `est_kbps` is kilobytes per second:
compressed bytes per frame x 60 / 1024, the unit Roblox exposes as `Stats.DataSendKbps`.
Headless zstd-3 is a proxy for Roblox transport compression, not a Studio capture.

## Moving

| Payload | Satset studio | BlinkBlox published | Blink fixed headless | Blink delta headless | Delta / Satset | CPU fixed -> delta (ms p50) |
|---|---:|---:|---:|---:|---:|---:|
| Vectors | 1294.89 | 20704.09 | 3013.2 | 1260.0 | 0.973x | 10.761 -> 11.184 |
| Booleans | 14.84 | 724.30 | 201.3 | 10.2 | 0.686x | 1.892 -> 2.075 |
| Mixed | 47.57 | 257.73 | 127.9 | 44.0 | 0.925x | 0.240 -> 0.262 |
| Entities | 399.16 | 10269.68 | 7043.8 | 275.9 | 0.691x | 3.317 -> 4.463 |
| SingleValue | 5.93 | 23.90 | 12.4 | 4.5 | 0.763x | 0.032 -> 0.032 |
| Strings | 1365.86 | 45910.68 | 1356.1 | 126.8 | 0.093x | 2.110 -> 4.846 |

Geometric mean delta / Satset: **0.558x**

## Static

| Payload | Satset studio | BlinkBlox published | Blink fixed headless | Blink delta headless | Delta / Satset | CPU fixed -> delta (ms p50) |
|---|---:|---:|---:|---:|---:|---:|
| Vectors | 2.73 | 3844.97 | 36.7 | 1.5 | 0.537x | 7.767 -> 8.249 |
| Booleans | 2.53 | 39.72 | 8.8 | 1.1 | 0.440x | 1.372 -> 1.401 |
| Mixed | 2.56 | 18.85 | 3.0 | 1.3 | 0.504x | 0.222 -> 0.235 |
| Entities | 2.80 | 690.93 | 36.7 | 1.5 | 0.524x | 0.886 -> 1.185 |
| SingleValue | 2.41 | 8.35 | 1.2 | 1.1 | 0.437x | 0.032 -> 0.032 |
| Strings | 3.40 | 33290.28 | 93.3 | 2.0 | 0.586x | 1.621 -> 2.260 |

Geometric mean delta / Satset: **0.502x**

