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

    private static func landing(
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

    private static func segmentStart(timeline: ProjectTimeline, around point: TimelinePoint) -> TimeInterval {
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

    private static func segmentEnd(timeline: ProjectTimeline, around point: TimelinePoint) -> TimeInterval {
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

    private static func sameSegment(_ lhs: TimelinePoint, _ rhs: TimelinePoint) -> Bool {
        lhs.sourceURL.path == rhs.sourceURL.path
            && abs((lhs.sourceTime - lhs.timelineTime) - (rhs.sourceTime - rhs.timelineTime)) <= 0.0005
    }
}
