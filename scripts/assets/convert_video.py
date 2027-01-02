#!/usr/bin/env python3
"""Turn any video ffmpeg reads into the pair of files a game plays (ludens-engine #142): `<name>.webm`, the pictures, and
`<name>.mp3` or `<name>.flac`, its sound (docs/video.md).

    pixi run -e wasm python3 scripts/assets/convert_video.py intro.mov -o assets/intro.webm
    options: --height 720   scale down to this many lines (never up)      --fps 30       frames a second (default: the source's)
             --crf 33       0 best .. 63 smallest                         --vp8          VP8 instead of VP9
             --sound mp3|flac|none (default mp3; flac for a loop that must close without a gap)

The pictures become 8-bit 4:2:0 in BT.709, limited range, with a picture that stands alone at least every 2 seconds. The sound is
48 kHz stereo and cut or filled with silence to the length of the pictures, so that a loop keeps both together."""
import argparse
import json
import subprocess
import sys
from pathlib import Path


def probe(path: Path) -> dict:
    p = subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", str(path)], capture_output=True, text=True, check=False)
    if p.returncode:
        sys.exit(f"{path}: {p.stderr.strip()}")
    return json.loads(p.stdout)


def length_s(webm: Path) -> float:
    """From the first picture to the end of the last one."""
    p = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time", "-of", "csv=p=0", str(webm)],
                       capture_output=True, text=True, check=True)
    t = [float(x.strip(",")) for x in p.stdout.split()]
    return max(t[-1] + (t[-1] - t[-2] if len(t) > 1 else 0.04), float(probe(webm)["format"]["duration"]))


def convert(src: Path, out: Path, *, height: int = 0, fps: float = 0, crf: int = 33, vp8: bool = False, sound: str = "mp3") -> list[Path]:
    streams = probe(src)["streams"]
    if not any(s["codec_type"] == "video" for s in streams):
        sys.exit(f"{src}: no pictures in it")
    lines = f"min(ih,{height})" if height else "ih"
    scale = f"scale=w='trunc(iw*{lines}/ih/2)*2':h='trunc({lines}/2)*2':out_color_matrix=bt709:out_range=tv,format=yuv420p"
    codec = ["-c:v", "libvpx", "-b:v", "8M", "-qmin", "4", "-auto-alt-ref", "0"] if vp8 else ["-c:v", "libvpx-vp9", "-b:v", "0", "-row-mt", "1"]
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(src), "-map", "0:v:0", "-an", "-sn", "-map_metadata", "-1", "-vf", scale,
                    *(["-r", str(fps)] if fps else []), *codec, "-crf", str(crf), "-force_key_frames", "expr:gte(t,n_forced*2)",
                    "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
                    "-fflags", "+bitexact", "-flags:v", "+bitexact", str(out)], check=True)
    made = [out]
    for kind in ("mp3", "flac"):  # a sound file of an earlier run would be played with the new pictures
        out.with_suffix("." + kind).unlink(missing_ok=True)
    if sound != "none" and any(s["codec_type"] == "audio" for s in streams):
        track = out.with_suffix("." + sound)
        enc = ["-c:a", "libmp3lame", "-b:a", "160k"] if sound == "mp3" else ["-c:a", "flac", "-sample_fmt", "s16"]
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(src), "-map", "0:a:0", "-vn", "-map_metadata", "-1", "-af", "aresample=async=1:first_pts=0,apad",
                        "-t", f"{length_s(out):.6f}", "-ar", "48000", "-ac", "2", *enc, "-fflags", "+bitexact", str(track)], check=True)
        made.append(track)
    return made


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("src", type=Path)
    ap.add_argument("-o", "--out", type=Path)
    ap.add_argument("--height", type=int, default=0)
    ap.add_argument("--fps", type=float, default=0)
    ap.add_argument("--crf", type=int, default=33)
    ap.add_argument("--vp8", action="store_true")
    ap.add_argument("--sound", choices=["mp3", "flac", "none"], default="mp3")
    a = ap.parse_args()
    out = a.out or a.src.with_suffix(".webm")
    if out.suffix != ".webm":
        ap.error("the output is a .webm")
    if out.resolve() == a.src.resolve():
        ap.error("the output would overwrite the source: name another with -o")
    for p in convert(a.src, out, height=a.height, fps=a.fps, crf=a.crf, vp8=a.vp8, sound=a.sound):
        print(f"{p} {p.stat().st_size} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
