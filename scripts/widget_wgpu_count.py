#!/usr/bin/env python3
"""The per-frame `wgpu*` import count with 0 / 10 / 100 / 1000 ui/ widgets on screen (ludens-engine #17, ui/README.md).

Loads build/web (`pixi run -e wasm build-web`) in headless Chrome (SwiftShader WebGPU) once per widget count with
`?selftest=uicount-N`: the demo game with N labelled buttons drawn over its HUD every frame (`app_ui_stress`), and the
page's ?selftest counter of wasm -> JS `wgpu*` calls and browser WebGPU calls for the last drawn frame. Prints a markdown
table and writes build/widget_wgpu_count.json.

    pixi run -e wasm python3 scripts/widget_wgpu_count.py [--counts 0 10 100 1000] [--chrome PATH]"""
import argparse
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PORT = 8947


def find_chrome() -> str:
    """Chrome or Chromium on PATH, else Playwright's headless shell."""
    for name in ("google-chrome", "chromium", "chromium-browser"):
        if shutil.which(name):
            return shutil.which(name)
    shells = sorted(Path("/opt/pw-browsers").glob("chromium_headless_shell-*/chrome-*/chrome-headless-shell"))
    if shells:
        return str(shells[-1])
    sys.exit("widget_wgpu_count: no Chrome found (--chrome)")


def measure(chrome: str, n: int) -> dict:
    url = f"http://127.0.0.1:{PORT}/index.html?selftest=uicount-{n}"
    r = subprocess.run(["node", "scripts/web_cdp.mjs", chrome, url, "240"], cwd=ROOT, capture_output=True, text=True, check=False)
    line = next((ln for ln in r.stdout.splitlines() if ln.startswith('{"widgets"')), None)
    if r.returncode or not line:
        sys.exit(f"widget_wgpu_count: n={n} failed (exit {r.returncode}):\n{r.stdout[-3000:]}")
    return json.loads(line)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--counts", type=int, nargs="+", default=[0, 10, 100, 1000])
    ap.add_argument("--chrome")
    a = ap.parse_args()
    if not (ROOT / "build/web/index.html").is_file():
        sys.exit("widget_wgpu_count: no build/web: run `pixi run -e wasm build-web` first")
    chrome = a.chrome or find_chrome()
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", str(PORT), "build/web"], cwd=ROOT,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(1.5)
        rows = [measure(chrome, n) for n in a.counts]
    finally:
        server.kill()
    (ROOT / "build/widget_wgpu_count.json").write_text(json.dumps(rows, indent=1) + "\n")
    base = rows[0]["names"] if rows else {}
    print("| widgets | wgpu* imports / frame | browser WebGPU calls / frame | imports that differ from the first row |")
    print("|---:|---:|---:|:--|")
    for r in rows:
        diff = {k: r["names"].get(k, 0) - base.get(k, 0) for k in set(r["names"]) | set(base) if r["names"].get(k, 0) != base.get(k, 0)}
        print(f"| {r['widgets']} | {r['imports']} | {r['webgpu']} | {', '.join(f'{k} {v:+d}' for k, v in sorted(diff.items())) or '-'} |")
    return 0


if __name__ == "__main__":
    sys.exit(main())
