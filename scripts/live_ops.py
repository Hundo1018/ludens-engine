#!/usr/bin/env python3
"""Sign remote config and content packs for live operations (docs/live-ops.md, issue #149).

    python3 scripts/live_ops.py keygen OUT                  # OUT.key (secret seed, hex; keep it off the repo) and OUT.pub
    python3 scripts/live_ops.py sign FILE --key OUT.key     # FILE.sig: the Ed25519 signature of FILE's bytes, base64
    python3 scripts/live_ops.py verify FILE --pub OUT.pub   # exit 0 when FILE.sig holds
    python3 scripts/live_ops.py pack DIR --name N --version V --out manifest.json [--key OUT.key]
    python3 scripts/live_ops.py --selftest

The public key goes into the game build (the host checks every config and pack manifest with it before use,
`shell/web/live_host.mjs`); the secret seed stays with whoever publishes. A pack manifest lists each file with its
size and SHA-256, so the host can check every downloaded byte before it replaces the installed pack:

    {"name": "winter", "version": 3, "files": [{"path": "maps/snow.ltexture", "bytes": 87412, "sha256": "..."}]}

Ed25519 here is the RFC 8032 section 6 reference arithmetic in plain Python (no dependency); `--selftest` checks it
against RFC 8032 test vectors 1 and 2. It is slow (a few milliseconds a signature) and not constant-time: use it to sign
on a publishing machine, not inside a server that signs for others."""
import argparse
import base64
import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path

# ---- Ed25519 (RFC 8032, 5.1 and 6) --------------------------------------------------------------------------------

P = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
SQRT_M1 = pow(2, (P - 1) // 4, P)


def _add(a, b):
    x1, y1, z1, t1 = a
    x2, y2, z2, t2 = b
    aa = (y1 - x1) * (y2 - x2) % P
    bb = (y1 + x1) * (y2 + x2) % P
    cc = t1 * 2 * D * t2 % P
    dd = z1 * 2 * z2 % P
    e, f, g, h = bb - aa, dd - cc, dd + cc, bb + aa
    return (e * f % P, g * h % P, f * g % P, e * h % P)


def _mul(s, pt):
    q = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            q = _add(q, pt)
        pt = _add(pt, pt)
        s >>= 1
    return q


def _equal(a, b):
    x1, y1, z1, _ = a
    x2, y2, z2, _ = b
    return (x1 * z2 - x2 * z1) % P == 0 and (y1 * z2 - y2 * z1) % P == 0


def _recover_x(y, sign):
    if y >= P:
        return None
    x2 = (y * y - 1) * pow(D * y * y + 1, P - 2, P)
    if x2 == 0:
        return None if sign else 0
    x = pow(x2, (P + 3) // 8, P)
    if (x * x - x2) % P != 0:
        x = x * SQRT_M1 % P
    if (x * x - x2) % P != 0:
        return None
    if (x & 1) != sign:
        x = P - x
    return x


GY = 4 * pow(5, P - 2, P) % P
GX = _recover_x(GY, 0)
G = (GX, GY, 1, GX * GY % P)


def _compress(pt):
    zinv = pow(pt[2], P - 2, P)
    x, y = pt[0] * zinv % P, pt[1] * zinv % P
    return int.to_bytes(y | ((x & 1) << 255), 32, "little")


def _decompress(s):
    if len(s) != 32:
        return None
    y = int.from_bytes(s, "little")
    sign = y >> 255
    y &= (1 << 255) - 1
    x = _recover_x(y, sign)
    return None if x is None else (x, y, 1, x * y % P)


def _h(m):
    return int.from_bytes(hashlib.sha512(m).digest(), "little")


def _expand(secret):
    if len(secret) != 32:
        raise ValueError("an Ed25519 secret seed is 32 bytes")
    h = hashlib.sha512(secret).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a, h[32:]


def public_key(secret: bytes) -> bytes:
    a, _ = _expand(secret)
    return _compress(_mul(a, G))


def sign(secret: bytes, msg: bytes) -> bytes:
    a, prefix = _expand(secret)
    pub = _compress(_mul(a, G))
    r = _h(prefix + msg) % L
    rs = _compress(_mul(r, G))
    s = (r + _h(rs + pub + msg) * a) % L
    return rs + int.to_bytes(s, 32, "little")


def verify(pub: bytes, msg: bytes, sig: bytes) -> bool:
    if len(pub) != 32 or len(sig) != 64:
        return False
    a = _decompress(pub)
    r = _decompress(sig[:32])
    if a is None or r is None:
        return False
    s = int.from_bytes(sig[32:], "little")
    if s >= L:
        return False
    h = _h(sig[:32] + pub + msg) % L
    return _equal(_mul(s, G), _add(r, _mul(h, a)))


# ---- files --------------------------------------------------------------------------------------------------------


def read_hex(path: Path) -> bytes:
    return bytes.fromhex(path.read_text().strip())


def sign_file(path: Path, key: Path) -> Path:
    sig = sign(read_hex(key), path.read_bytes())
    out = path.with_name(path.name + ".sig")
    out.write_text(base64.b64encode(sig).decode() + "\n")
    return out


def verify_file(path: Path, pub: Path) -> bool:
    sigp = path.with_name(path.name + ".sig")
    if not sigp.exists():
        return False
    try:
        sig = base64.b64decode(sigp.read_text().strip(), validate=True)
    except ValueError:
        return False
    return verify(read_hex(pub), path.read_bytes(), sig)


def make_manifest(root: Path, name: str, version: int) -> dict:
    files = []
    for p in sorted(root.rglob("*")):
        if p.is_file():
            data = p.read_bytes()
            files.append({"path": p.relative_to(root).as_posix(), "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
    return {"name": name, "version": version, "files": files}


def keygen(out: Path) -> tuple[Path, Path]:
    seed = os.urandom(32)
    k, p = out.with_suffix(".key"), out.with_suffix(".pub")
    k.write_text(seed.hex() + "\n")
    os.chmod(k, 0o600)
    p.write_text(public_key(seed).hex() + "\n")
    return k, p


# ---- self-test ----------------------------------------------------------------------------------------------------

RFC_VECTORS = [  # RFC 8032 section 7.1, tests 1 and 2: secret, public, message, signature
    ("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
     "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
     "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"),
    ("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
     "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
     "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"),
]


def selftest() -> int:
    fails = []
    for i, (sk, pk, msg, sig) in enumerate(RFC_VECTORS, 1):
        sk_b, msg_b = bytes.fromhex(sk), bytes.fromhex(msg)
        if public_key(sk_b).hex() != pk:
            fails.append(f"RFC 8032 test {i}: public key")
        if sign(sk_b, msg_b).hex() != sig:
            fails.append(f"RFC 8032 test {i}: signature")
        if not verify(bytes.fromhex(pk), msg_b, bytes.fromhex(sig)):
            fails.append(f"RFC 8032 test {i}: verify")
        bad = bytearray(bytes.fromhex(sig))
        bad[5] ^= 1
        if verify(bytes.fromhex(pk), msg_b, bytes(bad)):
            fails.append(f"RFC 8032 test {i}: a flipped bit still verifies")
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)
        k, p = keygen(r / "live")
        cfg = r / "config.txt"
        cfg.write_text("ludens-config 1\nversion 3\ndemo.main.speed = 7\n")
        sign_file(cfg, k)
        if not verify_file(cfg, p):
            fails.append("a signed config verifies")
        cfg.write_text("ludens-config 1\nversion 3\ndemo.main.speed = 20\n")
        if verify_file(cfg, p):
            fails.append("an edited config must not verify")
        (r / "pack/maps").mkdir(parents=True)
        (r / "pack/maps/a.bin").write_bytes(b"abc")
        (r / "pack/b.txt").write_bytes(b"")
        m = make_manifest(r / "pack", "winter", 2)
        want = [{"path": "b.txt", "bytes": 0, "sha256": hashlib.sha256(b"").hexdigest()},
                {"path": "maps/a.bin", "bytes": 3, "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]
        if m != {"name": "winter", "version": 2, "files": want}:
            fails.append(f"manifest: {m}")
    for f in fails:
        print("live_ops selftest FAIL:", f)
    print("live_ops selftest:", "ok (RFC 8032 vectors 1 and 2, sign / verify / tamper, manifest)" if not fails else f"{len(fails)} failed")
    return 1 if fails else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sp = ap.add_subparsers(dest="cmd", required=True)
    g = sp.add_parser("keygen")
    g.add_argument("out", type=Path)
    s = sp.add_parser("sign")
    s.add_argument("file", type=Path)
    s.add_argument("--key", type=Path, required=True)
    v = sp.add_parser("verify")
    v.add_argument("file", type=Path)
    v.add_argument("--pub", type=Path, required=True)
    pk = sp.add_parser("pack")
    pk.add_argument("dir", type=Path)
    pk.add_argument("--name", required=True)
    pk.add_argument("--version", type=int, required=True)
    pk.add_argument("--out", type=Path, required=True)
    pk.add_argument("--key", type=Path)
    a = ap.parse_args(argv)
    if a.cmd == "keygen":
        k, p = keygen(a.out)
        print(f"live_ops: wrote {k} (secret, keep it out of the repository) and {p}")
    elif a.cmd == "sign":
        print(f"live_ops: wrote {sign_file(a.file, a.key)}")
    elif a.cmd == "verify":
        ok = verify_file(a.file, a.pub)
        print(f"live_ops: {a.file}: signature {'holds' if ok else 'does NOT hold'}")
        return 0 if ok else 1
    elif a.cmd == "pack":
        m = make_manifest(a.dir, a.name, a.version)
        a.out.write_text(json.dumps(m, indent=1) + "\n")
        print(f"live_ops: {a.out}: {len(m['files'])} files, {sum(f['bytes'] for f in m['files'])} bytes")
        if a.key:
            print(f"live_ops: wrote {sign_file(a.out, a.key)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
