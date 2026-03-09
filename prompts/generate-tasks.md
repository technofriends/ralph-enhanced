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
