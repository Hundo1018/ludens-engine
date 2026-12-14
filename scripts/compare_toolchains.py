#!/usr/bin/env python3
"""Build ludens-engine's wasm modules with two LLVM toolchains and compare them.

Run inside this repo's wasm environment, after `bash scripts/deps.sh` (the numbers of PR #316, LLVM 23.1.4 against 23.1.5):

    pixi run -e wasm toolchain-compare -- --b-llvm 23.1.4 --out build/toolchain-cmp
    pixi run -e wasm toolchain-compare -- --b-bin /path/to/other/llvm/bin --out build/toolchain-cmp

`--b-llvm X.Y.Z` fetches clang, lld and llvm-tools X.Y.Z with `pixi exec` (a cached environment, nothing installed in
this repo) and uses its bin directory as `--b-bin`.

`--a-bin` / `--b-bin` are directories put first on PATH for that build ('' = the environment's own tools). For each
module (app/main.mojo, app/parity.mojo, app/bench.mojo) it prints bytes, whether the code and type sections are
byte-identical (ludens_wasm_rt.moddiff), and the results a run gives: parity world / pcm hash and contacts, B3 pose
hashes for 1e3 and 1e4 bodies. The last line is JSON. Exit 1 if any code section or result differs."""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
D = ROOT / "build/deps"
MODULES = {
    "main": (["--lib", str(D / "ludens-core"), "--lib", str(D / "wgpu-mojo"), "--lib", str(D / "miniaudio-mojo"),
              "--lib", ".", "-I", str(D / "ludens-core"), "-I", str(D / "wgpu-mojo"), "-I", str(D / "miniaudio-mojo"),
              "-I", str(D / "miniaudio-mojo/examples/web"), "-I", ".", "-I", "app/shell_demo", "app/main.mojo",
              "--export", "app_*"]),  # the arguments of scripts/build_wasm.sh with the demo game
    "parity": (["--lib", str(D / "ludens-core"), "--lib", str(D / "miniaudio-mojo"), "--lib", ".",
                "-I", str(D / "ludens-core"), "-I", str(D / "miniaudio-mojo"), "-I", str(D / "miniaudio-mojo/examples/web"),
                "-I", "app", "-I", ".", "app/parity.mojo", "--export", "parity_*"]),
    "bench": (["--lib", str(D / "ludens-core"), "--lib", ".", "-I", str(D / "ludens-core"), "app/bench.mojo",
               "--export", "bench_*"]),
}


def build(name: str, bindir: str, out: Path) -> Path:
    env = dict(os.environ)
    if bindir:
        env["PATH"] = f"{bindir}:{env['PATH']}"
    wasm = out / f"{name}.wasm"
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", *MODULES[name], "-o", str(wasm)]
    p = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True, check=False)
    if p.returncode:
        sys.exit(f"build {name} with PATH prefix {bindir!r} failed:\n{(p.stdout + p.stderr)[-3000:]}")
    llc = subprocess.run(["llc", "--version"], env=env, capture_output=True, text=True, check=True).stdout
    print(f"  {name}: {wasm} ({wasm.stat().st_size:,} bytes, {next(ln.strip() for ln in llc.splitlines() if 'LLVM version' in ln)})")
    return wasm


def run(name: str, wasm: Path) -> dict:
    from ludens_wasm_rt import parity
    if name == "parity":  # what scripts/parity_hashes.py compares: the world hash, the contacts and the PCM stream
        sys.path.insert(0, str(ROOT / "scripts"))
        import parity_hashes
        import parity_tol
        v = parity.wasm_u64s(wasm, "parity_run", parity_tol.width(parity_hashes.ROWS), [parity_hashes.FRAMES, parity_hashes.BLOCKS])
        return {"values": [str(x) for x in v]}
    if name == "bench":
        import ludens_wasm_rt
        js = f"""import('{ludens_wasm_rt.HOST_MJS}').then(async m => {{
          const rt = await m.instantiate(require('fs').readFileSync('{wasm.resolve()}'));
          const p = rt.alloc(24); const out = {{}};
          for (const [n, f] of [[1000, 30], [10000, 10]]) {{
            if (rt.call('bench_run', n, f, p) !== 0) throw new Error('bench_run failed');
            out['pose_' + n] = new BigUint64Array(rt.mem(), Number(p), 3)[2].toString();
          }}
          console.log(JSON.stringify(out)); }})"""
        r = subprocess.run(["node", "-e", js], capture_output=True, text=True, check=True)
        return json.loads(r.stdout.strip().splitlines()[-1])
    return {}


def llvm_bin(version: str) -> str:
    """The bin directory of a cached `pixi exec` environment with clang, lld and llvm-tools `version`."""
    specs = [a for t in ("clang", "lld", "llvm-tools") for a in ("-s", f"{t}=={version}")]
    r = subprocess.run(["pixi", "exec", *specs, "--", "sh", "-c", "dirname \"$(command -v llc)\""],
                       capture_output=True, text=True, check=True)
    return r.stdout.strip().splitlines()[-1]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--a-bin", default="")
    ap.add_argument("--b-bin", default="")
    ap.add_argument("--b-llvm", default="", help="an LLVM version fetched with `pixi exec`, e.g. 23.1.4 (instead of --b-bin)")
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--modules", default="main,parity,bench")
    args = ap.parse_args()
    if args.b_llvm:
        args.b_bin = llvm_bin(args.b_llvm)
    if not args.b_bin:
        sys.exit("compare_toolchains: give --b-bin or --b-llvm")
    from ludens_wasm_rt import moddiff
    report, ok = {}, True
    for name in args.modules.split(","):
        res = {}
        for side, bindir in (("a", args.a_bin), ("b", args.b_bin)):
            d = args.out / side
            d.mkdir(parents=True, exist_ok=True)
            w = build(name, bindir, d)
            res[side] = {"bytes": w.stat().st_size, "run": run(name, w), "wasm": w}
        r = moddiff.compare(res["a"]["wasm"].read_bytes(), res["b"]["wasm"].read_bytes())
        same_code = r["code_identical"]
        same_run = res["a"]["run"] == res["b"]["run"]
        ok &= same_code and same_run
        report[name] = {"bytes": [res["a"]["bytes"], res["b"]["bytes"]], "code_type_identical": same_code,
                        "run_a": res["a"]["run"], "run_b": res["b"]["run"], "run_equal": same_run}
        print(f"{name}: bytes {res['a']['bytes']:,} / {res['b']['bytes']:,}, code+type identical {same_code}, "
              f"run equal {same_run} {res['a']['run']}")
    print(json.dumps(report))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
