---
name: local-sweep-temp
description: Nightly sweep temporarily moved from work to this machine (2026-08-12)
metadata:
  type: project
---

As of 2026-08-12, `work`'s nightly sweep cron (`6 3 * * 1-5
scripts/nightly-review-sweep.sh`, see [[cron-job]]) is commented out in
`work`'s crontab. Review generation runs instead via
`scripts/local-review-sweep.sh` on this machine, same schedule (`6 3 * * 1-5`),
feeding the existing `morning-post-reviews.sh` / `/post-reviews` walkthrough
unchanged.

`local-review-sweep.sh` is `nightly-review-sweep.sh` adapted to run here:
same discovery (`gh search prs --review-requested=@me`) and same
skip/incremental/full decision ([[incremental-review]], [[review-discovery]]),
but each pipeline stage runs via the local `claude` CLI
(`--dangerously-skip-permissions`) instead of Copilot CLI, against agent
definitions copied into this repo's `agents/` (`code-reviewer.md`,
`review-verifier.md`, `review-drafter.md` — paths inside them use a
`{{REPO_ROOT}}` placeholder that the sweep fills in).
Their accumulated learnings were copied from `work:~/agent/code-review/agent-memory/`
into this repo's `agent-memory/` (gitignored) so the pipeline didn't start
cold.

**Why:** `work`'s skip logic is local-artifact-based, not GitHub-based
([[incremental-review]]) — pausing `work`'s sweep without also feeding it
equivalent artifacts would make it treat every PR reviewed here as
never-reviewed and re-run the full pipeline on all of them once
re-enabled. So `local-review-sweep.sh` pushes each PR's full artifact set
(report `.md`, `.verified.md` if present, `.draft-review.json`/`.md`) to
`work:~/agent/code-review/` via `rsync` right after the drafter step
succeeds — before the human ever gets to `/post-reviews` — because `work`'s
`find_latest_artifact` already matches `.draft-review.json`, not just
`.posted.json`. The existing `/post-reviews` origin-sync-back rename
(`ssh work mv` to `.posted.json`/`.stale.json`) needed no changes: by the
time a draft is resolved here, the matching file already exists on `work`
for that rename to target.

**How to apply:**
- If asked whether the nightly sweep ran, check `logs/local-review-sweep.log`
  here, not `work`'s `logs/nightly-review-sweep.log` — that job is paused.
- If a PR's artifacts don't show up on `work` (`ssh work ls -t
  ~/agent/code-review/`), the push step may have failed non-fatally (network,
  `work` unreachable) — check `logs/local-review-sweep.log` for "push to
  work FAILED" and re-run the sweep, or manually `rsync` the PR's files.
- **Revert when this measure ends:** uncomment the line in `work`'s crontab
  (`ssh work crontab -e`, currently commented with a 2026-08-12 dated note),
  and remove or comment out the `local-review-sweep.sh` entry from this
  machine's crontab so the two don't run redundantly. This memory entry
  should be deleted once reverted.

**2026-08-13 incident:** first cron-triggered run on this machine failed
immediately — the script had `GH=/usr/bin/gh` (copied verbatim from `work`,
where `gh` really does live there), but on this machine `gh` is at
`$HOME/.local/bin/gh` (same install-location mismatch pattern as
[[cron-job]]'s hardcoded-path incidents, just for a binary instead of a repo
path). `fetch_requested_prs` failed with "No such file or directory",
returned nothing, and the summary table then mis-parsed that error text as
repo rows (all-zero counts) instead of reporting a failure — no PRs were
reviewed that night. Fixed by hardcoding the correct local path. If this
script is copied to yet another machine again, re-check `GH=`/`CLAUDE=` at
the top against `which gh`/`which claude` on that machine rather than
assuming they carry over.

**2026-08-17 bug (fixed):** `push_artifacts_to_work` was silently skipped
whenever a PR had a verified report. The draft-file existence check used
`"${review_file%.md}.draft-review.json"` — the *raw* reviewer report's path
with `.draft-review.json` swapped in — but the drafter actually names its
output off `drafter_input` (the *verified* report when one exists, e.g.
`....verified.draft-review.json`). The check looked for a file that was
never going to exist under that name, logged the misleading "poster ran but
no .draft-review.json found", and returned before ever calling
`push_artifacts_to_work`. Caught when `canonical-repo-automation#898`'s
2026-08-17 draft was resolved locally but never showed up on `work`. Fixed
by computing `draft_file` from `drafter_input` instead of `review_file`
(`scripts/local-review-sweep.sh`). If artifacts still don't show up on
`work` after this fix, check for "push to work FAILED" per the note above
instead — that's now the only expected failure path.
