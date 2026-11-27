---
name: draft-pr-skip
description: post-reviews walkthrough must skip draft GitHub PRs, not just closed/merged ones
metadata:
  type: project
---

Draft GitHub PRs are never reviewed or posted. This includes a PR that was
marked draft after its review was drafted.

**Why:** user said on 2026-09-02: "PR in draft should not be reviewed or used in
post reviews session." A draft signals the author isn't ready for review.

**How to apply:**
- The nightly sweep screens drafts through `skip.draft_prs`
  ([[always-review-filter]]); the user-level `post-reviews` skill checks
  `isDraft` again at posting time. Keep both checks.
- For a draft PR, leave the draft files untouched, and revert any incidental
  edits (e.g. a head_sha refresh) made before the status was noticed.
