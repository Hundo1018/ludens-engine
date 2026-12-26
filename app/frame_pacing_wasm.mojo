"""wasm64 entry of the demo-game pacing probe (`scripts/frame_pacing.py`, ludens-engine #126): `pace_demo_frame`."""
from app.frame_pacing_demo import demo_pace


@export
def pace_demo_frame(display_hz: Int32, out_ptr: UInt64) abi("C") -> Int32:
    """The demo game on the engine's loop at `display_hz`, interpolated: writes [still frames, median frame ns in frames
    with a tick, median frame ns] to out_ptr (3 x u64). 0 = ok."""
    try:
        var r = demo_pace(Int(display_hz), True)
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        out.unsafe_offset(0)[] = UInt64(r[0])
        out.unsafe_offset(1)[] = r[3]
        out.unsafe_offset(2)[] = r[4]
        return 0
    except e:
        print("pace_demo_frame:", e)
        return -1


def main():
    pass
