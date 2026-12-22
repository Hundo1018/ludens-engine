"""A shop game in a few lines, run through the same host path as `AppOf` (app/game_services.mojo), so a test can play it
against the web page's fake services (tests/test_services.mjs, shell/web/services_fake.mjs) or no services at all.

`p_frame(action)` is one frame: the answers go to the game, the game acts (ACT_*), its requests go to the host.
`p_state(h)` writes the game's state as text and returns its length; `p_text_ptr(h)` is its address."""
from std.memory import Layout, alloc
from os_router import OsRouter
from game_services import GameServiceHost
from game.services import ServiceResult, ServiceStatus, Services
from platform.ads import AdFormat, TEST_UNIT_REWARDED
from platform.packets import (
    KIND_ADS_LOAD,
    KIND_ADS_SHOW,
    KIND_LOCATION,
    KIND_NOTIFY,
    KIND_REVIEW,
    KIND_SHARE,
    KIND_SAVE_READ,
    KIND_SIGN_IN,
    KIND_STAT,
    KIND_STORE_FINISH,
    KIND_STORE_OWNED,
    KIND_STORE_PRODUCTS,
    KIND_STORE_PURCHASE,
    KIND_UNLOCK,
    STATUS_OK,
)
from platform.store import SUB_REPLACE_WITH_TIME_PRORATION

comptime ACT_NONE = 0
comptime ACT_QUERY = 1
comptime ACT_BUY_COINS = 2
comptime ACT_SUBSCRIBE = 3  # the monthly plan
comptime ACT_OWNED = 4
comptime ACT_REWARDED_AD = 5
comptime ACT_PLAY_GAMES = 6  # sign in, unlock, submit a score
comptime ACT_CLOUD = 7  # write a saved game, read it back
comptime ACT_REVIEW = 8
comptime ACT_UPGRADE = 9  # monthly to yearly
comptime ACT_MANAGE = 10
comptime ACT_MISSING = 11  # read a saved game nobody wrote
comptime ACT_SHARE = 12
comptime ACT_NOTIFY = 13  # schedule "energy" in 2 s
comptime ACT_LOCATION = 14  # coarse
comptime ACT_LOCATION_STOP = 15
comptime ACT_NOTIFY_CANCEL = 16


struct ShopGame(Movable):
    var svc: Services
    var status: ServiceStatus
    var coins: Int
    var vip: String  # the base plan of the subscription the game knows of, empty when none
    var vip_token: String
    var monthly: String  # offer tokens from the products answer
    var yearly: String
    var products: Int
    var player: String
    var unlocked: Int
    var scores: Int
    var cloud: String
    var reviews: Int
    var ad_events: String
    var errors: String
    var answers: Int
    var shares: String
    var notified: String
    var fixes: Int
    var lat: Float64
    var lon: Float64

    def __init__(out self):
        self.svc = Services()
        self.status = ServiceStatus()
        self.coins = 0
        self.vip = String("")
        self.vip_token = String("")
        self.monthly = String("")
        self.yearly = String("")
        self.products = 0
        self.player = String("")
        self.unlocked = 0
        self.scores = 0
        self.cloud = String("")
        self.reviews = 0
        self.ad_events = String("")
        self.errors = String("")
        self.answers = 0
        self.shares = String("")
        self.notified = String("")
        self.fixes = 0
        self.lat = 0
        self.lon = 0

    def service_results(mut self, status: ServiceStatus, results: List[ServiceResult]):
        self.status = status
        for r in results:
            self.answers += 1
            if r.kind == KIND_SHARE:
                self.shares += String(r.status) + ":" + r.text() + ","
                continue
            if r.status != STATUS_OK and r.kind != KIND_SAVE_READ:
                self.errors += String(r.kind) + ":" + String(r.status) + ":" + r.text().replace(" ", "_") + ";"
                continue
            if r.kind == KIND_STORE_PRODUCTS:
                for p in r.products():
                    self.products += 1
                    if p.is_subscription() and p.base_plan == "monthly" and p.offer == "":
                        self.monthly = p.offer_token
                    elif p.is_subscription() and p.base_plan == "yearly":
                        self.yearly = p.offer_token
            elif r.kind == KIND_STORE_PURCHASE or r.kind == KIND_STORE_OWNED:
                for p in r.purchases():
                    if p.state != .purchased:
                        continue
                    if p.product == "coins_100":
                        self.coins += 100
                        _ = self.svc.consume(p.token)
                    elif p.product == "vip":
                        self.vip = "on" if p.auto_renewing else "cancelled"
                        self.vip_token = p.token
                        if not p.acknowledged:
                            _ = self.svc.acknowledge(p.token)
            elif r.kind == KIND_ADS_LOAD:
                _ = self.svc.show_ad(AdFormat.rewarded)
            elif r.kind == KIND_ADS_SHOW:
                self.ad_events += r.ad_event() + ","
                self.coins += r.reward()
            elif r.kind == KIND_SIGN_IN:
                self.player = r.text()
            elif r.kind == KIND_UNLOCK:
                self.unlocked += 1
            elif r.kind == KIND_STAT:
                self.scores += 1
            elif r.kind == KIND_SAVE_READ:
                self.cloud = r.text() if r.status == STATUS_OK else "missing"
            elif r.kind == KIND_REVIEW:
                self.reviews += 1
            elif r.kind == KIND_NOTIFY:
                self.notified += r.text() + ","
            elif r.kind == KIND_LOCATION:
                var fix = r.location()
                self.fixes += 1
                self.lat = fix.latitude
                self.lon = fix.longitude

    def act(mut self, action: Int):
        if action == ACT_QUERY:
            var ids = List[String]()
            ids.append("coins_100")
            ids.append("no_ads")
            ids.append("vip")
            _ = self.svc.query_products(ids)
        elif action == ACT_BUY_COINS:
            _ = self.svc.purchase("coins_100")
        elif action == ACT_SUBSCRIBE:
            _ = self.svc.subscribe("vip", self.monthly)
        elif action == ACT_OWNED:
            _ = self.svc.owned()
        elif action == ACT_REWARDED_AD:
            _ = self.svc.ad_consent()
            _ = self.svc.load_ad(AdFormat.rewarded, TEST_UNIT_REWARDED)
        elif action == ACT_PLAY_GAMES:
            _ = self.svc.sign_in()
            _ = self.svc.unlock("CgkI_first_win")
            _ = self.svc.submit_score("CgkI_board", 4200)
        elif action == ACT_CLOUD:
            var data = List[UInt8]()
            for b in "level=3".as_bytes():
                data.append(b)
            _ = self.svc.cloud_write("slot-1", data)
            _ = self.svc.cloud_read("slot-1")
        elif action == ACT_REVIEW:
            _ = self.svc.review()
        elif action == ACT_UPGRADE:
            _ = self.svc.subscribe("vip", self.yearly, "vip", self.vip_token, SUB_REPLACE_WITH_TIME_PRORATION)
        elif action == ACT_MANAGE:
            _ = self.svc.manage_subscription("vip")
        elif action == ACT_MISSING:
            _ = self.svc.cloud_read("slot-2")
        elif action == ACT_SHARE:
            _ = self.svc.share("I scored 4200", title="Ludens", url="https://example.com/ludens")
        elif action == ACT_NOTIFY:
            _ = self.svc.notify("energy", 2, "Energy is full", "Come back and play")
        elif action == ACT_NOTIFY_CANCEL:
            _ = self.svc.cancel_notification("energy")
        elif action == ACT_LOCATION:
            _ = self.svc.location_start()
        elif action == ACT_LOCATION_STOP:
            _ = self.svc.location_stop()

    def state(self) -> String:
        return (
            "coins=" + String(self.coins) + " vip=" + self.vip + " products=" + String(self.products) + " player=" + self.player
            + " unlocked=" + String(self.unlocked) + " scores=" + String(self.scores) + " cloud=" + self.cloud + " reviews="
            + String(self.reviews) + " ads=" + self.ad_events + " store=" + String(self.status.store.code()) + " games="
            + String(self.status.games.code()) + " answers=" + String(self.answers) + " errors=" + self.errors + " shares="
            + self.shares.replace(" ", "_") + " notified=" + self.notified.replace(" ", "_") + " fixes=" + String(self.fixes)
            + " lat=" + String(self.lat) + " lon=" + String(self.lon) + " notify=" + String(self.status.notify.code())
            + " location=" + String(self.status.location.code())
        )


struct _Probe(Movable):
    var game: ShopGame
    var host: GameServiceHost
    var text: String

    def __init__(out self):
        self.game = ShopGame()
        self.host = GameServiceHost(OsRouter(1024 * 1024))
        self.text = String("")


def _probe(h: UInt64) -> Pointer[_Probe, MutAnyOrigin]:
    return Pointer[_Probe, MutAnyOrigin](unsafe_from_address=Int(h))


@export
def p_new() abi("C") -> UInt64:
    var p = alloc(Layout[_Probe](length=1)).unsafe_leak()
    p.unsafe_write(_Probe())
    return UInt64(Int(p))


@export
def p_frame(h: UInt64, action: Int32) abi("C") -> Int32:
    """One frame; returns how many requests the game sent."""
    var p = _probe(h)
    p[].game.service_results(p[].host.status(), p[].host.collect())
    p[].game.act(Int(action))
    var reqs = p[].game.svc.take()
    var n = len(reqs)
    p[].host.send_all(reqs)
    return Int32(n)


@export
def p_state(h: UInt64) abi("C") -> Int32:
    var p = _probe(h)
    p[].text = p[].game.state() + " sent=" + String(p[].host.sent) + " refused=" + String(p[].host.refused)
    return Int32(p[].text.byte_length())


@export
def p_text_ptr(h: UInt64) abi("C") -> UInt64:
    return UInt64(Int(_probe(h)[].text.unsafe_ptr()))
