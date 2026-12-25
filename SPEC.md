# SPEC.md

## Goal
Native Apple Silicon macOS app that replaces MPEG Streamclip for weekly use: load MPEG-2 / VOB / TS, scrub, mark In/Out on keyframes, cut unwanted sections, export with `-c copy`.

## v1.0 Must
- Instant keyboard-driven scrub (JKL)
- Keyframe-snapped lossless trim and multi-segment join
- Elementary stream demux
- Handle broken PTS/DTS / unindexed streams
- Batch queue for many files
- Off-main-thread probing and processing

## v1.0 Must Not
- Multi-track NLE compositing, transitions, color grading
- Smart-rendering of arbitrary GOPs
- Forced conversion as the default path

## Distribution
Developer ID signed + notarized DMG / GitHub Releases. No sandbox.
