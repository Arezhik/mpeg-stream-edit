import XCTest
@testable import MediaCore

/// Non-destructive trim, visible-time cuts, and source mapping. Issue #71.
final class TimelineTrimTests: XCTestCase {
    private let file = URL(fileURLWithPath: "/tmp/trim-source.mpg")
    private let other = URL(fileURLWithPath: "/tmp/trim-other.mpg")

    private var decadeKeys: [TimeInterval] {
        Array(stride(from: 0.0, through: 100.0, by: 10.0))
    }

    func testCutSplitsKeptSegment() {
        var timeline = ProjectTimeline.whole(url: file, duration: 100)
        XCTAssertTrue(timeline.cutVisible(from: 40, to: 60))
        assertRanges(timeline.keptSegments, [(0, 40), (60, 100)])
        assertRanges(timeline.visibleSegments, [(0, 40), (60, 100)])
        XCTAssertTrue(timeline.trimStack.isEmpty)

        var split = ProjectTimeline(segments: [
            EditSegment(sourceURL: file, inPoint: 0, outPoint: 30),
            EditSegment(sourceURL: file, inPoint: 40, outPoint: 70),
            EditSegment(sourceURL: file, inPoint: 80, outPoint: 100),
        ])
        // Visible clock: [0,30) [30,60) [60,80). The cut covers the middle segment.
        XCTAssertTrue(split.cutVisible(from: 20, to: 70))
        assertRanges(split.keptSegments, [(0, 20), (90, 100)])
    }

    func testCutNeverMergesAcrossGapAndUndoRestoresSplit() {
        let left = EditSegment(sourceURL: file, inPoint: 0, outPoint: 20)
        let mid = EditSegment(sourceURL: file, inPoint: 20, outPoint: 50)
        let tail = EditSegment(sourceURL: file, inPoint: 70, outPoint: 100)
        let original = ProjectTimeline(segments: [left, mid, tail])
        var edited = original
        // Visible [50,80) is source [70,100). Cut [60,70) removes source [80,90).
        XCTAssertTrue(edited.cutVisible(from: 60, to: 70))
        assertRanges(edited.keptSegments, [(0, 50), (70, 80), (90, 100)])
        XCTAssertEqual(edited.segments.count, 3)

        let head = EditSegment(sourceURL: file, inPoint: 0, outPoint: 10)
        let next = EditSegment(sourceURL: file, inPoint: 10, outPoint: 20)
        let foreign = EditSegment(sourceURL: other, inPoint: 20, outPoint: 40)
        var multi = ProjectTimeline(segments: [head, next, foreign])
        XCTAssertTrue(multi.cutVisible(from: 30, to: 35))
        XCTAssertEqual(multi.segments.count, 3)
        XCTAssertEqual(multi.segments[0].sourceURL, file)
        XCTAssertEqual(multi.segments[0].inPoint, 0)
        XCTAssertEqual(multi.segments[0].outPoint, 20)
        XCTAssertEqual(multi.segments[1].sourceURL, other)
        XCTAssertEqual(multi.segments[1].inPoint, 20)
        XCTAssertEqual(multi.segments[1].outPoint, 30)
        XCTAssertEqual(multi.segments[2].inPoint, 35)
        XCTAssertEqual(multi.segments[2].outPoint, 40)

        var history = EditHistory()
        let before = state(
            marks: MarkPair(inMark: 60, outMark: 70),
            timeline: original,
            playhead: 65
        )
        let after = state(
            marks: MarkPair(inMark: nil, outMark: nil),
            timeline: edited,
            timelineEdited: true,
            playhead: 60
        )
        XCTAssertTrue(history.record(action: .cut, before: before, after: after))
        let restored = history.undo()
        XCTAssertEqual(restored?.action, .cut)
        XCTAssertEqual(restored?.seeksPlayhead, true)
        XCTAssertEqual(restored?.state.timeline.segments, original.segments)
        XCTAssertEqual(restored?.state.playhead, 65)
    }

    func testCutInsideTrimDoesNotChangeHiddenFootage() {
        let id = UUID()
        var timeline = ProjectTimeline(
            segments: [EditSegment(id: id, sourceURL: file, inPoint: 0, outPoint: 100)],
            selectedStreamIndices: [2],
            fixTimecodeBreaks: false,
            preserveFramesOnTimecodeBreaks: true
        )
        XCTAssertTrue(timeline.trim(to: TimeRange(start: 20, end: 80)))
        XCTAssertEqual(timeline.trimStack, [TimeRange(start: 20, end: 80)])
        let projected = timeline.visibleTimeline
        XCTAssertEqual(projected.segments.first?.id, id)
        XCTAssertEqual(projected.segments.first?.inPoint, 20)
        XCTAssertEqual(projected.segments.first?.outPoint, 80)
        XCTAssertTrue(projected.trimStack.isEmpty)
        XCTAssertEqual(projected.selectedStreamIndices, [2])
        XCTAssertFalse(projected.fixTimecodeBreaks)
        XCTAssertTrue(projected.preserveFramesOnTimecodeBreaks)
        XCTAssertNotEqual(projected, timeline)

        // Outward past the visible start. Clamped to source [20, 30).
        XCTAssertTrue(timeline.cutVisible(from: -5, to: 10))
        assertRanges(timeline.keptSegments, [(0, 20), (30, 100)])
        XCTAssertEqual(timeline.trimStack, [TimeRange(start: 20, end: 80)])
        XCTAssertTrue(keptCovers(timeline, 0, 20))
        XCTAssertTrue(keptCovers(timeline, 80, 100))

        // Inward cut on the visible clock: visible [20, 30) is source [50, 60).
        XCTAssertTrue(timeline.cutVisible(from: 20, to: 30))
        assertRanges(timeline.keptSegments, [(0, 20), (30, 50), (60, 100)])
        XCTAssertTrue(keptCovers(timeline, 0, 20))
        XCTAssertTrue(keptCovers(timeline, 80, 100))

        // Outward past the visible end. Visible duration is 40; [30, 40) is source [70, 80).
        XCTAssertTrue(timeline.cutVisible(from: 30, to: 100))
        assertRanges(timeline.keptSegments, [(0, 20), (30, 50), (60, 70), (80, 100)])
        XCTAssertFalse(keptCovers(timeline, 70, 80))
        XCTAssertTrue(keptCovers(timeline, 80, 100))

        XCTAssertTrue(timeline.cutVisible(from: 0, to: 1_000))
        assertRanges(timeline.keptSegments, [(0, 20), (80, 100)])
        XCTAssertTrue(timeline.visibleSegments.isEmpty)
        XCTAssertEqual(timeline.trimStack, [TimeRange(start: 20, end: 80)])
        XCTAssertTrue(timeline.revertTrimming())
        assertRanges(timeline.visibleSegments, [(0, 20), (80, 100)])
        assertRanges(timeline.keptSegments, [(0, 20), (80, 100)])
        XCTAssertTrue(timeline.trimStack.isEmpty)
        XCTAssertFalse(timeline.revertTrimming())
    }

    func testTrimSnapsInwardWhenPreserveOff() {
        let timeline = ProjectTimeline.whole(url: file, duration: 100)
        assertRange(
            timeline.snappedTrimRange(inMark: 12, outMark: 78, keyframes: decadeKeys, preserveGOPs: false),
            20,
            70
        )
        assertRange(
            timeline.snappedTrimRange(inMark: 20, outMark: 70, keyframes: decadeKeys, preserveGOPs: false),
            20,
            70
        )
        XCTAssertNil(timeline.snappedTrimRange(inMark: 21, outMark: 29, keyframes: decadeKeys, preserveGOPs: false))
        assertRange(
            timeline.snappedTrimRange(inMark: 0, outMark: 50, keyframes: decadeKeys, preserveGOPs: false),
            0,
            50
        )
        XCTAssertNil(timeline.snappedTrimRange(inMark: 0, outMark: 100, keyframes: decadeKeys, preserveGOPs: false))
        XCTAssertNil(timeline.snappedTrimRange(inMark: -10, outMark: 200, keyframes: decadeKeys, preserveGOPs: false))
        XCTAssertNil(timeline.snappedTrimRange(inMark: .nan, outMark: 40, keyframes: decadeKeys, preserveGOPs: false))
        XCTAssertNil(timeline.snappedTrimRange(inMark: 10, outMark: .infinity, keyframes: decadeKeys, preserveGOPs: false))
        XCTAssertNil(timeline.snappedTrimRange(inMark: 80, outMark: 20, keyframes: decadeKeys, preserveGOPs: false))
        XCTAssertNil(timeline.snappedTrimRange(inMark: 40, outMark: 40, keyframes: decadeKeys, preserveGOPs: false))
        XCTAssertNil(timeline.snappedTrimRange(inMark: 10, outMark: 50, keyframes: [], preserveGOPs: false))
        XCTAssertNil(timeline.snappedTrimRange(
            inMark: 10,
            outMark: 50,
            keyframes: [.nan, .infinity],
            preserveGOPs: false
        ))
        assertRange(
            timeline.snappedTrimRange(inMark: -5, outMark: 33, keyframes: decadeKeys, preserveGOPs: false),
            0,
            30
        )

        var cut = timeline
        XCTAssertTrue(cut.cutVisible(from: 40, to: 50))
        XCTAssertNil(cut.snappedTrimRange(inMark: 32, outMark: 38, keyframes: decadeKeys, preserveGOPs: false))
        assertRange(
            cut.snappedTrimRange(inMark: 20, outMark: 50, keyframes: decadeKeys, preserveGOPs: false),
            20,
            60
        )

        var trimmed = timeline
        XCTAssertFalse(trimmed.trim(to: TimeRange(start: 0, end: 100)))
        XCTAssertTrue(trimmed.trim(to: TimeRange(start: 20, end: 80)))
        XCTAssertNil(trimmed.snappedTrimRange(inMark: 0, outMark: 60, keyframes: decadeKeys, preserveGOPs: false))
        XCTAssertFalse(trimmed.trim(to: TimeRange(start: 20, end: 80)))
        assertRange(
            trimmed.snappedTrimRange(inMark: 5, outMark: 45, keyframes: decadeKeys, preserveGOPs: false),
            30,
            60
        )
        XCTAssertNil(trimmed.snappedTrimRange(inMark: 10, outMark: 40, keyframes: [0, 100], preserveGOPs: false))

        let clip = asset(keyframes: decadeKeys)
        let outward = timeline.cutBounds(inMark: 12, outMark: 78, asset: clip, fps: 10, preserveGOPs: false)
        XCTAssertEqual(outward?.start, 10)
        XCTAssertEqual(outward?.end, 80)
        let inward = timeline.cutBounds(inMark: 12, outMark: 78, asset: clip, fps: 10, preserveGOPs: true)
        XCTAssertEqual(inward?.start, 20)
        XCTAssertEqual(inward?.end, 70)
    }

    func testTrimSnapsOutwardWhenPreserveOn() {
        let timeline = ProjectTimeline.whole(url: file, duration: 100)
        assertRange(
            timeline.snappedTrimRange(inMark: 12, outMark: 78, keyframes: decadeKeys, preserveGOPs: true),
            10,
            80
        )
        assertRange(
            timeline.snappedTrimRange(inMark: 21, outMark: 29, keyframes: decadeKeys, preserveGOPs: true),
            20,
            30
        )
        assertRange(
            timeline.snappedTrimRange(inMark: 20, outMark: 70, keyframes: decadeKeys, preserveGOPs: true),
            20,
            70
        )
        XCTAssertNil(timeline.snappedTrimRange(inMark: 5, outMark: 95, keyframes: decadeKeys, preserveGOPs: true))
        XCTAssertNil(timeline.snappedTrimRange(inMark: 0, outMark: 100, keyframes: decadeKeys, preserveGOPs: true))

        var window = timeline
        XCTAssertTrue(window.trim(to: TimeRange(start: 20, end: 80)))
        assertRange(
            window.snappedTrimRange(inMark: 15, outMark: 55, keyframes: decadeKeys, preserveGOPs: true),
            30,
            80
        )
        assertRange(
            window.snappedTrimRange(inMark: 5, outMark: 45, keyframes: decadeKeys, preserveGOPs: true),
            20,
            70
        )
        XCTAssertNil(window.snappedTrimRange(inMark: 5, outMark: 55, keyframes: decadeKeys, preserveGOPs: true))

        var gapped = timeline
        XCTAssertTrue(gapped.cutVisible(from: 30, to: 50))
        XCTAssertNil(gapped.snappedTrimRange(inMark: 10, outMark: 40, keyframes: [0, 40, 100], preserveGOPs: true))
        assertRange(
            gapped.snappedTrimRange(inMark: 10, outMark: 40, keyframes: [0, 60, 100], preserveGOPs: true),
            0,
            60
        )
    }

    func testTrimKeepsExactKeyframeMarks() {
        let timeline = ProjectTimeline.whole(url: file, duration: 100)
        for preserve in [false, true] {
            assertRange(
                timeline.snappedTrimRange(inMark: 10, outMark: 90, keyframes: decadeKeys, preserveGOPs: preserve),
                10,
                90
            )
            assertRange(
                timeline.snappedTrimRange(inMark: 0, outMark: 50, keyframes: decadeKeys, preserveGOPs: preserve),
                0,
                50
            )
        }
        assertRange(
            timeline.snappedTrimRange(inMark: 10, outMark: 78, keyframes: decadeKeys, preserveGOPs: false),
            10,
            70
        )
        assertRange(
            timeline.snappedTrimRange(inMark: 10, outMark: 78, keyframes: decadeKeys, preserveGOPs: true),
            10,
            80
        )
        assertRange(
            timeline.snappedTrimRange(inMark: 12, outMark: 80, keyframes: decadeKeys, preserveGOPs: false),
            20,
            80
        )
        assertRange(
            timeline.snappedTrimRange(inMark: 12, outMark: 80, keyframes: decadeKeys, preserveGOPs: true),
            10,
            80
        )

        var trimmed = timeline
        XCTAssertTrue(trimmed.trim(to: TimeRange(start: 20, end: 80)))
        for preserve in [false, true] {
            assertRange(
                trimmed.snappedTrimRange(inMark: 0, outMark: 40, keyframes: decadeKeys, preserveGOPs: preserve),
                20,
                60
            )
        }
    }

    func testNestedTrimUndoAndRevertPreserveCuts() {
        let original = ProjectTimeline.whole(url: file, duration: 100)
        var timeline = original
        // Cut the later span first so the [10, 20) cut still uses source times.
        XCTAssertTrue(timeline.cutVisible(from: 80, to: 90))
        XCTAssertTrue(timeline.cutVisible(from: 10, to: 20))
        assertRanges(timeline.keptSegments, [(0, 10), (20, 80), (90, 100)])

        var history = EditHistory()
        let beforeFirstTrim = timeline
        XCTAssertTrue(timeline.trim(to: TimeRange(start: 20, end: 80)))
        assertRanges(timeline.visibleSegments, [(20, 80)])
        XCTAssertTrue(history.record(
            action: .trim,
            before: state(marks: MarkPair(inMark: 20, outMark: 80), timeline: beforeFirstTrim, playhead: 40),
            after: state(
                marks: MarkPair(inMark: nil, outMark: nil),
                timeline: timeline,
                timelineEdited: true,
                playhead: 0
            )
        ))
        XCTAssertEqual(history.undoMenuTitle, "Undo Trim")

        let beforeCut = timeline
        XCTAssertTrue(timeline.cutVisible(from: 20, to: 30))
        assertRanges(timeline.keptSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        assertRanges(timeline.visibleSegments, [(20, 40), (50, 80)])
        XCTAssertTrue(history.record(
            action: .cut,
            before: state(marks: MarkPair(inMark: 20, outMark: 30), timeline: beforeCut, playhead: 25),
            after: state(
                marks: MarkPair(inMark: nil, outMark: nil),
                timeline: timeline,
                timelineEdited: true,
                playhead: 20
            )
        ))

        let beforeNested = timeline
        XCTAssertTrue(timeline.trim(to: TimeRange(start: 30, end: 70)))
        assertRanges(timeline.visibleSegments, [(30, 40), (50, 70)])
        assertRanges(timeline.keptSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        XCTAssertEqual(timeline.trimStack.count, 2)
        var popped = timeline
        XCTAssertTrue(popped.undoTrim())
        assertRanges(popped.visibleSegments, [(20, 40), (50, 80)])
        assertRanges(popped.keptSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        XCTAssertEqual(popped.trimStack, [TimeRange(start: 20, end: 80)])

        XCTAssertTrue(history.record(
            action: .trim,
            before: state(marks: MarkPair(inMark: 30, outMark: 70), timeline: beforeNested, playhead: 15),
            after: state(
                marks: MarkPair(inMark: nil, outMark: nil),
                timeline: timeline,
                timelineEdited: true,
                playhead: 0
            )
        ))
        XCTAssertEqual(history.undoMenuTitle, "Undo Trim")
        XCTAssertTrue(history.seeksPlayhead)

        let undone = history.undo()
        XCTAssertEqual(undone?.action, .trim)
        XCTAssertEqual(undone?.seeksPlayhead, true)
        timeline = undone?.state.timeline ?? timeline
        assertRanges(timeline.visibleSegments, [(20, 40), (50, 80)])
        assertRanges(timeline.keptSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        XCTAssertEqual(undone?.state.playhead, 15)
        XCTAssertEqual(history.redoMenuTitle, "Redo Trim")

        let redone = history.redo()
        XCTAssertEqual(redone?.action, .trim)
        XCTAssertEqual(redone?.seeksPlayhead, true)
        timeline = redone?.state.timeline ?? timeline
        assertRanges(timeline.visibleSegments, [(30, 40), (50, 70)])

        timeline = history.undo()?.state.timeline ?? timeline
        assertRanges(timeline.visibleSegments, [(20, 40), (50, 80)])

        let beforeRevert = timeline
        XCTAssertTrue(timeline.revertTrimming())
        assertRanges(timeline.visibleSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        assertRanges(timeline.keptSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        XCTAssertTrue(timeline.trimStack.isEmpty)
        XCTAssertTrue(history.record(
            action: .revertTrimming,
            before: state(marks: MarkPair(inMark: nil, outMark: nil), timeline: beforeRevert, playhead: 12),
            after: state(
                marks: MarkPair(inMark: nil, outMark: nil),
                timeline: timeline,
                timelineEdited: true,
                playhead: 0
            )
        ))
        XCTAssertEqual(history.undoMenuTitle, "Undo Revert Trimming")
        XCTAssertTrue(history.seeksPlayhead)

        let undoRevert = history.undo()
        XCTAssertEqual(undoRevert?.action, .revertTrimming)
        XCTAssertEqual(undoRevert?.seeksPlayhead, true)
        timeline = undoRevert?.state.timeline ?? timeline
        assertRanges(timeline.visibleSegments, [(20, 40), (50, 80)])
        XCTAssertEqual(timeline.trimStack, [TimeRange(start: 20, end: 80)])
        XCTAssertEqual(undoRevert?.state.playhead, 12)
        XCTAssertEqual(history.redoMenuTitle, "Redo Revert Trimming")

        timeline = history.redo()?.state.timeline ?? timeline
        XCTAssertTrue(timeline.trimStack.isEmpty)
        assertRanges(timeline.visibleSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        XCTAssertEqual(history.undoMenuTitle, "Undo Revert Trimming")

        let edited = timeline
        XCTAssertTrue(history.record(
            action: .revertAll,
            before: state(marks: MarkPair(inMark: nil, outMark: nil), timeline: edited, timelineEdited: true, playhead: 4),
            after: state(marks: MarkPair(inMark: nil, outMark: nil), timeline: original, playhead: 0)
        ))
        timeline = original
        assertRanges(timeline.keptSegments, [(0, 100)])
        XCTAssertTrue(timeline.trimStack.isEmpty)
        XCTAssertEqual(history.undoMenuTitle, "Undo Revert All Changes")

        let undoAll = history.undo()
        XCTAssertEqual(undoAll?.action, .revertAll)
        XCTAssertEqual(undoAll?.seeksPlayhead, true)
        timeline = undoAll?.state.timeline ?? timeline
        assertRanges(timeline.keptSegments, [(0, 10), (20, 40), (50, 80), (90, 100)])
        XCTAssertTrue(timeline.trimStack.isEmpty)
        XCTAssertEqual(history.redoMenuTitle, "Redo Revert All Changes")
    }

    func testRevertTrimmingAfterHistoryLimit() {
        let original = ProjectTimeline.whole(url: file, duration: 100)
        var timeline = original
        XCTAssertTrue(timeline.trim(to: TimeRange(start: 10, end: 90)))
        XCTAssertEqual(timeline.trimStack, [TimeRange(start: 10, end: 90)])

        var history = EditHistory()
        XCTAssertTrue(history.record(
            action: .trim,
            before: state(marks: MarkPair(inMark: 10, outMark: 90), timeline: original, playhead: 40),
            after: state(
                marks: MarkPair(inMark: nil, outMark: nil),
                timeline: timeline,
                timelineEdited: true,
                playhead: 0
            )
        ))

        var before = state(marks: MarkPair(inMark: nil, outMark: nil), timeline: timeline, playhead: 0)
        for index in 1...11 {
            let after = state(
                marks: MarkPair(inMark: TimeInterval(index), outMark: nil),
                timeline: timeline,
                playhead: TimeInterval(index)
            )
            XCTAssertTrue(history.record(action: .markIn, before: before, after: after))
            before = after
        }
        XCTAssertEqual(history.undoMenuTitle, "Undo Mark In")

        var undone = 0
        while history.canUndo {
            let restored = history.undo()
            XCTAssertNotNil(restored)
            timeline = restored?.state.timeline ?? timeline
            undone += 1
        }
        XCTAssertEqual(undone, EditHistory.limit)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(timeline.trimStack.isEmpty)
        assertRanges(timeline.visibleSegments, [(10, 90)])

        let beforeRevert = timeline
        XCTAssertTrue(timeline.revertTrimming())
        XCTAssertTrue(timeline.trimStack.isEmpty)
        assertRanges(timeline.visibleSegments, [(0, 100)])
        assertRanges(timeline.keptSegments, [(0, 100)])
        XCTAssertTrue(history.record(
            action: .revertTrimming,
            before: state(marks: MarkPair(inMark: nil, outMark: nil), timeline: beforeRevert, playhead: 8),
            after: state(marks: MarkPair(inMark: nil, outMark: nil), timeline: timeline, timelineEdited: true, playhead: 0)
        ))
        XCTAssertEqual(history.undoMenuTitle, "Undo Revert Trimming")
        XCTAssertTrue(history.seeksPlayhead)
        let restored = history.undo()
        XCTAssertEqual(restored?.action, .revertTrimming)
        XCTAssertEqual(restored?.state.timeline.trimStack.isEmpty, false)
        XCTAssertEqual(history.redoMenuTitle, "Redo Revert Trimming")
    }

    func testVisibleSourceMappingAcrossCutsAndTrims() {
        XCTAssertEqual(TimeRange(start: 5, end: 8).duration, 3)
        XCTAssertEqual(TimeRange(start: 8, end: 5).duration, 0)
        XCTAssertEqual(TimeRange(start: .nan, end: 5).duration, 0)

        let empty = ProjectTimeline()
        XCTAssertNil(empty.visibleTimeToSourceTime(0))
        XCTAssertNil(empty.sourceTimeToVisibleTime(0))
        XCTAssertNil(empty.visibleTimeToSourceTime(.nan))
        XCTAssertNil(empty.sourceTimeToVisibleTime(.infinity))

        var timeline = ProjectTimeline.whole(url: file, duration: 100)
        XCTAssertTrue(timeline.cutVisible(from: 80, to: 90))
        XCTAssertTrue(timeline.cutVisible(from: 10, to: 20))
        assertRanges(timeline.visibleSegments, [(0, 10), (20, 80), (90, 100)])

        XCTAssertNil(timeline.visibleTimeToSourceTime(.nan))
        XCTAssertNil(timeline.visibleTimeToSourceTime(.infinity))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(.nan))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(-.infinity))

        assertMapped(timeline, visible: -10, source: 0)
        assertMapped(timeline, visible: 0, source: 0)
        assertMapped(timeline, visible: 9, source: 9)
        assertMapped(timeline, visible: 10, source: 20)
        assertMapped(timeline, visible: 11, source: 21)
        assertMapped(timeline, visible: 69, source: 79)
        assertMapped(timeline, visible: 70, source: 90)
        assertMapped(timeline, visible: 80, source: 100)
        assertMapped(timeline, visible: 1_000, source: 100)

        XCTAssertEqual(timeline.sourceTimeToVisibleTime(0), 0)
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(9), 9)
        XCTAssertNil(timeline.sourceTimeToVisibleTime(10))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(15))
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(20), 10)
        XCTAssertNil(timeline.sourceTimeToVisibleTime(80))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(89))
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(90), 70)
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(100), 80)
        XCTAssertNil(timeline.sourceTimeToVisibleTime(-1))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(101))
        assertRoundTrips(timeline, sources: [0, 5, 9, 20, 50, 79, 90, 99, 100])

        XCTAssertTrue(timeline.trim(to: TimeRange(start: 20, end: 80)))
        XCTAssertTrue(timeline.cutVisible(from: 20, to: 30))
        XCTAssertTrue(timeline.trim(to: TimeRange(start: 30, end: 70)))
        assertRanges(timeline.visibleSegments, [(30, 40), (50, 70)])

        assertMapped(timeline, visible: -5, source: 30)
        assertMapped(timeline, visible: 0, source: 30)
        assertMapped(timeline, visible: 5, source: 35)
        assertMapped(timeline, visible: 10, source: 50)
        assertMapped(timeline, visible: 25, source: 65)
        assertMapped(timeline, visible: 30, source: 70)
        assertMapped(timeline, visible: 80, source: 70)

        XCTAssertEqual(timeline.sourceTimeToVisibleTime(30), 0)
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(35), 5)
        XCTAssertNil(timeline.sourceTimeToVisibleTime(40))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(45))
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(50), 10)
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(60), 20)
        XCTAssertEqual(timeline.sourceTimeToVisibleTime(70), 30)
        XCTAssertNil(timeline.sourceTimeToVisibleTime(5))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(15))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(95))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(-5))
        XCTAssertNil(timeline.sourceTimeToVisibleTime(200))
        assertRoundTrips(timeline, sources: [30, 35, 39.5, 50, 60, 69.5, 70])
    }

    func testExportUsesVisibleSegmentsDuringTrimAndKeptSegmentsAfterRevert() throws {
        let clip = asset(keyframes: decadeKeys)
        var window = ProjectTimeline.whole(url: file, duration: 100)
        XCTAssertTrue(window.trim(to: TimeRange(start: 25, end: 75)))
        let savedWindow = window

        assertSpans(try exportPlan(window, preset: .losslessJoin, preserveGOPs: true), [(25, 75)])
        assertSpans(try exportPlan(window, preset: .losslessTrim, preserveGOPs: false), [(30, 70)])
        assertSpans(try exportPlan(window, preset: .losslessTrim, preserveGOPs: true), [(25, 75)])
        assertSpans(
            try exportPlan(window, preset: .videotoolboxTranscode(deinterlace: false), preserveGOPs: true, output: "/out.mp4"),
            [(25, 75)]
        )
        assertSpans(
            try exportPlan(
                window,
                preset: .demux,
                preserveGOPs: true,
                output: "/tmp/trim-demux",
                streams: demuxStreams()
            ),
            [(25, 75)]
        )
        XCTAssertEqual(window, savedWindow)
        let hidden = try exportPlan(window, preset: .losslessTrim, preserveGOPs: true)
        XCTAssertFalse(hidden.steps.contains { $0.outputs.contains(file.path) })
        XCTAssertTrue(hidden.steps.contains { $0.arguments.contains(file.path) })

        var cut = ProjectTimeline.whole(url: file, duration: 100)
        XCTAssertTrue(cut.cutVisible(from: 40, to: 50))
        XCTAssertTrue(cut.trim(to: TimeRange(start: 20, end: 80)))
        assertSpans(
            try exportPlan(cut, preset: .losslessJoin, preserveGOPs: true),
            [(20, 40), (50, 80)]
        )
        XCTAssertTrue(cut.revertTrimming())
        assertSpans(
            try exportPlan(cut, preset: .losslessJoin, preserveGOPs: true),
            [(0, 40), (50, 100)]
        )
        assertSpans(
            try exportPlan(cut, preset: .losslessTrim, preserveGOPs: false),
            [(0, 40), (50, 100)]
        )

        var emptied = ProjectTimeline.whole(url: file, duration: 100)
        XCTAssertTrue(emptied.trim(to: TimeRange(start: 20, end: 80)))
        XCTAssertTrue(emptied.cutVisible(from: 0, to: 1_000))
        XCTAssertTrue(emptied.visibleSegments.isEmpty)
        XCTAssertThrowsError(try exportPlan(emptied, preset: .losslessJoin)) { error in
            XCTAssertEqual(error as? ExportError, .emptyTimeline)
        }
        XCTAssertThrowsError(try exportPlan(emptied, preset: .losslessTrim, preserveGOPs: true)) { error in
            XCTAssertEqual(error as? ExportError, .emptyTimeline)
        }
        XCTAssertThrowsError(
            try CommandBuilder.plan(
                timeline: window,
                preset: .losslessTrim,
                outputPath: file.path,
                preserveGOPs: false,
                trimAsset: clip,
                fps: 10
            )
        ) { error in
            XCTAssertEqual(error as? ExportError, .overwritesSource(file.path))
        }

        let partial = ProjectTimeline(segments: [
            EditSegment(sourceURL: file, inPoint: 12, outPoint: 78),
        ])
        assertSpans(try exportPlan(partial, preset: .losslessTrim, preserveGOPs: false), [(20, 70)])
        assertSpans(try exportPlan(partial, preset: .losslessTrim, preserveGOPs: true), [(10, 80)])
        assertSpans(try exportPlan(partial, preset: .losslessJoin, preserveGOPs: true), [(12, 78)])

        let whole = ProjectTimeline.whole(url: file, duration: 100)
        assertSpans(try exportPlan(whole, preset: .losslessTrim, preserveGOPs: false), [(0, 100)])
        assertSpans(try exportPlan(whole, preset: .losslessTrim, preserveGOPs: true), [(0, 100)])
        XCTAssertEqual(whole.trimStack, [])
    }

    private func exportPlan(
        _ timeline: ProjectTimeline,
        preset: ExportPreset,
        preserveGOPs: Bool = false,
        output: String = "/out.mpg",
        streams: [MediaStream] = []
    ) throws -> ExportPlan {
        try CommandBuilder.plan(
            timeline: timeline,
            preset: preset,
            outputPath: output,
            streams: streams,
            scratchDirectory: "/tmp/mse-trim-export",
            preserveGOPs: preserveGOPs,
            trimAsset: asset(keyframes: decadeKeys),
            fps: 10
        )
    }

    private func demuxStreams() -> [MediaStream] {
        [
            MediaStream(
                id: 0,
                index: 0,
                codecType: "video",
                codecName: "mpeg2video",
                width: 720,
                height: 480,
                frameRate: 10,
                duration: 100,
                bitrate: nil,
                language: nil,
                channels: nil,
                sampleRate: nil
            ),
            MediaStream(
                id: 1,
                index: 1,
                codecType: "audio",
                codecName: "ac3",
                width: nil,
                height: nil,
                frameRate: nil,
                duration: 100,
                bitrate: nil,
                language: nil,
                channels: 2,
                sampleRate: 48000
            ),
        ]
    }

    private func assertSpans(
        _ plan: ExportPlan,
        _ expected: [(TimeInterval, TimeInterval)],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let spans = sourceSpans(in: plan)
        XCTAssertEqual(spans.count, expected.count, "\(spans)", file: file, line: line)
        for (span, item) in zip(spans, expected) {
            XCTAssertEqual(span.0, item.0, accuracy: 0.000_5, file: file, line: line)
            XCTAssertEqual(span.1, item.1, accuracy: 0.000_5, file: file, line: line)
        }
    }

    private func sourceSpans(in plan: ExportPlan) -> [(TimeInterval, TimeInterval)] {
        var spans: [(TimeInterval, TimeInterval)] = []
        for step in plan.steps {
            var start: TimeInterval?
            let args = step.arguments
            var index = 0
            while index < args.count {
                if args[index] == "-ss", index + 1 < args.count, let value = Double(args[index + 1]) {
                    start = value
                    index += 2
                    continue
                }
                if args[index] == "-t", index + 1 < args.count, let start, let length = Double(args[index + 1]) {
                    spans.append((start, start + length))
                    index += 2
                    continue
                }
                index += 1
            }
        }
        return spans
    }

    private func assertMapped(
        _ timeline: ProjectTimeline,
        visible: TimeInterval,
        source: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(timeline.visibleTimeToSourceTime(visible) ?? -999, source, accuracy: 0.0005, file: file, line: line)
    }

    private func assertRoundTrips(
        _ timeline: ProjectTimeline,
        sources: [TimeInterval],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for source in sources {
            guard let visible = timeline.sourceTimeToVisibleTime(source) else {
                XCTFail("source \(source) did not map", file: file, line: line)
                continue
            }
            guard let round = timeline.visibleTimeToSourceTime(visible) else {
                XCTFail("visible \(visible) did not map", file: file, line: line)
                continue
            }
            XCTAssertEqual(round, source, accuracy: 0.0005, file: file, line: line)
        }
    }

    private func assertRange(
        _ range: TimeRange?,
        _ start: TimeInterval,
        _ end: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let range else {
            XCTFail("expected \(start)..<\(end), got nil", file: file, line: line)
            return
        }
        XCTAssertEqual(range.start, start, accuracy: 0.0005, file: file, line: line)
        XCTAssertEqual(range.end, end, accuracy: 0.0005, file: file, line: line)
    }

    private func assertRanges(
        _ ranges: [TimeRange],
        _ expected: [(TimeInterval, TimeInterval)],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(ranges.count, expected.count, "\(ranges)", file: file, line: line)
        for (range, item) in zip(ranges, expected) {
            XCTAssertEqual(range.start, item.0, accuracy: 0.0005, file: file, line: line)
            XCTAssertEqual(range.end, item.1, accuracy: 0.0005, file: file, line: line)
        }
    }

    private func keptCovers(_ timeline: ProjectTimeline, _ start: TimeInterval, _ end: TimeInterval) -> Bool {
        var cursor = start
        for segment in timeline.keptSegments.sorted(by: { $0.start < $1.start }) {
            if segment.end <= cursor + 0.0005 { continue }
            if segment.start > cursor + 0.0005 { return false }
            cursor = max(cursor, segment.end)
            if cursor >= end - 0.0005 { return true }
        }
        return cursor >= end - 0.0005
    }

    private func asset(keyframes: [TimeInterval]) -> MediaAsset {
        MediaAsset(
            url: file,
            formatName: "mpeg",
            duration: 100,
            bitrate: nil,
            streams: [],
            keyframes: keyframes
        )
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
