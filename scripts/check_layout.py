#!/usr/bin/env python3
"""Directory-rule check for ludens-engine (issue #6, E1).

    python3 scripts/check_layout.py              # check the repo, exit 1 on a violation
    python3 scripts/check_layout.py --selftest   # inject one violation per rule, expect it reported

Rules (README "Rules"):
  R1  shell/ implements imports only: no editor / ui symbols, no path into editor/ or ui/, and the module
      exports it uses (shell/web/exports.d.ts) are the generic `app_*` entry points.
  R2  ui/ imports only the standard library, wgpu-mojo and itself. Never engine packages, app/ or editor/.
  R3  editor/ and ui/ hold Mojo and Markdown only (allowlist: .mojo, .md). Anything else, web files or
      Python or C, is a violation. If ui/ ever needs .wgsl files, add the suffix here with the decision.
      One exception: editor/web/ holds .mjs and .css, the editor panels a page draws (docs/editor-web.md).
  R4  editor/ built-ins (editor/builtin*.mojo) reach the rest of editor/ only through the extension API: they may
      import `editor.ext` (the registration traits) and `editor.state` (the `Editor` a command is handed), and no
      other editor module (not the entry points, the CLI core, the command facade or the scene text).
  R6  no module reaches into wgpu-mojo's private namespaces (`wgpu._ffi`, `wgpu._backend`, `wgpu._core`, ...): what the
      repo needs from wgpu-mojo is imported from the top-level `wgpu` package, which is its public surface. The
      private paths are free to change, and used to be imported at 76 places.
  R5  the renderer (RENDER_MODULES in app/) knows no game: from game/ it may import only RENDER_GAME_ALLOWED (what a
      game hands it: the draw items, the camera view, the 2D scene and atlases). A game, its HUD and its rules stay out
      of the renderer.
  R7  no module in app/, editor/ or ui/ imports a concrete game (a `game/<name>_mode.mojo`, e.g. `game.demo_mode`) except
      the shell that runs one (CONCRETE_GAME_IMPORTERS). The engine is independent of any one game: games live in their
      own repositories (ludens-playground) and reach the shell through `GameMode` (`game/mode.mojo`).
  R8  platform/ (the host-side seams, docs/platform.md) imports only the standard library and itself, and holds Mojo and
      Markdown only. A seam's backends are what the shell plugs in, so they know no engine, app, game, editor or UI, and
      the native ones build and test without the engine (`pixi run -e wasm test-transport`).
  R9  every import a native host implements (`w2c_env_<name>` in shell/native/*.c) is in shell/imports.allow, the list
      of what a game's wasm module may import (#23, scripts/play_policy.py, which reads the list for both): a host
      cannot grow the module's reach without the list saying why. The list's own rules (a reason per entry, no `os_*`
      name that runs, loads or installs) are checked too.
  R10 the built-in importers (editor/importers.mojo, editor/importer_*.mojo) are written only against the #18
      registration point (#12): from editor/ they import only `editor.ext` (the `Importer` trait and `ImporterRegistry`),
      `editor.json_lite`, `editor.importer_settings` and each other; every `struct <Name>Importer` conforms to `Importer` and is listed in the
      `BuiltinImporters` registry; and no module outside them calls a concrete importer (`GlbImporter().import_file(`):
      a file is imported through the registry (`BuiltinImporters.import_file`, `AssetDb.build[...]`), and a type list
      of importers anywhere in editor/ (`db.build[GlbImporter, ...]`) names exactly the registry's importers.
"""
import argparse
import fnmatch
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import play_policy  # noqa: E402  (R9 reads shell/imports.allow with the gate's parser)

HOST_IMPORT = re.compile(r"\bw2c_env_([A-Za-z0-9_]+)\s*\(")

UI_ALLOWED_IMPORTS = {"std", "wgpu", "ui"}
PLATFORM_ALLOWED_IMPORTS = {"std", "platform"}  # R8
BUILTIN_EDITOR_ALLOWED = {"editor.ext", "editor.state"}  # R4, see issue #18
IMPORTER_EDITOR_ALLOWED = {"editor.ext", "editor.json_lite", "editor.importer_settings"}  # R10, see issue #12; importer modules may also import each other
IMPORTER_STRUCT = re.compile(r"^struct\s+(\w+Importer)\b(?:\[[^\]]*\])?\s*(?:\(([^)]*)\))?\s*:", re.MULTILINE)
BUILTIN_REGISTRY = re.compile(r"^comptime\s+BuiltinImporters\s*=\s*ImporterRegistry\[([^\]]*)\]", re.MULTILINE)
IMPORTER_LIST = re.compile(r"\[(\s*\w+Importer\s*(?:,\s*\w+Importer\s*)*)\]")
DIRECT_IMPORTER_CALL = re.compile(r"\b(\w+Importer)\s*\(\s*\)\s*\.\s*import_file\s*\(")
EDITOR_PAGE_DIR, EDITOR_PAGE_SUFFIXES = "editor/web", {".mjs", ".css"}  # R3's exception
SHELL_SOURCE_SUFFIXES = {".ts", ".tsx", ".js", ".mjs", ".html", ".css", ".py"}
MOJO_ONLY_ALLOWED_SUFFIXES = {".mojo", ".md"}
RENDER_MODULES = {"render3d", "render_pass", "render_res", "primitive_pass", "mesh_pass", "mesh_data", "skin_draw",
                  "shadow_pass", "line_pass", "gpu_mesh", "material", "wgsl", "debug_view", "skin_blend"}  # R5: app/<name>.mojo
# what a game hands the renderer: draw items, the camera view, and its 2D scene and atlases (#191, game/scene2d.mojo), its lines (#314), its particles (#321), its photo of the surroundings (#313)
RENDER_GAME_ALLOWED = {"game.draw_item", "game.camera_view", "game.scene2d", "game.sprite_atlas", "game.lines", "game.particles", "game.env_map", "game.ktx2"}
CONCRETE_GAME = re.compile(r"^game\.\w+_mode$")  # R7: game.demo_mode; game.mode is the seam, not a game
CONCRETE_GAME_IMPORTERS = {"app/main.mojo", "app/shell_demo/shell_game.mojo", "app/game_parity.mojo", "app/frame_budget.mojo", "app/sim_main.mojo", "app/frame_pacing_demo.mojo"}  # the shell, the default build's game selector and the four scripted runners

PRIVATE_WGPU = re.compile(r"^\s*(?:from|import)\s+(wgpu\._[\w.]*)", re.MULTILINE)
EDITOR_SYMBOL = re.compile(r"\b(?:editor|ed|ui)_[A-Za-z0-9_]*")
EDITOR_PATH = re.compile(r"(?:^|[/'\"])(?:editor|ui)/")
IMPORT = re.compile(r"^\s*(?:from\s+([A-Za-z_][\w.]*)\s+import|import\s+([A-Za-z_][\w.]*))", re.MULTILINE)
EXPORT_NAME = re.compile(r"^\s+([A-Za-z_][\w]*)\(", re.MULTILINE)
GENERIC_EXPORT = re.compile(r"^app_[a-z0-9_]+$")


def files(root: Path, sub: str, suffixes: set[str] | None = None) -> list[Path]:
    base = root / sub
    if not base.is_dir():
        return []
    return sorted(p for p in base.rglob("*") if p.is_file() and (suffixes is None or p.suffix in suffixes))


def check(root: Path) -> list[str]:
    problems: list[str] = []

    # R1: shell/ is imports only.
    for p in files(root, "shell", SHELL_SOURCE_SUFFIXES):
        rel = p.relative_to(root)
        for n, line in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            m = EDITOR_SYMBOL.search(line)
            if m:
                problems.append(f"R1 {rel}:{n}: editor/ui symbol `{m.group(0)}` in a platform shell")
            if EDITOR_PATH.search(line):
                problems.append(f"R1 {rel}:{n}: path into editor/ or ui/ from a platform shell")
    for p in files(root, "shell", {".ts"}):
        if p.name == "exports.d.ts":
            for name in EXPORT_NAME.findall(p.read_text(encoding="utf-8")):
                if not GENERIC_EXPORT.match(name):
                    problems.append(f"R1 {p.relative_to(root)}: export `{name}` is not a generic app_* entry point")

    # R2: ui/ depends on std, wgpu and itself only.
    for p in files(root, "ui", {".mojo"}):
        text = p.read_text(encoding="utf-8")
        for m in IMPORT.finditer(text):
            mod = m.group(1) or m.group(2)
            top = mod.split(".")[0]
            if top not in UI_ALLOWED_IMPORTS:
                line = text.count("\n", 0, m.start()) + 1
                problems.append(f"R2 {p.relative_to(root)}:{line}: ui/ imports `{mod}` (allowed: {', '.join(sorted(UI_ALLOWED_IMPORTS))})")

    # R8: platform/ depends on std and itself only.
    for p in files(root, "platform", {".mojo"}):
        text = p.read_text(encoding="utf-8")
        for m in IMPORT.finditer(text):
            mod = m.group(1) or m.group(2)
            if mod.split(".")[0] not in PLATFORM_ALLOWED_IMPORTS:
                line = text.count("\n", 0, m.start()) + 1
                problems.append(f"R8 {p.relative_to(root)}:{line}: platform/ imports `{mod}` (allowed: {', '.join(sorted(PLATFORM_ALLOWED_IMPORTS))})")
    for p in files(root, "platform"):
        if not (p.name.startswith(".") or p.suffix in MOJO_ONLY_ALLOWED_SUFFIXES):
            problems.append(f"R8 {p.relative_to(root)}: platform/ holds Mojo and Markdown only, not `{p.suffix or p.name}`")

    # R3: editor/ and ui/ are Mojo.
    for sub in ("editor", "ui"):
        for p in files(root, sub):
            if p.name.startswith(".") or p.suffix in MOJO_ONLY_ALLOWED_SUFFIXES:
                continue
            if p.is_relative_to(root / EDITOR_PAGE_DIR) and p.suffix in EDITOR_PAGE_SUFFIXES:
                continue
            problems.append(f"R3 {p.relative_to(root)}: {sub}/ holds Mojo and Markdown only, not `{p.suffix or p.name}`")

    # R4: built-ins use the extension API only.
    for p in files(root, "editor", {".mojo"}):
        if not p.name.startswith("builtin"):
            continue
        text = p.read_text(encoding="utf-8")
        for m in IMPORT.finditer(text):
            mod = m.group(1) or m.group(2)
            if mod.split(".")[0] == "editor" and mod not in BUILTIN_EDITOR_ALLOWED:
                line = text.count("\n", 0, m.start()) + 1
                problems.append(f"R4 {p.relative_to(root)}:{line}: built-in imports `{mod}` (allowed from editor/: {', '.join(sorted(BUILTIN_EDITOR_ALLOWED))})")

    # R10: the built-in importers use the registration point only, and nothing calls one around the registry.
    importer_files = [p for p in files(root, "editor", {".mojo"}) if p.name == "importers.mojo" or p.name.startswith("importer_")]
    listed: set[str] = set()
    declared: list[tuple[Path, int, str]] = []
    for p in importer_files:
        text = p.read_text(encoding="utf-8")
        rel = p.relative_to(root)
        for m in IMPORT.finditer(text):
            mod = m.group(1) or m.group(2)
            if mod.split(".")[0] == "editor" and mod not in IMPORTER_EDITOR_ALLOWED and not re.match(r"^editor\.importers?(_\w+)?$", mod):
                line = text.count("\n", 0, m.start()) + 1
                problems.append(f"R10 {rel}:{line}: a built-in importer imports `{mod}` (allowed from editor/: {', '.join(sorted(IMPORTER_EDITOR_ALLOWED))})")
        for m in IMPORTER_STRUCT.finditer(text):
            line = text.count("\n", 0, m.start()) + 1
            traits = [t.strip() for t in (m.group(2) or "").split(",")]
            if "Importer" not in traits:
                problems.append(f"R10 {rel}:{line}: `{m.group(1)}` does not conform to the `Importer` trait (editor/ext.mojo)")
            declared.append((rel, line, m.group(1)))
        for m in BUILTIN_REGISTRY.finditer(text):
            listed |= {t.strip() for t in m.group(1).split(",") if t.strip()}
    for rel, line, name in declared:
        if name not in listed:
            problems.append(f"R10 {rel}:{line}: `{name}` is not in the `BuiltinImporters` registry")
    importer_set = set(importer_files)
    if listed:
        for p in files(root, "editor", {".mojo"}):
            if p in importer_set:
                continue
            text = p.read_text(encoding="utf-8")
            for m in IMPORTER_LIST.finditer(text):
                names = {t.strip() for t in m.group(1).split(",")}
                if names != listed:
                    line = text.count("\n", 0, m.start()) + 1
                    problems.append(f"R10 {p.relative_to(root)}:{line}: an importer list that is not `BuiltinImporters` (missing: {', '.join(sorted(listed - names)) or '-'}; extra: {', '.join(sorted(names - listed)) or '-'})")
    for sub in ("app", "editor", "game", "ui", "platform"):
        for p in files(root, sub, {".mojo"}):
            if p in importer_set:
                continue
            text = p.read_text(encoding="utf-8")
            for m in DIRECT_IMPORTER_CALL.finditer(text):
                line = text.count("\n", 0, m.start()) + 1
                problems.append(f"R10 {p.relative_to(root)}:{line}: calls `{m.group(1)}` directly; import through the registry (`BuiltinImporters.import_file`)")

    # R5: the renderer imports no game beyond what a game hands it.
    for p in files(root, "app", {".mojo"}):
        if p.stem not in RENDER_MODULES:
            continue
        text = p.read_text(encoding="utf-8")
        for m in IMPORT.finditer(text):
            mod = m.group(1) or m.group(2)
            if mod.split(".")[0] == "game" and mod not in RENDER_GAME_ALLOWED:
                line = text.count("\n", 0, m.start()) + 1
                problems.append(f"R5 {p.relative_to(root)}:{line}: the renderer imports `{mod}` (allowed from game/: {', '.join(sorted(RENDER_GAME_ALLOWED))})")

    # R7: no concrete game outside the shell that runs one.
    for sub in ("app", "editor", "ui"):
        for p in files(root, sub, {".mojo"}):
            rel = p.relative_to(root).as_posix()
            if rel in CONCRETE_GAME_IMPORTERS:
                continue
            text = p.read_text(encoding="utf-8")
            for m in IMPORT.finditer(text):
                mod = m.group(1) or m.group(2)
                if CONCRETE_GAME.match(mod):
                    line = text.count("\n", 0, m.start()) + 1
                    problems.append(f"R7 {rel}:{line}: imports the concrete game `{mod}` (only {', '.join(sorted(CONCRETE_GAME_IMPORTERS))} may)")

    # R9: what the native hosts implement is in the import list.
    allow_file = root / "shell/imports.allow"
    if allow_file.is_file():
        entries = play_policy.read_allow(allow_file)
        problems += [f"R9 {m}" for m in play_policy.check_allow_file(entries)]
        for p in files(root, "shell/native", {".c"}):
            for name in sorted(set(HOST_IMPORT.findall(p.read_text(encoding="utf-8", errors="replace")))):
                if not any(fnmatch.fnmatchcase(f"env.{name}", pat) for pat, _ in entries):
                    problems.append(f"R9 {p.relative_to(root)}: the host implements `{name}`, not in shell/imports.allow")

    # R6: only the public wgpu surface.
    for sub in ("app", "game", "editor", "ui", "platform", "tests", "scripts"):
        for p in files(root, sub, {".mojo"}):
            text = p.read_text(encoding="utf-8")
            for m in PRIVATE_WGPU.finditer(text):
                line = text.count("\n", 0, m.start()) + 1
                problems.append(f"R6 {p.relative_to(root)}:{line}: imports a private wgpu path (`{m.group(1)}`): import it from the top-level `wgpu` package")
    return problems


def selftest() -> int:
    ok = True

    def expect(name: str, tree: dict[str, str], want_rules: list[str]) -> None:
        nonlocal ok
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            for rel, text in tree.items():
                f = root / rel
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_text(text, encoding="utf-8")
            got = sorted(p.split()[0] for p in check(root))
        good = got == sorted(want_rules)
        ok &= good
        print(f"  [{'PASS' if good else 'FAIL'}] layout selftest - {name} {got}")

    clean = {
        "shell/web/app.ts": "const x = app.app_frame(1);\n",
        "shell/web/exports.d.ts": "export interface AppExports {\n  app_frame(app: bigint, dt: number): number;\n}\n",
        "ui/button.mojo": "from std.ffi import external_call\nfrom wgpu.device import Device\nfrom ui.text import Label\n",
        "editor/command.mojo": "from embed.world import EmbedWorld\n",
        "platform/transport_udp.mojo": "from std.ffi import external_call\nfrom platform.transport import Transport\n",
    }
    expect("clean tree", clean, [])
    expect("editor symbol in a shell", {**clean, "shell/web/panel.ts": "editor_open_panel();\n"}, ["R1"])
    expect("path into editor/ from a shell", {**clean, "shell/web/x.mjs": "import '../../editor/cmd.mojo';\n"}, ["R1"])
    expect("non-generic export", {**clean, "shell/web/exports.d.ts": "export interface AppExports {\n  app_frame(a: bigint): number;\n  inspect_body(a: bigint): number;\n}\n"}, ["R1"])
    expect("ui imports the engine", {**clean, "ui/bad.mojo": "from geometry.vec import Vec3\n"}, ["R2"])
    expect("ui imports editor", {**clean, "ui/bad.mojo": "import editor.command\n"}, ["R2"])
    expect("ui imports app", {**clean, "ui/bad.mojo": "from app.sim import Sim\n"}, ["R2"])
    expect("typescript inside editor", {**clean, "editor/panel.ts": "export {}\n"}, ["R3"])
    expect("the editor's page panels", {**clean, "editor/web/panel.mjs": "export {}\n", "editor/web/panel.css": "p {}\n"}, [])
    expect("python among the page panels", {**clean, "editor/web/x.py": "x = 1\n"}, ["R3"])
    expect("css beside the page panels", {**clean, "editor/panel.css": "p {}\n"}, ["R3"])
    expect("html inside ui", {**clean, "ui/index.html": "<html></html>\n"}, ["R3"])
    expect("python inside editor", {**clean, "editor/helper.py": "x = 1\n"}, ["R3"])
    expect("C inside ui", {**clean, "ui/glue.c": "int x;\n"}, ["R3"])
    expect("built-in uses the extension API", {**clean, "editor/builtin.mojo": "from editor.ext import Command\nfrom editor.state import Editor\nfrom embed.world import EmbedWorld\n"}, [])
    expect("built-in reaches into the entry points", {**clean, "editor/builtin.mojo": "from editor.entry import cli_run\n"}, ["R4"])
    expect("built-in imports the command facade", {**clean, "editor/builtin_panels.mojo": "import editor.command\n"}, ["R4"])
    expect("a non-built-in module may import editor internals", {**clean, "editor/entry.mojo": "from editor.command import Standard\n"}, [])
    expect("the renderer imports the draw items and the view", {**clean, "app/mesh_pass.mojo": "from game.draw_item import DrawItem\nfrom game.camera_view import View\n"}, [])
    expect("the renderer imports a game", {**clean, "app/render3d.mojo": "from game.demo_mode import DemoMode\n"}, ["R5", "R7"])
    expect("the renderer imports a HUD layout", {**clean, "app/skin_draw.mojo": "import game.hud_layout\n"}, ["R5"])
    expect("the shell may import the concrete game", {**clean, "app/main.mojo": "from game.demo_mode import DemoMode\n"}, [])
    expect("a non-shell app module may not", {**clean, "app/other.mojo": "from game.demo_mode import DemoMode\n"}, ["R7"])
    expect("the editor may not", {**clean, "editor/x.mojo": "from game.arena_mode import ArenaMode\n"}, ["R7"])
    expect("the seam is not a game", {**clean, "app/other.mojo": "from game.mode import GameMode\n"}, [])
    expect("the public wgpu package is fine", {**clean, "app/gpu_user.mojo": "from wgpu import null_opaque, WGPUTextureFormat\nfrom wgpu.device import Device\n"}, [])
    expect("a private wgpu path in app/", {**clean, "app/gpu_user.mojo": "from wgpu._ffi.nulls import null_opaque\n"}, ["R6"])
    expect("a private wgpu path in tests/", {**clean, "tests/t.mojo": "import wgpu._backend.wgpu_native.alloc_guard\n"}, ["R6"])
    expect("a private wgpu path in game/", {**clean, "game/x.mojo": "from wgpu._core.session import Session\n"}, ["R6"])
    expect("platform imports the engine", {**clean, "platform/x.mojo": "from embed.world import EmbedWorld\n"}, ["R8"])
    expect("platform imports app", {**clean, "platform/x.mojo": "import app.main\n"}, ["R8"])
    expect("platform imports ui", {**clean, "platform/x.mojo": "from ui.draw import DrawList\n"}, ["R8"])
    expect("C inside platform", {**clean, "platform/shim.c": "int x;\n"}, ["R8"])
    expect("a private wgpu path in platform/", {**clean, "platform/x.mojo": "from wgpu._ffi.nulls import null_opaque\n"}, ["R6", "R8"])
    allow = "env.os_poll  # results\nenv.wgpu*  # webgpu.h\n"
    expect("a host import in the list", {**clean, "shell/imports.allow": allow, "shell/native/h.c": "u64 w2c_env_os_poll(struct w2c_env* e) {}\n"}, [])
    expect("a host import outside the list", {**clean, "shell/imports.allow": allow, "shell/native/h.c": "u32 w2c_env_os_spawn(struct w2c_env* e) {}\n"}, ["R9"])
    expect("a list entry with no reason", {**clean, "shell/imports.allow": allow + "env.os_file_write\n"}, ["R9"])
    expect("a forbidden ability in the list", {**clean, "shell/imports.allow": allow + "env.os_exec  # no\n"}, ["R9"])
    imp = ("from editor.ext import Importer, ImporterRegistry\nfrom editor.json_lite import json_parse\nfrom geometry.vec import Real\n\n"
           "struct GlbImporter(Importer):\n    pass\n\n\nstruct WavImporter(Importer):\n    pass\n\n\n"
           "comptime BuiltinImporters = ImporterRegistry[GlbImporter, WavImporter]\n")
    expect("importers on the registration point", {**clean, "editor/importers.mojo": imp, "editor/core_main.mojo": "var b = BuiltinImporters.import_file(p, d)\n"}, [])
    expect("an importer reaches into the CLI core", {**clean, "editor/importers.mojo": imp + "from editor.core_main import run\n"}, ["R10"])
    expect("an importer imports the scene text", {**clean, "editor/importer_sim.mojo": "import editor.scene_text\n"}, ["R10"])
    expect("an importer without the trait", {**clean, "editor/importers.mojo": imp + "\nstruct ObjImporter(Movable):\n    pass\n"}, ["R10", "R10"])
    expect("an importer left out of the registry", {**clean, "editor/importers.mojo": imp + "\nstruct ObjImporter(Importer):\n    pass\n"}, ["R10"])
    expect("a generic importer struct", {**clean, "editor/importers.mojo": imp.replace("struct WavImporter(Importer)", "struct WavImporter[N: Int](Importer)")}, [])
    expect("an importer called around the registry", {**clean, "editor/importers.mojo": imp, "editor/core_main.mojo": "var b = GlbImporter().import_file(d, s)\n"}, ["R10"])
    expect("a direct call from app/, spaced out", {**clean, "editor/importers.mojo": imp, "app/x.mojo": "var b = WavImporter( ) . import_file(d, s)\n"}, ["R10"])
    expect("a build list equal to the registry", {**clean, "editor/importers.mojo": imp, "editor/core_main.mojo": "var log = db.build[WavImporter, GlbImporter](s^)\n"}, [])
    expect("a build list that misses an importer", {**clean, "editor/importers.mojo": imp, "editor/core_main.mojo": "var log = db.build[GlbImporter](s^)\n" + "var x = db.build[GlbImporter, WavImporter, ObjImporter](s^)\n"}, ["R10", "R10"])
    expect("the importer module may call its own", {**clean, "editor/importers.mojo": imp + "\ndef f():\n    _ = GlbImporter().import_file(d, s)\n"}, [])
    expect("markdown and a dotfile are fine", {**clean, "editor/NOTES.md": "# n\n", "ui/.gitkeep": "", "platform/NOTES.md": "# n\n"}, [])
    print(f"layout selftest: {'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--root", type=Path, default=ROOT)
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    problems = check(args.root)
    for p in problems:
        print(p)
    print(f"layout: {'FAIL' if problems else 'PASS'} ({len(problems)} problems)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
