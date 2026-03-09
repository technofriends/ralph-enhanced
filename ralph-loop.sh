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
  echo "$title" \
    | tr '[:upper:]' '[:lower:]' \
    | sed 's/[^a-z0-9 ]//g' \
    | awk '{print $1"-"$2}' \
    | cut -c1-10 \
    | sed 's/-$//'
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
  claude -p "$prompt" --permission-mode bypassPermissions
}
