#!/usr/bin/env python3
"""Assemble build/web: the wasm module, the shell's JS (TS stripped with node), and the shared host files.

    build_web.py [--offline]    --offline adds the service worker that caches the build (scripts/offline_sw.py, #204)
    build_web.py --editor       build/editor-web: the same shell around build/editor.wasm, the editor module (#10), with no
                                music (`pixi run -e wasm build-editor-web`)"""
import shutil
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build/web"
EDITOR_OUT = ROOT / "build/editor-web"
WGPU = ROOT / "build/deps/wgpu-mojo"
MA = ROOT / "build/deps/miniaudio-mojo"
STRIP = "import {stripTypeScriptTypes as s} from 'node:module';import fs from 'node:fs';" \
        "fs.writeFileSync(process.argv[2], s(fs.readFileSync(process.argv[1], 'utf8')))"


def main() -> None:
    offline = "--offline" in sys.argv[1:]
    editor = "--editor" in sys.argv[1:]
    out = EDITOR_OUT if editor else OUT
    subprocess.run([sys.executable, str(ROOT / "scripts/gen_exports.py"), "--check"], check=True)
    build(out, ROOT / ("build/editor.wasm" if editor else "build/app.wasm"), music=not editor, offline=offline)


def build(OUT: Path, module: Path, *, music: bool, offline: bool) -> None:  # noqa: N803 (the name the steps below use)
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    shutil.copy(module, OUT / "app.wasm")  # the shell loads ./app.wasm whatever game the module holds
    for f in ("index.html", "worklet.js", "net_host.mjs", "os_host.mjs", "device_host.mjs", "crash_host.mjs", "telemetry_host.mjs", "game_hook.mjs", "attach.mjs", "view_refs.mjs",
              "services_fake.mjs", "web_services.mjs", "mods_page.mjs", "mod_host.mjs", "mod_meter.mjs"):
        shutil.copy(ROOT / "shell/web" / f, OUT / f)
    shutil.copy(ludens_wasm_rt.HOST_MJS, OUT / "host.mjs")
    for f in ("webgpu_host.mjs", "webgpu_impl.mjs", "webgpu_runtime.mjs", "webgpu_layout.json"):
        shutil.copy(WGPU / "web" / f, OUT / f)
    shutil.copy(ROOT / "shell/web/pixel_tolerance.json", OUT / "pixel_tolerance.json")
    # #215: icons and the web app manifest (scripts/assets/make_icons.py writes them)
    shutil.copytree(ROOT / "shell/web/icons", OUT / "icons", dirs_exist_ok=True)
    for f in ("favicon.ico", "manifest.webmanifest"):
        shutil.copy(ROOT / "shell/web" / f, OUT / f)
    native_px = ROOT / "build/pixels_native.rgba"
    if native_px.exists():  # the native reference for ?selftest=parity (scripts/parity_pixels_native.py)
        shutil.copy(native_px, OUT / "pixels_native.rgba")
    native_particles = ROOT / "build/particles_native.rgba"
    if native_particles.exists():  # #121: the native particle frame (scripts/parity_pixels_native.py)
        shutil.copy(native_particles, OUT / "particles_native.rgba")
    for name in ("post_fx_native.rgba", "post_fx_msaa_native.rgba", "tier2_native.rgba", "sprites_native.rgba", "hud_native.rgba"):  # #139 picture effects, #140 tier 2, #191 2D, #210 HUD images
        if (ROOT / "build" / name).exists():
            shutil.copy(ROOT / "build" / name, OUT / name)
    for f in sorted((ROOT / "build/tier3_native").glob("tier3_*.rgba")):  # #141: one native frame per tier 3 scene
        shutil.copy(f, OUT / f.name.replace(".rgba", "_native.rgba"))
    shutil.copy(ROOT / "assets/fonts/NotoSansTC-Regular-24.lfont", OUT / "font.lfont")  # the HUD's SDF font (#116)
    sys.path.insert(0, str(ROOT / "scripts"))
    import check_font_asset
    check_font_asset.write_built_license(OUT)  # the OFL requires the license and copyright with every copy
    import check_audio_asset
    if module.name == "editor.wasm":  # the panels the page draws (docs/editor-web.md) and the scene ?scenefile=hall.scene opens
        links = '<link rel="stylesheet" href="./panel.css">\n<link rel="modulepreload" id="page-panel" href="./panel.mjs">\n'  # shell/web/app.ts imports what #page-panel names
        for f in sorted((ROOT / "editor/web").iterdir()):
            shutil.copy(f, OUT / f.name)
            if f.suffix == ".mjs" and f.name != "panel.mjs":
                links += f'<link rel="modulepreload" href="./{f.name}">\n'
        page = OUT / "index.html"
        page.write_text(page.read_text().replace("<style>", links + "<style>", 1))
        import editor_hall
        editor_hall.write_scene(OUT / "hall.scene")
    if music:
        check_audio_asset.copy_to_build(OUT)  # the music (#120) and audio-LICENSE.txt
    shutil.copy(WGPU / "scripts/webgpu_enum_strings.json", OUT / "webgpu_enum_strings.json")
    shutil.copy(MA / "web/miniaudio_host.mjs", OUT / "miniaudio_host.mjs")
    for ts, js in (("app.ts", "app.js"), ("keys.ts", "keys.js"), ("unsupported.ts", "unsupported.js"), ("record.ts", "record.js"), ("pad.ts", "pad.js"),
                   ("vpad.ts", "vpad.js"), ("vpad_view.ts", "vpad_view.js"), ("bug_view.ts", "bug_view.js")):
        subprocess.run(["node", "--input-type=module", "-e", STRIP, str(ROOT / "shell/web" / ts), str(OUT / js)], check=True)
    import third_party
    third_party.write("editor" if module.name == "editor.wasm" else "web", OUT)  # licenses of everything compiled or copied into the site (docs/third-party.md)
    problems = check_font_asset.check_built(OUT) + (check_audio_asset.check_built(OUT) if music else []) + third_party.check_built(OUT) + third_party.check_assets(OUT)
    if problems:
        sys.exit("build_web: " + "; ".join(problems))
    if offline:  # last, so the worker's file list and version cover every other file
        import offline_sw
        n, version = offline_sw.write(OUT)
        print(f"build_web: offline service worker, {n} files cached as ludens-{version}")
    print(f"build_web: {OUT} ({sum(1 for _ in OUT.iterdir())} files)")


if __name__ == "__main__":
    main()
