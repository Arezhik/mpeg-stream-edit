# Playback and seeking diagnostic reference

## Known container and demuxer pitfalls

- MPEG-TS and TiVo streams can lack useful seek indexes. Do not infer a working seek table from container duration alone.
- Probe packets with PTS, but keep the exact keyframe source and timestamp units visible in diagnostics.
- Reconcile `ffprobe format.start_time` with libmpv's `demuxer-start-time`; they describe the same recording at different stages, not necessarily the first mpv timeline coordinate.
- `hr-seek-demuxer-offset` and seek demuxer behavior can make an apparent seek succeed while the frame cache or render remains stale.
- `hwdec=no` is diagnostic fallback behavior, not a default replacement for VideoToolbox. Investigate hardware-decoder flush stalls before changing decoder policy.
- The paused FFmpeg GOP-in-memory frame-cache fallback is separate from normal mpv seeking. A frame cache can move the visible frame even when source-clock position is not the playback timeline.

## Baseline architecture

Use `docs/DESIGN-CONTRACTS.md` for locked behavior and `docs/HANDOFF.md` for the phase map. PR #34 established the playback handoff and is the baseline for timeline-clock, libmpv, keyframe, and navigation interactions.

## Mandatory pre-fix checklist

Before changing seeking, frame stepping, GOP stepping, shuttle, or demuxer behavior:

1. Check the relevant ffmpeg, ffprobe, and libmpv source or manual behavior for the exact API/property being changed.
2. Capture command return codes and live runtime logs: `time-pos`, `demuxer-start-time`, mpv log messages, and render/update flags.
3. Separate code-proven defects from runtime hypotheses. Do not change playback logic based only on a symptom or one screenshot.
4. Use `NavDiagnosticTests` for navigation assertions and retain one reproducible Linux-runnable test for the root-cause rule.
5. Record what only a Mac can verify in `docs/PR_TEST_CHECKLIST.md`.

## Permanent navigation gate

Any PR touching seek, frame stepping, GOP stepping, or shuttle behavior must pass `NavDiagnosticTests` plus the relevant navigation tests in `Tests/PlayerBridgeTests/`. The diagnostic harness writes `nav-diag-test.log` and is not a substitute for observed mpv behavior on a Mac.
