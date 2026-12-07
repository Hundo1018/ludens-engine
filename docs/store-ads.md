# In-app purchases and ads

Two seams in `platform/` and their host side. A game asks in one frame and reads the answer as a packet in a later one
(`[kind u8][id u32 LE][status u8][payload]`, `platform/packets.mojo`), like the other request / poll seams.

| Seam | Module | In memory (tests, a build without a store) | Through the host |
|---|---|---|---|
| Store: products, purchase, consume or acknowledge, owned purchases | `platform/store.mojo` | `MemoryStore` | `OsStore` (`app/os_service.mojo`) |
| Ads: consent, interstitial, rewarded, banner | `platform/ads.mojo` | `MemoryAds` | `OsAds` (`app/os_service.mojo`) |

Hosts:

| Host | Store | Ads |
|---|---|---|
| Web (`shell/web/os_host.mjs`) | none: `availability()` 0, requests -5 | none |
| Android (`shell/native/w2c_android_os.c`, `Billing.java`, `AdsHost.java`) | Google Play Billing 9.1.0, one-time products | Google AdMob 25.5.0, consent through the User Messaging Platform 4.0.0 |
| Steam (planned) | Steam microtransactions (the Steam wallet) | none: Steam forbids ads as a source of income, rewarded ones too |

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

## Checks

- `pixi run -e wasm test-transport` runs `tests/platform_store.mojo` (37 checks: product ids, query, purchase,
  consume and buy again, acknowledge, owned, cancelled, pending then paid, the order of an ad's events, refusals).
- `pixi run -e wasm test-os` checks the web host: both services unavailable, a valid request -5, a bad one -3 before
  the host.
- `scripts/android_apk.py --run` (CI emulator) launches the os probe phase 3 (`shell/native/w2c_os_probe.c`): consent,
  a product query and a purchase answered by Play Billing, then Google's test interstitial loaded, shown (screenshot
  `ad.png`) and closed.

Not done: subscriptions; `GameMode` has no hook for these seams yet (a game holds an `OsStore` / `OsAds` with the
app's router).
