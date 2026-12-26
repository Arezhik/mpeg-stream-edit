import Foundation
import MediaCore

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
        let packets = try await run([
            "-v", "error", "-select_streams", "v:0", "-skip_frame", "nokey",
            "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0", path,
        ])
        let fromPackets = ProbeDecode.keyframeTimes(from: packets.stdout)
        if !fromPackets.isEmpty { return fromPackets }
        if ProbeDecode.sawKeyframeFlags(in: packets.stdout) { return [] }
        let frames = try await run([
            "-v", "error", "-select_streams", "v:0", "-skip_frame", "nokey",
            "-show_entries", "frame=best_effort_timestamp_time,key_frame", "-of", "csv=p=0", path,
        ])
        return ProbeDecode.keyframeTimes(from: frames.stdout)
    }

    /// Metadata is required. A broken index becomes an empty keyframe list so playback can still start.
    public func probe(path: String) async throws -> MediaAsset {
        let asset = try await probeMetadata(path: path)
        let keyframes: [TimeInterval]
        do {
            keyframes = try await probeKeyframes(path: path)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            keyframes = []
        }
        return MediaAsset(
            url: asset.url,
            formatName: asset.formatName,
            duration: asset.duration,
            bitrate: asset.bitrate,
            streams: asset.streams,
            keyframes: keyframes
        )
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
