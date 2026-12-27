# mpeg-stream-edit

Native macOS (Apple Silicon) replacement for MPEG Streamclip.
Simple lossless editor for removing unwanted sections from MPEG-2 / VOB / TS streams.
Read this before the first change. Product history is in [docs/HANDOFF.md](docs/HANDOFF.md). Locked behavior is in [docs/DESIGN-CONTRACTS.md](docs/DESIGN-CONTRACTS.md). Test-first rules are in [docs/TDD.md](docs/TDD.md).

## Where code goes

- Apple Silicon app, minimum macOS 14.0, bundle id `com.arezhik.MPEGStreamEdit`. Direct distribution (Developer ID + notarized). No Mac App Store sandbox.
- Swift package `StreamclipModern` (`Package.swift`) holds the logic. The thin SwiftUI app is `App/` (`App/project.yml`, scheme `MPEGStreamEdit`). Generate the Xcode project with XcodeGen. Do not commit `*.xcodeproj` (it is gitignored). Never hand-edit `project.pbxproj`.
- `MediaCore` — timeline, marks, EDL, `CommandBuilder`. No AppKit, SwiftUI, or libmpv.
- `ProcessRunner` — ffprobe, ffmpeg, export queue. No AppKit, SwiftUI, or libmpv. Depends on MediaCore.
- `PlayerBridge` — libmpv playback, transport, timeline scrubber, export sheet. Depends on `CMPV`, MediaCore, and ProcessRunner.
- `CMPV` — C shim that `dlopen`s libmpv. Keep it thin.
- `App/` — window, menus, and wiring only. Move anything testable into the package.
- `swift test` must stay runnable on Linux. If Apple-only code is required, keep it in `App/` or behind `#if canImport(...)` with a Linux-testable path.

## Where you run

- You are often on Linux. Do not install or upgrade Swift. If `swift` is on PATH, run the commands below before you open a PR. If it is not, say so. Do not pretend the tests ran.
- You cannot run the app, `xcodebuild`, or libmpv playback here. Say which checks ran on Linux and which only a Mac can cover.
- Arezhik tests on a Mac before merge. CI and `swift test` are not approval.
- Mac SwiftPM tests that live in an iCloud-synced folder should use a scratch path outside that folder if codesign rejects the test bundle. Xcode Run is not affected.

## Locked rules

- Swift 6 strict concurrency and warnings-as-errors. Pass both flags on every `swift test` and `swift build`.
- Never pass a command through `/bin/sh -c`. Arguments are `[String]` to `Process`.
- Types that cross actor boundaries are `Sendable`.
- Stream copy (`-c copy`) is the default. VideoToolbox is a fallback only. No forced conversion.
- In snaps `.backward`. Out snaps `.forward`. No keyframe in that direction leaves the mark. Do not snap to the nearest keyframe.
- Timeline time is the concatenation of kept spans. `PlayerModel.time` is timeline time, not the mpv source clock. Removed spans are not part of the timeline.
- Do not replace the player with AVPlayer.
- Bundled arm64 `ffmpeg` / `ffprobe` live in `App/Resources/bin/` (gitignored). `ToolLocator` checks the bundle, then Homebrew, then `/usr/local/bin`. `/usr/bin` is a last resort.
- One issue per PR when you can. Do not fix neighboring bugs in the same PR. Note them instead.
- Do not redo Phases 1–5. The "Do not redo" list in [docs/HANDOFF.md](docs/HANDOFF.md) still applies.
- SemVer tags are `vX.Y.Z`. Docs-only and CI-only PRs do not bump. Do not edit the version by hand.

## Tests first

Behavior changes in `MediaCore`, `ProcessRunner`, or `PlayerBridge` are test-first. The steps and the reason [tdd-guard](https://github.com/nizos/tdd-guard) is not installed are in [docs/TDD.md](docs/TDD.md).

1. Add or change an XCTest that names the input and the expected result. Use a small generated fixture. Do not commit real media.
2. Run that test and confirm it fails for the reason you expect.
3. Write the smallest code that makes it pass. Then refactor without changing the result.
4. Run the full strict `swift test`.

`scripts/check-tdd-tests.sh` fails a change that edits `Sources/**/*.swift` without also editing `Tests/**/*.swift`. A real exception needs `TDD-exception:` in the commit message. App-only files under `App/` are outside that check; still move testable decisions into the package.

## Tests

```bash
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
scripts/check-tdd-tests.sh
```

After clone, point Git at the committed hook once: `git config core.hooksPath .githooks`

## This project

- Repo `Arezhik/mpeg-stream-edit`. Version 0.1.0 (build 1) until a version script exists.
- Package products: `MediaCore`, `ProcessRunner`, `PlayerBridge`. Tests: `MediaCoreTests`, `ProcessRunnerTests`, `PlayerBridgeTests`.
- Scope: [SPEC.md](SPEC.md). Mac sheet: [docs/PR_TEST_CHECKLIST.md](docs/PR_TEST_CHECKLIST.md).
- Packaging: `scripts/package-app.sh` writes `dist/MPEGStreamEdit-<version>-arm64.zip`. Default minimum OS is 14.0.

## GitHub issue and comment format

When creating or rewriting a GitHub issue, keep the original human description at the top and add this block. Comments that triage or propose a fix stay under 15 lines.

### Issue spec

```markdown
## Agent Spec
### Goal
<1–2 sentences: exact behavioral change>

### Rules & Logic
- <Deterministic rule or edge case>

### UI / UX
- <Control, label, default, placement — or "None">

### Test Cases (Input -> Expected)
- `<Input>` -> `<Expected result>`

### Constraints
- <What must NOT change>
```

### Research or triage comments

- **Relevant Files:** `path/File.swift` (`Symbol`)
- **Findings:** <1–3 bullets>
- **Proposed Approach:** <2–4 bullets>
- **Open Questions:** <bullets, or "None">
