#!/usr/bin/env python3
"""The editor's icons (#10): SVG shapes on a 22 x 22 grid, as they are for the panels the page draws (editor/web/), and
those the module draws (`MODULE`) flattened to the polylines editor/icons.mojo draws from.

    python3 scripts/assets/make_editor_icons.py            # write editor/icon_lines.mojo and editor/web/icons.mjs from assets/icon/editor_icons.json
    python3 scripts/assets/make_editor_icons.py --check    # exit 1 when a file is not what the JSON gives
    python3 scripts/assets/make_editor_icons.py --selftest

The JSON maps a name to SVG elements (`path`, `rect`, `circle`, `ellipse`), stroked 1.8 units wide with round ends;
`fill="currentColor"` fills one instead, `stroke-dasharray` cuts it into dashes. The icons were drawn for this editor's
design boards and are part of this repository (no third-party icon set). Curves become chords of at most 0.03 units of
error, coordinates are kept in 1/20 unit. Standard library only."""
import argparse
import itertools
import json
import math
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SOURCE = ROOT / "assets/icon/editor_icons.json"
TARGET = ROOT / "editor/icon_lines.mojo"
PAGE = ROOT / "editor/web/icons.mjs"
ARGS = {"M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "A": 7, "Z": 0}
UNIT = 20
MODULE = ("check", "warn")  # what the module draws, on its messages; the page draws all of them


def path_tokens(d):
    """Commands with their numbers. An arc's two flags may be written with no space after them (`0 013 0`)."""
    out, i = [], 0
    cmd = None
    while i < len(d):
        ch = d[i]
        if ch in " ,\n":
            i += 1
        elif ch.isalpha():
            cmd = ch
            i += 1
            if cmd in "Zz":
                out.append((cmd, []))
        else:
            nums = []
            for a in range(ARGS[cmd.upper()]):
                while d[i] in " ,":
                    i += 1
                if cmd in "Aa" and a in (3, 4):
                    nums.append(float(d[i]))
                    i += 1
                    continue
                m = re.compile(r"[-+]?(?:\d+\.?\d*|\.\d+)").match(d, i)
                if not m:
                    raise ValueError(f"path {d!r}: number expected at {i}")
                nums.append(float(m.group()))
                i = m.end()
            out.append((cmd, nums))
            if cmd == "M":
                cmd = "L"
            elif cmd == "m":
                cmd = "l"
    return out


def cubic(p0, p1, p2, p3):
    n = 12
    pts = []
    for i in range(1, n + 1):
        t = i / n
        u = 1 - t
        pts.append(tuple(u**3 * a + 3 * u * u * t * b + 3 * u * t * t * c + t**3 * e for a, b, c, e in zip(p0, p1, p2, p3, strict=True)))
    return pts


def arc(p0, rx, ry, phi, large, sweep, p1):
    """SVG 1.1 F.6.5: endpoint to center form, then chords."""
    if p0 == p1 or rx == 0 or ry == 0:
        return [p1]
    c, s = math.cos(math.radians(phi)), math.sin(math.radians(phi))
    dx, dy = (p0[0] - p1[0]) / 2, (p0[1] - p1[1]) / 2
    x, y = c * dx + s * dy, -s * dx + c * dy
    grow = math.sqrt(max(1.0, x * x / rx**2 + y * y / ry**2))
    rx, ry = rx * grow, ry * grow
    num = max(0.0, rx**2 * ry**2 - rx**2 * y * y - ry**2 * x * x)
    k = math.sqrt(num / (rx**2 * y * y + ry**2 * x * x)) * (-1 if large == sweep else 1)
    cx, cy = k * rx * y / ry, -k * ry * x / rx
    mx, my = c * cx - s * cy + (p0[0] + p1[0]) / 2, s * cx + c * cy + (p0[1] + p1[1]) / 2
    a0 = math.atan2((y - cy) / ry, (x - cx) / rx)
    da = math.atan2((-y - cy) / ry, (-x - cx) / rx) - a0
    if sweep and da < 0:
        da += 2 * math.pi
    elif not sweep and da > 0:
        da -= 2 * math.pi
    n = max(2, math.ceil(abs(da) / (2 * math.acos(max(0.0, 1 - 0.03 / max(rx, ry))))))
    pts = []
    for i in range(1, n + 1):
        a = a0 + da * i / n
        ex, ey = rx * math.cos(a), ry * math.sin(a)
        pts.append((mx + c * ex - s * ey, my + s * ex + c * ey))
    pts[-1] = p1
    return pts


def path_lines(d):
    lines, cur, at, start, ctrl = [], [], (0.0, 0.0), (0.0, 0.0), None
    for cmd, v in path_tokens(d):
        up, rel = cmd.upper(), cmd.islower()
        ox, oy = at if rel else (0.0, 0.0)
        last_ctrl, ctrl = ctrl, None
        if up == "M":
            if len(cur) > 1:
                lines.append(cur)
            at = start = (ox + v[0], oy + v[1])
            cur = [at]
            continue
        if up == "Z":
            cur.append(start)
            lines.append(cur)
            at, cur = start, [start]
            continue
        if up == "L":
            pts = [(ox + v[0], oy + v[1])]
        elif up == "H":
            pts = [(ox + v[0], at[1])]
        elif up == "V":
            pts = [(at[0], oy + v[0])]
        elif up == "C":
            q = [(ox + v[i], oy + v[i + 1]) for i in (0, 2, 4)]
            pts, ctrl = cubic(at, *q), q[1]
        elif up == "S":
            q = [(ox + v[i], oy + v[i + 1]) for i in (0, 2)]
            c1 = (2 * at[0] - last_ctrl[0], 2 * at[1] - last_ctrl[1]) if last_ctrl else at
            pts, ctrl = cubic(at, c1, *q), q[0]
        else:
            pts = arc(at, v[0], v[1], v[2], int(v[3]), int(v[4]), (ox + v[5], oy + v[6]))
        cur += pts
        at = pts[-1]
    if len(cur) > 1:
        lines.append(cur)
    return lines


def dashes(line, pattern):
    out, cur, k, left, on = [], [line[0]], 0, pattern[0], True
    for a, b in itertools.pairwise(line):
        span = math.dist(a, b)
        done = 0.0
        while span - done > left:
            done += left
            p = tuple(x + (y - x) * done / span for x, y in zip(a, b, strict=True))
            if on:
                out.append(cur + [p])
            on, k = not on, (k + 1) % len(pattern)
            left, cur = pattern[k], [p]
        left -= span - done
        cur.append(b)
    if on and len(cur) > 1:
        out.append(cur)
    return out


def icon_lines(svg):
    """[(filled, [(x, y), ...])] of one icon."""
    out = []
    for el in ET.fromstring(f"<g>{svg}</g>"):
        g = {k: float(v) for k, v in el.attrib.items() if k in ("x", "y", "width", "height", "rx", "ry", "cx", "cy", "r")}
        if el.tag == "path":
            lines = path_lines(el.attrib["d"])
        elif el.tag == "rect":
            x, y, w, h, r = g["x"], g["y"], g["width"], g["height"], g.get("rx", 0)
            lines = path_lines(f"M{x + r} {y}H{x + w - r}A{r} {r} 0 0 1 {x + w} {y + r}V{y + h - r}A{r} {r} 0 0 1 {x + w - r} {y + h}"
                               f"H{x + r}A{r} {r} 0 0 1 {x} {y + h - r}V{y + r}A{r} {r} 0 0 1 {x + r} {y}Z")
        else:
            rx, ry = g.get("rx", g.get("r")), g.get("ry", g.get("r"))
            lines = path_lines(f"M{g['cx'] - rx} {g['cy']}A{rx} {ry} 0 0 1 {g['cx'] + rx} {g['cy']}A{rx} {ry} 0 0 1 {g['cx'] - rx} {g['cy']}")
        if "stroke-dasharray" in el.attrib:
            pattern = [float(t) for t in el.attrib["stroke-dasharray"].split()]
            lines = [d for line in lines for d in dashes(line, pattern)]
        out += [(el.attrib.get("fill") == "currentColor", line) for line in lines]
    return out


def encode(svg):
    parts = []
    for filled, line in icon_lines(svg):
        pts = [(round(x * UNIT), round(y * UNIT)) for x, y in line]
        pts = [p for i, p in enumerate(pts) if i == 0 or p != pts[i - 1]]
        if any(not 0 <= v <= 22 * UNIT for p in pts for v in p):
            raise ValueError(f"outside the 22 x 22 grid: {svg}")
        parts.append(("f " if filled else "s ") + " ".join(f"{x} {y}" for x, y in pts))
    return ";".join(parts)


def generate(icons):
    out = ['"""The icons that the editor module draws, as polylines: generated by scripts/assets/make_editor_icons.py from assets/icon/editor_icons.json.',
           "", "`IC_*` is an icon's index. `icon_lines()` gives each one's shapes, `;` between them: `s` stroked or `f` filled, then",
           f'x y pairs in 1/{UNIT} of the 22 x 22 grid\'s unit (editor/icons.mojo draws them)."""', ""]
    out += [f"comptime IC_{n.upper()} = {i}" for i, n in enumerate(icons)]
    out += [f"comptime ICON_COUNT = {len(icons)}", "", "", "def icon_lines() -> List[String]:", "    var out = List[String]()"]
    out += [f'    out.append("{encode(svg)}")' for svg in icons.values()]
    out += ["    return out^", ""]
    return "\n".join(out)


def generate_page(icons):
    out = ["// The editor's icons, each the inside of an SVG of 22 x 22: generated by scripts/assets/make_editor_icons.py from",
           "// assets/icon/editor_icons.json. They are stroked 1.8 units wide with round ends (panel.css).", "export const ICONS = {"]
    for name, svg in icons.items():
        if "'" in svg or not name.isidentifier():
            raise ValueError(f"icon {name} does not fit a JavaScript string")
        out.append(f"  {name}: '{svg}',")
    return "\n".join([*out, "};", ""])


def selftest():
    a = path_lines("M15 4a1 1 0 00-1-1H4")[0]
    assert a[0] == (15, 4) and a[-1] == (4, 3) and all(abs(math.dist(p, (14, 4)) - 1) < 1e-6 for p in a[:-1]), a
    assert path_lines("M1 1h2v2z")[0] == [(1, 1), (3, 1), (3, 3), (1, 1)]
    assert len(dashes([(0, 0), (10, 0)], [3, 2])) == 2
    s = path_lines("M0 0C0 1 1 2 2 2S4 3 4 4")[0]
    assert s[-1] == (4, 4) and s[13][1] > 2 - 1e-9 and abs(s[13][1] - 2) < 0.05  # leaves the joint level, as it came in
    try:
        encode('<path d="M0 0h23"/>')
    except ValueError:
        pass
    else:
        raise AssertionError("a point outside the grid was taken")
    assert generate_page({"add": '<path d="M1 1h2"/>'}).endswith("export const ICONS = {\n  add: '<path d=\"M1 1h2\"/>',\n};\n")
    print("make_editor_icons: selftest passed")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        selftest()
        return 0
    icons = json.loads(SOURCE.read_text())
    stale = 0
    for target, text in ((TARGET, generate({n: icons[n] for n in MODULE})), (PAGE, generate_page(icons))):
        if not args.check:
            target.write_text(text)
            print(f"{len(text)} bytes -> {target.relative_to(ROOT)}")
        elif not target.exists() or target.read_text() != text:
            print(f"{target.relative_to(ROOT)} is not what {SOURCE.relative_to(ROOT)} gives; run scripts/assets/make_editor_icons.py")
            stale = 1
    return stale


if __name__ == "__main__":
    sys.exit(main())
