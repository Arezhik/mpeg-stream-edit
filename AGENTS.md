# mpeg-stream-edit

Native macOS (Apple Silicon) replacement for MPEG Streamclip.
Simple lossless editor for removing unwanted sections from MPEG-2 / VOB / TS streams.
Read this before the first change.

## Core Priority
Primary use case is **simple lossless editing**:
- Instant scrub + keyframe-snapped removal of unwanted sections
- Stream copy only by default (`-c copy`)
- No forced conversion to modern codecs
- Transcoding (VideoToolbox) is secondary fallback only

## Layout
- `Package.swift` — MediaCore, ProcessRunner, PlayerBridge
- `Sources/MediaCore/` — domain models, EDL, CommandBuilder
- `Sources/ProcessRunner/` — FFprobeService, FFmpegRunner
- `Sources/PlayerBridge/` — libmpv interop
- `App/` — SwiftUI + AppKit app target
- `Tests/MediaCoreTests/`
- `AGENTS.md`, `SPEC.md`, `README.md`

## Locked rules
- Swift 6 strict concurrency + warnings-as-errors.
- Never pass commands through `/bin/sh -c`. Always `[String]` args to `Process`.
- Models crossing actor boundaries must be `Sendable`.
- Core logic (MediaCore, ProcessRunner) stays free of AppKit/SwiftUI/libmpv so `swift test` runs without UI.
- Bundled arm64 `ffmpeg`/`ffprobe` in `App/Resources/bin/`.
- Direct distribution (Developer ID + notarized). No Mac App Store sandbox.
- One PR per milestone. Green CI required. Arezhik tests on Mac before merge.

## Tests
```bash
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

## Versioning
SemVer via tags `vX.Y.Z`. Docs-only PRs do not bump.
