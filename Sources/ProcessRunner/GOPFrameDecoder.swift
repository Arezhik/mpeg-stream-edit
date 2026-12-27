import Foundation

/// One `bgr0` plane paired with the rebased source clock. PlayerBridge maps this onto `FrameBuffer`.
public struct RawVideoFrame: Equatable, Sendable {
    public var sourceTime: TimeInterval
    public var pixels: Data
    public var width: Int
    public var height: Int
    public var stride: Int

    public init(sourceTime: TimeInterval, pixels: Data, width: Int, height: Int, stride: Int) {
        self.sourceTime = sourceTime
        self.pixels = pixels
        self.width = width
        self.height = height
        self.stride = stride
    }
}

enum GOPDecodeError: Error, Equatable, Sendable {
    case failed(status: Int32, message: String)
    case truncated
}

public struct GOPFrameDecoder: Sendable {
    public var executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    /// Split stdout into `width * height * 4` planes, zip with showinfo `pts_time`, rebase, and drop the pad frames.
    static func pair(
        stdout: Data,
        stderr: String,
        width: Int,
        height: Int,
        demuxerStartTime: TimeInterval,
        requestedStart: TimeInterval,
        requestedEnd: TimeInterval
    ) -> [RawVideoFrame] {
        let plane = width * height * 4
        guard width > 0, height > 0, plane > 0 else { return [] }
        let times = GOPDecodeCommand.reconcile(
            ptsTimes: GOPDecodeCommand.showinfoPTS(from: stderr),
            demuxerStartTime: demuxerStartTime
        )
        let count = min(stdout.count / plane, times.count)
        var frames: [RawVideoFrame] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            let start = index * plane
            let pixels = stdout.subdata(in: start..<(start + plane))
            frames.append(RawVideoFrame(
                sourceTime: times[index],
                pixels: pixels,
                width: width,
                height: height,
                stride: width * 4
            ))
        }
        let kept = GOPDecodeCommand.trimmedSourceTimes(
            frames.map(\.sourceTime),
            requestedStart: requestedStart,
            requestedEnd: requestedEnd
        )
        var cursor = 0
        return frames.filter { frame in
            guard cursor < kept.count, frame.sourceTime == kept[cursor] else { return false }
            cursor += 1
            return true
        }
    }

    public func decode(
        filePath: String,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        fps: Double,
        width: Int,
        height: Int,
        isInterlaced: Bool,
        demuxerStartTime: TimeInterval
    ) async throws -> [RawVideoFrame] {
        let window = GOPDecodeCommand.paddedWindow(
            start: windowStart,
            end: windowEnd,
            fps: fps,
            demuxerStartTime: demuxerStartTime
        )
        let arguments = GOPDecodeCommand.arguments(
            filePath: filePath,
            windowStart: windowStart,
            windowEnd: windowEnd,
            fps: fps,
            isInterlaced: isInterlaced,
            demuxerStartTime: demuxerStartTime
        )
        let plane = max(width, 1) * max(height, 1) * 4
        let budget = Int((window.paddedWindowDuration * GOPDecodeCommand.rate(fps)).rounded(.up)) + 8
        let stdoutLimit = max(plane * max(budget, 32), 1920 * 1080 * 4 * 32)
        let box = ProcessBox()
        let output = try await withTaskCancellationHandler {
            try await box.runBinary(
                executable: executable,
                arguments: arguments,
                stdoutLimit: stdoutLimit,
                stderrLimit: 2_000_000
            )
        } onCancel: {
            box.cancel()
        }
        if Task.isCancelled { throw CancellationError() }
        if output.status != 0 {
            throw GOPDecodeError.failed(status: output.status, message: output.stderr)
        }
        if output.stdoutTruncated { throw GOPDecodeError.truncated }
        let original = GOPDecodeCommand.showinfoPTS(from: output.stderr)
        let inWindow = original.filter { time in
            time >= window.trimOffset - 0.0005
                && time < window.trimOffset + window.paddedWindowDuration - 0.0005
        }
        let stderr = inWindow.map { String(format: "pts_time:%.6f", $0) }.joined(separator: "\n")
        return Self.pair(
            stdout: output.stdout,
            stderr: stderr,
            width: width,
            height: height,
            demuxerStartTime: demuxerStartTime,
            requestedStart: window.requestedStart,
            requestedEnd: window.requestedEnd
        )
    }
}
