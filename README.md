# MPEG Stream Edit

Native macOS Apple Silicon replacement for MPEG Streamclip.

## What it does
Simple lossless editor for MPEG-2, VOB, and TS streams. Marks stay on the chosen frame. While Preserve GOPs is off, a cut extends In backward and Out forward. Stream copy by default. No forced re-encoding.

## Why
Existing MPEG-2 tools only convert formats. This one edits the stream in place, like the original Streamclip.

## Tech
- Swift 6, SwiftUI + AppKit
- libmpv for playback (VideoToolbox decode, drawn into a Metal layer)
- Bundled arm64 ffmpeg/ffprobe
- Direct distribution (not Mac App Store)

## Status
The edit model plans every kept segment, keeps audio, and leaves In and Out on the chosen frame. While Preserve GOPs is off, a cut extends In backward and Out forward, never to the nearest keyframe. The runner uses a bundled or Homebrew ffmpeg, returns the real exit status, and cancels with SIGTERM then SIGKILL. The player is in the tree: JKL shuttle, frame step, click-to-seek, and a Metal viewport. The timeline sits under the picture: keyframe ticks, In and Out marks that stay where you put them, and ⌘X to cut that span out to the GOP edges. Delete and Forward Delete do not cut. Playback time is the kept timeline, so a removed section is skipped. Export… writes that timeline with stream copy by default. A folder drop runs one or two of those copies at a time.

## Run on a Mac
Install libmpv (`brew install mpv`) so `libmpv.2.dylib` is on the machine, then generate the Xcode project from `App/`:

```bash
cd App && xcodegen generate && open MPEGStreamEdit.xcodeproj
```

Core tests do not need the app window:

```bash
swift test
```

## Package a zip

`scripts/package-app.sh` builds the app, copies libmpv, ffmpeg, and ffprobe inside it, and writes `dist/MPEGStreamEdit-<version>-arm64.zip`. The default minimum OS is 14.0.

Homebrew on macOS 26 builds binaries that need macOS 26. The script refuses those. On that machine, stage Sonoma or Sequoia bottles (a `lib/` and `bin/` tree) and pass them in:

```bash
scripts/package-app.sh --min-macos 14.0 --deps-prefix /path/to/arm64_sonoma
```

After the copy, every bundled binary and dylib is checked. The build stops if any minimum OS is newer than `--min-macos`, or if any `/opt/homebrew` or `/usr/local` install name is left behind.

## Working on the code

[AGENTS.md](AGENTS.md) is the rule set. GitHub Copilot reads [.github/copilot-instructions.md](.github/copilot-instructions.md). Behavior changes are test-first ([docs/TDD.md](docs/TDD.md)). Grok Build enforces that from `.grok/hooks/tdd.json` once this folder is trusted. After clone:

```bash
git config core.hooksPath .githooks
```
