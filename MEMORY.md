# Memory Index

- [Cron job](memory/project_cron_job.md) — daily post-reviews cron lives in user crontab; script/log paths and gotchas.
- [Incremental review](memory/project_incremental_review.md) — nightly sweep skips/updates/fully-reviews a PR based on local head-SHA tracking, not GitHub review state.
- [Review discovery](memory/project_review_discovery.md) — nightly sweep finds PRs via `review-requested:@me` search, not a fixed repo list.
- [Local sweep (temp)](memory/project_local_sweep_temp.md) — nightly sweep temporarily moved from work to this machine as of 2026-08-12; sync-back and revert steps.
- [Always-review filter](memory/project_always_review_filter.md) — always_review is an explicit repo list (never patterns), plus per-run/size limits and the draft-PR skip flag.
- [Draft PR skip (post-reviews)](memory/project_draft_pr_skip.md) — draft PRs are never reviewed or posted, including ones that became drafts after drafting.
