---
name: incremental-review
description: How the nightly sweep decides whether to skip, incrementally update, or fully re-review a PR
metadata:
  type: project
---

The nightly sweep (`scripts/nightly-review-sweep.sh` on the `work` host,
cron-scheduled — see [[cron-job]]) decides per-PR by comparing the PR's
current `headRefOid` against the `head_sha` recorded in the most recent local
artifact for that PR (`find_latest_artifact`: newest of `*.draft-review.json`
/ `*.posted.json`, `*.stale.json` excluded):

- No artifact at all → full review (`code-reviewer.md` Phase 1–4 as originally
  written).
- Artifact's `head_sha` == current head → nothing changed since the last
  review, skip entirely.
- Artifact's `head_sha` != current head → **incremental review**: the sweep
  passes `prior_head_sha` + the prior report path into the reviewer prompt,
  and `code-reviewer.md`'s "Incremental Mode" section takes over — it scopes
  the 5 parallel review agents to `git diff <prior_head_sha>..HEAD` only,
  carries forward findings whose files the incremental diff didn't touch
  (verbatim, including their Verification/Verdict lines), and only spends
  fresh Haiku scoring + verifier effort on genuinely new/re-assessed findings.
  `review-verifier.md` skips any finding that already has a `**Verdict:**`
  line for the same reason.

**Why:** Before 2026-08-10 the skip decision was based on GitHub review
*submission* state (had yhaliaw ever posted a review, was a review currently
requested) rather than on whether the code had actually changed. Because
drafts sat unposted (see [[cron-job]]'s stale-path incident), the sweep
re-ran the full 5-agent reviewer → verifier → drafter pipeline on the same
~16 PRs every weeknight at ~$800/night in list-price tokens, even though
most of those nights had zero new commits. The user asked for it not to
re-review PRs unless new commits landed, and to only review (and update the
existing report for) the new commits when they do.

**How to apply:** The signal for "was this PR already reviewed" is now
**local artifact state**, not GitHub. This means:
- Posting to GitHub (`/post-reviews`) and staying "reviewed" from the
  pipeline's point of view are now decoupled — an unposted draft still
  prevents a needless full re-review, only a new commit does.
- If asked why a PR got a full review instead of an incremental one, check
  `find_latest_artifact` would have found nothing for it (first time seeing
  that PR) or its `head_sha` genuinely predates the diff — not GitHub review
  state.
- If asked why token usage still looks high some night, check the summary
  table's new columns (`UpToDate` / `New` / `Updated`) in
  `logs/nightly-review-sweep.log` — `Updated` entries are cheaper than `New`
  ones but not free, since new findings in the incremental diff still get
  full 5-agent + Haiku + verifier treatment.
- If the user says a PR doesn't need review and shouldn't resurface, rename
  its draft to `.posted.json`, not `.stale.json` — `find_latest_artifact`
  excludes `.stale.json`, so a stale-renamed draft looks like "never
  reviewed" and gets a full re-review next sweep. `.posted.json` (even
  though nothing was actually posted to GitHub) with the current `head_sha`
  reads as "already reviewed, unchanged" and is skipped, which is what
  "treat as done, don't re-trigger" actually requires. Push the same rename
  to `work` too (see [[local-sweep-temp]]'s sync-back note).
