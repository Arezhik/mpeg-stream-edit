## Issue

Fixes #

## What changed

-

## Test first

- Failing assertion before the fix:
- Command: `swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors`
- `scripts/check-tdd-tests.sh`:
- Navigation PR: `NavDiagnosticTests` and relevant navigation tests pass, or this PR does not change seeking/stepping/shuttle/demuxer behavior.

## Mac still has to check

- [ ] Steps from [docs/PR_TEST_CHECKLIST.md](../docs/PR_TEST_CHECKLIST.md) that this PR can affect

## Not in this PR

-
