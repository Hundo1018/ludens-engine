#!/usr/bin/env python3
"""ludens: the command line of the editor core (ludens-engine #11).

    ludens new <dir>                    create a project: ludens.toml + a demo scene, .gitattributes and .gitignore for
                                        the merge driver (set in git config when <dir> is in a git work tree)
    ludens hash | list | check          the world hash, the bodies (index, handle, position), validate the scene
    ludens run <ticks> [-o OUT]         step the scene and print the world hash
    ludens cmd [-o OUT] <name> <args>   run one editor command on the scene, in place
    ludens cmd --list                   every registered command and graph type, with its package (plugins.toml and the
                                        project's `plugins = [...]` manifests; a name registered twice fails naming both)
    ludens script <file> [-o OUT]       run a file of commands (one per line, `#` comments, `undo`, `redo`)
    ludens import [FILE ...]            copy FILEs into the project's assets/, import every asset there (glTF, WAV, MP3, FLAC,
                                        point caches, OpenVDB, Alembic)
    ludens preview FILE [-o PNG] [--frame N]   a simulation cache's summary and a picture of one frame
    ludens bake                         import again what `<asset>.import` settings changed; report each mesh's collision bake
    ludens pack [-o DIR]                the artifacts of the assets the scene names, by content hash, in DIR/assets
    ludens build --target web           build build/web (wasm64 module + JS + the scene's assets) and MANIFEST.sha256
    ludens build --target web --offline the same with a service worker that caches it (#204)
    ludens build --target native        build/native: the same module compiled by wasm2c + clang into a Linux x86-64
                                        executable (headless: docs/native-shell.md), the scene's assets, MANIFEST.sha256
    ludens build --target android       build/android/game: the player app (shell/android/, the same module through
                                        wasm2c) with the scene's assets as assets/pack/; release: the signed bundle
                                        (.aab, scripts/android_apk.py --aab, Play's checks), debug: the debug APK
    ludens capture <ticks> -o OUT.cap   record every tick;  ludens replay <file.cap>  verify it, naming the first bad frame
    ludens trace <ticks> -o OUT.json    step the scene with profiling spans on and write a Chrome trace (Perfetto) file
    ludens sheet <file>                 validate an event sheet (errors name the line and the event)
    ludens tune <table> <entry>.<field> <value> [...]   edit rows of a data table in place, checked by its schema
    ludens merge BASE OURS THEIRS [PATH]   three-way merge of a scene, table or schema key by key (the git merge driver
                                        `ludens new` installs; conflicts to PATH.conflicts); --install sets the driver
    ludens overlay <ticks> -o OUT.json  step the scene with the physics debug-draw on; prints the arrow count, writes the last frame as JSON
    ludens sim <mode> --seeds 1..1000 --ticks N --report FIELDS   run a game headless over many seeds and print a table
    ludens session <file>               run a file of session lines (tick, cmd, cvar, reload, ...) on one world
    ludens serve [--port P]             hold the scene in a running core and answer session lines over TCP
    ludens attach --port P [LINE ...]   send session lines to a running core (stdin when none are given)
    ludens watch [--ticks-per-poll K]   serve the scene and reload it at a tick boundary whenever the file changes
    ludens relay [--port P] [--ws-port W]   let `ludens attach --port P` drive a game in a browser opened with ?attach=ws://127.0.0.1:W
    ludens hotswap watch|test|timing    code hot swap of a wasm64 module: rebuild, hand the world over, keep the old one on failure

Everything runs in `ludens-core`, the native build of the editor's Mojo command layer, so what the GUI does is what
these do. Nothing is written when a command fails. Assets: scripts/asset_pack.py (#12, #15); sessions, attach
watch and hotswap are in docs/debug-tools.md.

The project is the nearest directory upward with a ludens.toml (`scene = "world.scene"` names the scene file);
`--project DIR` names it. `LUDENS_CORE` points at a core binary instead of building one."""
import argparse
import os
import subprocess
import sys
import json
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))


def core_path() -> Path:
    if "LUDENS_CORE" in os.environ:
        return Path(os.environ["LUDENS_CORE"])
    import build_core
    return build_core.core()


def run_core(*args: str) -> int:
    return subprocess.run([str(core_path()), *args], check=False).returncode


def find_project(explicit: str | None) -> Path:
    if explicit:
        d = Path(explicit).resolve()
        if not (d / "ludens.toml").exists():
            sys.exit(f"ludens: no ludens.toml in {d}")
        return d
    d = Path.cwd().resolve()
    for p in [d, *d.parents]:
        if (p / "ludens.toml").exists():
            return p
    sys.exit("ludens: no ludens.toml here or in a parent directory (ludens new <dir> makes a project)")


def scene_of(project: Path) -> str:
    cfg = tomllib.loads((project / "ludens.toml").read_text(encoding="utf-8"))
    return str(project / cfg.get("scene", "world.scene"))


def cmd_new(a) -> int:
    d = Path(a.dir)
    if (d / "ludens.toml").exists():
        sys.exit(f"ludens: {d} already has a ludens.toml")
    d.mkdir(parents=True, exist_ok=True)
    (d / "ludens.toml").write_text(f'name = "{d.resolve().name}"\nscene = "world.scene"\n', encoding="utf-8")
    rc = run_core("demo", str(d / "world.scene"))
    # the key-wise merge driver for scenes, tables and schemas (#125; docs/scene-format.md §5), and the files that are
    # not shared: editor state, the journal, a merge's conflict list
    import scene_merge
    add_lines(d / ".gitattributes", scene_merge.gitattributes_lines())
    add_lines(d / ".gitignore", ["*.user", "*.journal", "*.conflicts"])
    if subprocess.run(["git", "-C", str(d), "rev-parse", "--is-inside-work-tree"], capture_output=True, check=False).returncode == 0:
        scene_merge.install(d)
    else:
        print("ludens new: not a git work tree yet; after `git init` run `ludens merge --install` to set the merge driver")
    return rc


def add_lines(path: Path, lines: list[str]) -> None:
    """Append the lines `path` does not have yet."""
    old = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    new = [ln for ln in lines if ln not in old]
    if new:
        path.write_text("\n".join([*old, *new]) + "\n", encoding="utf-8")


def cmd_merge(a) -> int:
    """Three-way merge of a scene, table or schema, key by key (scripts/scene_merge.py)."""
    import scene_merge
    return scene_merge.command(a)


def cmd_run(a) -> int:
    extra = ["-o", a.output] if a.output else []
    return run_core("run", scene_of(find_project(a.project)), str(a.ticks), *extra)


def cmd_trace(a) -> int:
    """Step the scene with the engine's profiling spans on and write a Chrome Trace / Perfetto JSON file."""
    import build_core
    out = Path(a.output)
    rc = subprocess.run([str(build_core.core_trace()), "trace", scene_of(find_project(a.project)), str(a.ticks), str(out)], check=False).returncode
    if rc:
        return rc
    events = json.loads(out.read_text(encoding="utf-8"))
    names = sorted({e["name"] for e in events})
    print(f"trace: {len(events)} events, {len(names)} span names ({', '.join(names)}) -> {out}")
    return 0


def cmd_overlay(a) -> int:
    """Step the scene with the physics debug-draw compiled in: one arrow per contact point per step."""
    import build_core
    return subprocess.run([str(build_core.core_overlay()), "overlay", scene_of(find_project(a.project)), str(a.ticks), a.output], check=False).returncode


def cmd_sheet(a) -> int:
    """Validate an event sheet file (ludens-engine #24): parse errors name the line and the event."""
    return run_core("sheet", a.file)


def soft_project(explicit: str | None) -> Path | None:
    """The project, or None when there is none (ludens build works without one)."""
    if explicit:
        return find_project(explicit)
    d = Path.cwd().resolve()
    return next((p for p in [d, *d.parents] if (p / "ludens.toml").exists()), None)


def cmd_import(a) -> int:
    import asset_pack
    return asset_pack.do_import(core_path(), find_project(a.project), a.files)


def cmd_preview(a) -> int:
    """`ludens preview FILE`: a simulation cache's summary (frames, counts, bounds, a VDB file's grids, the Alembic
    objects not kept) and, with -o, a PNG of one frame (top and front view). Reads `FILE.import` like the import."""
    args = [str(core_path()), "preview", a.file]
    if a.output or a.frame:
        args.append(a.output or os.devnull)
    if a.frame:
        args.append(str(a.frame))
    return subprocess.run(args, check=False).returncode


def cmd_bake(a) -> int:
    import asset_pack
    return asset_pack.bake(core_path(), find_project(a.project))


def cmd_pack(a) -> int:
    import asset_pack
    project = find_project(a.project)
    out = Path(a.output) if a.output else project / "build/pack"
    rc, index = asset_pack.pack(core_path(), project, scene_of(project), out)
    if rc == 0:
        print(f"pack: {len(index)} asset(s) -> {out / 'assets'}")
        for line in index:
            print("  " + line)
    return rc


def write_manifest(out: Path) -> tuple[list[str], int]:
    """MANIFEST.sha256: one `sha256  size  path` line per file under out, sorted by path string (so audio-LICENSE.txt
    sorts before audio/). Returns the lines and the total size."""
    import hashlib
    lines = []
    total = 0
    for f in sorted((p for p in out.rglob("*") if p.is_file() and p.name != "MANIFEST.sha256"), key=lambda p: p.relative_to(out).as_posix()):
        data = f.read_bytes()
        total += len(data)
        lines.append(f"{hashlib.sha256(data).hexdigest()}  {len(data)}  {f.relative_to(out).as_posix()}")
    (out / "MANIFEST.sha256").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return lines, total


def build_native_exe(out: Path) -> bool:
    """build/app.wasm through wasm2c and clang (scripts/w2c_host.py, the Linux probe of docs/native-shell.md) into
    out/app_native; the C and objects stay in build/w2c/native. Headless: no window and no GPU yet, the wgpu imports are
    stubs, as in node without navigator.gpu. `out/app_native [N]` runs the scripted 240 frames, then N more."""
    import shutil
    import w2c_host
    work = ROOT / "build/w2c/native"
    info = w2c_host.build(ROOT / "build/app.wasm", False, out=work)
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    shutil.copy2(work / "app_native", out / "app_native")
    print(f"build: wasm2c {info['wasm2c_s']:.1f} s, clang {info['clang_module_s']:.1f} s, {info['wasm_bytes']} wasm bytes -> "
          f"{info['exe_bytes']} executable bytes, {len(info['stubbed_imports'])} of {info['imports']} imports stubbed")
    return True


def zip_members(path: Path, prefix: str) -> dict[str, str]:
    """name under prefix -> sha256 of the member, for the files of a zip (an APK or an app bundle) under prefix."""
    import hashlib
    import zipfile
    with zipfile.ZipFile(path) as z:
        return {n[len(prefix):]: hashlib.sha256(z.read(n)).hexdigest() for n in z.namelist() if n.startswith(prefix) and not n.endswith("/")}


def build_android(a) -> int:
    """`ludens build --target android`: the scene's assets packed into build/android/game/assets (as for web and native),
    then scripts/android_apk.py builds the player app with them as assets/pack/: release, the signed bundle (--aab: R8, the
    upload key or a throwaway test key, bundletool validate, Play's policy checks); debug, the debug APK. The packed files
    in the app are checked byte for byte against the pack, so the three targets ship the same asset bytes. LUDENS_ANDROID_ARGS
    adds options of android_apk.py (Play Games project id, run-time permissions, version code and name)."""
    import hashlib
    import shutil
    out = ROOT / "build/android/game"
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    project = soft_project(a.project)
    pack_dir = None
    if project is not None:
        import asset_pack
        rc, index = asset_pack.pack(core_path(), project, scene_of(project), out)
        if rc:
            return rc
        pack_dir = out / "assets"
        print(f"build: packed {len(index)} asset(s) of {project}")
        # A store build ships the licenses of the game's own assets too (assets/shipped.toml of the project)
        problems, text = asset_pack.pack_licenses(core_path(), project, scene_of(project))
        if problems:
            for e in problems:
                print(f"ludens: build: {e}", file=sys.stderr)
            return 1
        notices = ROOT / "build/android/pack_notices.txt"
        notices.write_text(text, encoding="utf-8")
    cmd = [sys.executable, str(ROOT / "scripts/android_apk.py")] + (["--pack", str(pack_dir), "--pack-notices", str(notices)] if pack_dir else []) + (["--aab"] if a.config == "release" else [])
    import shlex
    cmd += shlex.split(os.environ.get("LUDENS_ANDROID_ARGS", ""))  # e.g. --games-app-id N --permissions location_precise
    rc = subprocess.run(cmd, cwd=ROOT, check=False).returncode
    if rc:
        return rc
    app, prefix = (ROOT / "build/android/ludens-release.aab", "base/assets/pack/") if a.config == "release" else (ROOT / "build/android/ludens-debug.apk", "assets/pack/")
    shutil.copy(app, out / app.name)
    if pack_dir is not None:
        want = {f.relative_to(pack_dir).as_posix(): hashlib.sha256(f.read_bytes()).hexdigest() for f in pack_dir.rglob("*") if f.is_file()}
        got = zip_members(out / app.name, prefix)
        if got != want:
            print(f"ludens: build: {app.name} {prefix} differs from the pack: missing {sorted(set(want) - set(got))}, "
                  f"extra {sorted(set(got) - set(want))}, changed {sorted(k for k in want if k in got and got[k] != want[k])}", file=sys.stderr)
            return 1
        print(f"build: {app.name} {prefix} holds the {len(want)} packed file(s), byte for byte")
    lines, total = write_manifest(out)
    print(f"build: {len(lines)} files, {total} bytes in {out} (target android, config {a.config}); manifest {out / 'MANIFEST.sha256'}")
    for l in lines:
        h, n, name = l.split("  ")
        print(f"  {int(n):>10}  {name}")
    return 0


def cmd_build(a) -> int:
    """`ludens build --target web`: the wasm64 module and the shell's JS assembled in build/web, with MANIFEST.sha256
    (one `sha256  size  path` line per file, sorted) so two builds of the same commit can be compared."""
    if a.target != "web" and a.offline:
        print("ludens: build: --offline is for --target web", file=sys.stderr)
        return 2
    # --config release (the default) leaves the in-game console out (-D LUDENS_RELEASE, docs/console.md); debug keeps it
    env = {**os.environ, "LUDENS_CONFIG": a.config}
    rc = subprocess.run(["bash", str(ROOT / "scripts/build_wasm.sh")], cwd=ROOT, check=False, env=env).returncode
    if rc:
        return rc
    if a.target == "android":
        return build_android(a)
    if a.target == "native":
        out = ROOT / "build/native"
        if not build_native_exe(out):
            return 1
    else:
        rc = subprocess.run([sys.executable, str(ROOT / "scripts/build_web.py"), *(["--offline"] if a.offline else [])], cwd=ROOT, check=False).returncode
        if rc:
            return rc
        out = ROOT / "build/web"
    project = soft_project(a.project)
    if project is not None:  # the project's scene names the assets that go in (scripts/asset_pack.py)
        import asset_pack
        rc, index = asset_pack.pack(core_path(), project, scene_of(project), out)
        if rc:
            return rc
        print(f"build: packed {len(index)} asset(s) of {project}")
        if a.target == "web" and (project / "mods").is_dir():
            import build_mod
            print(f"build: {len(build_mod.pack(project / 'mods', out / 'mods'))} mod(s) of {project}")
        if a.offline:  # the worker's file list and version must cover the packed assets too
            sys.path.insert(0, str(ROOT / "scripts"))
            import offline_sw
            offline_sw.write(out)
    lines, total = write_manifest(out)
    print(f"build: {len(lines)} files, {total} bytes in {out} (target {a.target}, config {a.config}); manifest {out / 'MANIFEST.sha256'}")
    for l in lines:
        h, n, name = l.split("  ")
        print(f"  {int(n):>10}  {name}")
    return 0


def cmd_capture(a) -> int:
    return run_core("capture", scene_of(find_project(a.project)), str(a.ticks), a.output)


def cmd_replay(a) -> int:
    """Check a capture file against a re-simulation of the project's scene; exit 1 and name the first frame that differs."""
    return run_core("replay", scene_of(find_project(a.project)), a.capture)


def cmd_list(a) -> int:
    """`ludens cmd --list`: the registrations of plugins.toml (the built-ins, as compiled into ludens-core) and of the
    project's plugin manifests (ludens.toml `plugins = [...]`), in registration order (#18)."""
    import plugins
    project = find_project(a.project)
    linked = {(p, n) for p, n, _ in plugins.core_registry(core_path())}
    lines, errors = plugins.listing([ROOT / "plugins.toml", *plugins.project_manifests(project)], linked)
    print("\n".join(lines))
    for e in errors:
        print(f"ludens: {e}", file=sys.stderr)
    return 1 if errors else 0


def cmd_cmd(a) -> int:
    if a.list:
        return cmd_list(a)
    rest = a.rest[1:] if a.rest[:1] == ["--"] else a.rest
    if not rest:
        sys.exit("ludens: cmd needs a command name")
    extra = ["-o", a.output] if a.output else []
    return run_core("cmd", scene_of(find_project(a.project)), *extra, "--", *rest)


def cmd_script(a) -> int:
    extra = ["-o", a.output] if a.output else []
    return run_core("script", scene_of(find_project(a.project)), a.file, *extra)


def table_files(project: Path) -> list[tuple[Path, Path]]:
    """(schema, table) of every `<name>.table` with a `<name>.schema` beside it under the project's table directory
    (`tables = "data"` in ludens.toml; default `data`). A table with no schema is an error `ludens check` reports."""
    cfg = tomllib.loads((project / "ludens.toml").read_text(encoding="utf-8"))
    d = project / str(cfg.get("tables", "data"))
    return [(t.with_suffix(".schema"), t) for t in sorted(d.rglob("*.table"))] if d.is_dir() else []


def cmd_check(a) -> int:
    """The scene, then the project's data tables (docs/data-tables.md): kind, range, required fields and references."""
    project = find_project(a.project)
    rc = run_core("check", scene_of(project))
    # a merge left conflicts (#125): the file holds ours' value of each until the person resolves it
    for c in sorted(project.rglob("*.conflicts")):
        if "build" in c.relative_to(project).parts[:1]:
            continue
        print(f"ludens: {c.relative_to(project)}: unresolved merge conflicts; fix the file it names, then delete it", file=sys.stderr)
        rc = 1
    import asset_pack
    for e in asset_pack.check_assets(core_path(), project, scene_of(project)):
        print(f"ludens: {e}", file=sys.stderr)
        rc = 1
    pairs = table_files(project)
    for schema, table in pairs:
        if not schema.exists():
            print(f"ludens: {table}: no schema {schema.name} beside it", file=sys.stderr)
            rc = 1
    pairs = [(s, t) for s, t in pairs if s.exists()]
    if pairs:
        rc |= run_core("tables", *[str(p) for pair in pairs for p in pair])
    return 1 if rc else 0


def cmd_tune(a) -> int:
    """Set rows of a data table: `ludens tune data/weapons.table sword.damage 14`. The value is checked against the
    table's schema and only the changed rows of the file are rewritten."""
    table = Path(a.table)
    if len(a.rest) < 2 or len(a.rest) % 2:
        sys.exit("ludens: tune needs <entry>.<field> <value> pairs")
    return run_core("tune", str(table.with_suffix(".schema")), str(table), *a.rest)


def cmd_sim(a) -> int:
    """Batch runs of a game over seeds (ludens-engine #115); the options are scripts/sim_batch.py's."""
    import sim_batch
    return sim_batch.main(a.rest)


def cmd_hotswap(a) -> int:
    """Code hot swap (ludens-engine #14); the options are scripts/hotswap.py's."""
    import hotswap
    return hotswap.main(a.rest)


def cmd_session(a) -> int:
    """Session lines on one world, in this process (editor/core_main.mojo `Session`); an error names the line."""
    return run_core("session", scene_of(find_project(a.project)), a.file)


def cmd_serve(a) -> int:
    """`ludens-core serve`: the scene in a running core that answers session lines from one TCP peer at a time."""
    return run_core("serve", scene_of(find_project(a.project)), str(a.port))


def cmd_attach(a) -> int:
    """Send session lines to a running core (`ludens serve` / `ludens watch`) and print each reply; exit 1 if any
    line was refused."""
    import session_client
    lines = [" ".join(a.lines)] if a.lines else [l.strip() for l in sys.stdin if l.strip() and not l.startswith("#")]
    bad = 0
    with session_client.Client(a.port, a.host) as c:
        for line in lines:
            reply = c.ask(line)
            print(reply)
            bad += reply.startswith("error")
    return 1 if bad else 0


def cmd_relay(a) -> int:
    """Relay between a game in a browser (`?attach=ws://127.0.0.1:<ws port>`) and `ludens attach --port <port>`
    (scripts/attach_relay.py): the same session lines, answered by the game (shell/web/attach.mjs)."""
    import attach_relay
    return attach_relay.main(["--port", str(a.port), "--ws-port", str(a.ws_port), "--wait", str(a.wait)])


def cmd_watch(a) -> int:
    """Serve the project's scene and send `reload` whenever the scene file changes (polled mtime). A file that does
    not load is reported and the old world keeps running. Prints the port, so `ludens attach` can drive it too."""
    import session_client
    scene = Path(scene_of(find_project(a.project)))
    proc, port = session_client.start_server(core_path(), scene, a.port)
    print(f"watch: {scene} on port {port} (Ctrl-C ends)", flush=True)
    try:
        with session_client.Client(port) as c:
            session_client.watch(c, [scene], interval=a.interval, ticks_per_poll=a.ticks_per_poll, polls=a.polls)
            c.ask("quit")
    except KeyboardInterrupt:
        pass
    finally:
        proc.kill() if proc.poll() is None else None
    return 0


def simple(sub: str):
    return lambda a: run_core(sub, scene_of(find_project(a.project)))


def main() -> int:
    ap = argparse.ArgumentParser(prog="ludens", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--project", help="project directory (default: the nearest ludens.toml upward)")
    sp = ap.add_subparsers(dest="sub", required=True)

    p = sp.add_parser("new", help="create a project")
    p.add_argument("dir")
    p.set_defaults(f=cmd_new)
    for name in ("hash", "list"):
        p = sp.add_parser(name, help=f"{name} of the project's scene")
        p.set_defaults(f=simple(name))
    p = sp.add_parser("check", help="validate the project's scene and data tables")
    p.set_defaults(f=cmd_check)
    p = sp.add_parser("merge", help="three-way merge of a scene, data table or schema key by key (the git merge driver: ludens merge %%O %%A %%B %%P; --install sets it)")
    import scene_merge
    scene_merge.add_arguments(p)
    p.set_defaults(f=cmd_merge)
    p = sp.add_parser("tune", help="edit rows of a data table, checked by its schema")
    p.add_argument("table")
    p.add_argument("rest", nargs="+", metavar="entry.field value")
    p.set_defaults(f=cmd_tune)
    p = sp.add_parser("run", help="step the scene")
    p.add_argument("ticks", type=int)
    p.add_argument("-o", "--output")
    p.set_defaults(f=cmd_run)
    p = sp.add_parser("import", help="copy files into the project's assets/ and import every asset there (glTF -> .lmesh, WAV -> .lsound, MP3 / FLAC checked and kept, .ldpc / .vdb / .abc simulation caches, .hdr panorama -> .lenv, .ltexture / .ktx2 / .latlas / .ltilemap / .lcharacter / .lsound / .bin kept for the game)")
    p.add_argument("files", nargs="*")
    p.set_defaults(f=cmd_import)
    p = sp.add_parser("preview", help="summary of a simulation cache (.ldpc, .vdb, .abc) and, with -o, a PNG of one frame")
    p.add_argument("file")
    p.add_argument("-o", "--output")
    p.add_argument("--frame", type=int, default=0)
    p.set_defaults(f=cmd_preview)
    p = sp.add_parser("bake", help="import again the assets whose bytes or `<asset>.import` settings changed; one line per mesh with its collision bake")
    p.set_defaults(f=cmd_bake)
    p = sp.add_parser("pack", help="put the artifacts of the assets the scene names into DIR/assets (default build/pack), named by hash")
    p.add_argument("-o", "--output")
    p.set_defaults(f=cmd_pack)
    p = sp.add_parser("build", help="build the game: --target web writes build/web (module, JS, the project's assets, manifest); --target native writes build/native (a Linux executable through wasm2c, the assets, manifest); --target android writes build/android/game (the signed bundle or debug APK with the assets as assets/pack/, the assets, manifest)")
    p.add_argument("--target", choices=["web", "native", "android"], default="web")
    p.add_argument("--config", choices=["debug", "release"], default="release")
    p.add_argument("--offline", action="store_true", help="add a service worker that caches the site, so it reloads offline (#204)")
    p.set_defaults(f=cmd_build)
    p = sp.add_parser("capture", help="step the scene and record every tick to a capture file")
    p.add_argument("ticks", type=int)
    p.add_argument("-o", "--output", required=True)
    p.set_defaults(f=cmd_capture)
    p = sp.add_parser("replay", help="verify a capture file against a re-simulation; names the first frame that differs")
    p.add_argument("capture")
    p.set_defaults(f=cmd_replay)
    p = sp.add_parser("trace", help="step the scene and write a Chrome trace (Perfetto) JSON")
    p.add_argument("ticks", type=int)
    p.add_argument("-o", "--output", required=True)
    p.set_defaults(f=cmd_trace)
    p = sp.add_parser("overlay", help="step the scene with the physics debug-draw on; write the last frame's arrows as JSON")
    p.add_argument("ticks", type=int)
    p.add_argument("-o", "--output", required=True)
    p.set_defaults(f=cmd_overlay)
    p = sp.add_parser("sheet", help="validate an event sheet file")
    p.add_argument("file")
    p.set_defaults(f=cmd_sheet)
    p = sp.add_parser("sim", help="run a game headless over many seeds and print a table (ludens sim -h for the options)")
    p.add_argument("rest", nargs=argparse.REMAINDER, metavar="mode --seeds A..B --ticks N --report FIELDS")
    p.set_defaults(f=cmd_sim)
    p = sp.add_parser("hotswap", help="code hot swap of a wasm64 module (ludens hotswap -h for the options)")
    p.add_argument("rest", nargs=argparse.REMAINDER, metavar="watch|test|timing ...")
    p.set_defaults(f=cmd_hotswap)
    p = sp.add_parser("cmd", help="run one editor command (in place)")
    p.add_argument("-o", "--output")
    p.add_argument("--list", action="store_true", help="list every registered command and graph type with its package")
    p.add_argument("rest", nargs=argparse.REMAINDER, metavar="name args")
    p.set_defaults(f=cmd_cmd)
    p = sp.add_parser("script", help="run a file of commands")
    p.add_argument("file")
    p.add_argument("-o", "--output")
    p.set_defaults(f=cmd_script)

    p = sp.add_parser("session", help="run a file of session lines (tick, hash, cmd, undo, cvar, reload, save, log) on one world")
    p.add_argument("file")
    p.set_defaults(f=cmd_session)
    p = sp.add_parser("serve", help="hold the scene in a running core that answers session lines over TCP (127.0.0.1)")
    p.add_argument("--port", type=int, default=0, help="0: the OS picks one (printed as `listening <port>`)")
    p.set_defaults(f=cmd_serve)
    p = sp.add_parser("attach", help="send session lines to a running core and print the replies")
    p.add_argument("--port", type=int, required=True)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("lines", nargs="*", metavar="LINE", help="one session line (words); none: read lines from stdin")
    p.set_defaults(f=cmd_attach)
    p = sp.add_parser("relay", help="relay session lines from `ludens attach` to a game in a browser (WebSocket, ?attach=)")
    p.add_argument("--port", type=int, default=0, help="TCP port for `ludens attach` (0: any; printed as `listening <port> ws <ws port>`)")
    p.add_argument("--ws-port", type=int, default=0, help="WebSocket port the page opens with ?attach=ws://127.0.0.1:<ws port>")
    p.add_argument("--wait", type=float, default=30.0, help="seconds a line waits for a page to connect")
    p.set_defaults(f=cmd_relay)
    p = sp.add_parser("watch", help="serve the scene and reload it at a tick boundary whenever the file changes")
    p.add_argument("--port", type=int, default=0)
    p.add_argument("--interval", type=float, default=0.25, help="seconds between polls")
    p.add_argument("--ticks-per-poll", type=int, default=0, help="advance the world this many ticks per poll")
    p.add_argument("--polls", type=int, default=None, help="stop after this many polls (default: run until Ctrl-C)")
    p.set_defaults(f=cmd_watch)

    a = ap.parse_args()
    return a.f(a)


if __name__ == "__main__":
    sys.exit(main())
