#!/bin/bash
# Morning post-reviews launcher: pulls last night's drafts from the work
# machine, then starts an interactive claude session in tmux so the
# /post-reviews walkthrough is waiting when the user attaches.
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DRAFT_DIR="$REPO_ROOT"
CLAUDE=/home/yhaliaw/.local/bin/claude

mkdir -p "$DRAFT_DIR"

# Pull the draft pair from the nightly sweep on work. One-way, pull-only:
# posted/stale renames here never sync back (nightly's skip-logic keys off
# GitHub review state via gh, not local files).
echo "$(date '+%F %T') syncing drafts from work"
rsync -a "work:agent/code-review/*.draft-review.json" "$DRAFT_DIR/" 2>&1 \
  || echo "$(date '+%F %T') sync: no .draft-review.json files on work, or rsync failed (non-fatal)"
rsync -a "work:agent/code-review/*.draft-review.md" "$DRAFT_DIR/" 2>&1 \
  || echo "$(date '+%F %T') sync: no .draft-review.md files on work, or rsync failed (non-fatal)"

# Skip when there is nothing to post.
shopt -s nullglob
drafts=("$DRAFT_DIR"/*.draft-review.json)
if [ ${#drafts[@]} -eq 0 ]; then
  echo "$(date '+%F %T') no pending drafts, skipping"
  exit 0
fi

# Dated session name: never collides with an unfinished previous day's session.
name="post-reviews-$(date +%F)"
if tmux has-session -t "=$name" 2>/dev/null; then
  echo "$(date '+%F %T') session $name already exists, skipping"
  exit 0
fi

# claude runs as the session command: when it exits, the tmux session terminates.
tmux new-session -d -s "$name" -c "$REPO_ROOT" \
  "$CLAUDE" --model claude-sonnet-4-6 --effort medium --name "post-reviews $(date +%F)" "/post-reviews"
echo "$(date '+%F %T') launched tmux session $name (${#drafts[@]} pending draft(s))"
