# Test-first development

Behavior changes in `MediaCore`, `ProcessRunner`, and `PlayerBridge` start from a failing XCTest or Swift Testing (`@Test`) case. The test is the spec. Implementation is the smallest change that makes that test pass.

## Where enforcement lives

It lives in this repo, not in a personal Grok config.

| Piece | Path | What it does |
| --- | --- | --- |
| Grok hook | `.grok/hooks/tdd.json` | Grok Build runs this when the project root is this repo |
| Copilot hook | `.github/hooks/tdd.json` | Copilot runs this when the project root is this repo |
| Gate | `scripts/tdd_guard.py` | Denies a `Sources/**/*.swift` edit unless XCTest is red |
| Test command | `scripts/tdd-xctest.sh` | Runs `swift test` and writes `.grok/tdd-state.json` |
| Commit backstop | `.githooks/commit-msg` | Rejects a commit that changes Sources Swift and not Tests |

Do not copy the hook into `~/.grok/hooks/`. A personal hook would apply to every repo and would drift from this one. The one Grok-side step is trust: project hooks do not run until this folder is trusted (`/hooks-trust`, or start Grok with `--trust`). Trust is recorded in `~/.grok/trusted_folders.toml`.

Grok loads `.grok/hooks/` from the session's project root. A session whose root is a different directory does not load this hook. Open `mpeg-stream-edit` itself.

[nizos/tdd-guard](https://github.com/nizos/tdd-guard) is not installed. It is a Claude Code plugin with no XCTest reporter. This hook speaks XCTest (`Test Case '-[...]` failed`, `Executed N tests, with M failures`) and Grok's hook JSON (`decision: deny` on `PreToolUse`, `decision: block` on `Stop`).

## What the hook refuses

`PreToolUse` on an edit or a shell write under `Sources/**/*.swift` is denied unless all of these are true:

- The last `scripts/tdd-xctest.sh` (or a `swift test` Grok already ran) printed an XCTest failure.
- The test tree is unchanged since that run.
- `Tests/**/*.swift` is actually dirty, so a pre-existing failure does not unlock production edits.

`App/**`, `CMPV` C files, and docs are not gated. Put testable decisions in the Swift package.

`Stop` refuses to end the turn while `Sources/**/*.swift` is dirty unless a full suite (no `--filter`, no `--skip`) passed and nothing has changed since that pass. A filtered pass is not green.

The hook does not run `swift test` itself. `PreToolUse` has a short timeout and fails open on a timeout, so the gate only reads the state file. That stays fast.

## The cycle

1. Change one XCTest. Name the input and the expected result.
2. Run `scripts/tdd-xctest.sh` (add `--filter Name` while you are still on red). It must fail because the behavior is missing, not because the test does not compile.
3. Edit `Sources`. The hook allows that only while the run above is still the current red.
4. Run `scripts/tdd-xctest.sh` with no filter until the suite is green. Then the turn may end.

A bug fix is not done without a test that fails on the old code and passes on the new code. If the bug is Mac-only (a picture, libmpv, or a window), still add the Linux-runnable decision test. Say what a Mac still has to confirm. The sheet is [PR_TEST_CHECKLIST.md](PR_TEST_CHECKLIST.md).

Use small generated fixtures. Do not commit real MPEG-2, VOB, or TS files.

## Limits

- A hook that crashes, times out, or is not trusted fails open. Grok will not block the edit. `Stop` is the second check, and after several blocks Grok ends the turn anyway.
- A Python or `sed` one-liner that writes `Sources` without `>` can slip past `PreToolUse`. The commit hook still requires a test file in the same commit.
- The gate cannot tell whether you implemented more than the failing test asked. It only enforces red, then green.

Swift Testing (`@Test`, `#expect`) is scored alongside XCTest. A run that executes 0 tests records neither Red nor Green. A compile error in `Sources/` or `Package.swift` (with no test failure and no `Tests/` error) does not advance the state. A Green suite still does not unlock `Sources` edits; production changes require a current Red from a dirty `Tests/` tree. See `scripts/tdd_guard.py` and `scripts/swift-outline.py`.
- `.grok/tdd-state.json` is local. Do not commit it.

Check the gate without Swift:

```bash
python3 scripts/tdd_guard.py self-test
```

## Commit backstop

`scripts/check-tdd-tests.sh` does not know whether the test failed first. It only rejects a diff that edits `Sources/**/*.swift` and not `Tests/**/*.swift`.

- With no arguments it compares the merge-base with `origin/main` to `HEAD`.
- `--staged` is what `.githooks/commit-msg` runs.

Skip only with a `TDD-exception:` line in the commit message, and only when no test can observe the change. Do not use it to skip a behavior change.

```bash
git config core.hooksPath .githooks
```

`git commit --no-verify` skips the commit hook. It does not disable the Grok hook.

## Copilot

The same gate runs for GitHub Copilot from `.github/hooks/tdd.json`. It invokes `scripts/tdd_guard.py` with `TDD_GUARD_FORMAT=copilot` so `preToolUse` returns `permissionDecision` JSON. `agentStop` uses the same `decision: block` shape as Grok's `Stop`. Shared state stays in `.grok/tdd-state.json`. Trust the folder in Copilot for project hooks to load.
