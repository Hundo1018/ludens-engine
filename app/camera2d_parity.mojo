"""Native / wasm64 parity probe for the 2D camera (#211): a scripted 600-tick walk through two rooms (smooth room change at
tick 300) with dead zone, look-ahead, framing offset, smoothing and pixel snapping on. Returns a `ParityStream` of every
tick's position and view (presentation output: bit for bit or within scripts/parity_tol.py's tolerance) and the tick count. `main` prints for native, `camera2d_parity_run` is exported for
wasm64; scripts/sprites_same.py compares them."""
from game.camera2d import Camera2D, RoomChange
from ui.testing import STREAM_VALUES, ParityStream


comptime CAMERA2D_VALUES = STREAM_VALUES + 1


def run() -> List[UInt64]:
    """[view stream (6): every tick's x, y, view x, view y; ticks]."""
    var c = Camera2D(9.0, 16.0 / 9.0)
    c.set_dead_zone(2.0, 3.0)
    c.set_lead(3.0, 1.5, 0.5)
    c.offset_y = 1.0
    c.ppu = 16.0
    c.set_room(-20.0, -10.0, 60.0, 20.0)
    c.reset(0.0, 0.0)
    var view = ParityStream()
    var tx = 0.0
    var ty = 0.0
    for t in range(600):
        var vx = 6.0 if (t // 150) % 2 == 0 else -4.0
        var vy = 3.0 if t % 90 < 20 else -1.0
        tx += vx / 60.0
        ty = max(ty + vy / 60.0, 0.0)
        if t == 300:
            c.set_room(60.0, -10.0, 120.0, 20.0, RoomChange.smooth)
        c.step(tx, ty, vx, vy)
        view.add64(Float64(c.x))
        view.add64(Float64(c.y))
        view.add64(Float64(c.view_x()))
        view.add64(Float64(c.view_y()))
    var out = List[UInt64]()
    view.emit(out)
    out.append(UInt64(c.ticks))
    return out^


@export
def camera2d_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes CAMERA2D_VALUES u64 (see `run`) to out_ptr. 0 = ok."""
    var r = run()
    var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
    for i in range(CAMERA2D_VALUES):
        out.unsafe_offset(i)[] = r[i]
    return 0


def main():
    var r = run()
    var line = String("camera2d")
    for i in range(len(r)):
        line += " " + String(r[i])
    print(line)
