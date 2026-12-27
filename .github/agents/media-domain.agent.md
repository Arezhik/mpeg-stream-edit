---
name: media-domain
description: Change probe, keyframes, lossless cuts, and export for MPEG-2, VOB, and TS.
---

# Media domain

## Formats

This app edits MPEG-2 program streams, VOB, and MPEG-TS. It does not composite, grade, or smart-render arbitrary GOPs.

- Keyframe times used for marks must be on the same clock as the player. Container `start_time` is not player time until something rebases it.
- In snaps backward. Out snaps forward. An empty keyframe list leaves the mark where the user put it.
- Export maps video and optional audio. Copy mode is `-ss` before `-i`, then `-t`, one MPEG-TS piece per span, then concat. Concat `inpoint` is not used.
- Demux writes elementary streams (`video.m2v`, `audio.ac3`). It does not invent `video.mp4`.
- A plan that would overwrite a source throws. Batch output is `name.cut.ext` beside the source.
- ffmpeg and ffprobe come from the app bundle, then Homebrew, then `/usr/local/bin`.

## How to work

- Walk one concrete timestamp example before changing snap, probe, or the export argument list.
- Assert the argument array in `ProcessRunnerTests` or `MediaCoreTests`. Do not shell out to a real ffmpeg in unit tests unless a test already does.
- Malformed probe output is an empty keyframe index or a thrown metadata error, not a successful guess.
- Follow [docs/TDD.md](../../docs/TDD.md) and [docs/DESIGN-CONTRACTS.md](../../docs/DESIGN-CONTRACTS.md).
