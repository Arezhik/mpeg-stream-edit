import Foundation

public struct MediaStream: Equatable, Sendable, Identifiable {
    public let id: Int
    public let index: Int
    public let codecType: String
    public let codecName: String?
    public let width: Int?
    public let height: Int?
    public let frameRate: Double?
    public let duration: TimeInterval?
    public let bitrate: Int64?
    public let language: String?
    public let channels: Int?
    public let sampleRate: Int?

    public init(
        id: Int,
        index: Int,
        codecType: String,
        codecName: String?,
        width: Int?,
        height: Int?,
        frameRate: Double?,
        duration: TimeInterval?,
        bitrate: Int64?,
        language: String?,
        channels: Int?,
        sampleRate: Int?
    ) {
        self.id = id
        self.index = index
        self.codecType = codecType
        self.codecName = codecName
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.duration = duration
        self.bitrate = bitrate
        self.language = language
        self.channels = channels
        self.sampleRate = sampleRate
    }
}

public struct MediaAsset: Equatable, Sendable {
    public let url: URL
    public let formatName: String?
    public let duration: TimeInterval?
    public let bitrate: Int64?
    public let streams: [MediaStream]
    /// Sorted, unique packet times for the video stream. Empty when the file has no index.
    public let keyframes: [TimeInterval]
    public let timecodeBreaks: [TimecodeBreak]
    /// True when the first video stream's `field_order` is `tt`, `bb`, `tb`, or `bt`.
    public let isInterlaced: Bool

    public init(
        url: URL,
        formatName: String?,
        duration: TimeInterval?,
        bitrate: Int64?,
        streams: [MediaStream],
        keyframes: [TimeInterval],
        isInterlaced: Bool = false,
        timecodeBreaks: [TimecodeBreak] = []
    ) {
        self.url = url
        self.formatName = formatName
        self.duration = duration
        self.bitrate = bitrate
        self.streams = streams
        var seen = Set<TimeInterval>()
        self.keyframes = keyframes.filter { seen.insert($0).inserted }.sorted()
        self.isInterlaced = isInterlaced
        self.timecodeBreaks = timecodeBreaks
    }

    /// New keyframe index. Probe facts, including `isInterlaced`, stay as they are.
    public func replacingKeyframes(_ keyframes: [TimeInterval]) -> MediaAsset {
        MediaAsset(
            url: url,
            formatName: formatName,
            duration: duration,
            bitrate: bitrate,
            streams: streams,
            keyframes: keyframes,
            isInterlaced: isInterlaced,
            timecodeBreaks: timecodeBreaks
        )
    }

    public func replacingTimecodeBreaks(_ timecodeBreaks: [TimecodeBreak]) -> MediaAsset {
        MediaAsset(
            url: url,
            formatName: formatName,
            duration: duration,
            bitrate: bitrate,
            streams: streams,
            keyframes: keyframes,
            isInterlaced: isInterlaced,
            timecodeBreaks: timecodeBreaks
        )
    }

    /// In marks use `.backward` so the keep never starts later than the user asked.
    /// Out marks use `.forward` so the keep never ends earlier.
    public func snap(_ time: TimeInterval, direction: SnapDirection, fps: Double) -> SnapResult {
        var sample = time
        if sample < 0 { sample = 0 }
        if let duration, sample > duration { sample = duration }
        let rate = fps > 1 ? fps : 30

        let index: Int?
        switch direction {
        case .backward:
            index = lastKeyframe(atOrBefore: sample)
        case .forward:
            index = firstKeyframe(atOrAfter: sample)
        }
        guard let index else {
            return SnapResult(time: sample, frames: 0, direction: direction, landedOnKeyframe: false)
        }
        let snapped = keyframes[index]
        let frames = Int((abs(snapped - sample) * rate).rounded())
        return SnapResult(time: snapped, frames: frames, direction: direction, landedOnKeyframe: true)
    }

    private func lastKeyframe(atOrBefore time: TimeInterval) -> Int? {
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
        return low == 0 ? nil : low - 1
    }

    private func firstKeyframe(atOrAfter time: TimeInterval) -> Int? {
        var low = 0
        var high = keyframes.count
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid] < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low == keyframes.count ? nil : low
    }
}

public enum SnapDirection: Equatable, Sendable {
    case backward
    case forward
}

public struct SnapResult: Equatable, Sendable {
    public var time: TimeInterval
    /// How far the mark moved, in frames at the given rate. Zero when it was already on a keyframe.
    public var frames: Int
    public var direction: SnapDirection
    /// False when the index has no keyframe in that direction. `time` is then unchanged.
    public var landedOnKeyframe: Bool
}

public struct EditSegment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var sourceURL: URL
    /// Source time, inclusive.
    public var inPoint: TimeInterval
    /// Source time, exclusive.
    public var outPoint: TimeInterval

    public init(id: UUID = UUID(), sourceURL: URL, inPoint: TimeInterval, outPoint: TimeInterval) {
        self.id = id
        self.sourceURL = sourceURL
        self.inPoint = inPoint
        self.outPoint = outPoint
    }

    public var duration: TimeInterval {
        let span = outPoint - inPoint
        return span > 0 ? span : 0
    }
}

public enum TimecodeStream: String, Equatable, Sendable {
    case video
    case audio

    public var label: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        }
    }
}

public struct TimecodeBreak: Equatable, Sendable, Identifiable {
    public var id: String {
        "\(stream.rawValue)-\(previousPTS)-\(nextPTS)"
    }
    public let stream: TimecodeStream
    public let previousPTS: TimeInterval
    public let nextPTS: TimeInterval
    public let delta: TimeInterval
    /// Byte offset of the packet at `nextPTS`, when the scan included `pos`.
    public let nextPacketPosition: Int64?

    public init(
        previousPTS: TimeInterval,
        nextPTS: TimeInterval,
        stream: TimecodeStream = .video,
        nextPacketPosition: Int64? = nil
    ) {
        self.stream = stream
        self.previousPTS = previousPTS
        self.nextPTS = nextPTS
        self.delta = nextPTS - previousPTS
        self.nextPacketPosition = nextPacketPosition
    }
}

public struct TimelinePoint: Equatable, Sendable {
    public var segmentID: UUID
    public var sourceURL: URL
    public var sourceTime: TimeInterval
    public var timelineTime: TimeInterval
}

public struct TimelineSegmentRow: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var segmentID: UUID
    public var sourceName: String
    public var timelineStart: TimeInterval
    public var timelineEnd: TimeInterval
    public var sourceIn: TimeInterval
    public var sourceOut: TimeInterval

    public var duration: TimeInterval {
        timelineEnd - timelineStart
    }

    public init(
        id: UUID = UUID(),
        segmentID: UUID,
        sourceName: String,
        timelineStart: TimeInterval,
        timelineEnd: TimeInterval,
        sourceIn: TimeInterval,
        sourceOut: TimeInterval
    ) {
        self.id = id
        self.segmentID = segmentID
        self.sourceName = sourceName
        self.timelineStart = timelineStart
        self.timelineEnd = timelineEnd
        self.sourceIn = sourceIn
        self.sourceOut = sourceOut
    }
}

public enum TimecodeParser {
    public static func seconds(_ text: String, fps: Double) -> TimeInterval? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        if value.contains(":") {
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 4 {
                guard parts.count == 4,
                      let hours = Int(parts[0]), hours >= 0,
                      let minutes = Int(parts[1]), (0...59).contains(minutes),
                      let seconds = Int(parts[2]), (0...59).contains(seconds),
                      let frames = Int(parts[3]), frames >= 0 else {
                    return nil
                }
                let frameRate = fps > 1 ? fps : 30
                let frameCount = max(1, Int(frameRate.rounded()))
                guard frames < frameCount else { return nil }
                let result = TimeInterval(hours) * 3600
                    + TimeInterval(minutes * 60 + seconds)
                    + TimeInterval(frames) / frameRate
                return result.isFinite ? result : nil
            }

            if parts.count == 3 {
                guard let hours = Int(parts[0]), hours >= 0,
                      let minutes = Int(parts[1]), (0...59).contains(minutes),
                      let decimal = Double(parts[2]) else {
                    return nil
                }
                let seconds = decimal
                guard seconds >= 0, seconds < 60 else { return nil }
                let result = TimeInterval(hours) * 3600
                    + TimeInterval(minutes * 60)
                    + seconds
                return result.isFinite ? result : nil
            }

            if parts.count == 2 {
                // Minutes may omit a leading zero ("5:12"). Seconds stay two digits so "1:2" is rejected.
                guard !parts[0].isEmpty, parts[1].count == 2,
                      let minutes = Int(parts[0]), minutes >= 0,
                      let seconds = Int(parts[1]), (0...59).contains(seconds) else {
                    return nil
                }
                return TimeInterval(minutes * 60 + seconds)
            }
        }

        return nil
    }
}

/// Half-open source range [start, end), in seconds on the rebased source clock.
public struct TimeRange: Hashable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }

    /// `end - start` when both ends are finite and the span is positive. Otherwise 0.
    public var duration: TimeInterval {
        guard start.isFinite, end.isFinite, end > start else { return 0 }
        return end - start
    }
}

/// Kept spans in play order. Timeline time is the concatenation of those spans.
/// Segment in/out points stay in source time, so a second file that starts at
/// timeline 00:10:00 still has its own source times.
public struct ProjectTimeline: Equatable, Sendable {
    public var segments: [EditSegment]
    /// Empty means every video stream and every audio stream. Otherwise ffprobe stream indexes.
    public var selectedStreamIndices: Set<Int>
    /// Broken DVD timestamps are the common case, so repair is on unless turned off.
    public var fixTimecodeBreaks: Bool
    /// Preserve packet frames instead of dropping them when repairing timestamp jumps.
    public var preserveFramesOnTimecodeBreaks: Bool
    /// Nested trims. The last range is the active window. Empty means the full edit.
    public private(set) var trimStack: [TimeRange] = []

    public init(
        segments: [EditSegment] = [],
        selectedStreamIndices: Set<Int> = [],
        fixTimecodeBreaks: Bool = true,
        preserveFramesOnTimecodeBreaks: Bool = false
    ) {
        self.segments = segments
        self.selectedStreamIndices = selectedStreamIndices
        self.fixTimecodeBreaks = fixTimecodeBreaks
        self.preserveFramesOnTimecodeBreaks = preserveFramesOnTimecodeBreaks
    }

    public static func whole(url: URL, duration: TimeInterval) -> ProjectTimeline {
        ProjectTimeline(segments: [EditSegment(sourceURL: url, inPoint: 0, outPoint: duration)])
    }

    public var duration: TimeInterval {
        segments.reduce(0) { $0 + $1.duration }
    }

    public var segmentRows: [TimelineSegmentRow] {
        var cursor = 0.0
        var rows: [TimelineSegmentRow] = []
        for segment in segments {
            let start = cursor
            let end = start + segment.duration
            cursor = end
            rows.append(TimelineSegmentRow(
                id: segment.id,
                segmentID: segment.id,
                sourceName: segment.sourceURL.lastPathComponent,
                timelineStart: start,
                timelineEnd: end,
                sourceIn: segment.inPoint,
                sourceOut: segment.outPoint
            ))
        }
        return rows
    }

    public func point(at timelineTime: TimeInterval) -> TimelinePoint? {
        guard timelineTime >= 0 else { return nil }
        var cursor = 0.0
        for (offset, segment) in segments.enumerated() {
            let end = cursor + segment.duration
            let isLast = offset == segments.count - 1
            if timelineTime < end || (isLast && timelineTime <= end + editSliver) {
                if timelineTime > end + editSliver { return nil }
                let local = min(max(timelineTime, cursor), end) - cursor
                return TimelinePoint(
                    segmentID: segment.id,
                    sourceURL: segment.sourceURL,
                    sourceTime: segment.inPoint + local,
                    timelineTime: min(timelineTime, end)
                )
            }
            cursor = end
        }
        return nil
    }

    /// Removes a timeline range and closes the gap. Source times on other files stay put.
    public mutating func remove(from timelineStart: TimeInterval, to timelineEnd: TimeInterval) {
        guard let range = clamped(timelineStart, timelineEnd) else { return }
        segments = pieces(from: range.0, to: range.1, keepingOverlap: false)
    }

    /// Keeps only a timeline range. A zero-length range does not wipe the movie.
    public mutating func keep(from timelineStart: TimeInterval, to timelineEnd: TimeInterval) {
        guard let range = clamped(timelineStart, timelineEnd) else { return }
        segments = pieces(from: range.0, to: range.1, keepingOverlap: true)
    }

    private func clamped(_ start: TimeInterval, _ end: TimeInterval) -> (TimeInterval, TimeInterval)? {
        var lower = min(start, end)
        var upper = max(start, end)
        if lower < 0 { lower = 0 }
        let total = duration
        if upper > total { upper = total }
        if upper - lower <= editSliver { return nil }
        return (lower, upper)
    }

    private func pieces(from rangeStart: TimeInterval, to rangeEnd: TimeInterval, keepingOverlap: Bool) -> [EditSegment] {
        var kept: [EditSegment] = []
        var cursor = 0.0
        for segment in segments {
            let segStart = cursor
            let segEnd = cursor + segment.duration
            cursor = segEnd
            let overlapStart = max(rangeStart, segStart)
            let overlapEnd = min(rangeEnd, segEnd)
            let overlaps = overlapEnd - overlapStart > editSliver

            func source(_ timeline: TimeInterval) -> TimeInterval {
                segment.inPoint + (timeline - segStart)
            }

            if !overlaps {
                if !keepingOverlap { kept.append(segment) }
                continue
            }
            if keepingOverlap {
                let start = source(overlapStart)
                let end = source(overlapEnd)
                if end - start > editSliver {
                    kept.append(EditSegment(sourceURL: segment.sourceURL, inPoint: start, outPoint: end))
                }
                continue
            }
            if overlapStart - segStart > editSliver {
                kept.append(EditSegment(sourceURL: segment.sourceURL, inPoint: segment.inPoint, outPoint: source(overlapStart)))
            }
            if segEnd - overlapEnd > editSliver {
                kept.append(EditSegment(sourceURL: segment.sourceURL, inPoint: source(overlapEnd), outPoint: segment.outPoint))
            }
        }
        return kept
    }

    /// Timeline time of the playhead after `remove(from:to:)`. A cut that does nothing leaves it.
    public func playhead(afterRemovingFrom start: TimeInterval, to end: TimeInterval, was playhead: TimeInterval) -> TimeInterval {
        guard let range = clamped(start, end) else {
            return min(max(playhead, 0), duration)
        }
        let span = range.1 - range.0
        let next: TimeInterval
        if playhead >= range.0 && playhead < range.1 {
            next = range.0
        } else if playhead >= range.1 {
            next = playhead - span
        } else {
            next = playhead
        }
        let remaining = duration - span
        if next < 0 || remaining <= 0 { return 0 }
        if next > remaining { return remaining }
        return next
    }

    /// Source spans still in the edit, in play order.
    public var keptSegments: [TimeRange] {
        segments.compactMap { segment in
            let range = TimeRange(start: segment.inPoint, end: segment.outPoint)
            return range.duration > editSliver ? range : nil
        }
    }

    /// Kept spans clipped to the active trim. The full edit when nothing is trimmed.
    public var visibleSegments: [TimeRange] {
        guard let window = trimStack.last else { return keptSegments }
        return intersecting(keptSegments, window)
    }

    /// Timeline playback and export see. Segment IDs and settings stay. The copy has no trim stack.
    public var visibleTimeline: ProjectTimeline {
        guard !trimStack.isEmpty, let window = trimStack.last else { return self }
        let pieces = segments.compactMap { segment -> EditSegment? in
            let start = max(segment.inPoint, window.start)
            let end = min(segment.outPoint, window.end)
            guard end - start > editSliver else { return nil }
            return EditSegment(
                id: segment.id,
                sourceURL: segment.sourceURL,
                inPoint: start,
                outPoint: end
            )
        }
        return ProjectTimeline(
            segments: pieces,
            selectedStreamIndices: selectedStreamIndices,
            fixTimecodeBreaks: fixTimecodeBreaks,
            preserveFramesOnTimecodeBreaks: preserveFramesOnTimecodeBreaks
        )
    }

    /// Pushes a source window. Rejects a no-op, an empty overlap, or a range outside the active trim.
    @discardableResult
    public mutating func trim(to range: TimeRange) -> Bool {
        guard canTrim(to: range) else { return false }
        trimStack.append(range)
        return true
    }

    /// Pops one trim. Kept segments stay as they are.
    @discardableResult
    public mutating func undoTrim() -> Bool {
        guard !trimStack.isEmpty else { return false }
        trimStack.removeLast()
        return true
    }

    /// Clears every trim. Kept segments stay as they are.
    @discardableResult
    public mutating func revertTrimming() -> Bool {
        guard !trimStack.isEmpty else { return false }
        trimStack.removeAll()
        return true
    }

    /// Visible timeline time onto the source clock. Finite input is clamped to the visible duration.
    /// An internal join lands on the start of the next visible span. The exact end lands on the last span's end.
    public func visibleTimeToSourceTime(_ time: TimeInterval) -> TimeInterval? {
        guard time.isFinite else { return nil }
        let spans = visibleSegments
        let total = spans.reduce(0.0) { $0 + $1.duration }
        guard total > editSliver else { return nil }
        let clamped = min(max(time, 0), total)
        var cursor = 0.0
        for (index, span) in spans.enumerated() {
            let end = cursor + span.duration
            let isLast = index == spans.count - 1
            if clamped < end || (isLast && clamped <= end) {
                let local = min(max(clamped, cursor), end) - cursor
                return span.start + local
            }
            cursor = end
        }
        return nil
    }

    /// Source time onto the visible clock. Cut, hidden, and non-finite times are nil.
    /// The end of the last visible span maps to the visible duration. An earlier end that borders a gap does not,
    /// unless that instant is also the start of the next span.
    public func sourceTimeToVisibleTime(_ time: TimeInterval) -> TimeInterval? {
        guard time.isFinite else { return nil }
        let spans = visibleSegments
        guard !spans.isEmpty else { return nil }
        var cursor = 0.0
        for (index, span) in spans.enumerated() {
            if time >= span.start && time < span.end {
                return cursor + (time - span.start)
            }
            if index == spans.count - 1 && time == span.end {
                return cursor + span.duration
            }
            cursor += span.duration
        }
        return nil
    }

    func canTrim(to range: TimeRange) -> Bool {
        guard range.start.isFinite, range.end.isFinite else { return false }
        guard range.end - range.start > editSliver else { return false }
        if let active = trimStack.last {
            guard range.start >= active.start - editSliver,
                  range.end <= active.end + editSliver else { return false }
            if abs(range.start - active.start) <= editSliver,
               abs(range.end - active.end) <= editSliver {
                return false
            }
        }
        let projected = intersecting(keptSegments, range)
        guard !projected.isEmpty else { return false }
        if sameRanges(projected, visibleSegments) { return false }
        return true
    }

    private func intersecting(_ ranges: [TimeRange], _ window: TimeRange) -> [TimeRange] {
        ranges.compactMap { segment in
            let start = max(segment.start, window.start)
            let end = min(segment.end, window.end)
            guard end - start > editSliver else { return nil }
            return TimeRange(start: start, end: end)
        }
    }

    private func sameRanges(_ lhs: [TimeRange], _ rhs: [TimeRange]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (left, right) in zip(lhs, rhs) {
            if abs(left.start - right.start) > editSliver || abs(left.end - right.end) > editSliver {
                return false
            }
        }
        return true
    }
}

let editSliver = 0.000_5
