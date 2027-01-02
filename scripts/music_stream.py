#!/usr/bin/env python3
"""Long music read in pieces while it plays (ludens-engine #142), through the real module: a 5-minute MP3 and FLAC, and two shorter
ones looped from inside, under node, in the Linux shell (wasm2c) and in headless Chrome.

    pixi run -e wasm music-stream                  # builds build/app.wasm, the page and the Linux executable first
    pixi run -e wasm music-stream --node --web --no-wasm   # some of --node, --native, --web; build/app.wasm as it is
    options: --exe PATH (a Linux executable of the same module, built already), --no-build (the page and executable too)

Checks: every sample is the one the file held whole gives; the bytes of a file in memory stay under the bound of
app/audio_stream.mojo; a server that is late, stands still, knows no byte ranges or loses the file; the page reads nothing of a
long track before it plays. Numbers go to build/music/report.json. The tracks are made by ffmpeg from a fixed noise and tones."""
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
D = ROOT / "build/deps"
OUT = ROOT / "build/music"
PACK = OUT / "assets"
PORT = "8142"
PIECE = 65536
# app/audio_stream.mojo: AHEAD and what the decoder needs next, and a loop's second decoder with its own and one piece more
BOUND = {"long": 7 * PIECE, "short": 11 * PIECE}
LOOP = 48000 * 7 + 11
TRACKS = {"long_mp3": (300, "mp3"), "long_flac": (300, "flac"), "short_mp3": (40, "mp3"), "short_flac": (40, "flac")}


def make_pack() -> None:
    shutil.rmtree(PACK, ignore_errors=True)
    PACK.mkdir(parents=True)
    lines = []
    for name, (seconds, kind) in TRACKS.items():
        src = [f"anoisesrc=d={seconds}:c=pink:r=48000:a=0.25:s=7", f"sine=f=220:r=48000:d={seconds}", f"sine=f=331:r=48000:d={seconds}"]
        codec = ["-c:a", "libmp3lame", "-b:a", "192k"] if kind == "mp3" else ["-c:a", "flac", "-sample_fmt", "s16"]
        file = PACK / f"{name}.{kind}"
        subprocess.run(["ffmpeg", "-v", "error", *(a for s in src for a in ("-f", "lavfi", "-i", s)), "-filter_complex",
                        "[0][1][2]amerge=3,pan=stereo|c0=c0+0.5*c1|c1=c0+0.5*c2", *codec, str(file)], check=True)
        lines.append(f"{name} {file.name} {file.stat().st_size}")
    (PACK / "index.txt").write_text("\n".join(lines) + "\n")
    print("pack: " + ", ".join(lines))


def build(wasm: bool, native: bool, web: bool) -> None:
    if wasm:
        subprocess.run(["bash", "scripts/build_wasm.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    if web:
        import build_web
        build_web.build(OUT / "web", ROOT / "build/app.wasm", music=False, offline=False)
    if native:
        import w2c_host
        w2c_host.build(ROOT / "build/app.wasm", False, out=OUT / "w2c")


def node(*args: str) -> dict:
    p = subprocess.run(["node", "--no-warnings", "scripts/music_stream.mjs", *args], cwd=ROOT, capture_output=True, text=True, check=False, timeout=600)
    line = next((ln for ln in p.stdout.splitlines() if ln.startswith("MUSIC ")), None)
    if p.returncode or line is None:
        sys.exit(f"music_stream {args[0]} failed: {(p.stdout + p.stderr)[-3000:]}")
    return json.loads(line[6:])


def main() -> int:
    args = sys.argv[1:]
    every = not {"--node", "--native", "--web"} & set(args)
    native, web = every or "--native" in args, every or "--web" in args
    exe = Path(args[args.index("--exe") + 1]).resolve() if "--exe" in args else OUT / "w2c/app_native"
    OUT.mkdir(parents=True, exist_ok=True)
    if "--no-build" not in args:
        build("--no-wasm" not in args, native and "--exe" not in args, web)
    make_pack()
    size = {n: (PACK / f"{n}.{k}").stat().st_size for n, (_, k) in TRACKS.items()}
    # the file held whole is what every other run is compared with, so node always runs
    runs = node("node", str(ROOT / "build/app.wasm"), str(ludens_wasm_rt.HOST_MJS), str(D / "wgpu-mojo"), str(D / "miniaudio-mojo"), str(PACK))
    if native:
        for name, (seconds, _) in TRACKS.items():
            loop, frames = (-1, 300 * 48000) if seconds == 300 else (LOOP, 120 * 48000)
            p = subprocess.run([str(exe)], capture_output=True, text=True, check=False, timeout=300,
                               env={"LUDENS_ASSETS": str(PACK), "LUDENS_MUSIC_RUN": f"{name} {loop} {frames} 300"})
            line = next((ln for ln in p.stdout.splitlines() if ln.startswith("LUDENS_MUSIC ")), None)
            if p.returncode or line is None:
                sys.exit(f"native {name} failed ({p.returncode}): {(p.stdout + p.stderr)[-2000:]}")
            runs[f"linux {name}"] = json.loads(line[13:])
    if web:
        shutil.copytree(PACK, OUT / "web/assets", dirs_exist_ok=True)
        chrome = shutil.which("google-chrome") or shutil.which("chromium") or "/opt/pw-browsers/chromium"
        server = subprocess.Popen([sys.executable, "shell/web/serve.py", PORT, str(OUT / "web")], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            time.sleep(1)
            runs |= node("web", chrome, f"http://127.0.0.1:{PORT}")
        finally:
            server.kill()
    (OUT / "report.json").write_text(json.dumps({"sizes": size, "runs": runs}, indent=1))
    bad = []

    def check(ok: bool, what: str) -> None:
        print(f"  [{'PASS' if ok else 'FAIL'}] {what}")
        if not ok:
            bad.append(what)

    def track(run: str, name: str) -> dict:
        return next(s for s in runs[run]["streams"] if s["name"] == name)

    print("| run | file bytes | held at most | first sound ms | slowest 1600-frame block ms | waits | linear memory MiB |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for run, r in runs.items():
        t = track(run, run.split()[-1])
        print(f"| {run} | {t['bytes']} | {t['peak']} | {r['startMs']:.1f} | {r['worstMs']:.2f} | {t['waits']} | {r.get('memory', 0) / 2**20:.0f} |")
    for name in TRACKS:
        want = runs[f"whole {name}"]
        check(track(f"whole {name}", name)["peak"] == size[name] and want["heard"] > 0, f"{name} held whole: {size[name]} bytes")
        for how in ("pieces", "linux", "web"):
            if (r := runs.get(f"{how} {name}")) is None:
                continue
            t = track(f"{how} {name}", name)
            check(r["hash"] == want["hash"] and r["heard"] == want["heard"] and t["waits"] == 0 and t["loops"] == track(f"whole {name}", name)["loops"],
                  f"{how} {name}: {r['heard']} frames, {t['loops']} loops, the bits of the whole file ({r['hash']:08x})")
            check(0 < t["peak"] <= BOUND[name.split("_")[0]], f"{how} {name}: at most {t['peak']} bytes held, the bound is {BOUND[name.split('_')[0]]}")
            if "reads" in r:
                statuses = {s for _, s in r["reads"]}
                check(r["atStart"] == 0 and statuses == {206}, f"web {name}: nothing read at the start, then {len(r['reads'])} byte ranges {statuses}")
    late = track("300 ms server, long_flac", "long_flac")
    check(late["waits"] == 0 and runs["300 ms server, long_flac"]["startMs"] >= 300, f"a server that takes 300 ms a read: no wait after the first sound, {runs['300 ms server, long_flac']['startMs']:.0f} ms to it")
    r = runs["no ranges, long_flac"]
    check(r["noRange"] == 1 and track("no ranges, long_flac", "long_flac")["waits"] == 0, "a server without byte ranges: plays, the page keeps the file")
    stalled, whole = track("stalled, long_mp3", "long_mp3"), runs["stalled, long_mp3"]
    check(stalled["waits"] == 1 and stalled["playing"] and stalled["frames"] + stalled["late"] == whole["heard"] + whole["silent"] and stalled["late"] > 48000,
          f"a server that stands still: silent once, {stalled['late']} frames, {stalled['frames']} played")
    gone = track("gone, long_flac", "long_flac")
    check(not gone["playing"] and gone["held"] == 0 and 0 < gone["frames"] < 60 * 48000, f"a file that goes away: stopped after {gone['frames']} frames, the app ran on")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
