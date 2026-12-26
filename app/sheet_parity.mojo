"""Native / wasm64 parity probe for event sheets (ludens-engine #24): one sheet with a state machine, one world, 300 ticks,
hashed.

`main` prints the hashes for the native build; `sheet_parity_run` is exported for wasm64."""
from embed.world import EmbedWorld
from game.eventsheet import Sheet
from geometry.vec import Vec3

comptime SHEET = """
event 1
  when tick_mod 20
  do impulse CRATE 0 2 0
  do add kicks 1
event 2 parent 1
  when var kicks >= 3
  do velocity BALL 0.5 0 0
event 3 once
  when below CRATE -1.5
  do add fell 1
  do emit gone
event 4
  when on gone
  do remove CRATE
event 5
  when in mood angry
  do add rage 1
machine mood
state calm
state angry
state done
go calm angry when var kicks >= 2
go angry done when var rage >= 40
"""


def run(res: Pointer[UInt64, MutAnyOrigin]) raises:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -10.0, 0.0, 0.0), Vec3(20.0, 0.5, 20.0, 0.0), 0.0, True)
    var ball = w.add_sphere(Vec3(0.0, 2.0, 0.0, 0.0), 0.3, 1.0, False)
    var crate = w.add_box(Vec3(3.0, 5.0, 0.0, 0.0), Vec3(0.4, 0.4, 0.4, 0.0), 1.0, False)
    var text = String(SHEET).replace("BALL", String(ball)).replace("CRATE", String(crate))
    var sheet = Sheet.parse(text)
    var go_line = 0  # breakpoints (step 12c): where `Sheet.hit` says a `go` line and an `event` header ran
    var ev_line = 0
    var ln = 0
    for l in text.split("\n"):
        ln += 1
        if l.startswith("go angry done"):
            go_line = ln
        elif l.startswith("event 3"):
            ev_line = ln
    var go_tick = -1
    var ev_tick = -1
    for t in range(300):
        sheet.step(w)
        if go_tick < 0 and sheet.hit(go_line):
            go_tick = t
        if ev_tick < 0 and sheet.hit(ev_line):
            ev_tick = t
        for _ in range(w.ticks_due(1.0 / 60.0)):
            w.physics_tick()
    res.unsafe_offset(0)[] = w.hash()
    res.unsafe_offset(1)[] = UInt64(sheet.get("kicks"))
    res.unsafe_offset(2)[] = UInt64(sheet.get("fell"))
    res.unsafe_offset(3)[] = UInt64(sheet.cut)
    var m = sheet.machine("mood").value()
    res.unsafe_offset(4)[] = UInt64(sheet.machines[m].current)
    res.unsafe_offset(5)[] = UInt64(sheet.machines[m].changed_tick)
    res.unsafe_offset(6)[] = UInt64(go_tick + 1)  # 0 = never
    res.unsafe_offset(7)[] = UInt64(ev_tick + 1)


@export
def sheet_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    try:
        run(Pointer[UInt64, MutAnyOrigin](unsafe_from_address=Int(out_ptr)))
        return 0
    except e:
        print("sheet_parity_run:", e)
        return -1


def main() raises:
    var buf = List[UInt64](length=8, fill=0)
    run(Pointer[UInt64, MutAnyOrigin](unsafe_from_address=Int(buf.unsafe_ptr())))
    print("hash", buf[0], "kicks", buf[1], "fell", buf[2], "cut", buf[3], "state", buf[4], "since", buf[5], "go_hit", buf[6], "event_hit", buf[7])
