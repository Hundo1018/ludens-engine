#!/usr/bin/env python3
"""The optional offline service worker of the web build (ludens-engine #204; `ludens build --target web --offline`,
`scripts/build_web.py --offline`).

`write(out_dir)` writes `out_dir/sw.js` and adds its registration to `out_dir/index.html`. The worker caches every file of
the build under one cache named `ludens-<version>`, where the version is the first 16 hex digits of a sha256 over the
sorted list of (path, sha256 of the file): a build with any changed file has a new `sw.js`, the browser installs it on
the next load, and its `activate` deletes every older `ludens-` cache. Requests for a file of the build are answered
from the cache first (the query string is ignored, so `?selftest=...` pages work offline), anything else goes to the
network; a page navigation that fails offline gets the cached `index.html`.

The default build has no worker: nothing is cached and the page behaves as before.

    python3 scripts/offline_sw.py build/web     # add the worker to a built site
    python3 scripts/offline_sw.py --selftest    # a generated site twice, one file changed: two versions, same file list"""
import hashlib
import json
import sys
import tempfile
from pathlib import Path

SW = "sw.js"
REGISTER = '<script>if ("serviceWorker" in navigator) navigator.serviceWorker.register("./sw.js");</script>'
TEMPLATE = """// Written by scripts/offline_sw.py (ludens-engine #204): the offline cache of this build. Do not edit.
const VERSION = "@VERSION@";
const CACHE = "ludens-" + VERSION;
const FILES = @FILES@;
self.addEventListener("install", (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(FILES)).then(() => self.skipWaiting()));
});
self.addEventListener("activate", (e) => {
  e.waitUntil(caches.keys()
    .then((keys) => Promise.all(keys.filter((k) => k.startsWith("ludens-") && k !== CACHE).map((k) => caches.delete(k))))
    .then(() => self.clients.claim()));
});
self.addEventListener("fetch", (e) => {
  const req = e.request;
  if (req.method !== "GET" || new URL(req.url).origin !== self.location.origin) return;
  e.respondWith((async () => {
    const cache = await caches.open(CACHE);
    const hit = await cache.match(req, { ignoreSearch: true });
    const range = /^bytes=(\\d+)-(\\d+)$/.exec(req.headers.get("Range") ?? "");
    if (hit && range) { // music read while it plays (stream_host.mjs): a slice of the cached file
      const file = await hit.blob(), from = Number(range[1]), part = file.slice(from, Number(range[2]) + 1);
      return new Response(part, { status: 206, headers: { "Content-Range": `bytes ${from}-${from + part.size - 1}/${file.size}`, "Content-Length": String(part.size) } });
    }
    if (hit) return hit;
    try {
      return await fetch(req);
    } catch (err) {
      if (req.mode === "navigate") { const page = await cache.match("./index.html"); if (page) return page; }
      throw err;
    }
  })());
});
"""


def files_of(out: Path) -> list[str]:
    return sorted(p.relative_to(out).as_posix() for p in out.rglob("*") if p.is_file() and p.name not in (SW, "MANIFEST.sha256"))


def version_of(out: Path, files: list[str]) -> str:
    h = hashlib.sha256()
    for f in files:
        h.update(f.encode() + b"\0" + hashlib.sha256((out / f).read_bytes()).digest())
    return h.hexdigest()[:16]


def write(out: Path) -> tuple[int, str]:
    """Add the worker to the site in `out`; returns (files cached, version). Run it after every other file is written."""
    index = out / "index.html"
    html = index.read_text(encoding="utf-8")
    if REGISTER not in html:
        at = html.find('<script type="module"')  # before the shell starts; else at the end
        html = html[:at] + REGISTER + "\n" + html[at:] if at >= 0 else html.rstrip("\n") + "\n" + REGISTER + "\n"
        index.write_text(html, encoding="utf-8")
    files = files_of(out)
    version = version_of(out, files)
    urls = ["./"] + ["./" + f for f in files]
    (out / SW).write_text(TEMPLATE.replace("@VERSION@", version).replace("@FILES@", json.dumps(urls)), encoding="utf-8")
    return len(files), version


def selftest() -> int:
    problems = []
    with tempfile.TemporaryDirectory() as d:
        out = Path(d)
        (out / "index.html").write_text("<html><head><title>t</title></head><body></body></html>", encoding="utf-8")
        (out / "app.wasm").write_bytes(b"\0asm" + bytes(100))
        (out / "icons").mkdir()
        (out / "icons/icon-16.png").write_bytes(b"png")
        n1, v1 = write(out)
        sw1 = (out / SW).read_text()
        n1b, v1b = write(out)  # a second run over the same files: no second registration, same version
        html = (out / "index.html").read_text()
        if html.count(REGISTER) != 1:
            problems.append("the registration was added twice")
        if (n1, v1) != (n1b, v1b) or (out / SW).read_text() != sw1:
            problems.append(f"the same files gave another worker: {v1} / {v1b}")
        (out / "app.wasm").write_bytes(b"\0asm" + bytes(101))
        n2, v2 = write(out)
        if v2 == v1 or n2 != n1:
            problems.append(f"a changed file kept the version {v1} (files {n1} -> {n2})")
        urls = json.loads((out / SW).read_text().split("const FILES = ", 1)[1].split(";\n", 1)[0])
        if urls != ["./", "./app.wasm", "./icons/icon-16.png", "./index.html"]:
            problems.append(f"cached files: {urls}")
        print(f"offline_sw selftest: {n1} files, version {v1} -> {v2} after one file changed")
    for p in problems:
        print("  " + p)
    print("offline_sw selftest:", "FAIL" if problems else "ok")
    return 1 if problems else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    n, v = write(Path(sys.argv[1]))
    print(f"offline_sw: {n} files cached as ludens-{v}")
