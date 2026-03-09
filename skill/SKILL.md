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
bash "$(dirname "$(readlink -f "${SKILL_FILE}")")/../ralph-loop.sh" --issue <issue-number>
```

3. If the script fails, report which phase failed and the error message.
4. When complete, report the PR URL to the user.

## Resume

If the loop was interrupted, run with `--resume`:

```bash
bash "$(dirname "$(readlink -f "${SKILL_FILE}")")/../ralph-loop.sh" --issue <issue-number> --resume
```
