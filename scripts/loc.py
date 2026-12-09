#!/usr/bin/env python3
"""Localization workflow (ludens-engine #158): string tables kept as gettext PO files, handed to translators and back,
checked in CI, and turned into the Mojo `Localizer` a game runs with (ui/loc.mojo).

A folder holds one PO file per locale, `<dir>/<locale>.po`. The source locale's file is the source of truth:

    msgctxt "hud.paused"                  the key
    msgid "PAUSED"                        the source text
    msgstr "PAUSED"
    #. Banner in the middle of the screen while the game is paused      context for translators
    #. max_len: 10                        maximum length in code points
    #. box: 160 20                        the UI box: width in pixels at a font size in pixels (overflow check)
    #: shots/hud.paused.png               a screenshot

A plural entry has `msgid_plural` and `msgstr[i]` in gettext's order for the language (en: one, other; ru: one, few,
many; zh: other). A translation file has the same keys; its `msgid` is the source text the translator saw. When the
source text changes, the translation is stale: `msgid` no longer equals the source's.

    python3 scripts/loc.py export game/data/strings --locale de -o de.po [--shots DIR]   PO for a translator
    python3 scripts/loc.py import game/data/strings --locale de de.po                    checked, then merged
    python3 scripts/loc.py check  game/data/strings [--font F.lfont] [--strict]           CI: missing, stale, length, box
    python3 scripts/loc.py pseudo game/data/strings -o qps.po                             pseudo-locale (ui/loc.mojo rules)
    python3 scripts/loc.py gen    game/data/strings --func demo_localizer -o game/demo_strings.mojo [--check]
                                  (the docstring starts with game/data/strings/doc.txt)
    python3 scripts/loc.py --selftest

Import refuses a translation whose `{...}` placeholders or `[...]` markup tags (game/rich_text.mojo) differ from the
source's, or whose plural form count is wrong for its language. `check` fails on stale or broken translations, texts
over `max_len`, and texts wider than their box measured with the real font's advances (`.lfont`, ui/sdf_font.mojo),
also for the pseudo-locale; missing translations are listed per language and fail only with `--strict`. XLIFF was not
chosen: PO carries context, character limits, references, plural forms and the previous source text (`#|`) with no
extensions, and every translation tool reads it."""
from __future__ import annotations

import argparse
import re
import struct
import sys
from dataclasses import dataclass, field
from pathlib import Path

SOURCE = "en"

# locale prefix -> (ui/loc.mojo PLURAL_* name, gettext nplurals, Plural-Forms expression, form names in msgstr order)
RULES = {
    "other": ("PLURAL_OTHER", 1, "plural=0;", ["other"]),
    "one_other": ("PLURAL_ONE_OTHER", 2, "plural=(n != 1);", ["one", "other"]),
    "fr": ("PLURAL_FR", 2, "plural=(n > 1);", ["one", "other"]),
    "slavic": (
        "PLURAL_SLAVIC", 3,
        "plural=(n%10==1 && n%100!=11 ? 0 : n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2);",
        ["one", "few", "many"],
    ),
}
_LANG_RULE = {"zh": "other", "ja": "other", "ko": "other", "vi": "other", "th": "other", "fr": "fr", "pt": "fr",
              "ru": "slavic", "uk": "slavic"}


def rule_of(locale: str) -> str:
    return _LANG_RULE.get(locale.split("-")[0].lower(), "one_other")


@dataclass
class Entry:
    key: str
    msgid: str = ""
    plural: str = ""  # msgid_plural
    strs: list[str] = field(default_factory=list)  # msgstr, or msgstr[0..]
    comments: list[str] = field(default_factory=list)  # "#." lines, without the marker
    refs: list[str] = field(default_factory=list)  # "#:" lines
    fuzzy: bool = False
    previous: str = ""  # "#| msgid"

    def note(self, name: str) -> str:
        for c in self.comments:
            if c.startswith(name + ":"):
                return c[len(name) + 1:].strip()
        return ""

    def context(self) -> str:
        return " ".join(c for c in self.comments if not re.match(r"^(max_len|box):", c))


@dataclass
class PoFile:
    headers: dict[str, str] = field(default_factory=dict)
    entries: list[Entry] = field(default_factory=list)

    def get(self, key: str) -> Entry | None:
        for e in self.entries:
            if e.key == key:
                return e
        return None


def _unq(s: str) -> str:
    s = s.strip()
    if not (s.startswith('"') and s.endswith('"')):
        raise ValueError(f"expected a quoted string: {s}")
    s = s[1:-1]
    out = []
    i = 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s):
            out.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\"}.get(s[i + 1], s[i + 1]))
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)


def _q(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t") + '"'


def read_po(text: str, where: str = "po") -> PoFile:
    po = PoFile()
    blocks = re.split(r"\n\s*\n", text.strip() + "\n")
    for bno, block in enumerate(blocks):
        e = Entry("")
        field_name = None
        vals: dict[str, str] = {}
        for raw in block.splitlines():
            line = raw.strip()
            if not line:
                continue
            if line.startswith("#."):
                e.comments.append(line[2:].strip())
            elif line.startswith("#:"):
                e.refs.append(line[2:].strip())
            elif line.startswith("#,"):
                e.fuzzy = "fuzzy" in line
            elif line.startswith("#| msgid"):
                e.previous = _unq(line[len("#| msgid"):])
            elif line.startswith("#"):
                continue
            elif line.startswith('"'):
                if field_name is None:
                    raise ValueError(f"{where}: entry {bno + 1}: text before a keyword")
                vals[field_name] += _unq(line)
            else:
                m = re.match(r"^(msgctxt|msgid_plural|msgid|msgstr(?:\[\d\])?)\s+(.*)$", line)
                if not m:
                    raise ValueError(f"{where}: entry {bno + 1}: cannot read '{line}'")
                field_name = m.group(1)
                vals[field_name] = _unq(m.group(2))
        if "msgid" not in vals:
            continue
        if "msgctxt" not in vals:
            if vals["msgid"] == "":
                for h in vals.get("msgstr", "").split("\n"):
                    if ":" in h:
                        k, v = h.split(":", 1)
                        po.headers[k.strip()] = v.strip()
                continue
            raise ValueError(f"{where}: entry {bno + 1}: no msgctxt (the key)")
        e.key = vals["msgctxt"]
        e.msgid = vals["msgid"]
        e.plural = vals.get("msgid_plural", "")
        if e.plural:
            i = 0
            while f"msgstr[{i}]" in vals:
                e.strs.append(vals[f"msgstr[{i}]"])
                i += 1
        else:
            e.strs = [vals.get("msgstr", "")]
        po.entries.append(e)
    return po


def write_po(po: PoFile) -> str:
    out = ['msgid ""', 'msgstr ""']
    for k, v in po.headers.items():
        out.append(_q(f"{k}: {v}\n"))
    for e in po.entries:
        out.append("")
        for c in e.comments:
            out.append(f"#. {c}")
        for r in e.refs:
            out.append(f"#: {r}")
        if e.fuzzy:
            out.append("#, fuzzy")
        if e.previous:
            out.append(f"#| msgid {_q(e.previous)}")
        out.append(f"msgctxt {_q(e.key)}")
        out.append(f"msgid {_q(e.msgid)}")
        if e.plural:
            out.append(f"msgid_plural {_q(e.plural)}")
            for i, s in enumerate(e.strs):
                out.append(f"msgstr[{i}] {_q(s)}")
        else:
            out.append(f"msgstr {_q(e.strs[0] if e.strs else '')}")
    return "\n".join(out) + "\n"


def headers_for(locale: str, fallback: str = "") -> dict[str, str]:
    r = RULES[rule_of(locale)]
    h = {"Language": locale, "MIME-Version": "1.0", "Content-Type": "text/plain; charset=UTF-8",
         "Plural-Forms": f"nplurals={r[1]}; {r[2]}"}
    if fallback:
        h["X-Ludens-Fallback"] = fallback
    return h


# ---------------------------------------------------------------- folder


class Folder:
    def __init__(self, path: Path, source: str = SOURCE):
        self.path = path
        self.source_locale = source
        self.files: dict[str, PoFile] = {}
        for p in sorted(path.glob("*.po")):
            self.files[p.stem] = read_po(p.read_text(encoding="utf-8"), str(p))
        if source not in self.files:
            raise SystemExit(f"loc: {path} has no {source}.po (the source locale)")

    @property
    def source(self) -> PoFile:
        return self.files[self.source_locale]

    def locales(self) -> list[str]:
        """The source first, then the rest by name."""
        return [self.source_locale] + sorted(k for k in self.files if k != self.source_locale)


def placeholders(s: str) -> list[str]:
    return sorted(re.findall(r"\{[^{}]*\}", s))


def tags(s: str) -> list[str]:
    return sorted(t for t in re.findall(r"\[[^\[\]]*\]", s.replace("[[", "")))


def problems(src: Entry, tr: Entry, locale: str) -> list[str]:
    """What is wrong with translation `tr` of `src` (placeholders, markup, plural forms)."""
    out = []
    forms = RULES[rule_of(locale)][3]
    if src.plural:
        if not tr.plural or len(tr.strs) != len(forms):
            return [f"{src.key}: {locale} needs {len(forms)} plural forms ({', '.join(forms)}), has {len(tr.strs)}"]
    src_texts = [src.msgid, src.plural] if src.plural else [src.msgid]
    want_ph = placeholders(" ".join(src_texts))
    want_tags = tags(src.msgid)
    for i, s in enumerate(tr.strs):
        if not s:
            continue
        ph = placeholders(s)
        if sorted(set(ph)) != sorted(set(want_ph)):
            out.append(f"{src.key}: {locale} form {i} has placeholders {ph}, the source {sorted(set(want_ph))}")
        if tags(s) != want_tags:
            out.append(f"{src.key}: {locale} form {i} has markup {tags(s)}, the source {want_tags}")
    return out


def translated(e: Entry | None) -> bool:
    return e is not None and not e.fuzzy and all(s for s in e.strs) and len(e.strs) > 0


# ---------------------------------------------------------------- font measure


class Font:
    """Glyph advances of an .lfont (scripts/assets/convert_font.py format v1 or v2: the glyph records are the same; v2's
    kerning pairs are not read, as plain HUD text is drawn without kerning)."""

    def __init__(self, data: bytes):
        if data[:4] != b"LFNT" or struct.unpack_from("<I", data, 4)[0] not in (1, 2):
            raise SystemExit("loc: not an .lfont v1 or v2 file")
        n = struct.unpack_from("<I", data, 16)[0]
        self.em = struct.unpack_from("<f", data, 20)[0]
        self.adv: dict[int, float] = {}
        for i in range(n):
            cp, _x, _y, _w, _h, _xo, _yo, adv = struct.unpack_from("<IHHHHhhf", data, 48 + 20 * i)
            self.adv[cp] = adv

    def width(self, text: str, size: float) -> float:
        """Widest line of `text` at em height `size` pixels; a missing code point measures as the box (code point 0)."""
        best = 0.0
        for line in text.split("\n"):
            w = sum(self.adv.get(32 if ord(ch) == 9 else ord(ch), self.adv.get(0, 0.0)) for ch in line)
            best = max(best, w * size / self.em)
        return best


# ---------------------------------------------------------------- pseudo


_ACCENT = {"a": "å", "c": "ç", "d": "ð", "e": "é", "i": "î", "n": "ñ", "o": "ö", "u": "ü", "y": "ý",
           "A": "Å", "C": "Ç", "D": "Ð", "E": "É", "I": "Î", "N": "Ñ", "O": "Ö", "U": "Ü", "Y": "Ý"}


def pseudo_text(text: str) -> str:
    """ui/loc.mojo `pseudo_text`: accented letters outside `{...}`, in brackets, padded with `~` to 40 % more."""
    out = ["["]
    brace = False
    for ch in text:
        if ch == "{":
            brace = True
        out.append(ch if brace else _ACCENT.get(ch, ch))
        if ch == "}":
            brace = False
    out.append("~" * ((len(text) * 4 + 9) // 10))
    out.append("]")
    return "".join(out)


# ---------------------------------------------------------------- commands


def export(folder: Folder, locale: str, shots: Path | None) -> PoFile:
    have = folder.files.get(locale, PoFile())
    out = PoFile(headers_for(locale, folder.source_locale))
    forms = RULES[rule_of(locale)][1]
    for s in folder.source.entries:
        e = Entry(s.key, s.msgid, s.plural, comments=list(s.comments), refs=list(s.refs))
        if shots is not None:
            shot = shots / f"{s.key}.png"
            if shot.exists() and str(shot) not in e.refs:
                e.refs.append(str(shot))
        t = have.get(s.key)
        e.strs = [""] * (forms if s.plural else 1)
        if t is not None and translated(t):
            if t.msgid == s.msgid and t.plural == s.plural:
                e.strs = list(t.strs)
            else:
                e.strs = list(t.strs) if len(t.strs) == len(e.strs) else e.strs
                e.fuzzy = True
                e.previous = t.msgid
        out.entries.append(e)
    return out


def do_import(folder: Folder, locale: str, po: PoFile) -> tuple[PoFile, list[str]]:
    errors = []
    old = folder.files.get(locale, PoFile(headers_for(locale, folder.source_locale)))
    merged = PoFile(headers_for(locale, old.headers.get("X-Ludens-Fallback", folder.source_locale)))
    for s in folder.source.entries:
        t = po.get(s.key)
        keep = old.get(s.key)
        if t is not None and translated(t):
            if t.msgid != s.msgid:
                errors.append(f"{s.key}: translated from '{t.msgid}', the source is now '{s.msgid}' (export again)")
                continue
            p = problems(s, t, locale)
            if p:
                errors.extend(p)
                continue
            merged.entries.append(Entry(s.key, s.msgid, s.plural, list(t.strs)))
        elif keep is not None and translated(keep):
            merged.entries.append(keep)
    for t in po.entries:
        if folder.source.get(t.key) is None:
            errors.append(f"{t.key}: not a key of the source")
    return merged, errors


def check(folder: Folder, font: Font | None, strict: bool) -> int:
    fail = 0
    src = folder.source
    report = []
    for s in src.entries:
        if not s.context():
            report.append(f"error {s.key}: no context for translators")
            fail += 1
    locales = folder.locales()
    measured = 0
    for loc in locales:
        po = folder.files[loc]
        missing, stale, broken = [], [], []
        for s in src.entries:
            t = s if loc == folder.source_locale else po.get(s.key)
            if not translated(t):
                missing.append(s.key)
                continue
            if loc != folder.source_locale:
                if t.msgid != s.msgid:
                    stale.append(s.key)
                broken.extend(problems(s, t, loc))
            texts = t.strs
            ml = s.note("max_len")
            if ml:
                for x in texts:
                    if len(x) > int(ml):
                        broken.append(f"{s.key}: {loc} '{x}' is {len(x)} code points, max_len {ml}")
            box = s.note("box")
            if box and font is not None:
                bw, size = (float(v) for v in box.split())
                for x in texts:
                    measured += 1
                    w = font.width(x.replace("{n}", "000"), size)
                    if w > bw:
                        broken.append(f"{s.key}: {loc} '{x}' is {w:.1f} px wide at {size:g} px, the box {bw:g} px")
        for k in missing:
            report.append(f"missing {loc} {k}")
        for k in stale:
            report.append(f"stale {loc} {k}: source changed after it was translated")
        for b in broken:
            report.append(f"error {b}")
        fail += len(stale) + len(broken) + (len(missing) if strict else 0)
        print(f"loc check: {loc}: {len(src.entries) - len(missing)} / {len(src.entries)} translated, {len(stale)} stale, {len(broken)} errors")
    if font is not None:
        pseudo_over = 0
        for s in src.entries:
            box = s.note("box")
            if not box:
                continue
            bw, size = (float(v) for v in box.split())
            for x in s.strs:
                measured += 1
                w = font.width(pseudo_text(x).replace("{n}", "000"), size)
                if w > bw:
                    pseudo_over += 1
                    report.append(f"pseudo {s.key}: '{pseudo_text(x)}' is {w:.1f} px wide, the box {bw:g} px")
        print(f"loc check: pseudo-locale: {pseudo_over} texts wider than their box ({measured} measurements with the font)")
        fail += pseudo_over
    for r in report:
        print("  " + r)
    return 1 if fail else 0


def pseudo(folder: Folder) -> PoFile:
    out = PoFile(headers_for("qps-ploc", folder.source_locale))
    for s in folder.source.entries:
        strs = [pseudo_text(x) for x in s.strs]
        if s.plural and len(strs) != len(RULES["one_other"][3]):
            strs = [pseudo_text(s.msgid), pseudo_text(s.plural)]
        out.entries.append(Entry(s.key, s.msgid, s.plural, strs, list(s.comments)))
    return out


def _mq(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def gen(folder: Folder, func: str) -> str:
    """The Mojo localizer; its docstring starts with `<dir>/doc.txt` when the folder has one."""
    doc_file = folder.path / "doc.txt"
    doc = doc_file.read_text(encoding="utf-8").strip() if doc_file.exists() else "String tables."
    lines = [
        f'"""{doc}',
        "",
        f"Generated by scripts/loc.py from {folder.path.as_posix()}/*.po; do not edit: change the PO files and run",
        f"`python3 scripts/loc.py gen {folder.path.as_posix()} --func {func} -o <this file>`."
        + ' Locales in this order: ' + ", ".join(f"{i} = {loc}" for i, loc in enumerate(folder.locales())) + '."""',
        "from ui.loc import Localizer, " + ", ".join(sorted({RULES[rule_of(loc)][0] for loc in folder.locales()})) + ", StringTable",
        "",
        "",
        f"def {func}() -> Localizer:",
        "    var loc = Localizer()",
    ]
    src = folder.source
    for i, loc in enumerate(folder.locales()):
        po = folder.files[loc]
        var = f"t{i}"
        fb = "" if loc == folder.source_locale else po.headers.get("X-Ludens-Fallback", folder.source_locale)
        lines.append(f"    var {var} = StringTable({_mq(loc)}, {RULES[rule_of(loc)][0]}" + (f", {_mq(fb)}" if fb else "") + ")")
        forms = RULES[rule_of(loc)][3]
        for s in src.entries:
            t = s if loc == folder.source_locale else po.get(s.key)
            if not translated(t):
                continue
            ctx = _mq(s.context()) if loc == folder.source_locale else '""'
            ml = s.note("max_len") or "0"
            if s.plural:
                named = dict(zip(forms, t.strs, strict=False))
                other = named.get("other", named.get("many", t.strs[-1]))
                args = [_mq(other)] + [f"{f}={_mq(named[f])}" for f in ("one", "few", "many") if f in named]
                lines.append(f"    {var}.add_plural({_mq(s.key)}, {', '.join(args)}, context={ctx}, max_len={ml})")
            else:
                lines.append(f"    {var}.add({_mq(s.key)}, {_mq(t.strs[0])}, {ctx}, {ml})")
    for i in range(len(folder.locales())):
        lines.append(f"    loc.add_table(t{i}^)")
    lines.append("    return loc^")
    return "\n".join(lines) + "\n"


def selftest() -> int:
    import tempfile

    fails = 0

    def expect(cond: bool, label: str):
        nonlocal fails
        if not cond:
            print("selftest FAIL:", label)
            fails += 1

    with tempfile.TemporaryDirectory() as d:
        p = Path(d)
        en = PoFile(headers_for("en"))
        en.entries.append(Entry("hud.hi", "Hello {player}", strs=["Hello {player}"], comments=["Greeting", "max_len: 20"]))
        en.entries.append(Entry("hud.coins", "{n} coin", "{n} coins", ["{n} coin", "{n} coins"], comments=["Coins"]))
        en.entries.append(Entry("hud.em", "A [em]big[/em] day", strs=["A [em]big[/em] day"], comments=["Markup"]))
        (p / "en.po").write_text(write_po(en), encoding="utf-8")
        f = Folder(p)
        ex = export(f, "ru", None)
        expect(len(ex.get("hud.coins").strs) == 3, "ru export has 3 plural slots")
        ex.get("hud.hi").strs = ["Привет {player}"]
        ex.get("hud.coins").strs = ["{n} монета", "{n} монеты", "{n} монет"]
        ex.get("hud.em").strs = ["[em]Большой[/em] день"]
        merged, errs = do_import(f, "ru", read_po(write_po(ex)))
        expect(errs == [] and len(merged.entries) == 3, f"clean import: {errs}")
        bad = read_po(write_po(ex))
        bad.get("hud.hi").strs = ["Привет {name}"]
        bad.get("hud.coins").strs = ["{n} монета", "{n} монеты"]
        bad.get("hud.em").strs = ["Большой день"]
        _, errs = do_import(f, "ru", bad)
        expect(len(errs) == 3, f"wrong placeholder, plural count and markup refused: {errs}")
        (p / "ru.po").write_text(write_po(merged), encoding="utf-8")
        en.get("hud.hi").msgid = en.get("hud.hi").strs[0] = "Hi there {player}"
        (p / "en.po").write_text(write_po(en), encoding="utf-8")
        f = Folder(p)
        expect(check(f, None, False) == 1, "a changed source makes the ru entry stale")
        ex2 = export(f, "ru", None)
        expect(ex2.get("hud.hi").fuzzy and ex2.get("hud.hi").previous == "Hello {player}", "re-export marks it fuzzy with the old source")
        expect(pseudo_text("Pause {n}") == "[Påüsé {n}~~~~]", "pseudo text as ui/loc.mojo: " + pseudo_text("Pause {n}"))
        rt = read_po(write_po(merged))
        expect(write_po(rt) == write_po(merged), "PO write / read / write is stable")
    print(f"loc selftest: {'ok' if fails == 0 else str(fails) + ' failed'}")
    return 1 if fails else 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("command", nargs="?", choices=["export", "import", "check", "pseudo", "gen"])
    ap.add_argument("folder", nargs="?")
    ap.add_argument("file", nargs="?", help="import: the translated PO file")
    ap.add_argument("--locale")
    ap.add_argument("--source", default=SOURCE)
    ap.add_argument("-o", "--output")
    ap.add_argument("--shots")
    ap.add_argument("--font")
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--func", default="game_localizer")
    ap.add_argument("--check", action="store_true", help="gen: fail if the output file differs instead of writing it")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest()
    if not a.command or not a.folder:
        ap.error("command and folder are needed")
    folder = Folder(Path(a.folder), a.source)
    if a.command == "check":
        return check(folder, Font(Path(a.font).read_bytes()) if a.font else None, a.strict)
    if a.command == "export":
        if not a.locale:
            ap.error("export needs --locale")
        text = write_po(export(folder, a.locale, Path(a.shots) if a.shots else None))
    elif a.command == "import":
        if not a.locale or not a.file:
            ap.error("import needs --locale and the file")
        merged, errors = do_import(folder, a.locale, read_po(Path(a.file).read_text(encoding="utf-8"), a.file))
        for e in errors:
            print("loc import:", e)
        if errors:
            return 1
        (folder.path / f"{a.locale}.po").write_text(write_po(merged), encoding="utf-8")
        print(f"loc import: {a.locale}: {len(merged.entries)} entries")
        return 0
    elif a.command == "pseudo":
        text = write_po(pseudo(folder))
    else:
        text = gen(folder, a.func)
        if a.check:
            if not a.output or not Path(a.output).exists() or Path(a.output).read_text(encoding="utf-8") != text:
                print(f"loc gen: {a.output} is stale; run python3 scripts/loc.py gen {a.folder} --func {a.func} -o {a.output}")
                return 1
            return 0
    if a.output:
        Path(a.output).write_text(text, encoding="utf-8")
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
