#!/usr/bin/env python3
"""List one repo's GitHub Actions runs in a time window and summarise them.

Per branch: how many runs, how many were superseded (cancelled) and the CI minutes
spent; overall: queue wait (created -> started), run time, and the peak number of
runs in flight. Uses `gh api` (REST only).

    python3 ci_runs_day.py Hundo1018/ludens-engine --since 2026-12-08T00:00:00Z [--json out.json]
"""
import argparse
import collections
import json
import subprocess
from datetime import timedelta
from datetime import datetime

def gh(path):
    out = subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True).stdout
    return json.loads(out)

def ts(s):
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ") if s else None

def fetch_runs(repo, since):
    runs, page = [], 1
    while True:
        d = gh(f"repos/{repo}/actions/runs?per_page=100&page={page}&created=>={since}")
        runs += d["workflow_runs"]
        if len(d["workflow_runs"]) < 100:
            return runs
        page += 1

def jobs_of(repo, run_id):
    d = gh(f"repos/{repo}/actions/runs/{run_id}/jobs?per_page=100")
    return d["jobs"]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("repo"); ap.add_argument("--since", required=True)
    ap.add_argument("--jobs", action="store_true", help="also fetch jobs for runner minutes (slow)")
    ap.add_argument("--json")
    a = ap.parse_args()
    runs = fetch_runs(a.repo, a.since)
    rows = []
    for r in runs:
        c, u = ts(r["created_at"]), ts(r["updated_at"])
        row = dict(id=r["id"], wf=r["name"], branch=r["head_branch"], event=r["event"],
                   status=r["status"], concl=r["conclusion"], created=r["created_at"],
                   attempt=r["run_attempt"], sha=r["head_sha"][:7],
                   wall_min=round((u - c).total_seconds() / 60, 1))
        if a.jobs and r["status"] == "completed":
            js = jobs_of(a.repo, r["id"])
            mins = 0.0; q = []
            for j in js:
                if j["started_at"] and j["completed_at"]:
                    mins += (ts(j["completed_at"]) - ts(j["started_at"])).total_seconds() / 60
                if j["started_at"] and j["created_at"]:
                    q.append((ts(j["started_at"]) - ts(j["created_at"])).total_seconds() / 60)
            row["runner_min"] = round(mins, 1)
            row["max_queue_min"] = round(max(q), 1) if q else 0
        rows.append(row)
    by_branch = collections.defaultdict(list)
    for r in rows:
        by_branch[r["branch"]].append(r)
    print(f"runs: {len(rows)}  branches: {len(by_branch)}")
    concl = collections.Counter(r["concl"] or r["status"] for r in rows)
    print("by conclusion:", dict(concl))
    wf = collections.Counter(r["wf"] for r in rows)
    print("by workflow:", dict(wf))
    if a.jobs:
        tot = sum(r.get("runner_min", 0) for r in rows)
        print(f"runner minutes: {tot:.0f}")
        q = sorted(r.get("max_queue_min", 0) for r in rows if "max_queue_min" in r)
        if q:
            print(f"max job queue per run: median {q[len(q)//2]} p90 {q[int(len(q)*.9)]} max {q[-1]} min")
    # peak in flight
    ev = []
    for r in rows:
        c = ts(r["created"]); ev.append((c, 1))
        ev.append((c + timedelta(minutes=r["wall_min"]), -1))
    cur = peak = 0
    for _, d in sorted(ev):
        cur += d; peak = max(peak, cur)
    print("peak runs in flight:", peak)
    print("\nbranch  runs  shas  cancelled  failed  success  sum_wall_min" + ("  runner_min" if a.jobs else ""))
    for b, rs in sorted(by_branch.items(), key=lambda kv: -len(kv[1])):
        n = len(rs); shas = len({r["sha"] for r in rs})
        cc = sum(r["concl"] == "cancelled" for r in rs); f = sum(r["concl"] == "failure" for r in rs)
        ok = sum(r["concl"] == "success" for r in rs)
        line = f"{b}  {n}  {shas}  {cc}  {f}  {ok}  {sum(r['wall_min'] for r in rs):.0f}"
        if a.jobs:
            line += f"  {sum(r.get('runner_min', 0) for r in rs):.0f}"
        print(line)
    if a.json:
        json.dump(rows, open(a.json, "w"), indent=1)

if __name__ == "__main__":
    main()
