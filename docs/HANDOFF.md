# Handoff

Read this, `AGENTS.md`, and `docs/DESIGN-CONTRACTS.md` before editing. Do not rebuild Phases 1–3.

Repo: https://github.com/Arezhik/mpeg-stream-edit
HEAD when this was written: `98eccd0` on `main`.

## Product

Native macOS Apple Silicon app that replaces MPEG Streamclip for one job: open an MPEG-2, VOB, or TS file and remove unwanted sections without re-encoding. Stream copy is the default. VideoToolbox is a fallback only. No timeline compositing, transitions, or color grading.

The friend who asked for this still uses the old app weekly because every other MPEG-2 tool only converts. Lossless cuts that keep the audio are the product.

## What is already done

Phase 1, edit model, rebuilt in `5b6b7e8`. `Sources/MediaCore/Models.swift` and `CommandBuilder.swift`.

- Timeline time is the concatenation of kept spans. `EditSegment.inPoint` and `outPoint` are source times.
- `ProjectTimeline.remove(from:to:)` and `keep(from:to:)` take timeline time and work across more than one file.
- `MediaAsset.snap(_:direction:fps:)` is directional. In is `.backward`, Out is `.forward`. No keyframe in that direction leaves the mark where it is. Do not snap to the nearest keyframe.
- `point(at:)` returns `TimelinePoint` (`sourceURL`, `sourceTime`, `timelineTime`).
- `CommandBuilder.plan(timeline:preset:outputPath:streams:scratchDirectory:)` is the export. Presets: `losslessTrim`, `losslessJoin`, `demux`, `videotoolboxTranscode(deinterlace:)`.
- Copy mode cuts each span with `-ss` before `-i` and `-t`, writes MPEG-TS pieces, then concatenates the files. Concat `inpoint` is not used.
- Maps are `-map 0:v -map 0:a?` unless `selectedStreamIndices` is set.
- Demux writes elementary files (`video.m2v`, `audio.ac3`). It does not invent `video.mp4`.
- Overwriting a source throws `ExportError.overwritesSource`. Timestamp repair is on by default (`fixTimecodeBreaks`).
- A single kept span is one ffmpeg step. More than one span needs `scratchDirectory`.

Phase 2, probe and runner, rebuilt in `98eccd0`. `Sources/ProcessRunner/`.

- `ToolLocator.locate()` checks the app bundle `Resources/bin`, then Homebrew (`/opt/homebrew/bin`), then `/usr/local/bin`. `/usr/bin` is only a last resort.
- `FFprobeService(executable:).probe(path:)` returns a `MediaAsset`. Metadata failure throws. A failed or empty keyframe index becomes `keyframes: []` and is not an error. `probeKeyframes` tries packet PTS, then `best_effort_timestamp_time`.
- Absurd `r_frame_rate` values such as `90000/1` are rejected. `avg_frame_rate` is used when it is between 1 and 120.
- `FFmpegRunner(executable:).start(plan:totalDuration:)` returns an `ExportSession` with a progress stream and `value()`. It writes `concatFile` and creates output folders before each step. Arguments are an array. No shell.
- Progress is `-progress pipe:1`. Unknown duration stays at 0 until the step ends. Updates are gated to 10 Hz except the final mark.
- Non-zero exit is `RunnerError.failed(step:status:message:)` and the message is stderr. Cancel is SIGTERM, then SIGKILL after 2 seconds.

Phase 3, player, is in `Sources/PlayerBridge/`. It was reviewed after Phases 1 and 2 and does not need a rewrite.

- libmpv software frames (`bgr0`) into a `CAMetalLayer`. Letterboxed. Not AVPlayer.
- JKL shuttle at 1, 2, 4, 8. Opposite direction restarts at 1x. K and Space pause. Arrows step or jump. F toggles fullscreen. Click the picture to seek. Drop a file to open.
- Damage banner: "Broken timestamps. Playback continues." A file that never produces a frame is unsupported.
- Window is 960×640, minimum 720×480. Transport bar is 44 pt. Black viewport.
- `PlayerModel` is `@MainActor` and `@Observable`. Its `time` and `seek(fraction:)` are mpv source time, not timeline time.
- Keys are swallowed in `PlayerScreen.swift` by `KeyTarget`. J, K, L, Space, arrows, Home, End, and F are taken. I, O, and Delete are free.

## Do not redo

- Do not snap In and Out both to the nearest keyframe.
- Do not export only the first kept segment, and do not drop audio.
- Do not call `/usr/bin/ffmpeg` or pass the command through `/bin/sh`.
- Do not treat a finished progress stream as success. Check the exit status.
- Do not replace the player with AVPlayer.

## Next work: Phase 4, timeline and marks

This is the feature that removes a section. Phase 5 (export sheet and batch) comes after marks exist. Export without marks only saves the whole file.

Build:

- A scrubber between the picture and the 44 pt transport bar. Keyframe ticks from `MediaAsset.keyframes`. An empty index still shows a plain scrubber.
- Draggable In and Out handles. Snap on release only: In uses `.backward`, Out uses `.forward`. Show how many frames the mark moved when it moved.
- The selected span stays visible. I sets In, O sets Out, Delete removes that timeline range via `ProjectTimeline.remove(from:to:)`.
- On open, resolve tools with `ToolLocator` and probe off the main actor. Store the asset and a `ProjectTimeline.whole(url:duration:)`. If the probe fails, leave the player up and use mpv's duration. Prefer the probed frame rate when mpv reports a rate outside 1…120.
- Playback and the timecode must use timeline time. Convert with `point(at:)`, then seek mpv to `sourceTime`. When the playhead crosses a removed span, jump to the next kept source time. If `sourceURL` changes, load that file.
- `PlayerBridge` currently depends only on `CMPV`. `App/project.yml` only links the `PlayerBridge` product. Add `MediaCore` and `ProcessRunner` where the timeline needs them. Keep `MediaCore` and `ProcessRunner` free of AppKit, SwiftUI, and libmpv.

## After that: Phase 5, export and batch

- Save sheet: Lossless Trim, Join, Demux, VideoToolbox. Default is stream copy. Show `ExportPlan.warning` before a copy into `.mp4`, `.m4v`, or `.mov`.
- Run `ExportSession`. Block a destination that would throw `ExportError.overwritesSource`. Progress UI at 10 Hz or slower. Cancel stops the session.
- Then a folder drop queue, one or two copy jobs at a time.

## Rules that still bind

- Swift 6, strict concurrency, warnings as errors.
- `Sendable` models across actors. The player already uses `MainBox` and `KeyTarget` (`nonisolated(unsafe)` weak refs plus `MainActor.assumeIsolated`) so key and drop callbacks do not capture `PlayerModel` directly. Follow that pattern.
- No Mac App Store sandbox. Distribution is a Developer ID notarized DMG. Bundle id `com.arezhik.MPEGStreamEdit`. macOS 14.
- One milestone at a time. Arezhik runs `swift test` on a Mac before calling it done. This environment has no Swift toolchain, so a green local claim is not a substitute.

```bash
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
cd App && xcodegen generate && open MPEGStreamEdit.xcodeproj
```

`brew install mpv` is required for `libmpv.2.dylib`. ffmpeg and ffprobe are resolved at runtime and are not in the repo yet. Put the arm64 binaries in `App/Resources/bin/` when packaging.
