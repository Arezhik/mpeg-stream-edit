# Design Contracts (for Grok Build)

## Phase 1 — Edit model
Locked. The timeline and export sheet sit on this. Do not snap to the nearest keyframe, and do not export only the first kept segment.

- Timeline time is the concatenation of kept spans. `inPoint` / `outPoint` are source times.
- `remove(from:to:)` and `keep(from:to:)` take timeline time, including across two files.
- Marks stay on the chosen frame. While Preserve GOPs is off, Cut extends the removal: In backward and Out forward. If there is no keyframe in that direction, that edge stays. Do not snap to the nearest keyframe.
- `CommandBuilder.plan` is the export. Lossless trim and lossless join both export every span, video and audio.
- Copy mode cuts each span with `-ss` before `-i` and `-t`, writes MPEG-TS pieces, then concatenates those files. Concat `inpoint` is not used, because MPEG-2 is not intra-only.
- Demux writes elementary files (`video.m2v`, `audio.ac3`, and so on) into the chosen directory. It does not invent `video.mp4`.
- A plan that would overwrite a source path throws. Timestamp repair is on by default.

## Phase 2 — Probe and export runner
Locked.

- Resolve ffmpeg and ffprobe from the app bundle `Resources/bin`, then Homebrew, then `/usr/local`. Do not assume `/usr/bin`.
- Run `ExportPlan` steps in order. Write `concatFile` and create the output folder before each step.
- Arguments stay an array. No shell.
- Progress comes from `-progress pipe:1`. Unknown duration stays at 0 until the step ends. Updates are limited to 10 Hz, except the final mark.
- A non-zero exit fails the job and keeps stderr. Cancel sends SIGTERM, then SIGKILL after 2 seconds.
- Keyframe probe tries packet PTS, then best-effort frame time. An empty index is not an error. A crashed metadata probe is.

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
- Draggable In/Out handles stay on the chosen frame, including on release. While Preserve GOPs is off, Cut extends In backward and Out forward
- Selected range highlighted
- Keyboard: I set In, O set Out, ⌘X cuts that timeline range. Delete and Forward Delete do not

### Constraints
- Cut uses `MediaAsset.snap` through `cutBounds`. Do not use nearest-keyframe. Marks stay on the chosen frame
- Cut (⌘X) calls `ProjectTimeline.remove(from:to:)`. The Delete and Forward Delete keys do not
- Preview skips deleted segments via `point(at:)`
- `ProjectTimeline.placing` stores the chosen frame. `cutBounds` is the cut while Preserve GOPs is off. It calls `snapMark` (`MediaAsset.snap`, In `.backward`, Out `.forward`) and walks further in that direction if the keyframe sits in a removed span. No keyframe in that direction leaves that edge. Do not snap to the nearest keyframe.
- `PlayerModel.time` is timeline time. `ProjectTimeline.follow` turns an mpv source time into `.inside`, `.jump`, or `.ended`. A jump seeks with `TransportCommand.reposition` so the shuttle does not pause. `.ended` pauses.
- Probe with `ToolLocator` and `FFprobeService.probe` off the main actor. A failed probe leaves playback up and uses mpv's duration. An empty keyframe index is a plain scrubber.
- When mpv's frame rate is outside 1…120, use the probed video frame rate if that one is inside the range.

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
- The sheet and the batch window call `FFmpegRunner`. `PlayerModel` only hands over a copy of the timeline. It does not start ffmpeg.
- Show `ExportPlan.warning` and wait before a stream copy into `.mp4`, `.m4v`, or `.mov`.
- Pass `timeline.duration` as the total. More than one span supplies `scratchDirectory`.
- Batch jobs are whole-file lossless trims, one or two at a time, written beside the source as `name.cut.ext`.

## #71 Trim
Edit › Trim (⌘T) is non-destructive. It limits playback, navigation, editing, and export to the selection. Edit › Revert Trimming (⌥⌘R) clears every trim level and keeps cuts.

- Preserve GOPs off: Trim keeps at most the selection (inward snap). A mark already on a keyframe stays exact.
- Preserve GOPs on: Trim keeps at least the selection (outward snap), limited to the visible timeline. A mark already on a keyframe stays exact.
- Revert All Changes still restores the original timeline and clears trims. The export sheet's Lossless Trim preset is a separate action.
