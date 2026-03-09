# Ralph Enhanced Loop — Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a headless bash orchestrator + Claude Code skill that takes a GH issue number and autonomously implements it via TDD, multi-tool review, browser testing, and PR creation.

**Architecture:** Bash script (`ralph-loop.sh`) orchestrates phases via `claude -p` calls with separate prompt templates. Checkpoint file enables resume. Skill wrapper provides `/ralph-loop` command.

**Tech Stack:** Bash, `claude -p`, `cr` (CodeRabbit CLI), `codex review`, `gh` CLI, `jq`, `sed`

---

### Task 1: Project Scaffolding + CLI Argument Parsing

**Files:**
- Create: `ralph-loop.sh`
- Create: `.gitignore`

**Step 1: Create .gitignore**

```gitignore
.ralph-state.json
.worktrees/
.ralph-cr-output.txt
.ralph-codex-output.txt
```

**Step 2: Create ralph-loop.sh with ABOUTME header, argument parsing, and usage**

```bash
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
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --issue) ISSUE_NUMBER="$2"; shift 2 ;;
    --resume) RESUME=true; shift ;;
    --base) BASE_BRANCH="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1"; usage ;;
  esac
done

if [[ -z "$ISSUE_NUMBER" ]]; then
  echo "Error: --issue is required"
  usage
fi

echo "Ralph Enhanced Loop — Issue #${ISSUE_NUMBER}"
echo "Base branch: ${BASE_BRANCH}"
echo "Resume: ${RESUME}"
```

**Step 3: Make executable and verify**

Run: `chmod +x ralph-loop.sh && ./ralph-loop.sh --help`
Expected: Usage text printed, exits 0

Run: `./ralph-loop.sh --issue 42`
Expected: Prints "Ralph Enhanced Loop — Issue #42"

Run: `./ralph-loop.sh`
Expected: Error "Error: --issue is required", exits non-zero

**Step 4: Commit**

```bash
git add ralph-loop.sh .gitignore
git commit -m "feat: scaffold ralph-loop.sh with CLI argument parsing"
```

---

### Task 2: Utility Functions (logging, checkpoint, slug generation)

**Files:**
- Modify: `ralph-loop.sh`

**Step 1: Add logging utilities after the argument parsing block**

```bash
# --- Logging ---
log_info() { echo "[INFO] $*"; }
log_error() { echo "[ERROR] $*" >&2; }
log_phase() { echo ""; echo "========================================"; echo "  PHASE: $*"; echo "========================================"; }
```

**Step 2: Add slug generation function**

```bash
# --- Slug Generation ---
# Converts issue title to a short branch-safe slug (max 10 chars)
generate_slug() {
  local title="$1"
  echo "$title" \
    | tr '[:upper:]' '[:lower:]' \
    | sed 's/[^a-z0-9 ]//g' \
    | awk '{print $1"-"$2}' \
    | cut -c1-10 \
    | sed 's/-$//'
}
```

**Step 3: Add checkpoint functions**

```bash
# --- Checkpoint ---
STATE_FILE=""  # Set after worktree is created

save_checkpoint() {
  local phase="$1"
  local extra="${2:-}"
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
  # Phase ordering for skip logic
  local -a phase_order=(
    "setup"
    "build-task-1"
    "cr-review-early"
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
```

**Step 4: Test utilities manually**

Run: `source ralph-loop.sh --issue 1 2>/dev/null; generate_slug "Add user authentication flow"`
Expected: `add-user` (or similar short slug)

**Step 5: Commit**

```bash
git add ralph-loop.sh
git commit -m "feat: add logging, slug generation, and checkpoint utilities"
```

---

### Task 3: Prompt Template Substitution Engine

**Files:**
- Modify: `ralph-loop.sh`

**Step 1: Add template rendering function**

```bash
# --- Prompt Template Engine ---
# Renders a prompt template by substituting {{VAR}} placeholders with values.
# Usage: render_prompt template.md VAR1=value1 VAR2=value2
render_prompt() {
  local template_path="${PROMPTS_DIR}/$1"
  shift

  if [[ ! -f "$template_path" ]]; then
    log_error "Prompt template not found: ${template_path}"
    return 1
  fi

  local content
  content="$(cat "$template_path")"

  for pair in "$@"; do
    local key="${pair%%=*}"
    local value="${pair#*=}"
    # Use awk for substitution to handle special chars in value
    content="$(echo "$content" | awk -v key="{{${key}}}" -v val="$value" '{gsub(key, val)}1')"
  done

  echo "$content"
}

# Runs claude -p with a rendered prompt template.
# Usage: run_claude template.md VAR1=value1 VAR2=value2
run_claude() {
  local template="$1"
  shift

  local prompt
  prompt="$(render_prompt "$template" "$@")"

  log_info "Running claude -p with prompt: ${template}"
  claude -p --print "$prompt" --permission-mode bypassPermissions
}
```

**Step 2: Create a test prompt template to verify**

Create `prompts/test-echo.md`:
```markdown
Echo back the following values:
- Issue: {{ISSUE_NUMBER}}
- Branch: {{BRANCH}}
Reply with just those two values, nothing else.
```

**Step 3: Test rendering**

Run (from project root):
```bash
source ralph-loop.sh --issue 99 2>/dev/null
render_prompt test-echo.md ISSUE_NUMBER=99 BRANCH=feature/99-test
```
Expected: Template with `99` and `feature/99-test` substituted in.

**Step 4: Remove test prompt, commit**

```bash
rm prompts/test-echo.md
git add ralph-loop.sh
git commit -m "feat: add prompt template rendering and run_claude helper"
```

---

### Task 4: Phase 0 — Setup (Issue Parsing + Worktree + Task Generation)

**Files:**
- Modify: `ralph-loop.sh`
- Create: `prompts/generate-tasks.md`
- Create: `prompts/review-tasks.md`
- Create: `templates/tasks-schema.json`

**Step 1: Create tasks-schema.json**

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "type": "object",
  "required": ["issue", "title", "repo", "branch", "generatedFrom", "tasks"],
  "properties": {
    "issue": { "type": "integer" },
    "title": { "type": "string" },
    "repo": { "type": "string" },
    "branch": { "type": "string" },
    "generatedFrom": { "type": "array", "items": { "type": "string" } },
    "tasks": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["id", "description", "acceptanceCriteria", "testStrategy", "dependsOn", "browserTestPlan", "status"],
        "properties": {
          "id": { "type": "integer" },
          "description": { "type": "string" },
          "acceptanceCriteria": { "type": "array", "items": { "type": "string" } },
          "testStrategy": { "type": "string" },
          "dependsOn": { "type": "array", "items": { "type": "integer" } },
          "browserTestPlan": {
            "oneOf": [
              { "type": "null" },
              {
                "type": "object",
                "required": ["url", "steps", "expectedOutcome"],
                "properties": {
                  "url": { "type": "string" },
                  "steps": { "type": "array", "items": { "type": "string" } },
                  "expectedOutcome": { "type": "string" }
                }
              }
            ]
          },
          "status": { "type": "string", "enum": ["pending", "complete"] }
        }
      }
    }
  }
}
```

**Step 2: Create prompts/generate-tasks.md**

```markdown
# Generate Tasks from GitHub Issue

You are part of the Ralph Enhanced Loop — an automated development pipeline.

## Your Job

Read the GitHub issue below and the linked plan/design documents. Produce a `tasks.json` file that breaks the implementation into small, ordered, TDD-friendly tasks.

## Input

### GitHub Issue

{{ISSUE_BODY}}

### Plan/Design Documents

{{PLAN_DOCS}}

## Output Requirements

Write a file called `tasks.json` in the current directory following this exact schema:

{{TASKS_SCHEMA}}

### Rules for Task Creation

1. Each task should be completable in a single TDD cycle (red→green→refactor).
2. Tasks MUST be ordered by dependency — no task should reference code that hasn't been built by a prior task.
3. `acceptanceCriteria` must be concrete and testable — no vague statements.
4. `testStrategy` should name the type of test (unit/integration/e2e) and what to assert.
5. `browserTestPlan` should be non-null for any task that produces visible UI or user-facing behavior. Include the URL, step-by-step actions, and expected outcome.
6. All tasks start with `"status": "pending"`.
7. Keep descriptions to 2-3 sentences max.
8. Target 3-8 tasks total. If the issue needs more, the issue is too big — flag it.

## Output

Write the `tasks.json` file. Do not output anything else.
```

**Step 3: Create prompts/review-tasks.md**

```markdown
# Review Task List for Completeness

You are part of the Ralph Enhanced Loop — an automated development pipeline.

## Your Job

Review the `tasks.json` file against the original GitHub issue. Ensure the task list fully covers the issue requirements and that every task is well-formed.

## Input

### GitHub Issue

{{ISSUE_BODY}}

### Current tasks.json

{{TASKS_JSON}}

## Checklist

1. Does every acceptance criterion from the issue have a corresponding task?
2. Are task dependencies correct? (no task depends on something built later)
3. Does every user-facing task have a `browserTestPlan`?
4. Are acceptance criteria concrete and testable?
5. Is the task count reasonable (3-8)? Flag if too many or too few.
6. Are descriptions clear enough for an engineer with zero codebase context?

## Output

If changes are needed, write the updated `tasks.json` file. If the task list is complete and correct, output exactly: `TASKS_OK`
```

**Step 4: Add phase_setup function to ralph-loop.sh**

```bash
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

  # 4. Create worktree
  local worktree_path="${WORKTREES_DIR}/issue-${ISSUE_NUMBER}"
  if [[ -d "$worktree_path" ]]; then
    log_info "Worktree already exists at ${worktree_path}"
  else
    log_info "Creating worktree at ${worktree_path}..."
    mkdir -p "$WORKTREES_DIR"
    git worktree add "$worktree_path" -b "$BRANCH_NAME" "$BASE_BRANCH"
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

  (cd "$WORK_DIR" && run_claude generate-tasks.md \
    "ISSUE_BODY=${issue_body}" \
    "PLAN_DOCS=${plan_docs_content}" \
    "TASKS_SCHEMA=${tasks_schema}")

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
    "TASKS_JSON=${tasks_json}")"

  if [[ "$review_result" != *"TASKS_OK"* ]]; then
    log_info "Tasks were adjusted by review pass"
  fi

  # 8. Update state with task info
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
```

**Step 5: Test by reading structure**

Run: `./ralph-loop.sh --issue 42` (will fail at gh issue view since no repo — that's expected)
Verify: Script reaches the `gh issue view` call and fails with a clear error.

**Step 6: Commit**

```bash
git add ralph-loop.sh prompts/generate-tasks.md prompts/review-tasks.md templates/tasks-schema.json
git commit -m "feat: add Phase 0 — setup, issue parsing, task generation"
```

---

### Task 5: Phase 1 — Build Loop (TDD per task, chunked with CR gates)

**Files:**
- Modify: `ralph-loop.sh`
- Create: `prompts/build-task.md`

**Step 1: Create prompts/build-task.md**

```markdown
# Build Task — TDD Implementation

You are part of the Ralph Enhanced Loop — an automated development pipeline.

## Your Job

Implement the task below using strict TDD: write a failing test first, then implement the minimum code to pass it, then refactor.

## Task

{{TASK}}

## Project Context

You are working in a project repository. Explore the codebase to understand the existing structure, conventions, and patterns before writing code. Match existing style.

## Rules

1. **RED**: Write the smallest failing test that covers one acceptance criterion.
2. **GREEN**: Write the minimum code to make the test pass.
3. **REFACTOR**: Clean up while keeping tests green.
4. Repeat for each acceptance criterion.
5. Run the full test suite after implementation to ensure nothing is broken.
6. Do NOT modify code unrelated to this task.
7. Do NOT add features beyond the acceptance criteria.

## Output

After implementation, output a brief summary of what you built and which tests you added.
```

**Step 2: Add build loop functions to ralph-loop.sh**

```bash
# --- Phase 1: Build ---

# Build a single task by ID
build_single_task() {
  local task_id="$1"
  local task_json
  task_json="$(jq --argi tid "$task_id" '.tasks[] | select(.id == $tid)' "${WORK_DIR}/tasks.json")"

  log_info "Building task ${task_id}..."

  (cd "$WORK_DIR" && run_claude build-task.md "TASK=${task_json}")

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

# Build task 1 + early CR gate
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

# Early CR review + fix after task 1
phase_cr_early() {
  if is_phase_complete "cr-fix-early"; then
    log_info "Early CR review already complete, skipping"
    return 0
  fi

  log_phase "CODERABBIT REVIEW (early catch)"
  run_cr_review

  log_phase "CR FIX (early)"
  local cr_output
  cr_output="$(cat "${WORK_DIR}/.ralph-cr-output.txt")"

  (cd "$WORK_DIR" && run_claude validate-review.md \
    "REVIEW_SOURCE=CodeRabbit (early catch after task 1)" \
    "REVIEW_OUTPUT=${cr_output}")

  # Commit any fixes
  if (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    log_info "No fixes needed from early CR review"
  else
    (cd "$WORK_DIR" && git add -A && git commit -m "fix: address early CodeRabbit review findings")
  fi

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
      log_phase "CR REVIEW (chunk ${chunk_count})"
      run_cr_review

      local cr_output
      cr_output="$(cat "${WORK_DIR}/.ralph-cr-output.txt")"
      (cd "$WORK_DIR" && run_claude validate-review.md \
        "REVIEW_SOURCE=CodeRabbit (chunk ${chunk_count})" \
        "REVIEW_OUTPUT=${cr_output}")

      if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
        (cd "$WORK_DIR" && git add -A && git commit -m "fix: address CodeRabbit review findings (chunk ${chunk_count})")
      fi

      tasks_in_chunk=0
    fi
  done

  # Final CR pass if there are leftover tasks in an incomplete chunk
  if [[ $tasks_in_chunk -gt 0 ]]; then
    chunk_count=$((chunk_count + 1))
    log_phase "CR REVIEW (chunk ${chunk_count} — final)"
    run_cr_review

    local cr_output
    cr_output="$(cat "${WORK_DIR}/.ralph-cr-output.txt")"
    (cd "$WORK_DIR" && run_claude validate-review.md \
      "REVIEW_SOURCE=CodeRabbit (chunk ${chunk_count} — final)" \
      "REVIEW_OUTPUT=${cr_output}")

    if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
      (cd "$WORK_DIR" && git add -A && git commit -m "fix: address CodeRabbit review findings (chunk ${chunk_count})")
    fi
  fi

  save_checkpoint "build-chunks"
}
```

**Step 3: Commit**

```bash
git add ralph-loop.sh prompts/build-task.md
git commit -m "feat: add Phase 1 — TDD build loop with chunked CR gates"
```

---

### Task 6: Phase 2-3 — Validate Review Prompt + Review Log

**Files:**
- Create: `prompts/validate-review.md`

**Step 1: Create prompts/validate-review.md**

```markdown
# Validate Review Findings

You are part of the Ralph Enhanced Loop — an automated development pipeline.

## Your Job

You have received code review findings from an external tool. For each finding, decide whether to fix it, skip it, or note it as out of scope. Then apply the fixes.

## Review Source

{{REVIEW_SOURCE}}

## Review Findings

{{REVIEW_OUTPUT}}

## Validation Rules

For each finding, decide:

1. **Valid — fixing**: The finding is correct and actionable. Fix it now.
2. **False positive — skipping**: The finding is incorrect or doesn't apply. Log why.
3. **Valid but out of scope — noting**: The finding is correct but outside the current task. Note it for the PR.

## Output

1. First, append to `review-log.md` in this format:

```
### {{REVIEW_SOURCE}}
| Finding | Severity | Verdict | Action |
|---------|----------|---------|--------|
| <description> | <severity> | <verdict> | <what you did> |
```

2. Then apply all fixes for findings marked "Valid — fixing".
3. Run the test suite after fixes to ensure nothing is broken.
```

**Step 2: Commit**

```bash
git add prompts/validate-review.md
git commit -m "feat: add validate-review prompt template"
```

---

### Task 7: Phases 4-6 — Codex Review, Codex Fix, Self-Review

**Files:**
- Modify: `ralph-loop.sh`
- Create: `prompts/self-review.md`

**Step 1: Create prompts/self-review.md**

```markdown
# Self-Review and Simplification

You are part of the Ralph Enhanced Loop — an automated development pipeline.

## Your Job

Perform a final review of all changes on this branch. Focus on simplification, DRY, and cleanup. Do not add new features.

## Full Diff

{{FULL_DIFF}}

## Checklist

1. **DRY**: Is any logic duplicated? Extract shared code.
2. **Simplify**: Can any code be made simpler without losing functionality?
3. **Dead code**: Is there unused code that should be removed?
4. **Naming**: Are variable/function/file names clear and consistent?
5. **Error handling**: Are errors handled explicitly? No silent failures?
6. **Tests**: Are tests covering the right things? Any redundant tests?
7. **Comments**: Are ABOUTME headers present on new files? Are comments evergreen?

## Rules

- Do NOT add new features or functionality.
- Do NOT refactor working code that isn't related to this branch's changes.
- Do NOT add extra error handling for scenarios that can't happen.
- Keep changes minimal and focused.

## Output

1. Append a "### Self-Review" section to `review-log.md` listing what you changed and why.
2. Apply the changes.
3. Run the test suite to verify nothing is broken.
```

**Step 2: Add phases 4-6 to ralph-loop.sh**

```bash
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
  local codex_output
  codex_output="$(cat "${WORK_DIR}/.ralph-codex-output.txt")"

  (cd "$WORK_DIR" && run_claude validate-review.md \
    "REVIEW_SOURCE=Codex (full review)" \
    "REVIEW_OUTPUT=${codex_output}")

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

  (cd "$WORK_DIR" && run_claude self-review.md "FULL_DIFF=${full_diff}")

  if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    (cd "$WORK_DIR" && git add -A && git commit -m "refactor: self-review simplification")
  fi

  save_checkpoint "self-review"
}
```

**Step 3: Commit**

```bash
git add ralph-loop.sh prompts/self-review.md
git commit -m "feat: add Phases 4-6 — Codex review, fix, and self-review"
```

---

### Task 8: Phase 7 — Browser Testing

**Files:**
- Modify: `ralph-loop.sh`
- Create: `prompts/browser-test.md`

**Step 1: Create prompts/browser-test.md**

```markdown
# Browser Testing

You are part of the Ralph Enhanced Loop — an automated development pipeline.

## Your Job

Execute the browser test plan for this feature. Start the application if needed, then run each test scenario using Playwright MCP tools.

## Browser Test Plan

{{BROWSER_TEST_PLAN}}

## Instructions

1. Detect how to start the application (check `package.json` scripts, `Makefile`, `Procfile`, or `README.md`).
2. Start the application in the background if it's not already running.
3. Wait for the application to be ready (check the URL responds).
4. For each test scenario:
   a. Navigate to the URL.
   b. Execute each step (click, fill, select, etc.).
   c. Verify the expected outcome.
   d. Record pass/fail with details.
5. If a test fails:
   a. Take a screenshot for debugging context.
   b. Investigate and fix the root cause.
   c. Re-run the failing test (max 3 retries per test).
6. Stop the application when done.

## Output

Append a "### Browser Test Results" section to `review-log.md`:

```
### Browser Test Results
- ✅ <scenario>: <details>
- ❌ <scenario>: <details> → Fixed: <what you did>
```

If any test still fails after 3 retries, mark it clearly and explain why.
```

**Step 2: Add phase 7 to ralph-loop.sh**

```bash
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

  (cd "$WORK_DIR" && run_claude browser-test.md "BROWSER_TEST_PLAN=${browser_test_plan}")

  if ! (cd "$WORK_DIR" && git diff --quiet && git diff --cached --quiet); then
    (cd "$WORK_DIR" && git add -A && git commit -m "fix: address browser test failures")
  fi

  save_checkpoint "browser-test"
}
```

**Step 3: Commit**

```bash
git add ralph-loop.sh prompts/browser-test.md
git commit -m "feat: add Phase 7 — browser testing via Playwright"
```

---

### Task 9: Phase 8 — Ship (Commit, Push, PR, Cleanup)

**Files:**
- Modify: `ralph-loop.sh`

**Step 1: Add phase 8 to ralph-loop.sh**

```bash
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
    --body "$(cat <<EOF
Closes #${ISSUE_NUMBER}

## Summary

Automated implementation via Ralph Enhanced Loop.

${pr_body}

---
🤖 Generated with Ralph Enhanced Loop
EOF
)" \
    --base "$BASE_BRANCH")"

  log_info "PR created: ${pr_url}"

  # Cleanup worktree
  local worktree_path
  worktree_path="$(jq -r '.worktree' "$STATE_FILE")"
  log_info "Removing worktree at ${worktree_path}..."
  git worktree remove "$worktree_path" --force 2>/dev/null || true

  save_checkpoint "ship"
  log_info "Done! PR: ${pr_url}"
}
```

**Step 2: Commit**

```bash
git add ralph-loop.sh
git commit -m "feat: add Phase 8 — push, PR creation, worktree cleanup"
```

---

### Task 10: Main Orchestrator — Wire All Phases Together

**Files:**
- Modify: `ralph-loop.sh`

**Step 1: Add main function at the bottom of ralph-loop.sh**

```bash
# --- Main Orchestrator ---
main() {
  log_info "Starting Ralph Enhanced Loop for issue #${ISSUE_NUMBER}"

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
```

**Step 2: Test full script structure**

Run: `bash -n ralph-loop.sh` (syntax check only)
Expected: No output, exit 0

**Step 3: Commit**

```bash
git add ralph-loop.sh
git commit -m "feat: wire all phases together in main orchestrator"
```

---

### Task 11: Claude Code Skill Wrapper

**Files:**
- Create: `skill/SKILL.md`

**Step 1: Create skill/SKILL.md**

```markdown
---
name: ralph-loop
description: Autonomous development loop — takes a GH issue number and builds, reviews, tests, and ships code. Use when asked to "ralph loop", "build issue", or "auto-implement issue".
---

# Ralph Enhanced Loop

Run the Ralph Enhanced Loop to autonomously implement a GitHub issue.

## Usage

```
/ralph-loop <issue-number>
```

## What It Does

1. Reads the GitHub issue and linked plan/design docs
2. Generates a task list (tasks.json) and validates it
3. Implements each task using TDD (red→green→refactor)
4. Reviews with CodeRabbit after task 1, then every 3 tasks
5. Reviews with Codex after all tasks are built
6. Validates and fixes review findings
7. Runs a self-review simplification pass
8. Executes browser tests from the test plan
9. Commits, pushes, and creates a PR

## Instructions

1. Parse the issue number from the user's input.
2. Run the following command and stream its output:

```bash
"${SCRIPT_DIR}/ralph-loop.sh" --issue <issue-number>
```

Where `${SCRIPT_DIR}` is the directory containing this SKILL.md file (use `dirname` to resolve).

3. If the script fails, report which phase failed and the error message.
4. When complete, report the PR URL to the user.

## Resume

If the loop was interrupted, run with `--resume`:

```bash
"${SCRIPT_DIR}/ralph-loop.sh" --issue <issue-number> --resume
```
```

**Step 2: Commit**

```bash
git add skill/SKILL.md
git commit -m "feat: add Claude Code skill wrapper for /ralph-loop"
```

---

### Task 12: End-to-End Dry Run Test

**Files:**
- No new files

**Step 1: Syntax validation**

Run: `bash -n ralph-loop.sh`
Expected: Exit 0, no errors

**Step 2: Argument parsing test**

Run: `./ralph-loop.sh --help`
Expected: Usage text

Run: `./ralph-loop.sh --issue 42 --base develop`
Expected: Prints header with issue 42, base branch develop, then fails at `gh issue view` (expected — no repo configured)

Run: `./ralph-loop.sh --resume --issue 42`
Expected: Prints header with resume=true

**Step 3: Verify all prompt templates exist**

Run: `ls prompts/`
Expected: `generate-tasks.md  review-tasks.md  build-task.md  validate-review.md  self-review.md  browser-test.md`

**Step 4: Verify file structure matches design**

Run: `find . -not -path './.git/*' -not -path './.git' | sort`
Expected: Matches the project structure from the design doc

**Step 5: Commit any fixes**

```bash
git add -A && git commit -m "fix: address dry run issues" || echo "Nothing to fix"
```

---

Plan complete and saved. Two execution options:

**1. Subagent-Driven (this session)** — I dispatch a fresh subagent per task, review between tasks, fast iteration

**2. Parallel Session (separate)** — Open new session with executing-plans, batch execution with checkpoints

Which approach, VP?