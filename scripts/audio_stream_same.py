#!/usr/bin/env python3
"""Streamed audio (#142) native against wasm64: hashes of every sample's bits from app/audio_stream_parity.mojo (MP3 and
FLAC decoded whole and in 441-frame blocks, a FLAC loop from frame 96000, the mixer playing both). The samples are presentation output, bit for bit or within
scripts/parity_tol.py's tolerance; the loop count is equal.

    pixi run -e wasm audio-stream-same"""
import json
import subprocess
import sys
from pathlib import Path

from ludens_wasm_rt import HOST_MJS

import parity_tol

ROOT = Path(__file__).resolve().parent.parent
D = ROOT / "build/deps"
DATA = ROOT / "tests/data/stream"
# decoded samples are presentation output (tolerance); the loop count is exact
ROWS = [("flac whole decode", "stream"), ("flac 441-frame blocks", "stream"), ("mp3 whole decode (44.1 -> 48 kHz)", "stream"),
        ("mp3 441-frame blocks", "stream"), ("flac loop from 96000", "stream"),
        ("mixer: flac music + mp3 sfx, looping", "stream"), ("loops (flac * 1000 + mp3)", "exact")]


def build(*args: str) -> None:
    ma = D / "miniaudio-mojo"
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", str(ma), "--lib", ".", "-I", str(ma), "-I", "app", "-I", ".", *args]
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def wasm_values(wasm: Path) -> list[int]:
    n = parity_tol.width(ROWS)
    js = f"""import({json.dumps(str(HOST_MJS))}).then(async m => {{
      const fs = require('fs');
      const rt = await m.instantiate(fs.readFileSync({json.dumps(str(wasm))}));
      const put = name => {{
        const b = fs.readFileSync({json.dumps(str(DATA))} + '/' + name);
        const p = rt.alloc(b.length);
        new Uint8Array(rt.mem(), Number(p), b.length).set(b);
        return [p, BigInt(b.length)];
      }};
      const [fp, fl] = put('calm.flac');
      const [mp, ml] = put('calm.mp3');
      const out = rt.alloc({8 * n});
      const rc = rt.call('audio_stream_parity_run', fp, fl, mp, ml, out);
      if (rc !== 0) throw new Error('audio_stream_parity_run returned ' + rc);
      console.log(Array.from(new BigUint64Array(rt.mem(), Number(out), {n}), x => x.toString()).join(' '));
    }}).catch(e => {{ console.error(String(e)); process.exit(1); }})"""
    r = subprocess.run(["node", "-e", js], capture_output=True, text=True, check=False)
    if r.returncode:
        sys.exit(f"wasm64: {(r.stdout + r.stderr)[-1500:]}")
    return [int(x) for x in r.stdout.split()]


def main() -> int:
    sys.path.insert(0, str(ROOT / "scripts"))
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    import native_libs
    native_libs.build_all()
    build("app/audio_stream_parity.mojo", "--target", "native", "-o", "build/audio_stream_parity")
    build("app/audio_stream_parity.mojo", "--target", "wasm64", "-o", "build/audio_stream_parity.wasm", "--export", "audio_stream_parity_*")
    out = subprocess.run([str(ROOT / "build/audio_stream_parity")], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    nat = [int(v) for v in out.split()[1:]]
    wasm = wasm_values(ROOT / "build/audio_stream_parity.wasm")
    return 0 if parity_tol.compare(ROWS, nat, wasm, "audio stream parity") else 1


if __name__ == "__main__":
    sys.exit(main())
