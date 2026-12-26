import Foundation

public enum TransportKey: Equatable, Sendable {
    case j, k, l, space
    case stepBack, stepForward
    case gopBack, gopForward
    case jumpStart, jumpEnd
}

public enum TransportCommand: Equatable, Sendable {
    case pause
    case play(rate: Double)
    case seek(TimeInterval)
    /// Absolute seek that leaves pause and speed alone, so playback can skip a removed span.
    case reposition(TimeInterval)
    case frameStep(Int)
}

/// J/K/L shuttle. Same direction doubles through 1, 2, 4, 8.
/// The opposite direction restarts at 1x. K and a playing Space pause.
public struct PlaybackClock: Equatable, Sendable {
    public var time: TimeInterval
    public var duration: TimeInterval
    public var fps: Double
    public private(set) var rate: Double

    public init(time: TimeInterval = 0, duration: TimeInterval = 0, fps: Double = 29.97, rate: Double = 0) {
        self.time = time
        self.duration = duration
        self.fps = fps
        self.rate = rate
    }

    public var isPlaying: Bool { rate != 0 }

    public mutating func handle(_ key: TransportKey) -> TransportCommand {
        switch key {
        case .k:
            rate = 0
            return .pause
        case .l:
            rate = rate > 0 && rate < 8 ? min(8, rate * 2) : 1
            return .play(rate: rate)
        case .j:
            rate = rate < 0 && rate > -8 ? max(-8, rate * 2) : -1
            return .play(rate: rate)
        case .space:
            if rate == 0 {
                rate = 1
                return .play(rate: 1)
            }
            rate = 0
            return .pause
        case .stepForward:
            return step(frames: 1)
        case .stepBack:
            return step(frames: -1)
        case .gopForward, .gopBack:
            return rate == 0 ? .pause : .play(rate: rate)
        case .jumpStart:
            rate = 0
            time = 0
            return .seek(0)
        case .jumpEnd:
            rate = 0
            let end = duration > 0 ? duration : 0
            time = end
            return .seek(end)
        }
    }

    public mutating func seek(to seconds: TimeInterval) -> TransportCommand {
        rate = 0
        var next = seconds
        if next < 0 { next = 0 }
        if duration > 0 && next > duration { next = duration }
        time = next
        return .seek(next)
    }

    /// Puts the shuttle back after a click or scrub that should not pause.
    public mutating func resume(rate: Double) {
        self.rate = rate
    }

    private mutating func step(frames: Int) -> TransportCommand {
        rate = 0
        let frame = 1.0 / max(fps, 1)
        var next = time + Double(frames) * frame
        if next < 0 { next = 0 }
        if duration > 0 && next > duration { next = duration }
        time = next
        return .frameStep(frames)
    }
}

public enum GOPStep {
    /// Keeps a playhead that is already on a keyframe from selecting that same boundary.
    public static let epsilon: TimeInterval = 0.001

    /// Next keyframe strictly after `time + epsilon`. Nil at the last GOP.
    public static func next(after time: TimeInterval, keyframes: [TimeInterval], epsilon: TimeInterval = GOPStep.epsilon) -> TimeInterval? {
        let limit = time + epsilon
        var low = 0
        var high = keyframes.count
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid] <= limit {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low < keyframes.count ? keyframes[low] : nil
    }

    /// Previous keyframe strictly before `time - epsilon`. Nil at the first GOP.
    public static func previous(before time: TimeInterval, keyframes: [TimeInterval], epsilon: TimeInterval = GOPStep.epsilon) -> TimeInterval? {
        let limit = time - epsilon
        var low = 0
        var high = keyframes.count
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid] < limit {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low == 0 ? nil : keyframes[low - 1]
    }
}

public enum TimecodeFormat {
    public static func string(seconds: TimeInterval, fps: Double) -> String {
        let rate = fps > 1 ? fps : 30
        let frameCount = max(1, Int(rate.rounded()))
        let safe = max(0, seconds)
        let whole = Int(safe)
        let frac = safe - Double(whole)
        var frame = Int((frac * rate).rounded(.down))
        if frame >= frameCount { frame = frameCount - 1 }
        if frame < 0 { frame = 0 }
        let h = whole / 3600
        let m = (whole % 3600) / 60
        let s = whole % 60
        return String(format: "%02d:%02d:%02d:%02d", h, m, s, frame)
    }
}

public enum ShuttleBadge {
    public static func string(rate: Double) -> String {
        if rate == 0 { return "Paused" }
        let magnitude = abs(rate)
        let digits = magnitude == magnitude.rounded() ? String(format: "%.0f\u{00d7}", magnitude) : String(format: "%.1f\u{00d7}", magnitude)
        return rate < 0 ? "\u{2212}" + digits : digits
    }
}
