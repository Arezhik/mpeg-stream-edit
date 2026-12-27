import Foundation
import MediaCore

public enum PausedStepResult {
    case hit(CachedVideoFrame, TimelinePoint)
    case miss(target: TimelinePoint, prefetchWindow: ClosedRange<TimeInterval>)
}

/// One paused frame step in timeline time. Removed spans are not entered.
public enum PausedStepNavigator {
    public static func step(
        timeline: ProjectTimeline,
        timelineTime: TimeInterval,
        direction: PausedStepDirection,
        fps: Double,
        cache: inout GOPFrameCache,
        keyframes: [TimeInterval],
        sourceDuration: TimeInterval,
        decoderFailed: Bool = false
    ) -> PausedStepResult? {
        guard let target = landing(
            timeline: timeline,
            timelineTime: timelineTime,
            direction: direction,
            fps: fps
        ) else { return nil }
        let window = GOPFrameCache.windowBounds(
            around: target.sourceTime,
            keyframes: keyframes,
            fps: fps,
            duration: sourceDuration
        )
        if decoderFailed {
            return .miss(target: target, prefetchWindow: window)
        }
        if let frame = cache.frame(at: target.sourceTime, fps: fps) {
            return .hit(frame, target)
        }
        return .miss(target: target, prefetchWindow: window)
    }

    public static func usesEngineFallback(_ result: PausedStepResult) -> Bool {
        if case .miss = result { return true }
        return false
    }

    fileprivate static func landing(
        timeline: ProjectTimeline,
        timelineTime: TimeInterval,
        direction: PausedStepDirection,
        fps: Double
    ) -> TimelinePoint? {
        let duration = max(timeline.duration, 0)
        let time = min(max(timelineTime, 0), duration)
        guard let current = timeline.point(at: time) else { return nil }
        let frame = 1 / (fps > 1 ? fps : 30)
        let sliver = 0.0005
        switch direction {
        case .forward:
            let boundary = segmentEnd(timeline: timeline, around: current)
            let raw = time + frame
            if raw >= boundary - sliver {
                let landingTime = min(boundary, duration)
                return timeline.point(at: min(max(landingTime, 0), duration))
            }
            return timeline.point(at: min(raw, duration))
        case .backward:
            let boundary = segmentStart(timeline: timeline, around: current)
            let raw = time - frame
            if boundary > sliver, raw <= boundary + sliver {
                return timeline.point(at: max(0, boundary - frame))
            }
            return timeline.point(at: max(0, raw))
        }
    }

    fileprivate static func segmentStart(timeline: ProjectTimeline, around point: TimelinePoint) -> TimeInterval {
        if let origin = timeline.point(at: 0), sameSegment(origin, point) { return 0 }
        var low = 0.0
        var high = point.timelineTime
        for _ in 0..<48 {
            let mid = (low + high) / 2
            guard let sample = timeline.point(at: mid) else { break }
            if sameSegment(sample, point) {
                high = mid
            } else {
                low = mid
            }
        }
        return high
    }

    fileprivate static func segmentEnd(timeline: ProjectTimeline, around point: TimelinePoint) -> TimeInterval {
        let duration = max(timeline.duration, 0)
        if let tail = timeline.point(at: duration), sameSegment(tail, point) { return duration }
        var low = point.timelineTime
        var high = duration
        for _ in 0..<48 {
            let mid = (low + high) / 2
            guard let sample = timeline.point(at: mid) else { break }
            if sameSegment(sample, point) {
                low = mid
            } else {
                high = mid
            }
        }
        return high
    }

    fileprivate static func sameSegment(_ lhs: TimelinePoint, _ rhs: TimelinePoint) -> Bool {
        lhs.sourceURL.path == rhs.sourceURL.path
            && abs((lhs.sourceTime - lhs.timelineTime) - (rhs.sourceTime - rhs.timelineTime)) <= 0.0005
    }
}

public enum HeldStepCancel: Sendable {
    case timedOut
    case play
    case seek
    case load
    case windowClosed
    case failed
}

public struct HeldFillResult: Sendable {
    public var shownSource: TimeInterval?
    public var shownTimeline: TimeInterval?
    public var discarded: Bool
    public var seekSource: TimeInterval?
    public var targetSource: TimeInterval?
    public var timeline: TimeInterval?

    public init(
        shownSource: TimeInterval? = nil,
        shownTimeline: TimeInterval? = nil,
        discarded: Bool = false,
        seekSource: TimeInterval? = nil,
        targetSource: TimeInterval? = nil,
        timeline: TimeInterval? = nil
    ) {
        self.shownSource = shownSource
        self.shownTimeline = shownTimeline
        self.discarded = discarded
        self.seekSource = seekSource
        self.targetSource = targetSource
        self.timeline = timeline
    }
}

/// Press-and-hold frame steps. Cached hits draw immediately. Misses share one decode per window,
/// repeats coalesce onto the latest target, and a superseded request cannot display.
public struct HeldStepState: Sendable {
    public var displayedSource: TimeInterval
    public var displayedTimeline: TimeInterval
    public private(set) var keyHeld = false
    public private(set) var inFlightRequest: UInt64?
    public private(set) var pendingSource: TimeInterval?
    /// Decode abandoned because a newer cached frame is already on screen.
    public private(set) var cancelledFill: UInt64?

    private var nextRequest: UInt64 = 0
    private var inFlightWindow: ClosedRange<TimeInterval>?
    private var pendingTimeline: TimeInterval?
    private var previousSource: TimeInterval?
    private var travel: PausedStepDirection = .forward
    private var rate: Double = 30

    /// `issuedThrough` is the last request id already given out. The next decode uses a higher one.
    public init(displayedTimeline: TimeInterval, displayedSource: TimeInterval, issuedThrough: UInt64 = 0) {
        self.displayedTimeline = displayedTimeline
        self.displayedSource = displayedSource
        self.nextRequest = issuedThrough
    }

    /// Last request id minted or adopted by this session.
    public var issuedThrough: UInt64 { nextRequest }

    public enum Effect {
        case show(CachedVideoFrame, timeline: TimeInterval, prefetch: Bool)
        case startDecode(requestID: UInt64, window: ClosedRange<TimeInterval>, targetSource: TimeInterval, timeline: TimeInterval)
        case reuseDecode(requestID: UInt64, targetSource: TimeInterval, timeline: TimeInterval)
        case fallback(targetSource: TimeInterval, seekSource: TimeInterval, timeline: TimeInterval)
    }

    public mutating func press(
        direction: PausedStepDirection,
        timeline: ProjectTimeline,
        fps: Double,
        cache: inout GOPFrameCache,
        keyframes: [TimeInterval],
        sourceDuration: TimeInterval,
        knownFrames: [TimeInterval],
        decoderFailed: Bool = false,
        prefetchInFlight: (requestID: UInt64, window: ClosedRange<TimeInterval>)? = nil
    ) -> Effect? {
        cancelledFill = nil
        keyHeld = true
        travel = direction
        rate = fps
        let originSource = pendingSource ?? displayedSource
        let originTimeline = pendingTimeline ?? displayedTimeline
        guard let landing = Self.landing(
            timeline: timeline,
            displayedTimeline: originTimeline,
            displayedSource: originSource,
            direction: direction,
            fps: fps,
            knownFrames: knownFrames
        ) else { return nil }
        let window = GOPFrameCache.windowBounds(
            around: landing.source,
            keyframes: keyframes,
            fps: fps,
            duration: sourceDuration
        )
        if decoderFailed {
            let seek = absoluteSeek(direction: direction, target: landing.source, displayed: originSource, fps: fps)
            return .fallback(targetSource: landing.source, seekSource: seek, timeline: landing.timeline)
        }
        if let request = inFlightRequest, let flight = inFlightWindow, Self.contains(landing.source, window: flight) {
            let callerMoved = prefetchInFlight.map { fill in
                fill.requestID == request && !Self.contains(landing.source, window: fill.window)
            } ?? false
            if !callerMoved {
                pendingSource = landing.source
                pendingTimeline = landing.timeline
                return .reuseDecode(requestID: request, targetSource: landing.source, timeline: landing.timeline)
            }
        }
        if let frame = cache.frame(at: landing.source, fps: fps) {
            if let request = inFlightRequest {
                cancelFlight(request)
            }
            return show(frame, timeline: landing.timeline, direction: direction, cache: &cache, keyframes: keyframes, fps: fps)
        }
        if let fill = prefetchInFlight, Self.contains(landing.source, window: fill.window) {
            nextRequest = max(nextRequest, fill.requestID)
            inFlightRequest = fill.requestID
            inFlightWindow = fill.window
            pendingSource = landing.source
            pendingTimeline = landing.timeline
            return .reuseDecode(requestID: fill.requestID, targetSource: landing.source, timeline: landing.timeline)
        }
        if let fill = prefetchInFlight {
            nextRequest = max(nextRequest, fill.requestID)
        }
        nextRequest &+= 1
        let request = nextRequest
        inFlightRequest = request
        inFlightWindow = window
        pendingSource = landing.source
        pendingTimeline = landing.timeline
        return .startDecode(
            requestID: request,
            window: window,
            targetSource: landing.source,
            timeline: landing.timeline
        )
    }

    public mutating func releaseKey() {
        keyHeld = false
    }

    public mutating func receive(
        requestID: UInt64,
        frames: [CachedVideoFrame],
        cache: inout GOPFrameCache,
        generation: UInt64,
        failed: Bool
    ) -> HeldFillResult {
        guard requestID == inFlightRequest else {
            return HeldFillResult(discarded: true)
        }
        let target = pendingSource
        let targetTimeline = pendingTimeline
        let displayed = displayedSource
        let direction = travel
        let fps = rate
        if failed {
            endFlight()
            let seek = absoluteSeek(
                direction: direction,
                target: target ?? displayed,
                displayed: displayed,
                fps: fps
            )
            return HeldFillResult(
                discarded: false,
                seekSource: seek,
                targetSource: target ?? displayed,
                timeline: targetTimeline ?? displayedTimeline
            )
        }
        for frame in frames {
            _ = cache.insert(frame, generation: generation)
        }
        endFlight()
        guard let target, let targetTimeline else {
            return HeldFillResult(discarded: false)
        }
        if let frame = cache.frame(at: target, fps: fps) {
            let effect = show(frame, timeline: targetTimeline, direction: direction, cache: &cache, keyframes: [], fps: fps)
            if case .show(let shown, let timeline, _) = effect {
                return HeldFillResult(shownSource: shown.sourceTime, shownTimeline: timeline, discarded: false)
            }
        }
        let seek = absoluteSeek(direction: direction, target: target, displayed: displayed, fps: fps)
        return HeldFillResult(
            discarded: false,
            seekSource: seek,
            targetSource: target,
            timeline: targetTimeline
        )
    }

    @discardableResult
    public mutating func clear(_ reason: HeldStepCancel) -> HeldFillResult {
        let pending = pendingSource
        let pendingTime = pendingTimeline
        let seek: TimeInterval?
        if reason == .timedOut, let pending {
            seek = absoluteSeek(direction: travel, target: pending, displayed: displayedSource, fps: rate)
        } else {
            seek = nil
        }
        nextRequest &+= 1
        endFlight()
        cancelledFill = nil
        keyHeld = false
        return HeldFillResult(
            discarded: false,
            seekSource: seek,
            targetSource: pending,
            timeline: pendingTime
        )
    }

    private mutating func show(
        _ frame: CachedVideoFrame,
        timeline: TimeInterval,
        direction: PausedStepDirection,
        cache: inout GOPFrameCache,
        keyframes: [TimeInterval],
        fps: Double
    ) -> Effect {
        let entered = GOPFrameCache.enteredNewWindow(from: previousSource, to: frame.sourceTime, keyframes: keyframes)
        let edge = cache.needsPrefetch(at: frame.sourceTime, direction: direction, fps: fps)
        displayedSource = frame.sourceTime
        displayedTimeline = timeline
        previousSource = frame.sourceTime
        pendingSource = nil
        pendingTimeline = nil
        return .show(frame, timeline: timeline, prefetch: entered || edge)
    }

    private mutating func endFlight() {
        inFlightRequest = nil
        inFlightWindow = nil
        pendingSource = nil
        pendingTimeline = nil
    }

    /// Drops `request` so its later result cannot paint over the frame now on screen.
    private mutating func cancelFlight(_ request: UInt64) {
        cancelledFill = request
        nextRequest = max(nextRequest, request)
        nextRequest &+= 1
        inFlightRequest = nil
        inFlightWindow = nil
    }

    private func absoluteSeek(
        direction: PausedStepDirection,
        target: TimeInterval,
        displayed: TimeInterval,
        fps: Double
    ) -> TimeInterval {
        switch direction {
        case .forward:
            return target
        case .backward:
            return FrameBackStep.seekSource(frameStart: target, frameEnd: displayed, fps: fps)
        }
    }

    private static func contains(_ time: TimeInterval, window: ClosedRange<TimeInterval>) -> Bool {
        time >= window.lowerBound - 0.000_5 && time <= window.upperBound + 0.000_5
    }

    private static func landing(
        timeline: ProjectTimeline,
        displayedTimeline: TimeInterval,
        displayedSource: TimeInterval,
        direction: PausedStepDirection,
        fps: Double,
        knownFrames: [TimeInterval]
    ) -> (source: TimeInterval, timeline: TimeInterval)? {
        let duration = max(timeline.duration, 0)
        let time = min(max(displayedTimeline, 0), duration)
        guard let current = timeline.point(at: time) else { return nil }
        let frame = 1 / (fps > 1 ? fps : 30)
        let sliver = 0.0005
        switch direction {
        case .forward:
            let boundary = PausedStepNavigator.segmentEnd(timeline: timeline, around: current)
            let raw = time + frame
            if raw >= boundary - sliver {
                let landingTime = min(boundary, duration)
                guard let point = timeline.point(at: min(max(landingTime, 0), duration)) else { return nil }
                return (point.sourceTime, point.timelineTime)
            }
            return inSegment(
                current: current,
                nominalSource: displayedSource + frame,
                displayedSource: displayedSource,
                direction: direction,
                frame: frame,
                knownFrames: knownFrames,
                timeline: timeline,
                duration: duration
            )
        case .backward:
            let boundary = PausedStepNavigator.segmentStart(timeline: timeline, around: current)
            let raw = time - frame
            if boundary > sliver, raw <= boundary + sliver {
                guard let point = timeline.point(at: max(0, boundary - frame)) else { return nil }
                return (point.sourceTime, point.timelineTime)
            }
            return inSegment(
                current: current,
                nominalSource: max(0, displayedSource - frame),
                displayedSource: displayedSource,
                direction: direction,
                frame: frame,
                knownFrames: knownFrames,
                timeline: timeline,
                duration: duration
            )
        }
    }

    private static func inSegment(
        current: TimelinePoint,
        nominalSource: TimeInterval,
        displayedSource: TimeInterval,
        direction: PausedStepDirection,
        frame: Double,
        knownFrames: [TimeInterval],
        timeline: ProjectTimeline,
        duration: TimeInterval
    ) -> (source: TimeInterval, timeline: TimeInterval)? {
        let snapped = nearestKnown(
            nominal: nominalSource,
            displayed: displayedSource,
            direction: direction,
            frame: frame,
            known: knownFrames
        ) ?? nominalSource
        let delta = current.sourceTime - current.timelineTime
        let mapped = min(max(snapped - delta, 0), duration)
        guard let point = timeline.point(at: mapped) else { return nil }
        return (point.sourceTime, point.timelineTime)
    }

    private static func nearestKnown(
        nominal: TimeInterval,
        displayed: TimeInterval,
        direction: PausedStepDirection,
        frame: Double,
        known: [TimeInterval]
    ) -> TimeInterval? {
        let epsilon = min(0.000_5, frame * 0.25)
        let candidates = known.filter { time in
            switch direction {
            case .forward:
                return time > displayed + epsilon
            case .backward:
                return time < displayed - epsilon
            }
        }
        guard let best = candidates.min(by: { abs($0 - nominal) < abs($1 - nominal) }) else { return nil }
        guard abs(best - nominal) <= frame * 0.5 + 1e-9 else { return nil }
        return best
    }
}
