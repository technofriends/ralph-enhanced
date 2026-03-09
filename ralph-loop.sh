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
