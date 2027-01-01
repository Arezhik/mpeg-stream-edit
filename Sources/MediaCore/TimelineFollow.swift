import Foundation

public enum MarkEdge: Equatable, Sendable {
    case markIn
    case markOut
}

public struct MarkPlacement: Equatable, Sendable {
    public var timelineTime: TimeInterval
    /// How far the handle moved along the timeline, in frames. Zero when it stayed.
    public var framesMoved: Int
    public var landedOnKeyframe: Bool

    public init(timelineTime: TimeInterval, framesMoved: Int, landedOnKeyframe: Bool) {
        self.timelineTime = timelineTime
        self.framesMoved = framesMoved
        self.landedOnKeyframe = landedOnKeyframe
    }
}

/// In and Out as the user placed them. Either side is nil when that mark is clear.
public struct MarkPair: Equatable, Sendable {
    public var inMark: TimeInterval?
    public var outMark: TimeInterval?

    public init(inMark: TimeInterval?, outMark: TimeInterval?) {
        self.inMark = inMark
        self.outMark = outMark
    }
}

/// Timeline range a cut removes while Preserve GOPs is off.
public struct CutRange: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }
}

public enum MarkNote {
    public static func text(edge: MarkEdge, frames: Int) -> String? {
        guard frames > 0 else { return nil }
        let unit = frames == 1 ? "frame" : "frames"
        switch edge {
        case .markIn:
            return "In moved back \(frames) \(unit)"
        case .markOut:
            return "Out moved forward \(frames) \(unit)"
        }
    }
}

public enum PlayheadFollow: Equatable, Sendable {
    /// Source time is inside a kept span.
    case inside(TimelinePoint)
    /// Source time left the kept span. Seek mpv here without changing shuttle.
    case jump(TimelinePoint)
    /// Nothing kept remains in the play direction. Seek to the last kept frame and pause.
    case ended(TimelinePoint)
}

/// How far a decoded time may sit outside a span before it counts as a different span.
/// Exact seeks on MPEG-2 still land a frame early.
private let playheadSlack = 0.08
/// Reverse playback has reached the in point of this span.
private let playheadEdge = 0.02
/// Land this far inside a span when skipping backward or holding the end.
private let playheadInset = 0.04

extension ProjectTimeline {
    /// Keyframe times that still fall inside a kept span, in timeline time.
    public func keyframeTimes(sourceURL: URL, keyframes: [TimeInterval]) -> [TimeInterval] {
        keyframes.compactMap { timelineTime(sourceURL: sourceURL, sourceTime: $0) }.sorted()
    }

    /// Timeline time of a source sample that is still kept. A time inside a removed span is nil.
    public func timelineTime(sourceURL: URL, sourceTime: TimeInterval) -> TimeInterval? {
        for place in placedSegments() where samePath(place.segment.sourceURL, sourceURL) {
            let segment = place.segment
            if sourceTime >= segment.inPoint && sourceTime < segment.outPoint {
                return place.timelineStart + (sourceTime - segment.inPoint)
            }
        }
        return nil
    }

    /// Snap a timeline mark with `MediaAsset.snap`. In is backward, Out is forward.
    /// A keyframe that sits in a removed span is skipped. No keyframe in that direction leaves the mark.
    public func snapMark(
        at timelineTime: TimeInterval,
        direction: SnapDirection,
        asset: MediaAsset,
        fps: Double
    ) -> MarkPlacement {
        let sample = min(max(timelineTime, 0), max(duration, 0))
        let unchanged = MarkPlacement(timelineTime: sample, framesMoved: 0, landedOnKeyframe: false)
        guard duration > editSliver, let point = point(at: sample), samePath(point.sourceURL, asset.url) else {
            return unchanged
        }
        let direct = asset.snap(point.sourceTime, direction: direction, fps: fps)
        if let mapped = self.timelineTime(sourceURL: asset.url, sourceTime: direct.time),
           accepts(mapped, direction: direction, sample: sample) {
            return MarkPlacement(
                timelineTime: mapped,
                framesMoved: frameDistance(from: sample, to: mapped, fps: fps),
                landedOnKeyframe: direct.landedOnKeyframe
            )
        }
        let ordered: [TimeInterval]
        switch direction {
        case .backward:
            ordered = asset.keyframes.reversed().filter { $0 <= point.sourceTime + editSliver }
        case .forward:
            ordered = asset.keyframes.filter { $0 >= point.sourceTime - editSliver }
        }
        for key in ordered {
            guard let mapped = self.timelineTime(sourceURL: asset.url, sourceTime: key),
                  accepts(mapped, direction: direction, sample: sample) else { continue }
            return MarkPlacement(
                timelineTime: mapped,
                framesMoved: frameDistance(from: sample, to: mapped, fps: fps),
                landedOnKeyframe: true
            )
        }
        return unchanged
    }

    /// Chosen frame, clamped to the timeline. Does not snap.
    /// In past Out clears Out. Out before In clears In. Equal marks stay.
    public func placing(
        _ edge: MarkEdge,
        at timelineTime: TimeInterval,
        inMark: TimeInterval?,
        outMark: TimeInterval?
    ) -> MarkPair {
        let sample = min(max(timelineTime, 0), max(duration, 0))
        switch edge {
        case .markIn:
            var keptOut = outMark
            if let outMark, sample > outMark {
                keptOut = nil
            }
            return MarkPair(inMark: sample, outMark: keptOut)
        case .markOut:
            var keptIn = inMark
            if let inMark, sample < inMark {
                keptIn = nil
            }
            return MarkPair(inMark: keptIn, outMark: sample)
        }
    }

    /// Cut while Preserve GOPs is off. Removes at least the selection.
    /// In moves backward to a keyframe and Out moves forward, through `snapMark`.
    /// A mark already on a keyframe stays. No keyframe in that direction leaves that edge.
    /// The stored marks passed in are not changed. Nil when In is not before Out.
    public func cutBounds(
        inMark: TimeInterval,
        outMark: TimeInterval,
        asset: MediaAsset,
        fps: Double,
        preserveGOPs: Bool = false
    ) -> CutRange? {
        guard inMark < outMark else { return nil }
        if preserveGOPs {
            return endCutRange(from: inMark, to: outMark)
        }
        let start = snapMark(at: inMark, direction: .backward, asset: asset, fps: fps).timelineTime
        let end = snapMark(at: outMark, direction: .forward, asset: asset, fps: fps).timelineTime
        guard end - start > editSliver else { return nil }
        return CutRange(start: start, end: end)
    }

    private func endCutRange(from start: TimeInterval, to end: TimeInterval) -> CutRange? {
        guard end - start > editSliver else { return nil }
        return CutRange(start: start, end: end)
    }

    /// Map an mpv source time back onto the kept timeline.
    /// `segmentID` is the span currently loaded. Pass `forward: false` while shuttling in reverse.
    public func follow(
        sourceURL: URL,
        sourceTime: TimeInterval,
        segmentID: UUID?,
        forward: Bool
    ) -> PlayheadFollow? {
        let places = placedSegments()
        guard !places.isEmpty else { return nil }
        if let segmentID,
           let current = places.first(where: { $0.segment.id == segmentID }),
           samePath(current.segment.sourceURL, sourceURL) {
            return follow(current, places: places, sourceTime: sourceTime, forward: forward)
        }
        if let containing = places.first(where: { place in
            samePath(place.segment.sourceURL, sourceURL)
                && sourceTime >= place.segment.inPoint - playheadSlack
                && sourceTime < place.segment.outPoint
        }) {
            return .inside(sample(containing, sourceTime: max(sourceTime, containing.segment.inPoint)))
        }
        if forward {
            if let next = places.first(where: {
                samePath($0.segment.sourceURL, sourceURL) && $0.segment.inPoint >= sourceTime
            }) {
                return .jump(start(next))
            }
            return .ended(justInsideEnd(places[places.count - 1]))
        }
        if let previous = places.last(where: {
            samePath($0.segment.sourceURL, sourceURL) && $0.segment.outPoint <= sourceTime + playheadEdge
        }) {
            return .jump(justInsideEnd(previous))
        }
        return .inside(start(places[0]))
    }

    private func follow(
        _ current: PlacedSegment,
        places: [PlacedSegment],
        sourceTime: TimeInterval,
        forward: Bool
    ) -> PlayheadFollow {
        let segment = current.segment
        if !forward, current.index > 0, sourceTime <= segment.inPoint + playheadEdge {
            return .jump(justInsideEnd(places[current.index - 1]))
        }
        if sourceTime >= segment.inPoint - playheadSlack && sourceTime < segment.outPoint {
            return .inside(sample(current, sourceTime: max(sourceTime, segment.inPoint)))
        }
        if sourceTime >= segment.outPoint {
            if forward {
                if current.index + 1 < places.count {
                    return .jump(start(places[current.index + 1]))
                }
                return .ended(justInsideEnd(current))
            }
            return .inside(justInsideEnd(current))
        }
        if forward {
            return .jump(start(current))
        }
        if current.index > 0 {
            return .jump(justInsideEnd(places[current.index - 1]))
        }
        return .inside(start(places[0]))
    }

    private func accepts(_ mapped: TimeInterval, direction: SnapDirection, sample: TimeInterval) -> Bool {
        switch direction {
        case .backward:
            return mapped <= sample + editSliver
        case .forward:
            return mapped >= sample - editSliver
        }
    }

    private func frameDistance(from start: TimeInterval, to end: TimeInterval, fps: Double) -> Int {
        let rate = fps > 1 ? fps : 30
        return Int((abs(end - start) * rate).rounded())
    }

    private func placedSegments() -> [PlacedSegment] {
        var cursor = 0.0
        var placed: [PlacedSegment] = []
        for (index, segment) in segments.enumerated() {
            placed.append(PlacedSegment(index: index, segment: segment, timelineStart: cursor))
            cursor += segment.duration
        }
        return placed
    }

    private func sample(_ place: PlacedSegment, sourceTime: TimeInterval) -> TimelinePoint {
        let segment = place.segment
        let clamped = min(max(sourceTime, segment.inPoint), segment.outPoint)
        return TimelinePoint(
            segmentID: segment.id,
            sourceURL: segment.sourceURL,
            sourceTime: clamped,
            timelineTime: place.timelineStart + (clamped - segment.inPoint)
        )
    }

    private func start(_ place: PlacedSegment) -> TimelinePoint {
        TimelinePoint(
            segmentID: place.segment.id,
            sourceURL: place.segment.sourceURL,
            sourceTime: place.segment.inPoint,
            timelineTime: place.timelineStart
        )
    }

    private func justInsideEnd(_ place: PlacedSegment) -> TimelinePoint {
        let span = place.segment.duration
        guard span > editSliver else { return start(place) }
        let inset = min(playheadInset, span / 2)
        return sample(place, sourceTime: place.segment.outPoint - inset)
    }

    private func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.path == rhs.path
    }
}

private struct PlacedSegment {
    var index: Int
    var segment: EditSegment
    var timelineStart: TimeInterval
}
