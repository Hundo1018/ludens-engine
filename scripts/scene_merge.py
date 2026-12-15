#!/usr/bin/env python3
"""The key-wise three-way merge of row files (ludens-engine #125; `docs/scene-format.md` §5): `ludens merge`.

A scene, a data table and a schema are rows `<key> = <value>`, one per line, every key once (`docs/scene-format.md`
§4, `docs/data-tables.md`). Merging two people's edits of one such file is then the union of two sets of key changes
against the common base: a key changed on one side takes that side's value, a key changed the same way on both sides
takes it once, and only a key changed to two different values is a conflict. git's own line merge cannot do that: two
rows inserted at one place, or a row changed next to a row the other side inserted, conflict although they touch
different keys (§5 measures 25 of 28 such false conflicts at 80 edits a side).

Besides rows a file has:

- a header, the first line when it is not a row and not a comment (`ludens-scene 2`, `ludens-table 1 schema 2`,
  `ludens-schema 1`). It is merged as one more key;
- comments (`#` at the start of a line) and blank lines. A run of them belongs to the row after it (the run at the end
  of the file to the end), and is merged as one more key per row: a comment edited on one side is kept, edited two
  different ways is a conflict. A comment whose row was deleted moves to the next row of the result.

Entities. Deleting an entity is deleting all its rows. When one side deletes an entity and the other side changes or
adds any row of it, the change would leave a fragment of the entity behind (a row without its `node` row, a table
entry with only the edited field), so that is a conflict on the entity. The entity part of a key is its first
segment in a `ludens-scene` file (`3f9a1c0e77b2d410`, `~`) and its first two in a `ludens-table` file
(`weapons.sword`). Other files (scene v1, schemas) are merged key by key only.

The result keeps the order of the `ours` file; a row only `theirs` has goes before the first row whose key is greater
in byte order, so a sorted input gives a sorted result. Line ends are written as LF. On a conflict the result keeps
`ours`' value of each conflicting key (or entity), so the file still parses, and every conflict is written to
`<path>.conflicts` with the base, ours and theirs values. `ludens check` fails while a `.conflicts` file exists.

As a git merge driver (`ludens new` writes `.gitattributes` and sets the driver; `ludens merge --install` sets it in an
existing repository):

    ludens merge %O %A %B %P        # base, ours (overwritten with the result), theirs, the path in the work tree

Exit status: 0 merged cleanly, 1 conflicts (git then marks the path as conflicted), 2 an input is not a row file (a key
twice, a line that is neither a row nor a comment); nothing is written then.
"""
from __future__ import annotations

import argparse
import bisect
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

HEADER = "\x00header"  # the pseudo-key of the header line
END = "\x00end"  # the pseudo-key of the comment run at the end of the file
COMMENT = "\x00#"  # suffix of the pseudo-key of a row's comment run
DRIVER = "ludens-scene"  # the merge driver's name in .gitattributes and git config
ATTRIBUTES = ("*.scene", "*.rows", "*.table", "*.schema")  # the row files (`*.rows`: the scene shards of §6)
CONFLICTS = ".conflicts"


class NotRows(ValueError):
    """An input that is not a row file: a duplicate key, or a line that is neither a row, a comment nor a header."""


@dataclass
class RowFile:
    header: str | None = None
    keys: list[str] = field(default_factory=list)  # in file order
    values: dict[str, str] = field(default_factory=dict)
    comments: dict[str, str] = field(default_factory=dict)  # key (or END) -> the lines before it, joined with LF

    def items(self) -> dict[str, str]:
        """Every mergeable key: rows, the header, comment runs."""
        out = dict(self.values)
        if self.header is not None:
            out[HEADER] = self.header
        for k, c in self.comments.items():
            out[k if k == END else k + COMMENT] = c
        return out


def parse(text: str, name: str = "<text>") -> RowFile:
    f = RowFile()
    pending: list[str] = []
    lines = text.replace("\r\n", "\n").split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    for n, line in enumerate(lines, 1):
        if line.strip() == "" or line.lstrip().startswith("#"):
            pending.append(line)
            continue
        if " = " not in line:
            if n == 1:
                f.header = line
                continue
            raise NotRows(f"{name}:{n}: not a row (`<key> = <value>`), a comment or a blank line: {line!r}")
        key, value = line.split(" = ", 1)
        key = key.strip()
        if not key:
            raise NotRows(f"{name}:{n}: a row with no key")
        if key in f.values:
            raise NotRows(f"{name}:{n}: key `{key}` appears twice")
        f.keys.append(key)
        f.values[key] = value
        if pending:
            f.comments[key] = "\n".join(pending)
            pending = []
    if pending:
        f.comments[END] = "\n".join(pending)
    return f


def entity_depth(header: str | None) -> int:
    """How many dot-separated segments of a key name its entity: 1 in a v2 scene, 2 in a table, 0 = no entities."""
    h = (header or "").split()
    if h[:2] == ["ludens-scene", "2"]:
        return 1
    if h[:1] == ["ludens-table"]:
        return 2
    return 0


def entity_of(key: str, depth: int) -> str | None:
    parts = key.split(".")
    return ".".join(parts[:depth]) if depth and len(parts) > depth else None


@dataclass
class Conflict:
    key: str  # a row key, `<key> (comment)`, `(header)`, `(end of file)`, or an entity
    base: str | None
    ours: str | None
    theirs: str | None
    entity: bool = False


def describe(k: str) -> str:
    if k == HEADER:
        return "(header)"
    if k == END:
        return "(comments at the end of the file)"
    if k.endswith(COMMENT):
        return k[: -len(COMMENT)] + " (the comment above it)"
    return k


def merge(base: RowFile, ours: RowFile, theirs: RowFile) -> tuple[RowFile, list[Conflict]]:
    ib, io, it = base.items(), ours.items(), theirs.items()
    merged: dict[str, str] = {}
    conflicts: list[Conflict] = []
    for k in sorted(set(ib) | set(io) | set(it)):
        vb, vo, vt = ib.get(k), io.get(k), it.get(k)
        if vo == vt or vt == vb:
            v = vo
        elif vo == vb:
            v = vt
        else:
            v = vo
            conflicts.append(Conflict(describe(k), vb, vo, vt))
        if v is not None:
            merged[k] = v

    # delete against change: one side has no row of an entity the base had, the other changed a row of it
    depth = entity_depth(merged.get(HEADER, ours.header))
    if depth:
        by_entity: dict[str, set[str]] = {}
        for f in (base, ours, theirs):
            for k in f.values:
                if (e := entity_of(k, depth)) is not None:
                    by_entity.setdefault(e, set()).add(k)
        def ents(f: RowFile) -> set[str]:
            return {e for e, ks in by_entity.items() if any(k in f.values for k in ks)}
        eb, eo, et = ents(base), ents(ours), ents(theirs)
        for e in sorted(eb):
            for has, kept, kept_has, side_gone in ((eo, theirs, et, "ours"), (et, ours, eo, "theirs")):
                if e in has or e not in kept_has:
                    continue  # this side kept the entity, or both deleted it
                kb, kk = base.items(), kept.items()
                changed = sorted(describe(c) for k in by_entity[e] for c in (k, k + COMMENT) if kb.get(c) != kk.get(c))
                if changed:
                    what = f"changed: {', '.join(changed)}"
                    conflicts.append(Conflict(e, None, "deleted" if side_gone == "ours" else what,
                                              "deleted" if side_gone == "theirs" else what, entity=True))
                    for k in by_entity[e]:  # keep ours' state of the whole entity
                        for key, src in ((k, ours.values), (k + COMMENT, io)):
                            if key in src:
                                merged[key] = src[key]
                            else:
                                merged.pop(key, None)
        whole = {c.key for c in conflicts if c.entity}
        conflicts = [c for c in conflicts if c.entity or entity_of(c.key.split(" ")[0], depth) not in whole]
    return layout(merged, ours, theirs), conflicts


def layout(merged: dict[str, str], ours: RowFile, theirs: RowFile) -> RowFile:
    out = RowFile(header=merged.get(HEADER))
    keys = [k for k in ours.keys if k in merged]
    present = set(keys)
    new = [k for k in theirs.keys if k in merged and k not in present]
    enc = [k.encode() for k in keys]
    in_order = all(enc[i] < enc[i + 1] for i in range(len(enc) - 1))
    for k in new:
        b = k.encode()
        # the first row with a greater key: a binary search in a sorted file (the canonical form), a scan otherwise
        i = bisect.bisect_right(enc, b) if in_order else next((j for j, o in enumerate(enc) if o > b), len(enc))
        keys.insert(i, k)
        enc.insert(i, b)
        present.add(k)
    out.keys = keys
    out.values = {k: merged[k] for k in keys}
    # comment runs stay on their row; the run of a row that left the result goes to the next surviving row of the file
    # it came from (ours, else theirs), or to the end
    for k in [*keys, END]:
        ck = k if k == END else k + COMMENT
        if ck in merged:
            out.comments[k] = merged[ck]
    gone = [k[: -len(COMMENT)] for k in merged if k.endswith(COMMENT) and k[: -len(COMMENT)] not in present]
    def source(g: str) -> list[str]:
        return ours.keys if g in ours.values else theirs.keys if g in theirs.values else []
    for g in sorted(gone, key=lambda g: (g not in ours.values, source(g).index(g) if g in source(g) else 0)):
        src = source(g)
        after = src[src.index(g) + 1:] if g in src else []
        nxt = next((k for k in after if k in present), END)
        run = merged[g + COMMENT]
        out.comments[nxt] = run + ("\n" + out.comments[nxt] if nxt in out.comments else "")
    return out


def write(f: RowFile) -> str:
    lines = [] if f.header is None else [f.header]
    for k in f.keys:
        if k in f.comments:
            lines.append(f.comments[k])
        lines.append(f"{k} = {f.values[k]}")
    if END in f.comments:
        lines.append(f.comments[END])
    return "\n".join(lines) + "\n" if lines else ""


def merge_text(base: str, ours: str, theirs: str, names: tuple[str, str, str] = ("base", "ours", "theirs")) -> tuple[str, list[Conflict]]:
    """Merge three texts. Raises `NotRows` when one is not a row file."""
    fb, fo, ft = (parse(t, n) for t, n in zip((base, ours, theirs), names, strict=True))
    m, conflicts = merge(fb, fo, ft)
    return write(m), conflicts


def conflicts_text(path: str, conflicts: list[Conflict]) -> str:
    show = lambda v: "(no row)" if v is None else v  # noqa: E731
    out = ["ludens-conflicts 1",
           f"# `ludens merge` kept ours' value of each key below in {path}. Edit {path} to the value you want,",
           "# then delete this file: `ludens check` fails while it exists.", ""]
    for c in conflicts:
        if c.entity:
            out += [f"{path}: entity {c.key}: deleted on one side, changed on the other",
                    f"  ours    {c.ours}", f"  theirs  {c.theirs}", ""]
        else:
            out += [f"{path}: {c.key}", f"  base    {show(c.base)}", f"  ours    {show(c.ours)}",
                    f"  theirs  {show(c.theirs)}", ""]
    return "\n".join(out)


def driver_command() -> str:
    """The git config value of the driver: this file through the Python that runs it, absolute paths, so it works from
    any directory of the work tree."""
    ludens = Path(__file__).resolve().parent / "ludens.py"
    return f'"{sys.executable}" "{ludens}" merge %O %A %B %P'


def install(repo: Path) -> int:
    """Set the driver in the git config of the repository at `repo` (`merge.ludens-scene.name` / `.driver`)."""
    inside = subprocess.run(["git", "-C", str(repo), "rev-parse", "--is-inside-work-tree"], capture_output=True, text=True, check=False)
    if inside.returncode != 0:
        print(f"ludens merge: {repo} is not in a git work tree; after `git init` run `ludens merge --install`", file=sys.stderr)
        return 1
    for k, v in ((f"merge.{DRIVER}.name", "Ludens key-wise row merge (docs/scene-format.md §5)"),
                 (f"merge.{DRIVER}.driver", driver_command())):
        subprocess.run(["git", "-C", str(repo), "config", k, v], check=True)
    print(f"ludens merge: git config merge.{DRIVER}.driver = {driver_command()}")
    return 0


def gitattributes_lines() -> list[str]:
    return [f"{p} merge={DRIVER}" for p in ATTRIBUTES]


def run(base: str, ours: str, theirs: str, path: str | None, output: str | None) -> int:
    path = path or ours
    try:
        texts = [Path(p).read_text(encoding="utf-8") for p in (base, ours, theirs)]
        result, conflicts = merge_text(*texts, names=(f"{path} (base)", f"{path} (ours)", f"{path} (theirs)"))
    except (NotRows, UnicodeDecodeError) as e:
        print(f"ludens merge: {e}; nothing written", file=sys.stderr)
        return 2
    Path(output or ours).write_text(result, encoding="utf-8", newline="\n")
    report = Path(path + CONFLICTS)
    if conflicts:
        report.write_text(conflicts_text(path, conflicts), encoding="utf-8", newline="\n")
        print(f"ludens merge: {path}: {len(conflicts)} conflict(s), listed in {report}", file=sys.stderr)
        return 1
    report.unlink(missing_ok=True)
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="ludens merge", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    add_arguments(ap)
    a = ap.parse_args(argv)
    return command(a)


def add_arguments(ap: argparse.ArgumentParser) -> None:
    ap.add_argument("files", nargs="*", metavar="BASE OURS THEIRS [PATH]",
                    help="the common base, ours (overwritten with the result unless -o), theirs, and the work-tree path "
                         "that names the .conflicts file (default: OURS)")
    ap.add_argument("-o", "--output", help="write the result here instead of over OURS")
    ap.add_argument("--install", action="store_true", help="set the driver in this repository's git config")


def command(a) -> int:
    if a.install:
        return install(Path.cwd())
    if len(a.files) not in (3, 4):
        print("ludens merge: give BASE OURS THEIRS [PATH], or --install", file=sys.stderr)
        return 2
    return run(*a.files[:3], a.files[3] if len(a.files) == 4 else None, a.output)


if __name__ == "__main__":
    sys.exit(main())
