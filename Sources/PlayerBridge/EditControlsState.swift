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
