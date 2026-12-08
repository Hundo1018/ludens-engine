#!/usr/bin/env python3
"""Voice-over timing into `.lvo` files, and the CI report of lines without voice (docs/voice.md, ludens-engine #166).

    python3 scripts/vo_import.py textgrid FILE.TextGrid --key KEY --lang LANG --clip PATH [--tier phones] >> lines.lvo
    python3 scripts/vo_import.py rhubarb FILE.json --key KEY --lang LANG --clip PATH >> lines.lvo
    python3 scripts/vo_import.py check LINES.lvo --keys KEYS.txt --lang LANG [--strict]
    python3 scripts/vo_import.py --selftest

Aligners (chosen 2026-12-08, recorded in docs/voice.md): the Montreal Forced Aligner (MIT licence) writes a Praat
TextGrid with a phone tier in ARPAbet; Rhubarb Lip Sync (MIT licence) writes JSON mouth cues A-H and X, which map to
visemes here. Neither runs in CI; their output files are imported once per recording and committed. Hand marks are
written straight into the `.lvo` file.

`check` lists every key of KEYS.txt (one line key per line, `#` comments) with no `line` row in LANG: those lines play
as text only, with a timed duration. It prints the count and exits 1 with `--strict`. Standard library only."""
import argparse
import json
import re
import sys
import tempfile
from pathlib import Path

RHUBARB = {"A": "PP", "B": "kk", "C": "E", "D": "aa", "E": "oh", "F": "ou", "G": "FF", "H": "nn", "X": "sil"}


def textgrid_marks(text: str, tier: str) -> tuple[int, list[tuple[int, int, str]]]:
    """(xmax in ms, [(start ms, end ms, label)]) of the interval tier named `tier` of a long-format TextGrid."""
    blocks = re.split(r"\n\s*item \[\d+\]:", text)
    for b in blocks[1:]:
        name = re.search(r'name = "([^"]*)"', b)
        if not name or name.group(1) != tier:
            continue
        xmax = float(re.search(r"xmax = ([\d.]+)", b).group(1))
        out = []
        for m in re.finditer(r'xmin = ([\d.]+)\s*\n\s*xmax = ([\d.]+)\s*\n\s*text = "([^"]*)"', b):
            a, z, lab = round(float(m.group(1)) * 1000), round(float(m.group(2)) * 1000), m.group(3).strip()
            out.append((a, z, lab or "sil"))
        return round(xmax * 1000), out
    raise SystemExit(f"vo_import: no tier `{tier}`")


def rhubarb_marks(data: dict) -> tuple[int, list[tuple[int, int, str]]]:
    cues = data["mouthCues"]
    end = round(float(data.get("metadata", {}).get("duration", cues[-1]["end"])) * 1000)
    return end, [(round(c["start"] * 1000), round(c["end"] * 1000), RHUBARB[c["value"]]) for c in cues]


def lvo_rows(key: str, lang: str, clip: str, dur: int, marks: list) -> str:
    rows = [f"line {key} {lang} {clip} {dur}"]
    for a, z, lab in marks:
        if z > a:
            rows.append(f"mark {a} {z} {lab}")
    return "\n".join(rows) + "\n"


def voiced(lvo: str, lang: str) -> set[str]:
    return {w[1] for w in (ln.split() for ln in lvo.splitlines()) if len(w) == 5 and w[0] == "line" and w[2] == lang}


def check(lvo: Path, keys: Path, lang: str, strict: bool) -> int:
    want = [k.strip() for k in keys.read_text().splitlines() if k.strip() and not k.startswith("#")]
    have = voiced(lvo.read_text(), lang)
    missing = [k for k in want if k not in have]
    for k in missing:
        print(f"  text only: {k} ({lang})")
    print(f"vo_import: {len(want) - len(missing)}/{len(want)} lines voiced in {lang}, {len(missing)} play as text only")
    return 1 if strict and missing else 0


TG = '''File type = "ooTextFile"
Object class = "TextGrid"
xmin = 0
xmax = 0.62
tiers? <exists>
size = 2
item []:
    item [1]:
        class = "IntervalTier"
        name = "words"
        xmin = 0
        xmax = 0.62
        intervals: size = 1
        intervals [1]:
            xmin = 0
            xmax = 0.62
            text = "welcome"
    item [2]:
        class = "IntervalTier"
        name = "phones"
        xmin = 0
        xmax = 0.62
        intervals: size = 4
        intervals [1]:
            xmin = 0
            xmax = 0.1
            text = ""
        intervals [2]:
            xmin = 0.1
            xmax = 0.25
            text = "W"
        intervals [3]:
            xmin = 0.25
            xmax = 0.4
            text = "EH1"
        intervals [4]:
            xmin = 0.4
            xmax = 0.62
            text = "L"
'''


def selftest() -> int:
    fails = []
    dur, marks = textgrid_marks(TG, "phones")
    if dur != 620 or marks != [(0, 100, "sil"), (100, 250, "W"), (250, 400, "EH1"), (400, 620, "L")]:
        fails.append(f"textgrid {dur} {marks}")
    rd, rm = rhubarb_marks({"metadata": {"duration": 0.5}, "mouthCues": [{"start": 0, "end": 0.2, "value": "X"},
                                                                         {"start": 0.2, "end": 0.5, "value": "D"}]})
    if rd != 500 or rm != [(0, 200, "sil"), (200, 500, "aa")]:
        fails.append(f"rhubarb {rd} {rm}")
    rows = lvo_rows("dlg.a", "en", "vo/a.lsound", dur, marks)
    if not rows.startswith("line dlg.a en vo/a.lsound 620\nmark 0 100 sil\n"):
        fails.append("lvo rows: " + rows)
    with tempfile.TemporaryDirectory() as d:
        lvo, keys = Path(d) / "a.lvo", Path(d) / "k.txt"
        lvo.write_text("ludens-vo 1\n" + rows)
        keys.write_text("dlg.a\ndlg.b\n")
        if check(lvo, keys, "en", strict=True) != 1 or check(lvo, keys, "en", strict=False) != 0:
            fails.append("check: one missing line fails only with --strict")
    for f in fails:
        print("vo_import selftest FAIL:", f)
    print(f"vo_import selftest: {4 - len(fails)}/4")
    return 1 if fails else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sp = ap.add_subparsers(dest="cmd", required=True)
    for name in ("textgrid", "rhubarb"):
        p = sp.add_parser(name)
        p.add_argument("file", type=Path)
        p.add_argument("--key", required=True)
        p.add_argument("--lang", required=True)
        p.add_argument("--clip", required=True)
        if name == "textgrid":
            p.add_argument("--tier", default="phones")
    c = sp.add_parser("check")
    c.add_argument("lvo", type=Path)
    c.add_argument("--keys", type=Path, required=True)
    c.add_argument("--lang", required=True)
    c.add_argument("--strict", action="store_true")
    a = ap.parse_args(argv)
    if a.cmd == "check":
        return check(a.lvo, a.keys, a.lang, a.strict)
    if a.cmd == "textgrid":
        dur, marks = textgrid_marks(a.file.read_text(), a.tier)
    else:
        dur, marks = rhubarb_marks(json.loads(a.file.read_text()))
    sys.stdout.write(lvo_rows(a.key, a.lang, a.clip, dur, marks))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
