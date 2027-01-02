# tier: unit
"""The module's side of mods (game/mod_host.mojo, issue #148): which command lines it takes, ticks and events for the page,
and the save data, with the limits and broken input. `pixi run -e wasm test-mods-native`."""
from game.console import CommandSpec
from game.demo_mode import DemoMode
from game.intent import Intent
from game.mod_host import MAX_MOD_EVENTS, MAX_MOD_LINES, MAX_MOD_STATE, ModEvent, ModHost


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
        print("  [" + ("PASS" if cond else "FAIL") + "]", label)


def refused(mut h: ModHost, specs: List[CommandSpec], line: String) -> String:
    try:
        h.submit(specs, line, 0)
    except e:
        return String(e)
    return String()


def main() raises:
    var c = Check()
    var h = ModHost()
    var specs: List[CommandSpec] = [
        CommandSpec("give", "item n", 2, 2), CommandSpec("spawn", "", 0, 0, cheat=True), CommandSpec.cvar("fov", True, 60.0, 30.0, 90.0),
    ]
    c.ok(refused(h, specs, "give coins 1") == "" and refused(h, specs, "  spawn ") == "" and refused(h, specs, "fov 90") == "", "commands the game offers are taken")
    for bad in [String("god"), "", "give coins", "give a b c", "fov", "fov 91", "fov 30.5", "fov nan", "fov x", "GIVE coins 1"]:
        c.ok(refused(h, specs, bad) != "", "refused: `" + bad + "`: " + refused(h, specs, bad))
    c.ok(refused(h, List[CommandSpec](), "give coins 1") != "", "a game that offers nothing takes nothing")
    var lines = h.take()
    c.ok(len(lines) == 3 and lines[0].text() == "give coins 1" and lines[1].cheat and not lines[0].cheat and len(h.take()) == 0, "the lines come out once, in order, a cheat marked")
    for _ in range(MAX_MOD_LINES):
        h.submit(specs, "spawn", 0)
    c.ok("waiting" in refused(h, specs, "spawn"), "a full queue refuses: " + refused(h, specs, "spawn"))

    h = ModHost()
    h.ran(3, [ModEvent(1, [Int64(5)])])
    c.ok(h.poll() == '{"epoch":0,"tick":0,"due":0,"events":[]}', "a page without mods is asked for nothing: " + h.poll())
    h.active = True
    h.ran(0, [ModEvent(1, [Int64.MIN, Int64.MAX])])
    c.ok('"due":0,"events":[]' in h.poll(), "an event waits for a tick")
    h.ran(2, [ModEvent(7, List[Int64]())])
    c.ok(h.poll() == '{"epoch":0,"tick":0,"due":2,"events":[[1,"-9223372036854775808","9223372036854775807"],[7]]}', "two ticks, both events, every digit")
    h.ran(1, List[ModEvent]())
    c.ok(h.poll() == '{"epoch":0,"tick":2,"due":1,"events":[]}', "the next tick goes on from there, each event once")
    for i in range(MAX_MOD_EVENTS + 5):
        h.ran(0, [ModEvent(i, List[Int64]())])
    c.ok(len(h.events) == MAX_MOD_EVENTS and h.events[MAX_MOD_EVENTS - 1].kind == MAX_MOD_EVENTS - 1, "past the limit the newest events are dropped")
    for hz in [30, 60, 144, 240]:
        var g = ModHost()
        g.active = True
        for _ in range(hz * 10):
            g.ran_for(1.0 / Float64(hz), List[ModEvent]())
        c.ok(abs(g.due - 600) <= 1, "a game without ticks at " + String(hz) + " Hz: " + String(g.due) + " ticks in 10 s")

    h = ModHost()
    c.ok(len(h.save_bytes()) == 0, "a run without mods adds nothing to a save")
    h.active = True
    h.tick = 1234567890123
    h.put([UInt8(1), 2, 255])
    var saved = h.save_bytes()
    var g = ModHost()
    g.load_bytes(saved)
    c.ok(g.tick == 1234567890123 and len(g.state) == 3 and g.state[2] == 255 and g.epoch == 1, "a save gives the tick and the variables back")
    c.ok(len(g.save_bytes()) == len(saved), "a run without mods keeps the variables a save brought")
    g.ran(5, List[ModEvent]())
    g.reset()
    c.ok(g.tick == 0 and g.due == 0 and len(g.state) == 0 and g.epoch == 2, "a reset empties them")
    for n in [1, 8]:
        var cut = List[UInt8]()
        for i in range(n):
            cut.append(saved[i])
        var raised = False
        try:
            g.load_bytes(cut)
        except:
            raised = True
        c.ok(raised and g.tick == 0 and len(g.state) == 0, "save data cut to " + String(n) + " bytes is refused and the mods start over")
    var big = False
    try:
        h.put(List[UInt8](length=MAX_MOD_STATE + 1, fill=0))
    except:
        big = True
    c.ok(big and len(h.state) == 3, "too many variables are refused and the last good ones stay")

    var m = DemoMode()
    var jumps = 0
    var impacts = 0
    for f in range(240):
        m.step(Intent(1.0, 0.3, 0.0, 0.0, f % 45 == 10, False, False, 100.0), 1.0 / 60.0)
        for e in m.mod_events():
            jumps += 1 if e.kind == 1 else 0
            impacts += 1 if e.kind == 2 else 0
    c.ok(jumps == m.jumps and jumps >= 2 and impacts > 0, "the demo game tells of " + String(jumps) + " jumps and " + String(impacts) + " impacts")
    print("mod_host:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("mod_host failed")
