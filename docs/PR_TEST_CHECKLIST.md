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
| I sets In and snaps backward to a keyframe. O sets Out and snaps forward. A mark with no keyframe in that direction does not move. | |
| Delete removes that span. Playback skips it and does not pause. Audio is still there. | |
| Export… Lossless Trim writes a file that is not the source. Cancel stops ffmpeg. | |
| Batch on a folder writes `name.cut.ext` beside each file and does not overwrite the source. | |

PlayerBridge clock tests can pass while the picture still sticks. If Left, Up, or Down is in the PR, watch the picture, not only the timecode.
