"""The store and ads imports (docs/store-ads.md) and the seams over them: OsStore (platform/store.mojo) and OsAds
(platform/ads.mojo).

    os_svc_available(svc) -> availability       AVAIL_UNSUPPORTED where the host has no such service (the web)
    os_svc_request(svc, op, id, ptr, len) -> 0  the request text (below) is copied; the result arrives through os_poll
                                                as a KIND_STORE_* / KIND_ADS_* packet; -5 unsupported, -3 invalid

    SVC_STORE  op 1 query     product ids, one per line
               op 2 purchase  the product id
               op 3 finish    `consume \t token` or `ack \t token`
               op 4 owned     empty
               op 5 subscribe `product \t offer_token \t old_product \t old_token \t mode` -> KIND_STORE_PURCHASE
               op 6 manage    the product (no result): the store's subscription page
    SVC_ADS    op 1 consent   empty
               op 2 load      `format \t unit`
               op 3 show      `format`
               op 4 banner    `unit \t top (0 or 1)`
               op 5 hide      empty (no result)
    SVC_GAMES  op 1 sign in   the game's server client id or empty  -> KIND_SIGN_IN `player` or `player \t server auth code`
               op 2 unlock    achievement id                        -> KIND_UNLOCK, the id
               op 3 stat      `leaderboard id \t score`             -> KIND_STAT, the id
               op 4 save      `slot \n` then the bytes              -> KIND_SAVE_WRITE, the slot
               op 5 load      slot                                  -> KIND_SAVE_READ, the bytes (STATUS_NOT_FOUND: none)
               op 6 show      empty: the achievements screen, or a leaderboard id (no result)
    SVC_REVIEW op 1 review    empty, or `fake` for the store's test flow -> KIND_REVIEW

The checks the in-memory seams make (product ids, units, formats) are made here before anything reaches the host, so
the host only forwards. The Android shell answers with Google Play Billing, AdMob, Play Games Services and Play's
in-app review (shell/native/w2c_android_os.c, Billing.java, AdsHost.java, Games.java, ReviewHost.java).

The Play Games seams fit the existing traits: OsIdentity (platform/identity.mojo; the token is the server auth code a
game server trades for the player's identity, only when a server client id is given), OsAchievements
(platform/achievements.mojo; `set_stat` submits a leaderboard score, the stat name being the leaderboard id) and
OsSavedGames (platform/cloud_save.mojo; Play's saved games: a slot of 1 to 100 of `A-Z a-z 0-9 - . _ ~`, at most
MAX_GAMES_SAVE bytes). Their router must be made with a cap of at least PACKET_HEADER + MAX_GAMES_SAVE for a save to
be read back."""
from std.ffi import external_call
from std.memory import alloc
from os_router import OsRouter
from platform.ads import AD_INTERSTITIAL, AD_REWARDED, Ads, unit_ok
from platform.achievements import Achievements, MAX_NAME
from platform.cloud_save import CloudSave
from platform.identity import Identity
from platform.packets import (
    KIND_ADS_CONSENT,
    KIND_ADS_LOAD,
    KIND_ADS_SHOW,
    KIND_REVIEW,
    KIND_SAVE_READ,
    KIND_SAVE_WRITE,
    KIND_SIGN_IN,
    KIND_STAT,
    KIND_STORE_FINISH,
    KIND_STORE_OWNED,
    KIND_STORE_PRODUCTS,
    KIND_STORE_PURCHASE,
    KIND_UNLOCK,
    PACKET_HEADER,
    REQ_INVALID,
    STATUS_OK,
)
from platform.review import Review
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
    MAX_SVC_REQUEST,
    REVIEW_OP_REQUEST,
    STORE_OP_FINISH,
    STORE_OP_MANAGE,
    STORE_OP_OWNED,
    STORE_OP_PURCHASE,
    STORE_OP_QUERY,
    STORE_OP_SUBSCRIBE,
    SVC_ADS,
    SVC_GAMES,
    SVC_REVIEW,
    SVC_STORE,
    games_slot_ok,
)
from platform.store import MAX_PRODUCTS, Store, product_id_ok, subscribe_ok, subscribe_text, text_ok

def os_svc_available(svc: Int32) -> Int32:
    return external_call["os_svc_available", Int32](svc)


def os_svc_request(svc: Int32, op: Int32, id: Int32, ptr: UInt64, length: UInt64) -> Int32:
    return external_call["os_svc_request", Int32](svc, op, id, ptr, length)


def svc_request(svc: Int, op: Int, id: Int, text: String) -> Int:
    """Copy `text` and make the request (the host copies it before returning)."""
    var b = text.as_bytes()
    var n = len(b)
    var p = alloc[UInt8](max(n, 1))
    for i in range(n):
        p[i] = b[i]
    var r = Int(os_svc_request(Int32(svc), Int32(op), Int32(id), UInt64(Int(p)), UInt64(n)))
    p.free()
    return r


def svc_request_bytes(svc: Int, op: Int, id: Int, head: String, ptr: UInt64, length: Int) -> Int:
    """`head` then `length` bytes at `ptr`, as one request."""
    var hb = head.as_bytes()
    var hn = len(hb)
    var p = alloc[UInt8](max(hn + length, 1))
    for i in range(hn):
        p[i] = hb[i]
    var src = UnsafePointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(ptr))
    for i in range(length):
        p[hn + i] = src[i]
    var r = Int(os_svc_request(Int32(svc), Int32(op), Int32(id), UInt64(Int(p)), UInt64(hn + length)))
    p.free()
    return r


def _payload(buf: UInt64, n: Int) -> String:
    """The payload of the packet at `buf` (length `n`) as text."""
    var p = UnsafePointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(buf))
    var out = String("")
    for i in range(PACKET_HEADER, n):
        out += chr(Int(p[i]))
    return out


def _poll_kinds(router: OsRouter, first: Int, last: Int, buf: UInt64, cap: Int) -> Int:
    for k in range(first, last + 1):
        var n = router.take_service(k, buf, cap)
        if n != 0:
            return n
    return 0


struct OsStore(Store):
    var _router: OsRouter

    def __init__(out self, router: OsRouter):
        self._router = router

    def availability(self) -> Int:
        return Int(os_svc_available(Int32(SVC_STORE)))

    def query(mut self, id: Int, products: List[String]) -> Int:
        if len(products) == 0 or len(products) > MAX_PRODUCTS:
            return REQ_INVALID
        var text = String("")
        for p in products:
            if not product_id_ok(p):
                return REQ_INVALID
            if text.byte_length() > 0:
                text += "\n"
            text += p
        return svc_request(SVC_STORE, STORE_OP_QUERY, id, text)

    def purchase(mut self, id: Int, product: String) -> Int:
        if not product_id_ok(product):
            return REQ_INVALID
        return svc_request(SVC_STORE, STORE_OP_PURCHASE, id, product)

    def finish(mut self, id: Int, token: String, consume: Bool) -> Int:
        if token.byte_length() == 0 or not text_ok(token):
            return REQ_INVALID
        return svc_request(SVC_STORE, STORE_OP_FINISH, id, ("consume\t" if consume else "ack\t") + token)

    def owned(mut self, id: Int) -> Int:
        return svc_request(SVC_STORE, STORE_OP_OWNED, id, String(""))

    def subscribe(mut self, id: Int, product: String, offer_token: String, old_product: String, old_token: String, mode: Int) -> Int:
        if not subscribe_ok(product, offer_token, old_product, old_token, mode):
            return REQ_INVALID
        return svc_request(SVC_STORE, STORE_OP_SUBSCRIBE, id, subscribe_text(product, offer_token, old_product, old_token, mode))

    def manage(mut self, product: String) -> Int:
        if not product_id_ok(product):
            return REQ_INVALID
        return svc_request(SVC_STORE, STORE_OP_MANAGE, 0, product)

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return _poll_kinds(self._router, KIND_STORE_PRODUCTS, KIND_STORE_OWNED, buf, cap)

    def dropped(self) -> Int:
        return self._router.service_dropped()


struct OsAds(Ads):
    var _router: OsRouter

    def __init__(out self, router: OsRouter):
        self._router = router

    def availability(self) -> Int:
        return Int(os_svc_available(Int32(SVC_ADS)))

    def consent(mut self, id: Int) -> Int:
        return svc_request(SVC_ADS, ADS_OP_CONSENT, id, String(""))

    def load(mut self, id: Int, format: Int, unit: String) -> Int:
        if (format != AD_INTERSTITIAL and format != AD_REWARDED) or not unit_ok(unit):
            return REQ_INVALID
        return svc_request(SVC_ADS, ADS_OP_LOAD, id, String(format) + "\t" + unit)

    def show(mut self, id: Int, format: Int) -> Int:
        if format != AD_INTERSTITIAL and format != AD_REWARDED:
            return REQ_INVALID
        return svc_request(SVC_ADS, ADS_OP_SHOW, id, String(format))

    def banner(mut self, id: Int, unit: String, top: Bool) -> Int:
        if not unit_ok(unit):
            return REQ_INVALID
        return svc_request(SVC_ADS, ADS_OP_BANNER, id, unit + ("\t1" if top else "\t0"))

    def hide_banner(mut self):
        _ = svc_request(SVC_ADS, ADS_OP_HIDE, 0, String(""))

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return _poll_kinds(self._router, KIND_ADS_CONSENT, KIND_ADS_SHOW, buf, cap)

    def dropped(self) -> Int:
        return self._router.service_dropped()


struct OsIdentity(Identity):
    """Sign in to Play Games. With a server client id (the OAuth web client of the game's Google Cloud project), the
    token is a one-time server auth code the game's server exchanges for the player's verified id."""

    var _router: OsRouter
    var _server_client_id: String
    var _player: String
    var _token: List[UInt8]

    def __init__(out self, router: OsRouter, server_client_id: String = ""):
        self._router = router
        self._server_client_id = server_client_id
        self._player = String("")
        self._token = List[UInt8]()

    def availability(self) -> Int:
        return Int(os_svc_available(Int32(SVC_GAMES)))

    def player_id(self) -> String:
        return self._player

    def token(self) -> List[UInt8]:
        return self._token.copy()

    def sign_in(mut self, id: Int) -> Int:
        if not text_ok(self._server_client_id):
            return REQ_INVALID
        return svc_request(SVC_GAMES, GAMES_OP_SIGN_IN, id, self._server_client_id)

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        """A KIND_SIGN_IN packet whose payload is the player id; the auth code, when one came, is kept as `token()`."""
        var n = self._router.take_service(KIND_SIGN_IN, buf, cap)
        if n <= PACKET_HEADER:
            return n
        var p = UnsafePointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(buf))
        if Int(p[5]) != STATUS_OK:
            return n
        var tab = n
        for i in range(PACKET_HEADER, n):
            if p[i] == 9:
                tab = i
                break
        self._player = String("")
        for i in range(PACKET_HEADER, tab):
            self._player += chr(Int(p[i]))
        self._token = List[UInt8]()
        for i in range(tab + 1, n):
            self._token.append(p[i])
        return tab

    def dropped(self) -> Int:
        return self._router.service_dropped()


struct OsAchievements(Achievements):
    """Play Games achievements and leaderboards: `unlock(id, achievement id)`, `set_stat(id, leaderboard id, score)`.
    `is_unlocked` and `stat` answer from what this run saw succeed."""

    var _router: OsRouter
    var _unlocked: List[String]
    var _stat_names: List[String]
    var _stat_values: List[Int64]

    def __init__(out self, router: OsRouter):
        self._router = router
        self._unlocked = List[String]()
        self._stat_names = List[String]()
        self._stat_values = List[Int64]()

    def availability(self) -> Int:
        return Int(os_svc_available(Int32(SVC_GAMES)))

    def unlock(mut self, id: Int, name: String) -> Int:
        if name.byte_length() == 0 or name.byte_length() > MAX_NAME or not text_ok(name):
            return REQ_INVALID
        return svc_request(SVC_GAMES, GAMES_OP_UNLOCK, id, name)

    def set_stat(mut self, id: Int, name: String, value: Int64) -> Int:
        if name.byte_length() == 0 or name.byte_length() > MAX_NAME or not text_ok(name):
            return REQ_INVALID
        var r = svc_request(SVC_GAMES, GAMES_OP_STAT, id, name + "\t" + String(value))
        if r == 0:
            var found = False
            for i in range(len(self._stat_names)):
                if self._stat_names[i] == name:
                    self._stat_values[i] = value
                    found = True
            if not found:
                self._stat_names.append(name)
                self._stat_values.append(value)
        return r

    def show(mut self, leaderboard: String = "") -> Int:
        """Play's own screen: the achievements, or the leaderboard `leaderboard`. No result packet."""
        if not text_ok(leaderboard):
            return REQ_INVALID
        return svc_request(SVC_GAMES, GAMES_OP_SHOW, 0, leaderboard)

    def is_unlocked(self, name: String) -> Bool:
        for u in self._unlocked:
            if u == name:
                return True
        return False

    def stat(self, name: String) -> Int64:
        for i in range(len(self._stat_names)):
            if self._stat_names[i] == name:
                return self._stat_values[i]
        return 0

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        var n = self._router.take_service(KIND_UNLOCK, buf, cap)
        if n > PACKET_HEADER:
            var p = UnsafePointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(buf))
            var name = _payload(buf, n)
            if Int(p[5]) == STATUS_OK and not self.is_unlocked(name):
                self._unlocked.append(name)
        if n != 0:
            return n
        return self._router.take_service(KIND_STAT, buf, cap)

    def dropped(self) -> Int:
        return self._router.service_dropped()


struct OsSavedGames(CloudSave):
    """Play Games saved games (snapshots). A write replaces the slot; a conflict between devices keeps the most
    recently modified one."""

    var _router: OsRouter

    def __init__(out self, router: OsRouter):
        self._router = router

    def availability(self) -> Int:
        return Int(os_svc_available(Int32(SVC_GAMES)))

    def write_request(mut self, id: Int, slot: String, ptr: UInt64, length: Int) -> Int:
        if not games_slot_ok(slot) or length < 0 or length > MAX_GAMES_SAVE:
            return REQ_INVALID
        return svc_request_bytes(SVC_GAMES, GAMES_OP_SAVE, id, slot + "\n", ptr, length)

    def read_request(mut self, id: Int, slot: String) -> Int:
        if not games_slot_ok(slot):
            return REQ_INVALID
        return svc_request(SVC_GAMES, GAMES_OP_LOAD, id, slot)

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return _poll_kinds(self._router, KIND_SAVE_WRITE, KIND_SAVE_READ, buf, cap)

    def dropped(self) -> Int:
        return self._router.service_dropped()


struct OsReview(Review):
    """Google Play's in-app review. `fake` uses Play's test flow (FakeReviewManager): no dialog, always STATUS_OK."""

    var _router: OsRouter
    var _fake: Bool

    def __init__(out self, router: OsRouter, fake: Bool = False):
        self._router = router
        self._fake = fake

    def availability(self) -> Int:
        return Int(os_svc_available(Int32(SVC_REVIEW)))

    def request(mut self, id: Int) -> Int:
        return svc_request(SVC_REVIEW, REVIEW_OP_REQUEST, id, "fake" if self._fake else "")

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return self._router.take_service(KIND_REVIEW, buf, cap)

    def dropped(self) -> Int:
        return self._router.service_dropped()
