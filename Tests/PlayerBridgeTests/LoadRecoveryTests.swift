import CMPV
import Foundation
import XCTest
@testable import PlayerBridge

final class LoadRecoveryTests: XCTestCase {
    func testPreBootLoadKeepsOnlyTheLatestPath() {
        var queue = EngineLoadQueue()
        XCTAssertEqual(queue.requestLoad("/tmp/first.mpg"), .queued)
        XCTAssertEqual(queue.requestLoad("/tmp/second.mpg"), .queued)
        XCTAssertEqual(queue.bootSucceeded(), "/tmp/second.mpg")
        XCTAssertNil(queue.bootSucceeded())
        XCTAssertEqual(queue.requestLoad("/tmp/third.mpg"), .loadNow("/tmp/third.mpg"))
    }

    func testBootFailureClearsPendingLoadAndReplaysDlerror() {
        var queue = EngineLoadQueue()
        let message = "dlopen /App/Contents/Frameworks/libmpv.2.dylib: incompatible platform (have 'macOS', need 'macOS-26.0')"
        XCTAssertEqual(queue.requestLoad("/tmp/show.mpg"), .queued)
        queue.bootFailed(message)
        XCTAssertNil(queue.bootSucceeded())
        XCTAssertEqual(queue.requestLoad("/tmp/show.mpg"), .fail(message))
        XCTAssertEqual(
            LoadSignals.effect(phase: .loading, signal: .libraryFailure(message)),
            .libraryFailure(message)
        )
    }

    func testFileLoadedWithoutVideoFrameBecomesReady() {
        XCTAssertEqual(LoadSignals.effect(phase: .loading, signal: .fileLoaded), .ready)
        XCTAssertEqual(LoadSignals.effect(phase: .loading, signal: .audioPlayable), .ready)
        XCTAssertEqual(LoadSignals.effect(phase: .loading, signal: .framePresented), .ready)
        XCTAssertEqual(LoadSignals.effect(phase: .ready, signal: .fileLoaded), .none)
        XCTAssertEqual(LoadSignals.effect(phase: .error, signal: .audioPlayable), .none)
    }

    func testLoadTimeoutBecomesErrorOnlyWhileLoading() {
        let effect = LoadSignals.effect(phase: .loading, signal: .timedOut, timeout: 15)
        XCTAssertEqual(effect, .timedOut(LoadSignals.timeoutMessage(seconds: 15)))
        if case .timedOut(let message) = effect {
            XCTAssertTrue(message.contains("15 seconds"))
            XCTAssertTrue(message.contains("libmpv"))
        } else {
            XCTFail("expected timeout")
        }
        XCTAssertEqual(LoadSignals.effect(phase: .ready, signal: .timedOut), .none)
        XCTAssertEqual(LoadSignals.effect(phase: .missingLibrary, signal: .timedOut), .none)
        XCTAssertEqual(LoadSignals.effect(phase: .error, signal: .timedOut), .none)
    }

    func testMissingDylibOpenErrorIncludesDlerror() {
        let missing = "/tmp/mpeg-stream-edit-missing-libmpv.2.dylib"
        XCTAssertEqual(mpv_shim_open(missing), -1)
        let message = String(cString: mpv_shim_open_error())
        XCTAssertTrue(message.hasPrefix("dlopen \(missing):"), message)
        XCTAssertNotEqual(message, "libmpv failed to load")
        let detail = message.drop(while: { $0 != ":" }).dropFirst()
        XCTAssertFalse(detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, message)
    }
}
