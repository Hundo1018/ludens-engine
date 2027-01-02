"""A module with the input profile, the save seam, the clipboard and the packed files a game asks for all reading results through one `OsRouter`, so a test can have
their requests in flight together (tests/test_os_router.mjs)."""
from std.memory import Layout, alloc
from game.action_map import ActionMap, InputDevice, Slot
from game.asset_files import AssetRequest
from game.demo_actions import DEMO_ACTIONS_TEXT
from game_assets import GameAssetHost, PartAsk
from os import os_clipboard_read_request
from os_cloud_save import OsCloudSave
from os_router import OsRouter
from profile import ProfileStore


struct Bundle(Movable):
    var router: OsRouter
    var profile: ProfileStore
    var saves: OsCloudSave
    var assets: GameAssetHost
    var actions: ActionMap

    def __init__(out self) raises:
        self.router = OsRouter()
        self.profile = ProfileStore(self.router)
        self.saves = OsCloudSave(self.router)
        self.assets = GameAssetHost(self.router)
        self.actions = ActionMap.parse(DEMO_ACTIONS_TEXT)


def _str(ptr: UInt64, n: Int) -> String:
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    var out = String()
    for i in range(n):
        out += chr(Int(p.unsafe_offset(i)[]))
    return out^


def _b(h: UInt64) -> Pointer[Bundle, MutAnyOrigin]:
    return Pointer[Bundle, MutAnyOrigin](unsafe_from_address=Int(h))


@export
def p_new() abi("C") -> UInt64:
    var p = alloc(Layout[Bundle](length=1)).unsafe_leak()
    try:
        p.unsafe_write(Bundle())
    except:
        return 0
    return UInt64(Int(p))


@export
def p_request_profile(h: UInt64) abi("C") -> Int32:
    return _b(h)[].profile.request()


@export
def p_request_save(h: UInt64, id: Int32, sp: UInt64, sl: UInt64) abi("C") -> Int32:
    return Int32(_b(h)[].saves.read_request(Int(id), _str(sp, Int(sl))))


@export
def p_request_clipboard() abi("C") -> Int32:
    return os_clipboard_read_request()


@export
def p_poll_save(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_b(h)[].saves.poll(buf, Int(cap)))


@export
def p_poll_profile(h: UInt64) abi("C") -> Int32:
    """1 once the profile result has been applied."""
    _b(h)[].profile.poll(_b(h)[].actions)
    return 1 if _b(h)[].profile.loaded else 0


@export
def p_poll_clipboard(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    return Int32(_b(h)[].router.take_clipboard(buf, Int(cap)))


@export
def p_jump_key_is_j(h: UInt64) abi("C") -> Int32:
    return 1 if _b(h)[].actions.prompt_source("jump", Slot.main, InputDevice.key) == "input.key.key_j" else 0


@export
def p_foreign(h: UInt64) abi("C") -> Int32:
    return Int32(_b(h)[].router.foreign())


@export
def p_asset_ask(h: UInt64, first: Int32, n: Int32) abi("C"):
    """Ask for the files `a<k>.bin`, k from `first`, `n` of them; the game's id of each is k."""
    var reqs = List[AssetRequest]()
    for k in range(Int(first), Int(first) + Int(n)):
        reqs.append(AssetRequest(k, "a" + String(k) + ".bin"))
    _b(h)[].assets.send_all(reqs^)


@export
def p_asset_forget(h: UInt64) abi("C"):
    _b(h)[].assets.forget()


@export
def p_asset_parts(h: UInt64, first: Int32, n: Int32, buf: UInt64) abi("C") -> Int32:
    """One frame of the music's reads (#142): asks for bytes [10 k, 10 k + 10) of `a<k>.bin`, k from `first`, `n` of them, and
    writes [k, ok, bytes, sum of the bytes] as i32 per part that arrived; returns how many did."""
    var parts = List[PartAsk]()
    for k in range(Int(first), Int(first) + Int(n)):
        parts.append(PartAsk(k, 2 * k, "a" + String(k) + ".bin", 10 * k, 10))
    var out = Pointer[Int32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(buf))
    var at = 0
    try:
        var came = _b(h)[].assets.pump(parts)
        for i in range(len(came)):
            var sum = Int32(0)
            for b in came[i].bytes:
                sum += Int32(b)
            out.unsafe_offset(at)[] = Int32(came[i].stream if came[i].index == 2 * came[i].stream else -1)
            out.unsafe_offset(at + 1)[] = 1 if came[i].ok else 0
            out.unsafe_offset(at + 2)[] = Int32(len(came[i].bytes))
            out.unsafe_offset(at + 3)[] = sum
            at += 4
    except:
        return -1
    return Int32(at // 4)


@export
def p_asset_collect(h: UInt64, buf: UInt64) abi("C") -> Int32:
    """One frame: writes [id, status, bytes, sum of the bytes] as i32 per result and returns how many there were."""
    var out = Pointer[Int32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(buf))
    var n = 0
    try:
        _ = _b(h)[].assets.pump(List[PartAsk]())
        for r in _b(h)[].assets.collect():
            var sum = Int32(0)
            for b in r.bytes:
                sum += Int32(b)
            out.unsafe_offset(4 * n)[] = Int32(r.id)
            out.unsafe_offset(4 * n + 1)[] = Int32(r.status)
            out.unsafe_offset(4 * n + 2)[] = Int32(len(r.bytes))
            out.unsafe_offset(4 * n + 3)[] = sum
            n += 1
    except:
        return -1
    return Int32(n)
