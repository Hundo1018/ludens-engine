# Live operations

Issue #149. This page covers remote config, A/B tests, content packs and the server-side run check, and states what
the engine does not do for purchases, ads and anti-cheat.

## Remote config

A signed text file that the host fetches at startup.

1. The publisher writes the file and signs it with `python3 scripts/live_ops.py sign config.txt --key live.key`.
   This writes `config.txt.sig`. Serve both files.
2. The game build carries the 32-byte public key (`live.pub` from `live_ops.py keygen`). The secret `live.key` never
   goes into a repository.
3. `shell/web/live_host.mjs` `loadConfig` downloads the file and checks its Ed25519 signature with `crypto.subtle`.
   - **fresh**: the signature holds and the version is newer. The host caches the file and hands its text to the module.
   - **cached**: the download failed, its signature failed, or it is not newer than the cached one, so the host uses
     the cache. The cache's own signature is checked again, so a cache edited on disk is not used.
   - **defaults**: nothing usable. The module stays on its built-in values.
4. In the module, `platform/live_ops.mojo` `RemoteConfig.parse` reads the text. Then `game/remote_config.mojo`
   `apply_config(tuner, cfg)` queues the cells for that table on the game's `Tuner` (#119). The schema checks each
   cell as it checks a live edit. If any cell is wrong, no cell is queued.

```
ludens-config 1
version 7                       # must be higher than the last config this install applied
experiment shop_layout 3        # an A/B test with 3 buckets
demo.main.speed = 7.5           # table.entry.field = value, as in the table file
```

## A/B tests

`ab_bucket(install_id, experiment, buckets)` gives the bucket: FNV-1a 64 of the 16-byte telemetry install id, then
the experiment name, modulo the bucket count. The same install gets the same bucket on every start and every machine.
Record it with `Telemetry.set_tag(key, bucket)`, so every telemetry batch carries it (#147). A player who has not
opted in to telemetry has no install id. Pick a fixed id for such players (for example all zeros), which puts them
all in one bucket and keeps them out of the measurement.

## Content packs

1. Make the manifest: `python3 scripts/live_ops.py pack DIR --name winter --version 3 --out winter3.json --key live.key`.
   It lists each file with its size and SHA-256, and it is signed like the config.
2. `installPack` in `shell/web/live_host.mjs` checks the manifest's signature and refuses a version that is not
   newer than the installed one.
3. It downloads every file and checks its size and SHA-256.
4. Only when all files check does it write the new version beside the old one, switch `pack/<name>/current` as the
   last write, and then remove the old files.
5. If a download fails, or a single byte differs, it returns `failed` and leaves the store as it was.
6. `packFile(store, name, path)` reads a file of the installed version.

A patch to the game itself is a new build, which goes out through the store (`docs/release.md` once #160 is merged).

## Checking a submitted run on the server

`game/score_check.mojo` checks a submitted run.

- **What the client sends:** a `RunRecord` with the seed, the scene, every tick's `Intent` (21 bytes a tick) and the
  `GameMode.hash()` it ended on.
- **What the server does:** `verify_run[M]` builds the same game, replays the inputs at the fixed 1/60 s step, and
  accepts the run only when it ends on the same hash and `GameMode.cheated()` is false.
- **Score:** the score itself is read from the server's own run, never from the client.

## Purchases and ads

Store purchases go through `platform/store.mojo` and ads through `platform/ads.mojo` (`docs/store-ads.md`). A
purchase receipt is checked by the game's own backend with the store's server API (Google Play Developer API,
Steam `ISteamMicroTxn`). A purchase is granted from that check, never from what the client says. The engine ships no
such backend. Ads are optional, and the choice and the policy belong to each game.

## What the engine cannot protect

The client runs on the player's machine, so whatever it decides can be changed:

- memory edits
- a modified wasm module
- a patched host page
- inputs made by a program instead of a person

Protection comes only from things the server decides:

- the server's simulation (`SnapshotServer` and the input checks `InputValidator` and `motion_plausible` in core
  `gameplay/netcode`)
- this run check
- receipt checks on the backend

`verify_run` rejects a run whose inputs, hash or cheat flag were changed. It cannot tell a bot's inputs from a
person's, because both are valid inputs to the game. A leaderboard that matters also needs rate limits and, where it
pays, human review of the top runs.

## Tests

| Command | What | Measured |
|---|---|---|
| `pixi run -e wasm test-live-ops` (CI, editor workflow group 1) | `scripts/live_ops.py --selftest` | RFC 8032 test vectors 1 and 2 (public key, signature, verify, a flipped bit refused); manifest hashes |
| | `tests/live_ops.mojo`, 21 checks | A/B split; config parsing; all-or-none application to the demo game; run check (below) |
| | `tests/test_live_host.mjs`, 21 checks | Python signatures checked by `crypto.subtle`; config states; content packs (below) |

`tests/live_ops.mojo`:
- **A/B split:** 30000 installs land 9954 / 9978 / 10068 in 3 buckets. 10084 share a bucket across two experiments,
  where an even split gives 10000.
- **Config text:** the parse errors name their line.
- **Applying cells:** a good cell takes effect at the next tick (speed 7.5). One out-of-range cell means nothing is
  queued.
- **Run check:** 600 ticks of the demo game make a 12,633-byte record, and the replay takes 7.6 ms. An edited hash is
  refused, and so is one edited input tick. A truncated record raises.

`tests/test_live_host.mjs`:
- **Config:** fresh; cached when offline; a tampered download refused; another key gives defaults; an edited cache
  gives defaults; an older version served again keeps the newer one.
- **Packs:**
  - a 2-file pack installs
  - a download cut half way leaves the store exactly as before
  - one flipped byte fails on SHA-256
  - a manifest signed with another key fails
  - an older manifest does not downgrade
