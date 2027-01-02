#!/usr/bin/env python3
"""Build a mod (docs/mods.md, issue #148): a C file to a wasm32 module plus its mod.json.

    python3 scripts/build_mod.py mod.c --name double_jump --version 1.0.0 --out build/mods/double_jump [--asset sfx/a.lsound]

clang (the one in the wasm environment) compiles for wasm32 with no libc: a mod reaches the game only through the
functions in shell/web/mod_api.h. `--no-entry` and `--allow-undefined` leave the API functions as imports, which the
host checks against its list when it loads the mod (shell/web/mod_host.mjs `loadMod`)."""
import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def build(src: Path, name: str, version: str, out: Path, assets: list[str]) -> Path:
    clang = shutil.which("clang")
    if not clang:
        raise SystemExit("build_mod: no clang on PATH (run under `pixi run -e wasm`)")
    out.mkdir(parents=True, exist_ok=True)
    wasm = out / f"{name}.wasm"
    cmd = [clang, "--target=wasm32", "-O2", "-msimd128", "-mbulk-memory", "-nostdlib", "-I", str(ROOT / "shell/web"),
           "-Wl,--no-entry", "-Wl,--allow-undefined", "-Wl,--strip-all", "-o", str(wasm), str(src)]
    r = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if r.returncode != 0:
        raise SystemExit(f"build_mod: clang failed:\n{r.stderr}")
    manifest = {"name": name, "version": version, "api": 1, "wasm": wasm.name, "assets": assets}
    (out / "mod.json").write_text(json.dumps(manifest, indent=1) + "\n")
    return wasm


def pack(mods: Path, out: Path) -> list[str]:
    """Copy the folders of `mods` that hold a mod.json into `out`, each with the files its manifest names, and write the
    index the page reads (shell/web/mods_page.mjs). Returns the folder names, in the order the mods run."""
    names = sorted(p.parent.name for p in mods.glob("*/mod.json"))
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    for name in names:
        manifest = json.loads((mods / name / "mod.json").read_text())
        for f in ["mod.json", manifest["wasm"], *manifest.get("assets", [])]:
            src = (mods / name / f).resolve()
            if not src.is_relative_to((mods / name).resolve()) or not src.is_file():
                raise SystemExit(f"build_mod: {name}: mod.json names {f}, which is not a file in {mods / name}")
            (out / name / f).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(src, out / name / f)
    (out / "index.txt").write_text("".join(n + "\n" for n in names))
    return names


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("src", type=Path)
    ap.add_argument("--name", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--asset", action="append", default=[])
    a = ap.parse_args(argv)
    wasm = build(a.src, a.name, a.version, a.out, a.asset)
    print(f"build_mod: {wasm} ({wasm.stat().st_size} bytes) and {a.out / 'mod.json'}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
