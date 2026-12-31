# Satset Studio capture, normalized

Source: `benchmark/audit/satset/results/baseline` (pinned Satset v0.7.0 capture).

## Static

| Payload | Tool | Kbps p50 | GC B/event | Calls | Calls/frame | Drain s |
|---|---|---:|---:|---:|---:|---:|
| Vectors | satset | 2.73 | 20.16 | 600 | 1.0 | 3.32 |
| Vectors | blinkblox | 3844.97 | 1188.07 | 20400 | 34.0 | 6.47 |
| Booleans | satset | 2.53 | 16.23 | 600 | 1.0 | 3.29 |
| Booleans | blinkblox | 39.72 | 141.49 | 2400 | 4.0 | 5.45 |
| Mixed | satset | 2.56 | 16.09 | 600 | 1.0 | 3.23 |
| Mixed | blinkblox | 18.85 | 58.60 | 2400 | 4.0 | 4.67 |
| Entities | satset | 2.80 | 16.03 | 600 | 1.0 | 3.33 |
| Entities | blinkblox | 690.93 | 601.72 | 9600 | 16.0 | 6.24 |
| SingleValue | satset | 2.41 | 16.01 | 600 | 1.0 | 3.23 |
| SingleValue | blinkblox | 8.35 | 18.26 | 2400 | 4.0 | 4.12 |
| Strings | satset | 3.40 | 33.91 | 600 | 1.0 | 3.50 |
| Strings | blinkblox | 33290.28 | 2131.24 | 40200 | 67.0 | 6.23 |

- Vectors: BlinkBlox/Satset = 1408.9804×; lowest = satset (2.7289 Kbps); GC ratio = 58.9195×
- Booleans: BlinkBlox/Satset = 15.6984×; lowest = satset (2.5305 Kbps); GC ratio = 8.7177×
- Mixed: BlinkBlox/Satset = 7.3629×; lowest = warp (2.4748 Kbps); GC ratio = 3.641×
- Entities: BlinkBlox/Satset = 247.0354×; lowest = satset (2.7969 Kbps); GC ratio = 37.5275×
- SingleValue: BlinkBlox/Satset = 3.4615×; lowest = satset (2.4132 Kbps); GC ratio = 1.1407×
- Strings: BlinkBlox/Satset = 9788.6686×; lowest = satset (3.4009 Kbps); GC ratio = 62.8472×
- Geometric mean BlinkBlox/Satset: **105.2994×**

## Moving

| Payload | Tool | Kbps p50 | GC B/event | Calls | Calls/frame | Drain s |
|---|---|---:|---:|---:|---:|---:|
| Vectors | satset | 1294.89 | 19.29 | 600 | 1.0 | 9.30 |
| Vectors | blinkblox | 20704.09 | 1118.11 | 20400 | 34.0 | 7.07 |
| Booleans | satset | 14.84 | 17.45 | 600 | 1.0 | 4.42 |
| Booleans | blinkblox | 724.30 | 117.27 | 2400 | 4.0 | 6.48 |
| Mixed | satset | 47.57 | 15.21 | 600 | 1.0 | 5.68 |
| Mixed | blinkblox | 257.73 | 56.24 | 2400 | 4.0 | 5.92 |
| Entities | satset | 399.16 | 17.92 | 600 | 1.0 | 7.57 |
| Entities | blinkblox | 10269.68 | 627.27 | 9600 | 16.0 | 7.62 |
| SingleValue | satset | 5.93 | 8.72 | 600 | 1.0 | 3.95 |
| SingleValue | blinkblox | 23.90 | 18.30 | 2400 | 4.0 | 5.18 |
| Strings | satset | 1365.86 | 33.31 | 600 | 1.0 | 8.35 |
| Strings | blinkblox | 45910.68 | 2057.33 | 40200 | 67.0 | 6.27 |

- Vectors: BlinkBlox/Satset = 15.9891×; lowest = satset (1294.8883 Kbps); GC ratio = 57.9517×
- Booleans: BlinkBlox/Satset = 48.8039×; lowest = satset (14.8411 Kbps); GC ratio = 6.7203×
- Mixed: BlinkBlox/Satset = 5.4174×; lowest = satset (47.5738 Kbps); GC ratio = 3.6966×
- Entities: BlinkBlox/Satset = 25.728×; lowest = satset (399.1628 Kbps); GC ratio = 35.0038×
- SingleValue: BlinkBlox/Satset = 4.0294×; lowest = satset (5.9325 Kbps); GC ratio = 2.0988×
- Strings: BlinkBlox/Satset = 33.613×; lowest = virtualnet (1355.9654 Kbps); GC ratio = 61.7554×
- Geometric mean BlinkBlox/Satset: **15.6568×**

## Notes

- Published Markdown/chart static Vectors BlinkBlox GC is 5344.94; the capture's GcShape.positiveGcBytesPerPacket is 1188.07.
