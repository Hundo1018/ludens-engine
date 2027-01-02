#!/usr/bin/env python3
"""The streaming example (app/shell_stream) in a drawn scene (ludens-engine #154): how long a picture takes from the request to the
frame that shows it, and what streaming does to the frame time, in the Linux shell on wgpu-native and in headless Chrome.

    pixi run -e wasm stream-scene                    # builds build/stream.wasm, the site and the Linux executable first
    pixi run -e wasm stream-scene --no-build --native   # one of them, as built
    options: --native, --web, --frames N (600), --no-build

Checks, for each shell: every scene gives the same game hash whether files come at once, late or not at all; no frame waits for a
slow disk; the pictures drawn are the pack's. Numbers go to build/stream/report.json, pictures to build/shots/stream_*.png.
The Linux shell draws every frame at 640 x 480 (lavapipe). Chrome's software GPU (SwiftShader) needs 1.3 s for a frame at
960 x 540, so the page is measured at 240 x 136, where it draws about 9 frames a second while the game runs 60; its frame time is
the page's own work, without the GPU's. Compare with the `flat` scene, which loads nothing, not with a real GPU."""
import json
import os
import shutil
import struct
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build/stream"
PACK = OUT / "assets"
PORT = "8154"
TILES, DESIGNS = 4096, 256


def ltex(levels: list[bytes], side: int) -> bytes:
    out = bytearray(b"LTEX" + struct.pack("<4I", 1, side, side, len(levels)))
    for lv in levels:
        out += b"\0" * (-len(out) % 16) + lv
    return bytes(out)


def make_pack() -> None:
    """4096 tiles, a 128 x 128 picture and its 16 x 16 stand-in each; the files hold 256 designs (a colour, a ring, a number)."""
    import colorsys

    import numpy as np
    from PIL import Image, ImageDraw, ImageFont
    shutil.rmtree(PACK, ignore_errors=True)
    PACK.mkdir(parents=True)
    font = ImageFont.load_default(size=44)
    for d in range(DESIGNS):
        rgb = tuple(int(255 * c) for c in colorsys.hsv_to_rgb((d * 37 % 256) / 256, 0.55, 0.85))
        im = Image.new("RGBA", (128, 128), (*rgb, 255))
        g = ImageDraw.Draw(im)
        for k in range(0, 128, 16):
            g.line([(k, 0), (k, 127)], fill=tuple(c * 3 // 4 for c in rgb))
            g.line([(0, k), (127, k)], fill=tuple(c * 3 // 4 for c in rgb))
        g.rectangle([2, 2, 125, 125], outline=(20, 20, 30, 255), width=4)
        g.text((64, 64), str(d), fill=(20, 20, 30, 255), font=font, anchor="mm")
        im = im.transpose(Image.Transpose.FLIP_LEFT_RIGHT)  # the cube's top face shows a picture mirrored
        levels = [im.resize((128 >> k, 128 >> k), Image.Resampling.BOX) for k in range(8)]
        raw = [np.asarray(lv, dtype=np.uint8).tobytes() for lv in levels]
        (PACK / f"d{d}.ltexture").write_bytes(ltex(raw, 128))
        (PACK / f"s{d}.ltexture").write_bytes(ltex(raw[3:], 16))
    full, low = (PACK / "d0.ltexture").stat().st_size, (PACK / "s0.ltexture").stat().st_size
    lines = []
    for i in range(TILES):
        d = (i * 7 + i // 64 * 13) % DESIGNS
        lines += [f"t{i} d{d}.ltexture {full}", f"t{i}_s s{d}.ltexture {low}"]
    (PACK / "index.txt").write_text("\n".join(lines) + "\n")
    print(f"pack: {TILES} tiles, {full} + {low} bytes each, {TILES * (full + low) / 2**20:.0f} MiB if all were loaded")


def pct(v: list[float], q: float) -> float:
    s = sorted(v)
    return s[min(len(s) - 1, int(q * len(s)))] if s else 0.0


def numbers(run: dict) -> dict:
    """From the frames' [start, length] in microseconds and the game's four frame numbers per picture."""
    fr, st = run["frames"], run["state"]
    off = len(fr) - st["frames"]  # frames before the game's first
    end = [(a + b) / 1000 for a, b, *_ in fr]
    start = [a / 1000 for a, *_ in fr]
    cost = [b / 1000 for _, b, *_ in fr[60:]]
    out = {"frame_ms": {"p50": pct(cost, .5), "p99": pct(cost, .99), "max": max(cost)}, "late": sum(b - a > 25 for a, b in zip(start[60:], start[61:], strict=False)), "blank": st["blank"], "max_resident": st["maxResident"],
           "requests": st["requests"], "evicted": st["evicted"], "failed": st["failed"], "refused": st["refused"], "ticks": st["ticks"]}
    for level in ("low", "full"):
        rows = [st[level][k:k + 4] for k in range(0, len(st[level]), 4)]
        load = [start[r + off] - start[a + off] for a, r, _, _ in rows]  # request to the tick boundary it is applied at
        notice = [end[d + off] - start[max(s, a) + off] for a, _, s, d in rows]  # the tile in view and asked for, to the end of the frame that draws it
        out[level] = {"n": len(rows), "load_ms": [pct(load, .5), pct(load, .95), max(load, default=0)],
                      "view_ms": [pct(notice, .5), pct(notice, .95), max(notice, default=0)],
                      "view_frames": [pct([d - max(s, a) for a, _, s, d in rows], q) for q in (.5, .95, 1)]}
    return out


def native_run(frames: int, scene: str, delay_ms: int = 0, assets: Path = PACK) -> dict:
    env = {**os.environ, "LUDENS_ASSETS": str(assets), "LUDENS_STREAM_RUN": str(frames), "LUDENS_STREAM_SCENE": scene, "LUDENS_ASSET_DELAY_MS": str(delay_ms),
           "LUDENS_STREAM_PPM": str(OUT / f"native_{scene}_{delay_ms}{'_gone' if assets != PACK else ''}.ppm")}
    p = subprocess.run([str(OUT / "w2c/app_native")], env=env, capture_output=True, text=True, check=False, timeout=300)
    line = next((ln for ln in p.stdout.splitlines() if ln.startswith("LUDENS_STREAM ")), None)
    if p.returncode or line is None:
        sys.exit(f"native run {scene} failed ({p.returncode}): {(p.stdout + p.stderr)[-2000:]}")
    return json.loads(line[14:])


def build(native: bool, web: bool) -> None:
    subprocess.run(["bash", "scripts/build_wasm.sh", "build/stream.wasm"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL,
                   env={**os.environ, "LUDENS_SHELL_GAME": "app/shell_stream", "LUDENS_CONFIG": "release"})
    make_pack()
    if web:
        import build_web
        build_web.build(OUT / "web", ROOT / "build/stream.wasm", music=False, offline=False)
        shutil.copytree(PACK, OUT / "web/assets", dirs_exist_ok=True)
    if native:
        import w2c_host
        w2c_host.build(ROOT / "build/stream.wasm", False, out=OUT / "w2c", gpu=True)


def show(name: str, r: dict) -> None:
    f = r["frame_ms"]
    print(f"| {name} | {f['p50']:.1f} / {f['p99']:.1f} / {f['max']:.1f} | {r['late']} | " + " | ".join(
        f"{' / '.join(f'{v:.0f}' for v in r[lv]['load_ms'])} | {' / '.join(f'{v:.0f}' for v in r[lv]['view_ms'])} | {' / '.join(str(v) for v in r[lv]['view_frames'])}" for lv in ("low", "full"))
        + f" | {r['blank']} | {r['max_resident'] / 2**20:.1f} |")


def main() -> int:
    args = sys.argv[1:]
    native, web = "--native" in args or "--web" not in args, "--web" in args or "--native" not in args
    frames = int(args[args.index("--frames") + 1]) if "--frames" in args else 600
    OUT.mkdir(parents=True, exist_ok=True)
    (ROOT / "build/shots").mkdir(parents=True, exist_ok=True)
    if "--no-build" not in args:
        build(native, web)
    report, bad = {}, []

    def check(ok: bool, what: str) -> None:
        print(f"  [{'PASS' if ok else 'FAIL'}] {what}")
        if not ok:
            bad.append(what)

    runs: dict[str, dict] = {}
    if native:
        empty = OUT / "gone"  # an index whose files are missing
        shutil.rmtree(empty, ignore_errors=True)
        empty.mkdir()
        shutil.copy(PACK / "index.txt", empty)
        runs |= {"native flat": native_run(frames, "flat"), "native fly": native_run(frames, "fly"), "native fast": native_run(frames, "fast"),
                 "native fly, 100 ms disk": native_run(frames, "fly", 100), "native fly, no files": native_run(frames, "fly", 0, empty)}
    if web:
        chrome = shutil.which("google-chrome") or shutil.which("chromium") or "/opt/pw-browsers/chromium"
        server = subprocess.Popen([sys.executable, "shell/web/serve.py", PORT, str(OUT / "web")], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            time.sleep(1)
            p = subprocess.run(["node", "scripts/stream_web.mjs", chrome, f"http://127.0.0.1:{PORT}", str(frames), str(OUT / "web.json"), "build/shots/stream_web"],
                               cwd=ROOT, check=False, timeout=420)
        finally:
            server.kill()
        if p.returncode:
            return 1
        runs |= json.loads((OUT / "web.json").read_text())
    print("| run | frame ms p50 / p99 / max | frames over 25 ms apart | stand-in: load ms | in view to drawn ms | frames | full: load ms | in view to drawn ms | frames | grey tiles | MiB held |")
    print("|---|---|---:|---|---|---|---|---|---|---:|---:|")
    for name, run in runs.items():
        report[name] = numbers(run) | {"hash": run["hash"]}
        show(name, report[name])
    for shell in {n.split()[0] for n in runs}:
        fly = {n: r for n, r in report.items() if n.startswith(shell) and ("fly" in n or "flat" in n)}
        check(len({r["hash"] for r in fly.values()}) == 1, f"{shell}: the game hash is the same in {len(fly)} runs (loaded at once, late, not at all)")
        r = report[f"{shell} fly"]
        check(r["full"]["n"] > 50 and r["low"]["n"] > 20 and r["refused"] == 0, f"{shell}: {r['low']['n']} stand-ins and {r['full']['n']} full pictures drawn")
        check(0 < r["max_resident"] <= 16 << 20, f"{shell}: {r['max_resident']} bytes held at most, the cap is {16 << 20}")
    if native and web:
        check(report["native fly"]["hash"] == report["web fly"]["hash"], "the same hash in both shells")
    if native:
        slow = report["native fly, 100 ms disk"]
        check(slow["frame_ms"]["p50"] < report["native fly"]["frame_ms"]["p50"] + 10 and slow["low"]["load_ms"][0] >= 100, "a disk that takes 100 ms a file does not hold up a frame")
        gone = report["native fly, no files"]
        check(gone["failed"] > 50 and gone["low"]["n"] == 0, f"{gone['failed']} requests for files that are gone: the run goes on")
    (OUT / "report.json").write_text(json.dumps({"numbers": report, "runs": runs}))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
