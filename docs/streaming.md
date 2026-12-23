# Streaming assets at run time

ludens-engine #154. `game/streaming.mojo` decides what to load and when; a loader fetches in the background; results
enter the game only at tick boundaries. Test: `pixi run -e wasm test-streaming` (`tests/streaming.mojo`, 23 checks,
and `tests/test_stream_host.mjs` under node).

## How a game uses it

```mojo
var s = StreamSet(inflight_cap=4 << 20, apply_cap=1 << 20, memory_cap=48 << 20)
var rock = s.add("rock", low_bytes=4096, full_bytes=262144, full_within=8)   # placeholder and full sizes
...
# each tick
s.apply(tick)                         # tick boundary: delivered data goes in, eviction runs
for each asset the camera would draw:
    s.want(id, distance, visible)
loader.submit(s.plan())               # requests to send now
draw(id) with s.level(id) and s.data(id)   # StreamLevel.none, StreamLevel.low (placeholder) or StreamLevel.full
```

Each asset has two levels. `StreamLevel.low` is the stand-in: a low mip of a texture, a low LOD of a mesh
(`game/mesh_lod.mojo` builds those), the first seconds of a sound. `StreamLevel.full` is the asset. The full level is only
requested within `full_within` (same unit as the distance the game passes).

| rule | where |
|---|---|
| placeholders before full levels, visible before hidden, near before far, lower id on a tie | `plan` |
| at most `inflight_cap` bytes requested and not yet delivered (one request may exceed it alone) | `plan` |
| a request is held back if it would not fit `memory_cap` beside the wanted assets and those on their way; a placeholder only has to fit beside the wanted placeholders | `plan` (`stats.skipped_memory`) |
| at most `apply_cap` bytes applied per tick (one delivery may exceed it alone); the rest waits a tick | `apply` |
| over `memory_cap`: assets not wanted this tick go first, least recently wanted first, full levels before placeholders; then full levels of wanted assets, hidden and far first | `apply` (`stats.evicted_full`, `stats.evicted_low`) |
| a delivery for a request that is no longer pending is dropped | `apply` (`stats.dropped`) |

Nothing in the simulation reads `StreamSet`, so how fast assets arrive cannot change the game's numbers. Delivered
data is applied in request order, not arrival order, so the same requests and deliveries give the same state
(`hash()`).

## Loaders

| loader | where | what |
|---|---|---|
| `LatencyLoader(bandwidth, latency)` | `game/streaming.mojo` | fixed bytes per tick, shared in request order, plus a fixed delay; reproducible, for tests and budget tuning |
| `createStreamHost({urlOf, concurrency, retries})` | `shell/web/stream_host.mjs` | `fetch`, at most `concurrency` at a time, retries, `take()` returns finished ones for `deliver` |
| native thread | not yet | the Linux probe and Android load files whole today |

## Measured

The 4 096-tile flight in `tests/streaming.mojo`: a 64 x 64 grid, 4 KiB placeholders and 256 KiB full levels, full
within 8 tiles, the camera crossing in 1 200 ticks wanting a 25 x 25 window, `LatencyLoader` at 2 MiB a tick
(120 MiB/s at 60 Hz) with 3 ticks of latency, caps 4 MiB in flight, 1 MiB applied a tick, 48 MiB resident.

| measure | value |
|---|---|
| requests / applied | 2 376 / 2 376 |
| evicted: full to placeholder / placeholders | 590 / 1 216 |
| request to visible, placeholder (ticks) | p50 4, p95 4, max 5 |
| request to visible, full (ticks) | p50 5, p95 7, max 7 |
| most bytes applied in one tick | 1 048 576 (the cap) |
| most bytes resident | 50 331 648 (the cap, 48 MiB) |
| visible near tiles with nothing drawn, after tick 120 | 0 |
| `plan` + `apply` per tick, 4 096 assets (native, CI container) | p50 16 µs, p99 594 µs, max 1 780 µs |

The p99 comes from the ticks that evict: they sort the candidates (a merge sort, O(n log n)) and scan every asset.
The same flight run twice gives the same hash (13794797740351924925).

Not done yet (#154 stays open): a native loader thread, and the same measurement in a rendered scene (time from
request to the frame that shows it, frame-time spikes while streaming).
