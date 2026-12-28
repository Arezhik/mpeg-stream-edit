# UI test inventory

Target: `MPEGStreamEditUITests`  
Scheme: `MPEGStreamEdit`  
Launch flag: `-UITestSmoke` (explicit, documented here; do not pass `-ApplePersistenceIgnoreState YES`)

## What the smoke asserts

- The main window exists after launch (`app.windows.firstMatch.waitForExistence`).
- No real MPEG file is required. Does not drive export, cut, or libmpv playback.

## Worktree command

```bash
scripts/verify-macos-worktree.sh MPEGStreamEditUITests/SmokeTest
```

## What the smoke does not cover

Everything else. See [PR_TEST_CHECKLIST.md](PR_TEST_CHECKLIST.md) for the manual sheet.
