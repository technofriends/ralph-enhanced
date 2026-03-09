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
