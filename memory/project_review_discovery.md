---
name: review-discovery
description: Nightly sweep discovers PRs via review-requested search, not a fixed repo list
metadata:
  type: project
---

`scripts/nightly-review-sweep.sh` (on the `work` host) no longer iterates a
hardcoded `REPOS` array. Discovery is a single cross-repo query:
`gh search prs --review-requested=@me --state=open --limit 100`
(`fetch_requested_prs` in the script). Whatever repos that returns are what
gets reviewed that night — adding/removing repos from the old list is no
longer a thing; the pipeline follows GitHub's own reviewer-request state.

The per-PR skip/incremental/full decision from [[incremental-review]] is
otherwise unchanged and still applies on top of this — head-SHA comparison
against the newest local artifact, not GitHub review-submission state.

**Why:** The user wanted the sweep scoped to "PRs I'm requested to review,"
not to a curated set of repos. This also means a PR naturally stops
appearing in the nightly sweep the moment its review request is satisfied
(a review gets posted via `/post-reviews`) or withdrawn — no separate
bookkeeping needed for that half of it.

**How to apply:**
- If a PR that should be reviewed isn't showing up, check whether yhaliaw is
  actually a current requested reviewer on it (`gh pr view --json
  reviewRequests`) — that's now the only gate, not repo membership.
- PR numbers now collide across repos in this script (previously each
  `process_repo` call was scoped to one repo, so bare PR numbers as map keys
  were safe). The notification-thread lookup in `main()` is composite-keyed
  as `"<owner>/<repo>#<pr>"` for this reason — if you touch that code, don't
  regress it back to a bare-number key.
- **Not live-verified**: `gh` was unauthenticated on `work` at the time this
  was written (see the auth note below), so the exact JSON field names used
  in `fetch_requested_prs` (`repository.nameWithOwner`, `author.is_bot` /
  `author.type=="Bot"`) came from `gh search prs --help` and general `gh`
  schema knowledge, not a live test run. The jq filter defends against the
  author-bot-flag schema differing between `gh search prs` and `gh pr list`
  by checking both `.author.is_bot` and `.author.type`. First real run after
  `gh auth login` should be watched for a parse/empty-output failure in
  `fetch_requested_prs` specifically.
- `gh auth status` on `work` was broken 2026-08-10, but was confirmed
  working again (`✓ Logged in to github.com account yhaliaw`) as of
  2026-08-12. Note also: `work`'s nightly sweep itself is currently paused
  regardless — see [[local-sweep-temp]].
