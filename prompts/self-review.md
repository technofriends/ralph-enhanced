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
