#!/usr/bin/env bash
# ABOUTME: Main orchestrator for the Ralph Enhanced Loop.
# ABOUTME: Takes a GH issue number and autonomously builds, reviews, tests, and ships code.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROMPTS_DIR="${SCRIPT_DIR}/prompts"
TEMPLATES_DIR="${SCRIPT_DIR}/templates"
WORKTREES_DIR="${SCRIPT_DIR}/.worktrees"

# Defaults
ISSUE_NUMBER=""
RESUME=false
BASE_BRANCH="main"

usage() {
  cat <<EOF
Usage: $(basename "$0") --issue <number> [--resume] [--base <branch>]

Options:
  --issue <number>   GitHub issue number (required)
  --resume           Resume from last checkpoint
  --base <branch>    Base branch (default: main)
  -h, --help         Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --issue)
      if [[ $# -lt 2 ]]; then
        echo "Error: --issue requires a value" >&2
        usage; exit 1
      fi
      ISSUE_NUMBER="$2"; shift 2
      ;;
    --resume) RESUME=true; shift ;;
    --base)
      if [[ $# -lt 2 ]]; then
        echo "Error: --base requires a value" >&2
        usage; exit 1
      fi
      BASE_BRANCH="$2"; shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ -z "$ISSUE_NUMBER" ]]; then
  echo "Error: --issue is required" >&2
  usage; exit 1
fi

if ! [[ "$ISSUE_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "Error: --issue must be a positive integer, got: ${ISSUE_NUMBER}" >&2
  exit 1
fi

# --- Dependency Pre-flight Check ---
for cmd in gh jq claude perl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: required command not found: ${cmd}" >&2
    exit 1
  fi
done

echo "Ralph Enhanced Loop — Issue #${ISSUE_NUMBER}"
echo "Base branch: ${BASE_BRANCH}"
echo "Resume: ${RESUME}"

# --- Logging ---
log_info() { echo "[INFO] $*"; }
log_error() { echo "[ERROR] $*" >&2; }
log_phase() { echo ""; echo "========================================"; echo "  PHASE: $*"; echo "========================================"; }

# --- Slug Generation ---
# Converts issue title to a short branch-safe slug (max 10 chars)
generate_slug() {
  local title="$1"
  local slug
  slug="$(echo "$title" \
    | tr '[:upper:]' '[:lower:]' \
    | sed 's/[^a-z0-9 ]//g' \
    | awk '{print $1"-"$2}' \
    | cut -c1-10 \
    | sed 's/-$//')"
  if [[ -z "$slug" ]]; then
    slug="impl"
  fi
  echo "$slug"
}

# --- Checkpoint ---
STATE_FILE=""  # Set after worktree is created

save_checkpoint() {
  local phase="$1"
  local now
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

  if [[ -z "$STATE_FILE" ]]; then
    log_error "STATE_FILE not set, cannot save checkpoint"
    return 1
  fi

  local tmp
  tmp=$(mktemp)
  if [[ -f "$STATE_FILE" ]]; then
    jq --arg phase "$phase" \
       --arg now "$now" \
       '.lastCompletedPhase = $phase | .lastCheckpointAt = $now | .currentPhase = $phase' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
  else
    cat > "$STATE_FILE" <<EOSTATE
{
  "issue": ${ISSUE_NUMBER},
  "worktree": "",
  "branch": "",
  "currentPhase": "${phase}",
  "chunkIndex": 0,
  "tasksCompleted": [],
  "tasksRemaining": [],
  "crPassCount": 0,
  "lastCompletedPhase": "${phase}",
  "startedAt": "${now}",
  "lastCheckpointAt": "${now}"
}
EOSTATE
  fi
  log_info "Checkpoint saved: ${phase}"
}

load_checkpoint() {
  if [[ -f "$STATE_FILE" ]]; then
    jq -r '.lastCompletedPhase' "$STATE_FILE"
  else
    echo "none"
  fi
}

is_phase_complete() {
  local phase="$1"
  if [[ "$RESUME" != true ]]; then
    return 1
  fi
  local last
  last="$(load_checkpoint)"
  # Phase ordering for skip logic (only phases that are actually checkpointed)
  local -a phase_order=(
    "setup"
    "build-task-1"
    "cr-fix-early"
    "build-chunks"
    "codex-review"
    "codex-fix"
    "self-review"
    "browser-test"
    "ship"
  )
  local last_idx=-1
  local check_idx=-1
  for i in "${!phase_order[@]}"; do
    if [[ "${phase_order[$i]}" == "$last" ]]; then last_idx=$i; fi
    if [[ "${phase_order[$i]}" == "$phase" ]]; then check_idx=$i; fi
  done
  [[ $check_idx -le $last_idx ]]
}

# --- Prompt Template Engine ---
# Renders a prompt template by substituting {{VAR}} placeholders with values.
# Writes values to temp files to handle multiline content safely.
# Usage: render_prompt template.md VAR1=value1 VAR2=value2
render_prompt() {
  local template_path="${PROMPTS_DIR}/$1"
  shift

  if [[ ! -f "$template_path" ]]; then
    log_error "Prompt template not found: ${template_path}"
    return 1
  fi

  local tmp_result
  tmp_result="$(mktemp)"
  cp "$template_path" "$tmp_result"

  for pair in "$@"; do
    local key="${pair%%=*}"
    local value="${pair#*=}"
    # Validate key to prevent perl injection
    if ! [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]]; then
      log_error "Invalid template key: ${key} (must match ^[A-Z_][A-Z0-9_]*$)"
      rm -f "$tmp_result"
      return 1
    fi
    # Write value to temp file, use perl for safe multiline substitution
    local tmp_val
    tmp_val="$(mktemp)"
    printf '%s' "$value" > "$tmp_val"
    perl -i -0pe "
      open(my \$fh, '<', '${tmp_val}') or die;
      local \$/; my \$val = <\$fh>; close \$fh;
      \$val =~ s/\\\\/\\\\\\\\/g; \$val =~ s/\\@/\\\\\\@/g;
      s/\\{\\{${key}\\}\\}/\$val/g;
    " "$tmp_result"
    rm -f "$tmp_val"
  done

  cat "$tmp_result"
  rm -f "$tmp_result"
}

# Runs claude -p with a rendered prompt template.
# Writes the rendered prompt to a temp file and pipes via stdin to avoid ARG_MAX limits.
# Usage: run_claude template.md VAR1=value1 VAR2=value2
run_claude() {
  local template="$1"
  shift

  local tmp_prompt
  tmp_prompt="$(mktemp)"
  render_prompt "$template" "$@" > "$tmp_prompt"

  log_info "Running claude -p with prompt: ${template}"
  cat "$tmp_prompt" | claude -p - --permission-mode bypassPermissions
  local exit_code=$?
  rm -f "$tmp_prompt"
  return $exit_code
}

# --- Phase 0: Setup ---
phase_setup() {
  if is_phase_complete "setup"; then
    log_info "Setup already complete, skipping"
    return 0
  fi

  log_phase "SETUP"

  # 1. Fetch issue details
  log_info "Fetching issue #${ISSUE_NUMBER}..."
  local issue_json
  issue_json="$(gh issue view "$ISSUE_NUMBER" --json title,body,labels)"
  local issue_title
  issue_title="$(echo "$issue_json" | jq -r '.title')"
  local issue_body
  issue_body="$(echo "$issue_json" | jq -r '.body')"

  # 2. Extract linked markdown file paths from issue body
  log_info "Extracting linked document paths..."
  local doc_paths
  doc_paths="$(echo "$issue_body" | grep -oE '[a-zA-Z0-9_/.-]+\.md' | sort -u || true)"

  # 3. Generate branch name
  local slug
  slug="$(generate_slug "$issue_title")"
  BRANCH_NAME="feature/${ISSUE_NUMBER}-${slug}"
  log_info "Branch: ${BRANCH_NAME}"

  # 4. Create worktree (handle pre-existing branch)
  local worktree_path="${WORKTREES_DIR}/issue-${ISSUE_NUMBER}"
  if [[ -d "$worktree_path" ]]; then
    log_info "Worktree already exists at ${worktree_path}"
  else
    log_info "Creating worktree at ${worktree_path}..."
    mkdir -p "$WORKTREES_DIR"
    if git show-ref --verify --quiet "refs/heads/$BRANCH_NAME"; then
      git worktree add "$worktree_path" "$BRANCH_NAME"
    else
      git worktree add "$worktree_path" -b "$BRANCH_NAME" "$BASE_BRANCH"
    fi
  fi
  WORK_DIR="$worktree_path"
  STATE_FILE="${WORK_DIR}/.ralph-state.json"

  # 5. Read linked plan/design docs
  local plan_docs_content=""
  for doc_path in $doc_paths; do
    if [[ -f "${WORK_DIR}/${doc_path}" ]]; then
      log_info "Reading linked doc: ${doc_path}"
      plan_docs_content+="
--- ${doc_path} ---
$(cat "${WORK_DIR}/${doc_path}")
"
    fi
  done

  # 6. Generate tasks.json
  log_info "Generating tasks.json..."
  local tasks_schema
  tasks_schema="$(cat "${TEMPLATES_DIR}/tasks-schema.json")"

  if ! (cd "$WORK_DIR" && run_claude generate-tasks.md \
    "ISSUE_BODY=${issue_body}" \
    "PLAN_DOCS=${plan_docs_content}" \
    "TASKS_SCHEMA=${tasks_schema}"); then
    log_error "Claude failed during task generation"
    return 1
  fi

  if [[ ! -f "${WORK_DIR}/tasks.json" ]]; then
    log_error "tasks.json was not created by Claude"
    return 1
  fi

  # 7. Review tasks.json
  log_info "Reviewing tasks.json for completeness..."
  local tasks_json
  tasks_json="$(cat "${WORK_DIR}/tasks.json")"

  local review_result
  review_result="$(cd "$WORK_DIR" && run_claude review-tasks.md \
    "ISSUE_BODY=${issue_body}" \
    "TASKS_JSON=${tasks_json}")" || true

  if [[ "$review_result" != *"TASKS_OK"* ]]; then
    log_info "Tasks were adjusted by review pass"
  fi

  # 8. Update state with task info (do state update BEFORE checkpoint to avoid inconsistency)
  local task_ids
  task_ids="$(jq '[.tasks[].id]' "${WORK_DIR}/tasks.json")"

  save_checkpoint "setup"
  jq --argjson remaining "$task_ids" \
     --arg worktree "$worktree_path" \
     --arg branch "$BRANCH_NAME" \
     '.tasksRemaining = $remaining | .worktree = $worktree | .branch = $branch' \
     "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"

  log_info "Setup complete. Tasks: $(jq '.tasks | length' "${WORK_DIR}/tasks.json")"
}

# --- Phase 1: Build ---

# Build a single task by ID
build_single_task() {
  local task_id="$1"
  local task_json
  task_json="$(jq --argjson tid "$task_id" '.tasks[] | select(.id == $tid)' "${WORK_DIR}/tasks.json")"

  log_info "Building task ${task_id}..."

  if ! (cd "$WORK_DIR" && run_claude build-task.md "TASK=${task_json}"); then
    log_error "Claude failed building task ${task_id}"
    return 1
  fi

  # Mark task complete in tasks.json
  jq --argjson tid "$task_id" \
     '(.tasks[] | select(.id == $tid)).status = "complete"' \
     "${WORK_DIR}/tasks.json" > "${WORK_DIR}/tasks.json.tmp" \
     && mv "${WORK_DIR}/tasks.json.tmp" "${WORK_DIR}/tasks.json"

  # Commit changes for this task
  (cd "$WORK_DIR" && git add -A && git commit -m "feat: implement task ${task_id}")

  # Update checkpoint
  jq --argjson tid "$task_id" \
     '(.tasksCompleted += [$tid]) | (.tasksRemaining -= [$tid])' \
     "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"

  log_info "Task ${task_id} complete"
}

# Build task 1
phase_build_task_1() {
  if is_phase_complete "build-task-1"; then
    log_info "Task 1 build already complete, skipping"
    return 0
  fi

  log_phase "BUILD TASK 1"
  build_single_task 1
  save_checkpoint "build-task-1"
}

# Run CodeRabbit review
run_cr_review() {
  local output_file="${WORK_DIR}/.ralph-cr-output.txt"
  log_info "Running CodeRabbit review..."
  (cd "$WORK_DIR" && cr --prompt-only --type uncommitted > "$output_file" 2>&1) || true
  log_info "CodeRabbit review saved to ${output_file}"
}

# Run Codex review
run_codex_review() {
  local output_file="${WORK_DIR}/.ralph-codex-output.txt"
  log_info "Running Codex review..."
  (cd "$WORK_DIR" && codex review --uncommitted > "$output_file" 2>&1) || true
  log_info "Codex review saved to ${output_file}"
}

# Run CR review + validate findings + commit fixes (DRY helper)
run_cr_gate() {
  local label="$1"
  log_phase "CR REVIEW (${label})"
  run_cr_review

  local output_file="${WORK_DIR}/.ralph-cr-output.txt"
  if [[ ! -s "$output_file" ]]; then
    log_info "CodeRabbit produced no output, skipping fix phase"
    return 0
  fi

  local cr_output
  cr_output="$(cat "$output_file")"

  if ! (cd "$WORK_DIR" && run_claude validate-review.md \
    "REVIEW_SOURCE=CodeRabbit (${label})" \
    "REVIEW_OUTPUT=${cr_output}"); then
    log_error "Claude failed validating CodeRabbit review (${label})"
    return 1
  fi

  if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    (cd "$WORK_DIR" && git add -A && git commit -m "fix: address CodeRabbit review findings (${label})")
  fi
}

# Early CR review + fix after task 1
phase_cr_early() {
  if is_phase_complete "cr-fix-early"; then
    log_info "Early CR review already complete, skipping"
    return 0
  fi

  run_cr_gate "early catch after task 1"
  save_checkpoint "cr-fix-early"
}

# Build remaining tasks in chunks of 3 with CR gates
phase_build_chunks() {
  if is_phase_complete "build-chunks"; then
    log_info "Chunk builds already complete, skipping"
    return 0
  fi

  log_phase "BUILD REMAINING TASKS (chunked)"

  local remaining_ids
  remaining_ids="$(jq -r '.tasksRemaining[]' "$STATE_FILE")"

  local chunk_count=0
  local tasks_in_chunk=0

  for task_id in $remaining_ids; do
    build_single_task "$task_id"
    tasks_in_chunk=$((tasks_in_chunk + 1))

    # CR gate every 3 tasks
    if [[ $tasks_in_chunk -ge 3 ]]; then
      chunk_count=$((chunk_count + 1))
      run_cr_gate "chunk ${chunk_count}"
      tasks_in_chunk=0
    fi
  done

  # Final CR pass if there are leftover tasks in an incomplete chunk
  if [[ $tasks_in_chunk -gt 0 ]]; then
    chunk_count=$((chunk_count + 1))
    run_cr_gate "chunk ${chunk_count} — final"
  fi

  save_checkpoint "build-chunks"
}

# --- Phase 4: Codex Review ---
phase_codex_review() {
  if is_phase_complete "codex-review"; then
    log_info "Codex review already complete, skipping"
    return 0
  fi

  log_phase "CODEX REVIEW"
  run_codex_review
  save_checkpoint "codex-review"
}

# --- Phase 5: Codex Fix ---
phase_codex_fix() {
  if is_phase_complete "codex-fix"; then
    log_info "Codex fix already complete, skipping"
    return 0
  fi

  log_phase "CODEX FIX"

  local output_file="${WORK_DIR}/.ralph-codex-output.txt"
  if [[ ! -s "$output_file" ]]; then
    log_info "Codex produced no output, skipping fix phase"
    save_checkpoint "codex-fix"
    return 0
  fi

  local codex_output
  codex_output="$(cat "$output_file")"

  if ! (cd "$WORK_DIR" && run_claude validate-review.md \
    "REVIEW_SOURCE=Codex (full review)" \
    "REVIEW_OUTPUT=${codex_output}"); then
    log_error "Claude failed validating Codex review"
    return 1
  fi

  if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    (cd "$WORK_DIR" && git add -A && git commit -m "fix: address Codex review findings")
  fi

  save_checkpoint "codex-fix"
}

# --- Phase 6: Self-Review ---
phase_self_review() {
  if is_phase_complete "self-review"; then
    log_info "Self-review already complete, skipping"
    return 0
  fi

  log_phase "SELF-REVIEW"
  local full_diff
  full_diff="$(cd "$WORK_DIR" && git diff "${BASE_BRANCH}...HEAD")"

  if ! (cd "$WORK_DIR" && run_claude self-review.md "FULL_DIFF=${full_diff}"); then
    log_error "Claude failed during self-review"
    return 1
  fi

  if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    (cd "$WORK_DIR" && git add -A && git commit -m "refactor: self-review simplification")
  fi

  save_checkpoint "self-review"
}

# --- Phase 7: Browser Testing ---
phase_browser_test() {
  if is_phase_complete "browser-test"; then
    log_info "Browser testing already complete, skipping"
    return 0
  fi

  log_phase "BROWSER TESTING"

  # Extract browser test plans from tasks.json
  local browser_test_plan
  browser_test_plan="$(jq '[.tasks[] | select(.browserTestPlan != null) | {task_id: .id, description: .description, test: .browserTestPlan}]' "${WORK_DIR}/tasks.json")"

  if [[ "$browser_test_plan" == "[]" ]]; then
    log_info "No browser test plans defined, skipping"
    save_checkpoint "browser-test"
    return 0
  fi

  if ! (cd "$WORK_DIR" && run_claude browser-test.md "BROWSER_TEST_PLAN=${browser_test_plan}"); then
    log_error "Claude failed during browser testing"
    return 1
  fi

  if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    (cd "$WORK_DIR" && git add -A && git commit -m "fix: address browser test failures")
  fi

  save_checkpoint "browser-test"
}

# --- Phase 8: Ship ---
phase_ship() {
  if is_phase_complete "ship"; then
    log_info "Already shipped, skipping"
    return 0
  fi

  log_phase "SHIP"

  local branch_name
  branch_name="$(jq -r '.branch' "$STATE_FILE")"

  # Commit any remaining changes
  if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    (cd "$WORK_DIR" && git add -A && git commit -m "chore: final cleanup before PR")
  fi

  # Push
  log_info "Pushing ${branch_name} to origin..."
  (cd "$WORK_DIR" && git push -u origin "$branch_name")

  # Build PR body from review-log.md
  local pr_body=""
  if [[ -f "${WORK_DIR}/review-log.md" ]]; then
    pr_body="$(cat "${WORK_DIR}/review-log.md")"
  fi

  local issue_title
  issue_title="$(gh issue view "$ISSUE_NUMBER" --json title -q '.title')"

  # Create PR
  log_info "Creating pull request..."
  local pr_url
  pr_url="$(cd "$WORK_DIR" && gh pr create \
    --title "${issue_title}" \
    --body "$(cat <<PREOF
Closes #${ISSUE_NUMBER}

## Summary

Automated implementation via Ralph Enhanced Loop.

${pr_body}

---
🤖 Generated with Ralph Enhanced Loop
PREOF
)" \
    --base "$BASE_BRANCH")"

  log_info "PR created: ${pr_url}"

  # Save checkpoint BEFORE removing worktree (state file lives in worktree)
  save_checkpoint "ship"

  # Cleanup worktree
  local worktree_path
  worktree_path="$(jq -r '.worktree' "$STATE_FILE")"
  log_info "Removing worktree at ${worktree_path}..."
  git worktree remove "$worktree_path" --force 2>/dev/null || true

  log_info "Done! PR: ${pr_url}"
}

# --- Resume State Restoration ---
# When resuming, restore WORK_DIR/STATE_FILE/BRANCH_NAME from existing worktree
restore_resume_state() {
  local worktree_path="${WORKTREES_DIR}/issue-${ISSUE_NUMBER}"
  if [[ -d "$worktree_path" ]]; then
    WORK_DIR="$worktree_path"
    STATE_FILE="${WORK_DIR}/.ralph-state.json"
    if [[ -f "$STATE_FILE" ]]; then
      BRANCH_NAME="$(jq -r '.branch' "$STATE_FILE")"
      log_info "Resumed from checkpoint: $(load_checkpoint)"
    else
      log_error "Worktree exists but no state file found at ${STATE_FILE}"
      return 1
    fi
  else
    log_error "Cannot resume: no worktree found at ${worktree_path}"
    return 1
  fi
}

# --- Main Orchestrator ---
main() {
  log_info "Starting Ralph Enhanced Loop for issue #${ISSUE_NUMBER}"

  # Restore state if resuming
  if [[ "$RESUME" == true ]]; then
    restore_resume_state
  fi

  # Phase 0
  phase_setup

  # Phase 1a: Build task 1
  phase_build_task_1

  # Phase 2a-3a: Early CR gate
  phase_cr_early

  # Phase 1b-3b: Build remaining chunks with CR gates
  phase_build_chunks

  # Phase 4: Codex review
  phase_codex_review

  # Phase 5: Codex fix
  phase_codex_fix

  # Phase 6: Self-review
  phase_self_review

  # Phase 7: Browser test
  phase_browser_test

  # Phase 8: Ship
  phase_ship

  log_info "Ralph Enhanced Loop complete for issue #${ISSUE_NUMBER}"
}

main
