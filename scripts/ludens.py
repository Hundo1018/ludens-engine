#!/usr/bin/env python3
"""ludens: the command line of the editor core (ludens-engine #11).

    ludens new <dir>                    create a project: ludens.toml + a demo scene
    ludens hash | list | check          the world hash, the bodies (index, handle, position), validate the scene
    ludens run <ticks> [-o OUT]         step the scene and print the world hash
    ludens cmd [-o OUT] <name> <args>   run one editor command on the scene, in place
    ludens script <file> [-o OUT]       run a file of commands (one per line, `#` comments, `undo`, `redo`)
    ludens import [FILE ...]            copy FILEs into the project's assets/, import every asset there (glTF, WAV)
    ludens pack [-o DIR]                the artifacts of the assets the scene names, by content hash, in DIR/assets
    ludens build --target web           build build/web (wasm64 module + JS + the scene's assets) and MANIFEST.sha256
    ludens capture <ticks> -o OUT.cap   record every tick;  ludens replay <file.cap>  verify it, naming the first bad frame
    ludens trace <ticks> -o OUT.json    step the scene with profiling spans on and write a Chrome trace (Perfetto) file
    ludens sheet <file>                 validate an event sheet (errors name the line and the event)
    ludens tune <table> <entry>.<field> <value> [...]   edit rows of a data table in place, checked by its schema
    ludens overlay <ticks> -o OUT.json  step the scene with the physics debug-draw on; prints the arrow count, writes the last frame as JSON
    ludens sim <mode> --seeds 1..1000 --ticks N --report FIELDS   run a game headless over many seeds and print a table

Everything runs in `ludens-core`, the native build of the editor's Mojo command layer, so what the GUI does is what
these do. Nothing is written when a command fails. Assets: scripts/asset_pack.py (#12, #15).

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
    return run_core("demo", str(d / "world.scene"))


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


def cmd_build(a) -> int:
    """`ludens build --target web`: the wasm64 module and the shell's JS assembled in build/web, with MANIFEST.sha256
    (one `sha256  size  path` line per file, sorted) so two builds of the same commit can be compared."""
    import hashlib
    if a.target != "web":
        print(f"ludens: build --target {a.target} is not implemented yet (web only); native needs the wgpu native libraries and an app entry (ludens-engine #15)", file=sys.stderr)
        return 2
    # --config release (the default) leaves the in-game console out (-D LUDENS_RELEASE, docs/console.md); debug keeps it
    env = {**os.environ, "LUDENS_CONFIG": a.config}
    rc = subprocess.run(["bash", str(ROOT / "scripts/build_wasm.sh")], cwd=ROOT, check=False, env=env).returncode
    if rc:
        return rc
    rc = subprocess.run([sys.executable, str(ROOT / "scripts/build_web.py")], cwd=ROOT, check=False).returncode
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
    lines = []
    total = 0
    for f in sorted((p for p in out.rglob("*") if p.is_file() and p.name != "MANIFEST.sha256"), key=lambda p: p.relative_to(out).as_posix()):  # by path string, so audio-LICENSE.txt sorts before audio/
        data = f.read_bytes()
        total += len(data)
        lines.append(f"{hashlib.sha256(data).hexdigest()}  {len(data)}  {f.relative_to(out).as_posix()}")
    (out / "MANIFEST.sha256").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"build: {len(lines)} files, {total} bytes in {out} (config {a.config}); manifest {out / 'MANIFEST.sha256'}")
    for l in lines:
        h, n, name = l.split("  ")
        print(f"  {int(n):>10}  {name}")
    return 0


def cmd_capture(a) -> int:
    return run_core("capture", scene_of(find_project(a.project)), str(a.ticks), a.output)


def cmd_replay(a) -> int:
    """Check a capture file against a re-simulation of the project's scene; exit 1 and name the first frame that differs."""
    return run_core("replay", scene_of(find_project(a.project)), a.capture)


def cmd_cmd(a) -> int:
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
    p = sp.add_parser("tune", help="edit rows of a data table, checked by its schema")
    p.add_argument("table")
    p.add_argument("rest", nargs="+", metavar="entry.field value")
    p.set_defaults(f=cmd_tune)
    p = sp.add_parser("run", help="step the scene")
    p.add_argument("ticks", type=int)
    p.add_argument("-o", "--output")
    p.set_defaults(f=cmd_run)
    p = sp.add_parser("import", help="copy files into the project's assets/ and import every asset there (glTF -> .lmesh, WAV -> .lsound)")
    p.add_argument("files", nargs="*")
    p.set_defaults(f=cmd_import)
    p = sp.add_parser("pack", help="put the artifacts of the assets the scene names into DIR/assets (default build/pack), named by hash")
    p.add_argument("-o", "--output")
    p.set_defaults(f=cmd_pack)
    p = sp.add_parser("build", help="build the game: --target web writes build/web (module, JS, the project's assets, manifest)")
    p.add_argument("--target", choices=["web", "native", "android"], default="web")
    p.add_argument("--config", choices=["debug", "release"], default="release")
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
    p = sp.add_parser("cmd", help="run one editor command (in place)")
    p.add_argument("-o", "--output")
    p.add_argument("rest", nargs=argparse.REMAINDER, metavar="name args")
    p.set_defaults(f=cmd_cmd)
    p = sp.add_parser("script", help="run a file of commands")
    p.add_argument("file")
    p.add_argument("-o", "--output")
    p.set_defaults(f=cmd_script)

    a = ap.parse_args()
    return a.f(a)


if __name__ == "__main__":
    sys.exit(main())
