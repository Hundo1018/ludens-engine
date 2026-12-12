#!/usr/bin/env python3
"""A hidden tab stops the game's loop in a real browser (ludens-engine #126): headless Chrome opens the built site with
`?offscreen&seed=3&scene=arena` (the animation loop running), then another tab is brought to the front so the page really
is hidden (scripts/hidden_web.mjs), and back.

    pixi run -e wasm test-hidden-web        # builds build/app.wasm and build/web first

Checks:
  - the loop runs before (ticks go up) and the tab really becomes hidden and visible again;
  - hidden 3 s: the tick and the play time stand still, also through 30 `window.game.step` frames sent while hidden;
  - the first animation frame back runs at most one tick (it was 6 before #126: the 0.1 s clamp), and no frame in the next
    90 runs more than 2;
  - five quick hide / show cycles 50 ms apart: no frame runs more than 2 ticks, and the game runs afterwards."""
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def deltas(ticks: list[int]) -> list[int]:
    return [b - a for a, b in zip(ticks, ticks[1:], strict=False)]


def main() -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("hidden_web_check: no Chrome found")
    if "--no-build" not in sys.argv:
        subprocess.run(["bash", "scripts/build_wasm.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", "8143", "build/web"], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(2)
        r = subprocess.run(["node", "scripts/hidden_web.mjs", chrome, "http://127.0.0.1:8143/index.html?offscreen&seed=3&scene=arena"],
                           cwd=ROOT, capture_output=True, text=True, check=False, timeout=180)
    finally:
        server.kill()
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    p = json.loads(r.stdout.strip().splitlines()[-1])
    wh = p["whileHidden"]
    after = deltas(p["after"])
    cyc = deltas(p["cycles"])
    checks = {
        f"the loop runs before hiding (tick {p['before']['tick']} after 1 s)": p["before"]["tick"] > 20,
        "the tab really is hidden, then visible": p["hidden"] and p["shown"],
        f"hidden 3 s: tick {p['before']['tick']} -> {wh['a']['tick']} -> {wh['b']['tick']} after 30 step() frames, play time {wh['a']['play']} -> {wh['b']['play']} ms":
            wh["a"]["tick"] == wh["b"]["tick"] and wh["a"]["play"] == wh["b"]["play"] and wh["a"]["tick"] - p["before"]["tick"] <= 2,
        f"first frame back runs {after[0] if after else None} tick (<= 1)": bool(after) and after[0] <= 1,
        f"next {len(after)} frames: at most {max(after) if after else None} ticks a frame (<= 2), {sum(after)} ticks in all":
            bool(after) and max(after) <= 2 and sum(after) > 30,
        f"5 quick hide/show cycles: at most {max(cyc) if cyc else None} ticks a frame (<= 2), {sum(cyc)} ticks after":
            bool(cyc) and max(cyc) <= 2 and sum(cyc) > 30 and p["paused"] is False,
    }
    for label, ok in checks.items():
        print("  [PASS]" if ok else "  [FAIL]", label)
    print("visibility changes (state, frame index):", json.dumps(p["vis"]))
    print(f"hidden_web: {sum(checks.values())} / {len(checks)} checks")
    return 0 if all(checks.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
