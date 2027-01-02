#!/usr/bin/env python3
"""Static server with COOP/COEP so SharedArrayBuffer (audio ring) works, and byte ranges (`Range: bytes=a-b`), which music read
while it plays asks for (stream_host.mjs).

    serve.py [port] [root] [plain]     `plain` leaves the two headers out: what a static host such as GitHub Pages does."""
import io
import re
import sys
from functools import partial
from pathlib import Path
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer


class Handler(SimpleHTTPRequestHandler):
    extensions_map = {**SimpleHTTPRequestHandler.extensions_map,
                      ".wasm": "application/wasm", ".mjs": "text/javascript",
                      ".js": "text/javascript"}

    def do_PUT(self):
        """PUT /upload/<name>: the self-tests hand a recording or a frame back to be checked (writes <root>/../<name>;
        letters, digits, dots and underscores only)."""
        name = self.path.rsplit("/", 1)[-1]
        if not self.path.startswith("/upload/") or not name.replace(".", "").replace("_", "").isalnum():
            return self.send_error(404)
        data = self.rfile.read(int(self.headers["Content-Length"]))
        (Path(self.directory).parent / name).write_bytes(data)
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def send_head(self):
        """One byte range of a file as 206, as static hosts do; everything else as the base class sends it."""
        m = re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers.get("Range", ""))
        path = Path(self.translate_path(self.path))
        if not m or not path.is_file():
            return super().send_head()
        size, first, last = path.stat().st_size, int(m[1]), int(m[2])
        if first >= size or last < first:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{size}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return None
        with open(path, "rb") as f:
            f.seek(first)
            data = f.read(min(last, size - 1) - first + 1)
        self.send_response(206)
        self.send_header("Content-Type", self.guess_type(str(path)))
        self.send_header("Content-Range", f"bytes {first}-{first + len(data) - 1}/{size}")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        return io.BytesIO(data)

    isolate = True

    def end_headers(self):
        if self.isolate:
            self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
    root = sys.argv[2] if len(sys.argv) > 2 else "."
    Handler.isolate = not (len(sys.argv) > 3 and sys.argv[3] == "plain")
    srv = ThreadingHTTPServer(("127.0.0.1", port), partial(Handler, directory=root))
    print(f"serving {root} on http://127.0.0.1:{port}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
