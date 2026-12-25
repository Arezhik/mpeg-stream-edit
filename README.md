# MPEG Stream Edit

Native macOS Apple Silicon replacement for MPEG Streamclip.

## What it does
Simple lossless editor for MPEG-2, VOB, and TS streams. Remove unwanted sections with keyframe-snapped cuts. Stream copy by default. No forced re-encoding.

## Why
Existing MPEG-2 tools only convert formats. This one edits the stream in place, like the original Streamclip.

## Tech
- Swift 6, SwiftUI + AppKit
- libmpv for playback (VideoToolbox decode of legacy MPEG-2)
- Bundled arm64 ffmpeg/ffprobe
- Direct distribution (not Mac App Store)

## Status
Milestone 1 scaffolding in place. See `AGENTS.md` and `SPEC.md`.

## Build
```bash
swift test
swift build
```
