#!/usr/bin/env python3
"""Encode the compressed music fixtures in tests/data/stream/ (ludens-engine #142) from the committed music loops.

    pixi run -e wasm python3 scripts/assets/gen_stream_fixtures.py           # needs ffmpeg (flac, libmp3lame)
    pixi run -e wasm python3 scripts/assets/gen_stream_fixtures.py --check   # no ffmpeg: the source hash and the file hashes

The source is assets/audio/calm_pad.lsound (left) and calm_perc.lsound (right): 192000 frames, 48 kHz, 16-bit, made by
scripts/assets/gen_audio.py. Nothing outside this repository goes in, so the fixtures carry the music's licence.

- calm.flac: 48 kHz stereo 16-bit, lossless. A decode gives back the source samples exactly; tests/audio_streaming.mojo
  checks it against `pcm_fnv` below.
- calm.mp3: 44.1 kHz stereo, 128 kbit/s CBR, so a 48 kHz mixer also runs miniaudio's resampler.

`stream.json` records the FNV-1a 64 of the source's interleaved int16 little-endian bytes and the SHA-256 of each file.
`--check` recomputes both; it does not re-encode, because the bytes depend on the ffmpeg build."""
import argparse
import hashlib
import json
import struct
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SRC = ROOT / "assets/audio"
OUT = ROOT / "tests/data/stream"
FNV_BASIS = 0xCBF29CE484222325
FNV_PRIME = 0x100000001B3


def lsound(path: Path) -> list[int]:
    b = path.read_bytes()
    if b[:4] != b"LSND":
        sys.exit(f"{path}: not an .lsound")
    hlen = struct.unpack_from("<I", b, 8)[0]
    head = json.loads(b[12:12 + hlen])
    n = head["frames"]
    return list(struct.unpack_from(f"<{n}h", b, 12 + hlen))


def source() -> bytes:
    left, right = lsound(SRC / "calm_pad.lsound"), lsound(SRC / "calm_perc.lsound")
    if len(left) != len(right):
        sys.exit("calm_pad and calm_perc differ in length")
    inter = [v for pair in zip(left, right, strict=True) for v in pair]
    return struct.pack(f"<{len(inter)}h", *inter)


def fnv1a(data: bytes) -> int:
    h = FNV_BASIS
    for byte in data:
        h = ((h ^ byte) * FNV_PRIME) & 0xFFFFFFFFFFFFFFFF
    return h


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def encode(pcm: bytes) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        wav = Path(tmp) / "calm.wav"
        with wave.open(str(wav), "wb") as w:
            w.setnchannels(2)
            w.setsampwidth(2)
            w.setframerate(48000)
            w.writeframes(pcm)
        common = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(wav), "-map_metadata", "-1", "-fflags", "+bitexact"]
        subprocess.run([*common, "-c:a", "flac", "-compression_level", "8", str(OUT / "calm.flac")], check=True)
        subprocess.run([*common, "-ar", "44100", "-c:a", "libmp3lame", "-b:a", "128k", str(OUT / "calm.mp3")], check=True)


def record(pcm: bytes) -> dict:
    return {"frames": len(pcm) // 4, "rate": 48000, "pcm_fnv": str(fnv1a(pcm)),
            "files": {name: {"bytes": (OUT / name).stat().st_size, "sha256": sha256(OUT / name)} for name in ("calm.flac", "calm.mp3")}}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    pcm = source()
    meta = OUT / "stream.json"
    if args.check:
        want = json.loads(meta.read_text())
        got = record(pcm)
        if got != want:
            print(f"stream fixtures differ:\n  committed {want}\n  now       {got}")
            return 1
        print(f"stream fixtures: ok (pcm_fnv {got['pcm_fnv']}, " + ", ".join(f"{k} {v['bytes']} B" for k, v in got["files"].items()) + ")")
        return 0
    OUT.mkdir(parents=True, exist_ok=True)
    encode(pcm)
    meta.write_text(json.dumps(record(pcm), indent=2) + "\n")
    print(meta.read_text())
    return 0


if __name__ == "__main__":
    sys.exit(main())
