---
name: always-review-filter
description: always_review uses an explicit repo list, plus per-run limits and skip flags; never pattern-match the org listing
metadata:
  type: project
---

`review-filter.json`'s `always_review.repos` is an **explicit `owner/repo`
list**, and it must stay that way. `fetch_always_review_prs` in
`scripts/local-review-sweep.sh` pulls every open PR from each listed repo as
a second discovery source on top of [[review-discovery]]'s review-requested
search. Both lists are merged and deduped by `repo#pr`, then run through the
unchanged bot/self/up-to-date/incremental skip logic in `process_pr_row` —
listed repos get more PRs *into* that logic, not a bypass of it.

**Why not patterns:** until 2026-08-25 this matched
`repo_patterns: ["github-runner", "jenkins"]` against `gh repo list canonical
--limit 200`. The canonical org has far more than 200 repos and that listing
is ordered by push recency, so the pattern was matched against an arbitrary
slice that shifted nightly. Net effect was backwards: `jenkins-agent-operator`
(the most-reviewed repo in this project's history) and `jenkins-k8s-operator`
fell outside the window and were **never** covered, while never-reviewed repos
that merely contained the substring (`hwcert-jenkins-jobs`,
`tegra-jenkins-known-issue-analyzer`, `is-prod-ps6-github-runner`) were pulled
in. Raising `--limit` would not fix the substring over-matching, and no
`--limit` is reliably large enough.

**How to apply:**
- Add/remove repos by editing `always_review.repos`. Use full `owner/repo`.
  No script change needed.
- `review-filter.json` is parsed with `python3`, not `jq`. Keep it that way.
- `limits.max_reviews_per_run` (5) and `limits.min_changed_lines` (20) gate
  the pipeline: PRs under the line threshold are skipped outright, and once
  the cap is hit the remaining PRs are logged as deferred and picked up next
  sweep. `0` disables either limit. The summary table's `Small` and
  `Deferred` columns report both.
- `skip.draft_prs` (true) drops GitHub draft PRs in `process_pr_row`, read via
  `read_skip_flag` (missing key or missing file = false, i.e. don't skip).
  `isDraft` rides along in the existing `gh pr view` metadata call, so this
  costs no extra API request. Reported in the summary table's `Draft` column.
  Unlike the bot/self/small skips, this one does **not** `mark_thread_read`:
  a draft PR becomes reviewable later, so the review-request notification is
  left visible. Discovery is search-driven, not notification-driven, so the
  PR is picked up normally once marked ready.
- Discovery order is review-requested first, `always_review` second, so
  requested PRs consume the per-run cap before the always-review backlog
  does. If the always-review repos need to drain faster, reorder the
  concatenation in `main` rather than raising the cap.
- `work`'s `scripts/nightly-review-sweep.sh` is a plain (non-git) directory
  holding a mirrored copy, currently disabled — see [[local-sweep-temp]].
  The 2026-08-25 and 2026-09-01 changes were **not** mirrored there. Mirror
  `scripts/local-review-sweep.sh` and `review-filter.json` via `scp` before
  re-enabling it, or it will run the old buggy logic.
