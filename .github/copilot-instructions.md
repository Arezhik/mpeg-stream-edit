# MPEG Stream Edit

Apple Silicon macOS app that replaces MPEG Streamclip for one job: open MPEG-2, VOB, or TS and cut unwanted sections without re-encoding. Read [AGENTS.md](../AGENTS.md) before editing. Locked behavior is [docs/DESIGN-CONTRACTS.md](../docs/DESIGN-CONTRACTS.md). Test-first rules are [docs/TDD.md](../docs/TDD.md).

## Do not

- Pass commands through `/bin/sh -c`. Use a `[String]` argument array.
- Do not snap a mark onto a keyframe when it is set, and do not snap to the nearest keyframe. Marks stay on the chosen frame. While Preserve GOPs is off, only Cut extends In `.backward` and Out `.forward`. No keyframe in that direction leaves that edge.
- Put playback time back on the mpv source clock. Timeline time skips removed spans.
- Replace libmpv with AVPlayer.
- Make stream copy anything but the default. VideoToolbox is a fallback.
- Import AppKit, SwiftUI, or libmpv from `MediaCore` or `ProcessRunner`.
- Hand-edit `project.pbxproj`. Change `App/project.yml` and regenerate with XcodeGen. The project is gitignored.
- Commit real media fixtures.
- Install [tdd-guard](https://github.com/nizos/tdd-guard). It does not support XCTest. Follow [docs/TDD.md](../docs/TDD.md).
- Fix an issue other than the one you were given.
- Bump the version on a docs-only change.

## Do

- Write the XCTest first for any behavior change in `MediaCore`, `ProcessRunner`, or `PlayerBridge`. Run `scripts/tdd-xctest.sh` and confirm it fails before editing `Sources`. Grok's `.grok/hooks/tdd.json` denies that edit otherwise. Copilot's `.github/hooks/tdd.json` does the same.
- Run `swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors` when `swift` is on PATH.
- Run `scripts/check-tdd-tests.sh` before opening a PR.
- Keep types that cross actors `Sendable`.
- Say what a Mac still has to confirm. Arezhik merges only after that.

For seek, frame-step, GOP-step, shuttle, or demuxer changes, follow [docs/PLAYBACK-DIAGNOSTICS.md](../docs/PLAYBACK-DIAGNOSTICS.md): verify upstream ffmpeg/ffprobe/libmpv behavior, command return codes, live runtime logs, and separate proven defects from hypotheses. Pass `NavDiagnosticTests` and relevant navigation tests.

## Layout

- `Sources/MediaCore` — timeline, marks, export plan.
- `Sources/ProcessRunner` — ffprobe, ffmpeg, batch queue.
- `Sources/PlayerBridge` — playback, transport, scrubber, export UI state.
- `Sources/CMPV` — libmpv C shim.
- `App/` — SwiftUI shell only.
- `Tests/` — `MediaCoreTests`, `ProcessRunnerTests`, `PlayerBridgeTests`.

## Hooks

Copilot uses `.github/hooks/tdd.json` (same gate as Grok's `.grok/hooks/tdd.json`). It calls `scripts/tdd_guard.py` with `TDD_GUARD_FORMAT=copilot`. Trust the repository folder so the hooks run.
