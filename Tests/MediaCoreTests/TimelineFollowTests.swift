import XCTest
@testable import MediaCore

final class TimelineFollowTests: XCTestCase {
    private let file = URL(fileURLWithPath: "/tmp/test.mpg")

    private func asset(keys: [TimeInterval], duration: TimeInterval = 10) -> MediaAsset {
        MediaAsset(
            url: file,
            formatName: "mpeg",
            duration: duration,
            bitrate: nil,
            streams: [],
            keyframes: keys
        )
    }

    private func cutMiddle() -> ProjectTimeline {
        var timeline = ProjectTimeline.whole(url: file, duration: 10)
        timeline.remove(from: 2, to: 4)
        return timeline
    }

    func testKeyframeTicksSkipTheRemovedSpan() {
        let timeline = cutMiddle()
        XCTAssertNil(timeline.timelineTime(sourceURL: file, sourceTime: 2))
        XCTAssertNil(timeline.timelineTime(sourceURL: file, sourceTime: 2.5))
        XCTAssertEqual(timeline.timelineTime(sourceURL: file, sourceTime: 4), 2)
        XCTAssertEqual(timeline.keyframeTimes(sourceURL: file, keyframes: [0, 1, 2, 2.5, 4]), [0, 1, 2])
        XCTAssertEqual(ProjectTimeline.whole(url: file, duration: 10).keyframeTimes(sourceURL: file, keyframes: []), [])
    }

    func testSnapBackwardReportsTheTimelineFrames() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let mark = timeline.snapMark(at: 1.2, direction: .backward, asset: asset(keys: [0, 1, 2.5, 4]), fps: 10)
        XCTAssertEqual(mark.timelineTime, 1)
        XCTAssertEqual(mark.framesMoved, 2)
        XCTAssertTrue(mark.landedOnKeyframe)
    }

    func testSnapForwardStaysOnOrAfterTheMark() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let mark = timeline.snapMark(at: 1.2, direction: .forward, asset: asset(keys: [0, 1, 2.5, 4]), fps: 10)
        XCTAssertEqual(mark.timelineTime, 2.5)
        XCTAssertEqual(mark.framesMoved, 13)
        XCTAssertTrue(mark.landedOnKeyframe)

        let past = timeline.snapMark(at: 5, direction: .forward, asset: asset(keys: [0, 1, 2.5, 4]), fps: 30)
        XCTAssertEqual(past.timelineTime, 5)
        XCTAssertEqual(past.framesMoved, 0)
        XCTAssertFalse(past.landedOnKeyframe)
    }

    func testEmptyKeyframeIndexLeavesTheMark() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let mark = timeline.snapMark(at: 1.2, direction: .backward, asset: asset(keys: []), fps: 30)
        XCTAssertEqual(mark.timelineTime, 1.2)
        XCTAssertEqual(mark.framesMoved, 0)
        XCTAssertFalse(mark.landedOnKeyframe)
    }

    func testSnapWalksPastAKeyframeThatWasCutOut() {
        let mark = cutMiddle().snapMark(at: 2.1, direction: .backward, asset: asset(keys: [0, 1, 3]), fps: 10)
        XCTAssertEqual(mark.timelineTime, 1, accuracy: 0.0001)
        XCTAssertEqual(mark.framesMoved, 11)
        XCTAssertTrue(mark.landedOnKeyframe)
        XCTAssertEqual(cutMiddle().timelineTime(sourceURL: file, sourceTime: 3), nil)
    }

    func testFollowStaysInsideTheCurrentSpan() {
        let timeline = cutMiddle()
        let point = inside(timeline.follow(
            sourceURL: file,
            sourceTime: 1,
            segmentID: timeline.segments[0].id,
            forward: true
        ))
        XCTAssertEqual(point?.sourceTime, 1)
        XCTAssertEqual(point?.timelineTime, 1)
        XCTAssertEqual(point?.segmentID, timeline.segments[0].id)
    }

    func testFollowJumpsToTheNextSpanAtTheOutPoint() {
        let timeline = cutMiddle()
        let point = jump(timeline.follow(
            sourceURL: file,
            sourceTime: 2,
            segmentID: timeline.segments[0].id,
            forward: true
        ))
        XCTAssertEqual(point?.sourceTime, 4)
        XCTAssertEqual(point?.timelineTime, 2)
        XCTAssertEqual(point?.segmentID, timeline.segments[1].id)
    }

    func testFollowJumpsToTheOtherFile() {
        let other = URL(fileURLWithPath: "/tmp/other.mpg")
        let timeline = ProjectTimeline(segments: [
            EditSegment(sourceURL: file, inPoint: 0, outPoint: 10),
            EditSegment(sourceURL: other, inPoint: 0, outPoint: 10),
        ])
        let point = jump(timeline.follow(
            sourceURL: file,
            sourceTime: 10,
            segmentID: timeline.segments[0].id,
            forward: true
        ))
        XCTAssertEqual(point?.sourceURL.path, other.path)
        XCTAssertEqual(point?.sourceTime, 0)
        XCTAssertEqual(point?.timelineTime, 10)
        XCTAssertEqual(point?.segmentID, timeline.segments[1].id)
    }

    func testFollowPullsForwardIntoTheCurrentSpanInsteadOfSkippingIt() {
        let timeline = cutMiddle()
        let point = jump(timeline.follow(
            sourceURL: file,
            sourceTime: 3.5,
            segmentID: timeline.segments[1].id,
            forward: true
        ))
        XCTAssertEqual(point?.segmentID, timeline.segments[1].id)
        XCTAssertEqual(point?.sourceTime, 4)
        XCTAssertEqual(point?.timelineTime, 2)
    }

    func testFollowReverseAtTheInPointJumpsToThePreviousSpan() {
        let timeline = cutMiddle()
        let point = jump(timeline.follow(
            sourceURL: file,
            sourceTime: 4,
            segmentID: timeline.segments[1].id,
            forward: false
        ))
        XCTAssertEqual(point?.segmentID, timeline.segments[0].id)
        XCTAssertEqual(point?.sourceTime ?? -1, 1.96, accuracy: 0.001)
        XCTAssertEqual(point?.timelineTime ?? -1, 1.96, accuracy: 0.001)
    }

    func testFollowAtTheEndOfTheLastSpanEnds() {
        let timeline = cutMiddle()
        guard case .ended(let point) = timeline.follow(
            sourceURL: file,
            sourceTime: 10,
            segmentID: timeline.segments[1].id,
            forward: true
        ) else {
            return XCTFail("expected the end of the timeline")
        }
        XCTAssertEqual(point.sourceTime, 9.96, accuracy: 0.001)
        XCTAssertEqual(point.timelineTime, 7.96, accuracy: 0.001)
    }

    func testReverseAtTheEndStaysInTheSpan() {
        let timeline = cutMiddle()
        let point = inside(timeline.follow(
            sourceURL: file,
            sourceTime: 10,
            segmentID: timeline.segments[1].id,
            forward: false
        ))
        XCTAssertEqual(point?.segmentID, timeline.segments[1].id)
        XCTAssertEqual(point?.sourceTime ?? -1, 9.96, accuracy: 0.001)
    }

    func testPlayheadAfterARemoval() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        XCTAssertEqual(timeline.playhead(afterRemovingFrom: 2, to: 4, was: 5), 3)
        XCTAssertEqual(timeline.playhead(afterRemovingFrom: 2, to: 4, was: 3), 2)
        XCTAssertEqual(timeline.playhead(afterRemovingFrom: 2, to: 4, was: 1), 1)
        XCTAssertEqual(timeline.playhead(afterRemovingFrom: 2, to: 4, was: 4), 2)
        XCTAssertEqual(timeline.playhead(afterRemovingFrom: 4, to: 4, was: 2), 2)
    }

    func testMarkNote() {
        XCTAssertNil(MarkNote.text(edge: .markIn, frames: 0))
        XCTAssertEqual(MarkNote.text(edge: .markIn, frames: 1), "In moved back 1 frame")
        XCTAssertEqual(MarkNote.text(edge: .markOut, frames: 13), "Out moved forward 13 frames")
    }

    func testPlacingStoresTheExactFrame() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let markedIn = timeline.placing(.markIn, at: 1.2, inMark: nil, outMark: nil)
        XCTAssertEqual(markedIn.inMark, 1.2)
        XCTAssertNil(markedIn.outMark)

        let markedOut = timeline.placing(.markOut, at: 1.2, inMark: nil, outMark: nil)
        XCTAssertNil(markedOut.inMark)
        XCTAssertEqual(markedOut.outMark, 1.2)

        let onKeyframe = timeline.placing(.markIn, at: 1, inMark: nil, outMark: nil)
        XCTAssertEqual(onKeyframe.inMark, 1)
    }

    func testPlacingClearsOnlyTheMarkItCrosses() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let pastOut = timeline.placing(.markIn, at: 5, inMark: nil, outMark: 4)
        XCTAssertEqual(pastOut.inMark, 5)
        XCTAssertNil(pastOut.outMark)

        let beforeIn = timeline.placing(.markOut, at: 2, inMark: 5, outMark: nil)
        XCTAssertEqual(beforeIn.outMark, 2)
        XCTAssertNil(beforeIn.inMark)

        let equal = timeline.placing(.markIn, at: 4, inMark: nil, outMark: 4)
        XCTAssertEqual(equal.inMark, 4)
        XCTAssertEqual(equal.outMark, 4)
    }

    func testCutBoundsExtendsOutwardToGOPEdges() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let clip = asset(keys: [0, 1, 2.5, 4])

        let widened = timeline.cutBounds(inMark: 1.2, outMark: 3, asset: clip, fps: 10)
        XCTAssertEqual(widened?.start, 1)
        XCTAssertEqual(widened?.end, 4)

        let alreadyOnKeys = timeline.cutBounds(inMark: 1, outMark: 2.5, asset: clip, fps: 10)
        XCTAssertEqual(alreadyOnKeys?.start, 1)
        XCTAssertEqual(alreadyOnKeys?.end, 2.5)

        let beforeFirst = timeline.cutBounds(inMark: 0.25, outMark: 4, asset: asset(keys: [1, 2.5, 4]), fps: 10)
        XCTAssertEqual(beforeFirst?.start, 0.25)
        XCTAssertEqual(beforeFirst?.end, 4)
    }

    func testCutBoundsPreserveGOPsKeepsChosenMarks() {
        let timeline = ProjectTimeline.whole(url: file, duration: 10)
        let clip = asset(keys: [0, 1, 2.5, 4])

        let preserved = timeline.cutBounds(
            inMark: 1.2,
            outMark: 3,
            asset: clip,
            fps: 10,
            preserveGOPs: true
        )

        XCTAssertEqual(preserved?.start, 1.2)
        XCTAssertEqual(preserved?.end, 3)
    }

    func testCutBoundsAfterAnEarlierCutLeavesStoredMarksAlone() {
        let timeline = cutMiddle()
        let storedIn = 2.1
        let storedOut = 3.0
        let clip = asset(keys: [0, 1, 2.5, 4])
        let bounds = timeline.cutBounds(inMark: storedIn, outMark: storedOut, asset: clip, fps: 10)
        // Source 4 is still kept and is the GOP at or before source 4.1 (timeline 2.1).
        // The removed keyframe at 2.5 is farther back, so the cut starts at timeline 2.
        XCTAssertEqual(bounds?.start ?? -1, 2, accuracy: 0.0001)
        XCTAssertEqual(bounds?.end ?? -1, 3, accuracy: 0.0001)
        XCTAssertEqual(storedIn, 2.1)
        XCTAssertEqual(storedOut, 3)

        let walked = timeline.cutBounds(
            inMark: storedIn,
            outMark: storedOut,
            asset: asset(keys: [0, 1, 3]),
            fps: 10
        )
        XCTAssertEqual(walked?.start ?? -1, 1, accuracy: 0.0001)
        XCTAssertEqual(storedIn, 2.1)
        XCTAssertEqual(storedOut, 3)
    }

    private func inside(_ follow: PlayheadFollow?) -> TimelinePoint? {
        if case .inside(let point) = follow { return point }
        XCTFail("expected inside, got \(String(describing: follow))")
        return nil
    }

    private func jump(_ follow: PlayheadFollow?) -> TimelinePoint? {
        if case .jump(let point) = follow { return point }
        XCTFail("expected jump, got \(String(describing: follow))")
        return nil
    }
}
