# Split the scheduled code-review pipeline across two machines

## Context

Today the whole scheduled code-review pipeline runs on `desktop`, under
`~/agent`:

- **Nightly sweep** (`scripts/nightly-review-sweep.sh`, cron `6 3 * * 1-5`):
  scans GitHub notifications across seven repos, checks out each open review
  request into `review-repos/`, and runs three Copilot-CLI-invoked subagents
  (`work-code-reviewer` → `work-review-verifier` → `work-review-drafter`) to
  produce a report, a verified report, and a `*.draft-review.json` /
  `*.draft-review.md` pair, all written to `code-review/`. Learnings persist
  in `agent-memory/{work-code-reviewer,work-review-drafter}/`.
- **Morning walkthrough** (`scripts/morning-post-reviews.sh`, cron
  `58 7 * * 1-5`): if pending drafts exist, launches a detached tmux session
  running `claude … "/post-reviews"`, the global skill at
  `~/.claude/skills/post-reviews/SKILL.md`. It walks the user through each
  draft interactively, optionally dispatching a `work-review-explorer`
  subagent (against the same `review-repos/` checkout) to investigate a
  finding, then posts the finished review via `gh api … /reviews`.

This spec splits that single pipeline across two machines:

- **Nightly sweep → `work`** (`ssh work`), project root `~/agent/code-review`.
- **Morning walkthrough → this machine**, project root
  `~/agent/work/code-review`.

`desktop`'s copy is left in place, cron disabled, as a rollback fallback.

## Naming convention

`desktop`'s `~/agent` was dedicated entirely to this pipeline, so its
role-named agents were prefixed `work-` to mark them as Canonical-work
artifacts. That convention carries over differently on each new machine:

- **`work` machine**: `~/agent` is dedicated to this pipeline alone (nothing
  else lives there today), so the prefix is redundant — dropped.
- **This machine**: `~/agent` already hosts unrelated personal projects
  (`mhmc`, `network-debug`, `session-relay`), so the `work` grouping and the
  `work-` prefix both stay, to keep this pipeline's artifacts visibly
  distinct from the others.

## Topology

| Stage | Machine | Project root |
|---|---|---|
| Nightly sweep | `work` | `~/agent/code-review` (containing `scripts/`, `agents/`, `review-repos/`, `agent-memory/`, `review-filter.json`, and the report/draft output files, mirroring `desktop`'s current `~/agent` 1:1 minus the `work-` prefixes) |
| Morning walkthrough | this machine | `~/agent/work/code-review` (self-contained: `scripts/`, `agents/`, `memory/`, `review-repos/` (checkout cache), `review-filter.json`) |
| Old combined pipeline | `desktop` | `~/agent` (unchanged, cron disabled) |

File renames when moving to `work` (drop prefix):

| `desktop` (today) | `work` (new) |
|---|---|
| `agents/work-code-reviewer.md` | `agents/code-reviewer.md` |
| `agents/work-review-verifier.md` | `agents/review-verifier.md` |
| `agents/work-review-drafter.md` | `agents/review-drafter.md` |
| `agent-memory/work-code-reviewer/` | `agent-memory/code-reviewer/` |
| `agent-memory/work-review-drafter/` | `agent-memory/review-drafter/` |

`agents/work-review-explorer.md` and `agent-memory/work-review-explorer/`
move to this machine unchanged (prefix kept, per the convention above).

`scripts/nightly-review-sweep.sh` and `scripts/morning-post-reviews.sh` keep
their names (never prefixed) and move to `work` / this machine respectively.
All hardcoded absolute tool paths inside them (`copilot`, `gh`, `claude`) are
updated to each new machine's actual install paths.

## Data flow

1. **3:06 AM, `work`**: `nightly-review-sweep.sh` runs exactly as today,
   writing `*.md` / `*.verified.md` / `*.draft-review.json` /
   `*.draft-review.md` / `*.otel.jsonl` into `~/agent/code-review/`.
2. **7:58 AM, this machine**: `morning-post-reviews.sh` first pulls the
   draft pair — `rsync -a work:~/agent/code-review/*.draft-review.{json,md}
   ~/agent/work/code-review/` — over the outbound SSH trust this machine
   already has to `work` (verified working, key-based, no reverse trust
   needed). It then checks for pending drafts exactly as today, and launches
   the tmux + `claude` `/post-reviews` session if any exist.
3. Sync is **one-way, pull-only** for fetching new drafts, **drafts-only**.
   Raw reviewer/verifier reports and `*.otel.jsonl` traces stay on `work` —
   `post-reviews` never reads them.
4. **Revised 2026-07-24:** resolutions push back. When `post-reviews` renames
   a draft here to `*.posted.json` or `*.stale.json`, it also pushes that
   same rename to the identically-named file on `work` (a targeted
   `ssh work mv`, not a content sync — `work`'s copy is never read again once
   resolved). The original design assumed this was unnecessary because
   nightly's skip-logic keys off live GitHub review state via `gh`, not local
   draft files — true for *posted* drafts (GitHub now shows the review, so
   nightly naturally skips it next run), but false for *discarded* ones:
   discarding a draft here doesn't change anything on GitHub, so without the
   push-back `work`'s original `*.draft-review.json` never gets renamed,
   the next morning's pull re-fetches the exact same file under its original
   name, and the same draft resurfaces as pending indefinitely. Confirmed
   live on 2026-07-24: a discarded PR #808 draft kept reappearing until the
   push-back was added.

## Explorer redesign: on-demand checkout

`work-review-explorer.md` currently assumes a checkout already sitting at
`~/agent/review-repos/<repo>` on the PR branch — a byproduct of nightly and
the walkthrough having always run on the same host. Since that checkout now
lives on `work`, this machine's `post-reviews` flow gains a small "ensure
repo" step — the same clone-or-fetch-and-checkout logic as nightly's
`ensure_repo()`, run just before dispatching the explorer subagent — that
checks out the PR fresh via `gh` into this machine's own `review-repos/`
cache. Consequence: explorer inspects the PR's *current* head rather than
the exact SHA reviewed overnight. This is acceptable and consistent with the
head-SHA-drift handling `post-reviews` already performs elsewhere in the
walkthrough (step 2 of the skill).

## Prerequisites

`gh` is installed and authenticated as `yhaliaw` on all three machines
(verified directly: `desktop`, `work`, and this machine each show `✓ Logged
in to github.com account yhaliaw` with matching token scopes). `copilot` is
already present on `work` (standalone binary, no Node.js dependency). No
tooling installation is required.

## Cutover

- Comment out both crontab entries on `desktop`; leave all files/directories
  in place as a fallback until the split is proven out.
- Copy forward the accumulated learnings so the new pipeline doesn't start
  cold: `agent-memory/work-code-reviewer/` and `agent-memory/work-review-drafter/`
  → `work`; `agent-memory/work-review-explorer/` → this machine.
- Copy `review-filter.json` as-is to both new project roots — it's a small
  static config read by `code-reviewer`/`review-drafter` on `work` and by
  `work-review-explorer` here, not something that needs to sync at runtime.
- Historical report/draft/otel files on `desktop` are left behind as an
  archive, not migrated — the new pipeline starts with empty output
  directories on both new machines.

## Error handling / edge cases

- **Sync runs before nightly finishes**: not expected given the ~4h52m gap
  between 3:06 AM and 7:58 AM (matches today's desktop timing, same
  timezone on all three machines), but if nightly is ever still running,
  the rsync simply picks up whatever `*.draft-review.*` files exist at that
  moment; a later manual re-run of the morning script (or next day's cron)
  picks up anything that landed afterward. No locking needed — rsync of a
  glob of already-complete files is inherently safe to run against a
  partially-written directory.
- **`work` unreachable at sync time**: `rsync` fails non-zero;
  `morning-post-reviews.sh` logs the failure and exits without launching a
  tmux session (same "nothing to do" exit path as "no pending drafts"
  today).
- **Explorer's on-demand checkout fails** (network, deleted PR branch,
  etc.): surfaces as a normal subagent failure inside the interactive
  session; the user can still keep/remove/update the finding without
  exploring, per the existing walkthrough flow.

## Testing / validation plan

- Dry-run `nightly-review-sweep.sh` manually on `work` against one repo,
  confirm reports and a `*.draft-review.json` land in `~/agent/code-review/`.
- Dry-run the rsync pull manually from this machine, confirm the draft pair
  arrives in `~/agent/work/code-review/`.
- Run `morning-post-reviews.sh` manually here against that synced draft,
  confirm the tmux session launches and `/post-reviews` lists the pending
  PR.
- Exercise the "explore" path on one finding to confirm the on-demand
  checkout logic clones/checks out correctly and the subagent runs.
- Let both cron jobs fire on their real schedules for one full day before
  disabling `desktop`'s cron entries.
