"""The game's side of the platform services (game/services.mojo): the request each `Services` call queues (service,
operation, id, text), the refusals, the answers read back from packets, and a shop loop played against the in-memory
store and ads (platform/store.mojo MemoryStore, platform/ads.mojo MemoryAds) the way a host would run it.

    pixi run -e wasm test-transport     (with the platform tests)"""
from game.services import MAX_PENDING_REQUESTS, ServiceRequest, ServiceResult, ServiceStatus, Services, refused_result
from platform.ads import AD_BANNER, AD_REWARDED, MemoryAds, TEST_UNIT_REWARDED
from platform.device import AVAIL_GRANTED, AVAIL_UNSUPPORTED
from platform.packets import (
    KIND_ADS_LOAD,
    KIND_LOCATION,
    KIND_NOTIFY,
    KIND_SHARE,
    KIND_ADS_SHOW,
    KIND_SAVE_WRITE,
    KIND_STORE_FINISH,
    KIND_STORE_PRODUCTS,
    KIND_STORE_PURCHASE,
    REQ_INVALID,
    STATUS_ERROR,
    STATUS_OK,
    packet,
    text_bytes,
)
from platform.services import (
    ADS_OP_HIDE,
    ADS_OP_LOAD,
    GAMES_OP_SAVE,
    GAMES_OP_STAT,
    STORE_OP_FINISH,
    STORE_OP_MANAGE,
    STORE_OP_OWNED,
    STORE_OP_QUERY,
    STORE_OP_SUBSCRIBE,
    NOTIFY_OP_SCHEDULE,
    LOCATION_OP_STOP,
    SVC_ADS,
    SVC_LOCATION,
    SVC_NOTIFY,
    SVC_SHARE,
    SVC_GAMES,
    SVC_STORE,
    kind_service,
    result_kind,
)
from platform.store import MemoryStore, SUB_REPLACE_DEFERRED


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def check(mut self, ok: Bool, label: String):
        if ok:
            self.passed += 1
        else:
            self.failed += 1
        print("  [" + ("PASS" if ok else "FAIL") + "] " + label)


def result_of(var bytes: List[UInt8]) -> ServiceResult:
    var r = ServiceResult.from_packet(UInt64(Int(bytes.unsafe_ptr())), len(bytes))
    _ = len(bytes)  # alive until the packet is read
    return r^


def answer_store(mut store: MemoryStore, req: ServiceRequest) raises -> Int:
    """What a host does with a store request, on the in-memory store: the same texts the Android shell reads."""
    var t = req.text
    if req.op == STORE_OP_QUERY:
        var ids = List[String]()
        for p in t.split("\n"):
            ids.append(String(p))
        return store.query(req.id, ids)
    if req.op == STORE_OP_FINISH:
        var f = t.split("\t")
        return store.finish(req.id, String(f[1]), f[0] == "consume")
    if req.op == STORE_OP_SUBSCRIBE:
        var f = List[String]()
        for x in t.split("\t"):
            f.append(String(x))
        if len(f) != 5:
            return REQ_INVALID
        return store.subscribe(req.id, f[0], f[1], f[2], f[3], Int(f[4]))
    if req.op == STORE_OP_MANAGE:
        return store.manage(t)
    if req.op == STORE_OP_OWNED:
        return store.owned(req.id)
    return store.purchase(req.id, t)


def drain_store(mut store: MemoryStore) -> List[ServiceResult]:
    var buf = List[UInt8](length=4096, fill=0)
    var out = List[ServiceResult]()
    while True:
        var n = store.poll(UInt64(Int(buf.unsafe_ptr())), len(buf))
        if n <= 0:
            break
        out.append(ServiceResult.from_packet(UInt64(Int(buf.unsafe_ptr())), n))
    return out^


def main() raises:
    var c = Check()

    print("requests")
    var s = Services()
    var ids = List[String]()
    ids.append("coins_100")
    ids.append("vip")
    var q = s.query_products(ids)
    var b = s.purchase("coins_100")
    var sub = s.subscribe("vip", "tok-1", "vip_old", "old-token", SUB_REPLACE_DEFERRED)
    var m = s.manage_subscription("vip")
    var h = s.hide_banner()
    var st = s.submit_score("board1", 1234)
    var data = List[UInt8]()
    data.append(1)
    data.append(0)
    data.append(255)
    var cw = s.cloud_write("slot-1", data)
    c.check(q == 1 and b == 2 and sub == 3 and st == 4 and cw == 5, "answered requests get ids 1, 2, 3, ... in order")
    c.check(m == 0 and h == 0, "requests with no answer get id 0")
    var reqs = s.take()
    c.check(len(reqs) == 7 and s.pending() == 0, "take returns the seven requests and empties the queue")
    c.check(reqs[0].svc == SVC_STORE and reqs[0].op == STORE_OP_QUERY and reqs[0].text == "coins_100\nvip", "query: one product id per line")
    c.check(reqs[2].op == STORE_OP_SUBSCRIBE and reqs[2].text == "vip\ttok-1\tvip_old\told-token\t" + String(SUB_REPLACE_DEFERRED), "subscribe: product, offer token, old product, old token, mode")
    c.check(reqs[3].op == STORE_OP_MANAGE and reqs[3].answer_kind() == 0, "manage: no answer kind")
    c.check(reqs[4].svc == SVC_ADS and reqs[4].op == ADS_OP_HIDE, "hide banner")
    c.check(reqs[5].svc == SVC_GAMES and reqs[5].op == GAMES_OP_STAT and reqs[5].text == "board1\t1234", "score: leaderboard \\t score")
    var pl = reqs[6].payload()
    c.check(reqs[6].op == GAMES_OP_SAVE and len(pl) == 10 and pl[6] == 10 and pl[7] == 1 and pl[8] == 0 and pl[9] == 255, "cloud write: `slot-1\\n` then the bytes")

    print("refusals")
    var r = Services()
    c.check(r.purchase("Coins") == REQ_INVALID and r.query_products(List[String]()) == REQ_INVALID, "a bad product id, an empty query")
    c.check(r.subscribe("vip", "") == REQ_INVALID and r.subscribe("vip", "t", "old", "", 1) == REQ_INVALID, "no offer token; an old product without its token")
    c.check(r.load_ad(AD_BANNER, TEST_UNIT_REWARDED) == REQ_INVALID and r.load_ad(AD_REWARDED, "") == REQ_INVALID, "load: banner format, empty unit")
    c.check(r.consume("") == REQ_INVALID and r.acknowledge("a\tb") == REQ_INVALID, "an empty token, a token with a tab")
    c.check(r.cloud_write("bad slot", List[UInt8]()) == REQ_INVALID and r.cloud_read("") == REQ_INVALID, "a slot with a space, an empty slot")
    c.check(r.unlock("") == REQ_INVALID and r.show_leaderboard("") == REQ_INVALID, "an empty achievement or leaderboard")
    c.check(r.pending() == 0 and r.refused == 12, "nothing queued, 12 refusals counted: " + String(r.refused))
    for _ in range(MAX_PENDING_REQUESTS):
        _ = r.owned()
    c.check(r.owned() == REQ_INVALID and r.pending() == MAX_PENDING_REQUESTS, "more than MAX_PENDING_REQUESTS in one frame is refused")

    print("share, notifications, location")
    var d = Services()
    var sh = d.share("I scored 1200\nbeat that", title="Ludens", url="https://example.com/g")
    var nt = d.notify("energy", 7200, "Energy is full", "Come back")
    var np = d.notification_permission()
    var lc = d.location_start(precise=True)
    var ls = d.location_stop()
    var dr = d.take()
    c.check(sh == 1 and nt == 2 and np == 3 and lc == 4 and ls == 0, "ids: share, notify, permission, location; stop has none")
    c.check(dr[0].svc == SVC_SHARE and dr[0].text == "Ludens\tI scored 1200\nbeat that\thttps://example.com/g" and dr[0].answer_kind() == KIND_SHARE, "share: title \\t text \\t url")
    c.check(dr[1].svc == SVC_NOTIFY and dr[1].op == NOTIFY_OP_SCHEDULE and dr[1].text == "energy\t7200\tEnergy is full\tCome back" and dr[1].answer_kind() == KIND_NOTIFY, "notify: key \\t delay \\t title \\t body")
    c.check(dr[3].svc == SVC_LOCATION and dr[3].text == "precise" and dr[3].answer_kind() == KIND_LOCATION and dr[4].op == LOCATION_OP_STOP, "location: precise, then stop")
    c.check(d.share("") == REQ_INVALID and d.share("a\tb") == REQ_INVALID, "share: nothing to share, a tab")
    c.check(d.notify("k", 0, "t", "b") == REQ_INVALID and d.notify("k", 31 * 86400, "t", "b") == REQ_INVALID and d.notify("", 10, "t", "b") == REQ_INVALID and d.notify("k", 10, "", "b") == REQ_INVALID, "notify: delay 0, more than 30 days, no key, no title")
    var fix = result_of(packet(KIND_LOCATION, 4, STATUS_OK, text_bytes("25.033\t121.5654\t12.5\t9\t1796700000000")))
    var loc = fix.location()
    c.check(loc.latitude == 25.033 and loc.longitude == 121.5654 and loc.accuracy == 12.5 and loc.altitude == 9.0 and loc.time_ms == 1796700000000, "a location fix parsed")
    c.check(result_of(packet(KIND_LOCATION, 4, STATUS_ERROR, text_bytes("denied"))).location().latitude == 0.0, "an error has no fix")
    var st2 = ServiceStatus()
    st2.set(SVC_LOCATION, AVAIL_GRANTED)
    c.check(st2.location == AVAIL_GRANTED and st2.of(SVC_LOCATION) == AVAIL_GRANTED and st2.of(SVC_SHARE) == AVAIL_UNSUPPORTED, "status of the new services")

    print("answers")
    var g = result_of(packet(KIND_ADS_SHOW, 0x01020304, STATUS_OK, text_bytes("reward\t25\tcoins")))
    c.check(g.kind == KIND_ADS_SHOW and g.id == 0x01020304 and g.status == STATUS_OK and g.service() == SVC_ADS, "kind, id (u32 LE), status, service")
    c.check(g.ad_event() == "reward" and g.reward() == 25, "a reward event of 25")
    g = result_of(packet(KIND_ADS_SHOW, 7, STATUS_OK, text_bytes("closed")))
    c.check(g.ad_event() == "closed" and g.reward() == 0, "closed: no reward")
    var rr = refused_result(reqs[1], -5)
    c.check(rr.kind == KIND_STORE_PURCHASE and rr.id == 2 and rr.status == STATUS_ERROR and rr.text() == "refused -5", "a refusal answers with the request's kind and id")
    c.check(result_kind(SVC_STORE, STORE_OP_SUBSCRIBE) == KIND_STORE_PURCHASE and result_kind(SVC_ADS, ADS_OP_LOAD) == KIND_ADS_LOAD and result_kind(SVC_GAMES, GAMES_OP_SAVE) == KIND_SAVE_WRITE, "result_kind")
    c.check(kind_service(KIND_STORE_FINISH) == SVC_STORE and kind_service(KIND_SAVE_WRITE) == SVC_GAMES and kind_service(21) == 0, "kind_service (a lobby kind is none)")
    var none = ServiceStatus()
    var some = ServiceStatus()
    some.store = AVAIL_GRANTED
    c.check(none.of(SVC_STORE) == AVAIL_UNSUPPORTED and some.of(SVC_STORE) == AVAIL_GRANTED and none != some, "status by service")

    print("a shop loop on the in-memory store")
    var store = MemoryStore()
    store.add("coins_100", "NT$30", 30000000, "TWD", "100 coins", True)
    store.add_subscription("vip", "monthly", "NT$150", 150000000, "TWD", "P1M", "VIP")
    var shop = Services()
    var coins = 0
    var vip = False
    var one = List[String]()
    one.append("coins_100")
    one.append("vip")
    _ = shop.query_products(one)
    var offer = String("")
    for frame in range(6):
        for req in shop.take():
            _ = answer_store(store, req)
        for res in drain_store(store):
            if res.kind == KIND_STORE_PRODUCTS:
                for p in res.products():
                    if p.is_subscription():
                        offer = p.offer_token
                _ = shop.purchase("coins_100")
                _ = shop.subscribe("vip", offer)
            elif res.kind == KIND_STORE_PURCHASE and res.status == STATUS_OK:
                for p in res.purchases():
                    if p.product == "coins_100":
                        coins += 100  # a real game asks its server to check p.token first
                        _ = shop.consume(p.token)
                    elif p.auto_renewing:
                        vip = True
                        _ = shop.acknowledge(p.token)
            elif res.kind == KIND_STORE_FINISH:
                c.check(res.status == STATUS_OK, "frame " + String(frame) + ": finished " + res.text())
    c.check(coins == 100 and vip, "100 coins granted and VIP on")
    _ = shop.owned()
    for req in shop.take():
        _ = answer_store(store, req)
    var own = drain_store(store)
    c.check(len(own) == 1 and len(own[0].purchases()) == 1 and own[0].purchases()[0].product == "vip" and own[0].purchases()[0].acknowledged, "owned: the acknowledged subscription; the coins were consumed")

    print("ads loop on MemoryAds")
    var ads = MemoryAds()
    var reward = 0
    _ = ads.load(1, AD_REWARDED, TEST_UNIT_REWARDED)
    _ = ads.show(2, AD_REWARDED)
    var abuf = List[UInt8](length=256, fill=0)
    var events = String("")
    while True:
        var n = ads.poll(UInt64(Int(abuf.unsafe_ptr())), len(abuf))
        if n <= 0:
            break
        var e = ServiceResult.from_packet(UInt64(Int(abuf.unsafe_ptr())), n)
        reward += e.reward()
        events += e.ad_event() + ","
    c.check(events == ",shown,reward,closed," and reward == 10, "load, then shown, reward, closed: " + events)

    print("game services: " + String(c.passed) + " / " + String(c.passed + c.failed) + " checks")
    if c.failed:
        raise Error("failed")
