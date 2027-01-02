import Foundation
import MediaCore

public struct ProbeDiagnostics: Equatable, Sendable {
    public var formatName: String?
    public var formatStartTime: TimeInterval?
    public var formatDuration: TimeInterval?
    public var videoStartTime: TimeInterval?
    public var rFrameRate: String?
    public var avgFrameRate: String?
    public var videoCodec: String?
    public var videoFrameRate: Double?
    public var rawKeyframes: [TimeInterval]
    public var rebasedKeyframes: [TimeInterval]
    public var rebaseOffset: TimeInterval
    public var rebaseApplied: Bool
    public var ptsPresent: Bool
    public var dtsPresent: Bool
    public var ptsUsed: Bool
    public var dtsUsed: Bool
    public var timestampSource: String

    public var summary: String {
        func text(_ value: TimeInterval?) -> String {
            guard let value else { return "nil" }
            return String(format: "%.6f", value)
        }
        func head(_ times: [TimeInterval]) -> String {
            times.prefix(10).map { String(format: "%.6f", $0) }.joined(separator: ",")
        }
        return [
            "format_name=\(formatName ?? "nil")",
            "format.start_time=\(text(formatStartTime))",
            "format.duration=\(text(formatDuration))",
            "video.start_time=\(text(videoStartTime))",
            "r_frame_rate=\(rFrameRate ?? "nil")",
            "avg_frame_rate=\(avgFrameRate ?? "nil")",
            "codec_name=\(videoCodec ?? "nil")",
            "raw_count=\(rawKeyframes.count)",
            "rebased_count=\(rebasedKeyframes.count)",
            "rebase_offset=\(String(format: "%.6f", rebaseOffset))",
            "rebase_applied=\(rebaseApplied)",
            "pts_time_present=\(ptsPresent)",
            "pts_time_used=\(ptsUsed)",
            "pkt_dts_time_present=\(dtsPresent)",
            "pkt_dts_time_used=\(dtsUsed)",
            "timestamp_source=\(timestampSource)",
            "raw10=[\(head(rawKeyframes))]",
            "rebased10=[\(head(rebasedKeyframes))]",
        ].joined(separator: " ")
    }
}

public struct ProbeReport: Sendable {
    public var asset: MediaAsset
    public var diagnostics: ProbeDiagnostics
}

public struct FFprobeService: Sendable {
    public var executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    public func probeMetadata(path: String) async throws -> MediaAsset {
        let output = try await run([
            "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", path,
        ])
        return try ProbeDecode.asset(json: output.stdout, url: URL(fileURLWithPath: path))
    }

    /// True keyframes only. `-skip_frame nokey` does not filter MPEG-2 packets, so the `K` flag is required.
    public func probeKeyframes(path: String) async throws -> [TimeInterval] {
        try await readKeyframes(path: path).times
    }

    /// On-demand scan of the first video stream and the first audio stream.
    /// Each break keeps its stream label. A jump in both streams is listed twice.
    public func scanTimecodeBreaks(path: String) async throws -> [TimecodeBreak] {
        let video = try await run([
            "-v", "quiet", "-select_streams", "v:0",
            "-show_entries", "packet=pts_time,pos,flags",
            "-of", "csv=p=0", path,
        ])
        let videoBreaks = ProbeDecode.timecodeBreaks(from: video.stdout, stream: .video)
        let audioBreaks: [TimecodeBreak]
        do {
            let audio = try await run([
                "-v", "quiet", "-select_streams", "a:0",
                "-show_entries", "packet=pts_time,pos",
                "-of", "csv=p=0", path,
            ])
            audioBreaks = ProbeDecode.timecodeBreaks(from: audio.stdout, stream: .audio)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            audioBreaks = []
        }
        return videoBreaks + audioBreaks
    }

    /// Metadata is required. A broken index becomes an empty keyframe list so playback can still start.
    /// Keyframe PTS is rebased by `format.start_time` when the index is absolute (see `ProbeDecode`).
    public func probe(path: String) async throws -> MediaAsset {
        try await probeReport(path: path).asset
    }

    /// Same asset as `probe`, plus the fields the navigation log prints on open.
    public func probeReport(path: String) async throws -> ProbeReport {
        let listed = try await run([
            "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", path,
        ])
        let asset = try ProbeDecode.asset(json: listed.stdout, url: URL(fileURLWithPath: path))
        let start = ProbeDecode.startTime(fromJSON: listed.stdout)
        let facts = ProbeDecode.formatFacts(fromJSON: listed.stdout)
        var raw: [TimeInterval] = []
        var ptsPresent = false
        var dtsPresent = false
        var ptsUsed = false
        var dtsUsed = false
        var timestampSource = "none"
        let keyframes: [TimeInterval]
        do {
            let read = try await readKeyframes(path: path)
            raw = read.times
            ptsPresent = read.ptsPresent
            dtsPresent = read.dtsPresent
            timestampSource = read.source
            ptsUsed = read.source == "pts_time" && !read.times.isEmpty
            dtsUsed = false
            keyframes = ProbeDecode.rebasedKeyframeTimes(raw, startTime: start)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            keyframes = []
        }
        var timecodeBreaks: [TimecodeBreak] = []
        do {
            let packets = try await run([
                "-v", "quiet", "-select_streams", "v:0", "-show_entries",
                "packet=pts_time", "-of", "csv=p=0", path,
            ])
            timecodeBreaks = ProbeDecode.timecodeBreaks(from: packets.stdout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            timecodeBreaks = []
        }
        let offset = ProbeDecode.appliedRebaseOffset(raw: raw, startTime: start)
        let reported = MediaAsset(
            url: asset.url,
            formatName: asset.formatName,
            duration: asset.duration,
            bitrate: asset.bitrate,
            streams: asset.streams,
            keyframes: keyframes,
            isInterlaced: asset.isInterlaced,
            timecodeBreaks: timecodeBreaks
        )
        let diagnostics = ProbeDiagnostics(
            formatName: facts.formatName ?? asset.formatName,
            formatStartTime: facts.formatStartTime ?? start,
            formatDuration: facts.formatDuration ?? asset.duration,
            videoStartTime: facts.videoStartTime,
            rFrameRate: facts.rFrameRate,
            avgFrameRate: facts.avgFrameRate,
            videoCodec: facts.videoCodec,
            videoFrameRate: facts.videoFrameRate,
            rawKeyframes: raw,
            rebasedKeyframes: keyframes,
            rebaseOffset: offset,
            rebaseApplied: offset != 0,
            ptsPresent: ptsPresent,
            dtsPresent: dtsPresent,
            ptsUsed: ptsUsed,
            dtsUsed: dtsUsed,
            timestampSource: timestampSource
        )
        return ProbeReport(asset: reported, diagnostics: diagnostics)
    }

    private struct KeyframeRead {
        var times: [TimeInterval]
        var ptsPresent: Bool
        var dtsPresent: Bool
        var source: String
    }

    /// Index request stays `packet=pts_time,flags`. A second call is diagnostic only.
    private func readKeyframes(path: String) async throws -> KeyframeRead {
        // Most MPEG-2 key packets have no pts_time. Leaving them out makes
        // keyframeRowsLackTimestamps true, and the -skip_frame nokey frame
        // fallback then returns DTS-like times (0.84 s holes). Those times are
        // not display keyframes, so a lossless trim cuts mid-GOP and the VOB
        // muxer reports format.duration about 0.1 s under the video span
        // (9.376 s vs 9.48 s). +genpts fills the display PTS on the K packets.
        let packets = try await run([
            "-v", "error", "-fflags", "+genpts", "-select_streams", "v:0", "-skip_frame", "nokey",
            "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0", path,
        ])
        let clock = try await diagnosticClock(path: path)
        let fromPackets = ProbeDecode.keyframeTimes(from: packets.stdout)
        let incomplete = ProbeDecode.keyframeRowsLackTimestamps(packets.stdout)
        if !incomplete && (!fromPackets.isEmpty || ProbeDecode.sawKeyframeFlags(in: packets.stdout)) {
            return KeyframeRead(
                times: fromPackets,
                ptsPresent: clock.ptsPresent,
                dtsPresent: clock.dtsPresent,
                source: "pts_time"
            )
        }
        let frames = try await run([
            "-v", "error", "-select_streams", "v:0", "-skip_frame", "nokey",
            "-show_entries", "frame=best_effort_timestamp_time,key_frame", "-of", "csv=p=0", path,
        ])
        let frameTimes = ProbeDecode.keyframeTimes(from: frames.stdout)
        if incomplete && frameTimes.count > fromPackets.count {
            return KeyframeRead(
                times: frameTimes,
                ptsPresent: clock.ptsPresent,
                dtsPresent: clock.dtsPresent,
                source: "best_effort_timestamp_time"
            )
        }
        if !fromPackets.isEmpty || ProbeDecode.sawKeyframeFlags(in: packets.stdout) {
            return KeyframeRead(
                times: fromPackets,
                ptsPresent: clock.ptsPresent,
                dtsPresent: clock.dtsPresent,
                source: "pts_time"
            )
        }
        return KeyframeRead(
            times: frameTimes,
            ptsPresent: clock.ptsPresent,
            dtsPresent: clock.dtsPresent,
            source: frameTimes.isEmpty ? "none" : "best_effort_timestamp_time"
        )
    }

    /// Presence of `pts_time` and `pkt_dts_time`. Not used for the keyframe index.
    /// A failed call records both absent and does not fail the probe.
    private func diagnosticClock(path: String) async throws -> ProbeDecode.KeyframeClockFacts {
        do {
            let packets = try await run([
                "-v", "error", "-select_streams", "v:0", "-skip_frame", "nokey",
                "-show_entries", "packet=pts_time,pkt_dts_time,flags", "-of", "csv=p=0", path,
            ])
            return ProbeDecode.keyframeClockFacts(from: packets.stdout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return ProbeDecode.KeyframeClockFacts(ptsPresent: false, dtsPresent: false)
        }
    }

    private func run(_ arguments: [String]) async throws -> ProcessOutput {
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            let output = try await box.run(executable: executable, arguments: arguments)
            if Task.isCancelled { throw CancellationError() }
            if output.stdoutTruncated { throw ProbeError.invalidOutput }
            if output.status != 0 {
                throw ProbeError.failed(status: output.status, message: output.stderr)
            }
            return output
        } onCancel: {
            box.cancel()
        }
    }
}

public enum ProbeError: Error, Equatable, Sendable {
    case invalidOutput
    case invalidJSON
    case failed(status: Int32, message: String)
}
