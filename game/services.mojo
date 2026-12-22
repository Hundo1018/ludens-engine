"""In-app purchases, subscriptions, ads, Play Games, the store's review dialog, the share sheet, local notifications and
location, asked for by a game through `GameMode` (docs/store-ads.md "From a game", docs/platform.md "Share,
notifications, location").

A game holds a `Services` and calls it where its rules decide (a shop button, the end of a level): each call checks its
arguments, queues a `ServiceRequest` and returns the request's id (1 or more), or REQ_INVALID with nothing queued. The
host takes the queue after `step` (`GameMode.service_requests`, which returns `services.take()`), sends each request to
the platform, and gives the answers back before a later `step` (`GameMode.service_results`) as `ServiceResult`s carrying
the same id. Answers nobody asked for (a pending purchase paid later, one bought on another device) carry id 0.

    var shop = Services()
    var q = shop.query_products(["coins_100", "vip_monthly"])   # -> KIND_STORE_PRODUCTS, parse with r.products()
    var b = shop.purchase("coins_100")                          # -> KIND_STORE_PURCHASE, r.purchases()
    shop.consume(token) / shop.acknowledge(token)               # -> KIND_STORE_FINISH (after the server checked the token)
    shop.subscribe("vip_monthly", offer_token)                  # an offer token from the products answer
    shop.load_ad(AD_REWARDED, TEST_UNIT_REWARDED); shop.show_ad(AD_REWARDED)   # r.ad_event(): shown, reward, closed
    shop.sign_in(); shop.unlock("CgkI..."); shop.submit_score("CgkI...", 1200); shop.review()
    shop.share("I scored 1200", url="https://example.com/game")  # -> KIND_SHARE
    shop.notify("energy", 2 * 3600, "Energy is full", "Come back and play")   # -> KIND_NOTIFY
    shop.location_start(precise=False)                          # -> KIND_LOCATION per fix, r.location()

A request the host cannot send (no such service on this platform, a refusal) is answered at once with STATUS_ERROR and
the text `refused <code>`, so every request that returned an id gets exactly one answer, except an ad's show, which gets
its events in order, and the requests with no answer (`manage_subscription`, `hide_banner`, the Play Games screens).

`ServiceStatus` says per service whether the platform has it (AVAIL_* of platform/device.mojo). It is AVAIL_UNSUPPORTED
for a service until the game's first request to it, so a game that sells nothing never starts Play Billing or the ad
SDK. Standard library and platform/ only."""
from platform.ads import AD_INTERSTITIAL, AD_REWARDED, unit_ok
from platform.achievements import MAX_NAME
from platform.device import AVAIL_UNSUPPORTED
from platform.packets import KIND_ADS_SHOW, KIND_LOCATION, PACKET_HEADER, REQ_INVALID, STATUS_ERROR, text_bytes
from platform.services import (
    ADS_OP_BANNER,
    ADS_OP_CONSENT,
    ADS_OP_HIDE,
    ADS_OP_LOAD,
    ADS_OP_SHOW,
    GAMES_OP_LOAD,
    GAMES_OP_SAVE,
    GAMES_OP_SHOW,
    GAMES_OP_SIGN_IN,
    GAMES_OP_STAT,
    GAMES_OP_UNLOCK,
    MAX_GAMES_SAVE,
    REVIEW_OP_REQUEST,
    STORE_OP_FINISH,
    STORE_OP_MANAGE,
    STORE_OP_OWNED,
    STORE_OP_PURCHASE,
    STORE_OP_QUERY,
    STORE_OP_SUBSCRIBE,
    LOCATION_OP_START,
    LOCATION_OP_STOP,
    MAX_NOTIFY_DELAY,
    MAX_NOTIFY_KEY,
    NOTIFY_OP_CANCEL,
    NOTIFY_OP_PERMISSION,
    NOTIFY_OP_SCHEDULE,
    SHARE_OP_SHARE,
    SVC_ADS,
    SVC_GAMES,
    SVC_LOCATION,
    SVC_NOTIFY,
    SVC_REVIEW,
    SVC_SHARE,
    SVC_STORE,
    games_slot_ok,
    kind_service,
    result_kind,
)
from platform.store import (
    MAX_PRODUCTS,
    Product,
    Purchase,
    parse_products,
    parse_purchases,
    product_id_ok,
    subscribe_ok,
    subscribe_text,
    text_ok,
)

comptime MAX_SHARE_TEXT = 16 * 1024
"""The share sheet takes a short text: at most 16 KiB with its title and URL."""

comptime MAX_PENDING_REQUESTS = 256
"""Requests queued in one frame beyond this are refused (REQ_INVALID): a game that asks every frame has a bug."""


struct ServiceRequest(Copyable, Movable):
    """One request as the host sends it: `os_svc_request(svc, op, id, text bytes then data)`."""

    var svc: Int
    var op: Int
    var id: Int
    var text: String
    var data: List[UInt8]  # the bytes of a cloud save write, after `text`

    def __init__(out self, svc: Int, op: Int, id: Int, text: String, var data: List[UInt8] = List[UInt8]()):
        self.svc = svc
        self.op = op
        self.id = id
        self.text = text
        self.data = data^

    def answer_kind(self) -> Int:
        """The packet kind that answers it; 0 when it gets no answer."""
        return result_kind(self.svc, self.op)

    def payload(self) -> List[UInt8]:
        """`text` then `data`, the bytes the host sends."""
        var out = text_bytes(self.text)
        for b in self.data:
            out.append(b)
        return out^


@fieldwise_init
struct Location(Copyable, ImplicitlyCopyable, Movable):
    """One location fix: degrees (WGS 84), the radius in metres that holds the true position with 68 % confidence,
    the altitude in metres (0 when unknown) and the fix's time in milliseconds since 1970."""

    var latitude: Float64
    var longitude: Float64
    var accuracy: Float64
    var altitude: Float64
    var time_ms: Int64


def _f64(s: StringSpan) -> Float64:
    try:
        return Float64(String(s))
    except:
        return 0.0


struct ServiceResult(Copyable, Movable):
    """One answer: the packet kind (platform/packets.mojo KIND_*), the request's id (0: nobody asked), a status
    (STATUS_OK, STATUS_ERROR, or the store's STATUS_CANCELLED / STATUS_PENDING / STATUS_OWNED) and the payload."""

    var kind: Int
    var id: Int
    var status: Int
    var data: List[UInt8]

    def __init__(out self, kind: Int, id: Int, status: Int, var data: List[UInt8]):
        self.kind = kind
        self.id = id
        self.status = status
        self.data = data^

    @staticmethod
    def from_packet(buf: UInt64, n: Int) -> ServiceResult:
        """The packet of length `n` at `buf` (`[kind u8][id u32 LE][status u8][payload]`)."""
        var p = Pointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(buf))
        var id = Int(p[unsafe_offset=1]) | (Int(p[unsafe_offset=2]) << 8) | (Int(p[unsafe_offset=3]) << 16) | (Int(p[unsafe_offset=4]) << 24)
        var data = List[UInt8](capacity=max(n - PACKET_HEADER, 0))
        for i in range(PACKET_HEADER, n):
            data.append(p[unsafe_offset=i])
        return ServiceResult(Int(p[unsafe_offset=0]), id, Int(p[unsafe_offset=5]), data^)

    def service(self) -> Int:
        return kind_service(self.kind)

    def text(self) -> String:
        """The payload as text (the payload of every kind but a cloud save read is UTF-8 text)."""
        var s = String("")
        for b in self.data:
            s += chr(Int(b))
        return s

    def products(self) -> List[Product]:
        """A KIND_STORE_PRODUCTS answer: one Product per line (a subscription: one per offer)."""
        return parse_products(self.text())

    def purchases(self) -> List[Purchase]:
        """A KIND_STORE_PURCHASE or KIND_STORE_OWNED answer."""
        return parse_purchases(self.text())

    def ad_event(self) -> String:
        """A KIND_ADS_SHOW event: `shown`, `reward` or `closed` (empty for other kinds or an error)."""
        if self.kind != KIND_ADS_SHOW or self.status != 0:
            return String("")
        var t = self.text()
        var tab = t.find("\t").or_else(-1)
        return String(t[byte=:tab]) if tab >= 0 else t

    def location(self) -> Location:
        """A KIND_LOCATION fix (all zero for anything else)."""
        if self.kind != KIND_LOCATION or self.status != 0:
            return Location(0, 0, 0, 0, 0)
        var f = self.text().split("\t")
        if len(f) < 5:
            return Location(0, 0, 0, 0, 0)
        var t = Int64(0)
        try:
            t = Int64(Int(String(f[4])))
        except:
            t = 0
        return Location(_f64(f[0]), _f64(f[1]), _f64(f[2]), _f64(f[3]), t)

    def reward(self) -> Int:
        """The amount of a `reward` event, 0 otherwise."""
        if self.ad_event() != "reward":
            return 0
        var parts = self.text().split("\t")
        if len(parts) < 2:
            return 0
        try:
            return Int(parts[1])
        except:
            return 0


@fieldwise_init
struct ServiceStatus(Copyable, ImplicitlyCopyable, Movable):
    """AVAIL_* per service: AVAIL_UNSUPPORTED (0) where the platform has none or the game has not asked yet,
    AVAIL_PROMPT (1) while connecting or before the player was asked, AVAIL_GRANTED (2) when ready, AVAIL_DENIED (3)
    when the player said no (notifications, location)."""

    var store: Int
    var ads: Int
    var games: Int
    var review: Int
    var share: Int
    var notify: Int
    var location: Int

    def __init__(out self):
        self.store = AVAIL_UNSUPPORTED
        self.ads = AVAIL_UNSUPPORTED
        self.games = AVAIL_UNSUPPORTED
        self.review = AVAIL_UNSUPPORTED
        self.share = AVAIL_UNSUPPORTED
        self.notify = AVAIL_UNSUPPORTED
        self.location = AVAIL_UNSUPPORTED

    def of(self, svc: Int) -> Int:
        if svc == SVC_STORE:
            return self.store
        if svc == SVC_ADS:
            return self.ads
        if svc == SVC_GAMES:
            return self.games
        if svc == SVC_REVIEW:
            return self.review
        if svc == SVC_SHARE:
            return self.share
        if svc == SVC_NOTIFY:
            return self.notify
        if svc == SVC_LOCATION:
            return self.location
        return AVAIL_UNSUPPORTED

    def set(mut self, svc: Int, avail: Int):
        if svc == SVC_STORE:
            self.store = avail
        elif svc == SVC_ADS:
            self.ads = avail
        elif svc == SVC_GAMES:
            self.games = avail
        elif svc == SVC_REVIEW:
            self.review = avail
        elif svc == SVC_SHARE:
            self.share = avail
        elif svc == SVC_NOTIFY:
            self.notify = avail
        elif svc == SVC_LOCATION:
            self.location = avail

    def __eq__(self, o: Self) -> Bool:
        return (
            self.store == o.store and self.ads == o.ads and self.games == o.games and self.review == o.review
            and self.share == o.share and self.notify == o.notify and self.location == o.location
        )

    def __ne__(self, o: Self) -> Bool:
        return not self == o


struct Services(Movable):
    """The game's side: builds requests with ids and keeps them until the host takes them."""

    var _next_id: Int
    var _queue: List[ServiceRequest]
    var refused: Int  # calls that returned REQ_INVALID

    def __init__(out self):
        self._next_id = 1
        self._queue = List[ServiceRequest]()
        self.refused = 0

    def _push(mut self, svc: Int, op: Int, text: String, var data: List[UInt8] = List[UInt8]()) -> Int:
        if len(self._queue) >= MAX_PENDING_REQUESTS:
            self.refused += 1
            return REQ_INVALID
        var id = 0
        if result_kind(svc, op) != 0:
            id = self._next_id
            self._next_id = self._next_id + 1 if self._next_id < 0x7FFFFFFF else 1
        self._queue.append(ServiceRequest(svc, op, id, text, data^))
        return id

    def _refuse(mut self) -> Int:
        self.refused += 1
        return REQ_INVALID

    def take(mut self) -> List[ServiceRequest]:
        """The requests made since the last call, in order (`GameMode.service_requests` returns this)."""
        var out = self._queue^
        self._queue = List[ServiceRequest]()
        return out^

    def pending(self) -> Int:
        return len(self._queue)

    # The store (platform/store.mojo).

    def query_products(mut self, products: List[String]) -> Int:
        if len(products) == 0 or len(products) > MAX_PRODUCTS:
            return self._refuse()
        var text = String("")
        for p in products:
            if not product_id_ok(p):
                return self._refuse()
            if text.byte_length() > 0:
                text += "\n"
            text += p
        return self._push(SVC_STORE, STORE_OP_QUERY, text)

    def purchase(mut self, product: String) -> Int:
        """A one-time product (consumable or not)."""
        if not product_id_ok(product):
            return self._refuse()
        return self._push(SVC_STORE, STORE_OP_PURCHASE, product)

    def subscribe(mut self, product: String, offer_token: String, old_product: String = "", old_token: String = "", mode: Int = 0) -> Int:
        """A subscription offer (`Product.offer_token` of a query answer). With `old_product` and `old_token` it changes
        the player's plan, replaced as `mode` says (platform/store.mojo SUB_REPLACE_*)."""
        if not subscribe_ok(product, offer_token, old_product, old_token, mode):
            return self._refuse()
        return self._push(SVC_STORE, STORE_OP_SUBSCRIBE, subscribe_text(product, offer_token, old_product, old_token, mode))

    def consume(mut self, token: String) -> Int:
        """Finish a consumable after granting it: it can be bought again."""
        if token.byte_length() == 0 or not text_ok(token):
            return self._refuse()
        return self._push(SVC_STORE, STORE_OP_FINISH, "consume\t" + token)

    def acknowledge(mut self, token: String) -> Int:
        """Finish anything that is not consumed (a one-time unlock, a subscription), within three days of the purchase."""
        if token.byte_length() == 0 or not text_ok(token):
            return self._refuse()
        return self._push(SVC_STORE, STORE_OP_FINISH, "ack\t" + token)

    def owned(mut self) -> Int:
        """Every purchase not consumed and every active subscription: ask at start to restore."""
        return self._push(SVC_STORE, STORE_OP_OWNED, String(""))

    def manage_subscription(mut self, product: String) -> Int:
        """Open the store's page for cancelling or changing the subscription. No answer: returns 0 when queued."""
        if not product_id_ok(product):
            return self._refuse()
        return self._push(SVC_STORE, STORE_OP_MANAGE, product)

    # Ads (platform/ads.mojo).

    def ad_consent(mut self) -> Int:
        return self._push(SVC_ADS, ADS_OP_CONSENT, String(""))

    def load_ad(mut self, format: Int, unit: String) -> Int:
        if (format != AD_INTERSTITIAL and format != AD_REWARDED) or not unit_ok(unit):
            return self._refuse()
        return self._push(SVC_ADS, ADS_OP_LOAD, String(format) + "\t" + unit)

    def show_ad(mut self, format: Int) -> Int:
        if format != AD_INTERSTITIAL and format != AD_REWARDED:
            return self._refuse()
        return self._push(SVC_ADS, ADS_OP_SHOW, String(format))

    def banner(mut self, unit: String, top: Bool) -> Int:
        if not unit_ok(unit):
            return self._refuse()
        return self._push(SVC_ADS, ADS_OP_BANNER, unit + ("\t1" if top else "\t0"))

    def hide_banner(mut self) -> Int:
        return self._push(SVC_ADS, ADS_OP_HIDE, String(""))

    # Play Games: sign in, achievements, leaderboards, saved games.

    def sign_in(mut self, server_client_id: String = "") -> Int:
        """KIND_SIGN_IN: `player` or `player \\t server auth code` (with a server client id)."""
        if not text_ok(server_client_id):
            return self._refuse()
        return self._push(SVC_GAMES, GAMES_OP_SIGN_IN, server_client_id)

    def unlock(mut self, achievement: String) -> Int:
        if achievement.byte_length() == 0 or achievement.byte_length() > MAX_NAME or not text_ok(achievement):
            return self._refuse()
        return self._push(SVC_GAMES, GAMES_OP_UNLOCK, achievement)

    def submit_score(mut self, leaderboard: String, score: Int64) -> Int:
        if leaderboard.byte_length() == 0 or leaderboard.byte_length() > MAX_NAME or not text_ok(leaderboard):
            return self._refuse()
        return self._push(SVC_GAMES, GAMES_OP_STAT, leaderboard + "\t" + String(score))

    def show_achievements(mut self) -> Int:
        return self._push(SVC_GAMES, GAMES_OP_SHOW, String(""))

    def show_leaderboard(mut self, leaderboard: String) -> Int:
        if leaderboard.byte_length() == 0 or not text_ok(leaderboard):
            return self._refuse()
        return self._push(SVC_GAMES, GAMES_OP_SHOW, leaderboard)

    def cloud_write(mut self, slot: String, data: List[UInt8]) -> Int:
        """A Play saved game: a slot of 1 to 100 of `A-Z a-z 0-9 - . _ ~`, at most MAX_GAMES_SAVE bytes."""
        if not games_slot_ok(slot) or len(data) > MAX_GAMES_SAVE:
            return self._refuse()
        return self._push(SVC_GAMES, GAMES_OP_SAVE, slot + "\n", data.copy())

    def cloud_read(mut self, slot: String) -> Int:
        """KIND_SAVE_READ: STATUS_OK and the bytes, or STATUS_NOT_FOUND."""
        if not games_slot_ok(slot):
            return self._refuse()
        return self._push(SVC_GAMES, GAMES_OP_LOAD, slot)

    # The store's review dialog (platform/review.mojo).

    def review(mut self, fake: Bool = False) -> Int:
        """KIND_REVIEW once the flow ended (it does not say whether the dialog showed). `fake` runs Play's test flow."""
        return self._push(SVC_REVIEW, REVIEW_OP_REQUEST, "fake" if fake else "")

    # The share sheet, local notifications, location (docs/platform.md "Share, notifications, location").

    def share(mut self, text: String, title: String = "", url: String = "") -> Int:
        """The platform's share sheet with `text` (and a title and a link). Ask right after a tap: browsers allow it
        only then. KIND_SHARE: OK, STATUS_CANCELLED when the player closed it, ERROR `unsupported`."""
        if not text_ok(title) or not text_ok(url) or "\t" in text:
            return self._refuse()
        var n = text.byte_length() + title.byte_length() + url.byte_length()
        if n == 0 or n > MAX_SHARE_TEXT:
            return self._refuse()
        return self._push(SVC_SHARE, SHARE_OP_SHARE, title + "\t" + text + "\t" + url)

    def notify(mut self, key: String, delay_s: Int, title: String, body: String) -> Int:
        """Show a notification in `delay_s` seconds (1 to 30 days ahead), replacing one with the same key. On Android
        it is shown when the game is closed too, until the phone restarts; on the web only while the page is open.
        Asks the player for the permission first when it is undecided. KIND_NOTIFY: OK the key, ERROR `denied`."""
        if key.byte_length() == 0 or key.byte_length() > MAX_NOTIFY_KEY or not text_ok(key):
            return self._refuse()
        if delay_s < 1 or delay_s > MAX_NOTIFY_DELAY or title.byte_length() == 0 or not text_ok(title) or not text_ok(body):
            return self._refuse()
        return self._push(SVC_NOTIFY, NOTIFY_OP_SCHEDULE, key + "\t" + String(delay_s) + "\t" + title + "\t" + body)

    def cancel_notification(mut self, key: String) -> Int:
        if key.byte_length() == 0 or key.byte_length() > MAX_NOTIFY_KEY or not text_ok(key):
            return self._refuse()
        return self._push(SVC_NOTIFY, NOTIFY_OP_CANCEL, key)

    def notification_permission(mut self) -> Int:
        """Ask for the permission now (at a moment the player understands why). KIND_NOTIFY: OK `granted`, ERROR `denied`."""
        return self._push(SVC_NOTIFY, NOTIFY_OP_PERMISSION, String(""))

    def location_start(mut self, precise: Bool = False) -> Int:
        """Location fixes, each a KIND_LOCATION answer with this request's id (`r.location()`), until `location_stop`.
        `precise` asks for GPS accuracy (Android: the fine location permission); coarse is about a city block. ERROR
        `denied` or `unavailable` ends the updates."""
        return self._push(SVC_LOCATION, LOCATION_OP_START, "precise" if precise else "coarse")

    def location_stop(mut self) -> Int:
        return self._push(SVC_LOCATION, LOCATION_OP_STOP, String(""))


def refused_result(req: ServiceRequest, code: Int) -> ServiceResult:
    """The answer a host gives at once to a request it could not send."""
    return ServiceResult(req.answer_kind(), req.id, STATUS_ERROR, text_bytes("refused " + String(code)))
