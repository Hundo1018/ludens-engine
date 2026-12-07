"""The store and ads imports (docs/store-ads.md) and the seams over them: OsStore (platform/store.mojo) and OsAds
(platform/ads.mojo).

    os_svc_available(svc) -> availability       AVAIL_UNSUPPORTED where the host has no such service (the web)
    os_svc_request(svc, op, id, ptr, len) -> 0  the request text (below) is copied; the result arrives through os_poll
                                                as a KIND_STORE_* / KIND_ADS_* packet; -5 unsupported, -3 invalid

    SVC_STORE  op 1 query     product ids, one per line
               op 2 purchase  the product id
               op 3 finish    `consume \t token` or `ack \t token`
               op 4 owned     empty
    SVC_ADS    op 1 consent   empty
               op 2 load      `format \t unit`
               op 3 show      `format`
               op 4 banner    `unit \t top (0 or 1)`
               op 5 hide      empty (no result)

The checks the in-memory seams make (product ids, units, formats) are made here before anything reaches the host, so
the host only forwards. The Android shell answers with Google Play Billing and AdMob (shell/native/w2c_android_os.c,
Billing.java, AdsHost.java)."""
from std.ffi import external_call
from std.memory import alloc
from os_router import OsRouter
from platform.ads import AD_INTERSTITIAL, AD_REWARDED, Ads, unit_ok
from platform.packets import (
    KIND_ADS_CONSENT,
    KIND_ADS_LOAD,
    KIND_ADS_SHOW,
    KIND_STORE_FINISH,
    KIND_STORE_OWNED,
    KIND_STORE_PRODUCTS,
    KIND_STORE_PURCHASE,
    REQ_INVALID,
)
from platform.store import MAX_PRODUCTS, Store, product_id_ok, text_ok

comptime SVC_STORE = 1
comptime SVC_ADS = 2

comptime STORE_OP_QUERY = 1
comptime STORE_OP_PURCHASE = 2
comptime STORE_OP_FINISH = 3
comptime STORE_OP_OWNED = 4
comptime ADS_OP_CONSENT = 1
comptime ADS_OP_LOAD = 2
comptime ADS_OP_SHOW = 3
comptime ADS_OP_BANNER = 4
comptime ADS_OP_HIDE = 5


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
