BlinkBlox 0.0.0, 50 frames, times in ms per frame, 50 players where a crowd, on LuneBlox 0.16.0 (Luau 0.751)
Limits lifted on every tool: BlinkBlox's inbound limits, Packet's 8000-byte cap, QuickNet's rate limit and packet caps, Warp's 8000-byte cap, Satset's token bucket, Lync's per-flush state budget; NetRay leaves MaxBatchMessages and MaxUnreliableBytes on, both above what the bench sends, and the checked rows raise its decode-work cap to the most its compiler takes. Nothing was refused.

### Broadcast

|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|
|---|---|---|---|---|---|---|
|BlinkBlox|native|0.018|0.001|0.030|1.0|80150.0|
|Satset|native|0.075|0.010|0.084|1.0|85250.0|
|BlinkBlox|interpreted|0.045|0.001|0.030|1.0|80150.0|
|Satset|interpreted|0.098|0.039|0.128|1.0|85250.0|

### UnreliableInput

|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|
|---|---|---|---|---|---|---|
|BlinkBlox|native|0.004|0.001|0.001|1.0|33.0|
|Satset|native|0.004|0.001|0.006|1.0|52.0|
|BlinkBlox|interpreted|0.004|0.001|0.002|1.0|33.0|
|Satset|interpreted|0.006|0.001|0.008|1.0|52.0|

### Instances

|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|
|---|---|---|---|---|---|---|
|BlinkBlox|native|0.026|0.001|0.011|1.0|103.0|
|BlinkBlox|interpreted|0.026|0.001|0.020|1.0|103.0|

### WorldState

|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|
|---|---|---|---|---|---|---|
|BlinkBlox|native|0.002|0.001|0.003|1.0|12900.0|
|Satset|native|0.017|0.026|0.009|50.0|14050.0|
|BlinkBlox|interpreted|0.003|0.001|0.003|1.0|12900.0|
|Satset|interpreted|0.027|0.045|0.016|50.0|14050.0|

### SelfState

|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|
|---|---|---|---|---|---|---|
|BlinkBlox|native|0.016|0.001|0.001|50.0|850.0|
|Satset|native|0.041|0.023|0.002|50.0|1100.0|
|BlinkBlox|interpreted|0.032|0.001|0.001|50.0|850.0|
|Satset|interpreted|0.062|0.050|0.003|50.0|1100.0|

### State

|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|
|---|---|---|---|---|---|---|
|BlinkBlox|native|0.004|0.015|0.024|1.0|7750.0|
|BlinkBlox|interpreted|0.010|0.031|0.025|1.0|7750.0|

### StateNewest

|Tool|Code|Fire median|Flush median|Decode median|Remote calls/frame|Bytes/frame|
|---|---|---|---|---|---|---|
|BlinkBlox|native|0.004|0.030|0.046|2.0|8100.0|
|BlinkBlox|interpreted|0.011|0.058|0.047|2.0|8100.0|
