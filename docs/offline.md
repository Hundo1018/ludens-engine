# Offline play and cloud save conflicts

Issue #204.

## The offline web build

Saves are written to the device (`os_file_*`, origin storage in the browser), so a running game never needed the
network. Reloading it did: without a cache the page cannot load offline. `ludens build --target web --offline` (or
`scripts/build_web.py --offline`) adds a service worker, `sw.js`, written by `scripts/offline_sw.py`:

- it caches every file of the build under `ludens-<version>`; the version is 16 hex digits of a sha256 over every file's
  path and sha256, so any changed file gives a new `sw.js`;
- a request for a file of the build is answered from the cache (query strings ignored), anything else goes to the
  network; a page load that fails offline gets the cached `index.html`;
- a new build installs on the next load and its `activate` deletes the older `ludens-` caches.

The default build has no worker and caches nothing. A worker needs a secure origin (https or localhost).

`pixi run -e wasm test-offline` (CI: parity group c) builds the site twice (the second with one more file), serves the
first and drives headless Chrome over the DevTools protocol (`scripts/offline_check.py`, `scripts/offline_check.mjs`):
11 checks. The worker controls the page and holds one cache of 41 files; the game runs; `jump` is rebound to J; with the
server stopped the page reloads, the game runs and the rebinding is read back from storage; serving the second build and
reloading leaves one cache with the new version, and with the server stopped again the page is the second build.

## Local and cloud copies of a save

`platform/save_sync.mojo` `compare_saves(local, cloud)` takes the two files of one slot (both in the `encode_save` format of
`platform/save_store.mojo`) and returns `SyncState.same`, `SyncState.local_only`, `SyncState.cloud_only`, `SyncState.none` or
`SyncState.conflict`. On a conflict (both valid, payload or version differ) it hands both decoded copies to the game with their
generations and a `newer` hint, and merges nothing; the game shows both, as it does for `SaveStatus.backup_offered`, with
`platform/save_meta.mojo` slot metadata for each. A generation counts writes on one device, so it is a hint: two devices
that both continued from generation 5 are both at 6.

`tests/platform_save_sync.mojo` (`test-transport`): 9 checks, including a conflict of generations 7 and 9 with both
payloads returned, a tie at generation 6, and the same bytes under two versions counting as a conflict.
