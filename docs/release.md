# Releasing a game

ludens-engine #160. `scripts/release.py` runs in the game's project directory (the one with `release.toml`); the
format of that file is in the script's docstring. Test: `pixi run -e wasm release-selftest` (17 checks in a temporary
project).

## Steps

```
python3 scripts/release.py note added "Double jump"                  # one entry per change, in changes/unreleased/
python3 scripts/release.py note changed "Save writer refactor" --internal
ludens build --target web                                             # build/web/MANIFEST.sha256
python3 scripts/release.py cut minor --build-id "$(git rev-parse --short HEAD)" --manifest build/web/MANIFEST.sha256
python3 scripts/release.py check --manifest a/MANIFEST.sha256 --manifest b/MANIFEST.sha256
python3 scripts/release.py submit itch --dry-run
python3 scripts/release.py submit itch
```

| step | what it does |
|---|---|
| `note TYPE text` | an entry: `added`, `changed`, `fixed` or `removed`; `--internal` keeps it out of the player changelog |
| `cut major\|minor\|patch\|X.Y.Z` | the next semantic version (a pre-release such as `1.3.0-rc.1` sorts before `1.3.0`); prepends the player entries to `CHANGELOG.player.md`; moves the entries to `changes/<version>/`; appends to `releases.json`: version, date, build id, the manifest's SHA-256 and byte total, the save version and scene version read from the game's source, and `loads_saves` |
| `check` | the version has a record; two builds' manifests are equal (reproducible, #15); each `[size]` budget holds; each `compliance` target passes `scripts/compliance.py check --strict` (`--no-strict` for a rehearsal: manual items may be unsigned); the asset list's `generated` fields answer Steam's AI content question (`docs/third-party.md`; a missing one fails when `[steam]` is set) |
| `submit STORE` | writes the store's scripts and runs its tool; `--dry-run` prints the commands and runs nothing |

Saves: `cut` refuses a save version lower than the last release's, and a new one unless every earlier release's save
version is in `save_migrates` (default: all of them). So `releases.json` says, per version, which saves it loads; the
game's `load_state` must migrate them (docs/save-games.md).

## Stores

| store | how | needs |
|---|---|---|
| Steam | `build/steam-scripts/app_build.vdf` and `depot_<id>.vdf`, then `steamcmd +login $STEAM_USER +run_app_build ...`; `branch` sets it live on that branch | `steamcmd`, a Steamworks account; a desktop build in `content` (no desktop shell yet) |
| itch.io | `butler push build/web user/game:html5 --userversion X.Y.Z` | `butler` logged in |
| Google Play | the Publishing API: create an edit, upload the bundle from #22 (`android-apk --aab`), put it on the track, commit | `LUDENS_PLAY_ACCESS_TOKEN` (`gcloud auth print-access-token` for the publisher service account) |

CI runs only the self-test, which checks each store's commands and scripts as dry runs. No upload has been made from
this repository; the first real one is a manual step with the store accounts.

## Rehearsal on the demo game

A temporary project with the demo game's save version (`DEMO_SAVE_VERSION = 3`), a 4 MB web manifest, a 32 MiB
budget and the `web` and `android-play` compliance targets:

```
release: 1.0.0: 1 entries, save version 3, loads saves [3], build test
  [ok]   web build 4000000 bytes, budget 33554432
  [ok]   compliance: compliance web: 7/7 automatic items pass, 0/4 manual items signed off
  [ok]   compliance: compliance android-play: 9/9 automatic items pass, 0/6 manual items signed off
release check 1.0.0: ready              (with --no-strict; without it the unsigned manual items fail the check)
```
