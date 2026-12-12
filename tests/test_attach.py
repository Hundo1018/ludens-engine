#!/usr/bin/env python3
"""Remote attach to a running game (ludens-engine #13, docs/debug-tools.md "Attach to a game in a browser").

    pixi run -e wasm test-attach               # the game under node (scripts/attach_node.mjs); builds build/app.wasm first
    pixi run -e wasm attach-web                # the built page in headless Chrome (?attach=), builds build/web too

Both go through scripts/attach_relay.py: the game connects over WebSocket, the test over TCP with session_client.Client, the
framing `ludens attach` uses. Checks:
  - the lines `pause`, `reset 0`, `hold KeyD`, `tick 60`, `cmd teleport 0 3 -4` (the move command), `tick 120` give the
    same hash at tick 60 and at tick 180 as the same run made locally (scripts/game_run.mjs: D held from tick 0, the console
    line before step 60); without the teleport the local hash at 180 differs, so the command did reach the game;
  - the console log has the line; `cvar photo.focal 50` is accepted and `cvar photo.focal 5000` refused (bounds 12..300);
  - refused lines: `tick 2.5`, `undo` (an editor-core line), `cmd nosuch`, `tick 1` after `resume` (the page steps the game);
  - in the page: before `pause` the animation loop advances the tick; after `pause` it stays for 0.5 s;
  - round trip of 200 `hash` lines through the relay (median and slowest, printed);
  - `quit` answers `bye`."""
import argparse
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import attach_relay  # noqa: E402
import divergence  # noqa: E402
import session_client  # noqa: E402

passed = 0
failed = 0


def check(cond: bool, label: str) -> None:
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
    print(f"  [{'PASS' if cond else 'FAIL'}] {label}")


def hex_of(dec: str) -> str:
    return f"{int(dec):016x}"


def drive(port: int, browser: bool) -> None:
    with session_client.Client(port, timeout=180) as c:
        if browser:
            t0 = int(c.ask("hash").split()[3])
            time.sleep(0.5)
            t1 = int(c.ask("hash").split()[3])
            check(t1 > t0, f"page: the animation loop steps the game before pause (tick {t0} -> {t1})")
        check(c.ask("pause") == "ok paused", "pause")
        if browser:
            a = c.ask("hash")
            time.sleep(0.5)
            check(c.ask("hash") == a, f"page: paused, the tick stays for 0.5 s ({a})")
        check(c.ask("reset 0").endswith(" tick 0"), "reset 0 starts the game over at tick 0")
        check(c.ask("hold KeyD") == "ok", "hold KeyD")
        at60 = c.ask("tick 60")
        cmd = c.ask("cmd teleport 0 3 -4")
        at180 = c.ask("tick 120")
        same = c.ask("hash")
        log = c.ask("log")
        cv_ok = c.ask("cvar photo.focal 50")
        cv_bad = c.ask("cvar photo.focal 5000")
        bad = [c.ask(line) for line in ("tick 2.5", "undo", "cmd nosuch")]
        n = 200
        times = []
        for _ in range(n):
            t = time.perf_counter()
            c.ask("hash")
            times.append((time.perf_counter() - t) * 1000)
        c.ask("resume")
        refused_running = c.ask("tick 1")
        bye = c.ask("quit")

    local = divergence.run_trace({"ticks": 180, "seed": 0, "scene": "", "state": False,
                                  "script": [{"tick": 0, "hold": "KeyD"}, {"tick": 60, "console": "teleport 0 3 -4"}]})
    plain = divergence.run_trace({"ticks": 180, "seed": 0, "scene": "", "state": False, "script": [{"tick": 0, "hold": "KeyD"}]})
    want60, want180 = hex_of(local[60]["hash"]), hex_of(local[180]["hash"])
    check(at60 == f"hash {want60} tick 60", f"tick 60 over the relay == local run: {at60} (local {want60})")
    check(cmd.startswith("ok"), f"cmd teleport 0 3 -4: {cmd}")
    check(at180 == f"hash {want180} tick 180" and same == at180, f"tick 120 more == local run with the teleport at 60: {at180} (local {want180})")
    check(hex_of(plain[180]["hash"]) != want180, f"without the teleport the local run ends elsewhere ({hex_of(plain[180]['hash'])})")
    check("teleport 0 3 -4" in log, f"the console log has the line: {log.strip()!r}")
    check(cv_ok.startswith("ok") and cv_bad.startswith("error"), f"cvar in bounds accepted ({cv_ok}), out of bounds refused ({cv_bad})")
    check(all(b.startswith("error") for b in bad), "refused: " + " | ".join(bad))
    check(refused_running.startswith("error"), f"tick after resume refused: {refused_running}")
    check(bye == "bye", f"quit: {bye}")
    times.sort()
    print(f"  round trip of {n} `hash` lines: median {statistics.median(times):.3f} ms, p95 {times[int(n * 0.95)]:.3f} ms, max {times[-1]:.3f} ms")


def run_node(relay: attach_relay.Relay) -> None:
    import ludens_wasm_rt
    deps = ROOT / "build/deps"
    proc = subprocess.Popen(["node", "--experimental-strip-types", "--no-warnings", str(ROOT / "scripts/attach_node.mjs"), str(ROOT / "build/app.wasm"),
                             str(ludens_wasm_rt.HOST_MJS), str(deps / "wgpu-mojo"), str(deps / "miniaudio-mojo"), f"ws://127.0.0.1:{relay.ws_port}"],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        drive(relay.port, browser=False)
        proc.wait(timeout=30)
        check(proc.returncode == 0, f"node host exits 0 after quit ({proc.returncode})")
    finally:
        if proc.poll() is None:
            proc.kill()
        if proc.returncode:
            print(proc.stderr.read()[-2000:])


PAGE_EXPR = """(async () => {
  for (let i = 0; i < 1800 && !(window.shell.attach && window.shell.attach.lines >= %d); i++) await new Promise((r) => setTimeout(r, 100));
  return { lines: window.shell.attach ? window.shell.attach.lines : -1, error: window.shell.error ?? null };
})()"""


def run_browser(relay: attach_relay.Relay) -> None:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("test_attach: no Chrome found")
    subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    port = 8146
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", str(port), "build/web"], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    lines = 2 + 1 + 2 + 7 + 5 + 200 + 3  # every line drive() sends in the browser run
    with tempfile.TemporaryDirectory() as t:
        expr = Path(t) / "expr.js"
        expr.write_text(PAGE_EXPR % lines)
        try:
            time.sleep(1)
            page = subprocess.Popen(["node", "scripts/hook_web.mjs", chrome, f"http://127.0.0.1:{port}/index.html?offscreen&attach=ws://127.0.0.1:{relay.ws_port}",
                                     str(expr), "240"], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            drive(relay.port, browser=True)
            out, err = page.communicate(timeout=120)
            check(page.returncode == 0, f"page closed cleanly: {out.strip()[-300:]} {err.strip()[-500:]}")
        finally:
            server.kill()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--browser", action="store_true", help="drive the built page in headless Chrome instead of node")
    a = ap.parse_args()
    if not (ROOT / "build/app.wasm").exists():
        sys.exit("test_attach: build/app.wasm is missing; run `pixi run -e wasm build-wasm`")
    relay = attach_relay.Relay(wait=120).start()
    print(f"relay: tcp {relay.port}, ws {relay.ws_port}")
    try:
        (run_browser if a.browser else run_node)(relay)
    finally:
        relay.close()
    print(f"{passed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
