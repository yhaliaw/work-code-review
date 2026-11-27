#!/usr/bin/env bash
set -u -o pipefail

# Local equivalent of `work`'s scripts/nightly-review-sweep.sh (temp measure
# — see memory/project_local_sweep_temp.md). Same discovery/skip/incremental
# decision logic, but runs the reviewer/verifier/drafter pipeline via the
# local `claude` CLI instead of Copilot CLI, and pushes each PR's finished
# artifacts back to `work` so its (currently disabled) nightly sweep won't
# re-review the same PRs once re-enabled.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLAUDE=$HOME/.local/bin/claude
GH=$HOME/.local/bin/gh
AGENTS_DIR=${REPO_ROOT}/agents
CODE_REVIEW_DIR=${REPO_ROOT}
REVIEW_REPOS_DIR=${REPO_ROOT}/review-repos
MEMORY_DIR=${REPO_ROOT}/agent-memory
GH_USER=yhaliaw
WORK_REMOTE=work:agent/code-review/

declare -A STATS_FOUND STATS_BOT STATS_SELF STATS_UP_TO_DATE STATS_NEW STATS_UPDATED STATS_FAILED
declare -A STATS_SMALL STATS_DEFERRED STATS_DRAFT
REVIEWS_RUN=0
MAX_REVIEWS_PER_RUN=0
MIN_CHANGED_LINES=0
declare -A SEEN_REPOS

log() {
  printf '%s %s\n' "$(date '+%F %T')" "$*"
}

mark_thread_read() {
  local thread_id=$1
  [[ -z "$thread_id" ]] && return 0
  if $GH api -X PATCH "notifications/threads/${thread_id}" > /dev/null 2>&1; then
    log "Marked thread ${thread_id} read"
  else
    log "WARNING: failed to mark thread ${thread_id} read (non-fatal)"
  fi
}

extract_agent_body() {
  local agent_file=$1
  awk 'BEGIN{count=0; found=0}
       /^---/{count++; if(count==2){found=1; next}}
       found{print}' "$agent_file" \
    | sed "s|{{REPO_ROOT}}|${REPO_ROOT}|g"
}

ensure_repo() {
  local full_repo=$1 repo_name=$2
  local repo_dir=${REVIEW_REPOS_DIR}/${repo_name}

  if [[ ! -d "$repo_dir" ]]; then
    log "Cloning ${full_repo} to ${repo_dir}"
    $GH repo clone "$full_repo" "$repo_dir"
  else
    git -C "$repo_dir" fetch origin
    local default_branch
    default_branch=$(git -C "$repo_dir" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null \
      | sed 's|refs/remotes/origin/||')
    if [[ -z "$default_branch" ]]; then
      default_branch=$(git -C "$repo_dir" remote show origin 2>/dev/null \
        | awk '/HEAD branch:/ {print $NF}')
    fi
    if [[ -n "$default_branch" ]]; then
      git -C "$repo_dir" checkout "$default_branch" 2>/dev/null || true
      git -C "$repo_dir" reset --hard "origin/${default_branch}" 2>/dev/null || true
    fi
  fi
}

find_review_file() {
  local repo_name=$1 pr=$2
  ls -t "${CODE_REVIEW_DIR}/"*".${repo_name}.gh#${pr}."*".md" 2>/dev/null \
    | grep -v '\.verified\.md$' \
    | grep -v '\.draft-review\.md$' \
    | head -1
}

find_verified_file() {
  local repo_name=$1 pr=$2
  ls -t "${CODE_REVIEW_DIR}/"*".${repo_name}.gh#${pr}."*".verified.md" 2>/dev/null | head -1
}

# Most recent posting artifact for a PR (see `work`'s script for the same
# logic and rationale) — a drafted-but-unposted review or an already-posted
# one both count as "this PR has a standing review". .stale.json doesn't.
find_latest_artifact() {
  local repo_name=$1 pr=$2
  ls -t "${CODE_REVIEW_DIR}/"*".${repo_name}.gh#${pr}."*".draft-review.json" \
       "${CODE_REVIEW_DIR}/"*".${repo_name}.gh#${pr}."*".posted.json" 2>/dev/null | head -1
}

artifact_head_sha() {
  local artifact=$1
  python3 -c "import json,sys
try:
    print(json.load(open(sys.argv[1])).get('head_sha') or '')
except Exception:
    print('')" "$artifact" 2>/dev/null
}

artifact_report_md() {
  local artifact=$1
  case "$artifact" in
    *.draft-review.json) echo "${artifact%.draft-review.json}.md" ;;
    *.posted.json) echo "${artifact%.posted.json}.md" ;;
    *) echo "" ;;
  esac
}

# Push a PR's full artifact set (report .md, .verified.md if present,
# .draft-review.json/.md) to `work` so its nightly sweep sees this PR as
# already covered at the current head_sha once its cron is re-enabled. Runs
# right after the drafter step succeeds -- before the human ever gets to
# /post-reviews -- because `work`'s find_latest_artifact already matches
# .draft-review.json, not just .posted.json. Best-effort, non-fatal.
push_artifacts_to_work() {
  local repo_name=$1 pr=$2
  local pushed
  pushed=$(rsync -a --out-format='%n' \
    "${CODE_REVIEW_DIR}/"*".${repo_name}.gh#${pr}."* "$WORK_REMOTE" 2>&1)
  if [[ $? -ne 0 ]]; then
    log "${repo_name} PR#${pr}: push to work FAILED (non-fatal): ${pushed}"
  else
    log "${repo_name} PR#${pr}: pushed artifacts to work"
  fi
}

build_reviewer_prompt() {
  local full_repo=$1 repo_name=$2 pr=$3 prior_head_sha=${4:-} prior_report_md=${5:-}
  local repo_dir=${REVIEW_REPOS_DIR}/${repo_name}
  local incremental_block=""
  if [[ -n "$prior_head_sha" ]]; then
    incremental_block=$(cat <<INCPROMPT

INCREMENTAL REVIEW — a previous review of this PR already exists:
- Previously reviewed commit: ${prior_head_sha}
- Previous report to build on: ${prior_report_md}

New commits have landed since that review. Follow the "Incremental Mode"
section of the review process below instead of a full review: scope your
own analysis to \`git diff ${prior_head_sha}..HEAD\` (the commits pushed
since the previous review), read the previous report at the path above, and
produce an UPDATED report that carries its still-valid findings forward
unchanged and adds only new findings from the new commits. Do not re-analyze
code that hasn't changed since the previous review — that would waste the
work the previous review already did.
INCPROMPT
)
  fi
  cat <<PROMPT
You are being invoked non-interactively to perform a code review.

CONTEXT (read this before anything else):
- Working directory (already checked out on the PR branch): ${repo_dir}
- Repository: ${full_repo}
- PR number: ${pr}
- PR URL: https://github.com/${full_repo}/pull/${pr}
- Output directory for the report: ${CODE_REVIEW_DIR}
${incremental_block}

cd to the working directory first, then follow the review process below.

---

$(extract_agent_body "${AGENTS_DIR}/code-reviewer.md")
PROMPT
}

build_verifier_prompt() {
  local full_repo=$1 repo_name=$2 pr=$3 review_file=$4
  local repo_dir=${REVIEW_REPOS_DIR}/${repo_name}
  cat <<PROMPT
You are being invoked non-interactively to verify a code review report.

CONTEXT (read this before anything else):
- Repository: ${full_repo}
- PR number: ${pr}
- PR URL: https://github.com/${full_repo}/pull/${pr}
- Repo checkout: ${repo_dir} (already on the PR branch)
- Reviewer report to verify: ${review_file}
- Output directory: ${CODE_REVIEW_DIR}

cd to the repo checkout directory first, then follow the verification process below.

---

$(extract_agent_body "${AGENTS_DIR}/review-verifier.md")
PROMPT
}

build_drafter_prompt() {
  local full_repo=$1 repo_name=$2 pr=$3 review_file=$4
  local repo_dir=${REVIEW_REPOS_DIR}/${repo_name}
  cat <<PROMPT
You are being invoked non-interactively to compose a draft GitHub PR review.

CONTEXT (read this before anything else):
- Repository: ${full_repo}
- PR number: ${pr}
- PR URL: https://github.com/${full_repo}/pull/${pr}
- Repo checkout: ${repo_dir} (already on the PR branch)
- Reviewer report (verified if available, raw otherwise): ${review_file}
- Output directory: ${CODE_REVIEW_DIR}

IMPORTANT: You compose drafts only. Do NOT post anything to GitHub.

Follow the poster process below.

---

$(extract_agent_body "${AGENTS_DIR}/review-drafter.md")
PROMPT
}

run_claude_step() {
  local step=$1 workdir=$2 prompt=$3 model=${4:-claude-opus-5-5} effort=${5:-medium}
  local output exit_code=0

  log "${step}: starting"
  output=$(cd "$workdir" && "$CLAUDE" \
    -p "$prompt" \
    --model "$model" \
    --effort "$effort" \
    --dangerously-skip-permissions \
    < /dev/null 2>&1) || exit_code=$?

  echo "=== ${step} output ==="
  echo "$output"
  echo "=== end ${step} ==="

  if [[ $exit_code -ne 0 ]]; then
    log "${step}: FAILED (exit ${exit_code})"
    return $exit_code
  fi
  log "${step}: completed"
}

process_pr() {
  local full_repo=$1 repo_name=$2 pr=$3 thread_id=$4 prior_head_sha=${5:-} prior_report_md=${6:-}
  local repo_dir=${REVIEW_REPOS_DIR}/${repo_name}

  if ! ensure_repo "$full_repo" "$repo_name"; then
    log "${full_repo} PR#${pr}: repo setup FAILED, skipping"
    STATS_FAILED[$full_repo]=$((${STATS_FAILED[$full_repo]:-0} + 1))
    return 1
  fi

  if ! (cd "$repo_dir" && $GH pr checkout "$pr" -f 2>&1); then
    log "${full_repo} PR#${pr}: checkout FAILED, skipping"
    STATS_FAILED[$full_repo]=$((${STATS_FAILED[$full_repo]:-0} + 1))
    return 1
  fi

  local reviewer_prompt
  reviewer_prompt=$(build_reviewer_prompt "$full_repo" "$repo_name" "$pr" "$prior_head_sha" "$prior_report_md")
  if ! run_claude_step "reviewer[${full_repo}#${pr}]" "$repo_dir" "$reviewer_prompt" \
       "claude-opus-5-5" "medium"; then
    log "${full_repo} PR#${pr}: reviewer FAILED, leaving thread unread"
    STATS_FAILED[$full_repo]=$((${STATS_FAILED[$full_repo]:-0} + 1))
    return 1
  fi

  local review_file
  review_file=$(find_review_file "$repo_name" "$pr")
  if [[ -z "$review_file" ]]; then
    log "${full_repo} PR#${pr}: reviewer ran but wrote no output file, leaving thread unread"
    STATS_FAILED[$full_repo]=$((${STATS_FAILED[$full_repo]:-0} + 1))
    return 1
  fi
  log "${full_repo} PR#${pr}: review report at ${review_file}"

  local verifier_prompt
  verifier_prompt=$(build_verifier_prompt "$full_repo" "$repo_name" "$pr" "$review_file")
  if ! run_claude_step "verifier[${full_repo}#${pr}]" "$repo_dir" "$verifier_prompt" \
       "claude-opus-5-5" "medium"; then
    log "${full_repo} PR#${pr}: verifier FAILED — drafter will use unverified report"
  fi

  local verified_file
  verified_file=$(find_verified_file "$repo_name" "$pr")
  local drafter_input="${verified_file:-$review_file}"
  if [[ -n "$verified_file" ]]; then
    log "${full_repo} PR#${pr}: verified report at ${verified_file}"
  else
    log "${full_repo} PR#${pr}: no verified report — drafter using raw reviewer report"
  fi

  mark_thread_read "$thread_id"

  local poster_prompt
  poster_prompt=$(build_drafter_prompt "$full_repo" "$repo_name" "$pr" "$drafter_input")
  if ! run_claude_step "drafter[${full_repo}#${pr}]" "$repo_dir" "$poster_prompt" "claude-sonnet-5-5"; then
    log "${full_repo} PR#${pr}: poster FAILED, review stands"
    return 0
  fi
  local draft_file="${drafter_input%.md}.draft-review.json"
  if [[ ! -f "$draft_file" ]]; then
    log "${full_repo} PR#${pr}: poster ran but no .draft-review.json found"
  else
    push_artifacts_to_work "$repo_name" "$pr"
  fi

  return 0
}

fetch_requested_prs() {
  $GH search prs --review-requested=@me --state=open --limit 100 \
    --json repository,number,author \
    --jq '.[] | [.repository.nameWithOwner, .number, .author.login,
                 ((.author.is_bot // (.author.type == "Bot")) // false)] | @tsv' \
    2>&1
}

# Repos listed in review-filter.json's always_review.repos get every open PR
# reviewed regardless of review-request state, on top of the review-requested
# discovery above.
#
# This is an explicit list, not a pattern match over `gh repo list`: that
# listing is capped (canonical has far more repos than any sane --limit) and
# ordered by push recency, so pattern matching silently covered a different,
# shifting subset each night — missing jenkins-agent-operator entirely while
# picking up unrelated repos that merely contained "jenkins" in the name.
fetch_always_review_prs() {
  local filter_file="${CODE_REVIEW_DIR}/review-filter.json"
  [[ -f "$filter_file" ]] || return 0

  local repos
  repos=$(python3 -c "import json,sys
d = json.load(open(sys.argv[1])).get('always_review', {})
print('\n'.join(d.get('repos') or []))" "$filter_file")
  [[ -z "$repos" ]] && return 0

  local repo
  while IFS= read -r repo; do
    [[ -z "$repo" ]] && continue
    $GH pr list --repo "$repo" --state open --limit 100 --json number,author \
      --jq ".[] | [\"${repo}\", .number, .author.login,
                   ((.author.is_bot // (.author.type == \"Bot\")) // false)] | @tsv" \
      < /dev/null 2>&1
  done <<< "$repos"
}

# review-filter.json limits (0 / unset = no limit).
read_limit() {
  local key=$1 filter_file="${CODE_REVIEW_DIR}/review-filter.json"
  [[ -f "$filter_file" ]] || { echo 0; return 0; }
  python3 -c "import json,sys
d = json.load(open(sys.argv[1])).get('limits', {})
print(int(d.get(sys.argv[2]) or 0))" "$filter_file" "$key" 2>/dev/null || echo 0
}

# review-filter.json skip flags (missing / unset = false).
read_skip_flag() {
  local key=$1 filter_file="${CODE_REVIEW_DIR}/review-filter.json"
  [[ -f "$filter_file" ]] || { echo false; return 0; }
  python3 -c "import json,sys
d = json.load(open(sys.argv[1])).get('skip', {})
print('true' if d.get(sys.argv[2]) else 'false')" "$filter_file" "$key" 2>/dev/null || echo false
}

process_pr_row() {
  local full_repo=$1 pr=$2 author=$3 is_bot=$4 thread_id=$5
  local repo_name=${full_repo##*/}

  SEEN_REPOS[$full_repo]=1
  STATS_FOUND[$full_repo]=$((${STATS_FOUND[$full_repo]:-0} + 1))

  if [[ "$is_bot" == "true" ]]; then
    log "${full_repo} PR#${pr}: bot author (${author}), skipping"
    mark_thread_read "$thread_id"
    STATS_BOT[$full_repo]=$((${STATS_BOT[$full_repo]:-0} + 1))
    return 0
  fi

  if [[ "$author" == "$GH_USER" ]]; then
    log "${full_repo} PR#${pr}: self-authored (${author}), skipping"
    mark_thread_read "$thread_id"
    STATS_SELF[$full_repo]=$((${STATS_SELF[$full_repo]:-0} + 1))
    return 0
  fi

  local pr_meta head_sha changed_lines is_draft
  pr_meta=$($GH pr view "$pr" --repo "$full_repo" \
    --json headRefOid,additions,deletions,isDraft \
    -q '[.headRefOid, (.additions + .deletions), .isDraft] | @tsv' < /dev/null 2>&1) || {
    log "${full_repo} PR#${pr}: FAILED to fetch PR metadata (${pr_meta}), skipping"
    STATS_FAILED[$full_repo]=$((${STATS_FAILED[$full_repo]:-0} + 1))
    return 0
  }
  IFS=$'\t' read -r head_sha changed_lines is_draft <<< "$pr_meta"

  # Draft PRs are still being worked on: reviewing them burns the per-run cap
  # and re-proposes the same draft every morning until the author is ready.
  # The notification thread is left unread so the review request stays visible
  # once the PR is marked ready.
  if [[ "$SKIP_DRAFT_PRS" == "true" && "$is_draft" == "true" ]]; then
    log "${full_repo} PR#${pr}: draft PR, skipping"
    STATS_DRAFT[$full_repo]=$((${STATS_DRAFT[$full_repo]:-0} + 1))
    return 0
  fi

  # Trivial PRs aren't worth a full agent pipeline.
  if [[ $MIN_CHANGED_LINES -gt 0 && ${changed_lines:-0} -lt $MIN_CHANGED_LINES ]]; then
    log "${full_repo} PR#${pr}: only ${changed_lines} changed lines (< ${MIN_CHANGED_LINES}), skipping"
    mark_thread_read "$thread_id"
    STATS_SMALL[$full_repo]=$((${STATS_SMALL[$full_repo]:-0} + 1))
    return 0
  fi

  local latest_artifact prior_head_sha="" prior_report_md=""
  latest_artifact=$(find_latest_artifact "$repo_name" "$pr")

  if [[ -n "$latest_artifact" ]]; then
    prior_head_sha=$(artifact_head_sha "$latest_artifact")

    if [[ -n "$prior_head_sha" && "$prior_head_sha" == "$head_sha" ]]; then
      log "${full_repo} PR#${pr}: already reviewed at current head (${head_sha:0:8}), no new commits, skipping"
      mark_thread_read "$thread_id"
      STATS_UP_TO_DATE[$full_repo]=$((${STATS_UP_TO_DATE[$full_repo]:-0} + 1))
      return 0
    fi

    if [[ -n "$prior_head_sha" ]]; then
      prior_report_md=$(artifact_report_md "$latest_artifact")
      if [[ ! -f "$prior_report_md" ]]; then
        log "${full_repo} PR#${pr}: artifact ${latest_artifact} has no matching report, falling back to full review"
        prior_head_sha=""
        prior_report_md=""
      fi
    fi
  fi

  # Per-run cap: leave the rest for the next sweep rather than spiking cost.
  if [[ $MAX_REVIEWS_PER_RUN -gt 0 && $REVIEWS_RUN -ge $MAX_REVIEWS_PER_RUN ]]; then
    log "${full_repo} PR#${pr}: per-run review cap (${MAX_REVIEWS_PER_RUN}) reached, deferring to next sweep"
    STATS_DEFERRED[$full_repo]=$((${STATS_DEFERRED[$full_repo]:-0} + 1))
    return 0
  fi
  REVIEWS_RUN=$((REVIEWS_RUN + 1))

  if [[ -n "$prior_head_sha" ]]; then
    log "${full_repo} PR#${pr}: new commits since ${prior_head_sha:0:8} (now ${head_sha:0:8}) — incremental review"
    if process_pr "$full_repo" "$repo_name" "$pr" "$thread_id" "$prior_head_sha" "$prior_report_md"; then
      STATS_UPDATED[$full_repo]=$((${STATS_UPDATED[$full_repo]:-0} + 1))
    fi
  else
    log "${full_repo} PR#${pr}: no prior artifact — full review"
    if process_pr "$full_repo" "$repo_name" "$pr" "$thread_id"; then
      STATS_NEW[$full_repo]=$((${STATS_NEW[$full_repo]:-0} + 1))
    fi
  fi
}

main() {
  mkdir -p "$CODE_REVIEW_DIR"
  mkdir -p "$MEMORY_DIR/code-reviewer"
  mkdir -p "$MEMORY_DIR/review-drafter"

  MAX_REVIEWS_PER_RUN=$(read_limit max_reviews_per_run)
  MIN_CHANGED_LINES=$(read_limit min_changed_lines)
  SKIP_DRAFT_PRS=$(read_skip_flag draft_prs)

  log "=== Local review sweep started ==="
  log "Limits: max ${MAX_REVIEWS_PER_RUN} reviews/run, min ${MIN_CHANGED_LINES} changed lines"
  log "Skip: draft PRs = ${SKIP_DRAFT_PRS}"
  log "Fetching PRs where ${GH_USER} is a requested reviewer (all repos)"

  local requested_prs always_prs prs
  requested_prs=$(fetch_requested_prs) || true
  always_prs=$(fetch_always_review_prs) || true
  if [[ -n "$always_prs" ]]; then
    log "Also fetched always-review PRs (review-filter.json always_review patterns)"
  fi
  prs=$(printf '%s\n%s\n' "$requested_prs" "$always_prs" \
    | awk -F'\t' 'NF && !seen[$1 "#" $2]++')

  if [[ -z "$prs" ]]; then
    log "No open PRs currently requesting ${GH_USER}'s review"
  else
    declare -A thread_by_pr
    local notifications
    notifications=$($GH api notifications --paginate \
      --jq '.[] | select(.reason=="review_requested")
                | [.id, .repository.full_name, .subject.url] | @tsv' 2>&1)
    if [[ -n "$notifications" ]]; then
      while IFS=$'\t' read -r thread_id repo_full_name pr_url; do
        [[ -z "$thread_id" ]] && continue
        thread_by_pr["${repo_full_name}#${pr_url##*/}"]=$thread_id
      done <<< "$notifications"
    fi

    # Read on FD 3, not stdin: process_pr_row runs child processes (claude,
    # gh, git) that inherit and drain stdin, which would silently truncate
    # this queue after the first PR that triggers a review.
    while IFS=$'\t' read -r full_repo pr author is_bot <&3; do
      [[ -z "$full_repo" ]] && continue
      local thread_id=${thread_by_pr["${full_repo}#${pr}"]:-}
      process_pr_row "$full_repo" "$pr" "$author" "$is_bot" "$thread_id"
    done 3<<< "$prs"
  fi

  log "=== Sweep complete ==="
  echo ""
  echo "## Local Review-Requested Sweep — Summary"
  echo ""
  printf "| %-50s | %6s | %4s | %5s | %5s | %5s | %8s | %5s | %7s | %8s | %6s |\n" \
    "Repo" "Found" "Bot" "Self" "Draft" "Small" "UpToDate" "New" "Updated" "Deferred" "Failed"
  printf "|-%s-|-%s-|-%s-|-%s-|-%s-|-%s-|-%s-|-%s-|-%s-|-%s-|-%s-|\n" \
    "$(printf '%0.s-' {1..50})" "$(printf '%0.s-' {1..6})" \
    "$(printf '%0.s-' {1..4})" "$(printf '%0.s-' {1..5})" \
    "$(printf '%0.s-' {1..5})" "$(printf '%0.s-' {1..5})" \
    "$(printf '%0.s-' {1..8})" "$(printf '%0.s-' {1..5})" \
    "$(printf '%0.s-' {1..7})" "$(printf '%0.s-' {1..8})" \
    "$(printf '%0.s-' {1..6})"
  if [[ ${#SEEN_REPOS[@]} -eq 0 ]]; then
    printf "| %-50s | %6s | %4s | %5s | %5s | %5s | %8s | %5s | %7s | %8s | %6s |\n" \
      "(none)" 0 0 0 0 0 0 0 0 0 0
  else
    local repo
    for repo in $(printf '%s\n' "${!SEEN_REPOS[@]}" | sort); do
      printf "| %-50s | %6s | %4s | %5s | %5s | %5s | %8s | %5s | %7s | %8s | %6s |\n" \
        "$repo" \
        "${STATS_FOUND[$repo]:-0}" \
        "${STATS_BOT[$repo]:-0}" \
        "${STATS_SELF[$repo]:-0}" \
        "${STATS_DRAFT[$repo]:-0}" \
        "${STATS_SMALL[$repo]:-0}" \
        "${STATS_UP_TO_DATE[$repo]:-0}" \
        "${STATS_NEW[$repo]:-0}" \
        "${STATS_UPDATED[$repo]:-0}" \
        "${STATS_DEFERRED[$repo]:-0}" \
        "${STATS_FAILED[$repo]:-0}"
    done
  fi
  echo ""
  echo "Reviews run: ${REVIEWS_RUN}/${MAX_REVIEWS_PER_RUN:-0} (cap), min changed lines: ${MIN_CHANGED_LINES}"
}

main
