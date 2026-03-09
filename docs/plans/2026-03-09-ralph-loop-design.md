# Ralph Enhanced Loop — Design Document

## Problem

Given a detailed GitHub issue with linked brainstorming, design, and implementation plan documents, automate the full development lifecycle: branch creation, TDD implementation, multi-tool code review, browser testing, and PR creation — fully headless.

## Architecture

**Hybrid orchestrator:** Bash script manages the pipeline (deterministic flow, checkpoints, iteration control). Each phase invokes `claude -p` with a focused prompt template. Fresh context per call prevents hallucination drift.

**Packaging:** `ralph-loop.sh` (engine) + `skill/SKILL.md` (Claude Code convenience wrapper invoked via `/ralph-loop 42`).

## Pipeline

```
Phase 0:  SETUP
            Read GH issue → parse linked doc paths → create worktree off main
            claude -p generate-tasks.md → tasks.json
            claude -p review-tasks.md → validate/adjust tasks.json

Phase 1a: BUILD TASK 1
            claude -p build-task.md (TDD: red→green→refactor)
            Run tests → commit

Phase 2a: CR REVIEW (early catch)
            cr --prompt-only --type uncommitted

Phase 3a: CR FIX
            claude -p validate-review.md → fix valid findings, log to review-log.md

Phase 1b: BUILD CHUNK (tasks 2-4)
            Repeat build-task.md per task → commit per task

Phase 2b: CR REVIEW
Phase 3b: CR FIX

          ... repeat chunks of 3 until all tasks done ...

Phase 4:  CODEX REVIEW (full pass)
            codex review --uncommitted

Phase 5:  CODEX FIX
            claude -p validate-review.md → fix valid findings

Phase 6:  SELF-REVIEW
            claude -p self-review.md → simplify, DRY, cleanup

Phase 7:  BROWSER TEST
            claude -p browser-test.md → Playwright MCP against browserTestPlan from tasks.json
            Max 3 retries on failures

Phase 8:  SHIP
            git commit (review/test fixes) → push → gh pr create → remove worktree
```

## Review Cadence

- **CodeRabbit:** After task 1 (early catch), then after every chunk of 3 tasks.
- **Codex:** Single full pass after all tasks built and CR-fixed.
- **Self-review:** Single pass after Codex fixes.
- **Rationale:** CR gates incremental quality during build. Codex provides independent second opinion on complete picture. Self-review is final cleanup.

## Validation Strategy

For each review finding, Claude decides:
- **Valid — fixing:** Implements the fix, logs what changed.
- **False positive — skipping:** Logs reasoning for skip.
- **Valid but out of scope — noting:** Logged in review-log.md, mentioned in PR.

All decisions logged to `review-log.md` which becomes the PR body.

## Data Structures

### tasks.json

```json
{
  "issue": 42,
  "title": "Issue title",
  "repo": "owner/repo",
  "branch": "feature/42-slug",
  "generatedFrom": ["docs/plans/design.md"],
  "tasks": [
    {
      "id": 1,
      "description": "What to build",
      "acceptanceCriteria": ["Criterion 1", "Criterion 2"],
      "testStrategy": "How to test it",
      "dependsOn": [],
      "browserTestPlan": {
        "url": "/page",
        "steps": ["Action 1", "Action 2"],
        "expectedOutcome": "What should happen"
      },
      "status": "pending"
    }
  ]
}
```

### .ralph-state.json (checkpoint, gitignored)

```json
{
  "issue": 42,
  "worktree": ".worktrees/issue-42",
  "branch": "feature/42-slug",
  "currentPhase": "build-chunk",
  "chunkIndex": 1,
  "tasksCompleted": [1],
  "tasksRemaining": [2, 3, 4],
  "crPassCount": 1,
  "lastCompletedPhase": "cr-fix-early",
  "startedAt": "2026-03-09T22:30:00Z",
  "lastCheckpointAt": "2026-03-09T22:45:00Z"
}
```

### review-log.md (generated, becomes PR body)

Structured table per review pass: finding, severity, verdict, action taken.
Includes self-review notes and browser test results.

## Project Structure

```
ralph_enhanced/
├── ralph-loop.sh              # Main orchestrator
├── skill/
│   └── SKILL.md               # Claude Code skill wrapper
├── prompts/
│   ├── generate-tasks.md      # Issue + docs → tasks.json
│   ├── review-tasks.md        # Validate task list completeness
│   ├── build-task.md          # TDD implementation for single task
│   ├── validate-review.md     # Validate review findings, fix valid ones
│   ├── self-review.md         # Final simplification pass
│   └── browser-test.md        # Execute browser test plan via Playwright
├── templates/
│   └── tasks-schema.json      # JSON schema for tasks.json
├── .ralph-state.json          # Runtime checkpoint (gitignored)
└── README.md
```

## Prompt Templates

Separate markdown files in `prompts/`. Variables substituted via `sed`:
- `{{ISSUE_BODY}}`, `{{PLAN_DOCS}}` — from GH issue
- `{{TASK}}`, `{{TASK_ID}}` — from tasks.json
- `{{REVIEW_SOURCE}}`, `{{REVIEW_OUTPUT}}` — from cr/codex output
- `{{FULL_DIFF}}` — from git diff
- `{{BROWSER_TEST_PLAN}}` — from tasks.json

## Worktree Management

- Created off `main` at `.worktrees/issue-<N>`
- Branch auto-named: `feature/<N>-<slug>` (slug from issue title, max 10 chars)
- Auto-removed after PR creation
- `--resume` reuses existing worktree

## Checkpoint / Resume

Each phase writes to `.ralph-state.json` on completion. `--resume` reads state, skips completed phases, continues from last checkpoint. Handles:
- API rate limit interruptions
- Network failures
- Manual stops (Ctrl-C)

## Key Design Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Fresh context per phase | `claude -p` calls | Prevents hallucination drift, clean reasoning per step |
| Self-contained tasks | Full acceptance criteria in tasks.json | Avoids re-reading plan docs every iteration |
| CR after task 1 | Early architectural catch | Prevents bad patterns compounding across tasks |
| Chunked CR reviews | Every 3 tasks | Balance between feedback speed and API cost |
| Codex at end only | Full-picture second opinion | Different reviewer, different perspective on complete work |
| Thoughtful validation | Fix/skip/note with reasoning | Prevents blind fixes, creates audit trail |
| Playwright for browser | Headless-native, MCP available | Works in fully headless pipeline |
