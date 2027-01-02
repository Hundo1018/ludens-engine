# Streaming assets at run time

ludens-engine #154. `game/streaming.mojo` decides what to load and when; the host reads the files in the background; results
enter the game only at tick boundaries. Tests: `test-streaming` (`tests/streaming.mojo`, and the web reader under node),
`test-asset-worker` (the native reader threads under the address, undefined-behaviour and thread sanitizers), `test-os-router`
(the queue between them), `stream-scene` (a drawn scene, both shells).

## How a game uses it

The files are those of the scene's pack (`assets/index.txt`, `ludens pack`). One that `GameMode.wants_asset` says no to is not
loaded at the start; the game hears its name and size and asks for it when it needs it. `app/shell_stream/stream_mode.mojo` is a
whole game that does this:

```mojo
def on_listed(mut self, name: String, size: Int) raises:          # once per file, at the start
    ...                                                           # keep the names and sizes the game knows
def asset_requests(mut self) -> List[AssetRequest]:               # after each frame's ticks: names to read
def asset_result(mut self, var result: AssetResult) raises:       # before a later frame's ticks
    self.set.deliver_file(result^)
```

```mojo
var s = StreamSet(inflight_cap=4 << 20, apply_cap=1 << 20, memory_cap=48 << 20)
var rock = s.add_files("rock_s.ltexture", 1396, "rock.ltexture", 87412, full_within=8)   # stand-in and full file, bytes
...
# each tick
s.apply(tick)                         # tick boundary: delivered data goes in, eviction runs
for each asset the camera would draw:
    s.want(id, distance, visible)
self.out.extend(s.plan_files())       # what asset_requests returns
draw(id) with s.level(id) and s.data(id)   # StreamLevel.none, StreamLevel.low (stand-in) or StreamLevel.full
```

A game with a loader of its own uses `add`, `plan` and `deliver` instead of `add_files`, `plan_files` and `deliver_file`.

What can go wrong with a file:

| what | status | what `StreamSet` does |
|---|---|---|
| the pack has no such name, or the file is gone | `ASSET_MISSING` | does not ask again; the other level serves alone |
| it was not read whole (on the web after three tries), or is over `MAX_ASSET_BYTES` (4 MiB - 16) | `ASSET_FAILED` | keeps what it has, asks again after 60 ticks, then 120, up to 3 840 |

`add_files` raises for a file over `MAX_ASSET_BYTES`.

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
| the page | `shell/web/stream_host.mjs` (`createPackReader`) | `fetch`, at most 6 at a time, two more tries |
| Linux, Android | `shell/native/asset_worker.h` | two threads that only read files (Android: the APK's assets); the thread that runs the game never waits for the disk |

All three answer `os_asset_request` with packet kind 7 (`docs/platform.md`). `app/game_assets.mojo` keeps at most 256 requests with
the host, beside the pieces of long music (`docs/audio-streaming.md`), which go ahead of whole files. Meshes (`.lmesh`) and
sounds (`.lsound`) of the pack are still loaded whole at the start.

## Measured without a picture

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

## Measured in a drawn scene

`pixi run -e wasm stream-scene`: 64 x 64 tiles with a 128 x 128 picture and a 16 x 16 stand-in each (8 192 names, 347 MiB if all
were loaded; the files behind them are 256 designs), a 16 MiB cap, 500 frames at 60 Hz, at most 7 pictures uploaded a frame.
`fly` crosses 4 tiles a second, `fast` 12, `flat` is the same flight and loads nothing. 2027-01-02, a 4-core cloud
container that draws on the CPU: lavapipe at 640 x 480 for Linux, SwiftShader for Chrome, which needs 1.3 s for a frame at
960 x 540 and is therefore measured at 240 x 136, where it draws about 9 frames a second while the game runs 60. No real GPU has been
measured. Timing starts once the pipelines are built. ms are p50 / p95 / max, frame times p50 / p99 / max.

| run | frame ms | frames over 25 ms apart | stand-in, request to applied | full, request to applied | full: in view and asked for, to drawn | grey tiles drawn after the first second |
|---|---|---:|---|---|---|---:|
| Linux `flat` | 12.9 / 16.8 / 18.5 | 0 | | | | |
| Linux `fly` | 13.9 / 18.5 / 19.1 | 0 | 33 / 33 / 33 | 50 / 87 / 100 | 16 / 171 / 238 | 0 |
| Linux `fast` | 14.1 / 18.7 / 20.2 | 0 | 33 / 83 / 83 | 33 / 83 / 116 | 16 / 143 / 290 | 34 |
| Linux `fly`, every read 100 ms slower | 10.3 / 13.5 / 14.8 | 0 | 733 / 1 850 / 1 950 | none in 8 s | | 54 457 |
| Chrome `flat` | 0.1 / 0.7 / 4.8 | 0 | | | | |
| Chrome `fly` | 0.2 / 14.2 / 20.4 | 13 | 186 / 520 / 520 | 67 / 211 / 535 | 7 / 1 208 / 2 139 | 2 337 |
| Chrome `fast` | 0.4 / 9.9 / 10.7 | 20 | 132 / 379 / 443 | 110 / 151 / 171 | 9 / 685 / 1 169 | 19 333 |

- Chrome's frame time is the page's own work, without the GPU's. Its frames over 25 ms apart and its grey tiles come with a software GPU
  that uses the same four cores and uploads 7 pictures every ninth of a second at most.
- With two threads, reads that take 100 ms each give at most 20 files a second, fewer than the flight needs: the picture stays grey, the
  frames stay on time.
- The bytes held never passed the cap (at most 16 776 012 on Linux, 16 776 872 in Chrome).
- The game's hash is the same with files at once, 100 ms late and all missing, and the same on Linux and in Chrome.
- The demo game's release module grew from 10 203 210 to 10 209 854 bytes (+6 644).

CI runs both (`parity.yml` Chrome, `android.yml` Linux). The Android reader is compiled there but no Android test streams yet.
