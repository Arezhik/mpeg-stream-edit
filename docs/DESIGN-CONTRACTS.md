# Design Contracts (for Grok Build)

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
Keyframe-aware timeline with In/Out handles that snap to nearest keyframe.

### UI / UX
- Horizontal scrubber with keyframe tick marks
- Draggable In/Out handles (snap on release)
- Selected range highlighted
- Keyboard: I set In, O set Out, Delete cut range

### Constraints
- Binary search on keyframe array
- Preview skips deleted segments

## Phase 5 — Export & Batch
### Goal
Single-file Save As (copy/demux/transcode) + folder drop batch queue.

### UI / UX
- Export sheet: Lossless Trim / Join / Demux / VideoToolbox
- Batch view: drag folder, progress per row (≤10 Hz), 1-2 concurrent copy jobs

### Constraints
- Default -c copy
- SIGTERM then SIGKILL on cancel
