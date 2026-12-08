#!/usr/bin/env python3
"""The offline web build end to end (ludens-engine #204): build/web with the service worker, twice (the second with one
more file, so its version differs), and scripts/offline_check.mjs in headless Chromium: load, rebind a key, take the
server down, reload and find the game and the rebinding; serve build 2, reload, find build 2 offline and one cache.

    pixi run -e wasm test-offline          # needs build/app.wasm (the task builds it first)"""
import shutil
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE_PORT, CONTROL_PORT = 8147, 8148
sys.path.insert(0, str(ROOT / "scripts"))
import offline_sw  # noqa: E402


def main() -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium") or ("/opt/pw-browsers/chromium" if Path("/opt/pw-browsers/chromium").exists() else None)
    if not chrome:
        sys.exit("offline_check: no Chrome found")
    subprocess.run([sys.executable, str(ROOT / "scripts/build_web.py")], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    tmp = Path(tempfile.mkdtemp(prefix="ludens-offline-sites-"))
    sites = {}
    for n in (1, 2):
        d = tmp / f"site{n}"
        shutil.copytree(ROOT / "build/web", d)
        (d / "build-id.txt").write_text(f"{n}\n", encoding="utf-8")
        count, version = offline_sw.write(d)
        print(f"offline_check: build {n}: {count} files, ludens-{version}")
        sites[str(n)] = d
    state = {"server": None}

    def stop():
        if state["server"]:
            state["server"].kill()
            state["server"].wait()
            state["server"] = None

    class Control(BaseHTTPRequestHandler):
        def do_GET(self):
            what = self.path.strip("/")
            stop()
            if what.startswith("serve/"):
                state["server"] = subprocess.Popen([sys.executable, str(ROOT / "shell/web/serve.py"), str(SITE_PORT),
                                                    str(sites[what.split("/")[1]])], cwd=ROOT,
                                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                import time
                time.sleep(1.5)
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")

        def log_message(self, *a):
            pass

    control = ThreadingHTTPServer(("127.0.0.1", CONTROL_PORT), Control)
    threading.Thread(target=control.serve_forever, daemon=True).start()
    try:
        r = subprocess.run(["node", str(ROOT / "scripts/offline_check.mjs"), chrome, str(CONTROL_PORT), str(SITE_PORT)], cwd=ROOT, check=False)
    finally:
        stop()
        control.shutdown()
        shutil.rmtree(tmp, ignore_errors=True)
    return r.returncode


if __name__ == "__main__":
    sys.exit(main())
