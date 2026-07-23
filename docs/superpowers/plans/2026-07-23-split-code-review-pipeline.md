# Split Code-Review Pipeline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Split the single combined code-review pipeline currently running on `desktop` into a nightly sweep on `work` (`~/agent/code-review`) and a morning interactive walkthrough on this machine (`~/agent/work/code-review`), bridged by a one-way, drafts-only `rsync` pull.

**Architecture:** Each machine gets a self-contained project directory mirroring `desktop`'s current `~/agent` layout (`scripts/`, `agents/`, `agent-memory/`, `review-repos/`, `review-filter.json`), with `work-`-prefixed agent names dropped on `work` and kept here. The morning script pulls the draft pair from `work` over the existing outbound SSH trust before launching the interactive session; the `work-review-explorer` subagent switches from relying on nightly's leftover checkout to checking out the PR fresh via `gh` at explore-time.

**Tech Stack:** bash, `gh`, `copilot` CLI (on `work`), `claude` CLI (here), `rsync`, `tmux`, cron.

## Global Constraints

- `work` project root: `~/agent/code-review` (also doubles as `CODE_REVIEW_DIR` — output files land directly there, same as today).
- This machine's project root: `~/agent/work/code-review`.
- Naming: drop the `work-` prefix on `work` (`code-reviewer`, `review-verifier`, `review-drafter`); keep it here (`work-review-explorer`).
- Sync is one-way, pull-only, drafts-only (`*.draft-review.json` / `*.draft-review.md`); nothing syncs back to `work`.
- `work` machine SSH user is `andrew.liaw@canonical.com` (home `/home/andrew.liaw@canonical.com`); this machine and `desktop` are both `yhaliaw`.
- `gh` is already installed and authenticated as `yhaliaw` on all three machines — no tooling install needed.
- `desktop`'s existing pipeline stays in place (files untouched) until Task 9; only its crontab is disabled at the end.
- Reference spec: `docs/superpowers/specs/2026-07-23-split-code-review-pipeline-design.md`.

---

### Task 1: `work` — project skeleton, agent prompts, memory, config

**Files (on `work`, under `~/agent/code-review/`):**
- Create: `scripts/`, `agents/`, `agent-memory/`, `review-repos/`, `logs/` (directories)
- Create: `agents/code-reviewer.md`, `agents/review-verifier.md`, `agents/review-drafter.md` (renamed + path-edited copies of `desktop`'s `~/agent/agents/work-*.md`)
- Create: `agent-memory/code-reviewer/*` (copied from `desktop`'s `~/agent/agent-memory/work-code-reviewer/`)
- Create: `agent-memory/review-drafter/` (empty — `desktop`'s `work-review-drafter` memory is currently empty too)
- Create: `review-filter.json` (copied verbatim from `desktop`)

**Interfaces:**
- Produces: `~/agent/code-review/agents/{code-reviewer,review-verifier,review-drafter}.md`, `~/agent/code-review/agent-memory/{code-reviewer,review-drafter}/`, `~/agent/code-review/review-filter.json` — all consumed by Task 2's script.

- [ ] **Step 1: Create the directory skeleton on `work`**

```bash
ssh work 'mkdir -p ~/agent/code-review/scripts ~/agent/code-review/agents ~/agent/code-review/agent-memory ~/agent/code-review/review-repos ~/agent/code-review/logs'
```

- [ ] **Step 2: Copy `review-filter.json` verbatim**

```bash
ssh desktop 'cat ~/agent/review-filter.json' | ssh work 'cat > ~/agent/code-review/review-filter.json'
ssh work 'cat ~/agent/code-review/review-filter.json'
```

Expected output (must match exactly):

```json
{
  "verdict": {
    "false_positive_if": {
      "correctness_below": 40,
      "relevance_below": 30
    },
    "real_requires": {
      "correctness_min": 70,
      "relevance_min": 60,
      "impact_min": 40
    }
  }
}
```

- [ ] **Step 3: Copy and rename `agents/code-reviewer.md`**

The only content changes needed are the `work-code-reviewer` → `code-reviewer` name (appears in the frontmatter `name:` field and in the description's example text) and the absolute memory-system path, which drops the prefix (via the same substitution) and needs its host/project-root prefix corrected from `/home/yhaliaw/agent/agent-memory/` to `/home/andrew.liaw@canonical.com/agent/code-review/agent-memory/`. The `~/agent/code-review` and `~/agent/review-filter.json` references need `review-filter.json`'s new nested location.

```bash
ssh desktop 'cat ~/agent/agents/work-code-reviewer.md' \
  | sed -e 's/work-code-reviewer/code-reviewer/g' \
        -e 's#/home/yhaliaw/agent/agent-memory/#/home/andrew.liaw@canonical.com/agent/code-review/agent-memory/#' \
        -e 's#~/agent/review-filter\.json#~/agent/code-review/review-filter.json#g' \
  | ssh work 'cat > ~/agent/code-review/agents/code-reviewer.md'
```

- [ ] **Step 4: Verify Step 3's substitutions landed correctly**

```bash
ssh work 'grep -n "name: code-reviewer\|agent-memory/code-reviewer\|review-filter" ~/agent/code-review/agents/code-reviewer.md'
```

Expected: three matches — the `name:` line, the memory-path line now reading `/home/andrew.liaw@canonical.com/agent/code-review/agent-memory/code-reviewer/`, and the two `~/agent/code-review/review-filter.json` lines. Confirm no leftover `work-code-reviewer` or `/home/yhaliaw` string remains:

```bash
ssh work 'grep -n "work-code-reviewer\|/home/yhaliaw" ~/agent/code-review/agents/code-reviewer.md'
```

Expected: no output (no matches).

- [ ] **Step 5: Copy and rename `agents/review-verifier.md`**

Only the three agent-name cross-references change (`work-code-reviewer`, `work-review-verifier`, `work-review-drafter` all appear in its description text); no path lines need editing.

```bash
ssh desktop 'cat ~/agent/agents/work-review-verifier.md' \
  | sed -e 's/work-code-reviewer/code-reviewer/g' \
        -e 's/work-review-verifier/review-verifier/g' \
        -e 's/work-review-drafter/review-drafter/g' \
  | ssh work 'cat > ~/agent/code-review/agents/review-verifier.md'
ssh work 'grep -n "^name:" ~/agent/code-review/agents/review-verifier.md'
```

Expected: `name: review-verifier`.

- [ ] **Step 6: Copy and rename `agents/review-drafter.md`**

Same name substitutions as reviewer, plus the memory path prefix fix and the `review-repos` / `review-filter.json` nested-path fixes.

```bash
ssh desktop 'cat ~/agent/agents/work-review-drafter.md' \
  | sed -e 's/work-code-reviewer/code-reviewer/g' \
        -e 's/work-review-drafter/review-drafter/g' \
        -e 's#/home/yhaliaw/agent/agent-memory/#/home/andrew.liaw@canonical.com/agent/code-review/agent-memory/#' \
        -e 's#~/agent/review-repos/#~/agent/code-review/review-repos/#g' \
        -e 's#~/agent/review-filter\.json#~/agent/code-review/review-filter.json#g' \
  | ssh work 'cat > ~/agent/code-review/agents/review-drafter.md'
```

- [ ] **Step 7: Verify Step 6's substitutions**

```bash
ssh work 'grep -n "work-code-reviewer\|work-review-drafter\|/home/yhaliaw" ~/agent/code-review/agents/review-drafter.md'
```

Expected: no output.

```bash
ssh work 'grep -n "name: review-drafter\|agent-memory/review-drafter\|review-repos/<repo-name>\|review-filter.json" ~/agent/code-review/agents/review-drafter.md'
```

Expected: matches for `name: review-drafter`, `/home/andrew.liaw@canonical.com/agent/code-review/agent-memory/review-drafter/`, `~/agent/code-review/review-repos/<repo-name>`, and `~/agent/code-review/review-filter.json` (twice).

- [ ] **Step 8: Copy `code-reviewer`'s accumulated memory, create empty `review-drafter` memory dir**

```bash
ssh desktop 'tar -czf - -C ~/agent/agent-memory work-code-reviewer' \
  | ssh work 'mkdir -p ~/agent/code-review/agent-memory && tar -xzf - -C ~/agent/code-review/agent-memory && mv ~/agent/code-review/agent-memory/work-code-reviewer ~/agent/code-review/agent-memory/code-reviewer'
ssh work 'mkdir -p ~/agent/code-review/agent-memory/review-drafter'
ssh work 'ls ~/agent/code-review/agent-memory/code-reviewer/'
```

Expected: `MEMORY.md` plus the six `project_*.md` files from `desktop`'s `agent-memory/work-code-reviewer/`.

- [ ] **Step 9: No commit — `work`'s `~/agent` is not a git repository** (matches `desktop`'s convention: this directory holds machine-generated output and cloned repos, not source-controlled).

---

### Task 2: `work` — migrate `nightly-review-sweep.sh`

**Files (on `work`):**
- Create: `~/agent/code-review/scripts/nightly-review-sweep.sh` (adapted copy of `desktop`'s `~/agent/scripts/nightly-review-sweep.sh`)

**Interfaces:**
- Consumes: `~/agent/code-review/agents/{code-reviewer,review-verifier,review-drafter}.md`, `~/agent/code-review/agent-memory/{code-reviewer,review-drafter}/` from Task 1.
- Produces: `~/agent/code-review/*.md`, `*.verified.md`, `*.draft-review.json`, `*.draft-review.md`, `*.otel.jsonl` at runtime — consumed by Task 6's sync step.

- [ ] **Step 1: Copy the script over and apply path/name substitutions**

Six changes: `HOME_DIR` becomes `work`'s home; `AGENT_DIR` gains the `/code-review` suffix (since the project root there doubles as `CODE_REVIEW_DIR`); `CODE_REVIEW_DIR` becomes `${AGENT_DIR}` itself instead of a further subdirectory; `COPILOT` points at `work`'s standalone binary; the now-unneeded `nvm` `PATH` export line is dropped (not needed — `copilot` is a standalone binary here, `gh` is already on `PATH` at `/usr/bin/gh` same as `desktop`); and the three `work-`-prefixed agent references drop their prefix (covers both the `extract_agent_body` calls and the `mkdir -p "$MEMORY_DIR/..."` lines).

```bash
ssh desktop 'cat ~/agent/scripts/nightly-review-sweep.sh' \
  | sed -e 's#^HOME_DIR=/home/yhaliaw$#HOME_DIR=/home/andrew.liaw@canonical.com#' \
        -e 's#^AGENT_DIR=${HOME_DIR}/agent$#AGENT_DIR=${HOME_DIR}/agent/code-review#' \
        -e 's#^CODE_REVIEW_DIR=${AGENT_DIR}/code-review$#CODE_REVIEW_DIR=${AGENT_DIR}#' \
        -e 's#^COPILOT=.*#COPILOT=/home/andrew.liaw@canonical.com/.local/bin/copilot#' \
        -e '\#^export PATH="/home/yhaliaw/.nvm#d' \
        -e 's/work-code-reviewer/code-reviewer/g' \
        -e 's/work-review-verifier/review-verifier/g' \
        -e 's/work-review-drafter/review-drafter/g' \
  | ssh work 'cat > ~/agent/code-review/scripts/nightly-review-sweep.sh'
ssh work 'chmod +x ~/agent/code-review/scripts/nightly-review-sweep.sh'
```

- [ ] **Step 2: Verify the variable block resolved correctly**

The `export PATH=...` line (originally line 5) is now deleted, so the variable block shifts up to lines 4–12:

```bash
ssh work "sed -n '4,12p' ~/agent/code-review/scripts/nightly-review-sweep.sh"
```

Expected output:

```bash
COPILOT=/home/andrew.liaw@canonical.com/.local/bin/copilot
GH=/usr/bin/gh
HOME_DIR=/home/andrew.liaw@canonical.com
AGENT_DIR=${HOME_DIR}/agent/code-review
AGENTS_DIR=${AGENT_DIR}/agents
CODE_REVIEW_DIR=${AGENT_DIR}
REVIEW_REPOS_DIR=${AGENT_DIR}/review-repos
SCRIPTS_DIR=${AGENT_DIR}/scripts
MEMORY_DIR=${AGENT_DIR}/agent-memory
```

- [ ] **Step 3: Verify no `work-`-prefixed or stale-host references remain**

```bash
ssh work 'grep -n "work-code-reviewer\|work-review-verifier\|work-review-drafter\|/home/yhaliaw\|nvm" ~/agent/code-review/scripts/nightly-review-sweep.sh'
```

Expected: no output.

- [ ] **Step 4: Syntax-check the script**

```bash
ssh work 'bash -n ~/agent/code-review/scripts/nightly-review-sweep.sh && echo OK'
```

Expected: `OK`.

---

### Task 3: `work` — cron entry

**Files (on `work`):**
- Create: crontab entry (via `crontab -`, no file in the repo)

**Interfaces:**
- Consumes: `~/agent/code-review/scripts/nightly-review-sweep.sh` from Task 2, `~/agent/code-review/logs/` from Task 1.

- [ ] **Step 1: Install the crontab** (currently empty on `work` — confirmed via `crontab -l`)

```bash
ssh work 'crontab -' <<'EOF'
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Weekday GitHub review-request sweep -> Copilot CLI pipeline (3:06 AM local, Mon-Fri)
6 3 * * 1-5 /home/andrew.liaw@canonical.com/agent/code-review/scripts/nightly-review-sweep.sh >> /home/andrew.liaw@canonical.com/agent/code-review/logs/nightly-review-sweep.log 2>&1
EOF
```

- [ ] **Step 2: Verify**

```bash
ssh work 'crontab -l'
```

Expected: the exact three-line body above (plus the blank line).

---

### Task 4: this machine — project skeleton, explorer agent, memory, config

**Files (here, under `~/agent/work/code-review/`):**
- Create: `scripts/`, `agents/`, `agent-memory/work-review-explorer/`, `review-repos/`, `logs/` (directories)
- Create: `agents/work-review-explorer.md` (path-edited copy of `desktop`'s `~/agent/agents/work-review-explorer.md`; name unchanged)
- Create: `review-filter.json` (copied verbatim)
- Create: `.gitignore`

**Interfaces:**
- Produces: `~/agent/work/code-review/agents/work-review-explorer.md`, `~/agent/work/code-review/review-filter.json` — consumed by Task 5 (symlink target) and by the explorer subagent at runtime.

- [ ] **Step 1: Create the directory skeleton**

```bash
mkdir -p ~/agent/work/code-review/scripts ~/agent/work/code-review/agents \
  ~/agent/work/code-review/agent-memory/work-review-explorer \
  ~/agent/work/code-review/review-repos ~/agent/work/code-review/logs
```

- [ ] **Step 2: Copy `review-filter.json` verbatim**

```bash
ssh desktop 'cat ~/agent/review-filter.json' > ~/agent/work/code-review/review-filter.json
cat ~/agent/work/code-review/review-filter.json
```

Expected: identical JSON shown in Task 1 Step 2.

- [ ] **Step 3: Copy `work-review-explorer.md` with its two path substitutions**

Its repo-checkout path and `review-filter.json` reference both move under this machine's nested project root (`~/agent/work/code-review/...` instead of `~/agent/...`); its own agent name is unchanged (kept prefixed here).

```bash
ssh desktop 'cat ~/agent/agents/work-review-explorer.md' \
  | sed -e 's#~/agent/review-repos/#~/agent/work/code-review/review-repos/#g' \
        -e 's#~/agent/review-filter\.json#~/agent/work/code-review/review-filter.json#g' \
  > ~/agent/work/code-review/agents/work-review-explorer.md
```

- [ ] **Step 4: Verify the substitutions**

```bash
grep -n "review-repos/<repo-name>\|review-filter.json\|^name:" ~/agent/work/code-review/agents/work-review-explorer.md
```

Expected: `name: work-review-explorer`, `~/agent/work/code-review/review-repos/<repo-name>`, and two `~/agent/work/code-review/review-filter.json` lines.

```bash
grep -n "^~/agent/review\|(\`~/agent/review" ~/agent/work/code-review/agents/work-review-explorer.md
```

Expected: no output (no un-migrated `~/agent/review-*` paths left).

- [ ] **Step 5: Add `.gitignore` for runtime-generated content**

```bash
cat > ~/agent/work/code-review/.gitignore <<'EOF'
/review-repos/
/logs/
*.draft-review.json
*.draft-review.md
*.posted.json
*.stale.json
EOF
```

- [ ] **Step 6: Commit**

```bash
cd ~/agent/work/code-review
git add .gitignore agents/work-review-explorer.md review-filter.json
git commit -m "$(cat <<'EOF'
Add project skeleton, explorer agent, and review-filter config

Part of the code-review pipeline split: this machine's morning-walkthrough
half gets its own self-contained project directory, mirroring desktop's
current layout with the work- prefix kept per this machine's naming
convention.

Co-Authored-By: Claude Sonnet 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: this machine — global `post-reviews` skill + subagent symlink

**Files (here):**
- Create: `~/.claude/skills/post-reviews/SKILL.md` (path-edited copy of `desktop`'s, plus the on-demand-checkout addition to the explore flow)
- Create: `~/.claude/agents` → symlink to `~/agent/work/code-review/agents` (mirrors `desktop`'s exact pattern, verified via `readlink`)

**Interfaces:**
- Consumes: `~/agent/work/code-review/agents/work-review-explorer.md` from Task 4 (resolved as the `work-review-explorer` subagent through the symlink).
- Produces: the global `/post-reviews` slash-skill invoked by Task 6's `morning-post-reviews.sh`.

- [ ] **Step 1: Symlink the global agents directory**

```bash
mkdir -p ~/.claude
ln -s ~/agent/work/code-review/agents ~/.claude/agents
readlink ~/.claude/agents
```

Expected: `/home/yhaliaw/agent/work/code-review/agents`.

- [ ] **Step 2: Write the updated `SKILL.md`**

Four path references move from `~/agent/code-review/` to `~/agent/work/code-review/` (lines 8, 14, 22, 54 of the original). Line 54's explore-flow bullet also gains the on-demand checkout logic that Task 4's `work-review-explorer.md` now expects, replacing the old assumption that nightly already checked the repo out.

```bash
mkdir -p ~/.claude/skills/post-reviews
cat > ~/.claude/skills/post-reviews/SKILL.md <<'SKILLEOF'
---
name: post-reviews
description: Use when the user wants to go over and post pending code review drafts to GitHub — e.g. "post reviews", "review the drafts", "post the pending code review drafts", "go over last night's reviews". Interactively walks through draft reviews produced by the work-review-drafter agent (PR by PR, issue by issue), lets the user keep/remove/update/defer each comment or explore it with a read-only agent, and posts each finished review to its GitHub PR (deferred comments and their PR's posting are resolved at the end of the session).
---

# Post Reviews — interactive draft review walkthrough & posting

Walk the user through pending draft reviews in `~/agent/work/code-review/`, one PR at a time and one issue at a time, applying their edits, then post each approved review to GitHub. This skill runs in the main session because it is a conversation — never delegate the walkthrough to a subagent.

**Never post anything the user hasn't seen in this session.** The user must see every comment body and the final summary before the API call.

## Draft files

- Pending drafts: `~/agent/work/code-review/*.draft-review.json` (payload + metadata) with a matching `*.draft-review.md` (readable preview).
- Posted drafts are renamed `*.posted.json`; discarded stale drafts `*.stale.json`. Only `*.draft-review.json` files count as pending.
- JSON fields: `repo`, `pr_number`, `pr_url`, `head_sha` (at draft time), `event` (`APPROVE`/`COMMENT`), `body` (summary incl. AI-disclosure footnote), `comments[]` (`path`, `line`, optional `start_line`, `side`, `body`, `severity`, `scores`). Both `severity` and `scores` (`correctness`/`relevance`/`impact`) are metadata stripped before posting.

## Flow

### 1. List pending drafts

Scan `~/agent/work/code-review/*.draft-review.json`. If none: say so and stop.

Otherwise show a table — repo, PR number, PR title (`gh pr view <n> --repo <repo> --json title`), proposed event, inline comment count, draft age — and ask the user (AskUserQuestion) which PR to go over first. Quitting at any point leaves remaining drafts pending; that's fine.

**Track the session with the todo list** (TaskCreate/TaskUpdate): after showing the table, create one todo per pending PR — "Review & post PR #N — <repo>". Mark it in_progress when its walkthrough starts, and completed when the PR is posted, discarded as stale, or explicitly left pending. Deferrals add their own todos (see step 3).

### 2. Pre-flight the chosen PR

1. `gh pr view <n> --repo <repo> --json state,headRefOid`
2. **Closed or merged?** Tell the user, offer to discard the draft (rename to `*.stale.json`). Never post to a non-open PR.
3. **Head SHA drift?** If `headRefOid` differs from the draft's `head_sha`, warn the user that the PR moved since drafting. Fetch the current diff (`gh pr diff <n> --repo <repo>`) and check each comment's `path` + line range still exists on the stated `side`. Carry a per-comment drift warning into the walkthrough. A comment whose anchor no longer exists is **never posted as-is** — during the walkthrough it must be re-anchored, folded into the summary body, or dropped.

### 3. Issue-by-issue walkthrough

When introducing this PR's walkthrough, show a header line with the PR title, event, and URL on consecutive lines:

```
**PR #<n> — <title>** · <EVENT>
<pr_url>
```

For each comment in the draft, one at a time, show:
- The anchor (`path:start_line–line`, side) and any drift warning
- Scores: `Correctness N · Relevance N · Impact N` (from `comments[].scores`)
- The full comment body, including any ```suggestion block

Then ask: **keep** / **remove** / **update** / **explore** / **defer**. For *update*, take the user's direction (reword, change the suggested code, re-anchor to different lines) and show the revised comment for confirmation. Keep suggestion blocks valid: a suggestion must remain a complete replacement of the anchored line range; if a re-anchor breaks that, convert it to a plain code block.

**Defer** — park this comment for the end of the session: create a todo "Resolve deferred: <path:line> — PR #N" and continue with the PR's remaining comments. Deferral is session-only state — never written into the draft files.

**Explore** — investigate the finding together with a read-only agent before deciding:

1. **First entry for a finding:** ensure the repo is checked out locally before launching the explorer — if `~/agent/work/code-review/review-repos/<repo-name>` doesn't exist, `gh repo clone <owner>/<repo> ~/agent/work/code-review/review-repos/<repo-name>`; otherwise `git -C ~/agent/work/code-review/review-repos/<repo-name> fetch origin`. Either way, run `gh pr checkout <pr-number> -f` inside that directory so it sits on the PR's current head (which may differ from the draft's `head_sha` — that's fine, it's the same drift already surfaced in step 2's pre-flight). Then launch a `work-review-explorer` subagent (synchronous, `run_in_background: false`) with the finding's claim and full comment body, the anchor (path, line range, side), the repo checkout path (`~/agent/work/code-review/review-repos/<repo-name>`), the repo + PR number, and the user's initial question if they gave one (otherwise: assess whether the described problem holds up). Relay its answer to the user.
2. **Q&A loop:** ask the user for their next question (or done). Forward each question to the *same* agent via `SendMessage` — it keeps everything it has already read — and relay each reply. Repeat until the user is done exploring.
3. **Exit:** re-ask the comment's decision (**keep / remove / update / explore / defer** — or *leave PR pending* instead of *defer* during the deferred round); exploration insights typically feed an *update*. Picking *explore* again for a finding continues its existing agent when still available.

The explorer is read-only and never edits the draft — its answers only inform the user's decision.

### 4. Finalize and post

**Gate:** only when the PR has no deferred comments. If any comment was deferred, skip this step entirely — recompute nothing, post nothing — tell the user the PR is parked for the deferred round, and return to the PR list (step 1's remaining drafts).

1. Apply all edits to the JSON payload and regenerate the `.md` preview to match (the two files must never disagree).
2. **Recompute the event** from the remaining comments' `severity`: `APPROVE` if all are `minor`/`suggestion` (or none remain), `COMMENT` if any `major`/`critical` remains. Never `REQUEST_CHANGES`. If this differs from the draft's event, tell the user (e.g. "removing the major finding flips this to APPROVE") and confirm before proceeding.
3. **Compute the fixed summary string** from the final event and remaining comments:
   - APPROVE + no remaining comments → `Approved`
   - APPROVE + remaining comments (all minor/suggestion) → `Approved with minor changes needed`
   - COMMENT + remaining comments that are all minor/suggestion → `Minor changes needed`
   - COMMENT + any remaining major/critical comment → `Major changes needed`

   Replace the `body` field in the JSON payload (and in the `.draft-review.json` on disk) with:
   ```
   <fixed string>

   ---
   🤝 Human review with AI assistance.
   ```
4. Show the PR URL, event, comment count, and fixed summary body:

   ```
   **PR:** <pr_url>
   **Event:** <EVENT> · **<N> inline comments**
   ```

   Then show the fixed summary body.
5. Submit as **one** API call:
   ```
   gh api repos/<owner>/<repo>/pulls/<n>/reviews \
     --method POST \
     --input payload.json
   ```
   where `payload.json` contains only `body`, `event`, and `comments[]` with `severity` stripped (build it in the scratchpad, e.g. with `jq 'del(.repo,.pr_number,.pr_url,.head_sha) | .comments |= map(del(.severity,.scores))'`).
6. **Success:** rename the draft to `<basename>.posted.json` (leave the `.md` beside it), report the review URL from the response.
7. **API failure:** leave the draft files untouched, show the error, move on. The user can retry next run.

### 5. Deferred round (end of session)

After the last PR's walkthrough — before any wrap-up — revisit each PR that has deferred comments, one PR at a time. This round is mandatory: never end the session silently while deferred todos are open.

For each deferred comment, show it again (as in step 3) and ask: **keep** / **remove** / **update** / **explore** / **leave PR pending**.

- All of the PR's deferrals resolved (keep/remove/update) → run step 4's finalize-and-post normally.
- **Leave PR pending** → abandon posting for this PR: the draft files stay untouched, and this session's decisions on the PR (including its other comments) are discarded — say so explicitly. The next session walks it from scratch. Mark the PR's todo completed as "left pending".
- Complete each "Resolve deferred" todo as it's resolved, whatever the outcome.

### 6. Loop and wrap up

Return to the pending-drafts list (minus posted/discarded ones) and repeat until the user stops or no drafts remain; then run the deferred round (step 5) if anything was deferred. Finish with a one-line-per-PR summary: posted (with URL) / discarded / left pending, plus a "deferred → resolved / left pending" note for each PR that went through the deferred round.

## Rules

- Posting is per-PR, at the end of that PR's walkthrough (or its deferred-round resolution) — never batch-post multiple PRs without individual walkthroughs.
- A PR with any unresolved deferred comment is never posted. Defer never edits the draft files.
- Do not invent new findings or add comments the draft didn't contain; the user can, but you don't volunteer them.
- If the user asks to skip the walkthrough and "just post it", still show the full preview `.md` content and get one explicit confirmation before posting.
SKILLEOF
```

- [ ] **Step 3: Verify path migration and explorer checkout addition**

```bash
grep -n "agent/code-review\b" ~/.claude/skills/post-reviews/SKILL.md
```

Expected: no output (no un-migrated bare `~/agent/code-review` references — everything should read `~/agent/work/code-review`).

```bash
grep -n "gh repo clone\|gh pr checkout" ~/.claude/skills/post-reviews/SKILL.md
```

Expected: one line each, inside the explore-flow bullet.

- [ ] **Step 4: Diff against the original to confirm only the intended lines changed**

```bash
diff <(ssh desktop 'cat ~/.claude/skills/post-reviews/SKILL.md') ~/.claude/skills/post-reviews/SKILL.md
```

Expected: exactly the four path-line changes plus the explore-bullet's new checkout sentence — no unrelated diffs (e.g. the Rules section, the Finalize-and-post section, and every other paragraph should show zero diff).

---

### Task 6: this machine — migrate `morning-post-reviews.sh` with the sync step

**Files (here):**
- Create: `~/agent/work/code-review/scripts/morning-post-reviews.sh`

**Interfaces:**
- Consumes: `work:agent/code-review/*.draft-review.{json,md}` (Task 2's output, pulled via `rsync` over the existing outbound SSH trust to `work`); `~/.claude/skills/post-reviews/SKILL.md` from Task 5.
- Produces: `~/agent/work/code-review/*.draft-review.{json,md}` (local synced copies) and the `post-reviews-<date>` tmux session.

- [ ] **Step 1: Write the script**

```bash
cat > ~/agent/work/code-review/scripts/morning-post-reviews.sh <<'EOF'
#!/bin/bash
# Morning post-reviews launcher: pulls last night's drafts from the work
# machine, then starts an interactive claude session in tmux so the
# /post-reviews walkthrough is waiting when the user attaches.
set -u

DRAFT_DIR=/home/yhaliaw/agent/work/code-review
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
tmux new-session -d -s "$name" -c /home/yhaliaw/agent/work/code-review \
  "$CLAUDE" --model claude-sonnet-4-6 --effort medium --name "post-reviews $(date +%F)" "/post-reviews"
echo "$(date '+%F %T') launched tmux session $name (${#drafts[@]} pending draft(s))"
EOF
chmod +x ~/agent/work/code-review/scripts/morning-post-reviews.sh
```

- [ ] **Step 2: Syntax-check the script**

```bash
bash -n ~/agent/work/code-review/scripts/morning-post-reviews.sh && echo OK
```

Expected: `OK`.

- [ ] **Step 3: Dry-run the sync block in isolation** (safe — `work`'s `code-review` dir may be empty of drafts at this point, which is fine, the script must handle that non-fatally)

```bash
cd ~/agent/work/code-review
rsync -a "work:agent/code-review/*.draft-review.json" "./" 2>&1
rsync -a "work:agent/code-review/*.draft-review.md" "./" 2>&1
echo "exit: $?"
```

Expected: either files copied, or an rsync "no such file" message — either way the command completes (non-zero exit is fine here; the real script tolerates it via `||`).

- [ ] **Step 4: Commit**

```bash
cd ~/agent/work/code-review
git add scripts/morning-post-reviews.sh
git commit -m "$(cat <<'EOF'
Add morning-post-reviews.sh with drafts sync from work

Pulls the draft-review pair from work's nightly sweep output before
launching the interactive /post-reviews walkthrough here, one-way and
drafts-only per the pipeline-split design.

Co-Authored-By: Claude Sonnet 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 7: this machine — cron entry

**Files (here):**
- Create: crontab entry (via `crontab -`, no file in the repo)

**Interfaces:**
- Consumes: `~/agent/work/code-review/scripts/morning-post-reviews.sh` from Task 6, `~/agent/work/code-review/logs/` from Task 4.

- [ ] **Step 1: Install the crontab** (currently empty here — confirmed via `crontab -l`)

```bash
crontab - <<'EOF'
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Weekday morning: pre-launch /post-reviews walkthrough in tmux (7:58 AM, Mon-Fri)
58 7 * * 1-5 /home/yhaliaw/agent/work/code-review/scripts/morning-post-reviews.sh >> /home/yhaliaw/agent/work/code-review/logs/morning-post-reviews.log 2>&1
EOF
```

- [ ] **Step 2: Verify**

```bash
crontab -l
```

Expected: the exact three-line body above (plus the blank line).

---

### Task 8: end-to-end validation

This task exercises the real pipeline — it will hit live GitHub notifications (marking real threads read) and consume real `copilot`/`claude` usage. Run it with the user's awareness; it's the same kind of traffic the existing `desktop` cron already produces daily, just from a new location.

**Files:** none (validation only).

- [ ] **Step 1: Trigger the nightly sweep manually on `work`**

```bash
ssh work '~/agent/code-review/scripts/nightly-review-sweep.sh 2>&1 | tail -60'
```

Confirm: the log shows `=== Nightly review sweep started ===` through `=== Sweep complete ===`, and at least the summary table prints. If any repo has an open, unreviewed PR, confirm a `*.draft-review.json`/`*.draft-review.md` pair lands under `~/agent/code-review/` on `work`:

```bash
ssh work 'ls ~/agent/code-review/*.draft-review.json 2>&1'
```

(If there happen to be no open review requests right now, that's a valid outcome too — re-run this step once a real PR is pending before calling the task done.)

- [ ] **Step 2: Trigger the morning script manually here**

```bash
~/agent/work/code-review/scripts/morning-post-reviews.sh
```

Confirm the log lines show the sync running, then either "no pending drafts, skipping" (if Step 1 found nothing) or a "launched tmux session post-reviews-<date>" line.

- [ ] **Step 3: If a session launched, confirm the drafts arrived and the skill sees them**

```bash
ls ~/agent/work/code-review/*.draft-review.json
tmux attach -t "post-reviews-$(date +%F)"
```

Inside the session, confirm `/post-reviews` lists the same PR(s) found in Step 1. Pick one, walk one comment to the **explore** option, and confirm: the on-demand `gh repo clone`/`gh pr checkout` runs into `~/agent/work/code-review/review-repos/<repo>/`, and the `work-review-explorer` subagent launches and responds. Detach (`Ctrl-b d`) without posting anything — this is a dry run.

```bash
tmux kill-session -t "post-reviews-$(date +%F)"
```

- [ ] **Step 4: Let the real cron schedules fire at least once before cutover**

Steps 1–3 exercised both scripts manually. Before disabling `desktop`'s crontab (Task 9), confirm the cron-triggered path itself works end to end: wait for `work`'s `6 3 * * 1-5` entry and this machine's `58 7 * * 1-5` entry to fire on their own on the next weekday, then check both logs:

```bash
ssh work 'tail -40 ~/agent/code-review/logs/nightly-review-sweep.log'
tail -40 ~/agent/work/code-review/logs/morning-post-reviews.log
```

Confirm both show a clean run (`=== Sweep complete ===` on `work`; a sync + either "no pending drafts" or "launched tmux session" line here) with no unexpected errors. Only proceed to Task 9 once this real cron cycle has been observed — `desktop`'s existing pipeline is the fallback until then.

---

### Task 9: cutover — disable `desktop`'s crontab

**Precondition:** Task 8 Step 4's real cron cycle has been observed clean on both `work` and this machine.

**Files (on `desktop`):**
- Modify: crontab (comment out both entries; no files deleted)

- [ ] **Step 1: Comment out both entries, preserving them for rollback**

```bash
ssh desktop 'crontab -l' > /tmp/desktop-crontab-backup.txt
cat /tmp/desktop-crontab-backup.txt
```

Confirm this matches the two-job crontab captured during design (nightly at `6 3 * * 1-5`, morning at `58 7 * * 1-5`).

```bash
ssh desktop 'crontab -' <<'EOF'
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Weekday GitHub review-request sweep -> Copilot CLI pipeline (3:06 AM local, Mon-Fri)
# DISABLED 2026-07-23: split to work machine, see docs/superpowers/specs/2026-07-23-split-code-review-pipeline-design.md
#6 3 * * 1-5 /home/yhaliaw/agent/scripts/nightly-review-sweep.sh >> /home/yhaliaw/agent/logs/nightly-review-sweep.log 2>&1
# Weekday morning: pre-launch /post-reviews walkthrough in tmux (7:58 AM, Mon-Fri)
# DISABLED 2026-07-23: split to this machine, see docs/superpowers/specs/2026-07-23-split-code-review-pipeline-design.md
#58 7 * * 1-5 /home/yhaliaw/agent/scripts/morning-post-reviews.sh >> /home/yhaliaw/agent/logs/morning-post-reviews.log 2>&1
EOF
```

- [ ] **Step 2: Verify**

```bash
ssh desktop 'crontab -l'
```

Expected: both job lines present but commented out (leading `#`), with the `DISABLED` explanatory comments above each. No live cron entries remain on `desktop` for this pipeline.

- [ ] **Step 3: Final three-way check**

```bash
echo "=== desktop (should be fully commented out) ==="
ssh desktop 'crontab -l | grep -v "^#\|^$"'
echo "=== work (should show the nightly sweep) ==="
ssh work 'crontab -l | grep -v "^#\|^$"'
echo "=== this machine (should show the morning launcher) ==="
crontab -l | grep -v "^#\|^$"
```

Expected: `desktop`'s filtered output is empty; `work` shows exactly the `6 3 * * 1-5 ...nightly-review-sweep.sh...` line; this machine shows exactly the `58 7 * * 1-5 ...morning-post-reviews.sh...` line.
