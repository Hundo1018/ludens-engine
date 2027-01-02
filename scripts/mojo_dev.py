#!/usr/bin/env python3
"""Run a repository's checks on Mojo's development version and keep one issue with the result.

.github/workflows/mojo-dev-run.yml calls it once a week for every Ludens repository, so that a change in Mojo is known
before it is released. It blocks no pull request. Run it in the repository's root:

  use                  point pixi.toml at the development channel, free the Mojo pins and solve again. The change stays
                       in the working tree: never commit it.
  run OUT CMD...       run every command, go on after a failure, and write OUT (Markdown: the Mojo version, each command
                       with its result, compiler errors and deprecation warnings counted). Exit 1 if a command failed.
  report OUT --slug S  a failure opens the issue labelled `mojo-dev` or rewrites its text; a pass closes it.

  --selftest           checks of the parts that need neither pixi nor the network."""
import argparse
import json
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

STABLE = "https://conda.modular.com/max"
DEV = "https://conda.modular.com/max-nightly"
PACKAGES = ("mojo", "mojo-compiler", "max", "modular")
LABEL = "mojo-dev"
TITLE = "Mojo development version: checks fail"
FAILED = "**failed**"


# ---------------------------------------------------------------- pure parts (selftest)

def to_dev(text: str) -> tuple[str, list[str]]:
    """pixi.toml with the development channel and free Mojo versions, and the packages that were freed."""
    if f'"{STABLE}"' not in text:
        raise SystemExit(f"mojo_dev: pixi.toml does not list {STABLE}")
    freed: list[str] = []

    def free(m: re.Match) -> str:
        if m[1] not in freed:
            freed.append(m[1])
        return f'{m[1]} = "*"'
    names = "|".join(PACKAGES)
    text = re.sub(rf'^({names})\s*=\s*"[^"]*"', free, text, flags=re.MULTILINE)
    return text.replace(f'"{STABLE}"', f'"{DEV}"'), freed


def messages(log: str, kind: str) -> Counter:
    """The compiler's messages of one kind ("error" / "warning"), without their place in the source."""
    return Counter(m.strip() for m in re.findall(rf"\.mojo:\d+:\d+: {kind}: ([^\n]+)", log))


def section(title: str, found: Counter, top: int = 20) -> list[str]:
    if not found:
        return []
    more = [f"- and {len(found) - top} more kinds"] if len(found) > top else []
    return ["", f"### {title} ({found.total()})", "", *(f"- {n} x `{m.replace('`', chr(39))}`" for m, n in found.most_common(top)), *more]


def summary(version: str, results: list[tuple[str, int, str]]) -> str:
    """`results`: command, exit code, output."""
    log = "\n".join(out for _, _, out in results)
    lines = [f"Mojo: `{version}`", "", "| Command | Result |", "|---|---|",
             *(f"| `{c}` | {FAILED + f' ({rc})' if rc else 'passed'} |" for c, rc, _ in results)]
    lines += section("Compiler errors", messages(log, "error"))
    lines += section("Deprecations", Counter({m: n for m, n in messages(log, "warning").items() if "deprecated" in m}))
    for c, rc, out in results:
        if rc:
            lines += ["", f"### End of `{c}`", "", "````", *out.rstrip().split("\n")[-40:], "````"]
    return "\n".join(lines) + "\n"


def selftest() -> int:
    ok = True

    def check(cond: bool, what: str) -> None:
        nonlocal ok
        print(f"  [{'PASS' if cond else 'FAIL'}] {what}")
        ok = ok and cond
    text, freed = to_dev(f'channels = ["{STABLE}", "conda-forge"]\nmojo = "==1.3.0"\nmojo-compiler = ">=1.3.0,<1.4"\nclang = "23.*"\n')
    check(freed == ["mojo", "mojo-compiler"] and 'mojo = "*"' in text and 'clang = "23.*"' in text, "only the Mojo pins are freed")
    check(f'["{DEV}", "conda-forge"]' in text, "the development channel takes the stable one's place")
    log = "a.mojo:1:2: error: no 'x'\nb.mojo:9:1: error: no 'x'\nc.mojo:3:3: warning: 'f' is deprecated, use 'g'\nc.mojo:4:3: warning: unused\n"
    s = summary("Mojo 9", [("t 1", 0, ""), ("t 2", 1, log)])
    check("| `t 1` | passed |" in s and f"| `t 2` | {FAILED} (1) |" in s, "each command has its result")
    check("- 2 x `no 'x'`" in s and "Compiler errors (2)" in s, "the same error at two places is one line")
    check("'f' is deprecated" in s.split("End of")[0] and "unused" not in s.split("End of")[0], "deprecations are listed, other warnings are not")
    check("### End of `t 1`" not in s, "only a failed command shows its output")
    return 0 if ok else 1


# ---------------------------------------------------------------- pixi, GitHub

def use() -> int:
    p = Path("pixi.toml")
    text, freed = to_dev(p.read_text())
    p.write_text(text)
    return subprocess.run(["pixi", "update", *freed], check=False).returncode


def run(out: Path, commands: list[str]) -> int:
    v = subprocess.run(["pixi", "run", "mojo", "--version"], capture_output=True, text=True, check=False)
    results = []
    for c in commands:
        print(f"::group::{c}", flush=True)
        with tempfile.TemporaryFile("w+", errors="replace") as log:
            p = subprocess.Popen(["bash", "-c", c], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
            assert p.stdout
            for line in p.stdout:
                print(line, end="", flush=True)
                log.write(line)
            rc = p.wait()
            log.seek(0)
            results.append((c, rc, log.read()))
        print(f"::endgroup::\n{c}: exit code {rc}", flush=True)
    out.write_text(summary(v.stdout.strip() or "did not start", results))
    return 1 if any(rc for _, rc, _ in results) else 0


def gh(*args: str, data: dict | None = None, check: bool = True):
    p = subprocess.run(["gh", "api", *args, *(["--input", "-"] if data is not None else [])], capture_output=True, text=True,
                       check=False, input=json.dumps(data) if data is not None else None)
    if check and p.returncode:
        raise SystemExit(f"gh api {' '.join(args)} failed:\n{p.stdout}\n{p.stderr}")
    return json.loads(p.stdout or "null")


def report(out: Path, slug: str, run_url: str) -> int:
    # No file: the run stopped before its commands, when pixi found no solution for the development version.
    text = out.read_text() if out.exists() else f"{FAILED}: no environment with the development version could be made.\n"
    body = text + (f"\nRun: {run_url}\n" if run_url else "")
    open_ = [i for i in gh(f"repos/{slug}/issues?state=open&labels={LABEL}") if "pull_request" not in i]
    if FAILED not in text:
        for i in open_:
            gh(f"repos/{slug}/issues/{i['number']}", "-X", "PATCH", data={"state": "closed", "body": body})
        print(f"passed; issues closed: {[i['number'] for i in open_]}")
    elif open_:
        gh(f"repos/{slug}/issues/{open_[0]['number']}", "-X", "PATCH", data={"body": body})
        print(f"failed; #{open_[0]['number']} rewritten")
    else:
        gh(f"repos/{slug}/labels", data={"name": LABEL, "color": "fbca04", "description": TITLE}, check=False)  # refused when it exists
        print(f"failed; opened #{gh(f'repos/{slug}/issues', data={'title': TITLE, 'body': body, 'labels': [LABEL]})['number']}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--selftest", action="store_true")
    sub = ap.add_subparsers(dest="what")
    sub.add_parser("use")
    p = sub.add_parser("run")
    p.add_argument("out", type=Path)
    p.add_argument("commands", nargs="+")
    p = sub.add_parser("report")
    p.add_argument("out", type=Path)
    p.add_argument("--slug", required=True)
    p.add_argument("--run-url", default="")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if a.what == "use":
        return use()
    if a.what == "run":
        return run(a.out, a.commands)
    if a.what == "report":
        return report(a.out, a.slug, a.run_url)
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
