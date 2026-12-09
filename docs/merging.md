# Merging many PRs in one evening

Several work threads open PRs against `main` during the day; they are merged together each evening. This page says
how, and why not one by one.

## Why not one by one

Merged one at a time, each merge moves `main`. Every other PR that touches the same lines (the generated index
`llms.txt`, `docs/FEATURES.md`, `docs/features.json`; the `pixi.toml` task list; the step lists in
`.github/workflows/editor.yml` and `parity.yml`; the tables in `AGENTS.md` and `docs/capability-gaps.md`) then conflicts,
gets `main` merged into it, and reruns all its jobs. Measured on 2026-12-08 (`ci_runs_day.py`, below):

| | 2026-12-08, 00:00 to 13:30 UTC |
|---|---|
| workflow runs | 365, on 57 branches, peak 92 in flight |
| runner minutes | 6086, of which 3973 (65 %) on a commit its branch later replaced |
| runs still going when their branch got a newer commit | 20 (728 runner minutes) |
| wait before a job starts (per run, longest job) | median 37.5 min, p90 86 min |
| one PR's jobs | parity 33 runner min over 4 jobs, editor 33 over 6, pages 3.5 over 1 |

The account runs at most 20 jobs at a time (GitHub Free), shared by the four repositories, and one PR push starts 11
jobs here. A stack of 22 PRs pushed at once is 242 jobs: about 12 rounds of the 20 slots before the last one starts.
GitHub's merge queue would do this batching, but it exists only for repositories owned by an organisation; this one
belongs to a user account.

## The merge train

`scripts/merge_train.py` merges the PRs locally, in order, onto one branch cut from `origin/main`, then runs CI once
for all of them:

```sh
python3 scripts/merge_train.py build --repo . --slug Hundo1018/ludens-engine --auto-order \
    --prs 233,234,237,... --generated llms.txt,docs/FEATURES.md,docs/features.json --generated-from-main \
    --check 'bash scripts/deps.sh && pixi run -e wasm lint'
python3 scripts/merge_train.py push   --repo . --slug Hundo1018/ludens-engine --body-head attribution.md
python3 scripts/merge_train.py status --slug Hundo1018/ludens-engine --branch feature/merge-train-YYYYMMDD
python3 scripts/merge_train.py land   --slug Hundo1018/ludens-engine --branch feature/merge-train-YYYYMMDD
```

- `build`: each PR head is merged with `git merge --no-ff`, so it stays an ancestor of the train; when the train PR is
  merged, GitHub shows every one of them as merged. `--auto-order` keeps the given order but puts a stacked PR after
  the PRs its head contains.
- Conflicts are resolved only in two cases. A generated file takes the train's side and is rebuilt by `--regen` after
  the last merge. A hunk where both sides only inserted lines at one place (the base part of the diff3 hunk is empty)
  keeps both; a hunk made only of Markdown table rows merges row by row, keyed by the first cell (a row changed on
  one side only takes that side). The file must still parse: YAML (no key twice, no workflow step name twice), TOML, JSON, Markdown
  tables (same cell count as the header). A hunk where both sides changed the same lines is left alone: that PR, and
  every PR stacked on it, is skipped and listed with the file. Its thread merges `main` into it the next day, once.
- `push` opens one PR for the train; its CI is the only full run. `land` merges it with a merge commit only when
  every check run succeeded (skipped counts as success).
- If the train is red, drop the PR the failing job points at (or split the list in two) and `build` again.

Dry run on 2026-12-08 over the 60 open PRs (the 22-PR stack first, then the rest by number): 31 merged in 34 s, among
them the whole stack; 29 skipped, all because of six PRs that changed the same lines as an earlier one
(`docs/capability-gaps.md` rows, `ui/immediate.mojo`, `README.md`, `scripts/lint.py`, `docs/native-shell.md`) and the
PRs stacked on those six. On the train's tree, `--regen` (deps and the feature index) and `pixi run -e wasm lint`
took 35 s and passed.

## The feature index belongs to main

`docs/FEATURES.md`, `docs/features.json` and `llms.txt` changed in 57 of 60 open PRs on 2026-12-08, so any two PRs
conflicted there even when their code did not, and a PR that was green had to merge main and rerun all its jobs (#249
three times on 2026-12-09). Since then `.github/workflows/features.yml` writes them on main after every push and
commits the result (the same flow as ludens-core's `docs/STRUCTURE.md`), and lint's `features` check
(`scripts/features.py --check-main`) runs the generator and requires the branch's three files to equal `origin/main`'s.
A branch runs `pixi run -e wasm features` to search, then `git checkout origin/main -- docs/FEATURES.md
docs/features.json llms.txt` before committing. A PR opened before this change still carries its own copy: take
main's version once and it stops conflicting there. A merge driver would not help: GitHub's merge button ignores
`.gitattributes` drivers, so the PR would still show the conflict.

## A stack's lower PRs

Give the lower PRs of a stack the label `stacked` before pushing them: `parity` and `editor` then skip their jobs on
those PRs (the `fresh` job sets `run=false`), and only the top PR runs them. The top PR's merge result contains every
lower PR. Adding the label does not start a run; it takes effect from the next push.

## Superseded runs

`parity`, `editor` and `android` cancel a PR's run still going when the PR gets a new commit (`concurrency` with
`cancel-in-progress` on `pull_request` only; nightly runs are never cancelled). `pages` already did.

## Measuring

`python3 scripts/ci_runs_day.py Hundo1018/ludens-engine --since 2026-12-08T00:00:00Z --jobs` prints the table above
for any repository and day (`--jobs` adds runner minutes and queue time, one API call per run).
