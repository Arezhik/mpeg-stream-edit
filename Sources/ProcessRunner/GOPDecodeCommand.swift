import Foundation

/// ffmpeg 7.1 `-copyts` on a synthetic MPEG-2 program stream and a TS (`-output_ts_offset`), verified with `/usr/bin/ffmpeg`:
///
/// Input `-ss` is seconds from the start of the file (the rebased app clock), not an absolute PTS.
/// With `-copyts`, the output `-ss` is an absolute original PTS and the output `-t` is a duration on that
/// original clock. Putting both seeks on the app clock while the file's PTS is offset makes `-t` look like
/// an end that has already passed: raw output is empty and showinfo still prints a few frames.
///
/// Seeking the input only as far back as the padded start still lands on the next keyframe and drops the
/// leading pad frame, so the input seek uses a one-second preroll. `-copyts` keeps the original `pts_time`.
/// Showinfo also prints preroll frames decoded before the output seek. Pair raw planes with the showinfo
/// lines whose original PTS is in `[trimOffset, trimOffset + duration)`, rebase by the container start the
/// same way keyframes are rebased, then drop the one-frame pad on each side of the requested window.
enum GOPDecodeCommand {
    /// How far before the padded window the input seek starts, so the previous keyframe is available.
    static let inputPreroll: TimeInterval = 1

    static func paddedWindow(
        start: TimeInterval,
        end: TimeInterval,
        fps: Double,
        demuxerStartTime: TimeInterval
    ) -> GOPDecodeWindow {
        let frame = 1 / rate(fps)
        let requestedStart = min(start, end)
        let requestedEnd = max(start, end)
        let paddedStart = max(0, requestedStart - frame)
        let paddedEnd = requestedEnd + frame
        let origin = (demuxerStartTime.isFinite && demuxerStartTime > 0.001) ? demuxerStartTime : 0
        return GOPDecodeWindow(
            requestedStart: requestedStart,
            requestedEnd: requestedEnd,
            paddedStart: paddedStart,
            paddedEnd: paddedEnd,
            seekPrerollStart: max(0, paddedStart - inputPreroll),
            trimOffset: paddedStart + origin,
            paddedWindowDuration: paddedEnd - paddedStart,
            frameDuration: frame
        )
    }

    static func arguments(
        filePath: String,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        fps: Double,
        isInterlaced: Bool,
        demuxerStartTime: TimeInterval
    ) -> [String] {
        let window = paddedWindow(
            start: windowStart,
            end: windowEnd,
            fps: fps,
            demuxerStartTime: demuxerStartTime
        )
        let filter = isInterlaced ? "bwdif=mode=send_frame,showinfo" : "showinfo"
        return [
            "-hide_banner", "-nostdin",
            "-ss", stamp(window.seekPrerollStart),
            "-i", filePath,
            "-ss", stamp(window.trimOffset),
            "-t", stamp(window.paddedWindowDuration),
            "-copyts",
            "-map", "0:v:0",
            "-vf", filter,
            "-pix_fmt", "bgr0",
            "-f", "rawvideo",
            "pipe:1",
        ]
    }

    /// `pts_time:` tokens from an ffmpeg showinfo line. Non-numeric tokens are ignored.
    static func showinfoPTS(from stderr: String) -> [TimeInterval] {
        var times: [TimeInterval] = []
        var rest = stderr[...]
        while let range = rest.range(of: "pts_time:") {
            var cursor = rest[range.upperBound...]
            while let first = cursor.first, first.isWhitespace {
                cursor = cursor.dropFirst()
            }
            var token = ""
            for character in cursor {
                if character.isWhitespace || character == "," || character == "]" { break }
                token.append(character)
            }
            if let value = Double(token), value.isFinite {
                times.append(value)
            }
            rest = cursor
        }
        return times
    }

    /// Subtract the container start once, the same rule as `ProbeDecode.rebasedKeyframeTimes`, without dropping samples.
    static func reconcile(ptsTimes: [TimeInterval], demuxerStartTime: TimeInterval?) -> [TimeInterval] {
        let offset = ProbeDecode.appliedRebaseOffset(raw: ptsTimes, startTime: demuxerStartTime)
        return ptsTimes.map { time in
            var value = time - offset
            if value < 0, value > -0.05 { value = 0 }
            return value
        }
    }

    /// Drop the one-frame pad on each side. The end is exclusive. A zero-length window keeps the single sample.
    static func trimmedSourceTimes(
        _ times: [TimeInterval],
        requestedStart: TimeInterval,
        requestedEnd: TimeInterval
    ) -> [TimeInterval] {
        let sliver = 0.0005
        if abs(requestedEnd - requestedStart) <= sliver {
            return times.filter { abs($0 - requestedStart) <= sliver }
        }
        return times.filter { $0 >= requestedStart - sliver && $0 < requestedEnd - sliver }
    }

    static func rate(_ fps: Double) -> Double {
        fps > 1 ? fps : 30
    }

    static func stamp(_ time: TimeInterval) -> String {
        String(format: "%.6f", time)
    }
}

struct GOPDecodeWindow: Equatable, Sendable {
    var requestedStart: TimeInterval
    var requestedEnd: TimeInterval
    var paddedStart: TimeInterval
    var paddedEnd: TimeInterval
    var seekPrerollStart: TimeInterval
    var trimOffset: TimeInterval
    var paddedWindowDuration: TimeInterval
    var frameDuration: TimeInterval
}
