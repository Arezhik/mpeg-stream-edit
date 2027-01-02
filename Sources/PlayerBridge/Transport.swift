import Foundation
import MediaCore

public enum TransportKey: Equatable, Sendable {
    case j, k, l, space
    case slowBackward, slowForward
    case stepBack, stepForward
    case gopBack, gopForward
    case jumpStart, jumpEnd
    case jumpBackMinute, jumpForwardMinute
    case pageBack, pageForward
}

public enum TransportCommand: Equatable, Sendable {
    case pause
    case play(rate: Double)
    case seek(TimeInterval)
    /// Absolute seek that leaves pause and speed alone, so playback can skip a removed span.
    case reposition(TimeInterval)
    case frameStep(Int)
    case loop(SelectionLoopRange)
    case clearLoop
}

public struct SelectionLoopRange: Equatable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }

    public static func make(inMark: TimeInterval?, outMark: TimeInterval?) -> SelectionLoopRange? {
        guard let inMark, let outMark, inMark.isFinite, outMark.isFinite, inMark < outMark else {
            return nil
        }
        return SelectionLoopRange(start: inMark, end: outMark)
    }
}

public enum MarkJumpEdge: Equatable, Sendable {
    case markIn
    case markOut
}

public enum MarkJumpTarget {
    public static func time(edge: MarkJumpEdge, inMark: TimeInterval?, outMark: TimeInterval?) -> TimeInterval? {
        switch edge {
        case .markIn:
            return inMark
        case .markOut:
            return outMark
        }
    }
}

public enum SelectionDirection: Equatable, Sendable {
    case backward
    case forward
}

public struct SelectionMarks: Equatable, Sendable {
    public var inMark: TimeInterval?
    public var outMark: TimeInterval?

    public init(inMark: TimeInterval?, outMark: TimeInterval?) {
        self.inMark = inMark
        self.outMark = outMark
    }
}

public enum SelectionControl {
    public static func cancel(inMark: TimeInterval?, outMark: TimeInterval?) -> SelectionMarks {
        SelectionMarks(inMark: nil, outMark: nil)
    }

    public static func extend(
        direction: SelectionDirection,
        at: TimeInterval,
        inMark: TimeInterval?,
        outMark: TimeInterval?,
        amount: TimeInterval,
        duration: TimeInterval
    ) -> SelectionMarks {
        let clampedDuration = max(duration, 0)
        switch direction {
        case .backward:
            let lower = max((inMark ?? at) - amount, 0)
            return SelectionMarks(inMark: lower, outMark: outMark ?? at)
        case .forward:
            let upper = min((outMark ?? at) + amount, clampedDuration)
            return SelectionMarks(inMark: inMark ?? at, outMark: upper)
        }
    }
}

/// J/K/L shuttle. Same direction doubles through 1, 2, 4, 8 and stays at 8.
/// The opposite direction halves while the magnitude is above 1x, then flips to 1x.
/// K and a playing Space pause.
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
        case .slowForward:
            if rate > 0.5 {
                rate = rate / 2
            } else {
                rate = 0.5
            }
            return .play(rate: rate)
        case .slowBackward:
            if rate < -0.5 {
                rate = rate / 2
            } else {
                rate = -0.5
            }
            return .play(rate: rate)
        case .l:
            if rate > 0 {
                rate = min(8, rate * 2)
            } else if rate < -1 {
                rate = rate / 2
            } else {
                rate = 1
            }
            return .play(rate: rate)
        case .j:
            if rate < 0 {
                rate = max(-8, rate * 2)
            } else if rate > 1 {
                rate = rate / 2
            } else {
                rate = -1
            }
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
        case .jumpBackMinute:
            let target = TimelineJump.target(current: time, offset: -60, duration: duration)
            return seek(to: target)
        case .jumpForwardMinute:
            let target = TimelineJump.target(current: time, offset: 60, duration: duration)
            return seek(to: target)
        case .pageBack:
            let target = TimelineJump.target(current: time, offset: -10, duration: duration)
            return seek(to: target)
        case .pageForward:
            let target = TimelineJump.target(current: time, offset: 10, duration: duration)
            return seek(to: target)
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

/// Left/Right step one frame. Up moves toward the start, Down toward the end.
/// macOS virtual key codes: 123 left, 124 right, 125 down, 126 up, 115 home, 119 end.
/// Direction is the one confirmed for #19 (toward the start / toward the end).
public enum ArrowKeys {
    public static func transport(_ keyCode: UInt16) -> TransportKey? {
        switch keyCode {
        case 123: return .stepBack
        case 124: return .stepForward
        case 125: return .gopForward
        case 126: return .gopBack
        case 115: return .jumpBackMinute
        case 119: return .jumpForwardMinute
        case 116: return .pageBack
        case 121: return .pageForward
        default: return nil
        }
    }
}

public enum PlayerKeyAction: Equatable, Sendable {
    case transport(TransportKey)
    case fullscreen
    case markIn
    case markOut
    case goToMark(MarkJumpEdge)
    case cancelSelection
    case extendSelection(SelectionDirection)
    case repeatSelection
}

/// Player key monitor mapping. ⇧I / ⇧O jump to marks. Plain I / O set them.
/// ⌥← / ⌥→ are not mark jumps.
public enum PlayerKeyMap {
    public static func action(
        keyCode: UInt16,
        characters: String?,
        repeated: Bool,
        option: Bool,
        shift: Bool
    ) -> PlayerKeyAction? {
        let characters = characters?.lowercased()
        if option {
            switch characters {
            case "j": return repeated ? nil : .transport(.slowBackward)
            case "l": return repeated ? nil : .transport(.slowForward)
            default: break
            }
        }
        if option, characters == "k" {
            return repeated ? nil : .repeatSelection
        }
        if shift {
            switch keyCode {
            case 123: return .extendSelection(.backward)
            case 124: return .extendSelection(.forward)
            case 125: return .extendSelection(.forward)
            case 126: return .extendSelection(.backward)
            default: break
            }
            switch characters {
            case "i": return repeated ? nil : .goToMark(.markIn)
            case "o": return repeated ? nil : .goToMark(.markOut)
            default: break
            }
        }
        if let key = ArrowKeys.transport(keyCode) {
            return .transport(key)
        }
        switch keyCode {
        case 49: return repeated ? nil : .transport(.space)
        case CutShortcut.deleteKeyCode, CutShortcut.forwardDeleteKeyCode:
            return nil
        case 7: return repeated ? nil : .cancelSelection
        default: break
        }
        switch characters {
        case "j": return repeated ? nil : .transport(.j)
        case "k": return repeated ? nil : .transport(.k)
        case "l": return repeated ? nil : .transport(.l)
        case " ": return repeated ? nil : .transport(.space)
        case "f": return repeated ? nil : .fullscreen
        case "i": return repeated ? nil : .markIn
        case "o": return repeated ? nil : .markOut
        default: return nil
        }
    }
}

public enum TimelineJump {
    public static func target(
        current: TimeInterval,
        offset: TimeInterval,
        duration: TimeInterval
    ) -> TimeInterval {
        let upper = max(duration, 0)
        let next = current + offset
        return min(max(next, 0), upper)
    }

    /// Paused playback lands on the keyframe at or before `target`. Playing keeps that time.
    public static func landing(
        target: TimeInterval,
        keyframes: [TimeInterval],
        playing: Bool
    ) -> TimeInterval {
        if playing { return target }
        return GOPStep.atOrBefore(time: target, keyframes: keyframes) ?? target
    }
}

public enum SegmentSelection {
    public static func marks(row: TimelineSegmentRow) -> SelectionMarks {
        SelectionMarks(inMark: row.timelineStart, outMark: row.timelineEnd)
    }
}

public enum NavigationCommandGate {
    public static func allowsTimelineJump(focus: CutShortcut.Focus) -> Bool {
        switch focus {
        case .editableText:
            return false
        case .player, .otherWindow:
            return true
        }
    }
}

/// Drops a second jump when the menu shortcut echoes the key that just ran.
public struct NavigationKeyOnce: Equatable, Sendable {
    private var key: String?
    private var at: TimeInterval

    public init() {
        key = nil
        at = 0
    }

    public mutating func shouldRun(_ name: String, now: TimeInterval) -> Bool {
        if key == name, now - at < 0.03 {
            return false
        }
        key = name
        at = now
        return true
    }
}

/// Where a backward frame step must seek so the picture actually changes.
///
/// `frame-back-step` is `frame-step -1 seek` (mpv manual). With `deinterlace`
/// and the default `--hr-seek-framedrop=yes`, that seek skips the target frame
/// and stays on the frame it left. Seeking to the previous frame's start PTS
/// does the same. A point inside the previous frame is still that frame, and
/// it is far enough from the one we left that a stale `time-pos` is not "close".
public enum FrameBackStep {
    /// Fraction of the frame duration past its start. Not the boundary.
    public static let intoFrame = 0.35

    /// `frameStart` is the source time of the frame to show. `frameEnd` is the
    /// source time of the frame being left. Returns a seek time in `[frameStart, frameEnd)`.
    public static func seekSource(frameStart: TimeInterval, frameEnd: TimeInterval, fps: Double) -> TimeInterval {
        let frame = 1.0 / max(fps, 1)
        let start = max(0, frameStart)
        let end = frameEnd > start ? frameEnd : start + frame
        let span = end - start
        let into = start + min(frame * intoFrame, span * intoFrame)
        let cap = end - min(frame * 0.05, span * 0.05)
        if into <= start { return start }
        return min(into, max(start, cap))
    }
}

/// Ignores `time-pos` samples that have not caught up with a step or seek.
/// A 0.2 s window is wider than one frame, so a one-frame step must also reject
/// samples still on the frame that was left (mpv #15253, IINA #5491).
public struct StepHold: Equatable, Sendable {
    public var expected: TimeInterval
    public var tolerance: TimeInterval
    /// Samples at or after this source time are still the frame we left.
    public var rejectAtOrAfter: TimeInterval?
    public var until: Date

    public enum Decision: Equatable, Sendable {
        case ignore
        case landed
        case giveUp
    }

    public init(
        expected: TimeInterval,
        tolerance: TimeInterval,
        rejectAtOrAfter: TimeInterval? = nil,
        until: Date
    ) {
        self.expected = expected
        self.tolerance = tolerance
        self.rejectAtOrAfter = rejectAtOrAfter
        self.until = until
    }

    public func decision(sourceTime: TimeInterval, now: Date) -> Decision {
        if let ceiling = rejectAtOrAfter, sourceTime >= ceiling {
            return now >= until ? .giveUp : .ignore
        }
        if abs(sourceTime - expected) <= tolerance {
            return .landed
        }
        return now >= until ? .giveUp : .ignore
    }
}

/// Puts probe keyframes on mpv's `demuxer-start-time` clock.
///
/// When the probe subtracted a start time from absolute packet PTS and that
/// start differs from mpv by more than 0.01 s, the returned times are
/// `raw - demuxerStart`. Relative indexes (`probeOffset == 0`) and a missing
/// or non-finite demuxer start stay on the probe's clock.
public struct KeyframeClockAlignment: Equatable, Sendable {
    public var times: [TimeInterval]
    public var applied: Bool

    public init(times: [TimeInterval], applied: Bool) {
        self.times = times
        self.applied = applied
    }
}

public enum KeyframeClock {
    /// Absolute difference that still counts as the same start time.
    public static let matchTolerance: TimeInterval = 0.01

    /// `probeOffset` is the amount the probe subtracted. Zero means `raw` was already relative.
    /// `probeStart` is the start time that offset came from. Nil uses `probeOffset` when that offset is non-zero.
    public static func reconcile(
        raw: [TimeInterval],
        probeOffset: TimeInterval,
        probeStart: TimeInterval?,
        demuxerStart: TimeInterval?
    ) -> KeyframeClockAlignment {
        let published = probeOffset == 0 ? raw : raw.map { $0 - probeOffset }
        let unchanged = KeyframeClockAlignment(times: published, applied: false)
        guard let demuxerStart, demuxerStart.isFinite else { return unchanged }
        guard probeOffset != 0 else { return unchanged }
        let baseline = probeStart ?? probeOffset
        guard baseline.isFinite, abs(demuxerStart - baseline) > matchTolerance else { return unchanged }
        return KeyframeClockAlignment(
            times: raw.map { $0 - demuxerStart },
            applied: true
        )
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

    /// Keyframe at or before `time`, including one the playhead is already on.
    public static func atOrBefore(time: TimeInterval, keyframes: [TimeInterval]) -> TimeInterval? {
        var low = 0
        var high = keyframes.count
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid] <= time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low == 0 ? nil : keyframes[low - 1]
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
