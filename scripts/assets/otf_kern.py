#!/usr/bin/env python3
"""Read pair kerning and two vertical metrics from an OpenType / TrueType file, standard library only (ludens-engine #198).

`read(path_or_bytes)` returns `Kern`: units per em, `cap_height` and `x_height` (OS/2 version 2 or later, else 0), the
`cmap` (code point -> glyph id) and `pair(left_cp, right_cp)`, the horizontal adjustment in font units applied after
`left` when `right` follows it. Pairs come from the GPOS lookups of every `kern` feature (pair adjustment, lookup type 2,
formats 1 and 2, also inside extension lookups, type 9), adding the first value record's XAdvance; when the font has no
GPOS kerning the legacy `kern` table (format 0) is used. Contextual kerning and mark positioning are not read.

    python3 scripts/assets/otf_kern.py FONT "AV" "To" ...   # prints the adjustment of each pair in font units
    python3 scripts/assets/otf_kern.py --selftest           # a synthetic font: both pair formats, an extension lookup, kern table
"""
import struct
import sys
from pathlib import Path


def _u16(b: bytes, o: int) -> int:
    return struct.unpack_from(">H", b, o)[0]


def _i16(b: bytes, o: int) -> int:
    return struct.unpack_from(">h", b, o)[0]


def _u32(b: bytes, o: int) -> int:
    return struct.unpack_from(">I", b, o)[0]


def tables(data: bytes) -> dict[str, tuple[int, int]]:
    n = _u16(data, 4)
    out = {}
    for i in range(n):
        o = 12 + 16 * i
        out[data[o:o + 4].decode("latin-1")] = (_u32(data, o + 8), _u32(data, o + 12))
    return out


def read_cmap(data: bytes, off: int) -> dict[int, int]:
    """Unicode subtable: format 12 if present, else format 4."""
    n = _u16(data, off + 2)
    best = None
    for i in range(n):
        pid, eid, sub = _u16(data, off + 4 + 8 * i), _u16(data, off + 6 + 8 * i), _u32(data, off + 8 + 8 * i)
        fmt = _u16(data, off + sub)
        if (pid, eid, fmt) in ((3, 10, 12), (0, 4, 12), (0, 6, 12)):
            best = off + sub
            break
        if fmt == 4 and (pid == 0 or (pid, eid) == (3, 1)) and best is None:
            best = off + sub
    m: dict[int, int] = {}
    if best is None:
        return m
    fmt = _u16(data, best)
    if fmt == 12:
        groups = _u32(data, best + 12)
        for g in range(groups):
            o = best + 16 + 12 * g
            start, end, gid = _u32(data, o), _u32(data, o + 4), _u32(data, o + 8)
            for cp in range(start, end + 1):
                m[cp] = gid + cp - start
        return m
    segx2 = _u16(data, best + 6)
    ends = best + 14
    starts = ends + segx2 + 2
    deltas = starts + segx2
    ranges = deltas + segx2
    for s in range(segx2 // 2):
        end, start = _u16(data, ends + 2 * s), _u16(data, starts + 2 * s)
        delta, ro = _i16(data, deltas + 2 * s), _u16(data, ranges + 2 * s)
        for cp in range(start, end + 1):
            if cp == 0xFFFF:
                continue
            if ro == 0:
                gid = (cp + delta) & 0xFFFF
            else:
                gid = _u16(data, ranges + 2 * s + ro + 2 * (cp - start))
                if gid:
                    gid = (gid + delta) & 0xFFFF
            if gid:
                m[cp] = gid
    return m


def coverage(data: bytes, off: int) -> dict[int, int]:
    """glyph id -> coverage index."""
    fmt = _u16(data, off)
    out = {}
    if fmt == 1:
        for i in range(_u16(data, off + 2)):
            out[_u16(data, off + 4 + 2 * i)] = i
    elif fmt == 2:
        for r in range(_u16(data, off + 2)):
            o = off + 4 + 6 * r
            start, end, idx = _u16(data, o), _u16(data, o + 2), _u16(data, o + 4)
            for g in range(start, end + 1):
                out[g] = idx + g - start
    return out


def class_def(data: bytes, off: int) -> dict[int, int]:
    fmt = _u16(data, off)
    out = {}
    if fmt == 1:
        start = _u16(data, off + 2)
        for i in range(_u16(data, off + 4)):
            out[start + i] = _u16(data, off + 6 + 2 * i)
    elif fmt == 2:
        for r in range(_u16(data, off + 2)):
            o = off + 4 + 6 * r
            for g in range(_u16(data, o), _u16(data, o + 2) + 1):
                out[g] = _u16(data, o + 4)
    return out


def value_size(fmt: int) -> int:
    return 2 * bin(fmt & 0xFF).count("1")


def x_advance(data: bytes, off: int, fmt: int) -> int:
    """XAdvance of a value record (bit 2 of the value format), 0 when the record has none."""
    if not fmt & 4:
        return 0
    skip = 2 * bin(fmt & 3).count("1")
    return _i16(data, off + skip)


class PairSub:
    """One pair-adjustment subtable: `get(g1, g2)` is the XAdvance of the first glyph, or None when it does not apply."""

    def __init__(self, data: bytes, off: int):
        self.fmt = _u16(data, off)
        self.cov = coverage(data, off + _u16(data, off + 2))
        vf1, vf2 = _u16(data, off + 4), _u16(data, off + 6)
        rec = 2 + value_size(vf1) + value_size(vf2)
        self.pairs: dict[tuple[int, int], int] = {}
        if self.fmt == 1:
            n = _u16(data, off + 8)
            for g1, ci in self.cov.items():
                if ci >= n:
                    continue
                ps = off + _u16(data, off + 10 + 2 * ci)
                for k in range(_u16(data, ps)):
                    o = ps + 2 + rec * k
                    self.pairs[(g1, _u16(data, o))] = x_advance(data, o + 2, vf1)
        elif self.fmt == 2:
            self.c1 = class_def(data, off + _u16(data, off + 8))
            self.c2 = class_def(data, off + _u16(data, off + 10))
            n1, n2 = _u16(data, off + 12), _u16(data, off + 14)
            rec2 = value_size(vf1) + value_size(vf2)  # a class-2 record has no glyph id
            self.table = [[x_advance(data, off + 16 + rec2 * (a * n2 + b), vf1) for b in range(n2)] for a in range(n1)]

    def get(self, g1: int, g2: int) -> int | None:
        if g1 not in self.cov:
            return None
        if self.fmt == 1:
            return self.pairs.get((g1, g2))
        if self.fmt == 2:
            a, b = self.c1.get(g1, 0), self.c2.get(g2, 0)
            if a < len(self.table) and b < len(self.table[a]):
                return self.table[a][b]
            return 0
        return None


def gpos_kern(data: bytes, off: int) -> list[list[PairSub]]:
    """The pair-adjustment subtables of each lookup used by a `kern` feature, lookups in index order."""
    feat_list = off + _u16(data, off + 6)
    lookup_list = off + _u16(data, off + 8)
    idx: set[int] = set()
    for f in range(_u16(data, feat_list)):
        o = feat_list + 2 + 6 * f
        if data[o:o + 4] != b"kern":
            continue
        fo = feat_list + _u16(data, o + 4)
        for k in range(_u16(data, fo + 2)):
            idx.add(_u16(data, fo + 4 + 2 * k))
    out = []
    for li in sorted(idx):
        lo = lookup_list + _u16(data, lookup_list + 2 + 2 * li)
        kind = _u16(data, lo)
        subs = []
        for s in range(_u16(data, lo + 4)):
            so = lo + _u16(data, lo + 6 + 2 * s)
            k = kind
            if kind == 9:
                k = _u16(data, so + 2)
                so = so + _u32(data, so + 4)
            if k == 2:
                subs.append(PairSub(data, so))
        out.append(subs)
    return out


def kern_table(data: bytes, off: int) -> dict[tuple[int, int], int]:
    out = {}
    if _u16(data, off) != 0:
        return out
    o = off + 4
    for _ in range(_u16(data, off + 2)):
        length, cov = _u16(data, o + 2), _u16(data, o + 4)
        if cov >> 8 == 0 and cov & 1:  # format 0, horizontal
            for k in range(_u16(data, o + 6)):
                p = o + 14 + 6 * k
                out[(_u16(data, p), _u16(data, p + 2))] = _i16(data, p + 4)
        o += length
    return out


class Kern:
    def __init__(self, data: bytes):
        t = tables(data)
        self.upem = _u16(data, t["head"][0] + 18)
        self.cap_height = self.x_height = 0
        if "OS/2" in t:
            o, n = t["OS/2"]
            if _u16(data, o) >= 2 and n >= 90:
                self.x_height, self.cap_height = _i16(data, o + 86), _i16(data, o + 88)
        self.cmap = read_cmap(data, t["cmap"][0])
        self.lookups = gpos_kern(data, t["GPOS"][0]) if "GPOS" in t else []
        self.legacy = kern_table(data, t["kern"][0]) if ("kern" in t and not any(self.lookups)) else {}

    def pair(self, left: int, right: int) -> int:
        g1, g2 = self.cmap.get(left), self.cmap.get(right)
        if g1 is None or g2 is None:
            return 0
        if self.legacy:
            return self.legacy.get((g1, g2), 0)
        total = 0
        for subs in self.lookups:
            for s in subs:
                v = s.get(g1, g2)
                if v is not None:
                    total += v
                    break
        return total


def read(src: str | Path | bytes) -> Kern:
    return Kern(src if isinstance(src, bytes) else Path(src).read_bytes())


# ---- selftest: a font with only the tables this reader looks at


def _synthetic() -> bytes:
    """head (upem 1000), OS/2 v2 (x 500, cap 700), cmap format 4 (A=1 V=2 T=3 o=4), GPOS with one kern feature over two
    lookups: lookup 0 = PairPos format 1 (A,V -80), lookup 1 = extension -> PairPos format 2 (class T x class o -60)."""
    head = bytearray(54)
    struct.pack_into(">H", head, 18, 1000)
    os2 = bytearray(96)
    struct.pack_into(">H", os2, 0, 2)
    struct.pack_into(">hh", os2, 86, 500, 700)
    cps = [(0x41, 1), (0x56, 2), (0x54, 3), (0x6F, 4)]
    segs = [(c, c, (g - c) & 0xFFFF) for c, g in cps] + [(0xFFFF, 0xFFFF, 1)]
    n = len(segs)
    sub4 = struct.pack(">HHHHHHH", 4, 0, 0, 2 * n, 0, 0, 0)
    sub4 += b"".join(struct.pack(">H", e) for _, e, _ in segs) + b"\0\0"
    sub4 += b"".join(struct.pack(">H", s) for s, _, _ in segs)
    sub4 += b"".join(struct.pack(">H", d) for _, _, d in segs)
    sub4 += b"\0\0" * n
    sub4 = sub4[:2] + struct.pack(">H", len(sub4)) + sub4[4:]
    cmap = struct.pack(">HHHHI", 0, 1, 3, 1, 12) + sub4
    # lookup 0: PairPos format 1, value format 1 = XAdvance (4)
    cov1 = struct.pack(">HHH", 1, 1, 1)  # glyph A
    pairset = struct.pack(">HHh", 1, 2, -80)
    pp1 = struct.pack(">HHHHHH", 1, 12, 4, 0, 1, 12 + len(cov1)) + cov1 + pairset
    # lookup 1 (extension): PairPos format 2, class1 {T: 1}, class2 {o: 1}, 2 x 2 records
    cov2 = struct.pack(">HHH", 1, 1, 3)
    cd1 = struct.pack(">HHHH", 1, 3, 1, 1)
    cd2 = struct.pack(">HHHH", 1, 4, 1, 1)
    recs = struct.pack(">hhhh", 0, 0, 0, -60)
    head2 = 16 + len(recs)
    pp2 = struct.pack(">HHHHHHHH", 2, head2, 4, 0, head2 + len(cov2), head2 + len(cov2) + len(cd1), 2, 2) + recs + cov2 + cd1 + cd2
    ext = struct.pack(">HHI", 1, 2, 8) + pp2
    look0 = struct.pack(">HHHH", 2, 0, 1, 8) + pp1
    look1 = struct.pack(">HHHH", 9, 0, 1, 8) + ext
    lookups = struct.pack(">HHH", 2, 6, 6 + len(look0)) + look0 + look1
    feats = struct.pack(">H4sH", 1, b"kern", 8) + struct.pack(">HHHH", 0, 2, 0, 1)
    scripts = struct.pack(">H", 0)
    gpos = struct.pack(">HHHHH", 1, 0, 10, 10 + len(scripts), 10 + len(scripts) + len(feats)) + scripts + feats + lookups
    tabs = {"GPOS": gpos, "OS/2": bytes(os2), "cmap": cmap, "head": bytes(head)}
    out = bytearray(struct.pack(">IHHHH", 0x00010000, len(tabs), 0, 0, 0))
    off = 12 + 16 * len(tabs)
    body = bytearray()
    for tag in sorted(tabs):
        out += tag.encode() + struct.pack(">III", 0, off + len(body), len(tabs[tag]))
        body += tabs[tag] + bytes(-len(tabs[tag]) % 4)
    return bytes(out + body)


def selftest() -> int:
    k = read(_synthetic())
    assert (k.upem, k.x_height, k.cap_height) == (1000, 500, 700), (k.upem, k.x_height, k.cap_height)
    assert k.cmap == {0x41: 1, 0x56: 2, 0x54: 3, 0x6F: 4}, k.cmap
    got = {p: k.pair(ord(p[0]), ord(p[1])) for p in ("AV", "VA", "To", "oT", "AT", "xy")}
    assert got == {"AV": -80, "VA": 0, "To": -60, "oT": 0, "AT": 0, "xy": 0}, got
    print(f"otf_kern selftest: ok ({got})")
    return 0


def main() -> int:
    if sys.argv[1:] == ["--selftest"]:
        return selftest()
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    k = read(sys.argv[1])
    print(f"units per em {k.upem}, cap height {k.cap_height}, x height {k.x_height}, {len(k.cmap)} code points")
    for p in sys.argv[2:]:
        print(f"{p}: {k.pair(ord(p[0]), ord(p[1]))}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
