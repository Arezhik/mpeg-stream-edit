import XCTest
@testable import PlayerBridge

final class TransportTests: XCTestCase {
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

    func testJFromForwardRestartsAtReverse1x() {
        var clock = PlaybackClock(rate: 4)
        XCTAssertEqual(clock.handle(.j), .play(rate: -1))
        XCTAssertEqual(clock.handle(.j), .play(rate: -2))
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
}
