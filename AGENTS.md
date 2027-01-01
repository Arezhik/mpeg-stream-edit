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
- When editing `#if os(macOS)` files on Linux, manually verify every import, argument label, and enum switch against the target type's definition—Linux does not type-check those blocks.

## Where you run

- You are often on Linux. Do not install or upgrade Swift. If `swift` is on PATH, run the commands below before you open a PR. If it is not, say so. Do not pretend the tests ran.
- You cannot run the app, `xcodebuild`, or libmpv playback here. Say which checks ran on Linux and which only a Mac can cover.
- Arezhik tests on a Mac before merge. CI and `swift test` are not approval.
- Mac SwiftPM tests that live in an iCloud-synced folder should use a scratch path outside that folder if codesign rejects the test bundle. Xcode Run is not affected.

## Locked rules

- Swift 6 strict concurrency and warnings-as-errors. Pass both flags on every `swift test` and `swift build`.
- Never pass a command through `/bin/sh -c`. Arguments are `[String]` to `Process`.
- Types that cross actor boundaries are `Sendable`.
- Use copy helpers (e.g. `MediaAsset.replacingKeyframes(_:)`) instead of re-calling multi-field initializers that can silently reset defaulted properties.
- Stream copy (`-c copy`) is the default. VideoToolbox is a fallback only. No forced conversion.
- Marks stay on the chosen frame. While Preserve GOPs is off, Cut extends In backward and Out forward to a keyframe. No keyframe in that direction leaves that edge. Do not snap to the nearest keyframe.
- Timeline time is the concatenation of kept spans. `PlayerModel.time` is timeline time, not the mpv source clock. Removed spans are not part of the timeline.
- Do not replace the player with AVPlayer.
- Bundled arm64 `ffmpeg` / `ffprobe` live in `App/Resources/bin/` (gitignored). `ToolLocator` checks the bundle, then Homebrew, then `/usr/local/bin`. `/usr/bin` is a last resort.
- One issue per PR when you can. Do not fix neighboring bugs in the same PR. Note them instead.
- Do not redo Phases 1–5. The "Do not redo" list in [docs/HANDOFF.md](docs/HANDOFF.md) still applies.
- SemVer tags are `vX.Y.Z`. Docs-only and CI-only PRs do not bump. Do not edit the version by hand.

## Tests first

Behavior changes in `MediaCore`, `ProcessRunner`, or `PlayerBridge` are test-first (XCTest or Swift Testing). The Grok hook and the reason [tdd-guard](https://github.com/nizos/tdd-guard) is not installed are in [docs/TDD.md](docs/TDD.md).

1. Add or change an XCTest. Use a small generated fixture. Do not commit real media.
2. Run `scripts/tdd-xctest.sh`. It must fail because the behavior is missing.
   - For new types, do not create throwaway stub files under `Tests/`; let the failing test or compile-error red in `Tests/` record red.
3. Edit `Sources` only after that. `.grok/hooks/tdd.json` denies the edit otherwise.
4. Run `scripts/tdd-xctest.sh` with no `--filter` until it is green.

`scripts/check-tdd-tests.sh` fails a change that edits `Sources/**/*.swift` without also editing `Tests/**/*.swift`. A real exception needs `TDD-exception:` in the commit message. `App/` is outside that check. Move testable decisions into the package.

## Playback and seeking changes

Before proposing or implementing a seek, frame-step, GOP-step, shuttle, or demuxer fix, read [docs/PLAYBACK-DIAGNOSTICS.md](docs/PLAYBACK-DIAGNOSTICS.md). Check upstream ffmpeg, ffprobe, and libmpv behavior; verify command return codes and live logs such as `time-pos`, `demuxer-start-time`, mpv prefixes, and render/update flags; and separate code-proven defects from runtime hypotheses. A PR in this area must pass `NavDiagnosticTests` and the relevant navigation tests.

## Tests

```bash
scripts/tdd-xctest.sh
swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
scripts/check-tdd-tests.sh
python3 scripts/tdd_guard.py self-test
```

After clone: `git config core.hooksPath .githooks`. Trust this folder once in Grok so `.grok/hooks/tdd.json` runs.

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
