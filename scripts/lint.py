"""Fast static checks in one command: `pixi run -e wasm lint` (no build, no GPU).

    pixi run -e wasm lint                # every check, one line each; exit 1 if any fails
    pixi run -e wasm lint -- --only ruff,shellcheck
    pixi run -e wasm lint -- --list

Each check prints its own findings under its line. The checks (ported from ludens-core's scripts/lint.py):

  code-rules   Mojo rules a script can check reliably (scripts/code_rules.py)
  late-field   constructors that hit the Mojo 1.3.0 uninitialized-field bug (ludens-core's scripts/late_field_init.py, from
               build/deps/ludens-core, exported by scripts/deps.sh first: the CI job builds nothing before lint)
  enum-codes   the numbers of enums that are stored or sent (saves, scenes, telemetry, GPU records) stay what
               scripts/enum_codes.txt records (ludens-core's scripts/enum_codes.py; --update adds new cases)
  stale-refs   comments and docs that name code which does not exist (scripts/stale_refs.py)
  ruff         the repo's Python: the bug-finding rules in ruff.toml
  shellcheck   scripts/*.sh
  gen-table    game/demo_table.mojo is what scripts/gen_table.py writes from game/data/demo.schema (#119)
  gen-actions  game/demo_actions.mojo is what scripts/gen_actions.py writes from game/data/demo.actions (#117)
  gen-strings  game/demo_strings.mojo is what scripts/loc.py writes from game/data/strings/*.po (#158)
  gen-particles game/particles_table.mojo is what scripts/gen_table.py writes from game/data/particles.schema (#121)
  gen-icons    editor/icon_lines.mojo and editor/web/icons.mjs are what scripts/assets/make_editor_icons.py writes (#10)
  features     scripts/features.py runs, and docs/FEATURES.md, docs/features.json and llms.txt are main's version (main's
               CI writes them, .github/workflows/features.yml); exports
               build/deps/ludens-core through scripts/deps.sh first when it is missing)
  doc-links    every docs/*.md is named in README.md or AGENTS.md (scripts/doc_links.py)
  external-skills docs/external-skills.toml against the feature index of this tree, and its route cases (#257)
  third-party  shell/android/licenses/wgpu-native.txt is for the pinned wgpu-native (scripts/third_party.py)
  selftests    the selftests of code_rules, stale_refs, features, doc_links, external_skills, hooks, third_party,
               play_policy, main_ci, merge_notice, merge_train and mojo_dev

CI runs it in the `directory rules` job (.github/workflows/editor.yml), next to check-layout.
"""

import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PY = sys.executable


def shell_files() -> list[str]:
    return sorted(str(p.relative_to(ROOT)) for p in (ROOT / "scripts").glob("*.sh"))


CHECKS = {
    "code-rules": lambda: [PY, "scripts/code_rules.py"],
    "late-field": lambda: [PY, "build/deps/ludens-core/scripts/late_field_init.py", "."],
    "enum-codes": lambda: [PY, "build/deps/ludens-core/scripts/enum_codes.py", "."],
    "stale-refs": lambda: [PY, "scripts/stale_refs.py"],
    "ruff": lambda: ["ruff", "check", "--quiet", "--output-format", "concise", "."],
    "shellcheck": lambda: ["shellcheck", "-f", "gcc", *shell_files()],
    "gen-table": lambda: [PY, "scripts/gen_table.py", "game/data/demo.schema", "--table", "game/data/demo.table", "-o", "game/demo_table.mojo", "--check"],
    "gen-actions": lambda: [PY, "scripts/gen_actions.py", "--check"],
    "gen-particles": lambda: [PY, "scripts/gen_table.py", "game/data/particles.schema", "--table", "game/data/particles.table", "-o", "game/particles_table.mojo", "--check"],
    "gen-strings": lambda: [PY, "scripts/loc.py", "gen", "game/data/strings", "--func", "demo_localizer", "-o", "game/demo_strings.mojo", "--check"],
    "gen-icons": lambda: [PY, "scripts/assets/make_editor_icons.py", "--check"],
    "features": lambda: [PY, "scripts/features.py", "--check-main"],
    "doc-links": lambda: [PY, "scripts/doc_links.py"],
    "external-skills": lambda: [PY, "scripts/external_skills.py", "check"],
    "third-party": lambda: [PY, "scripts/third_party.py", "--check"],
    "selftests": lambda: None,
}


def run(argv: list[str]) -> tuple[bool, str]:
    try:
        p = subprocess.run(argv, cwd=ROOT, capture_output=True, text=True, check=False)
    except FileNotFoundError:
        return False, f"{argv[0]} not found (run through pixi: `pixi run -e wasm lint`)"
    return p.returncode == 0, (p.stdout + p.stderr).strip()


def run_check(name: str) -> tuple[bool, str]:
    if name in ("late-field", "enum-codes"):
        ok, out = run(["bash", "scripts/deps.sh"])
        if not ok:
            return False, out
    if name == "external-skills":  # against this tree, not main's committed index: a pin move may move a module
        ok, out = run(["bash", "scripts/deps.sh"])
        if not ok:
            return False, out
        with tempfile.TemporaryDirectory() as d:
            index = str(Path(d) / "features.json")
            ok, out = run([PY, "scripts/features.py", "--json", index])
            return run([PY, "scripts/external_skills.py", "--features", index, "check"]) if ok else (ok, out)
    if name == "selftests":
        outs, ok = [], True
        for s in ("scripts/code_rules.py", "scripts/stale_refs.py", "scripts/features.py", "scripts/doc_links.py",
                  "scripts/external_skills.py", "scripts/hooks.py", "scripts/third_party.py", "scripts/play_policy.py",
                  "scripts/main_ci.py", "scripts/merge_notice.py", "scripts/merge_train.py",
                  "scripts/mojo_dev.py"):
            good, out = run([PY, s, "--selftest"])
            ok = ok and good
            if not good:
                outs.append(out)
        return ok, "\n".join(outs)
    return run(CHECKS[name]())


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", help="comma-separated subset of: " + ", ".join(CHECKS))
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    if a.list:
        print("\n".join(CHECKS))
        return 0
    names = a.only.split(",") if a.only else list(CHECKS)
    unknown = [n for n in names if n not in CHECKS]
    if unknown:
        print("lint: unknown check(s): " + ", ".join(unknown))
        return 2
    failed = []
    for n in names:
        ok, out = run_check(n)
        print(f"[lint] {'ok  ' if ok else 'FAIL'} {n}")
        if not ok:
            failed.append(n)
            for line in out.splitlines():
                print("    " + line)
    if failed:
        print("lint: failed: " + ", ".join(failed))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
