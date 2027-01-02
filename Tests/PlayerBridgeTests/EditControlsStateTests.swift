import XCTest
import MediaCore
@testable import PlayerBridge

final class EditControlsStateTests: XCTestCase {
    func testCanMarkRequiresReadyAndPositiveDuration() {
        XCTAssertFalse(EditControlsState.canMark(isReady: false, duration: 10))
        XCTAssertFalse(EditControlsState.canMark(isReady: true, duration: 0))
        XCTAssertTrue(EditControlsState.canMark(isReady: true, duration: 12.5))
    }

    func testCanCutRequiresReadyFileAndOrderedMarks() {
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 0, inMark: nil, outMark: nil))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: nil, outMark: nil))
        XCTAssertTrue(EditControlsState.canCut(isReady: true, duration: 10, inMark: 1, outMark: nil))
        XCTAssertTrue(EditControlsState.canCut(isReady: true, duration: 10, inMark: nil, outMark: 4))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: 2, outMark: 2))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: 5, outMark: 2))
        XCTAssertTrue(EditControlsState.canCut(isReady: true, duration: 10, inMark: 1, outMark: 4))
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 10, inMark: 1, outMark: 4))
    }

    func testTooltips() {
        XCTAssertEqual(EditControlsState.markInHelp(canMark: true), "Mark In (I)")
        XCTAssertEqual(EditControlsState.markInHelp(canMark: false), "No file open")
        XCTAssertEqual(EditControlsState.markOutHelp(canMark: true), "Mark Out (O)")
        XCTAssertEqual(EditControlsState.markOutHelp(canMark: false), "No file open")
        XCTAssertEqual(EditControlsState.cutHelp(canMark: true, canCut: true), "Cut (⌘X)")
        XCTAssertEqual(EditControlsState.cutHelp(canMark: false, canCut: false), "No file open")
        XCTAssertEqual(EditControlsState.cutHelp(canMark: true, canCut: false), "Set In or Out to cut")
    }

    func testCanCutRejectsAnEmptySingleMark() {
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: 10, outMark: nil))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: nil, outMark: 0))
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 10, inMark: 1, outMark: nil))
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 10, inMark: nil, outMark: 4))
        XCTAssertFalse(EditControlsState.canCut(
            isReady: true,
            duration: 10,
            inMark: 1,
            outMark: nil,
            cutRangeAvailable: false
        ))
        XCTAssertFalse(EditControlsState.canCut(
            isReady: true,
            duration: 10,
            inMark: nil,
            outMark: 4,
            cutRangeAvailable: false
        ))
    }

    func testCutIsDisabledWhenTheInwardRangeIsEmpty() {
        XCTAssertFalse(EditControlsState.canCut(
            isReady: true,
            duration: 10,
            inMark: 3,
            outMark: 6,
            cutRangeAvailable: false
        ))
        XCTAssertEqual(
            EditControlsState.cutHelp(canMark: true, canCut: false, preserveGOPsBlocksCut: true),
            "Selection is inside one GOP; turn off Preserve GOPs to cut it."
        )
        XCTAssertEqual(
            EditControlsState.cutHelp(canMark: true, canCut: true, preserveGOPsBlocksCut: true),
            "Cut (⌘X)"
        )
    }

    /// Every enabled and disabled state in the Edit menu table for Trim,
    /// Undo, Redo, Revert Trimming, and Revert All Changes.
    func testTrimMenuValidation() {
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: false, singleSource: true, inMark: 12, outMark: 78, hasSnappedChange: true
        ))
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: true, singleSource: false, inMark: 12, outMark: 78, hasSnappedChange: true
        ))
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: true, singleSource: true, inMark: nil, outMark: 78, hasSnappedChange: true
        ))
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: true, singleSource: true, inMark: 12, outMark: nil, hasSnappedChange: true
        ))
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: true, singleSource: true, inMark: nil, outMark: nil, hasSnappedChange: false
        ))
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: true, singleSource: true, inMark: 78, outMark: 12, hasSnappedChange: true
        ))
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: true, singleSource: true, inMark: 40, outMark: 40, hasSnappedChange: true
        ))
        XCTAssertFalse(EditControlsState.canTrim(
            isReady: true, singleSource: true, inMark: 12, outMark: 78, hasSnappedChange: false
        ))
        XCTAssertTrue(EditControlsState.canTrim(
            isReady: true, singleSource: true, inMark: 12, outMark: 78, hasSnappedChange: true
        ))

        XCTAssertTrue(EditControlsState.trimMenuEnabled(canTrim: true, focus: .player))
        XCTAssertFalse(EditControlsState.trimMenuEnabled(canTrim: false, focus: .player))
        XCTAssertFalse(EditControlsState.trimMenuEnabled(canTrim: true, focus: .editableText))
        XCTAssertFalse(EditControlsState.trimMenuEnabled(canTrim: true, focus: .otherWindow))
        XCTAssertFalse(EditControlsState.trimMenuEnabled(canTrim: false, focus: .editableText))
        XCTAssertFalse(CutShortcut.menuEnabled(canCut: false, focus: .player))
        XCTAssertTrue(CutShortcut.menuEnabled(canCut: true, focus: .player))

        XCTAssertFalse(EditControlsState.canRevertTrimming(isReady: false, trimActive: true))
        XCTAssertFalse(EditControlsState.canRevertTrimming(isReady: false, trimActive: false))
        XCTAssertFalse(EditControlsState.canRevertTrimming(isReady: true, trimActive: false))
        XCTAssertTrue(EditControlsState.canRevertTrimming(isReady: true, trimActive: true))

        XCTAssertFalse(EditControlsState.canRevertAll(timelineEdited: false, trimActive: false))
        XCTAssertTrue(EditControlsState.canRevertAll(timelineEdited: true, trimActive: false))
        XCTAssertTrue(EditControlsState.canRevertAll(timelineEdited: false, trimActive: true))
        XCTAssertTrue(EditControlsState.canRevertAll(timelineEdited: true, trimActive: true))

        var history = EditHistory()
        let file = URL(fileURLWithPath: "/tmp/trim-menu.mpg")
        let original = ProjectTimeline.whole(url: file, duration: 100)
        var trimmed = original
        XCTAssertTrue(trimmed.trim(to: TimeRange(start: 20, end: 80)))
        XCTAssertTrue(history.record(
            action: .trim,
            before: editState(marks: MarkPair(inMark: 20, outMark: 80), timeline: original, playhead: 40),
            after: editState(timeline: trimmed, timelineEdited: true, playhead: 0)
        ))
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.undoMenuTitle, "Undo Trim")
        XCTAssertEqual(history.undo()?.action, .trim)
        XCTAssertTrue(history.canRedo)
        XCTAssertEqual(history.redoMenuTitle, "Redo Trim")
        XCTAssertEqual(history.redo()?.action, .trim)

        var reverted = trimmed
        XCTAssertTrue(reverted.revertTrimming())
        XCTAssertTrue(history.record(
            action: .revertTrimming,
            before: editState(timeline: trimmed, timelineEdited: true, playhead: 12),
            after: editState(timeline: reverted, timelineEdited: true, playhead: 0)
        ))
        XCTAssertEqual(history.undoMenuTitle, "Undo Revert Trimming")
        XCTAssertTrue(history.seeksPlayhead)
        XCTAssertEqual(history.undo()?.action, .revertTrimming)
        XCTAssertEqual(history.redoMenuTitle, "Redo Revert Trimming")
    }

    /// Playhead keeps its source time when that frame is still visible.
    /// Otherwise it moves to the nearest visible boundary, the earlier one on a tie.
    func testPlayheadKeepsSourceOrNearestVisibleBoundary() {
        let file = URL(fileURLWithPath: "/tmp/trim-playhead.mpg")
        var timeline = ProjectTimeline.whole(url: file, duration: 100)
        XCTAssertTrue(timeline.trim(to: TimeRange(start: 20, end: 80)))
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 40, timeline: timeline), 20, accuracy: 0.000_5)
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 20, timeline: timeline), 0, accuracy: 0.000_5)
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 80, timeline: timeline), 60, accuracy: 0.000_5)
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 5, timeline: timeline), 0, accuracy: 0.000_5)
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 90, timeline: timeline), 60, accuracy: 0.000_5)
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: .nan, timeline: timeline), 0, accuracy: 0.000_5)

        let gapped = ProjectTimeline(segments: [
            EditSegment(sourceURL: file, inPoint: 0, outPoint: 10),
            EditSegment(sourceURL: file, inPoint: 90, outPoint: 100),
        ])
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 50, timeline: gapped), 10, accuracy: 0.000_5)
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 4, timeline: gapped), 4, accuracy: 0.000_5)
        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 95, timeline: gapped), 15, accuracy: 0.000_5)

        XCTAssertEqual(EditControlsState.visiblePlayhead(sourceTime: 3, timeline: ProjectTimeline()), 0, accuracy: 0.000_5)
    }

    private func editState(
        marks: MarkPair = MarkPair(inMark: nil, outMark: nil),
        timeline: ProjectTimeline,
        timelineEdited: Bool = false,
        playhead: TimeInterval
    ) -> EditState {
        EditState(
            marks: marks,
            markNote: nil,
            timeline: timeline,
            timelineEdited: timelineEdited,
            playhead: playhead
        )
    }
}

#if os(macOS)
extension EditControlsStateTests {
    func testPlayerTrimPushesClearsMarksAndUpdatesDuration() {
        let model = PlayerModel()
        let url = URL(fileURLWithPath: "/tmp/trim-player.mpg")
        let keys = Array(stride(from: 0.0, through: 100.0, by: 10.0))
        model.testingInstallReadyEdit(
            url: url,
            duration: 100,
            keyframes: keys,
            inMark: 12,
            outMark: 78,
            playhead: 40
        )
        model.preserveGOPs = false
        model.testingSetPlayback(time: 40, rate: 1)
        XCTAssertTrue(model.canTrim)
        XCTAssertFalse(model.canRevertTrimming)
        model.trimSelection()
        XCTAssertNil(model.inMark)
        XCTAssertNil(model.outMark)
        XCTAssertEqual(model.duration, 50, accuracy: 0.001)
        XCTAssertEqual(model.time, 20, accuracy: 0.001)
        XCTAssertEqual(model.shuttleRate, 0, accuracy: 0.001)
        XCTAssertEqual(model.testingEditTimeline.trimStack, [TimeRange(start: 20, end: 70)])
        XCTAssertEqual(model.undoMenuTitle, "Undo Trim")
        XCTAssertTrue(model.canRevertAll)
        XCTAssertTrue(model.canRevertTrimming)
        let snapshot = model.editSnapshot()
        XCTAssertEqual(snapshot?.timeline.trimStack.count, 1)
        XCTAssertEqual(snapshot?.timeline.duration ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(snapshot?.timeline.visibleTimeline.duration ?? 0, model.duration, accuracy: 0.001)

        model.undo()
        XCTAssertEqual(model.duration, 100, accuracy: 0.001)
        XCTAssertEqual(model.inMark ?? -1, 12, accuracy: 0.001)
        XCTAssertEqual(model.outMark ?? -1, 78, accuracy: 0.001)
        XCTAssertEqual(model.time, 40, accuracy: 0.001)
        XCTAssertTrue(model.testingEditTimeline.trimStack.isEmpty)
        XCTAssertEqual(model.redoMenuTitle, "Redo Trim")
        model.redo()
        XCTAssertEqual(model.duration, 50, accuracy: 0.001)
        XCTAssertEqual(model.testingEditTimeline.trimStack.count, 1)
        XCTAssertNil(model.inMark)
    }

    func testPlayerTrimSnapsOutwardWhenPreserveGOPsIsOn() {
        let model = readyPlayer(inMark: 12, outMark: 78, playhead: 40)
        model.preserveGOPs = true
        XCTAssertTrue(model.canTrim)
        model.trimSelection()
        XCTAssertEqual(model.testingEditTimeline.trimStack, [TimeRange(start: 10, end: 80)])
        XCTAssertEqual(model.duration, 70, accuracy: 0.001)
        XCTAssertEqual(model.time, 30, accuracy: 0.001)
    }

    func testPlayerPlayheadMovesToNearestVisibleBoundary() {
        let before = readyPlayer(inMark: 12, outMark: 78, playhead: 5)
        before.trimSelection()
        XCTAssertEqual(before.time, 0, accuracy: 0.001)
        XCTAssertEqual(before.duration, 50, accuracy: 0.001)

        let after = readyPlayer(inMark: 12, outMark: 78, playhead: 90)
        after.trimSelection()
        XCTAssertEqual(after.time, 50, accuracy: 0.001)
    }

    func testPlayerRevertTrimmingKeepsCutsAndRevertAllClearsTrims() {
        let model = readyPlayer(inMark: 12, outMark: 78, playhead: 40)
        model.trimSelection()
        model.testingSetPlayback(time: 10, rate: 0)
        model.setInAtPlayhead()
        model.testingSetPlayback(time: 20, rate: 0)
        model.setOutAtPlayhead()
        model.deleteSelection()
        XCTAssertEqual(model.duration, 40, accuracy: 0.001)
        XCTAssertTrue(keptCovers(model.testingEditTimeline, 0, 20))
        XCTAssertTrue(keptCovers(model.testingEditTimeline, 70, 100))
        XCTAssertFalse(keptCovers(model.testingEditTimeline, 30, 40))

        model.revertTrimming()
        XCTAssertTrue(model.testingEditTimeline.trimStack.isEmpty)
        XCTAssertEqual(model.duration, 90, accuracy: 0.001)
        XCTAssertNil(model.inMark)
        XCTAssertNil(model.outMark)
        XCTAssertTrue(model.canRevertAll)
        XCTAssertFalse(model.canRevertTrimming)
        XCTAssertEqual(model.undoMenuTitle, "Undo Revert Trimming")
        XCTAssertTrue(keptCovers(model.testingEditTimeline, 0, 30))
        XCTAssertTrue(keptCovers(model.testingEditTimeline, 40, 100))

        model.undo()
        XCTAssertEqual(model.testingEditTimeline.trimStack, [TimeRange(start: 20, end: 70)])
        XCTAssertEqual(model.duration, 40, accuracy: 0.001)
        XCTAssertEqual(model.redoMenuTitle, "Redo Revert Trimming")
        model.redo()
        XCTAssertTrue(model.testingEditTimeline.trimStack.isEmpty)
        XCTAssertEqual(model.duration, 90, accuracy: 0.001)

        model.revertAllChanges()
        XCTAssertTrue(model.testingEditTimeline.trimStack.isEmpty)
        XCTAssertEqual(model.duration, 100, accuracy: 0.001)
        XCTAssertEqual(model.testingEditTimeline.keptSegments.count, 1)
        XCTAssertFalse(model.canRevertAll)
        XCTAssertEqual(model.undoMenuTitle, "Undo Revert All Changes")
        model.undo()
        XCTAssertEqual(model.duration, 90, accuracy: 0.001)
        XCTAssertFalse(keptCovers(model.testingEditTimeline, 30, 40))
    }

    func testPlayerCutInsideTrimLeavesHiddenFootageAndEmptyVisibleCanRevert() {
        let model = readyPlayer(inMark: 12, outMark: 78, playhead: 40)
        model.trimSelection()
        model.testingSetPlayback(time: 0, rate: 0)
        model.setInAtPlayhead()
        model.testingSetPlayback(time: 50, rate: 0)
        model.setOutAtPlayhead()
        model.deleteSelection()
        XCTAssertEqual(model.duration, 0, accuracy: 0.001)
        XCTAssertTrue(model.canRevertTrimming)
        XCTAssertNil(model.editSnapshot())
        XCTAssertTrue(keptCovers(model.testingEditTimeline, 0, 20))
        XCTAssertTrue(keptCovers(model.testingEditTimeline, 70, 100))
        model.revertTrimming()
        XCTAssertEqual(model.duration, 50, accuracy: 0.001)
        XCTAssertTrue(model.testingEditTimeline.trimStack.isEmpty)
    }

    func testPlayerTrimStaysDisabledWithoutKeyframesOrASecondSource() {
        let model = PlayerModel()
        let url = URL(fileURLWithPath: "/tmp/trim-player.mpg")
        model.testingInstallReadyEdit(url: url, duration: 100, keyframes: [], inMark: 10, outMark: 40, playhead: 0)
        XCTAssertFalse(model.canTrim)
        let before = model.testingEditTimeline
        model.trimSelection()
        XCTAssertEqual(model.testingEditTimeline, before)
        XCTAssertEqual(model.inMark ?? -1, 10, accuracy: 0.001)

        let other = URL(fileURLWithPath: "/tmp/trim-player-b.mpg")
        let mixed = ProjectTimeline(segments: [
            EditSegment(sourceURL: url, inPoint: 0, outPoint: 40),
            EditSegment(sourceURL: other, inPoint: 0, outPoint: 20),
        ])
        model.testingInstallReadyEdit(
            url: url,
            duration: 100,
            keyframes: Array(stride(from: 0.0, through: 100.0, by: 10.0)),
            inMark: 1,
            outMark: 8
        )
        model.testingReplaceEditTimeline(mixed)
        XCTAssertFalse(model.canTrim)
    }

    private func readyPlayer(
        inMark: TimeInterval,
        outMark: TimeInterval,
        playhead: TimeInterval
    ) -> PlayerModel {
        let model = PlayerModel()
        model.testingInstallReadyEdit(
            url: URL(fileURLWithPath: "/tmp/trim-player.mpg"),
            duration: 100,
            keyframes: Array(stride(from: 0.0, through: 100.0, by: 10.0)),
            inMark: inMark,
            outMark: outMark,
            playhead: playhead
        )
        model.preserveGOPs = false
        return model
    }

    private func keptCovers(_ timeline: ProjectTimeline, _ start: TimeInterval, _ end: TimeInterval) -> Bool {
        var cursor = start
        for segment in timeline.keptSegments.sorted(by: { $0.start < $1.start }) {
            if segment.end <= cursor + 0.000_5 { continue }
            if segment.start > cursor + 0.000_5 { return false }
            cursor = max(cursor, segment.end)
            if cursor >= end - 0.000_5 { return true }
        }
        return cursor >= end - 0.000_5
    }
}
#endif
