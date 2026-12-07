"""The Store and Ads seams (docs/store-ads.md) through MemoryStore and MemoryAds: each result read back as a packet, the
purchase states, consume versus acknowledge, the refusals, the order of an ad's show events, and MemoryReview.

Standard library only: `pixi run -e wasm test-transport` builds and runs it with the other platform tests."""
from platform.ads import AD_BANNER, AD_INTERSTITIAL, AD_REWARDED, CONSENT_NOT_REQUIRED, MemoryAds, TEST_UNIT_INTERSTITIAL, TEST_UNIT_REWARDED
from platform.packets import (
    KIND_ADS_CONSENT,
    KIND_ADS_LOAD,
    KIND_ADS_SHOW,
    KIND_REVIEW,
    KIND_STORE_FINISH,
    KIND_STORE_OWNED,
    KIND_STORE_PRODUCTS,
    KIND_STORE_PURCHASE,
    PACKET_HEADER,
    REQ_INVALID,
    REQ_QUEUED,
    STATUS_ERROR,
    STATUS_OK,
)
from platform.review import MemoryReview
from platform.store import (
    MemoryStore,
    PURCHASE_PENDING,
    PURCHASE_PURCHASED,
    STATUS_CANCELLED,
    STATUS_OWNED,
    STATUS_PENDING,
    parse_products,
    parse_purchases,
    product_id_ok,
)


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


struct Got(Copyable, Movable):
    var n: Int
    var kind: Int
    var id: Int
    var status: Int
    var payload: List[UInt8]

    def __init__(out self, n: Int, buf: List[UInt8]):
        self.n = n
        self.kind = -1
        self.id = -1
        self.status = -1
        self.payload = List[UInt8]()
        if n >= PACKET_HEADER:
            self.kind = Int(buf[0])
            self.id = Int(buf[1]) | (Int(buf[2]) << 8) | (Int(buf[3]) << 16) | (Int(buf[4]) << 24)
            self.status = Int(buf[5])
            for i in range(PACKET_HEADER, n):
                self.payload.append(buf[i])

    def text(self) -> String:
        var s = String("")
        for b in self.payload:
            s += chr(Int(b))
        return s

    def is_(self, kind: Int, id: Int, status: Int) -> Bool:
        return self.kind == kind and self.id == id and self.status == status


def take(mut buf: List[UInt8], n: Int) -> Got:
    return Got(n, buf)


def next_store(mut s: MemoryStore, mut buf: List[UInt8]) -> Got:
    return take(buf, s.poll(UInt64(Int(buf.unsafe_ptr())), len(buf)))


def next_ads(mut a: MemoryAds, mut buf: List[UInt8]) -> Got:
    return take(buf, a.poll(UInt64(Int(buf.unsafe_ptr())), len(buf)))


def main() raises:
    var c = Check()
    var buf = List[UInt8](length=4096, fill=0)

    print("product ids")
    c.check(product_id_ok("coins_100") and product_id_ok("pack.2") and product_id_ok("9lives"), "a-z, 0-9, _ and . are product ids")
    c.check(not product_id_ok("") and not product_id_ok("Coins") and not product_id_ok("_x") and not product_id_ok("a b"), "empty, capitals, a leading _ and spaces are not")

    var s = MemoryStore()
    s.add("coins_100", "NT$30.00", 30000000, "TWD", "100 coins", True)
    s.add("no_ads", "NT$90.00", 90000000, "TWD", "No ads", False)

    print("query")
    var ids = List[String]()
    ids.append("coins_100")
    ids.append("no_ads")
    ids.append("unknown_item")
    c.check(s.query(1, ids) == REQ_QUEUED, "query queued")
    var g = next_store(s, buf)
    c.check(g.is_(KIND_STORE_PRODUCTS, 1, STATUS_OK), "KIND_STORE_PRODUCTS, id 1, ok")
    var ps = parse_products(g.text())
    c.check(len(ps) == 2, "two known products, the unknown one left out: " + String(len(ps)))
    c.check(len(ps) == 2 and ps[0].product == "coins_100" and ps[0].price_micros == 30000000 and ps[0].currency == "TWD" and ps[1].title == "No ads", "fields parsed back")
    c.check(s.query(2, List[String]()) == REQ_INVALID, "an empty query is refused")
    var bad = List[String]()
    bad.append("Bad Id")
    c.check(s.query(3, bad) == REQ_INVALID, "a bad product id is refused")
    c.check(s.poll(UInt64(Int(buf.unsafe_ptr())), len(buf)) == 0, "refusals queue nothing")

    print("purchase, consume, buy again")
    _ = s.purchase(4, "coins_100")
    g = next_store(s, buf)
    var bought = parse_purchases(g.text())
    c.check(g.is_(KIND_STORE_PURCHASE, 4, STATUS_OK) and len(bought) == 1, "purchase ok with one purchase line")
    c.check(len(bought) == 1 and bought[0].state == PURCHASE_PURCHASED and not bought[0].acknowledged and bought[0].token.byte_length() > 0, "purchased, not acknowledged, a token")
    _ = s.purchase(5, "coins_100")
    g = next_store(s, buf)
    c.check(g.is_(KIND_STORE_PURCHASE, 5, STATUS_OWNED), "bought again before consuming: STATUS_OWNED")
    _ = s.finish(6, bought[0].token, True)
    g = next_store(s, buf)
    c.check(g.is_(KIND_STORE_FINISH, 6, STATUS_OK), "consume ok")
    _ = s.purchase(7, "coins_100")
    g = next_store(s, buf)
    c.check(g.is_(KIND_STORE_PURCHASE, 7, STATUS_OK), "after consuming it can be bought again")
    var second = parse_purchases(g.text())
    c.check(len(second) == 1 and second[0].token != bought[0].token, "with a new token")

    print("non-consumable: acknowledge, owned, consume refused")
    _ = s.purchase(8, "no_ads")
    var na = parse_purchases(next_store(s, buf).text())
    _ = s.finish(9, na[0].token, True)
    g = next_store(s, buf)
    c.check(g.is_(KIND_STORE_FINISH, 9, STATUS_ERROR), "consuming a non-consumable is an error")
    _ = s.finish(10, na[0].token, False)
    c.check(next_store(s, buf).is_(KIND_STORE_FINISH, 10, STATUS_OK), "acknowledge ok")
    _ = s.owned(11)
    g = next_store(s, buf)
    var own = parse_purchases(g.text())
    c.check(g.is_(KIND_STORE_OWNED, 11, STATUS_OK) and len(own) == 2, "owned lists the unconsumed coins and no_ads: " + String(len(own)))
    c.check(len(own) == 2 and own[1].product == "no_ads" and own[1].acknowledged, "no_ads acknowledged")
    _ = s.finish(12, "mem-999", False)
    c.check(next_store(s, buf).is_(KIND_STORE_FINISH, 12, STATUS_ERROR), "finishing an unknown token is an error")
    c.check(s.finish(13, "", False) == REQ_INVALID and s.finish(13, "a\tb", False) == REQ_INVALID, "an empty token or one with a tab is refused")

    print("cancelled, error, pending then paid")
    var t = MemoryStore()
    t.add("gem", "$0.99", 990000, "USD", "Gem", True)
    t.answer_next(STATUS_CANCELLED)
    _ = t.purchase(20, "gem")
    g = next_store(t, buf)
    c.check(g.is_(KIND_STORE_PURCHASE, 20, STATUS_CANCELLED) and g.text() == "USER_CANCELED", "cancelled with the reason")
    _ = t.purchase(21, "sword")
    c.check(next_store(t, buf).is_(KIND_STORE_PURCHASE, 21, STATUS_ERROR), "an unknown product is an error")
    t.answer_next(STATUS_PENDING)
    _ = t.purchase(22, "gem")
    g = next_store(t, buf)
    var pend = parse_purchases(g.text())
    c.check(g.is_(KIND_STORE_PURCHASE, 22, STATUS_PENDING) and len(pend) == 1 and pend[0].state == PURCHASE_PENDING, "pending")
    _ = t.finish(23, pend[0].token, True)
    c.check(next_store(t, buf).is_(KIND_STORE_FINISH, 23, STATUS_ERROR), "a pending purchase cannot be finished")
    c.check(t.complete_pending() == 1, "one pending purchase paid")
    g = next_store(t, buf)
    var paid = parse_purchases(g.text())
    c.check(g.is_(KIND_STORE_PURCHASE, 0, STATUS_OK) and len(paid) == 1 and paid[0].state == PURCHASE_PURCHASED, "it arrives as an id 0 purchase, purchased")

    print("ads")
    var a = MemoryAds()
    _ = a.consent(30)
    g = next_ads(a, buf)
    c.check(g.is_(KIND_ADS_CONSENT, 30, STATUS_OK) and g.text() == "1\t" + String(CONSENT_NOT_REQUIRED), "consent: may request, not required")
    _ = a.show(31, AD_INTERSTITIAL)
    g = next_ads(a, buf)
    c.check(g.is_(KIND_ADS_SHOW, 31, STATUS_ERROR) and g.text() == "not loaded", "show before load: not loaded")
    _ = a.load(32, AD_INTERSTITIAL, TEST_UNIT_INTERSTITIAL)
    c.check(next_ads(a, buf).is_(KIND_ADS_LOAD, 32, STATUS_OK), "interstitial loaded")
    _ = a.show(33, AD_INTERSTITIAL)
    var e1 = next_ads(a, buf).text()
    var e2 = next_ads(a, buf).text()
    c.check(e1 == "shown" and e2 == "closed", "interstitial: shown, closed (" + e1 + ", " + e2 + ")")
    _ = a.show(34, AD_INTERSTITIAL)
    c.check(next_ads(a, buf).is_(KIND_ADS_SHOW, 34, STATUS_ERROR), "used up after one show")
    _ = a.load(35, AD_REWARDED, TEST_UNIT_REWARDED)
    _ = next_ads(a, buf)
    _ = a.show(36, AD_REWARDED)
    var r1 = next_ads(a, buf).text()
    var r2 = next_ads(a, buf)
    var r3 = next_ads(a, buf).text()
    c.check(r1 == "shown" and r2.is_(KIND_ADS_SHOW, 36, STATUS_OK) and r2.text() == "reward\t10\tcoins" and r3 == "closed", "rewarded: shown, reward 10 coins, closed")
    a.fail_next()
    _ = a.load(37, AD_REWARDED, TEST_UNIT_REWARDED)
    c.check(next_ads(a, buf).is_(KIND_ADS_LOAD, 37, STATUS_ERROR), "a failed load is an error")
    c.check(a.load(38, AD_BANNER, TEST_UNIT_INTERSTITIAL) == REQ_INVALID and a.load(38, AD_REWARDED, "") == REQ_INVALID, "load refuses the banner format and an empty unit")
    c.check(a.banner(39, TEST_UNIT_INTERSTITIAL, False) == REQ_QUEUED and a.banner_shown, "banner shown")
    a.hide_banner()
    c.check(not a.banner_shown, "banner hidden")

    var rv = MemoryReview()
    c.check(rv.request(40) == REQ_QUEUED and rv.requests == 1, "review: queued and counted")
    var rg = take(buf, rv.poll(UInt64(Int(buf.unsafe_ptr())), len(buf)))
    c.check(rg.is_(KIND_REVIEW, 40, STATUS_OK) and rg.text() == "done", "review: KIND_REVIEW, STATUS_OK, `done`")
    c.check(rv.poll(UInt64(Int(buf.unsafe_ptr())), len(buf)) == 0, "review: one answer per request")

    print("store/ads: " + String(c.passed) + " / " + String(c.passed + c.failed) + " checks")
    if c.failed:
        raise Error("failed")
