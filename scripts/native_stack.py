#!/usr/bin/env python3
"""Name the native frames of a crash report (#147, docs/telemetry.md) from the unstripped binary that wrote it.

    python3 scripts/native_stack.py <report> <binary> [--json]

A native shell (shell/native/w2c_host.c, the Android libludens.so) writes each frame of its stack as func_index 0xffffffff,
`offset` = the program counter minus the load address of the object that holds it, `file` = that object's name. This
reads <binary>'s symbol table (llvm-nm) and, for each frame whose `file` is <binary>'s name, fills `name` with the function
symbol at or below its offset, and when the name is a wasm2c function of the module (w2c_app_f<N> for an unnamed wasm
function, or w2c_app_<name>) says so. The binary must be the same build, with its symbol table (the Linux executable as built, or Android's unstripped
`build/intermediates/cxx/.../libludens.so`)."""
import bisect
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import telemetry_read  # noqa: E402

NATIVE = 0xFFFFFFFF


def symbols(binary: Path) -> list[tuple[int, str]]:
    """(address, name) of every function symbol in `binary`'s symbol table, sorted. Read with llvm-nm (or nm): the
    executable carries no DWARF, so a symbolizer that wants line tables answers ?? where the symbol table still names it."""
    tool = next((p for t in ("llvm-nm", "nm") for p in [shutil.which(t, path=str(Path(sys.executable).parent)) or shutil.which(t)] if p), None)
    if not tool:
        sys.exit("native_stack: no llvm-nm or nm")
    out = subprocess.run([tool, "--defined-only", str(binary)], capture_output=True, text=True, check=True).stdout
    syms = []
    for ln in out.splitlines():
        parts = ln.split()
        if len(parts) == 3 and parts[1] in "tTwW" and not parts[2].startswith((".annobin", "$")):
            syms.append((int(parts[0], 16), parts[2]))
    return sorted(syms)


def name_frames(report: dict, binary: Path) -> int:
    """Fill `name` of the native frames that lie in `binary` with the function symbol at or below the offset (the offset
    is the program counter minus the object's load address, which is the symbol's address in a position-independent
    object); returns how many got a name. A frame past the last symbol's code is left as it is."""
    frames = [f for f in report["frames"] if f["func_index"] == NATIVE and f["file"] == binary.name]
    if not frames:
        return 0
    syms = symbols(binary)
    addrs = [a for a, _ in syms]
    named = 0
    for f in frames:
        i = bisect.bisect_right(addrs, f["offset"]) - 1
        if i >= 0:
            f["name"] = syms[i][1]
            named += 1
        m = re.fullmatch(r"w2c_app_(f(\d+)|.+)", f["name"] or "")
        if m:
            f["wasm"] = f"wasm function {m.group(2)}" if m.group(2) else m.group(1)
    return named


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__)
        return 2
    report = telemetry_read.decode(Path(argv[0]).read_bytes())
    n = name_frames(report, Path(argv[1]))
    if "--json" in argv:
        report["blackbox"] = len(report["blackbox"])
        print(json.dumps(report, indent=1))
    else:
        print(f"{report['reason']}  ({n} of {len(report['frames'])} frames named)")
        for f in report["frames"]:
            print(f"  {f['file'] or '?'}+{f['offset']:#x}  {f['name'] or '??'}  {f.get('wasm', '')}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
