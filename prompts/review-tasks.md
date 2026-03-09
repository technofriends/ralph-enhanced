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
