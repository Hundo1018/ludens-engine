#!/usr/bin/env python3
"""Plugin manifests (ludens-engine #18): what each package registers through the extension API, as data.

    python3 scripts/plugins.py --check              # plugins.toml against the registries compiled into ludens-core
    python3 scripts/plugins.py --list [MANIFEST...] # every registered name: point, name, package, manifest
    python3 scripts/plugins.py --selftest           # duplicate and unknown-key cases

A manifest is TOML with one `[[plugin]]` table per package (`package = "..."`) and, per registration point of
editor/ext.mojo, a list of names: `commands`, `panels`, `drawers`, `importers`, `graph_types`. The order of the tables
and of the names is the registration order. The repo's own manifest is `plugins.toml` (the built-ins); a project adds
its plugins' manifests in ludens.toml (`plugins = ["path/plugin.toml"]`, relative to the project). The same name
registered twice at one point is an error that names both packages and both files.

`ludens cmd --list` prints `--list` for the project. A project's plugin is declared here but linked into a module only
by `ludens build` (#15), which does not link plugins yet: such entries are listed as `declared`."""
import argparse
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
POINTS = ("commands", "panels", "drawers", "importers", "graph_types")
CORE_POINT = {"command": "commands", "graph_type": "graph_types", "panel": "panels"}  # `ludens-core registry` names -> manifest keys


def load(path: Path) -> list[tuple[str, str, str, str]]:
    """(point, name, package, manifest path) in registration order. Raises ValueError naming the file on a bad shape."""
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError) as e:
        raise ValueError(f"{path}: {e}") from e
    out = []
    for i, t in enumerate(data.get("plugin", [])):
        pkg = t.get("package")
        if not isinstance(pkg, str) or not pkg:
            raise ValueError(f"{path}: [[plugin]] #{i + 1} has no `package`")
        for k, v in t.items():
            if k == "package":
                continue
            if k not in POINTS:
                raise ValueError(f"{path}: {pkg}: unknown key `{k}` (registration points: {', '.join(POINTS)})")
            if not isinstance(v, list) or not all(isinstance(x, str) and x for x in v):
                raise ValueError(f"{path}: {pkg}: `{k}` must be a list of names")
            out += [(k, name, pkg, str(path)) for name in v]
    if set(data) - {"plugin"}:
        raise ValueError(f"{path}: unknown top-level key(s) {sorted(set(data) - {'plugin'})}")
    return out


def duplicates(entries) -> list[str]:
    """One error per name registered twice at one point, naming both packages and their manifests."""
    seen: dict[tuple[str, str], tuple[str, str]] = {}
    errors = []
    for point, name, pkg, src in entries:
        key = (point, name)
        if key in seen:
            p0, s0 = seen[key]
            errors.append(f"duplicate {point[:-1]} '{name}' registered by {p0} ({s0}) and {pkg} ({src})")
        else:
            seen[key] = (pkg, src)
    return errors


def project_manifests(project: Path) -> list[Path]:
    cfg = tomllib.loads((project / "ludens.toml").read_text(encoding="utf-8"))
    return [project / p for p in cfg.get("plugins", [])]


def core_registry(core: Path) -> list[tuple[str, str, str]]:
    """(point, name, package) from `ludens-core registry`, in registration order."""
    r = subprocess.run([str(core), "registry"], capture_output=True, text=True, check=False)
    if r.returncode:
        raise SystemExit(f"plugins: {core} registry failed: {r.stderr.strip()}")
    out = []
    for line in r.stdout.splitlines():
        point, name, pkg = line.split()
        out.append((CORE_POINT[point], name, pkg))
    return out


def check(core: Path, manifest: Path = ROOT / "plugins.toml") -> list[str]:
    """Problems: duplicates in the manifest, and every difference from the compiled registries (order included)."""
    entries = load(manifest)
    errors = duplicates(entries)
    want = [(p, n, k) for p, n, k, _ in entries if p in CORE_POINT.values()]
    got = core_registry(core)
    if want != got:
        for i in range(max(len(want), len(got))):
            w = want[i] if i < len(want) else None
            g = got[i] if i < len(got) else None
            if w != g:
                errors.append(f"{manifest}: entry {i + 1} is {w}, ludens-core registers {g}")
                break
        errors.append(f"{manifest}: {len(want)} entries, ludens-core registers {len(got)}; update the manifest with the registry")
    return errors


def listing(manifests: list[Path], linked: set[tuple[str, str]]) -> tuple[list[str], list[str]]:
    """(lines, errors) for `--list`: `point name package [declared]`, built-ins first, then the projects' plugins."""
    entries = []
    errors = []
    for m in manifests:
        try:
            entries += load(m)
        except ValueError as e:
            errors.append(str(e))
    errors += duplicates(entries)
    lines = [f"{p[:-1]:<10} {n:<20} {k}{'' if (p, n) in linked else '  (declared; linked by ludens build, #15)'}" for p, n, k, _ in entries]
    return lines, errors


def selftest() -> int:
    bad = 0
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        a = d / "a.toml"
        a.write_text('[[plugin]]\npackage = "pkg.a"\ncommands = ["x", "y"]\n')
        b = d / "b.toml"
        b.write_text('[[plugin]]\npackage = "pkg.b"\ncommands = ["y"]\ngraph_types = ["x"]\n')
        errs = duplicates(load(a) + load(b))
        ok = len(errs) == 1 and "pkg.a" in errs[0] and "pkg.b" in errs[0] and str(a) in errs[0] and str(b) in errs[0]
        print(("  [PASS]" if ok else "  [FAIL]"), f"a command registered by two packages names both and both files: {errs}")
        bad += not ok
        ok = duplicates(load(a) + load(d / "a.toml")) != [] and duplicates(load(b)) == []
        print(("  [PASS]" if ok else "  [FAIL]"), "a manifest read twice repeats every name; one name at two points (command y, graph type x) does not")
        bad += not ok
        c = d / "c.toml"
        c.write_text('[[plugin]]\npackage = "pkg.c"\nwidgets = ["z"]\n')
        try:
            load(c)
            ok = False
        except ValueError as e:
            ok = "widgets" in str(e)
        print(("  [PASS]" if ok else "  [FAIL]"), "an unknown registration point is an error naming it")
        bad += not ok
        order = [n for _, n, _, _ in load(a) + load(b)]
        ok = order == ["x", "y", "y", "x"]
        print(("  [PASS]" if ok else "  [FAIL]"), f"registration order is file order, then table order ({order})")
        bad += not ok
    print(f"plugins selftest: {4 - bad} / 4 checks")
    return 1 if bad else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--list", nargs="*", metavar="MANIFEST")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--core", help="the ludens-core binary (default: build it)")
    a = ap.parse_args()
    if a.selftest:
        return selftest()

    def core() -> Path:
        if a.core:
            return Path(a.core)
        sys.path.insert(0, str(ROOT / "scripts"))
        import build_core
        return build_core.core()

    if a.check:
        errors = check(core())
        for e in errors:
            print(e, file=sys.stderr)
        print(f"plugins: {'FAIL' if errors else 'ok'} ({len(load(ROOT / 'plugins.toml'))} registrations in plugins.toml)")
        return 1 if errors else 0
    if a.list is not None:
        linked = {(p, n) for p, n, _ in core_registry(core())}
        lines, errors = listing([ROOT / "plugins.toml", *map(Path, a.list)], linked)
        print("\n".join(lines))
        for e in errors:
            print(e, file=sys.stderr)
        return 1 if errors else 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
