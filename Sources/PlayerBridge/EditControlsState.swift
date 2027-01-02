import Foundation
import MediaCore

public struct EditControlsState: Equatable, Sendable {
    public static func canMark(isReady: Bool, duration: TimeInterval) -> Bool {
        isReady && duration > 0
    }

    public static func canCut(
        isReady: Bool,
        duration: TimeInterval,
        inMark: TimeInterval?,
        outMark: TimeInterval?,
        cutRangeAvailable: Bool = true
    ) -> Bool {
        guard canMark(isReady: isReady, duration: duration), cutRangeAvailable else {
            return false
        }
        switch (inMark, outMark) {
        case let (inMark?, outMark?):
            return inMark < outMark
        case (nil, nil):
            return false
        default:
            return TimelineSelection.range(inMark: inMark, outMark: outMark, duration: duration) != nil
        }
    }

    public static func markInHelp(canMark: Bool) -> String {
        canMark ? "Mark In (I)" : "No file open"
    }

    public static func markOutHelp(canMark: Bool) -> String {
        canMark ? "Mark Out (O)" : "No file open"
    }

    /// Both marks, one opened source, and a snapped range that actually changes the visible timeline.
    public static func canTrim(
        isReady: Bool,
        singleSource: Bool,
        inMark: TimeInterval?,
        outMark: TimeInterval?,
        hasSnappedChange: Bool
    ) -> Bool {
        guard isReady, singleSource, hasSnappedChange, let inMark, let outMark else { return false }
        return inMark < outMark
    }

    /// Trim is a timeline command. Editable text and other windows leave it off.
    public static func trimMenuEnabled(canTrim: Bool, focus: CutShortcut.Focus) -> Bool {
        focus == .player && CutShortcut.menuEnabled(canCut: canTrim, focus: focus)
    }

    /// Enabled while a trim is on the stack, including when the visible timeline is empty.
    public static func canRevertTrimming(isReady: Bool, trimActive: Bool) -> Bool {
        isReady && trimActive
    }

    public static func canRevertAll(timelineEdited: Bool, trimActive: Bool) -> Bool {
        timelineEdited || trimActive
    }

    /// Keeps the source frame when it is still visible. Otherwise the nearest visible boundary, earlier on a tie.
    public static func visiblePlayhead(sourceTime: TimeInterval, timeline: ProjectTimeline) -> TimeInterval {
        guard sourceTime.isFinite else { return 0 }
        if let mapped = timeline.sourceTimeToVisibleTime(sourceTime) {
            return mapped
        }
        let spans = timeline.visibleSegments
        guard let first = spans.first else { return 0 }
        var bestVisible = 0.0
        var bestDistance = abs(sourceTime - first.start)
        var cursor = 0.0
        for span in spans {
            let candidates = [
                (span.start, cursor),
                (span.end, cursor + span.duration),
            ]
            for (source, visible) in candidates {
                let distance = abs(sourceTime - source)
                let nearer = distance < bestDistance - 0.000_5
                let tieEarlier = abs(distance - bestDistance) <= 0.000_5 && visible < bestVisible - 0.000_5
                if nearer || tieEarlier {
                    bestDistance = distance
                    bestVisible = visible
                }
            }
            cursor += span.duration
        }
        return bestVisible
    }

    public static func cutHelp(canMark: Bool, canCut: Bool, preserveGOPsBlocksCut: Bool = false) -> String {
        if canCut {
            return "Cut (⌘X)"
        }
        if preserveGOPsBlocksCut {
            return "Selection is inside one GOP; turn off Preserve GOPs to cut it."
        }
        if !canMark {
            return "No file open"
        }
        return "Set In or Out to cut"
    }
}
