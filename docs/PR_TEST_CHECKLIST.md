# Mac test checklist

Linux `swift test` does not play a picture. Check only the rows this PR can affect. Say which ones you did not run.

Use a short MPEG-2 or TS you already have (the TiVo recording is the usual one). Do not commit it.

| Check | Pass |
| --- | --- |
| File opens. Picture appears. Timecode moves while playing. | |
| J plays backward, L forward, K or Space pauses. Rates stay 1, 2, 4, 8. Opposite direction starts at 1x again. | |
| Left shows the previous frame and stays there. Right shows the next frame. | |
| Up goes to the previous GOP, toward the start. Down goes to the next GOP. | |
| Click the picture seeks. Dragging the timeline follows the cursor. Release seeks once. | |
| I sets In on the chosen frame. O sets Out on the chosen frame. The playhead does not move. ⌘X, while Preserve GOPs is off, removes at least that span (In backward, Out forward). No keyframe in that direction leaves that edge. The Delete key does not. | |
| Edit ▸ Undo (⌘Z) names the last Mark In, Mark Out, or Cut. It restores that edit and then reads Undo, disabled. A second ⌘Z does nothing. There is no Redo. Dragging a mark disables Undo. Opening another file disables Undo. Play, scrub, and the CC toggle leave Undo available. | |
| ⌘X removes that span. Playback skips it and does not pause. Audio is still there. In a text field, and in Batch and Settings, ⌘X cuts text and does not cut the timeline. | |
| Export… Lossless Trim writes a file that is not the source. Cancel stops ffmpeg. | |
| Batch on a folder writes `name.cut.ext` beside each file and does not overwrite the source. | |

PlayerBridge clock tests can pass while the picture still sticks. If Left, Up, or Down is in the PR, watch the picture, not only the timecode.

For seek, frame-step, GOP-step, or shuttle PRs, also run `NavDiagnosticTests` and the relevant navigation tests, and attach or summarize runtime evidence for `time-pos`, `demuxer-start-time`, mpv log prefixes, and render/update flags. Do not describe a playback issue as fixed until the Mac view confirms the picture.
