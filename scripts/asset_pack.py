#!/usr/bin/env python3
"""Asset import and packing for the `ludens` command line (ludens-engine #11, #12, #15).

    ludens import [FILE ...]     copy FILEs into the project's asset directory, then import every asset there
    ludens bake                  import again what the `.import` settings changed; one line per mesh: its collision bake
    ludens pack [-o DIR]         put the artifacts of the assets the scene names into DIR/assets (default build/pack)

A project keeps its source assets in `assets/` (`assets = "..."` in ludens.toml) and the imported artifacts in
`.ludens/import/`: `assets.manifest` (one `path key artifact` line per asset, written by the editor core's asset
database, `editor/assets.mojo`) and one `<artifact sha256>.<kind>` file per artifact (`.lmesh` for glTF, `.lsound` for
WAV, `.mp3` / `.flac` kept compressed, `.cap` physics captures checked and kept, simulation caches (`.ldpc` point caches
kept, `.vdb` one float grid kept, `.abc` from any tool baked to world space; editor/importer_simcache.mojo), a game's
`.ltexture`, `.ktx2`, `.latlas`, `.ltilemap`, `.lcharacter`, `.lsound` and `.bin` files kept, `.lenv` for a `.hdr` panorama; the importers are `editor/importers.mojo`). The import runs in the editor core,
through the importer registration point of #18, so the CLI and a future asset browser panel import the same way. An
asset whose source and settings are unchanged is not imported again.

An asset's import settings are the text of `<source>.import` beside it (`assets/level.glb.import`: `key = value` lines,
the keys in the `editor/importers.mojo` docstring). They are part of the asset's key, so changing them imports that asset
again and nothing else; `ludens bake` is that import followed by a report of each mesh's collision bake.

A scene names the assets it uses with rows `asset.<name> = <path under the project>`. `pack` copies exactly those
artifacts, named by their hash, and writes `assets/index.txt` (`<name> <file> <bytes>` per line, in scene order); an
asset the scene does not name is not packed. `ludens build --target web` packs into build/web when it is run inside a
project. Every target loads the pack at start (#12): `.lmesh` through `app_load_mesh` (`GameMode.on_mesh`), `.lsound`, `.mp3`
and `.flac` through `app_load_audio` (shell/web/app.ts, shell/native/w2c_host.c `load_pack`, shell/native/w2c_android.c).

A store build (`ludens build --target android`) also needs the license of every asset it ships: the project lists them
in `assets/shipped.toml`, in the format of the engine's own list (scripts/third_party.py, #219) with `built` naming the
source path in the project (`assets/rock.glb`, or a glob `assets/*.glb`) and `license_file` a path in the project.
`pack_licenses` checks that each packed asset has an entry and writes the "Game assets" part of the notices."""
import hashlib
import shutil
import struct
import subprocess
import sys
import tomllib
from pathlib import Path

IMPORT_DIR = ".ludens/import"
MANIFEST = "assets.manifest"


def asset_dir(project: Path) -> Path:
    cfg = tomllib.loads((project / "ludens.toml").read_text(encoding="utf-8"))
    return project / str(cfg.get("assets", "assets"))


def extensions(core: Path) -> list[str]:
    out = subprocess.run([str(core), "importers"], capture_output=True, text=True, check=True).stdout
    return [e for e in out.split() if e]


def read_manifest(project: Path) -> dict[str, tuple[str, str]]:
    """source path -> (key, artifact hash or FAILED)."""
    m = project / IMPORT_DIR / MANIFEST
    out = {}
    if m.exists():
        for line in m.read_text(encoding="utf-8").splitlines():
            w = line.split()
            if len(w) == 3:
                out[w[0]] = (w[1], w[2])
    return out


def kind_of(path: str) -> str:
    p = path.lower()
    if p.endswith((".glb", ".gltf", ".fbx")):
        return "lmesh"
    if p.endswith(".wav"):
        return "lsound"
    if p.endswith(".mp3"):
        return "mp3"
    if p.endswith(".flac"):
        return "flac"
    if p.endswith(".cap"):
        return "cap"
    if p.endswith(".hdr"):
        return "lenv"
    if p.endswith((".ldpc", ".vdb", ".abc", ".ltexture", ".ktx2", ".latlas", ".ltilemap", ".lcharacter", ".lsound")):
        return p.rsplit(".", 1)[1]
    return "bin"


def settings_of(src: Path) -> bytes:
    """The bytes of the asset's `<source>.import` sidecar, or none."""
    side = src.with_name(src.name + ".import")
    return side.read_bytes() if side.is_file() else b""


def asset_key(src: Path) -> str:
    """editor/assets.mojo's key: sha256(source bytes, \\0, settings)."""
    return hashlib.sha256(src.read_bytes() + b"\0" + settings_of(src)).hexdigest()


def do_import(core: Path, project: Path, files: list[str]) -> int:
    src_dir = asset_dir(project)
    src_dir.mkdir(parents=True, exist_ok=True)
    exts = extensions(core)
    for f in files:
        p = Path(f)
        if not p.is_file():
            print(f"ludens: import: no file {p}", file=sys.stderr)
            return 1
        if p.suffix.lower().lstrip(".") not in exts:
            print(f"ludens: import: no importer for {p.name} (importers: {', '.join('.' + e for e in exts)})", file=sys.stderr)
            return 1
    for f in files:  # every file is checked before any is copied
        p = Path(f)
        dst = src_dir / p.name
        if p.resolve() != dst.resolve():
            shutil.copyfile(p, dst)
            print(f"copied {p} -> {dst.relative_to(project)}")
            side = p.with_name(p.name + ".import")
            if side.is_file():  # the settings travel with the source
                shutil.copyfile(side, dst.with_name(dst.name + ".import"))
                print(f"copied {side} -> {dst.relative_to(project)}.import")
    rel = sorted(q.relative_to(project).as_posix() for q in src_dir.rglob("*") if q.is_file() and q.suffix.lower().lstrip(".") in exts)
    out = project / IMPORT_DIR
    out.mkdir(parents=True, exist_ok=True)
    if not rel:
        (out / MANIFEST).write_text("", encoding="utf-8")
        print("import: 0 assets")
        return 0
    rc = subprocess.run([str(core), "import", str(out), str(project), *rel], check=False).returncode
    # drop artifact files no manifest line names (a source that changed or went away)
    keep = {f"{h}.{kind_of(p)}" for p, (_, h) in read_manifest(project).items() if h != "FAILED"}
    for f in out.iterdir():
        if f.name != MANIFEST and f.name not in keep:
            f.unlink()
    return rc


LMESH_HEADER = struct.Struct("<4s12I")  # editor/importers.mojo: LMSH, version, counts, bake report


def lmesh_header(data: bytes) -> dict:
    if len(data) < LMESH_HEADER.size or data[:4] != b"LMSH":
        raise ValueError("not an .lmesh")
    v = LMESH_HEADER.unpack_from(data)
    names = ("version", "verts", "tris", "normals", "col_verts", "col_tris", "welded", "degenerate", "duplicate", "flipped", "open_edges", "nonmanifold")
    return dict(zip(names, v[1:], strict=True))


def bake(core: Path, project: Path) -> int:
    """`ludens bake`: the incremental import (only assets whose bytes or `.import` settings changed are imported again),
    then one line per mesh asset with its collision bake, read from the `.lmesh` header."""
    rc = do_import(core, project, [])
    man = read_manifest(project)
    meshes = sorted(p for p in man if kind_of(p) == "lmesh")
    print(f"bake: {len(meshes)} mesh(es)")
    for path in meshes:
        key, h = man[path]
        side = settings_of(project / path).decode("utf-8", "replace")
        shown = "; ".join(line.split("#", 1)[0].strip() for line in side.splitlines() if line.split("#", 1)[0].strip()) or "defaults"
        if h == "FAILED":
            print(f"  {path}: FAILED ({shown})")
            continue
        m = lmesh_header((project / IMPORT_DIR / f"{h}.lmesh").read_bytes())
        print(f"  {path}: draw {m['tris']} tris / {m['verts']} verts -> collision {m['col_tris']} tris / {m['col_verts']} verts;"
              f" welded {m['welded']}, degenerate {m['degenerate']}, duplicate {m['duplicate']}, open edges {m['open_edges']},"
              f" non-manifold {m['nonmanifold']} ({shown})")
    return rc


def scene_assets(core: Path, scene: str) -> list[tuple[str, str]]:
    """(name, path) of the scene's asset rows, in file order."""
    r = subprocess.run([str(core), "assets", scene], capture_output=True, text=True, check=False)
    if r.returncode:
        raise SystemExit(r.stderr.strip() or f"ludens: cannot read the asset rows of {scene}")
    return [tuple(line.split(" ", 1)) for line in r.stdout.splitlines() if line]


def check_assets(core: Path, project: Path, scene: str) -> list[str]:
    """Errors for asset rows whose source is missing, not imported, failed, or changed since the import."""
    errors = []
    man = read_manifest(project)
    for name, path in scene_assets(core, scene):
        src = project / path
        if not src.is_file():
            errors.append(f"asset.{name}: no file {path}")
        elif path not in man:
            errors.append(f"asset.{name}: {path} is not imported (ludens import)")
        elif man[path][1] == "FAILED":
            errors.append(f"asset.{name}: the import of {path} failed (ludens import shows why)")
        elif not (project / IMPORT_DIR / f"{man[path][1]}.{kind_of(path)}").is_file():
            errors.append(f"asset.{name}: the artifact of {path} is missing (ludens import)")
        else:
            if asset_key(src) != man[path][0]:
                errors.append(f"asset.{name}: {path} changed since it was imported (its bytes or its .import settings; ludens import)")
    return errors


LICENSES = "assets/shipped.toml"  # under the project: the licenses of its assets, for a store build's notices


def pack_licenses(core: Path, project: Path, scene: str) -> tuple[list[str], str]:
    """(problems, notices text) for the assets the scene names: each needs an entry of the project's assets/shipped.toml
    whose `built` matches its source path. The text lists each as `pack/<file> (<source>)`, then each license once."""
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import third_party
    manifest = project / LICENSES
    entries, problems = third_party.load_assets(manifest)
    man = read_manifest(project)
    rows, used = [], []
    for _name, path in scene_assets(core, scene):
        fname = f"{man[path][1]}.{kind_of(path)}" if path in man else path
        e = third_party._match(entries, path)
        if e is None:
            problems.append(f"{path} (packed as pack/{fname}) has no license entry in {LICENSES}")
            continue
        rows.append(f"pack/{fname} ({path})\n  {e['what']}\n  License: {e['license']}\n  {e['copyright']}\n  Source: {e['source']}")
        if e["license_file"] not in used:
            used.append(e["license_file"])
    parts = [third_party.section("Game assets of this project", "\n\n".join(rows))] if rows else []
    for rel in used:
        parts.append(third_party.section(f"License text: {rel}", (project / rel).read_text(encoding="utf-8")))
    return problems, "\n".join(parts)


def pack(core: Path, project: Path, scene: str, out: Path) -> tuple[int, list[str]]:
    """Copy the named artifacts into out/assets. Returns (exit code, index lines)."""
    errors = check_assets(core, project, scene)
    if errors:
        for e in errors:
            print(f"ludens: pack: {e}", file=sys.stderr)
        return 1, []
    man = read_manifest(project)
    dst = out / "assets"
    shutil.rmtree(dst, ignore_errors=True)
    dst.mkdir(parents=True)
    index = []
    for name, path in scene_assets(core, scene):
        fname = f"{man[path][1]}.{kind_of(path)}"
        if not (dst / fname).exists():
            shutil.copyfile(project / IMPORT_DIR / fname, dst / fname)
        index.append(f"{name} {fname} {(dst / fname).stat().st_size}")
    (dst / "index.txt").write_text("".join(line + "\n" for line in index), encoding="utf-8")
    return 0, index
