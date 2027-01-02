#!/usr/bin/env python3
"""Player-made mods on the built page in headless Chrome (ludens-engine #148, docs/mods.md): scripts/mods_web.mjs.

    pixi run -e wasm test-mods-web        # builds build/app.wasm and build/web first

The page is a copy of build/web with a mods/ folder: a working mod with a sound, a folder without a mod.json, a mod whose
asset the game cannot read. A mod that never returns is handed over while the game runs. Then the page saves and reloads."""
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

import build_mod

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "build/web_mods"


def site() -> None:
    shutil.rmtree(SITE, ignore_errors=True)
    shutil.copytree(ROOT / "build/web", SITE)
    src = ROOT / "build/mods_web"
    shutil.rmtree(src, ignore_errors=True)
    build_mod.build(ROOT / "tests/data/mods/director.c", "director", "1.0.0", src / "director", ["hit.lsound"])
    shutil.copy(ROOT / "assets/starter/hit.lsound", src / "director/hit.lsound")
    build_mod.build(ROOT / "tests/data/mods/counter.c", "counter", "1.0.0", src / "counter", ["rules.txt"])
    (src / "counter/rules.txt").write_text("not a file the demo reads\n")
    build_mod.build(ROOT / "tests/data/mods/loop.c", "loop", "1.0.0", SITE / "late", [])
    names = build_mod.pack(src, SITE / "mods")
    (SITE / "mods/index.txt").write_text("gone\n../late\n" + "".join(n + "\n" for n in names))


def main() -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("mods_web_check: no Chrome found")
    if "--no-build" not in sys.argv:
        subprocess.run(["bash", "scripts/build_wasm.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    site()
    shot = ROOT / "build/mods_web.png"
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", "8148", str(SITE)], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(1.5)
        r = subprocess.run(["node", "scripts/mods_web.mjs", chrome, "http://127.0.0.1:8148/index.html?offscreen&seed=3&scene=arena&nomusic", str(shot)],
                           cwd=ROOT, capture_output=True, text=True, check=False, timeout=120)
    finally:
        server.kill()
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    p = json.loads(r.stdout.strip().splitlines()[-1])
    (ROOT / "build/mods_web.json").write_text(json.dumps(p, indent=1))

    def of(at: str, name: str) -> dict:
        return next((m for m in p[at]["mods"] if m["name"] == name), {"vars": {}, "enabled": None})

    played, hang = p["played"], p["hang"]
    said = {x["mod"]: x["error"] for x in played["reports"]}
    director = of("played", "director")["vars"]
    checks = {
        "no exception on the page: " + str(p["thrown"][:2]): not p["thrown"],
        f"the index's folders run in its order: {[m['name'] for m in played['mods']]}": [m["name"] for m in played["mods"]] == ["counter", "director"],
        f"a folder that is not there and a path out of mods/ are reported, the rest loads: {said}": "404" in said.get("gone", "") and "folder name" in said.get("../late", ""),
        f"an asset the game cannot read is reported, its mod runs: {said.get('counter')}": "rules.txt" in said.get("counter", "") and int(of("played", "counter")["vars"]["1"]) > 60,
        f"the director heard {director.get('2')} jumps, {played['state'].get('spawned')} crates fell": int(director.get("2", 0)) >= 2 and played["state"].get("spawned", 0) >= 1,
        f"its sound went in: no report ({said.get('director')})": "director" not in said,
        f"a mod that never returns: {hang['report']['error'][:60]}; its frame's mods took {max(hang['costs']):.1f} ms": "step limit" in hang["report"]["error"] and max(hang["costs"]) < 50,
        f"the game ran on: {hang['ticks']} ticks in the next 20 frames, longest frame {max(hang['after']):.0f} ms after, {max(hang['before']):.0f} ms before": hang["ticks"] >= 10,
        f"a reload starts the mods over (ticks {of('fresh', 'director')['vars'].get('1')}), loading the save brings them back ({of('loaded', 'director')['vars'].get('1')} of {of('saved', 'director')['vars'].get('1')})":
            p["loadedState"] == 2 and of("loaded", "director")["vars"] == of("saved", "director")["vars"] and p["loaded"]["state"]["hash"] == p["saved"]["state"]["hash"]
            and of("fresh", "director")["vars"] != of("saved", "director")["vars"],
    }
    for label, ok in checks.items():
        print("  [PASS]" if ok else "  [FAIL]", label)
    print(f"mods_web: {sum(checks.values())} / {len(checks)} checks; {shot}")
    return 0 if all(checks.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
