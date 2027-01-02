#!/usr/bin/env python3
"""A measured head (a SOFA file of head-related impulse responses) -> `.lhrtf`, what app/hrtf.mojo reads (#137).

    python3 scripts/assets/convert_hrtf.py D1_48K_24bit_256tap_FIR_SOFA.sofa assets/audio/head.lhrtf [--probe tests/data/head_probe.txt]

needs numpy and h5py (`pip install h5py`; not in the repository's environment, because the file is converted once and the
result is committed). assets/audio/README.md says where the shipped file's source comes from.

What it does, and why:

1. Each ear's response is split into its loudness per frequency and the time difference between the ears. The time
   difference is the slope of the phase between 200 and 1500 Hz, where the ear uses it.
2. Left and right are averaged as mirror images, so a sound straight ahead is heard in the middle and one ear is enough.
3. Both are resampled to GRID x GRID directions on an octahedron unfolded to a square. Finding the four neighbours of a
   direction then needs + - * / only, no angles.
4. Each response becomes the shortest filter with that loudness (minimum phase), cut to TAPS samples. Such filters can be
   blended; the raw ones cannot, since their first arrivals lie at different times.
5. The level is set so that the mean power over all directions equals that of the mixer's plain panning, (1 + x) / 2 per
   ear: turning it on does not make a game louder.

It prints the difference between what app/hrtf.mojo will play and each measured direction. `--probe` writes the measurements of
a few directions, untouched but for the level, for tests/headphones.mojo to compare the mixer's output with: per line the
direction, the time between the ears in us (left minus right) and the loudness of the left and the right ear in 19 third octaves.

Format, little-endian: "LHRT", u32 version (1), u32 sample rate, u32 grid, u32 taps, f32 scale, then for each grid point, row
by row (z over the rows, x over the columns): i16 delay of the left ear behind the right in 1/256 sample, and `taps` i16
of the left ear's filter (times scale). The right ear is the left one with x negated. Directions: +x right, +y up, -z ahead."""
import struct
import sys
from pathlib import Path

GRID, TAPS, RATE = 17, 64, 48000
NF = 2048
PAN_POWER = 1.0 / 3.0  # the mean of ((1 + x) / 2)^2 over the sphere


PROBE = [(0, 0, -1), (0, 0, 1), (0, 1, 0), (0, -1, 0), (1, 0, 0), (-1, 0, 0), (1, 0, -1), (-1, 0, -1), (1, 0, 1), (-1, 0, 1),
         (0, 1, -1), (0, 1, 1), (0, -1, -1), (1, 1, 0), (-1, 1, 0), (1, -1, 0), (2, 1, -3), (-3, 1, 2), (1, 2, 2), (-2, -1, -1)]


def main(argv: list[str]) -> int:
    probe = argv[3] if len(argv) == 4 and argv[2] == "--probe" else ""
    if len(argv) != 2 and not probe:
        print(__doc__)
        return 2
    import h5py
    import numpy as np

    with h5py.File(argv[0]) as f:
        ir, pos, rate = f["Data.IR"][:], f["SourcePosition"][:], float(f["Data.SamplingRate"][0])
    if rate != RATE or ir.shape[1] != 2 or ir.shape[2] > NF // 4:
        sys.exit(f"{argv[0]}: needs two ears at {RATE} Hz, got {ir.shape[1]} at {rate:g}")
    az, el = np.radians(pos[:, 0]), np.radians(pos[:, 1])  # SOFA: counter-clockwise from ahead, up
    dirs = np.stack([-np.sin(az) * np.cos(el), np.sin(el), -np.cos(az) * np.cos(el)], 1)
    mirror = np.array([-1.0, 1.0, 1.0])
    fr = np.fft.rfftfreq(NF, 1 / RATE)

    def minimum_phase(logmag):
        cep = np.fft.irfft(logmag, NF, axis=-1)
        w = np.zeros(NF)
        w[0] = w[NF // 2] = 1
        w[1:NF // 2] = 2
        return np.fft.irfft(np.exp(np.fft.rfft(cep * w, axis=-1)), NF, axis=-1)

    spec = np.fft.rfft(ir, NF, axis=-1)
    logmag = np.log(np.maximum(np.abs(spec), 1e-5))
    band = (fr >= 200) & (fr <= 1500)
    w = 2 * np.pi * fr[band] / RATE
    delay = []
    for ear in (0, 1):
        rest = spec[:, ear] * np.conj(np.fft.rfft(minimum_phase(logmag[:, ear]), NF, axis=-1))
        ph = np.unwrap(np.angle(rest), axis=1)[:, band]
        ph -= 2 * np.pi * np.round((ph[:, :1] + w[0] * 100) / (2 * np.pi))  # the responses start near sample 100
        m = np.sqrt(np.abs(rest[:, band]))
        delay.append(-(m * ph * w).sum(1) / (m * w * w).sum(1))
    itd = delay[0] - delay[1]

    def near(d):
        c = d @ dirs.T
        i = np.argsort(-c, 1)[:, :3]
        q = 1 / (np.arccos(np.clip(np.take_along_axis(c, i, 1), -1, 1)) + 1e-4) ** 2
        return i, q / q.sum(1, keepdims=True)

    def at(d):
        """Loudness of the left ear and its delay for directions d, both sides of the head averaged."""
        (i, q), (j, r) = near(d), near(d * mirror)
        mag = 0.5 * (np.einsum("nk,nkf->nf", q, logmag[i, 0]) + np.einsum("nk,nkf->nf", r, logmag[j, 1]))
        return mag, 0.5 * ((q * itd[i]).sum(1) - (r * itd[j]).sum(1))

    u = np.linspace(-1, 1, GRID)
    gx, gz = np.meshgrid(u, u)
    gy = 1 - np.abs(gx) - np.abs(gz)
    fold = gy < 0
    px = np.where(fold, (1 - np.abs(gz)) * np.where(gx >= 0, 1, -1), gx)
    pz = np.where(fold, (1 - np.abs(gx)) * np.where(gz >= 0, 1, -1), gz)
    grid = np.stack([px, gy, pz], -1).reshape(-1, 3)
    grid /= np.linalg.norm(grid, axis=1, keepdims=True)
    mag, gitd = at(grid)
    coef = minimum_phase(mag)[:, :TAPS]
    tail = TAPS // 4
    coef[:, -tail:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(1, tail + 1) / (tail + 1))

    def lookup(d):
        x, y, z = (d / np.abs(d).sum(1, keepdims=True)).T
        a = np.where(y < 0, (1 - np.abs(z)) * np.where(x >= 0, 1, -1), x)
        b = np.where(y < 0, (1 - np.abs(x)) * np.where(z >= 0, 1, -1), z)
        a, b = (a + 1) / 2 * (GRID - 1), (b + 1) / 2 * (GRID - 1)
        i, j = np.minimum(a.astype(int), GRID - 2), np.minimum(b.astype(int), GRID - 2)
        a, b = a - i, b - j
        k = np.stack([j * GRID + i, j * GRID + i + 1, (j + 1) * GRID + i, (j + 1) * GRID + i + 1], 1)
        return k, np.stack([(1 - a) * (1 - b), a * (1 - b), (1 - a) * b, a * b], 1)

    edges = 200 * 2 ** (np.arange(0, 20) / 3)  # third octaves, 200 Hz to 16 kHz
    sel = np.array([(fr >= a) & (fr < b) for a, b in zip(edges[:-1], edges[1:], strict=True)], float)
    sel /= sel.sum(1, keepdims=True)

    def power(h):
        return (np.abs(np.fft.rfft(h, NF, axis=-1)) ** 2) @ sel.T

    n = np.arange(4000) + 0.5  # evenly spread directions
    phi, cy = n * np.pi * (3 - 5 ** 0.5), 1 - 2 * n / 4000
    sy = np.sqrt(1 - cy * cy)
    k, q = lookup(np.stack([sy * np.cos(phi), cy, sy * np.sin(phi)], 1))
    gain = np.sqrt(PAN_POWER / power(np.einsum("nk,nkt->nt", q, coef[k])).mean())
    coef *= gain

    scale = np.abs(coef).max() / 32767
    ci = np.round(coef / scale).astype("<i2")
    di = np.round(gitd * 256).astype("<i2")
    out = bytearray(struct.pack("<4sIIIIf", b"LHRT", 1, RATE, GRID, TAPS, scale))
    for v in range(GRID * GRID):
        out += di[v].tobytes() + ci[v].tobytes()
    Path(argv[1]).write_bytes(out)

    for ear, d in ((0, dirs), (1, dirs * mirror)):
        k, q = lookup(d)
        e = 10 * np.log10(power(np.einsum("nk,nkt->nt", q, ci[k] * scale)) / (power(ir[:, ear]) * gain * gain))
        s = np.sqrt((e * e).mean(1))
        t = np.abs(np.round((q * (di[k] / 256)).sum(1)) - (itd if ear == 0 else -itd)) / RATE * 1e6
        print(f"{'left ' if ear == 0 else 'right'} ear against {len(d)} measured directions: loudness per third octave, rms dB mean "
              f"{s.mean():.2f}, 95 % {np.percentile(s, 95):.2f}, worst {s.max():.2f}; time between the ears, us mean {t.mean():.1f}, "
              f"95 % {np.percentile(t, 95):.1f}, worst {t.max():.1f}")
    if probe:
        rows = []
        for want in PROBE:
            i = int(np.argmax(dirs @ np.array(want, float)))
            db = 10 * np.log10(power(ir[i]) * gain * gain)
            rows.append(" ".join([f"{v:.5f}" for v in dirs[i]] + [f"{itd[i] / RATE * 1e6:.1f}"] + [f"{v:.2f}" for v in db.reshape(-1)]))
        Path(probe).write_text("\n".join(rows) + "\n", encoding="utf-8")
    print(f"{argv[1]}: {len(out)} bytes, {GRID} x {GRID} directions of {TAPS} samples; longest delay {np.abs(gitd).max() / RATE * 1e6:.0f} us")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
