"""Native / wasm64 parity probe for the 2D camera (#211): a scripted 600-tick walk through two rooms (smooth room change at
tick 300) with dead zone, look-ahead, framing offset, smoothing and pixel snapping on. Returns the hash of every tick's
view bits, the final view bits and the tick count. `main` prints for native, `camera2d_parity_run` is exported for
wasm64; scripts/sprites_same.py compares them."""
from game.camera2d import Camera2D, ROOM_SMOOTH


def _fnv(h: UInt64, x: UInt64) -> UInt64:
    return (h ^ x) * UInt64(0x100000001B3)


def run() -> Tuple[UInt64, UInt64, UInt64, UInt64]:
    var c = Camera2D(9.0, 16.0 / 9.0)
    c.set_dead_zone(2.0, 3.0)
    c.set_lead(3.0, 1.5, 0.5)
    c.offset_y = 1.0
    c.ppu = 16.0
    c.set_room(-20.0, -10.0, 60.0, 20.0)
    c.reset(0.0, 0.0)
    var h = UInt64(0xCBF29CE484222325)
    var tx = 0.0
    var ty = 0.0
    for t in range(600):
        var vx = 6.0 if (t // 150) % 2 == 0 else -4.0
        var vy = 3.0 if t % 90 < 20 else -1.0
        tx += vx / 60.0
        ty = max(ty + vy / 60.0, 0.0)
        if t == 300:
            c.set_room(60.0, -10.0, 120.0, 20.0, ROOM_SMOOTH)
        c.step(tx, ty, vx, vy)
        h = _fnv(h, UInt64(c.x.to_bits()))
        h = _fnv(h, UInt64(c.y.to_bits()))
        h = _fnv(h, UInt64(c.view_x().to_bits()))
        h = _fnv(h, UInt64(c.view_y().to_bits()))
    return (h, UInt64(c.x.to_bits()), UInt64(c.y.to_bits()), UInt64(c.ticks))


@export
def camera2d_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes [view hash, x bits, y bits, ticks] to out_ptr (4 x u64). 0 = ok."""
    var r = run()
    var out = Pointer[UInt64, MutUntrackedOrigin](unsafe_from_address=Int(out_ptr))
    out[0] = r[0]
    out[1] = r[1]
    out[2] = r[2]
    out[3] = r[3]
    return 0


def main():
    var r = run()
    print("camera view", r[0], "x", r[1], "y", r[2], "ticks", r[3])
