# In-app purchases, ads, Play Games and reviews

The store-side seams in `platform/` and their host side. A game asks in one frame and reads the answer as a packet in a later one
(`[kind u8][id u32 LE][status u8][payload]`, `platform/packets.mojo`), like the other request / poll seams.

| Seam | Module | In memory (tests, a build without a store) | Through the host |
|---|---|---|---|
| Store: products, purchase, consume or acknowledge, owned purchases | `platform/store.mojo` | `MemoryStore` | `OsStore` (`app/os_service.mojo`) |
| Ads: consent, interstitial, rewarded, banner | `platform/ads.mojo` | `MemoryAds` | `OsAds` (`app/os_service.mojo`) |
| Sign in | `platform/identity.mojo` | `LocalIdentity` | `OsIdentity` (`app/os_service.mojo`) |
| Achievements, leaderboard scores | `platform/achievements.mojo` | `LocalAchievements` | `OsAchievements` (`app/os_service.mojo`) |
| Saved games in the cloud | `platform/cloud_save.mojo` | `MemoryCloudSave` | `OsSavedGames` (`app/os_service.mojo`) |
| In-app review | `platform/review.mojo` | `MemoryReview` | `OsReview` (`app/os_service.mojo`) |

Hosts:

| Host | Store | Ads | Sign in, achievements, saved games | Review |
|---|---|---|---|---|
| Web (`shell/web/os_host.mjs`) | none: `availability()` 0, requests -5 | none | none | none |
| Android (`shell/native/w2c_android_os.c`, `Billing.java`, `AdsHost.java`, `Games.java`, `ReviewHost.java`) | Google Play Billing 9.1.0, one-time products | Google AdMob 25.5.0, consent through the User Messaging Platform 4.0.0 | Play Games Services v2 22.1.0 | Play in-app review 2.0.2 |
| Steam (planned) | Steam microtransactions (the Steam wallet) | none: Steam forbids ads as a source of income, rewarded ones too | Steamworks | none |

## Store

```
query(id, ["coins_100", "no_ads"])  -> KIND_STORE_PRODUCTS  product \t type \t price \t micros \t currency \t title, per line
purchase(id, "coins_100")           -> KIND_STORE_PURCHASE  OK + purchase line | PENDING | CANCELLED | OWNED | ERROR reason
finish(id, token, consume=True)     -> KIND_STORE_FINISH    consume a consumable (it can be bought again), else acknowledge
owned(id)                           -> KIND_STORE_OWNED     a purchase line per purchase not consumed (restore)
```

A purchase line is `product \t token \t order \t state \t acknowledged`; `parse_products` and `parse_purchases` read
them. Rules the store imposes:

- Grant only after a server checked the token with the store (Google Play Developer API `purchases.products.get`);
  the client's word can be forged. Where that server runs is still to be decided.
- Finish every purchase within three days, or Google Play refunds it.
- A pending purchase (cash at a shop) arrives later as a KIND_STORE_PURCHASE packet with id 0; so does a purchase
  made on another device. Call `owned` at start to pick up what was missed.

## Ads

```
consent(id)                       -> KIND_ADS_CONSENT  can_request \t status (CONSENT_*): ask once at start
load(id, AD_REWARDED, unit)       -> KIND_ADS_LOAD     OK when ready, ERROR with the network's reason
show(id, AD_REWARDED)             -> KIND_ADS_SHOW     "shown", then "reward \t amount \t type" if earned, then "closed"
banner(id, unit, top) / hide_banner()
```

Pause the game's sound and clock from `shown` to `closed`. Grant a reward only on the `reward` line. `TEST_UNIT_*`
are Google's test units (they always fill, never pay). The AdMob app id is the Gradle property `ludens.admobAppId`
(Google's test id by default).

## Play Games

```
OsIdentity(router, server_client_id="").sign_in(id) -> KIND_SIGN_IN    OK + player id | ERROR reason
OsAchievements(router).unlock(id, "CgkI...")        -> KIND_UNLOCK     OK + achievement id | ERROR reason
OsAchievements(router).set_stat(id, "CgkI...", 1234) -> KIND_STAT      a leaderboard score: OK + leaderboard id | ERROR
OsAchievements(router).show() / show("CgkI...")     Play's achievements screen or a leaderboard (no result)
OsSavedGames(router).write_request(id, "slot-1", ptr, n) -> KIND_SAVE_WRITE  OK + slot | ERROR reason
OsSavedGames(router).read_request(id, "slot-1")     -> KIND_SAVE_READ  OK + the bytes | NOT_FOUND | ERROR reason
```

- The ids (`CgkI...`) are the ones the Play Console gives each achievement and leaderboard.
- The Play Games project id is the Gradle property `ludens.gamesAppId` (`android_apk.py --games-app-id`). Without
  one, the SDK's start-up provider is disabled, `availability()` is 0 and every request is -5.
- With a `server_client_id` (the OAuth web client of the game's Google Cloud project), the sign in also brings a
  one-time server auth code, `token()`, that the game's server trades with Google for the player's verified id.
- A saved game slot is 1 to 100 of `A-Z a-z 0-9 - . _ ~`, at most `MAX_GAMES_SAVE` (3 MiB). When two devices wrote,
  the most recently modified one wins. Make the router with a cap of at least `PACKET_HEADER + MAX_GAMES_SAVE` to
  read a large one back.
- Sign in first: before it, Play answers the other requests with an error.

## In-app review

```
OsReview(router).request(id)  -> KIND_REVIEW  OK "done" | ERROR "review error <code>"
```

`OK` only means the flow ended: Play does not say whether the dialog showed or whether the player rated, and shows
it at most a few times a year. Ask at a pause after a success, and continue the same way whatever the answer.
`OsReview(router, fake=True)` runs Play's test flow (no Play Store needed, nothing shown).

## Checks

- `pixi run -e wasm test-transport` runs `tests/platform_store.mojo` (40 checks: product ids, query, purchase,
  consume and buy again, acknowledge, owned, cancelled, pending then paid, the order of an ad's events, refusals,
  the review).
- `pixi run -e wasm test-os` checks the web host: every service unavailable, a valid request -5, a bad one -3 before
  the host.
- `scripts/android_apk.py --run` (CI emulator) launches the os probe phase 3 (`shell/native/w2c_os_probe.c`): consent,
  a product query and a purchase answered by Play Billing, then Google's test interstitial loaded, shown (screenshot
  `ad.png`) and closed. Phase 4: sign in, an achievement, a leaderboard score, a saved game written and read back,
  Play's test review flow (must end OK) and the real one; CI builds with a made-up Play Games project id, so Play
  Games starts and answers every request (with errors: no account on the emulator).

Not done: subscriptions; `GameMode` has no hook for these seams yet (a game holds an `OsStore` / `OsAds` with the
app's router).
