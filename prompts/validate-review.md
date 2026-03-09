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

### {{REVIEW_SOURCE}}
| Finding | Severity | Verdict | Action |
|---------|----------|---------|--------|
| <description> | <severity> | <verdict> | <what you did> |

2. Then apply all fixes for findings marked "Valid — fixing".
3. Run the test suite after fixes to ensure nothing is broken.
