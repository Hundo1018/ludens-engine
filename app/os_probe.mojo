"""A module that only calls the os_* imports, so a test can drive them from JS (tests/test_os.mjs)."""
from std.ffi import external_call
from std.memory import Layout, alloc
from std.os import abort
from os_crash import os_crash_arm
from os_router import OsRouter
from os_service import OsAchievements, OsAds, OsIdentity, OsReview, OsSavedGames, OsStore
from os_cloud_save import OsCloudSave
from platform.ads import AdFormat
from platform.packets import REQ_INVALID
from os import os_clipboard_read_request, os_clipboard_write, os_file_read_request, os_file_write, os_poll


@export
def p_clip_write(ptr: UInt64, length: UInt64) abi("C") -> Int32:
    return os_clipboard_write(ptr, length)


@export
def p_clip_request() abi("C") -> Int32:
    return os_clipboard_read_request()


@export
def p_file_write(pp: UInt64, pl: UInt64, dp: UInt64, dl: UInt64) abi("C") -> Int32:
    return os_file_write(pp, pl, dp, dl)


@export
def p_file_request(id: Int32, pp: UInt64, pl: UInt64) abi("C") -> Int32:
    return os_file_read_request(id, pp, pl)


@export
def p_poll(buf: UInt64, cap: UInt64) abi("C") -> Int64:
    return os_poll(buf, cap)


def _str(ptr: UInt64, n: Int) -> String:
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    var out = String()
    for i in range(n):
        out += chr(Int(p.unsafe_offset(i)[]))
    return out^


@export
def p_cs_new() abi("C") -> UInt64:
    """An OsCloudSave kept alive on the heap between calls; the address is the handle the next calls take."""
    var p = alloc(Layout[OsCloudSave](length=1)).unsafe_leak()
    p.unsafe_write(OsCloudSave())
    return UInt64(Int(p))


@export
def p_cs_write(h: UInt64, id: Int32, sp: UInt64, sl: UInt64, dp: UInt64, dl: UInt64) abi("C") -> Int32:
    var p = Pointer[OsCloudSave, MutAnyOrigin](unsafe_from_address=Int(h))
    return Int32(p[].write_request(Int(id), _str(sp, Int(sl)), dp, Int(dl)))


@export
def p_cs_read(h: UInt64, id: Int32, sp: UInt64, sl: UInt64) abi("C") -> Int32:
    var p = Pointer[OsCloudSave, MutAnyOrigin](unsafe_from_address=Int(h))
    return Int32(p[].read_request(Int(id), _str(sp, Int(sl))))


@export
def p_cs_poll(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    var p = Pointer[OsCloudSave, MutAnyOrigin](unsafe_from_address=Int(h))
    return Int32(p[].poll(buf, Int(cap)))


@export
def p_crash_arm(ptr: UInt64, length: UInt64) abi("C") -> Int32:
    return os_crash_arm(ptr, length)


@export
def p_trap(x: Int32) abi("C") -> Int32:
    """A wasm trap when `x` is not 0, so a native host can test its crash capture (scripts/android_apk.py)."""
    if x != 0:
        abort("p_trap")
    return x


struct _Services(Movable):
    """The service seams over one router, for the native os probe (shell/native/w2c_os_probe.c, phases 3 to 5)."""

    var router: OsRouter
    var store: OsStore
    var ads: OsAds
    var identity: OsIdentity
    var achievements: OsAchievements
    var saves: OsSavedGames
    var review: OsReview
    var fake_review: OsReview

    def __init__(out self):
        var r = OsRouter(1024 * 1024)
        self.router = r
        self.store = OsStore(r)
        self.ads = OsAds(r)
        self.identity = OsIdentity(r)
        self.achievements = OsAchievements(r)
        self.saves = OsSavedGames(r)
        self.review = OsReview(r)
        self.fake_review = OsReview(r, fake=True)


def _sv(h: UInt64) -> Pointer[_Services, MutAnyOrigin]:
    return Pointer[_Services, MutAnyOrigin](unsafe_from_address=Int(h))


@export
def p_sv_new() abi("C") -> UInt64:
    var p = alloc(Layout[_Services](length=1)).unsafe_leak()
    p.unsafe_write(_Services())
    return UInt64(Int(p))


@export
def p_st_avail(h: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].store.availability().code())


@export
def p_st_query(h: UInt64, id: Int32, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    """Product ids, one per line."""
    var ids = List[String]()
    for s in _str(ptr, Int(length)).split("\n"):
        ids.append(String(s))
    return Int32(_sv(h)[].store.query(Int(id), ids))


@export
def p_st_purchase(h: UInt64, id: Int32, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].store.purchase(Int(id), _str(ptr, Int(length))))


@export
def p_st_owned(h: UInt64, id: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].store.owned(Int(id)))


@export
def p_st_poll(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].store.poll(buf, Int(cap)))


@export
def p_ad_avail(h: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].ads.availability().code())


@export
def p_ad_consent(h: UInt64, id: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].ads.consent(Int(id)))


@export
def p_ad_load(h: UInt64, id: Int32, format: Int32, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    guard case .some(f) = AdFormat.from_code(Int(format)) else:
        return Int32(REQ_INVALID)
    return Int32(_sv(h)[].ads.load(Int(id), f, _str(ptr, Int(length))))


@export
def p_ad_show(h: UInt64, id: Int32, format: Int32) abi("C") -> Int32:
    guard case .some(f) = AdFormat.from_code(Int(format)) else:
        return Int32(REQ_INVALID)
    return Int32(_sv(h)[].ads.show(Int(id), f))


@export
def p_ad_poll(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].ads.poll(buf, Int(cap)))


@export
def p_gm_avail(h: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].identity.availability().code())


@export
def p_gm_sign_in(h: UInt64, id: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].identity.sign_in(Int(id)))


@export
def p_gm_sign_in_poll(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].identity.poll(buf, Int(cap)))


@export
def p_gm_unlock(h: UInt64, id: Int32, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].achievements.unlock(Int(id), _str(ptr, Int(length))))


@export
def p_gm_stat(h: UInt64, id: Int32, ptr: UInt64, length: UInt64, value: Int64) abi("C") -> Int32:
    return Int32(_sv(h)[].achievements.set_stat(Int(id), _str(ptr, Int(length)), value))


@export
def p_gm_ach_poll(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].achievements.poll(buf, Int(cap)))


@export
def p_gm_save(h: UInt64, id: Int32, sp: UInt64, sl: UInt64, dp: UInt64, dl: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].saves.write_request(Int(id), _str(sp, Int(sl)), dp, Int(dl)))


@export
def p_gm_load(h: UInt64, id: Int32, sp: UInt64, sl: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].saves.read_request(Int(id), _str(sp, Int(sl))))


@export
def p_gm_save_poll(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].saves.poll(buf, Int(cap)))


@export
def p_rv_avail(h: UInt64) abi("C") -> Int32:
    return Int32(_sv(h)[].review.availability().code())


@export
def p_rv_request(h: UInt64, id: Int32, fake: Int32) abi("C") -> Int32:
    if fake != 0:
        return Int32(_sv(h)[].fake_review.request(Int(id)))
    return Int32(_sv(h)[].review.request(Int(id)))


@export
def p_rv_poll(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_sv(h)[].review.poll(buf, Int(cap)))


@export
def p_svc_avail(svc: Int32) abi("C") -> Int32:
    """The import with any number, also one no `Service` has (phase 5: share, notifications, location)."""
    return external_call["os_svc_available", Int32](svc)


@export
def p_svc_request(svc: Int32, op: Int32, id: Int32, ptr: UInt64, length: UInt64) abi("C") -> Int32:
    return external_call["os_svc_request", Int32](svc, op, id, ptr, length)


@export
def p_svc_poll(h: UInt64, kind: Int32, buf: UInt64, cap: Int32) abi("C") -> Int32:
    """The next result packet of `kind` (KIND_SHARE, KIND_NOTIFY, KIND_LOCATION, ...)."""
    return Int32(_sv(h)[].router.take_service(Int(kind), buf, Int(cap)))
