# Test-first development

Behavior changes in `MediaCore`, `ProcessRunner`, and `PlayerBridge` start from a failing XCTest. The test is the spec. Implementation is the smallest change that makes that test pass.

## Do not install tdd-guard

[nizos/tdd-guard](https://github.com/nizos/tdd-guard) is a Claude Code plugin. It blocks an agent that writes implementation before a failing test, but only for Vitest, Jest, Storybook, pytest, PHPUnit, Go, Cargo, RSpec, and Minitest. It has no XCTest reporter, and this repo is not edited inside Claude Code.

Do not add that plugin, a Node sidecar, or a fake Swift reporter to imitate it. The enforcement this repo can actually run is below.

## The cycle

1. Write or change one XCTest. Name the input and the expected result in the test name or a comment on the assertion.
2. Run that test. It must fail because the behavior is missing or wrong, not because the test does not compile. Record the failing assertion in the PR.
3. Change production code until that test passes. Do not add behavior the test does not ask for.
4. Refactor only while the test stays green.
5. Run the full strict suite:

```bash
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

A bug fix is not done without a test that fails on the old code and passes on the new code. If the bug is Mac-only (a real picture, libmpv, or a window), still add the Linux-runnable decision test (clock, snap, command array, hold). Say in the PR which part a Mac still has to confirm. The Mac steps are [PR_TEST_CHECKLIST.md](PR_TEST_CHECKLIST.md).

Use small generated fixtures. Do not commit real MPEG-2, VOB, or TS files.

## The check

`scripts/check-tdd-tests.sh` is the stand-in for an agent hook. It does not prove the test ran red first. It only stops a source change that ships with no test change.

- A diff that edits `Sources/**/*.swift` must also edit `Tests/**/*.swift`.
- `App/**` and docs are not part of the check.
- With no arguments it compares the merge-base with `origin/main` to `HEAD` (a pull request).
- `--staged` checks the index (what `commit-msg` sees).

Skip only when the commit message contains a line `TDD-exception:` plus the reason. Use that for generated project files, comments, or a C shim change that no Linux test can observe. Do not use it to skip a behavior change.

Install the hook once per clone:

```bash
git config core.hooksPath .githooks
```

`.githooks/commit-msg` runs `scripts/check-tdd-tests.sh --staged` with the commit message Git is about to record. A non-zero exit aborts the commit. `git commit --no-verify` skips it.
