import Foundation

public enum EditAction: Equatable, Sendable {
    case markIn
    case markOut
    case cut
    case trim
}

/// Edit state captured before a Mark In, Mark Out, Cut, or later Trim.
public struct EditState: Equatable, Sendable {
    public var marks: MarkPair
    public var markNote: String?
    public var timeline: ProjectTimeline
    public var timelineEdited: Bool
    public var playhead: TimeInterval

    public init(
        marks: MarkPair,
        markNote: String?,
        timeline: ProjectTimeline,
        timelineEdited: Bool,
        playhead: TimeInterval
    ) {
        self.marks = marks
        self.markNote = markNote
        self.timeline = timeline
        self.timelineEdited = timelineEdited
        self.playhead = playhead
    }
}

/// What one undo puts back. Mark actions do not seek. Cut and Trim do.
public struct EditRestoration: Equatable, Sendable {
    public var action: EditAction
    public var state: EditState
    public var seeksPlayhead: Bool

    public init(action: EditAction, state: EditState, seeksPlayhead: Bool) {
        self.action = action
        self.state = state
        self.seeksPlayhead = seeksPlayhead
    }
}

/// One undo slot. A new successful edit replaces it. There is no redo.
public struct EditHistory: Equatable, Sendable {
    public static let limit = 1

    private var slot: Slot?

    public init() {}

    public var canUndo: Bool {
        slot != nil
    }

    public var undoMenuTitle: String {
        switch slot?.action {
        case .markIn:
            "Undo Mark In"
        case .markOut:
            "Undo Mark Out"
        case .cut:
            "Undo Cut"
        case .trim:
            "Undo Trim"
        case nil:
            "Undo"
        }
    }

    /// Cut and Trim pause and seek back to the saved playhead. Marks do not.
    public var seeksPlayhead: Bool {
        guard let action = slot?.action else { return false }
        return Self.seeksPlayhead(action)
    }

    /// Stores `before` when the action actually changed the edit. A repeated mark or a cut that does nothing leaves the slot alone.
    @discardableResult
    public mutating func record(action: EditAction, before: EditState, after: EditState) -> Bool {
        guard Self.replacesSlot(action: action, before: before, after: after) else { return false }
        slot = Slot(action: action, state: before)
        return true
    }

    /// Returns the saved state and empties the slot. A second call does nothing.
    public mutating func undo() -> EditRestoration? {
        guard let slot else { return nil }
        self.slot = nil
        return EditRestoration(
            action: slot.action,
            state: slot.state,
            seeksPlayhead: Self.seeksPlayhead(slot.action)
        )
    }

    public mutating func clear() {
        slot = nil
    }

    /// A marker drag is not an undo step. If it moved a mark, drop the slot so undo cannot throw the drag away.
    public mutating func invalidateMarksIfChanged(from previous: MarkPair, to current: MarkPair) {
        if previous != current {
            slot = nil
        }
    }

    private static func seeksPlayhead(_ action: EditAction) -> Bool {
        switch action {
        case .cut, .trim:
            true
        case .markIn, .markOut:
            false
        }
    }

    private static func replacesSlot(action: EditAction, before: EditState, after: EditState) -> Bool {
        switch action {
        case .markIn, .markOut:
            return before.marks != after.marks
        case .cut, .trim:
            guard before.marks.inMark != nil, before.marks.outMark != nil else { return false }
            return before.timeline != after.timeline
        }
    }

    private struct Slot: Equatable, Sendable {
        var action: EditAction
        var state: EditState
    }
}
