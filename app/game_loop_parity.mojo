"""Native / wasm64 parity probe for the game loop (#126, game/game_loop.mojo): 5000 frames of uneven frame times
(about 1/240 .. 1/30 s) at a 60 Hz step with a pause, a step_once, slow motion and a max_steps clamp, plus a 2D history
sampled every frame. Returns the hash of every frame's tick count, alpha bits and drawn x bits, the tick count and the
debt count. `main` prints for native, `game_loop_parity_run` is exported for wasm64; scripts/loop_same.py compares."""
from diag.bytes import FNV_OFFSET, fold
from game.game_loop import GameLoop, History2D, PAUSE_MENU


def _fnv(h: UInt64, x: UInt64) -> UInt64:
    return fold(h, x)


def run() raises -> Tuple[UInt64, UInt64, UInt64, UInt64]:
    var loop = GameLoop(60, 4)
    var hist = History2D()
    var x = 0.0
    hist.capture(0, x, 0.0)
    var h = FNV_OFFSET
    var s = UInt64(99)
    for f in range(5000):
        s = s * UInt64(6364136223846793005) + UInt64(1442695040888963407)
        var dt = (4.0 + Float64(Int((s >> 33) % 300)) / 10.0) / 1000.0
        if f == 1000:
            loop.pause(PAUSE_MENU)
        if f == 1100:
            loop.step_once()
        if f == 1200:
            _ = loop.resume()
        if f == 2000:
            loop.set_time_scale(1, 3)
        if f == 3000:
            loop.set_time_scale(1, 1)
        if f == 4000:
            dt = 0.25  # a hitch: max_steps clamps it
        var n = loop.advance(dt)
        for _ in range(n):
            x += 5.0 / 60.0
            hist.capture(0, x, 0.0)
        h = _fnv(h, UInt64(n))
        h = _fnv(h, UInt64(loop.alpha().to_bits()))
        h = _fnv(h, UInt64(hist.x(0, loop.alpha()).to_bits()))
    return (h, UInt64(loop.ticks), UInt64(loop.debt_dropped), UInt64(loop.acc))


@export
def game_loop_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes [frame hash, ticks, debt, acc] to out_ptr (4 x u64). 0 = ok."""
    try:
        var r = run()
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        out.unsafe_offset(0)[] = r[0]
        out.unsafe_offset(1)[] = r[1]
        out.unsafe_offset(2)[] = r[2]
        out.unsafe_offset(3)[] = r[3]
        return 0
    except e:
        print("game_loop_parity_run:", e)
        return -1


def main() raises:
    var r = run()
    print("loop frames", r[0], "ticks", r[1], "debt", r[2], "acc", r[3])
