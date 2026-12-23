#!/usr/bin/env python3
"""Feature index for agents and people: which module does what, across ludens-engine and the pinned ludens-core.

    pixi run -e wasm features              # write docs/FEATURES.md, docs/features.json, llms.txt
    pixi run -e wasm features -- --check   # exit 1 if any of the three is not what this script writes now
    pixi run -e wasm features -- --check-main  # what lint runs: the script runs, and the three are main's version
    pixi run -e wasm features -- --selftest

Sources, read with the standard library only (no Mojo build):

- this repo's packages (PACKAGES) and the ludens-core rev pinned in deps.lock, exported by `bash scripts/deps.sh` into
  build/deps/ludens-core (its packages are the layers of its scripts/arch_layers.toml, minus `oop`);
- per module: the first sentence of its module docstring, its public structs, traits and functions (no leading
  underscore), the docs that name its file or dotted name, the tests and examples that import it, and for ludens-core
  its status in scripts/exposure.toml when that rev has one (exposed / internal / pending: reachable from the C-ABI
  host or not; a Mojo game imports any public module directly either way).

Outputs (generated; do not edit by hand). main owns them: after every push to main, .github/workflows/features.yml
rewrites them and commits the result, and a branch keeps main's version (`--check-main`, in lint). A branch that wrote
them conflicted with every other branch that did (docs/merging.md); run the script locally to search, then
`git checkout origin/main -- docs/FEATURES.md docs/features.json llms.txt` before committing.

- docs/FEATURES.md   one table per package: module, what it does, main names, docs, tests.
- docs/features.json the same rows, one module per line, with every public name, the public method names and the
                     docstring (first 2500 characters): for tools, and for a search by a word the first sentence
                     lacks (coyote, double jump, button).
- llms.txt           the entry for a model: what to read first, every doc with its first line, where the index is.
"""

import argparse
import json
import re
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CORE_DIR = "build/deps/ludens-core"
PACKAGES = ["game", "ui", "platform", "app", "editor"]  # in the order a game author needs them
CORE_SKIP = {"oop"}
OUT_MD, OUT_JSON, OUT_LLMS = "docs/FEATURES.md", "docs/features.json", "llms.txt"
DOCSTRING = re.compile(r'\A(?:\s*#[^\n]*\n)*\s*"""(.*?)"""', re.S)
DECL = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s*\n)*(struct|trait|def|fn)\s+([A-Za-z]\w*)", re.M)
METHOD = re.compile(r"^[ \t]+(?:def|fn)\s+([A-Za-z]\w*)", re.M)
IMPORT = re.compile(r"^\s*(?:from|import)\s+([a-z_][a-z0-9_]*)\.([a-z_][a-z0-9_]*)\b", re.M)
MAX_NAMES_MD, MAX_LINKS, DOC_CAP = 6, 3, 2500


def first_sentence(doc: str) -> str:
    text = " ".join(doc.strip().split("\n\n", 1)[0].split())
    m = re.search(r"(?<=\.)\s", text)
    s = text[: m.start()] if m else text
    return s if len(s) <= 220 else s[:217].rstrip() + "..."


def methods(path: Path) -> list[str]:
    src = path.read_text(encoding="utf-8", errors="replace")
    return sorted({n for n in METHOD.findall(src) if not n.startswith("_")})


def read_module(path: Path) -> tuple[str, list[str], str]:
    src = path.read_text(encoding="utf-8", errors="replace")
    m = DOCSTRING.match(src)
    names = sorted({n for _, n in DECL.findall(src) if not n.startswith("_")})
    doc = " ".join(m.group(1).split()) if m else ""
    return (first_sentence(m.group(1)) if m else ""), names, doc[:DOC_CAP]


def importers(base: Path, globs: list[str]) -> dict[str, list[str]]:
    out: dict[str, list[str]] = {}
    for g in globs:
        for f in sorted(base.glob(g)):
            rel = str(f.relative_to(base))
            for pkg, mod in set(IMPORT.findall(f.read_text(encoding="utf-8", errors="replace"))):
                out.setdefault(f"{pkg}.{mod}", []).append(rel)
    return {k: sorted(v) for k, v in out.items()}


def doc_texts(base: Path, globs: list[str]) -> list[tuple[str, str]]:
    seen, out = set(), []
    for g in globs:
        for f in sorted(base.glob(g)):
            rel = str(f.relative_to(base))
            if rel not in seen and rel not in (OUT_MD, "docs/STRUCTURE.md", "docs/ROADMAP.md", "docs/ROADMAP_HISTORY.md"):
                seen.add(rel)
                out.append((rel, f.read_text(encoding="utf-8", errors="replace")))
    return out


def collect(base: Path, repo: str, pkgs: list[str], docs: list[tuple[str, str]], uses: dict[str, list[str]],
            exposure: dict[str, str]) -> list[dict]:
    rows = []
    for pkg in pkgs:
        for f in sorted((base / pkg).glob("*.mojo")):
            if f.stem == "__init__":
                continue
            dotted, rel = f"{pkg}.{f.stem}", f"{pkg}/{f.name}"
            summary, names, doc = read_module(f)
            hit = [(d, t) for d, t in docs if rel in t or dotted in t]
            pat = re.compile(r"(?<![\w/.])(?:" + re.escape(rel) + "|" + re.escape(dotted) + r")(?![\w])")
            row = {
                "repo": repo, "module": dotted, "path": rel, "summary": summary, "names": names, "methods": methods(f), "doc": doc,
                "docs": [d for d, t in hit if pat.search(t)][:MAX_LINKS],
                "tests": [u for u in uses.get(dotted, []) if not u.startswith("examples/")][:MAX_LINKS],
                "examples": [u for u in uses.get(dotted, []) if u.startswith("examples/")][:MAX_LINKS],
            }
            if exposure:
                row["host"] = exposure.get(dotted, "")
            rows.append(row)
    return rows


def build(root: Path) -> tuple[list[dict], str]:
    core = root / CORE_DIR
    if not (core / "scripts/arch_layers.toml").exists():
        subprocess.run(["bash", "scripts/deps.sh"], cwd=root, check=True)
    rev = (core / ".rev").read_text().strip() if (core / ".rev").exists() else "unknown"
    eng_docs = doc_texts(root, ["README.md", "AGENTS.md", "docs/*.md", "ui/README.md"])
    eng_uses = importers(root, ["tests/*.mojo"])
    rows = collect(root, "ludens-engine", PACKAGES, eng_docs, eng_uses, {})
    layers = tomllib.loads((core / "scripts/arch_layers.toml").read_text())["layers"]
    core_pkgs = sorted((p for p in layers if p not in CORE_SKIP), key=lambda p: (layers[p], p))
    exposure = {}
    if (core / "scripts/exposure.toml").exists():
        t = tomllib.loads((core / "scripts/exposure.toml").read_text())
        exposure = {k: v.get("status", "") for k, v in t.get("modules", {}).items()}
    core_docs = doc_texts(core, ["README.md", "docs/*.md", "docs/design/*.md"])
    core_uses = importers(core, ["tests/*.mojo", "examples/*.mojo"])
    rows += collect(core, "ludens-core", core_pkgs, core_docs, core_uses, exposure)
    return rows, rev


def cell(s: str) -> str:
    return s.replace("|", "\\|")


def render_md(rows: list[dict], rev: str) -> str:
    out = [
        "# Feature index",
        "",
        f"Generated by `scripts/features.py` (`pixi run -e wasm features`) from this repo and ludens-core at `{rev[:12]}`",
        "(the rev in `deps.lock`); do not edit by hand. `pixi run -e wasm lint` fails when it is out of date.",
        "",
        "One row per module: the first sentence of its docstring, its main public names, and where it is",
        "explained and tested. Search this file for a feature word first; then read the module's docstring. A",
        "ludens-core module is imported by a Mojo game as `from <package>.<module> import Name` (its source is in",
        f"`{CORE_DIR}/` after `bash scripts/deps.sh`). What does not exist yet is listed in `AGENTS.md`.",
        "",
    ]
    for repo in ("ludens-engine", "ludens-core"):
        out += [f"## {repo}", ""]
        pkgs = []
        for r in rows:
            if r["repo"] == repo and r["module"].split(".")[0] not in pkgs:
                pkgs.append(r["module"].split(".")[0])
        for pkg in pkgs:
            sub = [r for r in rows if r["repo"] == repo and r["module"].split(".")[0] == pkg]
            out += [f"### {pkg} ({len(sub)} modules)", "", "| module | what | names | docs | tests |", "|---|---|---|---|---|"]
            for r in sub:
                names = ", ".join(r["names"][:MAX_NAMES_MD]) + (f" (+{len(r['names']) - MAX_NAMES_MD})" if len(r["names"]) > MAX_NAMES_MD else "")
                tests = r["tests"] + r["examples"]
                out.append(f"| `{r['path']}` | {cell(r['summary'])} | {cell(names)} | {', '.join(r['docs'])} | {', '.join(tests)} |")
            out.append("")
    return "\n".join(out)


def doc_title(text: str) -> str:
    for line in text.splitlines():
        if line.startswith("# "):
            return line[2:].strip()
    return ""


def render_llms(root: Path, rows: list[dict], rev: str) -> str:
    docs = doc_texts(root, ["docs/*.md", "ui/README.md"])
    n_core = sum(r["repo"] == "ludens-core" for r in rows)
    out = [
        "# ludens-engine",
        "",
        "> Game engine for one wasm64 module (Mojo): shells, shared UI, platform seams and the GameMode seam a game",
        "> implements, on top of ludens-core (ECS, collision, rigid bodies, navigation, AI, gameplay systems).",
        "",
        "Read first:",
        "",
        "- [AGENTS.md](AGENTS.md): how to make a game on the engine, where each feature is, what does not exist yet.",
        f"- [docs/FEATURES.md](docs/FEATURES.md): every module with one line ({len(rows) - n_core} engine, {n_core} ludens-core at `{rev[:12]}`).",
        "- [docs/features.json](docs/features.json): the same, with every public name, for tools.",
        "- [README.md](README.md): layout, build, tests, measurements.",
        "",
        "## Docs",
        "",
    ]
    for rel, text in docs:
        if rel != OUT_MD:
            out.append(f"- [{rel}]({rel}): {doc_title(text)}")
    return "\n".join(out) + "\n"


def outputs(root: Path) -> dict[str, str]:
    rows, rev = build(root)
    return {
        OUT_MD: render_md(rows, rev),
        OUT_JSON: '{"core_rev": ' + json.dumps(rev) + ', "modules": [\n'
        + ",\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n]}\n",
        OUT_LLMS: render_llms(root, rows, rev),
    }


def selftest() -> int:
    ok = True
    s = first_sentence("Audio files into the mixer (#120): clips and tracks.\n\nMore.")
    ok &= s == "Audio files into the mixer (#120): clips and tracks."
    ok &= first_sentence("One line with `a.b` inside. Second.") == "One line with `a.b` inside."
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / "m.mojo"
        p.write_text('# x\n"""Does a thing. More."""\n@fieldwise_init\nstruct Foo:\n    pass\ndef _hidden(): pass\ndef bar(): pass\n')
        summary, names, doc = read_module(p)
        ok &= summary == "Does a thing." and names == ["Foo", "bar"] and doc == "Does a thing. More."
    print("features selftest:", "ok" if ok else "FAILED")
    return 0 if ok else 1


def check_main(outs: dict[str, str]) -> int:
    """The three files on this branch are origin/main's (or this is main and they are current)."""
    ref = "origin/main"
    have = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "-q", ref], capture_output=True, text=True, check=False)
    if have.returncode != 0:
        # A CI checkout of a pull request has no origin/main: fetch it (one commit is enough to read three files).
        subprocess.run(["git", "-C", str(ROOT), "fetch", "-q", "--depth=1", "origin", f"main:refs/remotes/{ref}"],
                       capture_output=True, text=True, check=False)
        have = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "-q", ref], capture_output=True,
                              text=True, check=False)
    if have.returncode != 0:
        # Comparing with what the script writes would fail every branch that changes a docstring or a doc, so with no
        # way to read main the check only proves that the generator runs.
        print(f"features: no {ref} and it could not be fetched; checked only that the generator runs")
        return 0
    differ = []
    for p in outs:
        main_text = subprocess.run(["git", "-C", str(ROOT), "show", f"{ref}:{p}"], capture_output=True, text=True, check=False)
        here = (ROOT / p).read_text(encoding="utf-8") if (ROOT / p).exists() else ""
        if main_text.returncode == 0 and main_text.stdout != here:
            differ.append(p)
    if differ:
        print("features: differ from origin/main (main's CI writes them): " + ", ".join(differ) +
              "\n    git checkout origin/main -- " + " ".join(differ))
        return 1
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--check-main", action="store_true", help="the files are main's version (the generator still runs)")
    ap.add_argument("--json", type=Path, metavar="FILE", help="write only this tree's features.json, to FILE (lint checks external-skills against it)")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    outs = outputs(ROOT)
    if a.json:
        a.json.write_text(outs[OUT_JSON], encoding="utf-8")
        return 0
    if a.check_main:
        return check_main(outs)
    stale = [p for p, t in outs.items() if not (ROOT / p).exists() or (ROOT / p).read_text(encoding="utf-8") != t]
    if a.check:
        if stale:
            print("features: out of date: " + ", ".join(stale) + " (run `pixi run -e wasm features`)")
            return 1
        return 0
    for p in stale:
        (ROOT / p).write_text(outs[p], encoding="utf-8")
        print("features: wrote " + p)
    return 0


if __name__ == "__main__":
    sys.exit(main())
