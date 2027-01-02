#!/usr/bin/env python3
"""The video fixtures of tests/data/video/ (ludens-engine #142): a picture that says which one it is, and a sound to match.

    pixi run -e wasm python3 scripts/assets/gen_video_fixtures.py            # needs ffmpeg (libvpx, libvpx-vp9, flac)
    pixi run -e wasm python3 scripts/assets/gen_video_fixtures.py --check    # the files are the ones video.json describes

`count.webm` (VP9) and `count8.webm` (VP8): 120 pictures of 160 x 90 at 30 a second. The bottom row of 8 squares is the picture's
number in binary, white for 1, the highest bit on the left; above it a colour ramp, a moving square, and on every 30th picture a
white field. `count.flac`: a 1 kHz tone of 40 ms that starts with each white field, otherwise silence.

`video.json` has what ffprobe and ffmpeg say of them: each packet's time, size and whether it stands alone, and the FNV-1a 32 of
every decoded picture (I420, rows without padding). Both formats define the decoded pictures to the bit, so every decoder gives these."""
import hashlib
import json
import math
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
OUT = ROOT / "tests/data/video"
W, H, N, FPS = 160, 90, 120, 30
NAMES = ("count.webm", "count8.webm", "count.flac")


def picture(i: int) -> bytes:
    px = bytearray(W * H * 3)
    bx, by = (i * 2) % (W - 16), 24
    for y in range(H):
        for x in range(W):
            if y >= 70:
                c = (235,) * 3 if (i >> (7 - x // 20)) & 1 else (16,) * 3
            elif y < 20:
                c = (250,) * 3 if i % FPS == 0 else (20, 30, 60)
            elif bx <= x < bx + 16 and by <= y < by + 16:
                c = (230, 120, 20)
            else:
                c = (x * 255 // W, (y - 20) * 255 // 50, 255 - x * 255 // W)
            px[3 * (y * W + x):3 * (y * W + x) + 3] = bytes(c)
    return bytes(px)


def sound() -> bytes:
    out = bytearray()
    for k in range(48000 * N // FPS):
        t = k % 48000
        v = int(16000 * math.sin(2 * math.pi * 1000 * t / 48000)) if t < 1920 else 0
        out += struct.pack("<hh", v, v)
    return bytes(out)


def fnv32(data: bytes) -> int:
    h = 2166136261
    for b in data:
        h = ((h ^ b) * 16777619) & 0xFFFFFFFF
    return h


def describe(name: str) -> dict:
    f = str(OUT / name)
    p = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "packet=pts_time,size,flags", "-of", "json", f], capture_output=True, text=True, check=True)
    packets = [[round(float(q["pts_time"]) * 1e6), int(q["size"]), int(q["flags"].startswith("K"))] for q in json.loads(p.stdout)["packets"]]
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", f, "-f", "rawvideo", "-pix_fmt", "yuv420p", "-"], capture_output=True, check=True).stdout
    n = W * H * 3 // 2
    return {"packets": packets, "pictures": [fnv32(raw[i:i + n]) for i in range(0, len(raw), n)]}


def generate() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        rgb, pcm = Path(tmp) / "v.rgb", Path(tmp) / "a.pcm"
        rgb.write_bytes(b"".join(picture(i) for i in range(N)))
        pcm.write_bytes(sound())
        src = ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", str(rgb)]
        tail = ["-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-colorspace", "bt709", "-color_range", "tv", "-g", "60",
                "-threads", "1", "-fflags", "+bitexact", "-flags:v", "+bitexact"]
        subprocess.run([*src, *tail, "-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "30", str(OUT / "count.webm")], check=True)
        subprocess.run([*src, *tail, "-c:v", "libvpx", "-b:v", "600k", "-auto-alt-ref", "0", str(OUT / "count8.webm")], check=True)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", "48000", "-ac", "2", "-i", str(pcm), "-c:a", "flac", "-fflags", "+bitexact",
                        str(OUT / "count.flac")], check=True)


def main() -> int:
    if "--check" not in sys.argv:
        generate()
    now = {"size": [W, H], "fps": FPS, "files": {n: hashlib.sha256((OUT / n).read_bytes()).hexdigest() for n in NAMES}}
    record = OUT / "video.json"
    if "--check" in sys.argv:
        old = json.loads(record.read_text())
        bad = [n for n in NAMES if old["files"][n] != now["files"][n]]
        print(f"video fixtures: {len(NAMES) - len(bad)}/{len(NAMES)} as recorded")
        return 1 if bad else 0
    record.write_text(json.dumps(now | {n: describe(n) for n in NAMES[:2]}) + "\n")
    print({n: (OUT / n).stat().st_size for n in (*NAMES, "video.json")})
    return 0


if __name__ == "__main__":
    sys.exit(main())
