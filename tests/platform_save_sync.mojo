"""Local and cloud copies of one slot (platform/save_sync.mojo, issue #204): same payload, one side missing or corrupt,
neither valid, and a conflict of two valid copies with different generations, which hands both to the game.
`pixi run -e wasm test-transport`."""
from platform.save_store import FILE_VALID, encode_save
from platform.save_sync import (
    SYNC_CLOUD_ONLY, SYNC_CONFLICT, SYNC_LOCAL_ONLY, SYNC_NONE, SYNC_SAME, compare_saves,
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


def bytes_of(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in s.as_bytes():
        out.append(b)
    return out^


def main() raises:
    var t = Check()
    var a = encode_save(3, 7, bytes_of("level 4, 120 coins"))
    var a_other_gen = encode_save(3, 2, bytes_of("level 4, 120 coins"))
    var b = encode_save(3, 9, bytes_of("level 6, 15 coins"))
    var empty = List[UInt8]()

    var same = compare_saves(a, a_other_gen)
    t.check(same.status == SYNC_SAME, "same payload and version, generations 7 and 2: SYNC_SAME")

    var local_only = compare_saves(a, empty)
    t.check(local_only.status == SYNC_LOCAL_ONLY and local_only.local.generation == 7, "no cloud copy: SYNC_LOCAL_ONLY")
    var cut = b.copy()
    cut[len(cut) - 1] ^= 0xFF
    var cloud_only = compare_saves(cut, b)
    t.check(cloud_only.status == SYNC_CLOUD_ONLY and cloud_only.local.state != FILE_VALID, "a corrupt local copy: SYNC_CLOUD_ONLY, the local state says why (" + cloud_only.local.reason + ")")
    t.check(compare_saves(empty, empty).status == SYNC_NONE, "neither: SYNC_NONE")

    var c = compare_saves(a, b)
    t.check(c.status == SYNC_CONFLICT, "two valid copies with different payloads: SYNC_CONFLICT")
    t.check(c.local.generation == 7 and c.cloud.generation == 9 and c.newer == 1, "both generations come with it (7 local, 9 cloud); newer = 1 (cloud)")
    t.check(String(unsafe_from_utf8=Span(c.local.payload)) == "level 4, 120 coins" and String(unsafe_from_utf8=Span(c.cloud.payload)) == "level 6, 15 coins", "both payloads come with it: nothing is merged or dropped")
    var tie = compare_saves(encode_save(3, 6, bytes_of("A")), encode_save(3, 6, bytes_of("B")))
    t.check(tie.status == SYNC_CONFLICT and tie.newer == -1, "two devices both at generation 6 with different games: a conflict with no newer side")
    var vers = compare_saves(encode_save(3, 4, bytes_of("x")), encode_save(4, 4, bytes_of("x")))
    t.check(vers.status == SYNC_CONFLICT, "the same bytes under versions 3 and 4 are a conflict (the game migrates)")
    print("platform_save_sync:", t.passed, "passed,", t.failed, "failed")
    if t.failed > 0:
        raise Error("platform_save_sync failed")
