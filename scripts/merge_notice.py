#!/usr/bin/env python3
"""Tell the session that merges PRs that one is ready, or that main has a result, without a timer.

.github/workflows/merge-notice.yml runs this after every workflow run, here and (as a called workflow) in the other
Ludens repositories. It comments on that repository's notice PR (branch feature/merge-notices, never merged), which
the merging session is subscribed to:

  a PR's head     once every run on that commit has finished and all checks passed: "PR #n ready". A red PR gets no
                  comment here, its author's thread handles it. A draft or a PR from a fork gets none either.
  a merge train   (branch feature/merge-train-*) once every run has finished: passed, or the failed jobs.
  a push to main  once every run on that commit has finished: passed, or the failed jobs.
  a nightly run   its result, one comment per workflow.
  departure       QUIET_MIN minutes after a ready PR, unless another one turned ready meanwhile: the PRs to merge
                  together. The workflow's `window` job waits for it; the next ready PR cancels that job and starts its
                  own, so the wait always counts from the newest one.

    python3 merge_notice.py on-run --slug "$GITHUB_REPOSITORY" --run-id 123 [--dry-run]
    python3 merge_notice.py depart --slug "$GITHUB_REPOSITORY" --at 1798680000 [--dry-run]

on-run writes `depart_at` (epoch seconds) to $GITHUB_OUTPUT when it announced a ready PR; depart sleeps until then.

Each comment ends in a marker with its kind and commit; the same marker is never posted twice (two workflows that
finish together each see the other as finished). --selftest runs the parts that need no network.
"""
import argparse
import os
import sys
import time

from main_ci import BAD, gh, gh_json, job_summary

NOTICE_BRANCH = "feature/merge-notices"
TRAIN_PREFIX = "feature/merge-train-"
QUIET_MIN = 60  # the user's rule, 2026-12-31: one hour without a newly passed PR
PASSED = {"success", "skipped", "neutral"}


# ---------------------------------------------------------------- pure parts (selftest)

def verdict(runs, checks):
    """("pending" | "green" | "red", failed check names) of one commit.

    runs: its workflow runs; a queued run has no checks yet, so the checks alone would look finished.
    checks: its check runs; only the newest of each name counts, a rerun replaces the failed one."""
    if not runs or any(r["status"] != "completed" for r in runs) or any(c["status"] != "completed" for c in checks):
        return "pending", []
    newest = {}
    for c in sorted(checks, key=lambda c: c["id"]):
        newest[c["name"]] = c["conclusion"]
    failed = sorted(n for n, concl in newest.items() if concl not in PASSED)
    if failed:
        return "red", failed
    return ("green", []) if "success" in newest.values() else ("pending", [])


def marker(kind, key):
    return f"<!-- merge-notice {kind} {key} -->"


def ready_text(pr):
    base = "" if pr["base"]["ref"] == "main" else f"（疊在 `{pr['base']['ref']}` 上）"
    return f"PR #{pr['number']}{base} 的檢查全部通過，commit {pr['head']['sha'][:8]}。"


def depart_text(prs):
    if not prs:
        return f"滿 {QUIET_MIN} 分鐘沒有新通過的 PR，但現在沒有可以合併的 PR。"
    return f"滿 {QUIET_MIN} 分鐘沒有新通過的 PR，可以發車：" + "、".join(f"#{p['number']}" for p in prs) + "。"


def candidate(pr, slug):
    """A PR that may join a train, whatever its checks say."""
    head = pr["head"]
    return bool(head["repo"]) and head["repo"]["full_name"] == slug and not pr["draft"] \
        and head["ref"] != NOTICE_BRANCH and not head["ref"].startswith(TRAIN_PREFIX)


def result_text(what, sha, failed):
    return f"{what} 的 {sha[:8]}：" + (f"失敗，{'、'.join(failed)}。" if failed else "全部通過。")


def selftest():
    ok = True

    def check(cond, what):
        nonlocal ok
        print(f"  [{'PASS' if cond else 'FAIL'}] {what}")
        ok = ok and cond

    def c(i, name, concl, status="completed"):
        return {"id": i, "name": name, "conclusion": concl, "status": status}
    done, queued = {"status": "completed"}, {"status": "queued"}
    check(verdict([done, done], [c(1, "a", "success"), c(2, "deploy", "skipped")]) == ("green", []),
          "passed and skipped checks are green")
    check(verdict([done, queued], [c(1, "a", "success")])[0] == "pending", "a queued run without checks is pending")
    check(verdict([done], [c(1, "a", "success"), c(2, "b", None, "in_progress")])[0] == "pending", "a running check")
    check(verdict([done], [c(1, "a", "failure"), c(2, "b", "success")]) == ("red", ["a"]), "one failure is red")
    check(verdict([done], [c(9, "a", "success"), c(1, "a", "failure")]) == ("green", []), "a green rerun counts")
    check(verdict([done], [c(1, "a", "success"), c(9, "a", "failure")]) == ("red", ["a"]), "a red rerun counts")
    check(verdict([done], [c(1, "a", "cancelled")]) == ("red", ["a"]), "a cancelled check is not a pass")
    check(verdict([done], [c(1, "a", "skipped")])[0] == "pending", "only skipped checks prove nothing")
    check(verdict([], [])[0] == "pending", "no runs at all")
    pr = {"number": 7, "base": {"ref": "main"}, "head": {"sha": "0123456789"}}
    check(ready_text(pr) == "PR #7 的檢查全部通過，commit 01234567。", "ready text")
    check("疊在 `feature/x` 上" in ready_text({**pr, "base": {"ref": "feature/x"}}), "a stacked PR names its base")
    check(result_text("main", "0123456789", ["a, b", "c"]) == "main 的 01234567：失敗，a, b、c。", "failed jobs named")
    check(depart_text([{"number": 3}, {"number": 5}]).endswith("可以發車：#3、#5。"), "departure names its PRs")

    def p(ref, repo="o/r", draft=False):
        return {"draft": draft, "head": {"ref": ref, "repo": repo and {"full_name": repo}}}
    check([candidate(x, "o/r") for x in (p("feature/a"), p("feature/a", draft=True), p("feature/a", "x/r"),
                                         p("feature/a", None), p(NOTICE_BRANCH), p(TRAIN_PREFIX + "20261231"))]
          == [True] + [False] * 5, "drafts, forks, the notice PR and trains do not join a train")
    return 0 if ok else 1


# ---------------------------------------------------------------- GitHub

def pages(path, key=None):
    out, page = [], 1
    while True:
        data = gh_json(f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}")
        data = data[key] if key else data
        out += data
        if len(data) < 100:
            return out
        page += 1


def open_prs(slug, branch):
    return gh_json(f"repos/{slug}/pulls?state=open&head={slug.split('/')[0]}:{branch}")


def commit_verdict(slug, sha, event):
    runs = [r for r in pages(f"repos/{slug}/actions/runs?head_sha={sha}", "workflow_runs") if r["event"] == event]
    suites = {r["check_suite_id"] for r in runs}
    checks = [c for c in pages(f"repos/{slug}/commits/{sha}/check-runs?filter=all", "check_runs")
              if c["check_suite"]["id"] in suites]
    return verdict(runs, checks)


def notice(slug, run):
    """(kind, key, text) of the comment this finished run calls for, or a string that says why there is none."""
    sha, event, branch = run["head_sha"], run["event"], run["head_branch"]
    if event == "pull_request":
        prs = [p for p in open_prs(slug, branch) if p["head"]["sha"] == sha]
        train = branch.startswith(TRAIN_PREFIX)
        prs = [p for p in prs if train or candidate(p, slug)]
        if not prs:
            return "no open PR that can be merged has this commit as its head"
        state, failed = commit_verdict(slug, sha, event)
        if state == "pending" or (state == "red" and not train):
            return f"{state} {failed}"
        n = prs[0]["number"]
        if train:
            return "train", f"{n} {sha} {state}", result_text(f"列車 PR #{n}", sha, failed)
        return "ready", f"{n} {sha}", "\n".join(ready_text(p) for p in prs)
    if branch != "main":
        return f"{event} on {branch}"
    if event == "push":
        state, failed = commit_verdict(slug, sha, event)
        return "pending" if state == "pending" else ("main", f"{sha} {state}", result_text("main", sha, failed))
    if event == "schedule":
        if run["conclusion"] not in BAD | {"success"}:
            return f"nightly {run['conclusion']}"
        failed = []
        if run["conclusion"] in BAD:
            jobs = pages(f"repos/{slug}/actions/runs/{run['id']}/jobs", "jobs")
            failed = job_summary(jobs)[0] or [run["conclusion"]]
        return "nightly", f"{run['id']} {run['run_attempt']}", result_text(f"每晚檢查 {run['name']}", sha, failed)
    return f"event {event}"


def post(a, kind, key, text):
    """Comment on the notice PR. True if it is there now (or a dry run), None if it was already, False without a PR."""
    boxes = open_prs(a.slug, NOTICE_BRANCH)
    if not boxes:
        print(f"no open PR for {NOTICE_BRANCH}; not posted: {text}")
        return False
    path, mark = f"repos/{a.slug}/issues/{boxes[0]['number']}/comments", marker(kind, key)
    if any(mark in c["body"] for c in pages(path)):
        print("already posted:", mark)
        return None
    if not a.dry_run:
        gh(path, "-f", f"body={text}\n\n{mark}")
    print("dry run:" if a.dry_run else "posted:", text, mark)
    return True


def on_run(a):
    found = notice(a.slug, gh_json(f"repos/{a.slug}/actions/runs/{a.run_id}"))
    if isinstance(found, str):
        print("no notice:", found)
        return 0
    done = post(a, *found)
    if done and found[0] == "ready" and "GITHUB_OUTPUT" in os.environ:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"depart_at={int(time.time()) + QUIET_MIN * 60}\n")
    return 1 if done is False else 0


def depart(a):
    while (left := a.at - time.time()) > 0:
        time.sleep(min(left, 60))
    prs = [p for p in pages(f"repos/{a.slug}/pulls?state=open") if candidate(p, a.slug)
           and commit_verdict(a.slug, p["head"]["sha"], "pull_request")[0] == "green"]
    return 1 if post(a, "depart", a.at, depart_text(sorted(prs, key=lambda p: p["number"]))) is False else 0


def main():
    if sys.argv[1:] == ["--selftest"]:
        return selftest()
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r, d = sub.add_parser("on-run"), sub.add_parser("depart")
    r.add_argument("--run-id", required=True)
    d.add_argument("--at", type=int, required=True, help="epoch seconds; sleeps until then")
    for q in (r, d):
        q.add_argument("--slug", required=True)
        q.add_argument("--dry-run", action="store_true", help="print the comment, post nothing")
    a = ap.parse_args()
    return {"on-run": on_run, "depart": depart}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
