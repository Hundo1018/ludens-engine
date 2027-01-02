#!/usr/bin/env python3
"""Editor commands (#11): the GUI / CLI test and the float <-> text round trip give the same numbers on native and on wasm64 (app/editor_parity.mojo).

Run: pixi run -e wasm editor-same"""
import re
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
D = ROOT / "build/deps"
sys.path.insert(0, str(ROOT / "scripts"))
from bench import serial_engine  # noqa: E402


NAMES = ("gui hash", "cli hash", "control hash (1e-7 away)", "gui hash, 120 ticks", "cli hash, 120 ticks", "via text (1/3, 2/7, -0.1)",
         "direct teleport", "format/parse hash (26 values)", "values that do not round-trip", "parse hash (28 texts)", "texts refused")


def build(eng: Path, *extra: str) -> None:
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", str(eng), "--lib", "third_party/fbx", "--lib", ".", "-I", str(eng), "-I", ".",
           "app/editor_parity.mojo", *extra]
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def main() -> int:
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True)
    import native_libs
    native_libs.build_all()
    native_libs.build_fbx()
    (ROOT / "build").mkdir(exist_ok=True)
    build(serial_engine(), "--target", "native", "-o", "build/editor_parity")
    build(D / "ludens-core", "--target", "wasm64", "-o", "build/editor_parity.wasm", "--export", "editor_parity_*")
    out = subprocess.run([str(ROOT / "build/editor_parity")], capture_output=True, text=True, check=True).stdout
    nat = re.search(r"^editor_parity((?: \d+){%d})$" % len(NAMES), out, re.M).group(1).split()
    js = f"""import('{ludens_wasm_rt.HOST_MJS}').then(async m => {{
      const rt = await m.instantiate(require('fs').readFileSync('{ROOT / 'build/editor_parity.wasm'}'));
      const p = rt.alloc({8 * len(NAMES)});
      if (rt.call('editor_parity_run', p) !== 0) throw new Error('editor_parity_run failed');
      const v = new BigUint64Array(rt.mem(), Number(p), {len(NAMES)});
      console.log([...v].join(' '));
    }})"""
    r = subprocess.run(["node", "-e", js], capture_output=True, text=True, check=False)
    if r.returncode:
        sys.exit(r.stdout + r.stderr[-1500:])
    wasm = r.stdout.split()
    ok = True
    for name, a, b in zip(NAMES, nat, wasm, strict=True):
        ok &= a == b
        print(f"{name:34} native {a:>20}  wasm64 {b:>20}  {'equal' if a == b else 'DIFFERENT'}")
    v = dict(zip(NAMES, (int(x) for x in nat), strict=True))
    checks = {
        "GUI and CLI entries: same hash after the command": v["gui hash"] == v["cli hash"],
        "control: an argument 1e-7 away gives another hash": v["control hash (1e-7 away)"] != v["gui hash"],
        "GUI and CLI entries: same hash after 120 ticks": v["gui hash, 120 ticks"] == v["cli hash, 120 ticks"],
        "text round trip equals a direct teleport": v["via text (1/3, 2/7, -0.1)"] == v["direct teleport"],
        "every extreme value formats and parses back bit for bit": v["values that do not round-trip"] == 0,
        "the parser refuses the text it should (1.5x, empty, 1_000, 0x10, ...)": v["texts refused"] > 0,
    }
    for label, good in checks.items():
        ok &= good
        print(f"  [{'PASS' if good else 'FAIL'}] {label}")
    print("editor parity:", "PASS" if ok else "FAIL")
    return 0 if ok else 1

if __name__ == "__main__":
    sys.exit(main())
