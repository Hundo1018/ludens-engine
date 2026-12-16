#!/usr/bin/env python3
"""Telemetry and crash reports end to end in the web shell (#147, docs/telemetry.md), in headless Chrome on a software WebGPU
adapter.

    pixi run -e wasm telemetry-web [-- --no-build] [-- --map]
    pixi run -e wasm telemetry-web -- --no-build --tap-rounds 300 [--tap-wait 40] [--tap-after 0]

--tap-rounds N runs only scripts/consent_tap_probe.mjs: N clicks on the consent screen's "Send" with the down and up
inside one frame (the step 3 of telemetry_shot.mjs), and prints how many did not opt in.

Serves build/web and a collector at /collect (each POST body kept as build/telemetry_web/NNN.bin), runs
scripts/telemetry_shot.mjs (consent screen, opt in, batches, the console's `crash`, the report sent on the next launch,
withdrawal), then reads every message the collector got with the reference reader (scripts/telemetry_read.py): each must
parse and pass its checksum; the batches carry the level start / end and the setting change; the crash report carries
the build id the page gave (SHA-256 of app.wasm), the install id of the batches, the trap's reason, wasm frames, the
console line and a black box that ludens-core's layout unpacks. With --map the module is built with DWARF line tables, stripped
and given a source map (scripts/wasm_sourcemap.py), and the report's frames are mapped afterwards as a developer would
(`telemetry_read.py --map`): the innermost must be the `_crash_now` load in app/main.mojo. Screens: build/shots/telemetry_*.png."""
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
import threading
import zlib
from functools import partial
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "shell/web"))
import telemetry_read  # noqa: E402
from serve import Handler  # noqa: E402

OUT = ROOT / "build/telemetry_web"
PORT = 8147


class Collector(Handler):
    def log_message(self, *a):  # quiet
        pass

    def do_GET(self):
        if self.path == "/collect/count":
            files = sorted(OUT.glob("*.bin"))
            kinds = [f.read_bytes()[:4] for f in files]
            body = json.dumps({"total": len(files), "batches": kinds.count(b"LTEL"), "reports": kinds.count(b"LCRS")}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()

    def do_POST(self):
        if self.path != "/collect":
            return self.send_error(404)
        data = self.rfile.read(int(self.headers["Content-Length"]))
        n = len(list(OUT.glob("*.bin")))
        (OUT / f"{n:03d}.bin").write_bytes(data)
        self.send_response(204)
        self.end_headers()


def png(rgba: Path) -> None:
    meta = json.loads(rgba.with_suffix(".json").read_text())
    w, h, pitch = meta["w"], meta["h"], meta["pitch"]
    raw = rgba.read_bytes()
    rows = b"".join(b"\0" + raw[y * pitch:y * pitch + w * 4] for y in range(h))

    def chunk(t: bytes, d: bytes) -> bytes:
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")
    rgba.with_suffix(".png").write_bytes(data)


def unpack_blackbox(b: bytes) -> dict:
    """ludens-core gameplay/blackbox `pack` layout, every integer an i64: magic "LDBB", version 1, log, counters, snapshot,
    inputs (each length-prefixed), tick, then FNV-1a 64 of everything before it."""
    if struct.unpack_from("<q", b, 0)[0] != 0x42424C44 or struct.unpack_from("<q", b, 8)[0] != 1:
        raise ValueError("black box magic or version")
    if telemetry_read.fnv1a64(b[:-8]) != struct.unpack_from("<Q", b, len(b) - 8)[0]:
        raise ValueError("black box checksum")
    at = 16

    def i64() -> int:
        nonlocal at
        v = struct.unpack_from("<q", b, at)[0]
        at += 8
        return v

    def raw() -> bytes:
        nonlocal at
        n = i64()
        at += n
        return b[at - n:at]
    log = raw().decode()
    counters = [i64() for _ in range(i64())]
    snapshot = raw()
    inputs = raw()
    tick = i64()
    return {"log": log, "counters": counters, "snapshot": len(snapshot), "inputs": len(inputs), "tick": tick}


def main() -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("telemetry_web: no Chrome found")
    with_map = "--map" in sys.argv
    if with_map:
        env = {**os.environ, "LUDENS_WASM_DEBUG": "line-tables"}
        subprocess.run(["bash", "scripts/build_wasm.sh", "build/app_lines.wasm"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, env=env)
        subprocess.run([sys.executable, "scripts/wasm_sourcemap.py", "build/app_lines.wasm", "-o", "build/app.wasm", "--map", "build/app.wasm.map"],
                       cwd=ROOT, check=True)
        subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    elif "--no-build" not in sys.argv:
        subprocess.run(["bash", "scripts/build_wasm.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    shots = ROOT / "build/shots"
    shots.mkdir(parents=True, exist_ok=True)
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), partial(Collector, directory=str(ROOT / "build/web")))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    if "--tap-rounds" in sys.argv:
        rounds = sys.argv[sys.argv.index("--tap-rounds") + 1]
        wait = sys.argv[sys.argv.index("--tap-wait") + 1] if "--tap-wait" in sys.argv else "40"
        after = sys.argv[sys.argv.index("--tap-after") + 1] if "--tap-after" in sys.argv else "0"
        try:
            r = subprocess.run(["node", "scripts/consent_tap_probe.mjs", chrome, f"http://127.0.0.1:{PORT}", rounds, wait, "10", after],
                               cwd=ROOT, check=False)
        finally:
            srv.shutdown()
        return r.returncode
    try:
        r = subprocess.run(["node", "scripts/telemetry_shot.mjs", chrome, f"http://127.0.0.1:{PORT}", str(shots / "telemetry"), "900"], cwd=ROOT, check=False)
    finally:
        srv.shutdown()
    for f in shots.glob("telemetry_*.rgba"):
        png(f)
    build_id = hashlib.sha256((ROOT / "build/web/app.wasm").read_bytes()).hexdigest()[:16]
    failed = r.returncode != 0
    passed = 0

    def check(ok: bool, label: str) -> None:
        nonlocal failed, passed
        failed = failed or not ok
        passed += bool(ok)
        print(f"  [{'PASS' if ok else 'FAIL'}] {label}")

    print("what the collector received (scripts/telemetry_read.py)")
    batches, reports = [], []
    for f in sorted(OUT.glob("*.bin")):
        try:
            d = telemetry_read.decode(f.read_bytes())
        except Exception as e:  # noqa: BLE001 (any parse error is the finding)
            check(False, f"{f.name}: {e}")
            continue
        (batches if d["type"] == "batch" else reports).append(d)
    check(len(batches) >= 1 and len(reports) == 1, f"{len(batches)} batches and {len(reports)} crash report parse with good checksums")
    kinds: dict[int, int] = {}
    for b in batches:
        for e in b["events"]:
            kinds[e["kind"]] = kinds.get(e["kind"], 0) + 1
    check(kinds.get(1, 0) >= 2 and kinds.get(2, 0) >= 2 and kinds.get(5, 0) >= 1, f"event kinds {kinds}: level start, level end, setting changed")
    ids = {b["install_id"] for b in batches}
    check(len(ids) == 1 and all(b["build_id"] == build_id for b in batches), f"one install id {ids}, build id {build_id}")
    seqs = sorted(b["seq"] for b in batches if b["session_id"] == batches[0]["session_id"])
    check(seqs == list(range(len(seqs))), f"batch seq {seqs}")
    if reports:
        rep = reports[0]
        print(json.dumps({k: v for k, v in rep.items() if k not in ("blackbox", "log")}, default=str)[:600])
        check(rep["build_id"] == build_id and rep["install_id"] in ids, "report: same build id and install id as the batches")
        check("RuntimeError" in rep["reason"] or "memory access" in rep["reason"], f"reason: {rep['reason']}")
        check(len(rep["frames"]) >= 3 and all(fr["func_index"] > 0 for fr in rep["frames"][:3]), f"{len(rep['frames'])} wasm frames, innermost {rep['frames'][:2]}")
        check(any("console: crash" in ln for ln in rep["log"]), f"last log lines {rep['log'][-3:]}")
        if with_map:
            mapped = telemetry_read.map_frames(rep, ROOT / "build/app.wasm.map")
            line = next(i for i, t in enumerate((ROOT / "app/main.mojo").read_text().splitlines(), 1) if t.strip() == "return p[]  # CRASH-LINE")
            top = rep["frames"][0]
            check(mapped >= 3 and top["file"] == "app/main.mojo" and top["line"] == line,
                  f"{mapped} frames mapped with the source map; innermost {top['file']}:{top['line']}:{top['column']} (CRASH-LINE {line})")
            print("  frames:", "; ".join(f"{f['file']}:{f['line']}" for f in rep["frames"]))
        bb = unpack_blackbox(rep["blackbox"])
        check(bb["snapshot"] > 0 and bb["inputs"] > 0 and bb["inputs"] % 49 == 0 and len(bb["counters"]) == 8,
              f"black box: snapshot {bb['snapshot']} bytes, {bb['inputs'] // 49} input frames, counters {bb['counters']}, tick {bb['tick']}")
    print(f"telemetry_web: {passed} passed, {'FAIL' if failed else 'PASS'}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
