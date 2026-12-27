import XCTest
@testable import PlayerBridge

/// Window-close decisions that must run without AppKit. The player screen observes
/// `NSWindow.willCloseNotification` and applies the same rules.
final class WindowCloseTests: XCTestCase {
    func testClosingTheLastPlayerWindowPauses() {
        var life = PlayerWindowLifecycle()
        life.opened(.player)
        XCTAssertTrue(life.shouldPausePlayback(afterClosing: .player))
        XCTAssertEqual(life.openPlayerWindows, 0)
    }

    func testClosingOneOfTwoSharedPlayerWindowsDoesNotPause() {
        var life = PlayerWindowLifecycle()
        life.opened(.player)
        life.opened(.player)
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .player))
        XCTAssertEqual(life.openPlayerWindows, 1)
        XCTAssertTrue(life.shouldPausePlayback(afterClosing: .player))
        XCTAssertEqual(life.openPlayerWindows, 0)
    }

    func testClosingTheBatchWindowDoesNotPause() {
        var life = PlayerWindowLifecycle()
        life.opened(.player)
        life.opened(.batch)
        XCTAssertEqual(life.openPlayerWindows, 1)
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .batch))
        XCTAssertEqual(life.openPlayerWindows, 1)
        XCTAssertTrue(life.shouldPausePlayback(afterClosing: .player))
    }

    func testRepeatedCloseIsHarmless() {
        var life = PlayerWindowLifecycle()
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .player))
        life.opened(.player)
        XCTAssertTrue(life.shouldPausePlayback(afterClosing: .player))
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .player))
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .batch))
        XCTAssertEqual(life.openPlayerWindows, 0)
    }

    /// A view rebuild is not a close. Minimize and fullscreen never call this.
    func testDetachingTheLastPlayerViewDoesNotPause() {
        var life = PlayerWindowLifecycle()
        life.opened(.player)
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .player, reason: .viewDetached))
        XCTAssertEqual(life.openPlayerWindows, 0)
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .player, reason: .viewDetached))
    }

    func testClosePauseZeroesRateKeepsTimeAndBlocksResume() {
        let playing = PlayerWindowCloseEffect(rate: 4, time: 9.5, scrubbing: true, resumesLoad: true)
        let paused = playing.paused()
        XCTAssertEqual(paused.rate, 0)
        XCTAssertEqual(paused.time, 9.5)
        XCTAssertFalse(paused.scrubbing)
        XCTAssertFalse(paused.resumesLoad)
        XCTAssertEqual(paused.paused(), paused)
    }

    func testReopenReplaysARetainedFrameAndBatchDoesNot() {
        var restore = PlayerFrameRestore(hasFrame: true)
        XCTAssertTrue(restore.shouldReplay(onAttach: .player))
        XCTAssertFalse(restore.shouldReplay(onAttach: .batch))
        restore = PlayerFrameRestore(hasFrame: false)
        XCTAssertFalse(restore.shouldReplay(onAttach: .player))
    }

    func testLastWindowClosePausesAtTheSameTimelineTime() {
        var life = PlayerWindowLifecycle()
        life.opened(.player)
        var effect = PlayerWindowCloseEffect(rate: 1, time: 8, scrubbing: true, resumesLoad: true)
        if life.shouldPausePlayback(afterClosing: .player) {
            effect = effect.paused()
        }
        XCTAssertEqual(effect.rate, 0)
        XCTAssertEqual(effect.time, 8)
        XCTAssertFalse(effect.scrubbing)
        XCTAssertFalse(effect.resumesLoad)
    }

    /// A pending load with `resumesLoad` would reposition into playback. Close still pauses it.
    func testClosingPausesAPendingLoadThatWouldResume() {
        let wouldResume = PlayerWindowCloseEffect(rate: 1, time: 12, scrubbing: false, resumesLoad: true)
        XCTAssertTrue(wouldResume.pausesPendingLoad)
        let closed = wouldResume.paused()
        XCTAssertEqual(closed.rate, 0)
        XCTAssertEqual(closed.time, 12)
        XCTAssertFalse(closed.resumesLoad)
        XCTAssertTrue(closed.pausesPendingLoad)

        let alreadyPaused = PlayerWindowCloseEffect(rate: 0, time: 12, scrubbing: false, resumesLoad: false)
        XCTAssertTrue(alreadyPaused.pausesPendingLoad)
    }

    /// A new file has no picture yet. Reopening the same file still restores its paused frame.
    func testOpeningANewFileDropsTheRetainedFrameAndTheCurrentFileStillRestores() {
        let previous = PlayerFrameRestore(hasFrame: true)
        let opened = previous.afterOpeningFile()
        XCTAssertFalse(opened.hasFrame)
        XCTAssertFalse(opened.shouldReplay(onAttach: .player))
        XCTAssertFalse(opened.shouldReplay(onAttach: .batch))

        let current = PlayerFrameRestore(hasFrame: true)
        XCTAssertTrue(current.shouldReplay(onAttach: .player))
        XCTAssertFalse(current.shouldReplay(onAttach: .batch))
        XCTAssertFalse(current.afterOpeningFile().shouldReplay(onAttach: .player))
    }

    /// The last player window drops held-step and prefetch work. A stale decode must not
    /// move the paused frame. Another player window, and the Batch window, leave that work alone.
    func testLastPlayerWindowCloseCancelsHeldStepAndPrefetch() {
        let stepping = PlayerWindowCloseEffect(rate: 0, time: 4, scrubbing: false, resumesLoad: false)
        XCTAssertFalse(stepping.cancelsHeldWork)

        var life = PlayerWindowLifecycle()
        life.opened(.player)
        life.opened(.player)
        var effect = stepping
        if life.shouldPausePlayback(afterClosing: .player) {
            effect = effect.paused()
        }
        XCTAssertFalse(effect.cancelsHeldWork)
        XCTAssertEqual(effect.time, 4)
        XCTAssertEqual(effect.rate, 0)

        life.opened(.batch)
        XCTAssertFalse(life.shouldPausePlayback(afterClosing: .batch))
        XCTAssertFalse(effect.cancelsHeldWork)
        XCTAssertEqual(effect.time, 4)

        XCTAssertTrue(life.shouldPausePlayback(afterClosing: .player))
        effect = effect.paused()
        XCTAssertTrue(effect.cancelsHeldWork)
        XCTAssertEqual(effect.rate, 0)
        XCTAssertEqual(effect.time, 4)
        XCTAssertEqual(effect.paused(), effect)
    }
}
