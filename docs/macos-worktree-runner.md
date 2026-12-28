# macOS dedicated-worktree xcodebuild runner

`scripts/verify-macos-worktree.sh` runs one targeted `xcodebuild test` from a detached git worktree so the primary checkout stays clean.

## Requirements (local Apple Silicon Mac)

- Xcode 27.1 selected via `xcode-select`
- XcodeGen (`brew install xcodegen`)
- Homebrew `ffmpeg`
- Accessibility permission for XCUITest

## Usage

```bash
./scripts/verify-macos-worktree.sh MPEGStreamEditUITests/SmokeTest
./scripts/verify-macos-worktree.sh --help
```

Default worktree: `../mpeg-stream-edit-agent-worktree` (`MF_WORKTREE`).  
Derived data: `/tmp/mse-agent-derived-data` (`MF_DERIVED_DATA`).

Aborts if the worktree is dirty. Fetches in the primary clone, then `git checkout --detach` only inside the worktree.

On Linux the script exits 1 immediately (no worktree is created).

## Offline or asleep Mac

Push the branch and use GitHub-hosted macOS CI. Do not document `pmset`, SSH, or Tailscale. Do not register a self-hosted runner.
