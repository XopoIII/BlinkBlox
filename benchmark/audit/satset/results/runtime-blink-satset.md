BlinkBlox 0.0.0, 200 frames of 1000 events, times in ms per frame, on LuneBlox 0.16.0 (Luau 0.751)
Limits lifted on every tool: BlinkBlox's inbound limits, Packet's 8000-byte cap, QuickNet's rate limit and packet caps, Warp's 8000-byte cap, Satset's token bucket, Lync's per-flush state budget; NetRay leaves MaxBatchMessages and MaxUnreliableBytes on, both above what the bench sends, and the checked rows raise its decode-work cap to the most its compiler takes. Nothing was refused.

### Booleans

|Tool|Code|Fire median|Fire p99|Flush median|Decode median|Decode p99|Bytes/event|zstd bytes/event|
|---|---|---|---|---|---|---|---|---|
|BlinkBlox|native|1.827|2.051|0.005|5.941|10.776|127.01|0.04|
|Satset|native|4.090|4.447|0.218|9.185|17.509|127.01|0.03|
|BlinkBlox|interpreted|24.413|27.758|0.020|21.968|30.617|127.01|0.04|
|Satset|interpreted|61.685|75.664|2.709|73.358|86.506|127.01|0.03|

### Entities

|Tool|Code|Fire median|Fire p99|Flush median|Decode median|Decode p99|Bytes/event|zstd bytes/event|
|---|---|---|---|---|---|---|---|---|
|BlinkBlox|native|1.331|1.454|0.022|3.505|9.818|601.01|0.71|
|Satset|native|66.900|95.652|1.363|63.308|100.650|602.01|0.71|
|BlinkBlox|interpreted|20.446|21.646|0.055|23.059|31.313|601.01|0.71|
|Satset|interpreted|71.572|87.539|9.946|122.049|149.030|602.01|0.71|

### BooleansRandom

|Tool|Code|Fire median|Fire p99|Flush median|Decode median|Decode p99|Bytes/event|zstd bytes/event|
|---|---|---|---|---|---|---|---|---|
|BlinkBlox|native|4.841|5.289|0.010|6.041|13.171|127.01|127.02|
|Satset|native|9.862|17.947|0.383|10.880|26.408|127.01|127.02|
|BlinkBlox|interpreted|26.258|28.200|0.023|22.549|32.259|127.01|127.02|
|Satset|interpreted|50.530|64.933|5.376|75.873|88.267|127.01|127.02|

### EntitiesRandom

|Tool|Code|Fire median|Fire p99|Flush median|Decode median|Decode p99|Bytes/event|zstd bytes/event|
|---|---|---|---|---|---|---|---|---|
|BlinkBlox|native|1.896|3.042|0.031|3.331|16.168|601.01|601.03|
|Satset|native|68.892|80.164|2.000|63.626|93.198|602.01|602.03|
|BlinkBlox|interpreted|21.683|23.737|0.093|23.301|42.072|601.01|601.03|
|Satset|interpreted|73.480|160.930|23.399|122.730|216.760|602.01|602.03|

### Tiny

|Tool|Code|Fire median|Fire p99|Flush median|Decode median|Decode p99|Bytes/event|zstd bytes/event|
|---|---|---|---|---|---|---|---|---|
|BlinkBlox|native|0.040|0.076|0.000|0.048|0.103|1.01|0.03|
|Satset|native|0.301|0.429|0.122|0.536|0.711|1.01|0.02|
|BlinkBlox|interpreted|0.208|0.231|0.000|0.159|0.174|1.01|0.03|
|Satset|interpreted|0.439|0.468|0.389|0.684|0.804|1.01|0.02|
