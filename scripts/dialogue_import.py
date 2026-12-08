#!/usr/bin/env python3
"""Import dialogue from Ink, Yarn Spinner and Twine (Twee 3, Harlowe macros) into the Ludens dialogue format
(game/dialogue_text.mojo, docs/dialogue-format.md).

    python3 scripts/dialogue_import.py ink story.ink -o story.ldlg
    python3 scripts/dialogue_import.py yarn story.yarn -o story.ldlg
    python3 scripts/dialogue_import.py twee story.twee -o story.ldlg
    python3 scripts/dialogue_import.py --check tests/data/dialogue     # every <name>.<ink|yarn|twee> against <name>_<kind>.ldlg
    python3 scripts/dialogue_import.py --selftest

Each importer maps a subset and raises `Unsupported` (exit 2, with the line number) for anything outside it, so nothing
is dropped without a message. What maps and what does not is in docs/dialogue-format.md. Output is deterministic: the
same input gives the same bytes."""
from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path


class Unsupported(Exception):
    pass


@dataclass
class Choice:
    text: str
    cond: str = ""  # "flag op n"
    eff: str = ""  # "flag = n" or "flag += n"
    target: str = ""  # section, "END", or "" before resolution


@dataclass
class Line:
    speaker: str
    text: str
    choices: list[Choice] = field(default_factory=list)
    goto: str = ""
    eff: str = ""


@dataclass
class Section:
    name: str
    lines: list[Line] = field(default_factory=list)


@dataclass
class Script:
    vars: list[tuple[str, int]] = field(default_factory=list)
    sections: list[Section] = field(default_factory=list)
    entry: str = ""  # where the story starts when its first section has no line (Ink: a top-level divert)

    def section(self, name: str) -> Section:
        for s in self.sections:
            if s.name == name:
                return s
        s = Section(name)
        self.sections.append(s)
        return s


def ident(name: str) -> str:
    out = re.sub(r"[^a-z0-9_]", "_", name.strip().lower())
    return out or "_"


def flag(name: str) -> str:
    return ident(name.lstrip("$"))


def write(sc: Script) -> str:
    out = []
    if sc.entry:
        out.append(f"# entry: {sc.entry}")
    for n, v in sc.vars:
        out.append(f"var {n} = {v}")
    for s in sc.sections:
        if not s.lines:
            continue
        out.append(f"=== {s.name}")
        for ln in s.lines:
            out.append(f"{ln.speaker}: {ln.text}")
            if ln.choices:
                if ln.goto:
                    raise Unsupported(f"section {s.name}: a line with both choices and a jump")
                if ln.eff:
                    # a set shown with the choices happens before any is picked: put it on every choice, which is the
                    # same unless a choice's condition reads the flag or the choice sets something itself
                    f = ln.eff.split()[0]
                    for c in ln.choices:
                        if c.eff or (c.cond and c.cond.split()[0] == f):
                            raise Unsupported(f"section {s.name}: a set beside choices that set or test flags")
                    for c in ln.choices:
                        c.eff = ln.eff
                    ln.eff = ""
                for c in ln.choices:
                    t = f"* {c.text}"
                    if c.cond:
                        t += f" ? {c.cond}"
                    if c.eff:
                        t += f" ~ {c.eff}"
                    t += f" -> {c.target or 'END'}"
                    out.append(t)
            else:
                if ln.eff:
                    out.append(f"~ {ln.eff}")
                if ln.goto:
                    out.append(f"-> {ln.goto}")
    return "\n".join(out) + "\n"


def split_speaker(text: str) -> tuple[str, str]:
    m = re.match(r"^([A-Za-z][A-Za-z0-9_]*):\s+(.*)$", text)
    if m:
        return ident(m.group(1)), m.group(2).strip()
    return "narrator", text.strip()


_OPS = {"==": "==", "!=": "!=", ">=": ">=", "<=": "<=", ">": ">", "<": "<", "is not": "!=", "is": "==", "neq": "!=", "eq": "=="}


def condition(expr: str, where: str) -> str:
    e = expr.strip()
    m = re.match(r"^not\s+\$?([A-Za-z_][A-Za-z0-9_]*)$", e) or re.match(r"^!\s*\$?([A-Za-z_][A-Za-z0-9_]*)$", e)
    if m:
        return f"{flag(m.group(1))} == 0"
    m = re.match(r"^\$?([A-Za-z_][A-Za-z0-9_]*)$", e)
    if m:
        return f"{flag(m.group(1))} != 0"
    m = re.match(r"^\$?([A-Za-z_][A-Za-z0-9_]*)\s*(==|!=|>=|<=|>|<|is not|is|neq|eq)\s*(-?\d+|true|false)$", e)
    if not m:
        raise Unsupported(f"{where}: condition '{expr}' (one comparison of a variable with an integer only)")
    v = {"true": "1", "false": "0"}.get(m.group(3), m.group(3))
    return f"{flag(m.group(1))} {_OPS[m.group(2)]} {v}"


def assignment(name: str, expr: str, where: str) -> str:
    f = flag(name)
    e = expr.strip()
    m = re.match(r"^(-?\d+|true|false)$", e)
    if m:
        return f"{f} = " + {"true": "1", "false": "0"}.get(e, e)
    m = re.match(r"^(\$?[A-Za-z_][A-Za-z0-9_]*|it)\s*([+-])\s*(\d+)$", e)
    if m and (m.group(1) == "it" or flag(m.group(1)) == f):
        return f"{f} += {m.group(3) if m.group(2) == '+' else '-' + m.group(3)}"
    raise Unsupported(f"{where}: assignment '{name} = {expr}' (a number, or the variable plus or minus a number)")


# ---------------------------------------------------------------- shared body builder


class Body:
    """Collects the lines, jumps, sets and choices of one section, in order."""

    def __init__(self, sc: Script, name: str, choice_body: bool = False):
        self.sc = sc
        self.sec = sc.section(name)
        self.choice_body = choice_body
        self.pending_goto = ""  # a jump before any line of a choice body: the choice's target
        self.pending_eff = ""  # a set before any line (on a choice body: goes on the choice)

    def finish(self, where: str):
        """End of a section that is not a choice body: a set before its first line has nowhere to go."""
        if self.pending_eff:
            raise Unsupported(f"{where}: a set before the first line of {self.sec.name}")

    def line(self, text: str):
        sp, t = split_speaker(text)
        if not t:
            return
        self.sec.lines.append(Line(sp, t))

    def last(self, where: str) -> Line:
        if not self.sec.lines:
            raise Unsupported(f"{where}: a jump, set or choice before any line of {self.sec.name}")
        return self.sec.lines[-1]

    def goto(self, target: str, where: str):
        if not self.sec.lines and self.choice_body:
            if self.pending_goto:
                raise Unsupported(f"{where}: two jumps in one choice")
            self.pending_goto = target
            return
        if not self.sec.lines and not self.sc.entry and self.sec is self.sc.sections[0]:
            self.sc.entry = target
            return
        ln = self.last(where)
        if ln.goto or ln.choices:
            raise Unsupported(f"{where}: two jumps after one line")
        ln.goto = target

    def set(self, eff: str, where: str):
        if not self.sec.lines:
            if self.pending_eff:
                raise Unsupported(f"{where}: two sets before the first line")
            self.pending_eff = eff
            return
        ln = self.last(where)
        if ln.eff or ln.goto or ln.choices:
            raise Unsupported(f"{where}: two sets after one line, or a set after a jump")
        ln.eff = eff


def attach_choice(parent: Body, c: Choice, body: Body | None, end_target: str, where: str):
    """Put choice `c` on the parent's last line; a body with lines becomes its own section."""
    if body is not None:
        if body.pending_eff:
            if c.eff:
                raise Unsupported(f"{where}: two sets on one choice")
            c.eff = body.pending_eff
        if body.sec.lines:
            c.target = body.sec.name
            last = body.sec.lines[-1]
            if not last.goto and not last.choices:
                last.goto = end_target
        else:
            parent.sc.sections.remove(body.sec)
            c.target = body.pending_goto or c.target or end_target
    parent.last(where).choices.append(c)


# ---------------------------------------------------------------- Ink


_INK_REFUSE = [
    (re.compile(r"^\s*-(?!>)"), "gathers ('-')"),
    (re.compile(r"^\s*[*+]\s*[*+]"), "nested choices"),
    (re.compile(r"<>"), "glue ('<>')"),
    (re.compile(r"->->|<-"), "tunnels and threads"),
    (re.compile(r"^\s*(INCLUDE|CONST|LIST|EXTERNAL|function)\b"), "INCLUDE, CONST, LIST, EXTERNAL and functions"),
    (re.compile(r"\{[^}]*[:|][^}]*\}"), "inline conditionals and sequences ('{a:b}', '{a|b}')"),
]


def import_ink(src: str) -> Script:
    sc = Script()
    knot = "start"
    body = Body(sc, knot)
    choice: tuple[Choice, Body] | None = None
    n_choice = 0

    def flush():
        nonlocal choice
        if choice is not None:
            c, b = choice
            attach_choice(body, c, b, "END", f"ink: knot {knot}")
            choice = None

    def target(t: str) -> str:
        t = t.strip()
        if t in ("END", "DONE"):
            return "END"
        if "." in t:
            k, s = t.split(".", 1)
            return ident(k) + "__" + ident(s)
        return ident(t)

    for no, raw in enumerate(src.splitlines(), 1):
        where = f"ink line {no}"
        line = raw.split("//", 1)[0].rstrip()
        if not line.strip():
            continue
        for rx, what in _INK_REFUSE:
            if rx.search(line):
                raise Unsupported(f"{where}: {what}")
        s = line.strip()
        if s.startswith("#"):
            continue
        m = re.match(r"^VAR\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(-?\d+|true|false)$", s)
        if m:
            sc.vars.append((flag(m.group(1)), int({"true": "1", "false": "0"}.get(m.group(2), m.group(2)))))
            continue
        if s.startswith("VAR"):
            raise Unsupported(f"{where}: VAR must be an integer or a boolean")
        m = re.match(r"^={2,}\s*([A-Za-z_][A-Za-z0-9_]*)\s*=*$", s)
        if m:
            flush()
            body.finish(where)
            knot = ident(m.group(1))
            body = Body(sc, knot)
            n_choice = 0
            continue
        if re.match(r"^=\s*[A-Za-z_]", s):
            raise Unsupported(f"{where}: stitches")
        m = re.match(r"^([*+])\s*(\{([^}]*)\})?\s*(.*)$", s)
        if m:
            flush()
            cond = condition(m.group(3), where) if m.group(3) else ""
            rest = m.group(4)
            divert = ""
            if "->" in rest:
                rest, divert = rest.split("->", 1)
                divert = target(divert)
            rest = rest.strip()
            mm = re.match(r"^(.*?)\[(.*?)\](.*)$", rest)
            if mm:
                shown = (mm.group(1) + mm.group(2)).strip()
                echo = (mm.group(1) + mm.group(3)).strip()
            else:
                shown = echo = rest
            n_choice += 1
            b = Body(sc, f"{knot}__c{n_choice}", choice_body=True)
            if echo:
                b.line(echo)
            c = Choice(shown, cond, "", divert)
            if divert and echo:
                b.goto(divert, where)
                c.target = ""
            choice = (c, b)
            continue
        cur = choice[1] if choice is not None else body
        if s.startswith("~"):
            m = re.match(r"^~\s*([A-Za-z_][A-Za-z0-9_]*)\s*(=|\+=|-=)\s*(.+)$", s)
            if not m:
                raise Unsupported(f"{where}: '{s}'")
            name, op, expr = m.groups()
            if op == "=":
                cur.set(assignment(name, expr, where), where)
            else:
                if not re.match(r"^\d+$", expr.strip()):
                    raise Unsupported(f"{where}: '{s}'")
                cur.set(f"{flag(name)} += {expr.strip() if op == '+=' else '-' + expr.strip()}", where)
            continue
        if s.startswith("->"):
            t = target(s[2:])
            cur.goto(t, where)
            continue
        divert = ""
        if "->" in s:
            s, divert = s.split("->", 1)
            divert = target(divert)
        if "{" in s or "}" in s:
            raise Unsupported(f"{where}: variables printed in text")
        cur.line(s.strip())
        if divert:
            cur.goto(divert, where)
    flush()
    body.finish("ink: end")
    return sc


# ---------------------------------------------------------------- Yarn


def import_yarn(src: str) -> Script:
    sc = Script()
    lines = src.splitlines()
    i = 0
    while i < len(lines):
        title = None
        while i < len(lines) and lines[i].strip() != "---":
            m = re.match(r"^title:\s*(\S+)", lines[i].strip())
            if m:
                title = ident(m.group(1))
            i += 1
        i += 1
        if title is None:
            break
        node_lines = []
        while i < len(lines) and lines[i].strip() != "===":
            node_lines.append((i + 1, lines[i]))
            i += 1
        i += 1
        _yarn_node(sc, title, node_lines)
    return sc


def _indent(s: str) -> int:
    return len(s) - len(s.lstrip(" \t"))


def _yarn_command(cur: Body, s: str, where: str, sc: Script) -> bool:
    m = re.match(r"^<<\s*(\w+)\s*(.*?)\s*>>$", s)
    if not m:
        return False
    cmd, arg = m.group(1), m.group(2)
    if cmd == "jump":
        cur.goto(ident(arg), where)
    elif cmd == "stop":
        cur.goto("END", where)
    elif cmd == "set":
        mm = re.match(r"^\$([A-Za-z_][A-Za-z0-9_]*)\s*(?:to|=)\s*(.+)$", arg)
        if not mm:
            raise Unsupported(f"{where}: '{s}'")
        cur.set(assignment(mm.group(1), mm.group(2), where), where)
    elif cmd == "declare":
        mm = re.match(r"^\$([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(-?\d+|true|false)$", arg)
        if not mm:
            raise Unsupported(f"{where}: declare must be an integer or a boolean")
        sc.vars.append((flag(mm.group(1)), int({"true": "1", "false": "0"}.get(mm.group(2), mm.group(2)))))
    else:
        raise Unsupported(f"{where}: command <<{cmd}>> (jump, stop, set and declare only)")
    return True


def _yarn_node(sc: Script, title: str, node_lines: list[tuple[int, str]]):
    body = Body(sc, title)
    n_choice = 0
    k = 0
    while k < len(node_lines):
        no, raw = node_lines[k]
        where = f"yarn line {no}"
        s = raw.strip()
        if not s or s.startswith("//"):
            k += 1
            continue
        s = re.sub(r"\s+#\S+$", "", s)
        if s.startswith("->"):
            ind = _indent(raw)
            m = re.match(r"^->\s*(.*?)\s*(<<if\s+(.*?)>>)?$", s)
            text = m.group(1)
            cond = condition(m.group(3), where) if m.group(3) else ""
            n_choice += 1
            b = Body(sc, f"{title}__c{n_choice}", choice_body=True)
            k += 1
            while k < len(node_lines) and (not node_lines[k][1].strip() or _indent(node_lines[k][1]) > ind):
                bno, braw = node_lines[k]
                bs = re.sub(r"\s+#\S+$", "", braw.strip())
                k += 1
                if not bs:
                    continue
                if bs.startswith("->"):
                    raise Unsupported(f"yarn line {bno}: options inside an option")
                if not _yarn_command(b, bs, f"yarn line {bno}", sc):
                    if "{" in bs or "<<" in bs:
                        raise Unsupported(f"yarn line {bno}: inline expressions and commands in text")
                    b.line(bs)
            c = Choice(text, cond)
            attach_choice(body, c, b, _yarn_after(node_lines, k, title), where)
            continue
        if _yarn_command(body, s, where, sc):
            k += 1
            continue
        if "{" in s or "<<" in s:
            raise Unsupported(f"{where}: inline expressions and commands in text")
        body.line(s)
        k += 1
    body.finish(f"yarn node {title}")


def _yarn_after(node_lines, k, title) -> str:
    """Where an option's body goes when it does not jump: Yarn continues after the option group; this subset requires
    that to be the end of the node or a jump, so it ends (END) unless the next statement is a jump."""
    while k < len(node_lines):
        s = node_lines[k][1].strip()
        if not s or s.startswith("->") or _indent(node_lines[k][1]) > 0:
            k += 1
            continue
        m = re.match(r"^<<\s*jump\s+(\S+)\s*>>$", s)
        if m:
            return ident(m.group(1))
        if re.match(r"^<<\s*stop\s*>>$", s):
            return "END"
        raise Unsupported(f"yarn line {node_lines[k][0]}: text after an option group (only a jump or the end of the node)")
    return "END"


# ---------------------------------------------------------------- Twine (Twee 3, Harlowe)


_LINK = re.compile(r"\[\[(.+?)\]\]")


def _link(s: str) -> tuple[str, str]:
    if "->" in s:
        t, d = s.rsplit("->", 1)
    elif "<-" in s:
        d, t = s.split("<-", 1)
    elif "|" in s:
        t, d = s.split("|", 1)
    else:
        t = d = s
    return t.strip(), ident(d)


def import_twee(src: str) -> Script:
    sc = Script()
    passages: list[tuple[str, list[tuple[int, str]]]] = []
    for no, raw in enumerate(src.splitlines(), 1):
        m = re.match(r"^::\s*([^\[{]+?)\s*(\[.*?\])?\s*(\{.*\})?\s*$", raw)
        if m:
            passages.append((m.group(1), []))
        elif passages:
            passages[-1][1].append((no, raw))
    for name, body_lines in passages:
        if name in ("StoryTitle", "StoryData") or name.startswith("Story"):
            continue
        body = Body(sc, ident(name))
        for no, raw in body_lines:
            where = f"twee line {no}"
            s = raw.strip()
            if not s:
                continue
            m = re.match(r"^\(set:\s*\$([A-Za-z_][A-Za-z0-9_]*)\s+to\s+(.+?)\)$", s)
            if m:
                body.set(assignment(m.group(1), m.group(2), where), where)
                continue
            m = re.match(r"^\(if:\s*(.+?)\)\[\s*\[\[(.+?)\]\]\s*\]$", s)
            if m:
                t, d = _link(m.group(2))
                body.last(where).choices.append(Choice(t, condition(m.group(1).replace("$", ""), where), "", d))
                continue
            if s.startswith("(") or "<<" in s or "$" in s:
                raise Unsupported(f"{where}: macro '{s[:30]}' ((set:) and (if:)[[link]] only)")
            links = _LINK.findall(s)
            text = _LINK.sub("", s).strip()
            if text:
                body.line(text)
            for ln in links:
                t, d = _link(ln)
                body.last(where).choices.append(Choice(t, "", "", d))
        body.finish(f"twee passage {name}")
    return sc


IMPORTERS = {"ink": import_ink, "yarn": import_yarn, "twee": import_twee}


def convert(kind: str, text: str) -> str:
    return write(IMPORTERS[kind](text))


def check(folder: Path) -> int:
    bad = 0
    n = 0
    for p in sorted(folder.iterdir()):
        if p.suffix.lstrip(".") in IMPORTERS:
            want = p.with_name(f"{p.stem}_{p.suffix[1:]}.ldlg")
            got = convert(p.suffix.lstrip("."), p.read_text(encoding="utf-8"))
            n += 1
            if not want.exists() or want.read_text(encoding="utf-8") != got:
                print(f"dialogue_import: {want} is stale (rerun: python3 scripts/dialogue_import.py {p.suffix[1:]} {p} -o {want})")
                bad += 1
    print(f"dialogue_import: {n} sources, {bad} stale")
    return 1 if bad else 0


def selftest() -> int:
    refused = {
        "ink": ["=== a\nHi\n- gather\n", "=== a\nHi\n* * nested\n", "=== a\nHi {x: yes|no}\n", "VAR s = \"text\"\n"],
        "yarn": ["title: A\n---\nHi\n<<wait 2>>\n===\n", "title: A\n---\nHi {$x}\n===\n"],
        "twee": [":: A\nHi (print: $x)\n"],
    }
    fails = 0
    for kind, srcs in refused.items():
        for s in srcs:
            try:
                convert(kind, s)
                print(f"selftest: {kind} accepted {s!r}")
                fails += 1
            except Unsupported:
                pass
    ok = convert("ink", "VAR gold = 3\n=== shop\nMerchant: Hi.\n* {gold >= 2} [Buy] \n  ~ gold -= 2\n  -> END\n* [Leave] -> END\n")
    want = "var gold = 3\n=== shop\nmerchant: Hi.\n* Buy ? gold >= 2 ~ gold += -2 -> END\n* Leave -> END\n"
    if ok != want:
        print("selftest: ink shop:\n" + ok)
        fails += 1
    print(f"dialogue_import selftest: {'ok' if fails == 0 else str(fails) + ' failed'}")
    return 1 if fails else 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("kind", nargs="?", choices=sorted(IMPORTERS))
    ap.add_argument("source", nargs="?")
    ap.add_argument("-o", "--output")
    ap.add_argument("--check", metavar="FOLDER")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest()
    if a.check:
        return check(Path(a.check))
    if not a.kind or not a.source:
        ap.error("kind and source are needed")
    try:
        out = convert(a.kind, Path(a.source).read_text(encoding="utf-8"))
    except Unsupported as e:
        print(f"dialogue_import: {a.source}: {e}", file=sys.stderr)
        return 2
    if a.output:
        Path(a.output).write_text(out, encoding="utf-8")
    else:
        sys.stdout.write(out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
