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
}

public struct MediaAsset: Equatable, Sendable {
    public let url: URL
    public let formatName: String?
    public let duration: TimeInterval?
    public let bitrate: Int64?
    public let streams: [MediaStream]
    public let keyframes: [TimeInterval]
    
    public func nearestKeyframe(to time: TimeInterval) -> TimeInterval {
        guard !keyframes.isEmpty else { return time }
        var low = 0
        var high = keyframes.count - 1
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid] < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low > 0 && abs(keyframes[low - 1] - time) < abs(keyframes[low] - time) {
            return keyframes[low - 1]
        }
        return keyframes[low]
    }
}

public struct EditSegment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var sourceURL: URL
    public var inPoint: TimeInterval
    public var outPoint: TimeInterval
    
    public init(id: UUID = UUID(), sourceURL: URL, inPoint: TimeInterval, outPoint: TimeInterval) {
        self.id = id
        self.sourceURL = sourceURL
        self.inPoint = inPoint
        self.outPoint = outPoint
    }
}

public struct ProjectTimeline: Equatable, Sendable {
    public var segments: [EditSegment]
    public var selectedStreamIndices: Set<Int>
    public var fixTimecodeBreaks: Bool
    
    public init(segments: [EditSegment] = [], selectedStreamIndices: Set<Int> = [], fixTimecodeBreaks: Bool = false) {
        self.segments = segments
        self.selectedStreamIndices = selectedStreamIndices
        self.fixTimecodeBreaks = fixTimecodeBreaks
    }
    
    public mutating func cut(range cutStart: TimeInterval, cutEnd: TimeInterval) {
        var newSegments: [EditSegment] = []
        for seg in segments {
            if seg.outPoint <= cutStart || seg.inPoint >= cutEnd {
                newSegments.append(seg)
            } else {
                if seg.inPoint < cutStart {
                    newSegments.append(EditSegment(sourceURL: seg.sourceURL, inPoint: seg.inPoint, outPoint: cutStart))
                }
                if seg.outPoint > cutEnd {
                    newSegments.append(EditSegment(sourceURL: seg.sourceURL, inPoint: cutEnd, outPoint: seg.outPoint))
                }
            }
        }
        segments = newSegments
    }
}
