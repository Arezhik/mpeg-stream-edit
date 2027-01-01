import XCTest
@testable import PlayerBridge

final class GOPStepTests: XCTestCase {
    private let keys: [TimeInterval] = [0, 0.5, 1, 1.5]

    func testNextAndPreviousAtTheStart() {
        XCTAssertNil(GOPStep.previous(before: 0, keyframes: keys))
        XCTAssertEqual(GOPStep.next(after: 0, keyframes: keys), 0.5)
        XCTAssertNil(GOPStep.previous(before: -1, keyframes: keys))
        XCTAssertEqual(GOPStep.next(after: -1, keyframes: keys), 0)
    }

    func testNextAndPreviousInTheMiddleAndOnABoundary() {
        XCTAssertEqual(GOPStep.previous(before: 0.75, keyframes: keys), 0.5)
        XCTAssertEqual(GOPStep.next(after: 0.75, keyframes: keys), 1)
        XCTAssertEqual(GOPStep.previous(before: 0.5, keyframes: keys), 0)
        XCTAssertEqual(GOPStep.next(after: 0.5, keyframes: keys), 1)
    }

    func testNextAndPreviousAtTheEnd() {
        XCTAssertEqual(GOPStep.previous(before: 1.5, keyframes: keys), 1)
        XCTAssertNil(GOPStep.next(after: 1.5, keyframes: keys))
        XCTAssertNil(GOPStep.next(after: 2, keyframes: keys))
        XCTAssertEqual(GOPStep.previous(before: 2, keyframes: keys), 1.5)
    }

    func testEmptyIndexDoesNotMove() {
        XCTAssertNil(GOPStep.next(after: 1, keyframes: []))
        XCTAssertNil(GOPStep.previous(before: 1, keyframes: []))
    }

    func testAtOrBeforeStaysOnTheCurrentKeyframe() {
        XCTAssertEqual(GOPStep.atOrBefore(time: 0.75, keyframes: keys), 0.5)
        XCTAssertEqual(GOPStep.atOrBefore(time: 0.5, keyframes: keys), 0.5)
        XCTAssertEqual(GOPStep.atOrBefore(time: 0, keyframes: keys), 0)
        XCTAssertNil(GOPStep.atOrBefore(time: -0.1, keyframes: keys))
        XCTAssertNil(GOPStep.atOrBefore(time: 1, keyframes: []))
    }
}

final class ArrowKeyTests: XCTestCase {
    func testUpIsTowardTheStartAndDownIsTowardTheEnd() {
        XCTAssertEqual(ArrowKeys.transport(126), .gopBack)
        XCTAssertEqual(ArrowKeys.transport(125), .gopForward)
        XCTAssertEqual(ArrowKeys.transport(123), .stepBack)
        XCTAssertEqual(ArrowKeys.transport(124), .stepForward)
        XCTAssertEqual(ArrowKeys.transport(115), .jumpBackMinute)
        XCTAssertEqual(ArrowKeys.transport(119), .jumpForwardMinute)
        XCTAssertEqual(ArrowKeys.transport(116), .pageBack)
        XCTAssertEqual(ArrowKeys.transport(121), .pageForward)
        XCTAssertNil(ArrowKeys.transport(49))
    }
}

final class FrameBackStepTests: XCTestCase {
    func testSeekLandsInsideThePreviousFrame() {
        let frame = 1.0 / 30.0
        let start = 1.0
        let end = start + frame
        let seek = FrameBackStep.seekSource(frameStart: start, frameEnd: end, fps: 30)
        XCTAssertGreaterThan(seek, start)
        XCTAssertLessThan(seek, end)
        XCTAssertEqual(seek, start + frame * FrameBackStep.intoFrame, accuracy: 0.000_001)
    }

    func testSeekDoesNotCrossTheFrameBeingLeft() {
        let frame = 1.0 / 29.97
        let start = 10.0
        let end = start + frame
        let seek = FrameBackStep.seekSource(frameStart: start, frameEnd: end, fps: 29.97)
        XCTAssertLessThan(seek, end - frame * 0.04)
    }

    func testMissingEndSeeksInsideOneFrame() {
        let frame = 1.0 / 30.0
        let atTwo = FrameBackStep.seekSource(frameStart: 2, frameEnd: 2, fps: 30)
        XCTAssertEqual(atTwo, 2 + frame * FrameBackStep.intoFrame, accuracy: 0.000_001)
        let atZero = FrameBackStep.seekSource(frameStart: 0, frameEnd: 0, fps: 30)
        XCTAssertEqual(atZero, frame * FrameBackStep.intoFrame, accuracy: 0.000_001)
        XCTAssertGreaterThan(atZero, 0)
    }
}

final class StepHoldTests: XCTestCase {
    func testStaleFrameIsIgnoredUntilTheStepLands() {
        let now = Date(timeIntervalSince1970: 1_000)
        let frame = 1.0 / 30.0
        let hold = StepHold(
            expected: 1.0 + frame * 0.35,
            tolerance: frame * 0.5,
            rejectAtOrAfter: 1.0 + frame * 0.85,
            until: now.addingTimeInterval(2)
        )
        XCTAssertEqual(hold.decision(sourceTime: 1.0 + frame, now: now), .ignore)
        XCTAssertEqual(hold.decision(sourceTime: 1.0 + frame * 0.35, now: now), .landed)
        XCTAssertEqual(hold.decision(sourceTime: 1.0, now: now), .landed)
        XCTAssertEqual(hold.decision(sourceTime: 0.4, now: now), .ignore)
    }

    func testFarSampleGivesUpOnlyAfterTheDeadline() {
        let now = Date(timeIntervalSince1970: 1_000)
        let hold = StepHold(expected: 5, tolerance: 0.2, until: now.addingTimeInterval(2))
        XCTAssertEqual(hold.decision(sourceTime: 8, now: now), .ignore)
        XCTAssertEqual(hold.decision(sourceTime: 8, now: now.addingTimeInterval(2)), .giveUp)
        XCTAssertEqual(hold.decision(sourceTime: 5.1, now: now), .landed)
    }

    func testBackwardGOPRejectsTheFrameItLeft() {
        let now = Date(timeIntervalSince1970: 1_000)
        let hold = StepHold(
            expected: 9.5,
            tolerance: max(0.2, 9.96 - 9.5),
            rejectAtOrAfter: 9.96,
            until: now.addingTimeInterval(2)
        )
        XCTAssertEqual(hold.decision(sourceTime: 10, now: now), .ignore)
        XCTAssertEqual(hold.decision(sourceTime: 9.5, now: now), .landed)
        XCTAssertEqual(hold.decision(sourceTime: 9.2, now: now), .landed)
    }
}
