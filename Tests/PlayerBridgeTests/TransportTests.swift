import XCTest
import MediaCore
@testable import PlayerBridge

final class TransportTests: XCTestCase {
    func testMarkJumpTargetUsesTheRequestedMark() {
        XCTAssertEqual(MarkJumpTarget.time(edge: .markIn, inMark: 2, outMark: 7), 2)
        XCTAssertEqual(MarkJumpTarget.time(edge: .markOut, inMark: 2, outMark: 7), 7)
        XCTAssertNil(MarkJumpTarget.time(edge: .markIn, inMark: nil, outMark: 7))
        XCTAssertNil(MarkJumpTarget.time(edge: .markOut, inMark: 2, outMark: nil))
    }

    func testSelectionControlCancelsBothMarks() {
        let marks = SelectionControl.cancel(inMark: 2, outMark: 5)
        XCTAssertNil(marks.inMark)
        XCTAssertNil(marks.outMark)
    }

    func testSelectionControlExtendsLeftAndRightFromThePlayhead() {
        let left = SelectionControl.extend(
            direction: .backward,
            at: 5,
            inMark: nil,
            outMark: nil,
            amount: 1,
            duration: 10
        )
        XCTAssertEqual(left.inMark, 4)
        XCTAssertEqual(left.outMark, 5)

        let right = SelectionControl.extend(
            direction: .forward,
            at: 5,
            inMark: nil,
            outMark: nil,
            amount: 1,
            duration: 10
        )
        XCTAssertEqual(right.inMark, 5)
        XCTAssertEqual(right.outMark, 6)
    }

    func testSelectionControlExtendsExistingMarksAndClampsToDuration() {
        let left = SelectionControl.extend(
            direction: .backward,
            at: 5,
            inMark: 2,
            outMark: 6,
            amount: 1,
            duration: 10
        )
        XCTAssertEqual(left.inMark, 1)
        XCTAssertEqual(left.outMark, 6)

        let right = SelectionControl.extend(
            direction: .forward,
            at: 5,
            inMark: 2,
            outMark: 9,
            amount: 3,
            duration: 10
        )
        XCTAssertEqual(right.inMark, 2)
        XCTAssertEqual(right.outMark, 10)
    }

    func testRepeatedSelectionRangeRequiresDistinctInAndOutMarks() {
        XCTAssertNil(SelectionLoopRange.make(inMark: nil, outMark: 5))
        XCTAssertNil(SelectionLoopRange.make(inMark: 5, outMark: nil))
        XCTAssertNil(SelectionLoopRange.make(inMark: 5, outMark: 5))
        XCTAssertNil(SelectionLoopRange.make(inMark: 6, outMark: 5))
        XCTAssertEqual(
            SelectionLoopRange.make(inMark: 2, outMark: 8),
            SelectionLoopRange(start: 2, end: 8)
        )
    }

    func testRepeatedSelectionTransportCommands() {
        let range = SelectionLoopRange(start: 2, end: 8)
        XCTAssertEqual(TransportCommand.loop(range), .loop(range))
        XCTAssertEqual(TransportCommand.clearLoop, .clearLoop)
    }

    func testLFromPausePlaysForward1x() {
        var clock = PlaybackClock()
        XCTAssertEqual(clock.handle(.l), .play(rate: 1))
        XCTAssertEqual(clock.rate, 1)
    }

    func testRepeatedLDoublesUntil8() {
        var clock = PlaybackClock(rate: 1)
        XCTAssertEqual(clock.handle(.l), .play(rate: 2))
        XCTAssertEqual(clock.handle(.l), .play(rate: 4))
        XCTAssertEqual(clock.handle(.l), .play(rate: 8))
        XCTAssertEqual(clock.handle(.l), .play(rate: 8))
    }

    func testOptionJAndLSelectSlowMotionShuttle() {
        var clock = PlaybackClock()
        XCTAssertEqual(clock.handle(.slowForward), .play(rate: 0.5))
        XCTAssertEqual(clock.rate, 0.5)
        XCTAssertEqual(clock.handle(.slowBackward), .play(rate: -0.5))
        XCTAssertEqual(clock.rate, -0.5)
    }

    func testRepeatedSlowMotionHalvesDownToHalfSpeed() {
        var clock = PlaybackClock(rate: 4)
        XCTAssertEqual(clock.handle(.slowForward), .play(rate: 2))
        XCTAssertEqual(clock.handle(.slowForward), .play(rate: 1))
        XCTAssertEqual(clock.handle(.slowForward), .play(rate: 0.5))
        XCTAssertEqual(clock.handle(.slowForward), .play(rate: 0.5))

        var backward = PlaybackClock(rate: -4)
        XCTAssertEqual(backward.handle(.slowBackward), .play(rate: -2))
        XCTAssertEqual(backward.handle(.slowBackward), .play(rate: -1))
        XCTAssertEqual(backward.handle(.slowBackward), .play(rate: -0.5))
        XCTAssertEqual(backward.handle(.slowBackward), .play(rate: -0.5))
    }

    /// Was `testJFromForwardRestartsAtReverse1x`: J at 4x used to flip to -1x.
    /// Opposite direction now halves until it crosses 1x.
    func testJFromForwardHalvesBeforeReverse() {
        var clock = PlaybackClock(rate: 4)
        XCTAssertEqual(clock.handle(.j), .play(rate: 2))
        XCTAssertEqual(clock.handle(.j), .play(rate: 1))
        XCTAssertEqual(clock.handle(.j), .play(rate: -1))
        XCTAssertEqual(clock.handle(.j), .play(rate: -2))
    }

    func testOppositeDirectionHalvesThrough8x() {
        var clock = PlaybackClock()
        for rate in [1.0, 2, 4, 8, 8] {
            XCTAssertEqual(clock.handle(.l), .play(rate: rate))
        }
        for rate in [4.0, 2, 1, -1, -2, -4, -8, -8] {
            XCTAssertEqual(clock.handle(.j), .play(rate: rate))
        }
        for rate in [-4.0, -2, -1, 1] {
            XCTAssertEqual(clock.handle(.l), .play(rate: rate))
        }
    }

    func testKeyframeClockReconcile() {
        let raw = [12.0, 12.5, 13.0]
        let shifted = KeyframeClock.reconcile(
            raw: raw,
            probeOffset: 10,
            probeStart: 10,
            demuxerStart: 11
        )
        XCTAssertTrue(shifted.applied)
        XCTAssertEqual(shifted.times, [1.0, 1.5, 2.0])

        let close = KeyframeClock.reconcile(
            raw: raw,
            probeOffset: 10,
            probeStart: 10,
            demuxerStart: 10.01
        )
        XCTAssertFalse(close.applied)
        XCTAssertEqual(close.times, [2.0, 2.5, 3.0])

        let relative = KeyframeClock.reconcile(
            raw: [0, 0.5, 1],
            probeOffset: 0,
            probeStart: 10,
            demuxerStart: 12
        )
        XCTAssertFalse(relative.applied)
        XCTAssertEqual(relative.times, [0, 0.5, 1])

        let missing = KeyframeClock.reconcile(
            raw: raw,
            probeOffset: 10,
            probeStart: 10,
            demuxerStart: nil
        )
        XCTAssertFalse(missing.applied)
        XCTAssertEqual(missing.times, [2.0, 2.5, 3.0])

        let infinite = KeyframeClock.reconcile(
            raw: raw,
            probeOffset: 10,
            probeStart: 10,
            demuxerStart: TimeInterval.infinity
        )
        XCTAssertFalse(infinite.applied)
        XCTAssertEqual(infinite.times, [2.0, 2.5, 3.0])
    }

    func testKAndSpacePause() {
        var clock = PlaybackClock(rate: 2)
        XCTAssertEqual(clock.handle(.k), .pause)
        XCTAssertEqual(clock.rate, 0)
        _ = clock.handle(.l)
        XCTAssertEqual(clock.handle(.space), .pause)
        XCTAssertEqual(clock.handle(.space), .play(rate: 1))
    }

    func testArrowStepsOneFrameAndPauses() {
        var clock = PlaybackClock(time: 1, duration: 10, fps: 30, rate: 2)
        XCTAssertEqual(clock.handle(.stepForward), .frameStep(1))
        XCTAssertEqual(clock.rate, 0)
        XCTAssertEqual(clock.time, 1 + 1.0 / 30, accuracy: 0.0001)
        clock.time = 0
        XCTAssertEqual(clock.handle(.stepBack), .frameStep(-1))
        XCTAssertEqual(clock.time, 0)
    }

    func testJumpEndsPause() {
        var clock = PlaybackClock(time: 4, duration: 10, rate: 1)
        XCTAssertEqual(clock.handle(.jumpEnd), .seek(10))
        XCTAssertEqual(clock.rate, 0)
        XCTAssertEqual(clock.handle(.jumpStart), .seek(0))
        XCTAssertEqual(clock.time, 0)
    }

    func testTimecode() {
        XCTAssertEqual(TimecodeFormat.string(seconds: 0, fps: 30), "00:00:00:00")
        XCTAssertEqual(TimecodeFormat.string(seconds: 3661.5, fps: 30), "01:01:01:15")
        XCTAssertEqual(ShuttleBadge.string(rate: 0), "Paused")
        XCTAssertEqual(ShuttleBadge.string(rate: -4), "\u{2212}4\u{00d7}")
    }

    func testTimelineJumpClampsAndUsesTimelineDuration() {
        XCTAssertEqual(TimelineJump.target(current: 30, offset: -60, duration: 100), 0)
        XCTAssertEqual(TimelineJump.target(current: 30, offset: 60, duration: 100), 90)
        XCTAssertEqual(TimelineJump.target(current: 30, offset: 10, duration: 35), 35)
        XCTAssertEqual(TimelineJump.target(current: 30, offset: -10, duration: 35), 20)
    }

    func testTimelineJumpUsesTheDurationLeftAfterACut() {
        var timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: "/tmp/clip.mpg"), duration: 100)
        timeline.remove(from: 40, to: 80)
        XCTAssertEqual(timeline.duration, 60)
        XCTAssertEqual(TimelineJump.target(current: 50, offset: 60, duration: timeline.duration), 60)
        XCTAssertEqual(TimelineJump.target(current: 10, offset: -60, duration: timeline.duration), 0)
    }

    func testPausedJumpLandsOnTheKeyframeAtOrBeforeTheTarget() {
        let keys: [TimeInterval] = [0, 10, 20, 30]
        XCTAssertEqual(TimelineJump.landing(target: 25, keyframes: keys, playing: false), 20)
        XCTAssertEqual(TimelineJump.landing(target: 20, keyframes: keys, playing: false), 20)
        XCTAssertEqual(TimelineJump.landing(target: 5, keyframes: keys, playing: false), 0)
        XCTAssertEqual(TimelineJump.landing(target: -1, keyframes: keys, playing: false), -1)
        XCTAssertEqual(TimelineJump.landing(target: 25, keyframes: keys, playing: true), 25)
    }

    func testSegmentSelectionMakesExactTimelineMarks() {
        let row = TimelineSegmentRow(
            segmentID: UUID(),
            sourceName: "clip.mpg",
            timelineStart: 3,
            timelineEnd: 7,
            sourceIn: 11,
            sourceOut: 15
        )
        let marks = SegmentSelection.marks(row: row)
        XCTAssertEqual(marks.inMark, 3)
        XCTAssertEqual(marks.outMark, 7)
    }

    func testSegmentSelectionMakesCanCutTrue() {
        let row = TimelineSegmentRow(
            segmentID: UUID(),
            sourceName: "clip.mpg",
            timelineStart: 3,
            timelineEnd: 7,
            sourceIn: 11,
            sourceOut: 15
        )
        let marks = SegmentSelection.marks(row: row)
        XCTAssertTrue(EditControlsState.canCut(
            isReady: true,
            duration: 20,
            inMark: marks.inMark,
            outMark: marks.outMark
        ))
        XCTAssertFalse(EditControlsState.canCut(
            isReady: true,
            duration: 20,
            inMark: nil,
            outMark: nil
        ))
    }

    func testShiftIAndOGoToMarksAndPlainIOSetThem() {
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 34, characters: "i", repeated: false, option: false, shift: true),
            .goToMark(.markIn)
        )
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 31, characters: "o", repeated: false, option: false, shift: true),
            .goToMark(.markOut)
        )
        XCTAssertNil(PlayerKeyMap.action(keyCode: 34, characters: "i", repeated: true, option: false, shift: true))
        XCTAssertNil(PlayerKeyMap.action(keyCode: 31, characters: "o", repeated: true, option: false, shift: true))
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 34, characters: "i", repeated: false, option: false, shift: false),
            .markIn
        )
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 31, characters: "o", repeated: false, option: false, shift: false),
            .markOut
        )
    }

    func testOptionArrowsNoLongerGoToMarks() {
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 123, characters: nil, repeated: false, option: true, shift: false),
            .transport(.stepBack)
        )
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 124, characters: nil, repeated: false, option: true, shift: false),
            .transport(.stepForward)
        )
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 123, characters: nil, repeated: false, option: false, shift: true),
            .extendSelection(.backward)
        )
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 38, characters: "j", repeated: false, option: true, shift: false),
            .transport(.slowBackward)
        )
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 37, characters: "l", repeated: false, option: true, shift: false),
            .transport(.slowForward)
        )
        XCTAssertEqual(
            PlayerKeyMap.action(keyCode: 40, characters: "k", repeated: false, option: true, shift: false),
            .repeatSelection
        )
    }

    func testJumpMenusDoNothingWhileEditableTextIsFocused() {
        XCTAssertFalse(NavigationCommandGate.allowsTimelineJump(focus: .editableText))
        XCTAssertTrue(NavigationCommandGate.allowsTimelineJump(focus: .player))
        XCTAssertTrue(NavigationCommandGate.allowsTimelineJump(focus: .otherWindow))
    }

    func testNavigationJumpRunsOnceWhenTheMenuEchoesTheKey() {
        var once = NavigationKeyOnce()
        XCTAssertTrue(once.shouldRun("home", now: 10))
        XCTAssertFalse(once.shouldRun("home", now: 10.01))
        XCTAssertTrue(once.shouldRun("end", now: 10.01))
        XCTAssertTrue(once.shouldRun("home", now: 10.04))
    }
}
