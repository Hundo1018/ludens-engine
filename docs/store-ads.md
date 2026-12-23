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
| Web (`shell/web/os_host.mjs`) | none: `availability()` 0, requests -5; with `?services=fake`, the fake services below | none (fake) | none (fake) | none (fake) |
| Android (`shell/native/w2c_android_os.c`, `Billing.java`, `AdsHost.java`, `Games.java`, `ReviewHost.java`) | Google Play Billing 9.1.0, one-time products and subscriptions | Google AdMob 25.5.0, consent through the User Messaging Platform 4.0.0 | Play Games Services v2 22.1.0 | Play in-app review 2.0.2 |
| Steam (planned) | Steam microtransactions (the Steam wallet) | none: Steam forbids ads as a source of income, rewarded ones too | Steamworks | none |

## From a game

A game asks through `GameMode` (`game/mode.mojo`) and never holds an `OsStore` or a router: it keeps a `Services`
(`game/services.mojo`), calls it where its rules decide, and returns what it queued from `service_requests`. The host
(`app/game_services.mojo`, inside `AppOf`) sends the requests after `step` and gives the answers back before a later
`step` through `service_results`, with the request's id.

```mojo
struct Shop(GameMode):
    var svc: Services
    ...
    def step(mut self, intent: Intent, frame_dt: Float64) raises:
        if self.buy_pressed:
            self.buying = self.svc.purchase("coins_100")   # the request's id, or REQ_INVALID
    def service_requests(mut self) -> List[ServiceRequest]:
        return self.svc.take()
    def service_results(mut self, status: ServiceStatus, results: List[ServiceResult]):
        for r in results:
            if r.kind == KIND_STORE_PURCHASE and r.status == STATUS_OK:
                for p in r.purchases():
                    ...  # send p.token to the game's server; grant when it says yes, then self.svc.consume(p.token)
            elif r.kind == KIND_ADS_SHOW:
                self.coins += r.reward()                   # only on the `reward` event
```

| `Services` call | Answer (`ServiceResult.kind`) | Read with |
|---|---|---|
| `query_products(ids)` | KIND_STORE_PRODUCTS | `r.products()` |
| `purchase(product)`, `subscribe(product, offer_token[, old_product, old_token, mode])` | KIND_STORE_PURCHASE | `r.purchases()` |
| `consume(token)`, `acknowledge(token)` | KIND_STORE_FINISH | `r.status` |
| `owned()` | KIND_STORE_OWNED | `r.purchases()` |
| `manage_subscription(product)` | none | |
| `ad_consent()`, `load_ad(format, unit)`, `banner(unit, top)` | KIND_ADS_CONSENT, KIND_ADS_LOAD | `r.text()` |
| `show_ad(format)` | KIND_ADS_SHOW, several | `r.ad_event()`, `r.reward()` |
| `hide_banner()`, `show_achievements()`, `show_leaderboard(id)` | none | |
| `sign_in([server_client_id])`, `unlock(id)`, `submit_score(id, score)` | KIND_SIGN_IN, KIND_UNLOCK, KIND_STAT | `r.text()` |
| `cloud_write(slot, bytes)`, `cloud_read(slot)` | KIND_SAVE_WRITE, KIND_SAVE_READ | `r.data` |
| `review([fake])` | KIND_REVIEW | `r.status` |

- Every call that returns an id gets exactly one answer (an ad's show gets its events). A request the platform
  refuses is answered at once with STATUS_ERROR and `refused <code>` (-5 where the platform has no such service: the
  web without `?services=fake`, the Linux probe), so a game needs no separate path for "no store here".
- `status` (`ServiceStatus`) is `Availability` per service, and Availability.unsupported until the game's first request to that
  service: the host does not ask the platform before, so a game that sells nothing never starts Play Billing or the ad
  SDK on Android.
- At most `MAX_PENDING_REQUESTS` (256) requests per frame; more are refused.
- `tests/game_services.mojo` (29 checks) covers the requests and a shop loop on the in-memory store;
  `pixi run -e wasm test-services` also plays a wasm64 shop game (`app/services_probe.mojo`) through the host path
  against the fake web services (23 checks).

## Fake services on the web

`shell/web/services_fake.mjs` answers every store, ad, Play Games and review request the way the Android shell does,
without a store: open the page with `?services=fake`. Its catalog is a consumable `coins_100`, a one-time `no_ads`
and a subscription `vip` (base plans `monthly` with a 7 day free trial offer, and `yearly`). An ad shows a panel with a
Close button; a rewarded one pays 10. `window.ludensServices` drives it from a test or the console:
`answerNext(STATUS.CANCELLED / PENDING / ERROR)`, `completePending()`, `cancel("vip")`, `expire("vip")`,
`failNextLoad()`, and `state` (owned purchases, ads shown, achievements, scores). Tokens are `fake-<n>`: a server must
reject them. A page without `?services=fake` has no services, so a published web build never shows fake purchases.

## Store

```
query(id, ["coins_100", "no_ads"])  -> KIND_STORE_PRODUCTS  product \t type \t price \t micros \t currency \t title, per line
purchase(id, "coins_100")           -> KIND_STORE_PURCHASE  OK + purchase line | PENDING | CANCELLED | OWNED | ERROR reason
finish(id, token, consume=True)     -> KIND_STORE_FINISH    consume a consumable (it can be bought again), else acknowledge
owned(id)                           -> KIND_STORE_OWNED     a purchase line per purchase not consumed (restore)
subscribe(id, "vip", offer_token, old_product, old_token, mode) -> KIND_STORE_PURCHASE   like purchase
manage("vip")                       Play's subscription page (no result)
```

A purchase line is `product \t token \t order \t state \t acknowledged \t auto_renewing`; `parse_products` and
`parse_purchases` read them. Rules the store imposes:

- Grant only after a server checked the token with the store (Google Play Developer API `purchases.products.get`);
  the client's word can be forged. Where that server runs is still to be decided.
- Finish every purchase within three days, or Google Play refunds it.
- A pending purchase (cash at a shop) arrives later as a KIND_STORE_PURCHASE packet with id 0; so does a purchase
  made on another device. Call `owned` at start to pick up what was missed.

### Subscriptions

- `query` gives one line per offer of a subscription: each base plan, and each offer on it, with
  `base_plan \t offer \t offer_token \t period \t phases` after the six usual fields. The price is the recurring
  phase's; `phases` lists every phase as `micros:period:cycles:recurrence` (a free trial is `0:P7D:1:2`).
- `subscribe(product, offer_token)` buys the offer. A subscription is never consumed: acknowledge it within three
  days like a one-time unlock.
- A change of plan passes the owned subscription's product and token and a mode (`SUB_REPLACE_*`, the values of Play
  Billing's `SubscriptionProductReplacementParams.ReplacementMode`: 1 with time proration, 2 charge prorated price,
  3 without proration, 4 charge full price, 5 deferred, 6 keep existing). The new purchase has a new token; the old
  one stops.
- The client does not see when a subscription ends. `auto_renewing` turns 0 when the player cancels; the purchase
  stays in `owned` until the paid time is over, then leaves it. The game server reads the expiry, grace period and
  hold with the Developer API `purchases.subscriptionsv2.get` and Play's real-time developer notifications.
- `manage(product)` opens `https://play.google.com/store/account/subscriptions?sku=<product>&package=<app>`, where
  the player cancels or changes plans (Play requires that a game offers this link).
- Pending purchases of prepaid plans are enabled (`enablePrepaidPlans`).

## Ads

```
consent(id)                       -> KIND_ADS_CONSENT  can_request \t status (CONSENT_*): ask once at start
load(id, .rewarded, unit)       -> KIND_ADS_LOAD     OK when ready, ERROR with the network's reason
show(id, .rewarded)             -> KIND_ADS_SHOW     "shown", then "reward \t amount \t type" if earned, then "closed"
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

- `pixi run -e wasm test-transport` runs `tests/platform_store.mojo` (61 checks: product ids, query, purchase, subscriptions (offers, change of plan, cancel, expiry),
  consume and buy again, acknowledge, owned, cancelled, pending then paid, the order of an ad's events, refusals,
  the review).
- `pixi run -e wasm test-os` checks the web host: every service unavailable, a valid request -5, a bad one -3 before
  the host.
- `scripts/android_apk.py --run` (CI emulator) launches the os probe phase 3 (`shell/native/w2c_os_probe.c`): consent,
  a product query and a purchase answered by Play Billing, then Google's test interstitial loaded, shown (screenshot
  `ad.png`) and closed. Phase 4: sign in, an achievement, a leaderboard score, a saved game written and read back,
  Play's test review flow (must end OK) and the real one; CI builds with a made-up Play Games project id, so Play
  Games starts and answers every request (with errors: no account on the emulator).

Not done: the server that checks purchase tokens (Google Play Developer API) and receives Play's real-time developer
notifications; where it runs is still to be decided. The Android emulator in CI has no Play account, so subscriptions
are checked there only up to Billing's answer (BILLING_UNAVAILABLE); a real purchase needs a phone, a Play Console app
and a license tester.
