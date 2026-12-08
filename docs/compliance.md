# Compliance checklists

ludens-engine #159. What a release must satisfy per target, kept as data, with the items a script can decide checked
in CI and the rest signed off by a person. `pixi run -e wasm compliance` runs the self-test and the web, Google Play and
Steam lists.

## Files

| file | what |
|---|---|
| `compliance/common.toml` | items every target includes: telemetry opt-in, privacy inventory complete, numbers-only telemetry, listed network hosts, text scale, rebinding, privacy policy, age rating, children |
| `compliance/web.toml` | the web build: no cross-origin loads; browser storage notice |
| `compliance/android-play.toml` | Google Play: target SDK (36, required for new apps and updates from 2026-08-31), a reason per manifest permission, app-private storage; Data safety form, ads declaration, Families policy |
| `compliance/steam.toml` | Steam: content survey, controller support (no desktop shell yet; the list is ready for one) |
| `compliance/console-template.toml` | consoles: structure only. Sony, Microsoft and Nintendo requirements are under NDA; a licensed team copies this file into a private repository and adds them there |
| `compliance/privacy.toml` | what the engine can send, where and on what basis; every telemetry kind and every `platform/` file is described or marked local |
| `compliance/signoff.toml` | the game's sign-offs for manual items (not in this repository; a game keeps its own) |

An item:

```toml
[[item]]
id = "play.target-sdk"
title = "targetSdk meets Google Play's minimum"
kind = "auto"                  # or "manual"
check = "android_target_sdk"   # a function in scripts/compliance.py
refs = ["..."]                 # optional
```

A sign-off:

```toml
[signoff."rating.questionnaire"]
by = "QA lead"
date = "2026-12-08"
version = "1.2.0"
```

## Commands

```
python3 scripts/compliance.py check android-play              # automatic items; manual ones listed as TODO
python3 scripts/compliance.py check android-play --strict --signoff ../mygame/compliance/signoff.toml
python3 scripts/compliance.py privacy                         # the inventory as a table, for store privacy forms
python3 scripts/compliance.py privacy --json
python3 scripts/compliance.py list
```

`check` exits 1 when an automatic item fails, and with `--strict` also when a manual item has no sign-off (a release
uses `--strict`).

## Automatic checks

They read this repository's sources and confirm a property is in place, with the test that exercises it; the tests
themselves run in their own CI steps.

| check | passes when |
|---|---|
| `telemetry_opt_in` | `Telemetry.record` refuses events before consent as its first statement, and `tests/platform_telemetry.mojo` tests withdrawal and refusal |
| `telemetry_numbers_only` | every field of `TelEvent` is an integer or a list of integers |
| `privacy_inventory` | every `EV_*` kind of `platform/telemetry.mojo` and every `platform/*.mojo` file is in `compliance/privacy.toml` (a new event kind or seam fails CI until it is described) |
| `network_hosts` | every host in a URL written in the target's `shells` (default `shell/web` and `shell/android`; web and steam list only `shell/web`) is in the target's `hosts` |
| `web_same_origin` | no script, stylesheet, import or fetch from another origin in `shell/web` |
| `text_scale` | `TEXT_SCALE_MAX` is at least 200 % and `tests/access_app.mojo` draws the HUD at it |
| `rebinding` | `tests/action_map.mojo` rebinds an action and saves the profile |
| `android_target_sdk` | `targetSdk` in `shell/android/app/build.gradle.kts` is at least the target's `min_target_sdk` |
| `android_permissions` | each manifest permission has a reason in the target file, and the file lists none that is gone |
| `android_app_storage` | no external-storage API or permission in `shell/android` |

Result on this repository (2026-12-08): web 7/7, Google Play 9/9, Steam 6/6 automatic items pass; the manual items
are TODO until a game signs them off. The self-test builds a small repository in a temporary directory and checks that
an unlisted host and an undescribed platform file fail, and that `--strict` fails on a missing sign-off (5/5).
