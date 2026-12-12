#!/usr/bin/env python3
"""Relay between a game in a browser and a session peer (ludens-engine #13 remote attach, docs/debug-tools.md).

The page (shell/web/attach.mjs, opened with `?attach=ws://127.0.0.1:<ws port>`) connects over WebSocket; `ludens attach
--port <tcp port>`, scripts/session_client.py or the editor connects over TCP with the TcpTransport framing
(platform/transport_tcp.mojo: a u32 little-endian length, then the bytes). Each framed line from the TCP peer goes to the
page as one WebSocket text message; the page's one reply comes back framed. So a peer talks to a game in a browser the way
it talks to `ludens serve`. Python standard library only: the WebSocket side is the RFC 6455 subset a browser needs
(handshake, masked client frames, unmasked text replies, ping, close).

    python3 scripts/attach_relay.py [--port P] [--ws-port W] [--wait S]     # prints `listening <P> ws <W>`
    ludens relay [--port P] [--ws-port W]                                    # the same

One page and one TCP peer at a time; a newer page replaces the older one. A line sent while no page is connected waits up
to --wait seconds for one, then answers `error: no game attached`. When the TCP peer sends `quit`, the page answers `bye`
and starts running its own frames again; the relay keeps the page for the next peer."""
import argparse
import base64
import hashlib
import socket
import struct
import sys
import threading

GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


class WsPeer:
    """One accepted WebSocket connection (server side)."""

    def __init__(self, sock: socket.socket):
        self.sock = sock
        self.lock = threading.Lock()

    @staticmethod
    def accept(sock: socket.socket) -> "WsPeer | None":
        data = b""
        while b"\r\n\r\n" not in data:
            chunk = sock.recv(4096)
            if not chunk:
                return None
            data += chunk
            if len(data) > 65536:
                return None
        headers = {}
        for line in data.split(b"\r\n")[1:]:
            if b":" in line:
                k, v = line.split(b":", 1)
                headers[k.strip().lower()] = v.strip()
        key = headers.get(b"sec-websocket-key")
        if not key:
            sock.sendall(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
            return None
        accept = base64.b64encode(hashlib.sha1(key + GUID).digest())
        sock.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                     b"Sec-WebSocket-Accept: " + accept + b"\r\n\r\n")
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        return WsPeer(sock)

    def _read(self, n: int) -> bytes:
        out = b""
        while len(out) < n:
            chunk = self.sock.recv(n - len(out))
            if not chunk:
                raise ConnectionError("page closed the WebSocket")
            out += chunk
        return out

    def _frame(self, opcode: int, payload: bytes) -> None:
        n = len(payload)
        head = bytes([0x80 | opcode])
        if n < 126:
            head += bytes([n])
        elif n < 65536:
            head += bytes([126]) + struct.pack(">H", n)
        else:
            head += bytes([127]) + struct.pack(">Q", n)
        with self.lock:
            self.sock.sendall(head + payload)

    def send_text(self, text: str) -> None:
        self._frame(0x1, text.encode())

    def recv_text(self) -> str:
        """The next whole text or binary message; answers pings, raises on close."""
        parts = b""
        while True:
            b0, b1 = self._read(2)
            opcode, n = b0 & 0x0F, b1 & 0x7F
            if n == 126:
                (n,) = struct.unpack(">H", self._read(2))
            elif n == 127:
                (n,) = struct.unpack(">Q", self._read(8))
            mask = self._read(4) if b1 & 0x80 else b"\0\0\0\0"
            payload = bytes(c ^ mask[i % 4] for i, c in enumerate(self._read(n)))
            if opcode == 0x8:
                raise ConnectionError("page closed the WebSocket")
            if opcode == 0x9:
                self._frame(0xA, payload)
                continue
            if opcode == 0xA:
                continue
            parts += payload
            if b0 & 0x80:
                return parts.decode()

    def close(self) -> None:
        try:
            self._frame(0x8, b"")
        except OSError:
            pass
        self.sock.close()


class Relay:
    def __init__(self, port: int = 0, ws_port: int = 0, wait: float = 30.0, host: str = "127.0.0.1"):
        self.wait = wait
        self.page: WsPeer | None = None
        self.page_ready = threading.Condition()
        self.tcp = socket.create_server((host, port))
        self.ws = socket.create_server((host, ws_port))
        self.port = self.tcp.getsockname()[1]
        self.ws_port = self.ws.getsockname()[1]
        self.lines = 0

    def _accept_pages(self) -> None:
        while True:
            try:
                s, _ = self.ws.accept()
            except OSError:
                return
            peer = WsPeer.accept(s)
            if peer is None:
                s.close()
                continue
            with self.page_ready:
                if self.page:
                    self.page.close()
                self.page = peer
                self.page_ready.notify_all()

    def _ask_page(self, line: str) -> str:
        with self.page_ready:
            if self.page is None:
                self.page_ready.wait_for(lambda: self.page is not None, timeout=self.wait)
            page = self.page
        if page is None:
            return "error: no game attached (open the page with ?attach=ws://127.0.0.1:%d)" % self.ws_port
        try:
            page.send_text(line)
            return page.recv_text()
        except (OSError, ConnectionError) as e:
            with self.page_ready:
                if self.page is page:
                    self.page = None
            return f"error: the page went away ({e})"

    def _serve_peer(self, s: socket.socket) -> None:
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

        def read(n: int) -> bytes:
            out = b""
            while len(out) < n:
                chunk = s.recv(n - len(out))
                if not chunk:
                    raise ConnectionError
                out += chunk
            return out

        try:
            while True:
                (n,) = struct.unpack("<I", read(4))
                line = read(n).decode()
                reply = self._ask_page(line)
                self.lines += 1
                data = reply.encode()
                s.sendall(struct.pack("<I", len(data)) + data)
                if line.strip() == "quit":
                    return
        except (ConnectionError, OSError):
            return
        finally:
            s.close()

    def serve_forever(self) -> None:
        threading.Thread(target=self._accept_pages, daemon=True).start()
        while True:
            try:
                s, _ = self.tcp.accept()
            except OSError:
                return
            self._serve_peer(s)  # one peer at a time, like `ludens serve`

    def start(self) -> "Relay":
        """Run in background threads (tests); close() stops it."""
        threading.Thread(target=self.serve_forever, daemon=True).start()
        return self

    def close(self) -> None:
        self.tcp.close()
        self.ws.close()
        if self.page:
            self.page.close()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--port", type=int, default=0, help="TCP port for the session peer (0: any free port)")
    ap.add_argument("--ws-port", type=int, default=0, help="WebSocket port for the page (0: any free port)")
    ap.add_argument("--wait", type=float, default=30.0, help="seconds a line waits for a page to connect")
    a = ap.parse_args(argv)
    r = Relay(a.port, a.ws_port, a.wait)
    print(f"listening {r.port} ws {r.ws_port}", flush=True)
    try:
        r.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
