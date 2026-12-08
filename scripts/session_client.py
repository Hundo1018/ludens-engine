#!/usr/bin/env python3
"""Client side of an editor-core session (ludens-engine #13 remote attach, #14 file watch).

`ludens-core serve <scene> [port]` holds a scene and answers session lines over TCP; this module starts one, talks to
it and watches files for it. Framing is the TcpTransport's (platform/transport_tcp.mojo): a u32 little-endian length,
then the payload. One line per message, one reply per line.

    from session_client import start_server, Client, watch
    proc, port = start_server(core, "world.scene")
    with Client(port) as c:
        print(c.ask("tick 60"))          # hash <16 hex> bodies <n> tick 60
        print(c.ask("cvar physics.iterations 4"))
        c.ask("quit")

Lines: tick <n>, hash, cmd <name> <args...>, undo, redo, cvar <name> <value>, cvars, reload <scene file>,
save <file>, log, quit (editor/core_main.mojo). A refused line answers `error: <message>` and changes nothing."""
import socket
import struct
import subprocess
import time
from pathlib import Path
from typing import Callable


def start_server(core: Path | str, scene: Path | str, port: int = 0) -> tuple[subprocess.Popen, int]:
    """Start `ludens-core serve` and return it with the port it listens on (read from its first line)."""
    proc = subprocess.Popen([str(core), "serve", str(scene), str(port)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    first = proc.stdout.readline().split()
    if len(first) != 2 or first[0] != "listening":
        proc.kill()
        raise RuntimeError(f"ludens-core serve did not start: {first} {proc.stderr.read()}")
    return proc, int(first[1])


class Client:
    def __init__(self, port: int, host: str = "127.0.0.1", timeout: float = 120.0):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def close(self) -> None:
        self.sock.close()

    def _read(self, n: int) -> bytes:
        out = b""
        while len(out) < n:
            chunk = self.sock.recv(n - len(out))
            if not chunk:
                raise ConnectionError("the session closed the connection")
            out += chunk
        return out

    def ask(self, line: str) -> str:
        data = line.encode()
        self.sock.sendall(struct.pack("<I", len(data)) + data)
        (n,) = struct.unpack("<I", self._read(4))
        return self._read(n).decode()


def watch(client: Client, paths: list[Path], *, interval: float = 0.25, ticks_per_poll: int = 0,
          polls: int | None = None, on_poll: Callable[[int], None] | None = None, log=print) -> int:
    """Poll the mtime of `paths`; when the scene (paths[0]) changes, send `reload <scene>` (between ticks, so the swap
    happens at a tick boundary; a file that does not load leaves the old world running and the error is logged). With
    `ticks_per_poll` the world also advances that many ticks per poll. Returns the number of reloads that worked."""
    seen = {p: p.stat().st_mtime_ns for p in paths if p.exists()}
    ok = 0
    n = 0
    while polls is None or n < polls:
        if on_poll:
            on_poll(n)
        for p in paths:
            m = p.stat().st_mtime_ns if p.exists() else None
            if m is not None and m != seen.get(p):
                seen[p] = m
                reply = client.ask(f"reload {paths[0]}")
                log(f"watch: {p.name} changed: {reply}")
                ok += 0 if reply.startswith("error") else 1
                break
        if ticks_per_poll:
            log(client.ask(f"tick {ticks_per_poll}"))
        n += 1
        if polls is None or n < polls:
            time.sleep(interval)
    return ok
