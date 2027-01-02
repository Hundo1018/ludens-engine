#!/usr/bin/env python3
"""FBX import (#153) gives the same bytes on native and on wasm64: every file of tests/data/fbx through app/fbx_parity.mojo,
as an .lmesh and as the .glb with skins and clips. Also prints how long the module takes for one file.

Run: pixi run -e wasm fbx-same"""
import json
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import native_libs  # noqa: E402

CORE = "build/deps/ludens-core"


def build(*extra: str) -> None:
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", CORE, "--lib", "third_party/fbx", "--lib", ".", "-I", CORE,
           "-I", "app", "-I", "build/deps/wgpu-mojo", "-I", ".", "app/fbx_parity.mojo", *extra]
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def main() -> int:
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True)
    native_libs.build_all()
    native_libs.build_fbx()
    build("--target", "native", "-o", "build/fbx_parity")
    build("--target", "wasm64", "-o", "build/fbx_parity.wasm", "--export", "fbx_parity_*")
    files = sorted((ROOT / "tests/data/fbx").glob("*.fbx"))
    native = subprocess.run([str(ROOT / "build/fbx_parity"), *map(str, files)], capture_output=True, text=True, check=True).stdout.splitlines()
    js = f"""import({json.dumps(str(ludens_wasm_rt.HOST_MJS))}).then(async m => {{
      const fs = require('fs');
      const rt = await m.instantiate(fs.readFileSync({json.dumps(str(ROOT / 'build/fbx_parity.wasm'))}));
      const out = rt.alloc(16);
      for (const path of {json.dumps([str(f) for f in files])}) {{
        const data = fs.readFileSync(path), p = rt.alloc(data.length);
        new Uint8Array(rt.mem(), Number(p), data.length).set(data);
        const t = performance.now();
        if (rt.call('fbx_parity_run', p, BigInt(data.length), out) !== 0) throw new Error('fbx_parity_run failed: ' + path);
        const ms = performance.now() - t;
        console.log([...new BigUint64Array(rt.mem(), Number(out), 2)].join(' ') + ' ' + ms.toFixed(1));
      }}
    }})"""
    r = subprocess.run(["node", "-e", js], capture_output=True, text=True, check=False)
    if r.returncode:
        sys.exit(r.stdout + r.stderr[-1500:])
    ok = len(native) == len(files) > 0
    for f, a, b in zip(files, native, r.stdout.splitlines(), strict=True):
        *wasm, ms = b.split()
        same = a.split() == wasm
        ok &= same
        print(f"{f.name:18} native {a:>42}  wasm64 {' '.join(wasm):>42}  {'equal' if same else 'DIFFERENT'}  ({ms} ms in node)")
    print("fbx-same:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
