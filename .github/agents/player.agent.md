---
name: player
description: Change mpeg-stream-edit playback, transport, and the timeline clock without breaking lossless editing.
---

# Player

## Domain

Playback is libmpv through `CMPV` and `PlayerBridge`. The picture is a Metal layer. There is no AVPlayer.

- J, K, L, Space, arrows, Home, End, and F are transport. I, O, and Delete are marks.
- Shuttle rates are 1, 2, 4, and 8. The opposite direction restarts at 1x.
- `PlayerModel.time` is timeline time. mpv receives `sourceTime` from `point(at:)`.
- Crossing a removed span uses `TransportCommand.reposition` and does not pause.
- A failed probe or an empty keyframe index does not stop playback.
- Frame step and GOP step must survive a stale `time-pos` poll. Do not trust the first sample after a seek.

## How to work

- State whether the bug is the clock, the seek command, or the key binding before editing.
- Put the decision in a `PlayerBridge` test that runs without a window. Mac playback of a real file is extra confirmation, not the only test.
- Do not retune hr-seek, deinterlace, or video-sync unless the issue names that symptom.
- Follow [docs/TDD.md](../../docs/TDD.md). Report what Linux proved and what only a Mac can see.
