import Foundation

public enum EditAction: Equatable, Sendable {
    case markIn
    case markOut
    case cut
    case trim
    case revertTrimming
    case revertAll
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

/// A bounded edit stack with redo support.
public struct EditHistory: Equatable, Sendable {
    public static let limit = 10

    private var undoStack: [Slot] = []
    private var redoStack: [Slot] = []

    public init() {}

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    public var canRedo: Bool {
        !redoStack.isEmpty
    }

    public var undoMenuTitle: String {
        switch undoStack.last?.action {
        case .markIn:
            "Undo Mark In"
        case .markOut:
            "Undo Mark Out"
        case .cut:
            "Undo Cut"
        case .trim:
            "Undo Trim"
        case .revertTrimming:
            "Undo Revert Trimming"
        case .revertAll:
            "Undo Revert All Changes"
        case nil:
            "Undo"
        }
    }

    public var redoMenuTitle: String {
        switch redoStack.last?.action {
        case .markIn:
            "Redo Mark In"
        case .markOut:
            "Redo Mark Out"
        case .cut:
            "Redo Cut"
        case .trim:
            "Redo Trim"
        case .revertTrimming:
            "Redo Revert Trimming"
        case .revertAll:
            "Redo Revert All Changes"
        case nil:
            "Redo"
        }
    }

    /// Cut and Trim pause and seek back to the saved playhead. Marks do not.
    public var seeksPlayhead: Bool {
        guard let action = undoStack.last?.action else { return false }
        return Self.seeksPlayhead(action)
    }

    /// Stores `before` when the action actually changed the edit. A repeated mark or a cut that does nothing leaves the slot alone.
    @discardableResult
    public mutating func record(action: EditAction, before: EditState, after: EditState) -> Bool {
        guard Self.replacesSlot(action: action, before: before, after: after) else { return false }
        undoStack.append(Slot(action: action, before: before, after: after))
        if undoStack.count > Self.limit {
            undoStack.removeFirst(undoStack.count - Self.limit)
        }
        redoStack.removeAll()
        return true
    }

    /// Returns the state to restore and moves the edit onto the redo stack.
    public mutating func undo() -> EditRestoration? {
        guard let slot = undoStack.popLast() else { return nil }
        redoStack.append(slot)
        return EditRestoration(
            action: slot.action,
            state: slot.before,
            seeksPlayhead: Self.seeksPlayhead(slot.action)
        )
    }

    /// Reapplies the most recently undone edit.
    public mutating func redo() -> EditRestoration? {
        guard let slot = redoStack.popLast() else { return nil }
        undoStack.append(slot)
        return EditRestoration(
            action: slot.action,
            state: slot.after,
            seeksPlayhead: Self.seeksPlayhead(slot.action)
        )
    }

    public mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    /// A marker drag is not an undo step. If it moved a mark, drop the slot so undo cannot throw the drag away.
    public mutating func invalidateMarksIfChanged(from previous: MarkPair, to current: MarkPair) {
        if previous != current {
            undoStack.removeAll()
            redoStack.removeAll()
        }
    }

    private static func seeksPlayhead(_ action: EditAction) -> Bool {
        switch action {
        case .cut, .trim, .revertTrimming, .revertAll:
            true
        case .markIn, .markOut:
            false
        }
    }

    private static func replacesSlot(action: EditAction, before: EditState, after: EditState) -> Bool {
        switch action {
        case .markIn, .markOut:
            return before.marks != after.marks
        case .cut:
            guard before.marks.inMark != nil || before.marks.outMark != nil else { return false }
            return before.timeline != after.timeline
        case .trim:
            guard before.marks.inMark != nil, before.marks.outMark != nil else { return false }
            return before.timeline != after.timeline
        case .revertTrimming:
            return before.timeline != after.timeline
        case .revertAll:
            return before.timeline != after.timeline
        }
    }

    private struct Slot: Equatable, Sendable {
        var action: EditAction
        var before: EditState
        var after: EditState
    }
}
