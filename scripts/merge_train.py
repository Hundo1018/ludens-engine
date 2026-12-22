#!/usr/bin/env python3
"""Nightly merge train: merge many PRs into one branch, run CI once, land them together.

Without a merge queue (GitHub offers it only to organisation-owned repositories), merging PRs one by one makes
every later PR conflict with the new main, get `merge main` pushed into it and rerun its whole CI. The train does
the merges locally instead, in the given order, onto one branch cut from origin/main:

  build   merge each PR head into feature/merge-train-<date> (`git merge --no-ff`, so every PR head stays an
          ancestor and GitHub marks the PR merged when the train lands). Conflicts are resolved only where it is
          safe: a generated file takes either side and is rebuilt by --regen at the end (or, with
          --generated-from-main, set back to main's version for files CI writes on main); a hunk where both sides
          only inserted lines (base empty) keeps both, a hunk of Markdown table rows merges row by row (keyed by the first cell), and the file must still parse (YAML, TOML, JSON; Markdown
          tables keep their column count). Anything else: that PR is left out and reported.
  push    push the train branch and open (or update) one PR for it; its CI is the only full run of the night.
  status  CI state of the train PR.
  land    merge the train PR with a merge commit once every check run succeeded, then report which PRs GitHub
          now shows as merged. With --watch-main it then waits for main's runs of the merge commit (tests on
          main, deploys), reruns failed jobs once and exits 1 if one is still red (`main_ci.py watch`).

    python3 merge_train.py build  --repo /home/user/ludens-engine --slug Hundo1018/ludens-engine \
        --prs 233,234,237 --generated llms.txt,docs/FEATURES.md,docs/features.json \
        --regen 'bash scripts/deps.sh && pixi run -e wasm features' --check 'pixi run -e wasm lint'
    python3 merge_train.py push   --repo ... --slug ... [--body-extra FILE]
    python3 merge_train.py status --slug ... --branch feature/merge-train-20261208
    python3 merge_train.py land   --slug ... --branch feature/merge-train-20261208 [--watch-main]

`build` writes merge-train.json in the repo's git dir (order, merged, skipped and why); `push` reads it.
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys
import time
import tomllib

try:
    import yaml
except ImportError:  # the YAML check is skipped, with a note in the report
    yaml = None


def run(cmd, cwd=None, check=True, capture=True, shell=False):
    p = subprocess.run(cmd, cwd=cwd, check=False, capture_output=capture, text=True, shell=shell)
    if check and p.returncode != 0:
        raise SystemExit(f"failed: {cmd}\n{p.stdout}\n{p.stderr}")
    return p


def git(repo, *args, check=True):
    return run(["git", "-C", repo, *args], check=check)


def gh(*args, check=True):
    return run(["gh", "api", *args], check=check)


def gh_json(*args):
    return json.loads(gh(*args).stdout)


# ---------------------------------------------------------------- conflict resolution

MARK_O, MARK_B, MARK_S, MARK_T = "<<<<<<< ", "||||||| ", "=======", ">>>>>>> "


def resolve_insertions(text):
    """Resolve diff3 conflict hunks whose base part is empty (both sides inserted at one place): keep ours,
    then the lines of theirs that ours does not already have. Returns (text, unresolved_hunk_count)."""
    out, i, lines, bad = [], 0, text.splitlines(keepends=True), 0
    while i < len(lines):
        ln = lines[i]
        if not ln.startswith(MARK_O):
            out.append(ln)
            i += 1
            continue
        ours, base, theirs, part = [], [], [], "o"
        start = i
        i += 1
        while i < len(lines) and not lines[i].startswith(MARK_T):
            cur = lines[i]
            if cur.startswith(MARK_B) and part == "o":
                part = "b"
            elif cur.rstrip("\r\n") == MARK_S and part in ("o", "b"):
                part = "t"
            else:
                {"o": ours, "b": base, "t": theirs}[part].append(cur)
            i += 1
        end_marker = lines[i] if i < len(lines) else ""
        i += 1
        rows = merge_table_rows(ours, base, theirs) if part == "t" else None
        if rows is not None:
            out.extend(rows)
            continue
        if part != "t" or any(b.strip() for b in base):
            bad += 1
            out.extend(lines[start:i - 1])
            out.append(end_marker)
            continue
        # Both sides whole: dropping "theirs lines that ours already has" deleted shared lines such as `}`,
        # `return 0;` and blank lines inside C functions (train 2026-12-15, w2c_host.c). Identical sides keep one copy.
        out.extend(ours)
        if theirs != ours:
            out.extend(theirs)
    return "".join(out), bad


SECTION = re.compile(r"^--- (\S+) ---$")


def dedupe_sections(text):
    """A .txt of `--- NAME ---` sections (ludens-core's golden) must have each name once; keeping both sides of a hunk
    repeats a section both PRs added. Keeps the first copy (the train's own side). Returns (text, names whose copies
    differed): which copy is right is known only after a test run, so those names are reported."""
    out, seen, differ, name, start = [], {}, [], None, 0

    def close():
        body = "".join(out[start:]).rstrip()
        if name in seen:
            del out[start:]
            if body != seen[name] and name not in differ:
                differ.append(name)
        elif name is not None:
            seen[name] = body

    for ln in text.splitlines(keepends=True):
        m = SECTION.match(ln.rstrip("\r\n"))
        if m:
            close()
            name, start = m.group(1), len(out)
        out.append(ln)
    close()
    return "".join(out), differ


CODE_EXT = (".c", ".h", ".cc", ".cpp", ".ts", ".js", ".mjs", ".mojo", ".py", ".rs", ".kt", ".java", ".gradle")
PAIRS = ("{}", "[]", "()")


def bracket_balance(text):
    """(open - close) for {}, [] and (), counted naively: strings and comments count the same on every side."""
    return tuple(text.count(o) - text.count(c) for o, c in PAIRS)


def bracket_problem(path, result, ours, base, theirs):
    """None if the merged code file has the bracket balance a union of both sides must have: ours + theirs - base.
    git factors lines both sides end with (a `}`) out of an insertion hunk, so keeping both sides can leave one
    function unclosed; that resolution is refused here and the PR is skipped."""
    if not path.endswith(CODE_EXT):
        return None
    want = tuple(o + t - b for o, b, t in zip(bracket_balance(ours), bracket_balance(base), bracket_balance(theirs), strict=True))
    got = bracket_balance(result)
    if got == want:
        return None
    return "brackets " + ", ".join(f"{p} {g - w:+d}" for p, g, w in zip(PAIRS, got, want, strict=True) if g != w)


def _row_key(line):
    cells = line.strip().strip("|").split("|")
    return cells[0].strip() if cells else ""


def merge_table_rows(ours, base, theirs):
    """Three-way merge of a hunk made only of Markdown table rows, row by row, keyed by the first cell: a row
    changed (or added, or removed) on one side only takes that side. None when a row changed on both sides
    differently, when a key repeats, or when the hunk is not all table rows."""
    parts = (ours, base, theirs)
    if not ours and not theirs:
        return None
    for part in parts:
        if any(not ln.lstrip().startswith("|") for ln in part):
            return None
        keys = [_row_key(ln) for ln in part]
        if len(set(keys)) != len(keys):
            return None
    o, b, t = ({_row_key(ln): ln for ln in part} for part in parts)
    order = []
    for part in (ours, theirs):  # ours' order, then rows only theirs has, after their predecessor
        for ln in part:
            k = _row_key(ln)
            if k not in order:
                prev = [_row_key(x) for x in part[:part.index(ln)]]
                pos = max((order.index(x) + 1 for x in prev if x in order), default=0) if part is theirs else len(order)
                order.insert(pos, k)
    for k in b:
        if k not in order:
            order.append(k)
    out = []
    for k in order:
        ov, bv, tv = o.get(k), b.get(k), t.get(k)
        if ov == tv:
            v = ov
        elif ov == bv:
            v = tv
        elif tv == bv:
            v = ov
        else:
            return None
        if v is not None:
            out.append(v)
    return out


def table_problems(text):
    """Markdown tables whose rows do not match the header's column count (a sign of a bad union)."""
    probs, header = [], None
    for n, ln in enumerate(text.splitlines(), 1):
        s = ln.strip()
        if s.startswith("|") and s.endswith("|"):
            cells = len(re.findall(r"(?<!\\)\|", s)) - 1
            if header is None:
                header = cells
            elif cells != header:
                probs.append(f"line {n}: {cells} cells, header has {header}")
        else:
            header = None
    return probs


class DupKeyLoader(yaml.SafeLoader if yaml else object):
    pass


if yaml:
    def _no_dups(loader, node, deep=False):
        keys = [loader.construct_object(k, deep=deep) for k, _ in node.value]
        dups = {k for k in keys if keys.count(k) > 1}
        if dups:
            raise yaml.constructor.ConstructorError(None, None, f"duplicate keys {sorted(map(str, dups))}",
                                                    node.start_mark)
        return loader.construct_mapping(node, deep)
    DupKeyLoader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _no_dups)


def validate(path, text):
    """None if the file still parses; else why not."""
    try:
        if path.endswith((".yml", ".yaml")):
            if yaml is None:
                return None
            doc = yaml.load(text, Loader=DupKeyLoader)
            # GitHub workflow steps: a step written twice under one name is a bad union too.
            for job in (doc or {}).get("jobs", {}).values() if isinstance(doc, dict) else []:
                names = [s.get("name") for s in job.get("steps", []) if isinstance(s, dict) and s.get("name")]
                d = {x for x in names if names.count(x) > 1}
                if d:
                    return f"step named twice: {sorted(d)}"
        elif path.endswith(".toml"):
            tomllib.loads(text)
        elif path.endswith(".json"):
            json.loads(text)
        elif path.endswith(".md"):
            p = table_problems(text)
            if p:
                return "; ".join(p[:3])
    except Exception as e:  # noqa: BLE001 - any parse error means the resolution is wrong
        return f"{type(e).__name__}: {str(e).splitlines()[0]}"
    return None


# ---------------------------------------------------------------- build

def stage_text(repo, stage, path):
    """The file at an index stage of a conflicted merge (1 base, 2 ours, 3 theirs); "" when that side has none."""
    p = git(repo, "show", f":{stage}:{path}", check=False)
    return p.stdout if p.returncode == 0 else ""


def selftest():
    """The resolutions on the cases that went wrong before; exits 1 on a failure."""
    fails = []

    def check(cond, what):
        if not cond:
            fails.append(what)

    # 2026-12-15: two PRs added a function at one place; git left the shared closing `}` outside the hunk.
    ours_f = "int a(void) {\n  if (x) {\n    return 0;\n  }\n  return 1;\n}\n"
    theirs_f = "int b(void) {\n  if (y) {\n    return 0;\n  }\n  return 2;\n}\n"
    base_f = ""
    hunk = ("<<<<<<< ours\nint a(void) {\n  if (x) {\n    return 0;\n  }\n  return 1;\n||||||| base\n=======\n"
            "int b(void) {\n  if (y) {\n    return 0;\n  }\n  return 2;\n>>>>>>> theirs\n}\n")
    text, bad = resolve_insertions(hunk)
    check(bad == 0, "insertion hunk resolved")
    check(text.count("    return 0;\n") == 2 and text.count("  }\n") == 2, "lines both sides share are kept twice")
    check(bracket_problem("x.c", text, ours_f, base_f, theirs_f) == "brackets {} +1", "unclosed function refused")
    whole = ours_f + theirs_f
    check(bracket_problem("x.c", whole, ours_f, base_f, theirs_f) is None, "a correct union passes")
    check(bracket_problem("x.md", text, ours_f, base_f, theirs_f) is None, "only code files are counted")
    same, bad = resolve_insertions("<<<<<<< o\nimport a\n||||||| b\n=======\nimport a\n>>>>>>> t\n")
    check((same, bad) == ("import a\n", 0), "identical sides keep one copy")
    # 2026-12-23: three PRs of one stack carried the same new golden sections; the union kept each three times.
    a, b = "--- t/a ---\n1\n", "--- t/b ---\n2\n"
    check(dedupe_sections(a + b + a + b) == (a + b, []), "a repeated section is kept once")
    check(dedupe_sections(a + b + "--- t/a ---\n9\n") == (a + b, ["t/a"]), "a section with two versions is reported")
    check(dedupe_sections("head\n" + a + b) == ("head\n" + a + b, []), "distinct sections stay")
    for f in fails:
        print("FAIL", f)
    print(f"merge_train selftest: {10 - len(fails)} / 10")
    return 1 if fails else 0


def state_file(repo):
    d = git(repo, "rev-parse", "--absolute-git-dir").stdout.strip()
    return os.path.join(d, "merge-train.json")


def build(a):
    repo = a.repo
    state_path = state_file(repo)
    prs = [int(x) for x in a.prs.split(",") if x.strip()]
    generated = [x for x in (a.generated or "").split(",") if x]
    branch = a.branch or f"feature/merge-train-{datetime.date.today():%Y%m%d}"
    git(repo, "fetch", "-q", "origin", "main")
    refs = [f"pull/{n}/head:refs/train/{n}" for n in prs]
    git(repo, "fetch", "-q", "-f", "origin", *refs)
    git(repo, "checkout", "-q", "-B", branch, "origin/main")
    if a.auto_order:
        # Stable topological order: the given order, except that a PR whose head contains another PR's head
        # (a stack) waits until that PR is placed.
        anc = {n: {m for m in prs if m != n and git(repo, "merge-base", "--is-ancestor", f"refs/train/{m}",
                                                    f"refs/train/{n}", check=False).returncode == 0} for n in prs}
        placed, rest = [], list(prs)
        while rest:
            n = next((x for x in rest if anc[x] <= set(placed)), rest[0])
            placed.append(n)
            rest.remove(n)
        prs = placed
    merged, skipped, auto = [], [], {}
    t0 = datetime.datetime.now()
    for n in prs:
        info = gh_json(f"repos/{a.slug}/pulls/{n}") if a.slug else {"title": "", "head": {"sha": ""}}
        title = info.get("title", "")
        msg = f"Merge #{n}: {title}" if title else f"Merge #{n}"
        p = git(repo, "-c", "merge.conflictStyle=diff3", "merge", "--no-ff", "-q",
                "-X", "diff-algorithm=histogram", "-m", msg, f"refs/train/{n}", check=False)
        if p.returncode == 0:
            merged.append(n)
            continue
        conflicted = git(repo, "diff", "--name-only", "--diff-filter=U").stdout.split()
        if not conflicted:
            git(repo, "merge", "--abort", check=False)
            skipped.append({"pr": n, "why": (p.stdout + p.stderr).strip()[-400:]})
            continue
        why, done = [], []
        for f in conflicted:
            fp = os.path.join(repo, f)
            if f in generated:
                git(repo, "checkout", "--ours", "--", f)
                git(repo, "add", "--", f)
                done.append(f"{f} (generated)")
                continue
            try:
                text = open(fp, encoding="utf-8").read()
            except (UnicodeDecodeError, FileNotFoundError):
                why.append(f"{f}: binary or deleted on one side")
                continue
            new, bad = resolve_insertions(text)
            if bad:
                why.append(f"{f}: {bad} hunk(s) changed the same lines")
                continue
            differ = []
            if f.endswith(".txt"):
                new, differ = dedupe_sections(new)
            err = validate(f, new) or bracket_problem(f, new, *(stage_text(repo, k, f) for k in (2, 1, 3)))
            if err:
                why.append(f"{f}: after keeping both sides: {err}")
                continue
            open(fp, "w", encoding="utf-8").write(new)
            git(repo, "add", "--", f)
            done.append(f + (f" (sections with two versions, kept the train's: {', '.join(differ)})" if differ else ""))
        if why:
            git(repo, "merge", "--abort")
            stuck = [m for m in (k["pr"] for k in skipped) if git(
                repo, "merge-base", "--is-ancestor", f"refs/train/{m}", f"refs/train/{n}", check=False).returncode == 0]
            if stuck:
                why = [f"built on skipped #{stuck[0]}"]
            skipped.append({"pr": n, "why": "; ".join(why)})
        else:
            git(repo, "commit", "-q", "--no-edit", "-m", msg + "\n\nmerge train: kept both sides in " + ", ".join(done))
            merged.append(n)
            auto[n] = done
    if a.generated_from_main and generated and merged:
        # The repo's CI writes these on main after the merge; the train keeps main's version.
        git(repo, "checkout", "origin/main", "--", *generated)
        if git(repo, "diff", "--cached", "--quiet", check=False).returncode:
            git(repo, "commit", "-q", "-m", "chore: keep main's " + ", ".join(generated) + " (CI writes them on main)")
    regen = None
    if a.regen and merged:
        r = run(a.regen, cwd=repo, check=False, shell=True)
        regen = {"code": r.returncode, "tail": (r.stdout + r.stderr)[-800:]}
        if r.returncode == 0 and generated:
            git(repo, "add", "--", *generated)
            if git(repo, "diff", "--cached", "--quiet", check=False).returncode:
                git(repo, "commit", "-q", "-m", "chore: regenerate " + ", ".join(generated) + " after the merge train")
    check = None
    if a.check and merged:
        r = run(a.check, cwd=repo, check=False, shell=True)
        check = {"code": r.returncode, "tail": (r.stdout + r.stderr)[-1500:]}
    secs = (datetime.datetime.now() - t0).total_seconds()
    state = {"slug": a.slug, "branch": branch, "order": prs, "merged": merged, "skipped": skipped,
             "auto_resolved": auto, "regen": regen, "check": check, "seconds": round(secs, 1),
             "head": git(repo, "rev-parse", "HEAD").stdout.strip(),
             "main": git(repo, "rev-parse", "origin/main").stdout.strip(),
             "yaml_check": yaml is not None}
    json.dump(state, open(state_path, "w"), indent=1)
    print(report(state))
    return 0 if not skipped and (check is None or check["code"] == 0) else 1


def report(s):
    out = [f"train {s['branch']} on main {s['main'][:7]} -> {s['head'][:7]} ({s['seconds']} s)",
           f"merged {len(s['merged'])}/{len(s['order'])}: " + ", ".join(f"#{n}" for n in s["merged"])]
    for n, fs in s["auto_resolved"].items():
        out.append(f"  #{n}: resolved {', '.join(fs)}")
    for k in s["skipped"]:
        out.append(f"skipped #{k['pr']}: {k['why']}")
    if s.get("regen"):
        out.append(f"regen exit {s['regen']['code']}")
    if s.get("check"):
        out.append(f"check exit {s['check']['code']}" + ("" if s["check"]["code"] == 0 else "\n" + s["check"]["tail"]))
    if not s.get("yaml_check"):
        out.append("note: PyYAML missing, YAML files were not parsed after resolution")
    return "\n".join(out)


# ---------------------------------------------------------------- push / status / land

def push(a):
    s = json.load(open(state_file(a.repo)))
    git(a.repo, "push", "-q", "-f", "origin", f"HEAD:refs/heads/{s['branch']}")
    owner = a.slug.split("/")[0]
    open_prs = gh_json(f"repos/{a.slug}/pulls?state=open&head={owner}:{s['branch']}")
    body = ""
    if a.body_head:
        body += open(a.body_head, encoding="utf-8").read().rstrip() + "\n\n"
    body += ("Merge train: these PRs merged in this order onto main, one CI run for all of them. "
             "Landing this PR with a merge commit marks each of them merged.\n\n" +
             "\n".join(f"- #{n}" for n in s["merged"]) + "\n\n```\n" + report(s) + "\n```\n")
    if a.body_tail:
        body += "\n" + open(a.body_tail, encoding="utf-8").read().rstrip() + "\n"
    if open_prs:
        n = open_prs[0]["number"]
        gh(f"repos/{a.slug}/pulls/{n}", "-X", "PATCH", "-f", f"body={body}")
    else:
        title = f"chore: merge train {s['branch'].rsplit('-', 1)[-1]} ({len(s['merged'])} PRs)"
        n = gh_json(f"repos/{a.slug}/pulls", "-X", "POST", "-f", f"title={title}", "-f", f"head={s['branch']}",
                    "-f", "base=main", "-f", f"body={body}")["number"]
    print(f"train PR #{n}")
    return 0


def train_pr(slug, branch):
    owner = slug.split("/")[0]
    prs = gh_json(f"repos/{slug}/pulls?state=open&head={owner}:{branch}")
    if not prs:
        raise SystemExit(f"no open PR for {branch}")
    return prs[0]


def checks(slug, sha):
    runs = gh_json(f"repos/{slug}/commits/{sha}/check-runs?per_page=100")["check_runs"]
    return [(r["name"], r["status"], r["conclusion"]) for r in runs]


def status(a):
    pr = train_pr(a.slug, a.branch)
    cs = checks(a.slug, pr["head"]["sha"])
    done = sum(1 for _, st, _ in cs if st == "completed")
    bad = [(n, c) for n, st, c in cs if st == "completed" and c not in ("success", "skipped", "neutral")]
    print(f"train PR #{pr['number']} {pr['head']['sha'][:7]}: {done}/{len(cs)} checks done, {len(bad)} failed")
    for n, c in bad:
        print(f"  {c}: {n}")
    return 0 if not bad and done == len(cs) and cs else 1


def land(a):
    pr = train_pr(a.slug, a.branch)
    cs = checks(a.slug, pr["head"]["sha"])
    if not cs or any(st != "completed" or c not in ("success", "skipped", "neutral") for _, st, c in cs):
        print("not landing: checks not all green")
        return status(a) or 1
    merge_sha = json.loads(gh(f"repos/{a.slug}/pulls/{pr['number']}/merge", "-X", "PUT", "-f", "merge_method=merge",
                              "-f", f"sha={pr['head']['sha']}").stdout)["sha"]
    body = pr.get("body") or ""
    nums = [int(x) for x in re.findall(r"^- #(\d+)$", body, re.M)]
    merged = []
    for _ in range(12):  # GitHub marks the contained PRs merged a little after the push, not at once
        merged = [n for n in nums if gh_json(f"repos/{a.slug}/pulls/{n}").get("merged")]
        if len(merged) == len(nums):
            break
        time.sleep(10)
    print(f"landed train #{pr['number']}; GitHub shows merged {len(merged)}/{len(nums)}")
    rest = sorted(set(nums) - set(merged))
    if rest:
        print("not shown merged (close them by hand if their head is on main):", rest)
    # A landed train is not done until main's own runs (tests on main, the deploy) are green: watch them, rerun
    # failed jobs once, and report what is still red (scripts/main_ci.py; docs/merging.md "After landing").
    watch_cmd = [sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "main_ci.py"), "watch",
                 "--slug", a.slug, "--sha", merge_sha, "--rerun", "--timeout-min", str(a.timeout_min)]
    print("main at", merge_sha[:7], "- watch its runs with:", " ".join(watch_cmd[1:]))
    if a.watch_main:
        return run(watch_cmd, check=False, capture=False).returncode
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("--repo", required=True)
    b.add_argument("--slug", help="owner/name, for PR titles (offline without it)")
    b.add_argument("--prs", required=True, help="comma-separated, in merge order")
    b.add_argument("--branch")
    b.add_argument("--auto-order", action="store_true", help="put stacked PRs after the PRs they contain")
    b.add_argument("--generated", help="comma-separated paths rebuilt by --regen")
    b.add_argument("--regen", help="shell command, run in the repo after the merges")
    b.add_argument("--generated-from-main", action="store_true",
                   help="end with main's version of --generated (for files CI writes on main) instead of --regen")
    b.add_argument("--check", help="shell command, run in the repo at the end (lint)")
    p = sub.add_parser("push")
    p.add_argument("--repo", required=True)
    p.add_argument("--slug", required=True)
    p.add_argument("--body-head", help="file put before the PR body (attribution lines)")
    p.add_argument("--body-tail", help="file put after the PR body")
    for name in ("status", "land"):
        q = sub.add_parser(name)
        q.add_argument("--slug", required=True)
        q.add_argument("--branch", required=True)
        if name == "land":
            q.add_argument("--watch-main", action="store_true",
                           help="after landing, wait for main's runs of the merge commit, rerun failed jobs once; "
                                "exit 1 if one is still red (main_ci.py watch)")
            q.add_argument("--timeout-min", type=float, default=90)
    if sys.argv[1:] == ["--selftest"]:
        return selftest()
    a = ap.parse_args()
    return {"build": build, "push": push, "status": status, "land": land}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
