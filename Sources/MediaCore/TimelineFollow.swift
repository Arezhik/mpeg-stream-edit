import Foundation

/// Highlight and pre-snap cut span for one or two marks.
public struct TimelineSelection: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }

    /// Drawn selection. Both marks use the interval between them.
    /// In-only runs to `duration`. Out-only starts at 0. Nil when that span is empty.
    public static func highlight(
        inMark: TimeInterval?,
        outMark: TimeInterval?,
        duration: TimeInterval
    ) -> TimelineSelection? {
        guard duration > 0 else { return nil }
        if let inMark, let outMark {
            let lower = min(max(min(inMark, outMark), 0), duration)
            let upper = min(max(max(inMark, outMark), 0), duration)
            return TimelineSelection(start: lower, end: upper)
        }
        return range(inMark: inMark, outMark: outMark, duration: duration)
    }

    /// Cut span before GOP snapping. Nil when a mark is missing on both sides,
    /// the pair is reversed or empty, or a single mark sits on the file edge.
    public static func range(
        inMark: TimeInterval?,
        outMark: TimeInterval?,
        duration: TimeInterval
    ) -> TimelineSelection? {
        guard duration > editSliver else { return nil }
        let start: TimeInterval
        let end: TimeInterval
        switch (inMark, outMark) {
        case let (markIn?, markOut?):
            guard markOut - markIn > editSliver else { return nil }
            start = markIn
            end = markOut
        case let (markIn?, nil):
            start = markIn
            end = duration
        case let (nil, markOut?):
            start = 0
            end = markOut
        case (nil, nil):
            return nil
        }
        let lower = min(max(start, 0), duration)
        let upper = min(max(end, 0), duration)
        guard upper - lower > editSliver else { return nil }
        return TimelineSelection(start: lower, end: upper)
    }
}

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

/// Timeline range a cut removes, or a trim keeps, after GOP edges are applied.
public struct CutRange: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }
}

/// Cut and Lossless Trim share one GOP snap. Trim is the mirror of Cut.
public enum BoundsOperation: Equatable, Sendable {
    case cut
    case trim
}

/// Absolute ffprobe PTS onto the rebased source clock the timeline already uses.
public enum TimecodeBreakClock {
    public static func rebasedSourceTime(absolutePTS: TimeInterval, rebaseOffset: TimeInterval) -> TimeInterval {
        let value = absolutePTS - rebaseOffset
        if value > -0.05 && value < 0 { return 0 }
        return value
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

    /// One mark uses the file edge on the open side, and that edge does not snap.
    /// In-only therefore ends at `duration`, including the last frame.
    /// Both marks delegate to `cutBounds`. Nil when the snapped span is empty.
    public func resolvedCutBounds(
        inMark: TimeInterval?,
        outMark: TimeInterval?,
        asset: MediaAsset,
        fps: Double,
        preserveGOPs: Bool
    ) -> CutRange? {
        if let inMark, let outMark {
            return cutBounds(
                inMark: inMark,
                outMark: outMark,
                asset: asset,
                fps: fps,
                preserveGOPs: preserveGOPs
            )
        }
        guard let implied = TimelineSelection.range(inMark: inMark, outMark: outMark, duration: duration) else {
            return nil
        }
        if let inMark {
            let start: TimeInterval
            if preserveGOPs {
                guard let snapped = keyframeAtOrAfter(inMark, asset: asset) else { return nil }
                start = snapped
            } else {
                start = snapMark(at: inMark, direction: .backward, asset: asset, fps: fps).timelineTime
            }
            guard implied.end - start > editSliver else { return nil }
            return CutRange(start: start, end: implied.end)
        }
        if let outMark {
            let end: TimeInterval
            if preserveGOPs {
                guard let snapped = keyframeAtOrBefore(outMark, asset: asset) else { return nil }
                end = snapped
            } else {
                end = snapMark(at: outMark, direction: .forward, asset: asset, fps: fps).timelineTime
            }
            guard end - implied.start > editSliver else { return nil }
            return CutRange(start: implied.start, end: end)
        }
        return nil
    }

    /// Cut while Preserve GOPs is off expands outward. Preserve GOPs on shrinks inward.
    /// A mark already on a keyframe stays. No keyframe in that direction leaves that edge.
    /// The stored marks passed in are not changed. Nil when In is not before Out,
    /// or when the inward range is empty.
    public func cutBounds(
        inMark: TimeInterval,
        outMark: TimeInterval,
        asset: MediaAsset,
        fps: Double,
        preserveGOPs: Bool = false
    ) -> CutRange? {
        editBounds(
            inMark: inMark,
            outMark: outMark,
            asset: asset,
            fps: fps,
            preserveGOPs: preserveGOPs,
            operation: .cut
        )
    }

    /// Shared GOP bounds for Cut and Lossless Trim.
    /// Cut off and Trim on expand outward (In backward, Out forward).
    /// Cut on and Trim off shrink inward (first keyframe at or after In, last keyframe at or before Out).
    /// Nil when In is not before Out, or when the inward range does not contain a positive span.
    /// Marks are timeline time. Keyframes are the asset's rebased source times, mapped through kept spans.
    public func editBounds(
        inMark: TimeInterval,
        outMark: TimeInterval,
        asset: MediaAsset,
        fps: Double,
        preserveGOPs: Bool,
        operation: BoundsOperation
    ) -> CutRange? {
        guard outMark - inMark > editSliver else { return nil }
        let expand = (operation == .cut && !preserveGOPs) || (operation == .trim && preserveGOPs)
        if expand {
            let start = snapMark(at: inMark, direction: .backward, asset: asset, fps: fps).timelineTime
            let end = snapMark(at: outMark, direction: .forward, asset: asset, fps: fps).timelineTime
            guard end - start > editSliver else { return nil }
            return CutRange(start: start, end: end)
        }
        return inwardBounds(
            inMark: inMark,
            outMark: outMark,
            asset: asset,
            honorFileEnd: operation == .trim
        )
    }

    /// Lossless Trim edges for the kept spans. Playback stays on `self`.
    /// A segment whose inward trim is empty is dropped. Edges that are already keyframes stay.
    public func applyingTrimBounds(asset: MediaAsset, fps: Double, preserveGOPs: Bool) -> ProjectTimeline {
        let span = max(asset.duration ?? 0, segments.map(\.outPoint).max() ?? 0)
        let clock = ProjectTimeline.whole(url: asset.url, duration: max(span, editSliver * 2))
        var copy = self
        copy.segments = segments.compactMap { segment in
            guard segment.sourceURL.path == asset.url.path else { return segment }
            guard let bounds = clock.editBounds(
                inMark: segment.inPoint,
                outMark: segment.outPoint,
                asset: asset,
                fps: fps,
                preserveGOPs: preserveGOPs,
                operation: .trim
            ) else {
                return nil
            }
            return EditSegment(
                id: segment.id,
                sourceURL: segment.sourceURL,
                inPoint: bounds.start,
                outPoint: bounds.end
            )
        }
        return copy
    }

    /// Rebased source time of a timecode break onto timeline time.
    /// A break inside a removed span lands on the cut that closed that span.
    public func timelineTimeForBreak(sourceURL: URL, rebasedSourceTime: TimeInterval) -> TimeInterval {
        if let exact = timelineTime(sourceURL: sourceURL, sourceTime: rebasedSourceTime) {
            return exact
        }
        var cursor = 0.0
        var fallback = 0.0
        var sawPiece = false
        for segment in segments {
            let segStart = cursor
            let segEnd = cursor + segment.duration
            cursor = segEnd
            guard segment.sourceURL.path == sourceURL.path else { continue }
            if rebasedSourceTime < segment.inPoint {
                return sawPiece ? fallback : segStart
            }
            sawPiece = true
            fallback = segEnd
        }
        if sawPiece { return fallback }
        if duration <= 0 { return 0 }
        return min(max(rebasedSourceTime, 0), duration)
    }

    private func keyframeAtOrAfter(_ timelineTime: TimeInterval, asset: MediaAsset) -> TimeInterval? {
        let keys = keyframeTimes(sourceURL: asset.url, keyframes: asset.keyframes)
        return keys.first(where: { $0 >= timelineTime - editSliver })
    }

    private func keyframeAtOrBefore(_ timelineTime: TimeInterval, asset: MediaAsset) -> TimeInterval? {
        let keys = keyframeTimes(sourceURL: asset.url, keyframes: asset.keyframes)
        return keys.last(where: { $0 <= timelineTime + editSliver })
    }

    private func inwardBounds(
        inMark: TimeInterval,
        outMark: TimeInterval,
        asset: MediaAsset,
        honorFileEnd: Bool
    ) -> CutRange? {
        let keys = keyframeTimes(sourceURL: asset.url, keyframes: asset.keyframes)
        guard let start = keys.first(where: { $0 >= inMark - editSliver }) else { return nil }
        // A trim that already ends at the file keeps the last GOP. The next keyframe
        // does not exist, and snapping inward would drop every frame after the last one.
        let end: TimeInterval
        if honorFileEnd, let fileEnd = asset.duration, outMark >= fileEnd - editSliver {
            end = outMark
        } else if let snapped = keys.last(where: { $0 <= outMark + editSliver }) {
            end = snapped
        } else {
            return nil
        }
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

extension ProjectTimeline {
    /// Snaps visible-timeline marks onto GOP boundaries and returns the source window to push.
    /// Preserve GOPs off keeps at most the selection. On keeps at least the selection, and never
    /// leaves the current visible timeline. A mark already on a boundary stays there.
    public func snappedTrimRange(
        inMark: TimeInterval,
        outMark: TimeInterval,
        keyframes: [TimeInterval],
        preserveGOPs: Bool
    ) -> TimeRange? {
        guard inMark.isFinite, outMark.isFinite else { return nil }
        let spans = visibleSegments
        let total = spans.reduce(0.0) { $0 + $1.duration }
        guard total > editSliver else { return nil }
        guard let boundaries = trimBoundaries(keyframes: keyframes, spans: spans, total: total) else {
            return nil
        }
        let start = min(max(inMark, 0), total)
        let end = min(max(outMark, 0), total)
        guard end - start > editSliver else { return nil }

        let snappedStart: TimeInterval
        let snappedEnd: TimeInterval
        if preserveGOPs {
            guard let lower = lastBoundary(atOrBefore: start, boundaries),
                  let upper = firstBoundary(atOrAfter: end, boundaries) else { return nil }
            snappedStart = lower
            snappedEnd = upper
        } else {
            guard let lower = firstBoundary(atOrAfter: start, boundaries),
                  let upper = lastBoundary(atOrBefore: end, boundaries) else { return nil }
            snappedStart = lower
            snappedEnd = upper
        }
        guard snappedEnd - snappedStart > editSliver else { return nil }
        if snappedStart <= editSliver && snappedEnd >= total - editSliver { return nil }
        guard let source = sourceRange(coveringVisibleStart: snappedStart, end: snappedEnd, spans: spans) else {
            return nil
        }
        guard canTrim(to: source) else { return nil }
        return source
    }

    /// Removes a visible-timeline span from the kept edit. Footage outside the active trim stays.
    /// Touching neighbors from the same file coalesce. A removed gap stays open. The trim stack is unchanged.
    @discardableResult
    public mutating func cutVisible(from start: TimeInterval, to end: TimeInterval) -> Bool {
        guard start.isFinite, end.isFinite else { return false }
        let visible = visibleTimeline
        let total = visible.duration
        var lower = min(start, end)
        var upper = max(start, end)
        if lower < 0 { lower = 0 }
        if upper > total { upper = total }
        guard upper - lower > editSliver else { return false }

        var cuts: [TimeRange] = []
        var cursor = 0.0
        for segment in visible.segments {
            let segStart = cursor
            let segEnd = cursor + segment.duration
            cursor = segEnd
            let overlapStart = max(lower, segStart)
            let overlapEnd = min(upper, segEnd)
            guard overlapEnd - overlapStart > editSliver else { continue }
            let srcStart = segment.inPoint + (overlapStart - segStart)
            let srcEnd = segment.inPoint + (overlapEnd - segStart)
            cuts.append(TimeRange(start: srcStart, end: srcEnd))
        }
        guard !cuts.isEmpty else { return false }

        var next: [EditSegment] = []
        for segment in segments {
            var pieces = [segment]
            for cut in cuts {
                pieces = pieces.flatMap { subtracting($0, cut) }
            }
            next.append(contentsOf: pieces)
        }
        let coalesced = coalesceTouching(next)
        guard !sameSegmentList(coalesced, segments) else { return false }
        segments = coalesced
        return true
    }

    private func trimBoundaries(
        keyframes: [TimeInterval],
        spans: [TimeRange],
        total: TimeInterval
    ) -> [TimeInterval]? {
        var foundKeyframe = false
        var bounds: [TimeInterval] = [0, total]
        for key in keyframes where key.isFinite {
            guard let visible = visibleTime(of: key, spans: spans, total: total) else { continue }
            bounds.append(visible)
            foundKeyframe = true
        }
        guard foundKeyframe else { return nil }
        return uniqueSorted(bounds)
    }

    /// Visible time of a source keyframe that still lies on the visible timeline, including the final end.
    private func visibleTime(of source: TimeInterval, spans: [TimeRange], total: TimeInterval) -> TimeInterval? {
        var cursor = 0.0
        for (index, span) in spans.enumerated() {
            if source >= span.start && source < span.end {
                return cursor + (source - span.start)
            }
            if index == spans.count - 1 && abs(source - span.end) <= editSliver {
                return total
            }
            cursor += span.duration
        }
        return nil
    }

    private func sourceRange(
        coveringVisibleStart start: TimeInterval,
        end: TimeInterval,
        spans: [TimeRange]
    ) -> TimeRange? {
        var cursor = 0.0
        var sourceStart: TimeInterval?
        var sourceEnd: TimeInterval?
        for span in spans {
            let segStart = cursor
            let segEnd = cursor + span.duration
            cursor = segEnd
            let overlapStart = max(start, segStart)
            let overlapEnd = min(end, segEnd)
            guard overlapEnd - overlapStart > editSliver else { continue }
            let srcStart = span.start + (overlapStart - segStart)
            let srcEnd = span.start + (overlapEnd - segStart)
            if sourceStart == nil { sourceStart = srcStart }
            sourceEnd = srcEnd
        }
        guard let sourceStart, let sourceEnd, sourceEnd - sourceStart > editSliver else { return nil }
        return TimeRange(start: sourceStart, end: sourceEnd)
    }

    private func firstBoundary(atOrAfter time: TimeInterval, _ boundaries: [TimeInterval]) -> TimeInterval? {
        boundaries.first { $0 >= time - editSliver }
    }

    private func lastBoundary(atOrBefore time: TimeInterval, _ boundaries: [TimeInterval]) -> TimeInterval? {
        boundaries.last { $0 <= time + editSliver }
    }

    private func uniqueSorted(_ values: [TimeInterval]) -> [TimeInterval] {
        var result: [TimeInterval] = []
        for value in values.filter(\.isFinite).sorted() {
            if let last = result.last, abs(value - last) <= editSliver { continue }
            result.append(value)
        }
        return result
    }

    private func subtracting(_ segment: EditSegment, _ cut: TimeRange) -> [EditSegment] {
        let overlapStart = max(segment.inPoint, cut.start)
        let overlapEnd = min(segment.outPoint, cut.end)
        guard overlapEnd - overlapStart > editSliver else { return [segment] }
        var pieces: [EditSegment] = []
        if overlapStart - segment.inPoint > editSliver {
            pieces.append(EditSegment(
                sourceURL: segment.sourceURL,
                inPoint: segment.inPoint,
                outPoint: overlapStart
            ))
        }
        if segment.outPoint - overlapEnd > editSliver {
            pieces.append(EditSegment(
                sourceURL: segment.sourceURL,
                inPoint: overlapEnd,
                outPoint: segment.outPoint
            ))
        }
        return pieces
    }

    private func coalesceTouching(_ incoming: [EditSegment]) -> [EditSegment] {
        var result: [EditSegment] = []
        for segment in incoming {
            if let last = result.last,
               last.sourceURL.path == segment.sourceURL.path,
               abs(last.outPoint - segment.inPoint) <= editSliver {
                result[result.count - 1] = EditSegment(
                    id: last.id,
                    sourceURL: last.sourceURL,
                    inPoint: last.inPoint,
                    outPoint: max(last.outPoint, segment.outPoint)
                )
            } else {
                result.append(segment)
            }
        }
        return result
    }

    private func sameSegmentList(_ lhs: [EditSegment], _ rhs: [EditSegment]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (left, right) in zip(lhs, rhs) {
            if left.sourceURL.path != right.sourceURL.path { return false }
            if abs(left.inPoint - right.inPoint) > editSliver { return false }
            if abs(left.outPoint - right.outPoint) > editSliver { return false }
        }
        return true
    }
}

private struct PlacedSegment {
    var index: Int
    var segment: EditSegment
    var timelineStart: TimeInterval
}
