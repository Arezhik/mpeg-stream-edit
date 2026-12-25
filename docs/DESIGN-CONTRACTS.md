# Design Contracts (for Grok Build)

## Phase 1 — Edit model
Locked. The timeline and export sheet sit on this. Do not snap to the nearest keyframe, and do not export only the first kept segment.

- Timeline time is the concatenation of kept spans. `inPoint` / `outPoint` are source times.
- `remove(from:to:)` and `keep(from:to:)` take timeline time, including across two files.
- In snaps `.backward`. Out snaps `.forward`. If there is no keyframe in that direction, the mark stays.
- `CommandBuilder.plan` is the export. Lossless trim and lossless join both export every span, video and audio.
- Copy mode cuts each span with `-ss` before `-i` and `-t`, writes MPEG-TS pieces, then concatenates those files. Concat `inpoint` is not used, because MPEG-2 is not intra-only.
- Demux writes elementary files (`video.m2v`, `audio.ac3`, and so on) into the chosen directory. It does not invent `video.mp4`.
- A plan that would overwrite a source path throws. Timestamp repair is on by default.

## Phase 3 — Player Viewport
### Goal
Embed libmpv in SwiftUI for hardware-accelerated MPEG-2/VOB/TS playback with JKL shuttle.

### UI / UX
- Full-width metal layer player
- Transport: J (reverse), K (pause), L (forward) at 1x/2x/4x
- Timecode display (current / duration)
- Click-to-seek on video

### Constraints
- Off main thread for all probe/index
- No AVPlayer (legacy MPEG-2 unsupported)

## Phase 4 — Timeline & Marks
### Goal
Keyframe-aware timeline with In/Out handles.

### UI / UX
- Horizontal scrubber with keyframe tick marks
- Draggable In/Out handles. In snaps backward, Out snaps forward, on release
- Selected range highlighted
- Keyboard: I set In, O set Out, Delete removes that timeline range

### Constraints
- Use `MediaAsset.snap`. Do not use nearest-keyframe
- Delete calls `ProjectTimeline.remove(from:to:)`
- Preview skips deleted segments via `point(at:)`

## Phase 5 — Export & Batch
### Goal
Single-file Save As (copy/demux/transcode) + folder drop batch queue.

### UI / UX
- Export sheet: Lossless Trim / Join / Demux / VideoToolbox
- Batch view: drag folder, progress per row (≤10 Hz), 1-2 concurrent copy jobs

### Constraints
- Run `ExportPlan` steps in order. Write `concatFile` before the step that reads it
- Default stream copy. VideoToolbox is the plan's encode step only
- Block a destination that `ExportError.overwritesSource` would reject
- SIGTERM then SIGKILL on cancel
