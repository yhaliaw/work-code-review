---
name: cron-job
description: Location and behavior of the daily post-reviews cron job
metadata:
  type: project
---

The weekday morning "pre-launch /post-reviews walkthrough" cron job lives in
the user crontab (`crontab -l`), not CronCreate/CronList (those are
per-session and don't see system crontab entries).

Script: `scripts/morning-post-reviews.sh`
Log: `logs/morning-post-reviews.log`
Schedule: 7:58 AM Mon-Fri.

**Why:** On 2026-08-01 the crontab still pointed at the old
`~/agent/work/code-review/...` path after this repo was moved to its current
location, so the job silently no-op'd (no log written at all) on Thu/Fri that
week. Fixed by editing the crontab entry directly to point at this repo's
current path. On 2026-08-03 the repo moved again (`~/agent/work/code-review`
→ `~/work/code-review`) and the crontab entry was already correct that time,
but `scripts/morning-post-reviews.sh` itself had the old path hardcoded
(`DRAFT_DIR` and the tmux `-c` target), so drafts kept landing in the old
directory even though the cron job "ran" successfully. Fixed by deriving
`REPO_ROOT` from `${BASH_SOURCE[0]}` in the script instead of hardcoding an
absolute path, and moved the stray drafts that had accumulated at the old
path into the repo.

On 2026-08-10, discovered a third stale-path casualty from the same
`~/agent/work/code-review` → `~/work/code-review` move: the `post-reviews`
*skill* (`~/.claude/skills/post-reviews/SKILL.md`, outside this repo, not
git-tracked) still hardcoded `~/agent/work/code-review/` in 4 places (the
draft-scan glob, the pending-drafts check, and the explorer's repo-checkout
path). Since that directory no longer exists, `/post-reviews` always found
zero pending drafts — no error, just silently nothing to review — while 82
real unposted drafts sat at `~/work/code-review/`. Because drafts never got
posted to GitHub, the nightly review-request sweep on `work`
([[cron-job]] sibling — see `scripts/nightly-review-sweep.sh` on that host)
kept seeing "no review from yhaliaw" on the same ~16 PRs and re-ran the full
reviewer→verifier→drafter pipeline on them every weeknight, at roughly
$800/night in list-price tokens. Fixed by updating the 4 paths in SKILL.md to
`~/work/code-review/`.

**How to apply:** When asked whether this job ran, check `crontab -l` for the
current script/log path first (don't assume it matches any prior memory of
the path — the repo can move again), then read the log file at whatever path
is currently configured. If the repo moves again, also check
`scripts/morning-post-reviews.sh`, `agents/work-review-explorer.md`, **and**
`~/.claude/skills/post-reviews/SKILL.md` for any reintroduced hardcoded
absolute paths — the script now self-derives its root, but a future edit
could regress that, and the skill file has no such self-derivation at all.
If `/post-reviews` ever reports zero pending drafts, verify that claim by
`ls *.draft-review.json` in the repo root directly before trusting it —
the skill's scan path is a hardcoded string with no runtime check that the
directory exists.
