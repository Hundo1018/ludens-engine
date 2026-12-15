#!/usr/bin/env python3
"""`ludens merge`, the key-wise three-way merge driver (ludens-engine #125, `docs/scene-format.md` §5), and data tables
merged through it in a real git repository (#119).

    pixi run -e wasm test-merge

Part 1 calls `scripts/scene_merge.py` directly: one case per rule, each with the exact result text. Part 2 makes a
project with `ludens new` in a git work tree, edits `data/weapons.table` on two branches and runs `git merge`: the
driver merges what git's line merge conflicts on, a real conflict leaves a `.conflicts` file that makes `ludens check`
fail, and the merged table loads under its schema. Part 3 merges scenes of 1e5 rows to bound the time."""
import os
import random
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import scene_merge as sm  # noqa: E402

LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
passed = 0
failed = 0


def check(cond: bool, label: str, detail: str = "") -> None:
    global passed, failed
    if cond:
        passed += 1
        print(f"  [PASS] {label}")
    else:
        failed += 1
        print(f"  [FAIL] {label}")
        if detail:
            print("        " + detail.replace("\n", "\n        "))


def merged(base: str, ours: str, theirs: str) -> tuple[str, list[str]]:
    text, conflicts = sm.merge_text(base, ours, theirs)
    return text, [c.key for c in conflicts]


def rules() -> None:
    print("rules")
    T = "ludens-table 1 schema 2\n"
    base = T + "weapons.bow.damage = 8\nweapons.sword.damage = 12\n"

    # one side only, both sides the same, an untouched side
    got = merged(base, T + "weapons.bow.damage = 9\nweapons.sword.damage = 12\n", base)
    check(got == (T + "weapons.bow.damage = 9\nweapons.sword.damage = 12\n", []), "an edit on one side is taken", repr(got))
    same = T + "weapons.bow.damage = 9\nweapons.sword.damage = 12\n"
    check(merged(base, same, same) == (same, []), "the same edit on both sides is taken once")
    check(merged(base, base, base) == (base, []), "nothing changed gives the base bytes")

    # the case git's line merge conflicts on: two different rows inserted at one place
    ours = T + "weapons.bow.damage = 8\nweapons.bow.range = 20\nweapons.sword.damage = 12\n"
    theirs = T + "weapons.bow.ammo = arrows\nweapons.bow.damage = 8\nweapons.bow.reach = 1\nweapons.sword.damage = 12\n"
    want = T + "weapons.bow.ammo = arrows\nweapons.bow.damage = 8\nweapons.bow.range = 20\nweapons.bow.reach = 1\nweapons.sword.damage = 12\n"
    check(merged(base, ours, theirs) == (want, []), "rows inserted at one place by both sides merge, in key order",
          repr(merged(base, ours, theirs)))
    with tempfile.TemporaryDirectory() as d:
        for n, t in (("b", base), ("o", ours), ("t", theirs)):
            Path(d, n).write_text(t)
        git = subprocess.run(["git", "merge-file", "-p", f"{d}/o", f"{d}/b", f"{d}/t"], capture_output=True, text=True, check=False)
        check(git.returncode > 0, f"git's own line merge conflicts on the same three files ({git.returncode} conflict)")

    # a key changed two ways: a conflict, ours' value kept
    got = merged(base, T + "weapons.bow.damage = 9\nweapons.sword.damage = 12\n", T + "weapons.bow.damage = 10\nweapons.sword.damage = 12\n")
    check(got == (T + "weapons.bow.damage = 9\nweapons.sword.damage = 12\n", ["weapons.bow.damage"]),
          "one key changed to two values is a conflict on that key; the result keeps ours", repr(got))
    # a row deleted on one side, changed on the other
    got = merged(base, T + "weapons.sword.damage = 12\n", T + "weapons.bow.damage = 9\nweapons.sword.damage = 12\n")
    check(got[1] == ["weapons.bow"], "an entry deleted (its row removed) on one side and changed on the other is a conflict on the entry", repr(got))

    # entities: a whole table entry
    full = T + "weapons.axe.damage = 30\nweapons.axe.weight = 4\nweapons.bow.damage = 8\n"
    no_axe = T + "weapons.bow.damage = 8\n"
    axe_edit = T + "weapons.axe.damage = 31\nweapons.axe.weight = 4\nweapons.bow.damage = 8\n"
    axe_add = T + "weapons.axe.damage = 30\nweapons.axe.tint = 1 0 0\nweapons.axe.weight = 4\nweapons.bow.damage = 8\n"
    bow_edit = T + "weapons.axe.damage = 30\nweapons.axe.weight = 4\nweapons.bow.damage = 9\n"
    got = merged(full, no_axe, axe_edit)
    check(got == (no_axe, ["weapons.axe"]), "entry deleted by ours, a field changed by theirs: one conflict on the entry, ours kept", repr(got))
    got = merged(full, axe_add, no_axe)
    check(got == (axe_add, ["weapons.axe"]), "entry deleted by theirs, a field added by ours: one conflict, ours kept", repr(got))
    check(merged(full, no_axe, bow_edit) == (T + "weapons.bow.damage = 9\n", []), "entry deleted on one side, untouched on the other: deleted")
    check(merged(full, no_axe, no_axe) == (no_axe, []), "entry deleted on both sides: deleted, no conflict")
    part = T + "weapons.axe.damage = 30\nweapons.bow.damage = 8\n"
    check(merged(full, part, axe_edit) == (T + "weapons.axe.damage = 31\nweapons.bow.damage = 8\n", []),
          "a field removed on one side, another changed on the other: both taken (the entry is still there)")
    # list elements with fractional indexes (docs/data-tables.md): inserts at one place by both sides
    lb = T + "weapons.sword.levels.1 = 5\nweapons.sword.levels.2 = 10\n"
    lo = T + "weapons.sword.levels.1 = 5\nweapons.sword.levels.1.5 = 7\nweapons.sword.levels.2 = 10\n"
    lt = T + "weapons.sword.levels.1 = 5\nweapons.sword.levels.1.7 = 8\nweapons.sword.levels.2 = 10\n"
    check(merged(lb, lo, lt) == (T + "weapons.sword.levels.1 = 5\nweapons.sword.levels.1.5 = 7\nweapons.sword.levels.1.7 = 8\nweapons.sword.levels.2 = 10\n", []),
          "two list elements inserted between the same two by both sides: both kept, in key order")

    # scene v2: an entity is the first segment; the probe's delete against reparent
    S = "ludens-scene 2\n"
    sb = S + "3f9a1c0e77b2d410.node = #~\n3f9a1c0e77b2d410.transform.pos = 0 1 0\na41b77d3020c9e58.node = #3f9a1c0e77b2d410\n"
    so = S + "a41b77d3020c9e58.node = #3f9a1c0e77b2d410\n"
    st = S + "3f9a1c0e77b2d410.node = #~\n3f9a1c0e77b2d410.transform.pos = 0 2 0\na41b77d3020c9e58.node = #3f9a1c0e77b2d410\n"
    check(merged(sb, so, st)[1] == ["3f9a1c0e77b2d410"], "scene: an entity deleted by ours and moved by theirs is a conflict on the entity")
    check(merged(sb, so, sb) == (so, []), "scene: an entity deleted by ours, untouched by theirs: deleted")
    # scene v1 and schemas: no entity rule, key by key
    v1 = "# ludens scene: one `path = value` row per line\nbody.0.mass = 1\nbody.1.mass = 2\nbodies.count = 2\n"
    v1o = "# ludens scene: one `path = value` row per line\nbody.0.mass = 3\nbody.1.mass = 2\nbodies.count = 2\n"
    v1t = "# ludens scene: one `path = value` row per line\nbody.0.mass = 1\nbody.1.mass = 4\nbodies.count = 2\n"
    check(merged(v1, v1o, v1t) == ("# ludens scene: one `path = value` row per line\nbody.0.mass = 3\nbody.1.mass = 4\nbodies.count = 2\n", []),
          "scene v1 (no header line, a comment first): merged key by key")

    # header
    h2 = base.replace("schema 2", "schema 3")
    check(merged(base, h2, T + "weapons.bow.damage = 9\nweapons.sword.damage = 12\n") ==
          ("ludens-table 1 schema 3\nweapons.bow.damage = 9\nweapons.sword.damage = 12\n", []), "a header changed on one side is taken")
    check(merged(base, h2, base.replace("schema 2", "schema 4"))[1] == ["(header)"], "a header changed two ways is a conflict")

    # comments
    cb = T + "# bows\nweapons.bow.damage = 8\n# swords\nweapons.sword.damage = 12\n# end\n"
    co = T + "# bows, long range\nweapons.bow.damage = 8\n# swords\nweapons.sword.damage = 12\n# end\n"
    ct = T + "# bows\nweapons.bow.damage = 8\n# swords\nweapons.sword.damage = 13\n# end\n"
    check(merged(cb, co, ct) == (T + "# bows, long range\nweapons.bow.damage = 8\n# swords\nweapons.sword.damage = 13\n# end\n", []),
          "a comment edited on one side and a row on the other: both taken")
    check(merged(cb, co, cb.replace("# bows", "# bows, short"))[1] == ["weapons.bow.damage (the comment above it)"],
          "one comment edited two ways is a conflict on it")
    cdel = T + "# bows\nweapons.bow.damage = 8\n# end\n"  # theirs deleted the sword row and its comment
    check(merged(cb, co, cdel) == (T + "# bows, long range\nweapons.bow.damage = 8\n# end\n", []), "a row deleted with its comment: both gone")
    # a comment whose row the other side deleted, edited here: the comment conflicts and is kept by ours
    cmove = T + "# bows\nweapons.bow.damage = 8\n# swords, edited\nweapons.sword.damage = 12\n# end\n"
    got = merged(cb, cmove, T + "# bows\nweapons.bow.damage = 8\n# end\n")
    check(got[0] == cmove and got[1] == ["weapons.sword"], "a comment edited by ours above an entry theirs deleted: the entry conflicts, ours kept", repr(got))

    # line ends, odd bytes, empty files
    check(merged(base.replace("\n", "\r\n"), base, base)[0] == base, "CRLF input is written with LF")
    u = T + 'weapons.bow.name = "弓 = \\"long\\" \\\\ bow"\n'
    check(merged(T, u, T) == (u, []), "a string value with ` = `, quotes, a backslash and CJK survives byte for byte")
    check(merged("", "", "") == ("", []), "three empty files merge to an empty file")
    check(merged("", T + "a.b.c = 1\n", T + "a.b.d = 2\n") == (T + "a.b.c = 1\na.b.d = 2\n", []),
          "a file added on both sides (empty base) with different rows: both kept")
    check(merged(base, T + "weapons.bow.damage = 8\n", base + "\n") [0].endswith("\n"), "a trailing blank line is kept as a comment run")
    try:
        sm.merge_text(base, T + "weapons.bow.damage = 8\nweapons.bow.damage = 9\n", base)
        check(False, "a key twice is refused")
    except sm.NotRows as e:
        check("appears twice" in str(e), f"a key twice is refused: {e}")
    try:
        sm.merge_text(base, base + "not a row\n", base)
        check(False, "a line that is not a row is refused")
    except sm.NotRows as e:
        check(":4:" in str(e), f"a line that is not a row is refused, with its line: {e}")


def command_line() -> None:
    print("command line (ludens merge, exit codes, the .conflicts file)")
    T = "ludens-table 1 schema 1\n"
    with tempfile.TemporaryDirectory() as d:
        b, o, t = (Path(d, n) for n in ("base", "ours", "theirs"))
        b.write_text(T + "x.a.v = 1\n")
        o.write_text(T + "x.a.v = 2\n")
        t.write_text(T + "x.a.v = 1\nx.b.v = 1\n")
        r = subprocess.run([*LUDENS, "merge", str(b), str(o), str(t)], capture_output=True, text=True, check=False)
        check(r.returncode == 0 and o.read_text() == T + "x.a.v = 2\nx.b.v = 1\n" and not Path(str(o) + ".conflicts").exists(),
              "clean: exit 0, OURS overwritten with the result, no .conflicts", r.stderr)
        o.write_text(T + "x.a.v = 2\n")
        t.write_text(T + "x.a.v = 3\n")
        Path(d, "data").mkdir(exist_ok=True)
        r = subprocess.run([*LUDENS, "merge", str(b), str(o), str(t), "data/x.table"], capture_output=True, text=True, check=False, cwd=d)
        rep = Path(d, "data/x.table.conflicts")
        check(r.returncode == 1 and rep.exists() and "x.a.v\n  base    1\n  ours    2\n  theirs  3" in rep.read_text(),
              "conflict: exit 1, PATH.conflicts lists base / ours / theirs", rep.read_text() if rep.exists() else r.stderr)
        bad = Path(d, "bad")
        bad.write_text(T + "nonsense\n")
        before = o.read_text()
        r = subprocess.run([*LUDENS, "merge", str(b), str(o), str(bad)], capture_output=True, text=True, check=False)
        check(r.returncode == 2 and o.read_text() == before and "not a row" in r.stderr, "not a row file: exit 2, nothing written", r.stderr)


def git_project(env: dict) -> None:
    print("git: a project from `ludens new`, a data table edited on two branches")
    with tempfile.TemporaryDirectory() as d:
        proj = Path(d, "game")
        proj.mkdir()
        g = lambda *a: subprocess.run(["git", "-C", str(proj), *a], capture_output=True, text=True, check=False, env=env)  # noqa: E731
        g("init", "-q", "-b", "main")
        g("config", "user.email", "t@example.invalid")
        g("config", "user.name", "t")
        r = subprocess.run([*LUDENS, "new", str(proj)], capture_output=True, text=True, check=False, env=env)
        attrs = (proj / ".gitattributes").read_text() if (proj / ".gitattributes").exists() else ""
        ign = (proj / ".gitignore").read_text() if (proj / ".gitignore").exists() else ""
        check(r.returncode == 0 and "*.table merge=ludens-scene" in attrs and "*.scene merge=ludens-scene" in attrs
              and "*.conflicts" in ign and "*.user" in ign and "*.journal" in ign,
              "ludens new writes .gitattributes (*.scene, *.rows, *.table, *.schema) and .gitignore", r.stdout + r.stderr)
        drv = g("config", "merge.ludens-scene.driver").stdout.strip()
        check("ludens.py" in drv and "merge %O %A %B %P" in drv, f"ludens new sets the driver in git config: {drv}")
        data = proj / "data"
        data.mkdir()
        (data / "weapons.schema").write_text(
            "ludens-schema 1\nweapons.schema.version = 1\n"
            "weapons.schema.damage.kind = integer\nweapons.schema.damage.default = 1\nweapons.schema.damage.min = 0\nweapons.schema.damage.max = 100\n"
            "weapons.schema.range.kind = real\nweapons.schema.range.default = 1.5\n"
            "weapons.schema.levels.kind = list\nweapons.schema.levels.of = integer\n")
        base = ("ludens-table 1 schema 1\n# melee\nweapons.axe.damage = 30\nweapons.club.damage = 5\n"
                "weapons.sword.damage = 12\nweapons.sword.levels.1 = 5\nweapons.sword.levels.2 = 10\n")
        (data / "weapons.table").write_text(base)
        g("add", "-A")
        g("commit", "-qm", "base")
        chk = subprocess.run([*LUDENS, "--project", str(proj), "check"], capture_output=True, text=True, check=False, env=env)
        check(chk.returncode == 0, "the base project passes ludens check", chk.stderr)

        def branch(name: str, text: str) -> None:
            g("checkout", "-qb", name, "main")
            (data / "weapons.table").write_text(text)
            g("commit", "-qam", name)

        # designer A: tunes the axe, inserts a level, adds a bow right after the axe; designer B: deletes the club,
        # inserts another level at the same place, adds a dagger at the same place as the bow
        branch("a", "ludens-table 1 schema 1\n# melee\nweapons.axe.damage = 31\nweapons.bow.damage = 8\nweapons.bow.range = 20\n"
                    "weapons.club.damage = 5\nweapons.sword.damage = 12\nweapons.sword.levels.1 = 5\nweapons.sword.levels.1.5 = 7\n"
                    "weapons.sword.levels.2 = 10\n")
        branch("b", "ludens-table 1 schema 1\n# melee\nweapons.axe.damage = 30\nweapons.dagger.damage = 4\n"
                    "weapons.sword.damage = 12\nweapons.sword.levels.1 = 5\nweapons.sword.levels.1.7 = 8\nweapons.sword.levels.2 = 10\n")
        want = ("ludens-table 1 schema 1\n# melee\nweapons.axe.damage = 31\nweapons.bow.damage = 8\nweapons.bow.range = 20\n"
                "weapons.dagger.damage = 4\nweapons.sword.damage = 12\nweapons.sword.levels.1 = 5\nweapons.sword.levels.1.5 = 7\n"
                "weapons.sword.levels.1.7 = 8\nweapons.sword.levels.2 = 10\n")
        # git's own line merge of the same three versions, for comparison
        with tempfile.TemporaryDirectory() as t:
            for n, rev in (("b", "main"), ("o", "a"), ("t", "b")):
                Path(t, n).write_text(g("show", f"{rev}:data/weapons.table").stdout)
            line = subprocess.run(["git", "merge-file", "-p", f"{t}/o", f"{t}/b", f"{t}/t"], capture_output=True, text=True, check=False)
        check(line.returncode > 0, f"git's line merge of the two branches conflicts ({line.returncode} conflict hunks)")
        g("checkout", "-q", "a")
        m = g("merge", "-q", "--no-edit", "b")
        got = (data / "weapons.table").read_text()
        check(m.returncode == 0 and got == want, "git merge through the driver: clean, every edit of both branches kept", m.stdout + m.stderr + got)
        chk = subprocess.run([*LUDENS, "--project", str(proj), "check"], capture_output=True, text=True, check=False, env=env)
        check(chk.returncode == 0, "the merged table passes ludens check under its schema", chk.stderr)

        # a real conflict: both change the sword's damage, and B deletes the axe A changed
        branch("c", base.replace("weapons.sword.damage = 12", "weapons.sword.damage = 14").replace("weapons.axe.damage = 30", "weapons.axe.damage = 32"))
        branch("d", base.replace("weapons.sword.damage = 12", "weapons.sword.damage = 16").replace("weapons.axe.damage = 30\n", ""))
        g("checkout", "-q", "c")
        m = g("merge", "-q", "--no-edit", "d")
        rep = data / "weapons.table.conflicts"
        text = rep.read_text() if rep.exists() else ""
        check(m.returncode != 0 and "weapons.sword.damage\n  base    12\n  ours    14\n  theirs  16" in text
              and "entity weapons.axe: deleted on one side, changed on the other" in text,
              "a real conflict: git stops, weapons.table.conflicts names the key with its three values and the entry", m.stdout + m.stderr + text)
        got = (data / "weapons.table").read_text()
        check("weapons.sword.damage = 14" in got and "weapons.axe.damage = 32" in got and "<<<<" not in got,
              "the conflicted table keeps ours' values and no conflict markers, so it still parses")
        chk = subprocess.run([*LUDENS, "--project", str(proj), "check"], capture_output=True, text=True, check=False, env=env)
        check(chk.returncode == 1 and "weapons.table.conflicts: unresolved merge conflicts" in chk.stderr,
              "ludens check fails while the .conflicts file exists", chk.stderr)
        check("*.conflicts" in ign and g("status", "--porcelain", "--ignored").stdout.count("weapons.table.conflicts") == 1,
              "the .conflicts file is ignored by git (not committed by accident)")
        (data / "weapons.table").write_text(got.replace("weapons.sword.damage = 14", "weapons.sword.damage = 15"))
        rep.unlink()
        g("add", "-A")
        g("commit", "-qm", "resolve")
        chk = subprocess.run([*LUDENS, "--project", str(proj), "check"], capture_output=True, text=True, check=False, env=env)
        check(chk.returncode == 0, "after the fix and deleting the file, ludens check passes", chk.stderr)


def scale() -> None:
    print("scale")
    rng = random.Random(125)
    ids = [f"{rng.getrandbits(64):016x}" for _ in range(20000)]
    rows = {}
    for i in ids:
        rows[f"{i}.node"] = "#~"
        rows[f"{i}.transform.pos"] = f"{rng.randint(-99, 99)} 0 {rng.randint(-99, 99)}"
        rows[f"{i}.body.mass"] = str(rng.randint(1, 9))
        rows[f"{i}.name"] = f'"e{rng.randint(0, 9999)}"'
        rows[f"{i}.collider.size"] = "1 1 1"
    write = lambda r: "ludens-scene 2\n" + "".join(f"{k} = {r[k]}\n" for k in sorted(r))  # noqa: E731
    base = dict(rows)
    a, b = dict(rows), dict(rows)
    for k in rng.sample(sorted(rows), 2000):
        a[k] = "1 2 3"
    for i in rng.sample(ids, 500):
        b[f"{i}.extra.flag"] = "true"
    t0 = time.perf_counter()
    text, conflicts = sm.merge_text(write(base), write(a), write(b))
    ms = (time.perf_counter() - t0) * 1000
    want = dict(a)
    want.update({k: v for k, v in b.items() if k not in base})
    check(text == write(want) and not conflicts, f"{len(rows):,} rows, 2,000 edits against 500 additions: clean, sorted, {ms:.0f} ms")
    check(ms < 10_000, f"a 1e5-row merge takes under 10 s ({ms:.0f} ms)")


def main() -> int:
    rules()
    command_line()
    import build_core
    env = {**os.environ, "LUDENS_CORE": str(build_core.core())}
    git_project(env)
    scale()
    print(f"merge: {passed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
