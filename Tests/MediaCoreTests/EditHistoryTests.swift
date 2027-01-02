import XCTest
@testable import MediaCore

final class EditHistoryTests: XCTestCase {
    private let file = URL(fileURLWithPath: "/tmp/test.mpg")

    func testMarkInFromNilThenUndoRestoresPreviousPairWithoutSeeking() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let before = state(marks: MarkPair(inMark: nil, outMark: nil), timeline: timeline, playhead: 1.2)
        let placed = timeline.placing(.markIn, at: 1.2, inMark: nil, outMark: nil)
        let after = state(marks: placed, timeline: timeline, playhead: 1.2)

        var history = EditHistory()
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.undoMenuTitle, "Undo")
        XCTAssertFalse(history.seeksPlayhead)
        XCTAssertTrue(history.record(action: .markIn, before: before, after: after))

        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(history.undoMenuTitle, "Undo Mark In")
        XCTAssertFalse(history.seeksPlayhead)

        let restored = history.undo()
        XCTAssertEqual(restored?.action, .markIn)
        XCTAssertEqual(restored?.state.marks, before.marks)
        XCTAssertEqual(restored?.state.markNote, before.markNote)
        XCTAssertEqual(restored?.state.playhead, 1.2)
        XCTAssertEqual(restored?.seeksPlayhead, false)
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.undoMenuTitle, "Undo")
        XCTAssertFalse(history.seeksPlayhead)
        XCTAssertNil(history.undo())
    }

    func testMarkInThenMarkOutReplacesTheSlot() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let empty = state(marks: MarkPair(inMark: nil, outMark: nil), timeline: timeline, playhead: 1)
        let markedIn = timeline.placing(.markIn, at: 1, inMark: nil, outMark: nil)
        let afterIn = state(marks: markedIn, timeline: timeline, playhead: 1)
        let markedOut = timeline.placing(.markOut, at: 4, inMark: markedIn.inMark, outMark: markedIn.outMark)
        let afterOut = state(marks: markedOut, markNote: "kept", timeline: timeline, playhead: 4)

        var history = EditHistory()
        XCTAssertTrue(history.record(action: .markIn, before: empty, after: afterIn))
        XCTAssertTrue(history.record(action: .markOut, before: afterIn, after: afterOut))
        XCTAssertEqual(history.undoMenuTitle, "Undo Mark Out")
        XCTAssertFalse(history.seeksPlayhead)

        let restored = history.undo()
        XCTAssertEqual(restored?.action, .markOut)
        XCTAssertEqual(restored?.state.marks.inMark, 1)
        XCTAssertNil(restored?.state.marks.outMark)
        XCTAssertEqual(restored?.seeksPlayhead, false)
        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(history.undoMenuTitle, "Undo Mark In")

        let earlier = history.undo()
        XCTAssertEqual(earlier?.action, .markIn)
        XCTAssertNil(earlier?.state.marks.inMark)
        XCTAssertNil(earlier?.state.marks.outMark)
        XCTAssertEqual(earlier?.state.playhead, 1)
        XCTAssertEqual(earlier?.seeksPlayhead, false)
        XCTAssertFalse(history.canUndo)
        XCTAssertNil(history.undo())
    }

    func testRepeatedSameFrameMarkDoesNotReplaceACutRecord() {
        let original = ProjectTimeline.whole(url: file, duration: 10)
        var cutTimeline = original
        cutTimeline.remove(from: 2, to: 4)
        let beforeCut = state(
            marks: MarkPair(inMark: 2, outMark: 4),
            markNote: "before cut",
            timeline: original,
            playhead: 3
        )
        let afterCut = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: cutTimeline,
            timelineEdited: true,
            playhead: 2
        )

        var history = EditHistory()
        XCTAssertTrue(history.record(action: .cut, before: beforeCut, after: afterCut))

        let same = state(marks: MarkPair(inMark: 1.5, outMark: 6), timeline: cutTimeline, playhead: 2)
        XCTAssertFalse(history.record(action: .markIn, before: same, after: same))
        XCTAssertFalse(history.record(action: .markOut, before: same, after: same))
        XCTAssertEqual(history.undoMenuTitle, "Undo Cut")

        let missing = state(marks: MarkPair(inMark: nil, outMark: nil), timeline: original, playhead: 3)
        var untouched = original
        untouched.remove(from: 1, to: 2)
        let missingAfter = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: untouched,
            timelineEdited: true,
            playhead: 1
        )
        XCTAssertFalse(history.record(action: .cut, before: missing, after: missingAfter))

        let noChange = state(marks: MarkPair(inMark: 2, outMark: 4), timeline: original, playhead: 3)
        XCTAssertFalse(history.record(action: .cut, before: noChange, after: noChange))
        XCTAssertEqual(history.undoMenuTitle, "Undo Cut")

        let restored = history.undo()
        XCTAssertEqual(restored?.state.timeline, original)
        XCTAssertEqual(restored?.state.marks, beforeCut.marks)
        XCTAssertEqual(restored?.state.playhead, 3)
        XCTAssertEqual(restored?.seeksPlayhead, true)
    }

    func testCrossingMarksRestoresBothSides() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let beforeIn = state(
            marks: MarkPair(inMark: 2, outMark: 4),
            markNote: "both",
            timeline: timeline,
            playhead: 5
        )
        let pastOut = timeline.placing(.markIn, at: 5, inMark: 2, outMark: 4)
        let afterIn = state(marks: pastOut, timeline: timeline, playhead: 5)

        var inHistory = EditHistory()
        XCTAssertTrue(inHistory.record(action: .markIn, before: beforeIn, after: afterIn))
        let restoredIn = inHistory.undo()
        XCTAssertEqual(restoredIn?.state.marks.inMark, 2)
        XCTAssertEqual(restoredIn?.state.marks.outMark, 4)
        XCTAssertEqual(restoredIn?.state.markNote, "both")
        XCTAssertEqual(restoredIn?.seeksPlayhead, false)

        let beforeOut = state(
            marks: MarkPair(inMark: 5, outMark: 8),
            markNote: "out side",
            timeline: timeline,
            playhead: 2
        )
        let beforeInMark = timeline.placing(.markOut, at: 2, inMark: 5, outMark: 8)
        let afterOut = state(marks: beforeInMark, timeline: timeline, playhead: 2)

        var outHistory = EditHistory()
        XCTAssertTrue(outHistory.record(action: .markOut, before: beforeOut, after: afterOut))
        XCTAssertEqual(outHistory.undoMenuTitle, "Undo Mark Out")
        let restoredOut = outHistory.undo()
        XCTAssertEqual(restoredOut?.state.marks.inMark, 5)
        XCTAssertEqual(restoredOut?.state.marks.outMark, 8)
        XCTAssertEqual(restoredOut?.state.markNote, "out side")
        XCTAssertEqual(restoredOut?.seeksPlayhead, false)
    }

    func testCutWithGOPWideningRestoresThePreCutTimelineAndChosenMarks() {
        let clip = MediaAsset(
            url: file,
            formatName: "mpeg",
            duration: 10,
            bitrate: nil,
            streams: [],
            keyframes: [0, 1, 2.5, 4]
        )
        let original = ProjectTimeline.whole(url: file, duration: 10)
        let bounds = original.cutBounds(inMark: 1.2, outMark: 3, asset: clip, fps: 10)
        XCTAssertEqual(bounds?.start, 1)
        XCTAssertEqual(bounds?.end, 4)

        var widened = original
        widened.remove(from: bounds?.start ?? 0, to: bounds?.end ?? 0)
        let playhead = original.playhead(afterRemovingFrom: bounds?.start ?? 0, to: bounds?.end ?? 0, was: 2)
        let before = state(
            marks: MarkPair(inMark: 1.2, outMark: 3),
            markNote: "chosen",
            timeline: original,
            playhead: 2
        )
        let after = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: widened,
            timelineEdited: true,
            playhead: playhead
        )

        var history = EditHistory()
        XCTAssertTrue(history.record(action: .cut, before: before, after: after))
        XCTAssertEqual(history.undoMenuTitle, "Undo Cut")
        XCTAssertTrue(history.seeksPlayhead)

        let restored = history.undo()
        XCTAssertEqual(restored?.action, .cut)
        XCTAssertEqual(restored?.seeksPlayhead, true)
        XCTAssertEqual(restored?.state.timeline, original)
        XCTAssertEqual(restored?.state.timeline.duration, 10)
        XCTAssertEqual(restored?.state.marks.inMark, 1.2)
        XCTAssertEqual(restored?.state.marks.outMark, 3)
        XCTAssertEqual(restored?.state.markNote, "chosen")
        XCTAssertEqual(restored?.state.timelineEdited, false)
        XCTAssertEqual(restored?.state.playhead, 2)
        XCTAssertNotEqual(restored?.state.marks.inMark, bounds?.start)
        XCTAssertNotEqual(restored?.state.marks.outMark, bounds?.end)
    }

    func testSingleMarkCutIsRecordedAndUndoRedoRestoresTheMark() {
        let original = ProjectTimeline.whole(url: file, duration: 10)
        var tail = original
        tail.remove(from: 6, to: 10)
        let beforeIn = state(
            marks: MarkPair(inMark: 6, outMark: nil),
            markNote: "tail",
            timeline: original,
            playhead: 7
        )
        let afterIn = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: tail,
            timelineEdited: true,
            playhead: 6
        )

        var history = EditHistory()
        XCTAssertTrue(history.record(action: .cut, before: beforeIn, after: afterIn))
        XCTAssertEqual(history.undoMenuTitle, "Undo Cut")
        XCTAssertTrue(history.seeksPlayhead)

        let restored = history.undo()
        XCTAssertEqual(restored?.action, .cut)
        XCTAssertEqual(restored?.seeksPlayhead, true)
        XCTAssertEqual(restored?.state.timeline, original)
        XCTAssertEqual(restored?.state.marks.inMark, 6)
        XCTAssertNil(restored?.state.marks.outMark)
        XCTAssertEqual(restored?.state.markNote, "tail")
        XCTAssertEqual(restored?.state.playhead, 7)
        XCTAssertTrue(history.canRedo)
        XCTAssertEqual(history.redoMenuTitle, "Redo Cut")

        let redone = history.redo()
        XCTAssertEqual(redone?.state.timeline, tail)
        XCTAssertNil(redone?.state.marks.inMark)
        XCTAssertNil(redone?.state.marks.outMark)
        XCTAssertEqual(redone?.seeksPlayhead, true)
        XCTAssertEqual(history.undoMenuTitle, "Undo Cut")

        var head = original
        head.remove(from: 0, to: 3)
        let beforeOut = state(
            marks: MarkPair(inMark: nil, outMark: 3),
            markNote: "head",
            timeline: original,
            playhead: 1
        )
        let afterOut = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: head,
            timelineEdited: true,
            playhead: 0
        )
        var outHistory = EditHistory()
        XCTAssertTrue(outHistory.record(action: .cut, before: beforeOut, after: afterOut))
        let restoredOut = outHistory.undo()
        XCTAssertEqual(restoredOut?.state.marks.outMark, 3)
        XCTAssertNil(restoredOut?.state.marks.inMark)
        XCTAssertEqual(restoredOut?.state.markNote, "head")
        XCTAssertEqual(restoredOut?.state.timeline, original)
        XCTAssertEqual(outHistory.redo()?.state.timeline, head)

        let onlyOut = state(marks: MarkPair(inMark: nil, outMark: 3), timeline: original, playhead: 1)
        XCTAssertFalse(outHistory.record(action: .trim, before: onlyOut, after: afterOut))
    }

    func testTwoCutsUndoReturnsTheStateAfterTheFirstCut() {
        let original = ProjectTimeline.whole(url: file, duration: 10)
        var afterFirst = original
        afterFirst.remove(from: 2, to: 4)
        var afterSecond = afterFirst
        afterSecond.remove(from: 1, to: 3)

        let beforeFirst = state(
            marks: MarkPair(inMark: 2, outMark: 4),
            timeline: original,
            playhead: 5
        )
        let between = state(
            marks: MarkPair(inMark: 1, outMark: 3),
            markNote: "second selection",
            timeline: afterFirst,
            timelineEdited: true,
            playhead: 3
        )
        let done = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: afterSecond,
            timelineEdited: true,
            playhead: 1
        )

        var history = EditHistory()
        XCTAssertTrue(history.record(action: .cut, before: beforeFirst, after: between))
        XCTAssertTrue(history.record(action: .cut, before: between, after: done))
        XCTAssertEqual(EditHistory.limit, 10)

        let restored = history.undo()
        XCTAssertEqual(restored?.state.timeline, afterFirst)
        XCTAssertEqual(restored?.state.marks.inMark, 1)
        XCTAssertEqual(restored?.state.marks.outMark, 3)
        XCTAssertEqual(restored?.state.markNote, "second selection")
        XCTAssertEqual(restored?.state.timelineEdited, true)
        XCTAssertEqual(restored?.state.playhead, 3)
        XCTAssertEqual(restored?.seeksPlayhead, true)
        XCTAssertTrue(history.canUndo)

        let earlier = history.undo()
        XCTAssertEqual(earlier?.state.timeline, original)
        XCTAssertEqual(earlier?.state.marks.inMark, 2)
        XCTAssertEqual(earlier?.state.marks.outMark, 4)
        XCTAssertNil(earlier?.state.markNote)
        XCTAssertEqual(earlier?.state.timelineEdited, false)
        XCTAssertEqual(earlier?.state.playhead, 5)
        XCTAssertEqual(earlier?.seeksPlayhead, true)
        XCTAssertFalse(history.canUndo)
        XCTAssertNil(history.undo())
    }

    func testClearDropsTheSlot() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let before = state(marks: MarkPair(inMark: nil, outMark: nil), timeline: timeline, playhead: 1)
        let after = state(marks: MarkPair(inMark: 1, outMark: nil), timeline: timeline, playhead: 1)
        var history = EditHistory()
        XCTAssertTrue(history.record(action: .markIn, before: before, after: after))
        history.clear()
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.undoMenuTitle, "Undo")
        XCTAssertNil(history.undo())
    }

    func testDragInvalidationClearsOnlyWhenThePairChanges() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let before = state(marks: MarkPair(inMark: nil, outMark: nil), timeline: timeline, playhead: 2)
        let after = state(marks: MarkPair(inMark: 2, outMark: nil), timeline: timeline, playhead: 2)
        var history = EditHistory()
        XCTAssertTrue(history.record(action: .markIn, before: before, after: after))

        let pair = MarkPair(inMark: 2, outMark: nil)
        history.invalidateMarksIfChanged(from: pair, to: pair)
        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(history.undoMenuTitle, "Undo Mark In")

        history.invalidateMarksIfChanged(from: pair, to: MarkPair(inMark: 3, outMark: nil))
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.undoMenuTitle, "Undo")
        XCTAssertNil(history.undo())
    }

    func testTrimTitleSeeksThePlayhead() {
        let original = ProjectTimeline.whole(url: file, duration: 10)
        var kept = original
        kept.keep(from: 2, to: 6)
        let before = state(
            marks: MarkPair(inMark: 2, outMark: 6),
            markNote: "trim",
            timeline: original,
            playhead: 4
        )
        let after = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: kept,
            timelineEdited: true,
            playhead: 0
        )

        var history = EditHistory()
        XCTAssertTrue(history.record(action: .trim, before: before, after: after))
        XCTAssertEqual(history.undoMenuTitle, "Undo Trim")
        XCTAssertTrue(history.seeksPlayhead)

        let restored = history.undo()
        XCTAssertEqual(restored?.action, .trim)
        XCTAssertEqual(restored?.seeksPlayhead, true)
        XCTAssertEqual(restored?.state.timeline, original)
        XCTAssertEqual(restored?.state.marks, before.marks)
        XCTAssertEqual(restored?.state.markNote, "trim")
        XCTAssertEqual(restored?.state.playhead, 4)
        XCTAssertFalse(history.canUndo)
    }

    func testLimitIsTenAndRedoRestoresUndoneAction() {
        XCTAssertEqual(EditHistory.limit, 10)
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        var history = EditHistory()
        var before = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: timeline,
            playhead: 0
        )

        for index in 1...12 {
            let after = state(
                marks: MarkPair(inMark: TimeInterval(index), outMark: nil),
                timeline: timeline,
                playhead: TimeInterval(index)
            )
            XCTAssertTrue(history.record(action: .markIn, before: before, after: after))
            before = after
        }

        for _ in 0..<10 {
            XCTAssertNotNil(history.undo())
        }
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.canRedo)
        XCTAssertNil(history.undo())

        XCTAssertNotNil(history.redo())
        XCTAssertTrue(history.canRedo)
        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(history.redoMenuTitle, "Redo Mark In")

        _ = history.redo()
        XCTAssertEqual(history.undoMenuTitle, "Undo Mark In")
    }

    private func state(
        marks: MarkPair,
        markNote: String? = nil,
        timeline: ProjectTimeline,
        timelineEdited: Bool = false,
        playhead: TimeInterval
    ) -> EditState {
        EditState(
            marks: marks,
            markNote: markNote,
            timeline: timeline,
            timelineEdited: timelineEdited,
            playhead: playhead
        )
    }
}
