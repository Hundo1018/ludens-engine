#!/usr/bin/env python3
"""How often one CI job failed, and how many of those failures carry a given log line.

    python3 scripts/ci_job_rate.py Hundo1018/ludens-engine --workflow android.yml --job "Telemetry APK" \
        --since 2026-12-14 --grep "a tap on Send did not opt in"

Every attempt of every run counts (a rerun that went green is still one failure). Uses `gh api` (REST only).
Prints one line per failed attempt (run, attempt, sha, branch, whether the log has the pattern) and the totals;
--json writes the same rows."""
from __future__ import annotations

import argparse
import json
import subprocess
from collections import Counter


def gh(path: str, raw: bool = False):
    out = subprocess.run(["gh", "api", path], capture_output=True, text=not raw, check=False)
    if out.returncode != 0:
        return None
    return out.stdout if raw else json.loads(out.stdout)


def runs(repo: str, workflow: str, since: str) -> list[dict]:
    got, page = [], 1
    while True:
        d = gh(f"repos/{repo}/actions/workflows/{workflow}/runs?created=>={since}&per_page=100&page={page}")
        if not d or not d["workflow_runs"]:
            return got
        got += d["workflow_runs"]
        page += 1


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("repo")
    ap.add_argument("--workflow", required=True)
    ap.add_argument("--job", required=True, help="a substring of the job name")
    ap.add_argument("--since", required=True, help="YYYY-MM-DD")
    ap.add_argument("--grep", action="append", default=[], help="a log line to look for in failed attempts")
    ap.add_argument("--json")
    a = ap.parse_args()
    rows, tally = [], Counter()
    for r in runs(a.repo, a.workflow, a.since):
        for att in range(1, r["run_attempt"] + 1):
            d = gh(f"repos/{a.repo}/actions/runs/{r['id']}/attempts/{att}/jobs?per_page=100")
            for j in (d or {}).get("jobs", []):
                if a.job not in j["name"]:
                    continue
                tally[j["conclusion"] or j["status"]] += 1
                if j["conclusion"] != "failure":
                    continue
                log = gh(f"repos/{a.repo}/actions/jobs/{j['id']}/logs", raw=True) or b""
                hits = {g: g.encode() in log for g in a.grep}
                for g, h in hits.items():
                    tally[f"failure with {g!r}"] += h
                row = {"run": r["id"], "attempt": att, "job": j["id"], "sha": r["head_sha"][:8],
                       "branch": r["head_branch"], "event": r["event"], "started": j["started_at"], "hits": hits}
                rows.append(row)
                print(row)
    print(dict(tally))
    if a.json:
        with open(a.json, "w") as f:
            json.dump({"tally": tally, "failures": rows}, f, indent=1)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
