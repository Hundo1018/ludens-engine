#!/usr/bin/env python3
"""The os_* imports in a real Chrome (ludens-engine #8): clipboard, files and directory lists in the origin-private file system, the
open and save dialogs (the <input type=file> and download path that Firefox and Safari use), and text input with real IME composition
events, over build/os_probe.wasm and build/os_input_probe.wasm. Chrome supplies the clipboard permission, the file chooser
(intercepted over DevTools, `Page.setInterceptFileChooserDialog`) and IME composition (`Input.imeSetComposition` / `Input.insertText`,
the events an IME sends). Not covered: the File System Access pickers (they need a person), a real IME's candidate window, Firefox.

    pixi run -e wasm os-web
    CHROME=/path/to/chrome pixi run -e wasm os-web
    DOWNLOAD_ROUNDS=200 pixi run -e wasm os-web    # also 200 saves, each read as before #427 and after (counts)
    pixi run -e wasm os-web -- --slow-rename-ms 300   # Chrome under strace, every rename(2) 300 ms late (#427)

--slow-rename-ms widens two short windows into ones every run hits: Chrome 158/159 makes an empty file under a
download's final name, then renames the .crdownload over it (download_file_utils.cc ReplaceFileWithPermissions), and
OPFS writes finish later than the read the game queued after them."""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build/os_web"
PORT = 8143

PAGE = """<!doctype html>
<meta charset="utf-8">
<title>os probe</title>
<body style="margin:0">
<script type="module">
import { instantiate } from "./host.mjs";
import { browserDialogs, browserTextInput, createOsImports, opfsStorage } from "./os_host.mjs";
try {
  let a, b;
  const ra = await instantiate(await (await fetch("./os_probe.wasm")).arrayBuffer(), { libs: [(r) => (a = createOsImports(r, { storage: opfsStorage() }))] });
  const ti = browserTextInput();
  const rb = await instantiate(await (await fetch("./os_input_probe.wasm")).arrayBuffer(),
    { libs: [(r) => (b = createOsImports(r, { storage: opfsStorage(), dialogs: browserDialogs({ picker: false }), textInput: ti }))] });
  const dec = new TextDecoder();
  const pkt = (rt, host) => {
    const buf = rt.alloc(1 << 16);
    const n = Number(host.env.os_poll(buf, 1n << 16n));
    if (n <= 0) return null;
    const v = rt.bytes(buf, n).slice();
    return { kind: v[0], id: new DataView(v.buffer).getUint32(1, true), status: v[5], payload: Array.from(v.slice(6)), text: dec.decode(v.slice(6)) };
  };
  const out = (rt, name, h) => { const buf = rt.alloc(4096); const n = rt.call(name, h, buf, 4096); return dec.decode(rt.bytes(buf, n)); };
  window.os = { ra, rb, a, b, ti, pkt, out, dec };
} catch (e) { window.osError = String(e && e.stack || e); }
</script>
"""


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--slow-rename-ms", type=int, default=0, help="run Chrome under strace with every rename this late")
    a = ap.parse_args()
    chrome = os.environ.get("CHROME") or shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("os_web_check: no Chrome found (set CHROME)")
    if a.slow_rename_ms:
        if not shutil.which("strace"):
            sys.exit("os_web_check: --slow-rename-ms needs strace")
        calls = "rename,renameat,renameat2"
        wrap = Path(tempfile.mkdtemp(prefix="os-web-strace-")) / "chrome"
        wrap.write_text(f'#!/bin/sh\nexec strace -f -qq -o /dev/null -e trace={calls} '
                        f'-e inject={calls}:delay_enter={a.slow_rename_ms * 1000} -- "{chrome}" "$@"\n')
        wrap.chmod(0o755)
        print(f"os_web: Chrome under strace, rename(2) {a.slow_rename_ms} ms late")
        chrome = str(wrap)
    sys.path.insert(0, str(ROOT / "scripts"))
    import test_os

    test_os.build()
    test_os.build("app/os_input_probe.mojo", "build/os_input_probe.wasm")
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    shutil.copy(ludens_wasm_rt.HOST_MJS, OUT / "host.mjs")
    for f in ("os_host.mjs", "device_host.mjs", "crash_host.mjs", "telemetry_host.mjs", "web_services.mjs"):  # os_host.mjs imports the other four
        shutil.copy(ROOT / "shell/web" / f, OUT / f)
    for f in ("os_probe.wasm", "os_input_probe.wasm"):
        shutil.copy(ROOT / "build" / f, OUT / f)
    (OUT / "index.html").write_text(PAGE)
    server = subprocess.Popen([sys.executable, "-m", "http.server", str(PORT), "--bind", "127.0.0.1", "--directory", str(OUT)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    with tempfile.TemporaryDirectory() as tmp:
        try:
            time.sleep(1)
            r = subprocess.run(["node", "scripts/os_web.mjs", chrome, f"http://127.0.0.1:{PORT}/index.html", tmp], cwd=ROOT, capture_output=True, text=True, check=False)
        finally:
            server.kill()
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    print("".join(ln + "\n" for ln in r.stderr.splitlines() if ln.startswith("download probe")), end="")
    result = json.loads(r.stdout.strip().splitlines()[-1])
    failed = 0
    for label, ok, detail in result["checks"]:
        failed += 0 if ok else 1
        print(f"  [{'PASS' if ok else 'FAIL'}] {label}" + ("" if ok or not detail else f"  ({detail})"))
    version = subprocess.run([os.environ.get("CHROME") or shutil.which("google-chrome") or shutil.which("chromium"), "--version"], capture_output=True, text=True, check=False).stdout.strip()
    print(f"os_web: {len(result['checks']) - failed} / {len(result['checks'])} checks, Chrome: {version}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
