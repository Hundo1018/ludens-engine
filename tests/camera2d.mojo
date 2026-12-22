"""2D camera follow (#211, game/camera2d.mojo): dead zone, look-ahead, room bounds, smoothing, pixel snapping,
screen_to_world. Native: `pixi run -e wasm test-2d`; the same bits on wasm64: `pixi run -e wasm sprites-same`."""
from std.math import exp

from game.camera2d import Camera2D, RoomChange, Spring1, exp_neg, in_grid
from game.camera_shake import CameraShake
from game.sprites import PixelGrid


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def bits(x: Float64) -> UInt64:
    return UInt64(x.to_bits())


def run_hash(ticks: Int) -> UInt64:
    """A scripted walk through two rooms with every option on: the hash of every tick's position bits."""
    var c = Camera2D(9.0, 16.0 / 9.0)
    c.set_dead_zone(2.0, 3.0)
    c.set_lead(3.0, 0.0, 0.5)
    c.offset_y = 1.0
    c.ppu = 16.0
    c.set_room(-20.0, -10.0, 60.0, 20.0)
    c.reset(0.0, 0.0)
    var h = UInt64(0xCBF29CE484222325)
    var tx = 0.0
    var ty = 0.0
    for t in range(ticks):
        var vx = 6.0 if (t // 150) % 2 == 0 else -4.0
        var vy = 3.0 if t % 90 < 20 else -1.0
        tx += vx / 60.0
        ty = max(ty + vy / 60.0, 0.0)
        if t == 300:
            c.set_room(60.0, -10.0, 120.0, 20.0, RoomChange.smooth)
        c.step(tx, ty, vx, vy)
        h = (h ^ bits(c.view_x())) * UInt64(0x100000001B3)
        h = (h ^ bits(c.view_y())) * UInt64(0x100000001B3)
    return h


def main() raises:
    var ck = Check()
    print("camera2d")

    # exp(-a) from glibc (Python math.exp), correctly rounded to within 1 ulp. Mojo 1.2.0's std.math.exp is off by
    # about 3e-13 relative on [0.5, 1], so it is not the reference.
    var table = List[Tuple[Float64, Float64]]()
    table.append((0.001, 0.999000499833375))
    table.append((0.1, 0.9048374180359595))
    table.append((0.25, 0.7788007830714049))
    table.append((0.5, 0.6065306597126334))
    table.append((0.9, 0.4065696597405991))
    table.append((1.0, 0.36787944117144233))
    table.append((2.5, 0.0820849986238988))
    table.append((10.0, 4.5399929762484854e-05))
    table.append((50.0, 1.9287498479639178e-22))
    var worst1 = 0.0
    var worst50 = 0.0
    var worst_std = 0.0
    for i in range(len(table)):
        var a = table[i][0]
        var r = abs(exp_neg(a) - table[i][1]) / table[i][1]
        if a <= 1.0:
            worst1 = max(worst1, r)
        worst50 = max(worst50, r)
        worst_std = max(worst_std, abs(exp(-a) - table[i][1]) / table[i][1])
    print("    exp_neg worst relative error: a <= 1", worst1, " a <= 50", worst50, " (std.math.exp:", worst_std, ")")
    ck.ok(worst1 < 1e-15, "exp_neg matches glibc exp(-a) to 1e-15 for a <= 1")
    ck.ok(worst50 < 1e-13, "exp_neg matches glibc exp(-a) to 1e-13 for a <= 50")

    # dead zone
    var c = Camera2D(5.0, 1.6, 60, 0.0, 0.0)
    c.set_dead_zone(4.0, 2.0)
    c.reset(0.0, 0.0)
    var still = True
    for i in range(40):
        c.step(Float64(i % 7) * 0.25 - 0.75, Float64(i % 5) * 0.2 - 0.4)
        still = still and c.x == 0.0 and c.y == 0.0
    ck.ok(still, "target moving inside the dead zone: camera does not move (40 ticks)")
    c.step(3.5, 0.0)
    ck.ok(c.x == 1.5, "target 1.5 past the right edge: camera moves 1.5")
    c.step(-1.5, 0.0)
    ck.ok(c.x == 0.5, "target 1.0 past the left edge: camera moves left by 1.0")

    # no smoothing: the camera is the goal
    var n = Camera2D(5.0, 1.6, 60, 0.0, 0.0)
    n.reset(0.0, 0.0)
    n.step(7.25, -3.0)
    ck.ok(n.x == 7.25 and n.y == -3.0, "half-life 0: camera on the target in one tick")

    # smoothing: monotone approach without overshoot
    var s = Camera2D(5.0, 1.6, 60, 0.2, 0.0)
    s.reset(0.0, 0.0)
    var mono = True
    var prev = 0.0
    for _ in range(240):
        s.step(10.0, 0.0)
        mono = mono and s.x >= prev and s.x <= 10.0
        prev = s.x
    ck.ok(mono, "spring: x rises toward 10 and never passes it (240 ticks)")
    var hs = Camera2D(5.0, 1.6, 60, 0.5, 0.0)
    hs.reset(0.0, 0.0)
    for _ in range(30):
        hs.step(10.0, 0.0)
    print("    half-life 0.5 s, after 0.5 s:", hs.x)
    ck.ok(hs.x > 2.0 and hs.x < 6.0, "half-life 0.5 s: between 2 and 6 of 10 after 30 ticks (spring starts at rest)")

    # room bounds
    var r = Camera2D(5.0, 2.0, 60, 0.1, 0.0)
    r.set_lead(4.0, 0.0)
    r.set_room(0.0, 0.0, 40.0, 30.0)
    r.reset(20.0, 15.0)
    var inside = True
    for t in range(600):
        var tx = 20.0 + 60.0 * Float64(t % 200) / 200.0 * (1.0 if (t // 200) % 2 == 0 else -1.0)
        r.step(tx, 15.0 + Float64(t % 50) - 25.0, 30.0 if (t // 200) % 2 == 0 else -30.0, 0.0)
        inside = inside and r.x - r.half_w() >= 0.0 and r.x + r.half_w() <= 40.0 and r.y - r.half_h >= 0.0
        inside = inside and r.y + r.half_h <= 30.0
    ck.ok(inside, "target and lead past the room's edges: view stays inside [0, 40] x [0, 30] (600 ticks)")
    r.step(1000.0, 15.0, 30.0, 0.0)
    for _ in range(120):
        r.step(1000.0, 15.0, 30.0, 0.0)
    ck.ok(r.x == 30.0, "target far right: camera clamped at max_x - half_w = 30")
    var small = Camera2D(5.0, 2.0, 60, 0.0, 0.0)
    small.set_room(0.0, 0.0, 6.0, 30.0)
    small.reset(100.0, 4.0)
    ck.ok(small.x == 3.0 and small.y == 5.0, "room narrower than the view: centred on x, clamped on y")

    # look-ahead
    var l = Camera2D(5.0, 1.6, 60, 0.0, 0.2)
    l.set_lead(3.0, 0.0, 0.5)
    l.reset(0.0, 0.0)
    for _ in range(120):
        l.step(0.0, 0.0, 5.0, 0.0)
    var ahead = l.x
    ck.ok(ahead > 2.9 and ahead <= 3.0, "moving right: view leads by about +3")
    for _ in range(60):
        l.step(0.0, 0.0, 0.0, 0.0)
    ck.ok(l.x > 2.9, "standing still: the lead keeps its last direction")
    l.step(0.0, 0.0, -5.0, 0.0)
    var one = l.x
    for _ in range(120):
        l.step(0.0, 0.0, -5.0, 0.0)
    ck.ok(one > 2.0 and l.x < -2.9, "velocity reverses: lead moves over ticks (not in one) to about -3")
    var slow = Camera2D(5.0, 1.6, 60, 0.0, 0.0)
    slow.set_lead(3.0, 0.0, 0.5)
    slow.reset(0.0, 0.0)
    slow.step(0.0, 0.0, 0.4, 0.0)
    ck.ok(slow.x == 0.0, "speed under lead_min_speed: no lead")

    # rooms: cut and smooth
    var rc = Camera2D(5.0, 2.0, 60, 0.3, 0.0)
    rc.set_room(0.0, 0.0, 40.0, 30.0)
    rc.reset(38.0, 10.0)
    rc.set_room(40.0, 0.0, 80.0, 30.0, RoomChange.cut)
    ck.ok(rc.x == 50.0 and rc.vx == 0.0, "RoomChange.cut: camera at the new room's clamped goal in the same call")
    var rs = Camera2D(5.0, 2.0, 60, 0.3, 0.0)
    rs.set_room(0.0, 0.0, 40.0, 30.0)
    rs.reset(38.0, 10.0)
    rs.set_room(40.0, 0.0, 80.0, 30.0, RoomChange.smooth)
    var before = rs.x
    rs.step(42.0, 10.0)
    var jump = rs.x - before
    var ticks = 1
    while rs.entering and ticks < 600:
        rs.step(42.0, 10.0)
        ticks += 1
    print("    RoomChange.smooth: first tick moved", jump, "; inside after", ticks, "ticks")
    ck.ok(jump > 0.0 and jump < 1.0, "RoomChange.smooth: first tick moves less than 1 unit (no jump)")
    ck.ok(not rs.entering and rs.x >= 50.0 - 1e-9, "RoomChange.smooth: ends inside the new room, clamp back on")

    # pixel snapping and shake
    var p = Camera2D(5.0, 1.6, 60, 0.15, 0.0)
    p.ppu = 16.0
    p.reset(0.0, 0.0)
    var on_grid = True
    for t in range(90):
        p.step(Float64(t) * 0.0371, Float64(t) * -0.013)
        var gx = p.view_x() * 16.0
        var gy = p.view_y() * 16.0
        on_grid = on_grid and gx == Float64(Int(gx)) and gy == Float64(Int(gy))
    ck.ok(on_grid, "ppu 16: view_x / view_y are whole virtual pixels (90 ticks)")
    var sh = CameraShake(7)
    sh.add(1.0)
    sh.step(1.0 / 60.0)
    var off = Float64(sh.offset_x(1.0))
    p.ppu = 0.0
    ck.ok(p.view_x(off) == p.x + off and off != 0.0, "shake offset is added to the view, not the position")

    # screen_to_world
    var w = Camera2D(4.5, 16.0 / 9.0, 60, 0.0, 0.0)
    w.reset(10.0, -2.0)
    var mid = w.screen_to_world(960.0, 540.0, 1920.0, 1080.0)
    ck.ok(mid[0] == 10.0 and mid[1] == -2.0, "screen centre -> camera centre")
    var tl = w.screen_to_world(0.0, 0.0, 1920.0, 1080.0)
    ck.ok(tl[0] == 2.0 and tl[1] == 2.5, "top-left pixel -> (x - half_w, y + half_h) = (2, 2.5)")
    var back = w.world_to_screen(13.25, -0.5, 1920.0, 1080.0)
    var again = w.screen_to_world(back[0], back[1], 1920.0, 1080.0)
    ck.ok(abs(again[0] - 13.25) < 1e-12 and abs(again[1] + 0.5) < 1e-12, "world_to_screen then screen_to_world: round trip")
    var g = PixelGrid.fit(320, 180, 1000, 720)  # scale 3: 960 x 540 at (20, 90)
    var gm = w.screen_to_world_in(20.0 + 480.0, 90.0 + 270.0, g)
    ck.ok(gm[0] == 10.0 and gm[1] == -2.0, "PixelGrid viewport centre -> camera centre")
    ck.ok(not in_grid(10.0, 300.0, g) and in_grid(500.0, 300.0, g), "in_grid: bar pixel out, viewport pixel in")

    # determinism
    var h1 = run_hash(600)
    var h2 = run_hash(600)
    print("    600-tick view hash:", h1)
    ck.ok(h1 == h2, "same calls, same view bits (replay)")
    var a = Spring1(0.25, 1.0 / 60.0)
    ck.ok(a.e == exp_neg(a.k / 60.0), "Spring1 factor is exp_neg(k dt)")

    print("camera2d:", ck.passed, "passed,", ck.failed, "failed")
    if ck.failed:
        raise Error("camera2d failed")
