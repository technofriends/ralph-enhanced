# Browser Testing

You are part of the Ralph Enhanced Loop — an automated development pipeline.

## Your Job

Execute the browser test plan for this feature. Start the application if needed, then run each test scenario using Playwright MCP tools.

## Browser Test Plan

{{BROWSER_TEST_PLAN}}

## Instructions

1. Detect how to start the application (check `package.json` scripts, `Makefile`, `Procfile`, or `README.md`).
2. Start the application in the background if it's not already running.
3. Wait for the application to be ready (check the URL responds).
4. For each test scenario:
   a. Navigate to the URL.
   b. Execute each step (click, fill, select, etc.).
   c. Verify the expected outcome.
   d. Record pass/fail with details.
5. If a test fails:
   a. Take a screenshot for debugging context.
   b. Investigate and fix the root cause.
   c. Re-run the failing test (max 3 retries per test).
6. Stop the application when done.

## Output

Append a "### Browser Test Results" section to `review-log.md`:

```
### Browser Test Results
- ✅ <scenario>: <details>
- ❌ <scenario>: <details> → Fixed: <what you did>
```

If any test still fails after 3 retries, mark it clearly and explain why.
