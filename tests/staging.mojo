# tier: integration
"""Staging cues and skipping (ludens-engine #165): game/staging.mojo with tests/data/staging/gate.ldlg.

- The scene parses: 11 cues, two waits; a cue outside a scene, an unknown cue and a scene with no end are refused.
- Played through: cue order, the waits hold the second half until the gate's sequence (2 s) and the wave (90 ticks)
  have ended, sequence events arrive in tick order; two runs give the same events and the same stage hash.
- Skipping the whole scene at every tick from 0 to the end gives the stage hash and flags of the full play.
- Skipping the running cues (a line) then playing on also ends at the same hash.
`pixi run -e wasm test-staging`."""
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from gameplay.flow import Flags
from procedural.sequence import Sequence
from game.staging import (
    CUE_SEQUENCE, CUE_SOUND, CUE_WAIT, PropBinding, SceneRun, Stage, parse_scenes,
)


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def _stage() raises -> Stage:
    var st = Stage()
    var gate = st.add_prop("gate", Vec3(0, 0, 0, 0), Quat(0, 0, 0, 1))
    var cart = st.add_prop("cart", Vec3(-10, 0, 0, 0), Quat(0, 0, 0, 1))
    var open = Sequence(Real(2.0))
    var p = open.add_vec3_track()
    open.key_vec3(p, 0, Vec3(0, 0, 0, 0))
    open.key_vec3(p, 2.0, Vec3(0, 3, 0, 0))
    var r = open.add_quat_track()
    open.key_quat(r, 0, Quat(0, 0, 0, 1))
    open.key_quat(r, 2.0, Quat(0, 0.38268343, 0, 0.92387953))
    open.events.add(1.0, 7)  # halfway: chains rattle
    var b1 = List[PropBinding]()
    b1.append(PropBinding(gate, p, r))
    st.add_sequence("gate_open", open^, b1^)
    var cin = Sequence(Real(1.5))
    var q = cin.add_vec3_track()
    cin.key_vec3(q, 0, Vec3(-10, 0, 0, 0))
    cin.key_vec3(q, 0.7, Vec3(-4, 0, 1, 0))
    cin.key_vec3(q, 1.5, Vec3(0, 0, 2, 0))
    cin.events.add(1.5, 9)
    var b2 = List[PropBinding]()
    b2.append(PropBinding(cart, q, -1))
    st.add_sequence("cart_in", cin^, b2^)
    return st^


def _play(text: String, skip_at: Int, line_skip_at: Int) raises -> Tuple[UInt64, Int, Int, List[Int]]:
    """Hash, the gate flag, the ticks played and the event list (cue * 1000 + event)."""
    var st = _stage()
    var flags = Flags()
    var scenes = parse_scenes(text)
    var run = SceneRun(scenes[0].copy(), st)
    var t = 0
    var ev = List[Int]()
    while not run.done():
        if t == skip_at:
            run.skip(st, flags)
            break
        if t == line_skip_at:
            run.skip_running(st, flags)
        run.tick(st, flags)
        for e in run.take_events():
            ev.append(e.cue * 1000 + e.event)
        t += 1
        if t > 10000:
            raise Error("scene does not end")
    var f = flags.find("gate_open")
    return (st.hash(), flags.get(f) if f >= 0 else -1, t, ev^)


def main() raises:
    var c = Check()
    var text = open("tests/data/staging/gate.ldlg", "r").read()
    var scenes = parse_scenes(text)
    var waits = 0
    for cue in scenes[0].cues:
        if cue.kind == CUE_WAIT:
            waits += 1
    c.ok(len(scenes) == 1 and len(scenes[0].cues) == 11 and waits == 2, "one scene, 11 cues, 2 waits")
    var full = _play(text, -1, -1)
    var again = _play(text, -1, -1)
    print("staging: full play", full[2], "ticks, hash", full[0], ", gate_open", full[1], ", events", len(full[3]))
    c.ok(full[0] == again[0] and full[3] == again[3], "two plays: same hash, same events")
    c.ok(full[1] == 1, "the flag set at the end")
    # events: creak (cue 2) at tick 0, chains (cue 3, 7) at 1 s, cart arrives (cue 7, 9), fanfare (cue 10)
    c.ok(len(full[3]) == 4 and full[3][0] == 2000 and full[3][1] == 3007 and full[3][2] == 7009 and full[3][3] == 10000,
         "events in cue and tick order")
    c.ok(full[2] == 120 + 90 + 1, "the waits: 120 ticks of the gate sequence (longer than the 90-tick wave), 90 of the cart (longer than the 30-tick bow), 1 for the last cues, got " + String(full[2]))
    var all_same = True
    var first_bad = -1
    for k in range(0, full[2] + 1):
        var s = _play(text, k, -1)
        if s[0] != full[0] or s[1] != full[1]:
            all_same = False
            if first_bad < 0:
                first_bad = k
    c.ok(all_same, "a skip at any tick 0 .. " + String(full[2]) + " ends at the full play's hash (first bad " + String(first_bad) + ")")
    var line = _play(text, -1, 40)
    c.ok(line[0] == full[0] and line[1] == 1 and line[2] < full[2], "skipping the running cues at tick 40 then playing on: same hash, " + String(line[2]) + " ticks")
    var errs = 0
    for bad in ["#@ shot x\n", "#@ scene a\n#@ fly x\n#@ end\n", "#@ scene a\n#@ shot x\n", "#@ scene a\n#@ anim g w zero\n#@ end\n"]:
        try:
            _ = parse_scenes(bad)
        except:
            errs += 1
    c.ok(errs == 4, "four malformed scripts refused, got " + String(errs))
    var st = _stage()
    var missing = False
    try:
        _ = SceneRun(parse_scenes("#@ scene a\n#@ sequence nope\n#@ end\n")[0].copy(), st)
    except:
        missing = True
    c.ok(missing, "a sequence that is not registered is refused")
    print("staging: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("staging: " + String(c.failed) + " checks failed")
