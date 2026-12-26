"""Native / wasm64 parity probe for ui/ (ludens-engine #17): the layout's rectangles, the widgets' batched vertices and
integer results, and the ScrollState (#201) positions, as `ParityStream`s and one exact hash (`ui.testing`).

`main` prints the values for the native build; `ui_parity_run` is exported for wasm64. Both call the same
functions in `ui/testing.mojo`; scripts/ui_same.py compares them (floats bit for bit or within scripts/parity_tol.py's
tolerance: presentation output)."""
from ui.testing import STREAM_VALUES, layout_parity_values, scroll_parity_values, widget_parity_values

comptime UI_VALUES = 1 + 3 * STREAM_VALUES


def values() raises -> List[UInt64]:
    """[layout stream (6), widget integer hash, widget float stream (6), scroll stream (6)]."""
    var out = layout_parity_values(12345, 200)
    for v in widget_parity_values():
        out.append(v)
    for v in scroll_parity_values():
        out.append(v)
    return out^


@export
def ui_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes UI_VALUES u64 (see `values`) to out_ptr. 0 = ok."""
    try:
        var v = values()
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(UI_VALUES):
            out.unsafe_offset(i)[] = v[i]
        return 0
    except e:
        print("ui_parity_run:", e)
        return -1


def main() raises:
    var v = values()
    var line = String("ui")
    for i in range(len(v)):
        line += " " + String(v[i])
    print(line)
