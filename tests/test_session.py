#!/usr/bin/env python3
"""Editor-core sessions (ludens-engine #13 remote attach, #14 live tuning and scene reload), through real processes.

    pixi run -e wasm test-session

Checks:
  - a session's `tick 120` gives the same world hash as `ludens run 120` (the session adds nothing to the tick);
  - the same lines sent to a running core over TCP (`ludens-core serve`, `ludens attach`) and run locally
    (`ludens-core session`) give the same replies, hash for hash, and a remote `move_body` equals the CLI `cmd`;
  - `cvar` applies at the next tick boundary: gravity / iterations set at tick 0 equal a scene authored with them,
    set at tick 60 differ; a value of the wrong type or out of range is refused and changes nothing;
  - `reload` at tick 60 equals the new scene run to tick 60; a file that does not load keeps the old world and logs;
  - `ludens watch` reloads when the file changes, keeps running through a broken file.
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import build_core  # noqa: E402
import session_client  # noqa: E402

LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
passed = 0
failed = 0


def check(cond: bool, label: str) -> None:
    global passed, failed
    passed += bool(cond)
    failed += not cond
    print(f"  [{'PASS' if cond else 'FAIL'}] {label}")


def hash_of(text: str) -> str | None:
    m = re.search(r"hash ([0-9a-f]{16})", text)
    return m.group(1) if m else None


def with_row(scene: Path, out: Path, row: str, value: str) -> Path:
    text = re.sub(rf"^{re.escape(row)} = .*$", f"{row} = {value}", scene.read_text(encoding="utf-8"), count=1, flags=re.M)
    out.write_text(text, encoding="utf-8")
    return out


def main() -> int:
    core = build_core.core()
    env = {**os.environ, "LUDENS_CORE": str(core)}

    def core_run(*args):
        return subprocess.run([str(core), *args], capture_output=True, text=True, check=False)

    def session(scene: Path, lines: list[str]) -> subprocess.CompletedProcess:
        f = scene.with_suffix(".lines")
        f.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return core_run("session", str(scene), str(f))

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        proj = root / "p"
        subprocess.run([*LUDENS, "new", str(proj)], env=env, check=True, capture_output=True)
        scene = proj / "world.scene"
        handle = core_run("list", str(scene)).stdout.splitlines()[3].split()[1]

        # ---- a session ticks exactly as `run` does
        plain120 = hash_of(core_run("run", str(scene), "120").stdout)
        s = session(scene, ["tick 60", "tick 60"])
        check(s.returncode == 0 and hash_of(s.stdout.splitlines()[-1]) == plain120, f"session: tick 60 twice == run 120 ({plain120})")

        # ---- remote (TCP) and local give the same replies
        lines = ["hash", "tick 60", f"cmd move_body {handle} 0.7 3.0 -0.3", "tick 60", "undo", "redo", "cvars", "hash"]
        local = session(scene, lines)
        proc, port = session_client.start_server(core, scene)
        try:
            with session_client.Client(port) as c:
                remote = [c.ask(line) for line in lines]
                bye = c.ask("quit")
            proc.wait(timeout=30)
        finally:
            if proc.poll() is None:
                proc.kill()
        check(local.returncode == 0 and remote == local.stdout.splitlines(), f"remote == local: {len(lines)} replies identical over TCP (last: {remote[-1]})")
        check(bye == "bye" and proc.returncode == 0, "quit ends the served core with exit 0")
        edited = root / "edited.scene"
        subprocess.run([str(core), "cmd", str(scene), "-o", str(edited), "--", "move_body", handle, "0.7", "3.0", "-0.3"], check=True, capture_output=True)
        # the CLI edits before tick 0; compare the same order remotely
        proc, port = session_client.start_server(core, scene)
        try:
            with session_client.Client(port) as c:
                r = c.ask(f"cmd move_body {handle} 0.7 3.0 -0.3")
                r = c.ask("tick 120")
                c.ask("quit")
        finally:
            proc.kill() if proc.poll() is None else None
        cli = hash_of(core_run("run", str(edited), "120").stdout)
        check(hash_of(r) == cli and cli != plain120, f"a move sent to the running core == `ludens cmd` then `run 120` ({cli})")

        # ---- ludens attach (the CLI client) against ludens serve
        srv = subprocess.Popen([*LUDENS, "serve"], cwd=proj, env=env, stdout=subprocess.PIPE, text=True)
        try:
            port = int(srv.stdout.readline().split()[1])
            att = subprocess.run([*LUDENS, "attach", "--port", str(port)], input="tick 120\ncvar physics.iterations 0\nhash\n", env=env, capture_output=True, text=True, check=False)
            out = att.stdout.splitlines()
            check(att.returncode == 1 and len(out) == 3 and hash_of(out[0]) == plain120 and out[1].startswith("error:") and hash_of(out[2]) == plain120,
                  f"attach: replies per line, a refused line exits 1 and changes nothing ({out[1] if len(out) > 1 else out})")
            subprocess.run([*LUDENS, "attach", "--port", str(port), "quit"], env=env, capture_output=True, check=False)
            srv.wait(timeout=30)
        finally:
            srv.kill() if srv.poll() is None else None

        # ---- cvar at a tick boundary
        g5 = with_row(scene, root / "g5.scene", "gravity.y", "-5.0")
        it4 = with_row(scene, root / "it4.scene", "solver.iters", "4")
        authored_g = hash_of(core_run("run", str(g5), "120").stdout)
        authored_i = hash_of(core_run("run", str(it4), "120").stdout)
        sg = session(scene, ["cvar physics.gravity_y -5", "tick 120"])
        si = session(scene, ["cvar physics.iterations 4", "tick 120"])
        check(hash_of(sg.stdout) == authored_g and authored_g != plain120, f"cvar gravity_y -5 at tick 0 == a scene authored with gravity -5 ({authored_g})")
        check(hash_of(si.stdout) == authored_i and authored_i != plain120, f"cvar iterations 4 at tick 0 == a scene authored with 4 iterations ({authored_i})")
        late = session(scene, ["tick 60", "cvar physics.gravity_y -5", "tick 60"])
        check(late.returncode == 0 and hash_of(late.stdout.splitlines()[-1]) not in (plain120, authored_g), "cvar at tick 60 differs from both")
        queued = session(scene, ["tick 60", "cvar physics.gravity_y -5", "hash"])
        check(hash_of(queued.stdout.splitlines()[-1]) == hash_of(queued.stdout.splitlines()[0]), "a queued cvar does not touch the world before the next tick")
        for bad, why in (("physics.iterations 2.5", "not a whole number"), ("physics.iterations 65", "above the maximum"),
                         ("physics.gravity_y nan", "not"), ("physics.nope 1", "unknown variable")):
            r = session(scene, [f"cvar {bad}"])
            check(r.returncode == 1 and why in r.stderr and ".lines:1" in r.stderr, f"cvar {bad}: refused, names the line ({r.stderr.strip()})")

        # ---- reload at a tick boundary, and the failure path
        moved = with_row(scene, root / "moved.scene", "body.2.pos.x", "0.25")
        fresh = hash_of(core_run("run", str(moved), "60").stdout)
        rl = session(scene, ["tick 60", f"reload {moved}", "hash"])
        check(rl.returncode == 0 and hash_of(rl.stdout.splitlines()[-1]) == fresh, f"reload at tick 60 == the new scene run to tick 60 ({fresh})")
        broken = root / "broken.scene"
        broken.write_text(scene.read_text(encoding="utf-8").replace("solver.iters = 8", "solver.iters = eight"), encoding="utf-8")
        proc, port = session_client.start_server(core, scene)
        try:
            with session_client.Client(port) as c:
                before = c.ask("tick 60")
                bad = c.ask(f"reload {broken}")
                after = c.ask("hash")
                log = c.ask("log")
                more = c.ask("tick 60")
                c.ask("quit")
        finally:
            proc.kill() if proc.poll() is None else None
        check(bad.startswith("error: reload failed") and after == before and "reload failed" in log, f"a scene that does not load: error, old world kept, logged ({bad[:80]})")
        check(hash_of(more) == plain120, "...and the old world keeps running: tick 60 more == run 120")

        # ---- ludens watch: poll the file, reload at a tick boundary, survive a broken file
        wscene = root / "watched.scene"
        wscene.write_bytes(scene.read_bytes())
        proc, port = session_client.start_server(core, wscene)

        def edit(n: int) -> None:
            if n == 1:
                wscene.write_text(broken.read_text(encoding="utf-8"), encoding="utf-8")
            elif n == 3:
                wscene.write_text(moved.read_text(encoding="utf-8"), encoding="utf-8")
            if n in (1, 3):
                st = wscene.stat()
                os.utime(wscene, ns=(st.st_atime_ns, st.st_mtime_ns + n * 1_000_000_000))  # a distinct mtime on coarse clocks

        logs: list[str] = []
        try:
            with session_client.Client(port) as c:
                ok = session_client.watch(c, [wscene], interval=0.05, ticks_per_poll=20, polls=6, on_poll=edit, log=logs.append)
                final = c.ask("hash")
                c.ask("quit")
        finally:
            proc.kill() if proc.poll() is None else None
        want = hash_of(core_run("run", str(moved), "120").stdout)
        check(ok == 1 and sum("error" in l for l in logs) == 1, f"watch: one broken edit reported, one reload worked ({ok})")
        check(hash_of(final) == want, f"watch: after the reload at tick 60 and 60 more ticks == the new scene run 120 ({want})")

    print(f"session: {passed} / {passed + failed} checks")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
