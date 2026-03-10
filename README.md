# Ralph Enhanced

A headless development loop that takes a GitHub issue and autonomously builds, reviews, tests, and ships code.

Built on top of [Claude Code](https://claude.ai/code), [CodeRabbit CLI](https://www.coderabbit.ai/cli), and [Codex CLI](https://github.com/openai/codex).

## How It Works

```
┌─────────────────────────────────────────────────────────┐
│  ./ralph-loop.sh --issue 42                             │
│                                                         │
│  1. Read GH issue + linked design/plan docs             │
│  2. Generate tasks.json (ordered, TDD-ready)            │
│  3. Build task 1 via claude -p (TDD)                    │
│  4. CodeRabbit review → validate & fix                  │
│  5. Build remaining tasks in chunks of 3                │
│     └─ CodeRabbit gate after each chunk                 │
│  6. Codex review (full pass) → validate & fix           │
│  7. Self-review → simplify & clean up                   │
│  8. Browser test via Playwright                         │
│  9. Commit, push, create PR                             │
└─────────────────────────────────────────────────────────┘
```

Each step runs `claude -p` with a fresh context window. State persists via files on disk, not conversation history.

## Prerequisites

| Tool | Purpose |
|------|---------|
| [Claude Code CLI](https://claude.ai/code) | AI implementation + review |
| [GitHub CLI](https://cli.github.com/) (`gh`) | Issue reading, PR creation |
| [CodeRabbit CLI](https://www.coderabbit.ai/cli) (`cr`) | External AI code review |
| [Codex CLI](https://github.com/openai/codex) (`codex`) | Second AI code review |
| `jq` | JSON processing |
| `perl` | Template substitution |

CodeRabbit and Codex are optional — the loop gracefully skips their review phases if unavailable.

## Usage

### Direct

```bash
./ralph-loop.sh --issue <number> [--resume] [--base <branch>]
```

| Flag | Description |
|------|-------------|
| `--issue <n>` | GitHub issue number (required) |
| `--resume` | Resume from last checkpoint |
| `--base <branch>` | Base branch (default: `main`) |

### As a Claude Code Skill

Copy or symlink the `skill/` directory into your Claude Code skills path, then:

```
/ralph-loop 42
```

## What Goes Into the Issue

The script expects the GitHub issue body to link to markdown design/plan documents in the repo. Example:

```markdown
## Feature: User Authentication

See design: docs/plans/2026-03-09-auth-design.md
See plan: docs/plans/2026-03-09-auth-plan.md

### Acceptance Criteria
- Users can register with email/password
- Users can log in and receive a JWT
- Rate limiting on login endpoint
```

The loop extracts `.md` file paths from the issue body, reads them from the repo, and uses them to generate a task list.

## Pipeline Details

### Task Generation

The loop reads the issue + linked docs and generates a `tasks.json` file:

```json
{
  "issue": 42,
  "title": "User Authentication",
  "tasks": [
    {
      "id": 1,
      "description": "Create User model with email/password",
      "acceptanceCriteria": ["Email uniqueness validated", "Password min 8 chars"],
      "testStrategy": "Unit tests for model validations",
      "dependsOn": [],
      "browserTestPlan": null,
      "status": "pending"
    }
  ]
}
```

Each task is self-contained with acceptance criteria, test strategy, and optional browser test plan.

### Review Strategy

Three independent reviewers, each catching different things:

| Reviewer | When | Scope |
|----------|------|-------|
| CodeRabbit | After task 1, then every 3 tasks | Incremental quality gating |
| Codex | Once after all tasks built | Full-picture second opinion |
| Claude self-review | After all reviews | Simplification + DRY cleanup |

For each finding, Claude decides:
- **Valid — fixing**: applies the fix
- **False positive — skipping**: logs reasoning
- **Out of scope — noting**: logged for the PR

All decisions are recorded in `review-log.md`, which becomes the PR body.

### Checkpoint / Resume

Every phase writes to `.ralph-state.json`. If the loop is interrupted (API rate limit, network failure, Ctrl-C), resume from where it stopped:

```bash
./ralph-loop.sh --issue 42 --resume
```

### Browser Testing

Tasks with a `browserTestPlan` are tested via Playwright MCP after the review cycle. The loop starts the app, executes test steps, and fixes failures (up to 3 retries per test).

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
│   ├── validate-review.md     # Triage review findings, fix valid ones
│   ├── self-review.md         # Final simplification pass
│   └── browser-test.md        # Execute browser test plan
├── templates/
│   └── tasks-schema.json      # JSON schema for tasks.json
└── docs/plans/                # Design & implementation docs
```

## How It Differs from Classic Ralph

[Classic Ralph](https://github.com/snarktank/ralph) runs `claude -p` in a blind loop until an exit signal. This version adds:

- **Structured task generation** from issue + design docs (not just a PRD)
- **Multi-tool review pipeline** (CodeRabbit + Codex + self-review)
- **Chunked build with review gates** (catch bad patterns early, not after everything is built)
- **Thoughtful review validation** (don't blindly fix everything — triage and log decisions)
- **Browser testing** before shipping
- **Checkpoint/resume** for long-running pipelines

## License

MIT
