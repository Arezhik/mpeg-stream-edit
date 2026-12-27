import XCTest
import MediaCore
@testable import PlayerBridge

final class PausedStepNavigatorTests: XCTestCase {
    func testForwardAndBackwardStepsHitTheCachedGOP() {
        let url = URL(fileURLWithPath: "/tmp/movie.mpg")
        let timeline = ProjectTimeline.whole(url: url, duration: 10)
        var cache = loadedCache(times: Array(stride(from: 0.0, through: 2.0, by: 0.1)))
        let forward = PausedStepNavigator.step(
            timeline: timeline,
            timelineTime: 1.0,
            direction: .forward,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 10
        )
        guard case .hit(let forwardFrame, let forwardPoint) = forward else {
            return XCTFail("expected a cache hit, got \(String(describing: forward))")
        }
        XCTAssertEqual(forwardFrame.sourceTime, 1.1, accuracy: 1e-9)
        XCTAssertEqual(forwardPoint.sourceTime, 1.1, accuracy: 1e-9)
        XCTAssertEqual(forwardPoint.timelineTime, 1.1, accuracy: 1e-9)
        XCTAssertEqual(forwardPoint.sourceURL, url)

        let backward = PausedStepNavigator.step(
            timeline: timeline,
            timelineTime: 1.0,
            direction: .backward,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 10
        )
        guard case .hit(let backFrame, let backPoint) = backward else {
            return XCTFail("expected a cache hit, got \(String(describing: backward))")
        }
        XCTAssertEqual(backFrame.sourceTime, 0.9, accuracy: 1e-9)
        XCTAssertEqual(backPoint.timelineTime, 0.9, accuracy: 1e-9)
        XCTAssertEqual(backPoint.sourceTime, 0.9, accuracy: 1e-9)
    }

    func testForwardStepAcrossACutLandsOnTheNextSegmentBoundary() {
        let url = URL(fileURLWithPath: "/tmp/movie.mpg")
        var timeline = ProjectTimeline.whole(url: url, duration: 10)
        timeline.remove(from: 4, to: 6)
        var cache = loadedCache(times: [3.9, 4.0, 6.0, 6.1])
        let crossed = PausedStepNavigator.step(
            timeline: timeline,
            timelineTime: 3.9,
            direction: .forward,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 10
        )
        guard case .hit(let frame, let point) = crossed else {
            return XCTFail("expected a hit on the next kept segment, got \(String(describing: crossed))")
        }
        XCTAssertEqual(point.sourceTime, 6.0, accuracy: 1e-6)
        XCTAssertEqual(point.timelineTime, 4.0, accuracy: 1e-6)
        XCTAssertEqual(frame.sourceTime, 6.0, accuracy: 1e-6)
        XCTAssertNotEqual(point.sourceTime, 4.0, accuracy: 0.01)

        var overshootCache = loadedCache(times: [6.0])
        let overshoot = PausedStepNavigator.step(
            timeline: timeline,
            timelineTime: 3.95,
            direction: .forward,
            fps: 10,
            cache: &overshootCache,
            keyframes: [0, 5, 10],
            sourceDuration: 10
        )
        guard case .hit(let edgeFrame, let edgePoint) = overshoot else {
            return XCTFail("expected the boundary frame, got \(String(describing: overshoot))")
        }
        XCTAssertEqual(edgePoint.sourceTime, 6.0, accuracy: 1e-6)
        XCTAssertEqual(edgeFrame.sourceTime, 6.0, accuracy: 1e-6)
    }

    func testBackwardStepAcrossACutLandsOnThePreviousSegmentBoundary() {
        let url = URL(fileURLWithPath: "/tmp/movie.mpg")
        var timeline = ProjectTimeline.whole(url: url, duration: 10)
        timeline.remove(from: 4, to: 6)
        var cache = loadedCache(times: [3.9, 6.0])
        let crossed = PausedStepNavigator.step(
            timeline: timeline,
            timelineTime: 4.0,
            direction: .backward,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 10
        )
        guard case .hit(let frame, let point) = crossed else {
            return XCTFail("expected a hit on the previous segment, got \(String(describing: crossed))")
        }
        XCTAssertEqual(point.timelineTime, 3.9, accuracy: 1e-6)
        XCTAssertEqual(point.sourceTime, 3.9, accuracy: 1e-6)
        XCTAssertEqual(frame.sourceTime, 3.9, accuracy: 1e-6)
    }

    func testMissReportsTheTargetAndThePrefetchWindow() {
        let url = URL(fileURLWithPath: "/tmp/movie.mpg")
        let timeline = ProjectTimeline.whole(url: url, duration: 10)
        var cache = GOPFrameCache()
        let missed = PausedStepNavigator.step(
            timeline: timeline,
            timelineTime: 1.0,
            direction: .forward,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 10
        )
        guard case .miss(let target, let window) = missed else {
            return XCTFail("expected a miss, got \(String(describing: missed))")
        }
        XCTAssertEqual(target.sourceTime, 1.1, accuracy: 1e-9)
        XCTAssertEqual(target.timelineTime, 1.1, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(target.sourceTime, window.lowerBound - 0.000_1)
        XCTAssertLessThanOrEqual(target.sourceTime, window.upperBound + 0.000_1)
        XCTAssertTrue(PausedStepNavigator.usesEngineFallback(.miss(target: target, prefetchWindow: window)))
    }

    func testDecoderFailureFallsBackEvenWhenTheFrameIsCached() {
        let url = URL(fileURLWithPath: "/tmp/movie.mpg")
        let timeline = ProjectTimeline.whole(url: url, duration: 10)
        var cache = loadedCache(times: [1.1])
        let failed = PausedStepNavigator.step(
            timeline: timeline,
            timelineTime: 1.0,
            direction: .forward,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 10,
            decoderFailed: true
        )
        guard case .miss(let target, let window) = failed else {
            return XCTFail("expected engine fallback, got \(String(describing: failed))")
        }
        XCTAssertEqual(target.sourceTime, 1.1, accuracy: 1e-9)
        XCTAssertTrue(PausedStepNavigator.usesEngineFallback(.miss(target: target, prefetchWindow: window)))
        let cached = cache.frame(at: 1.1, fps: 10)
        XCTAssertNotNil(cached)
        XCTAssertFalse(PausedStepNavigator.usesEngineFallback(.hit(cached!, target)))
    }

    func testCachedSingleStepStaysImmediate() {
        let timeline = whole()
        var cache = loadedCache(times: [1.1, 1.2])
        var session = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        let effect = press(&session, .forward, timeline: timeline, cache: &cache, known: [1.0, 1.1, 1.2])
        guard case .show(let frame, let timelineTime, _) = effect else {
            return XCTFail("expected an immediate cache hit, got \(String(describing: effect))")
        }
        XCTAssertEqual(frame.sourceTime, 1.1, accuracy: 1e-9)
        XCTAssertEqual(timelineTime, 1.1, accuracy: 1e-9)
        XCTAssertEqual(session.displayedSource, 1.1, accuracy: 1e-9)
        XCTAssertNil(session.inFlightRequest)
        XCTAssertNil(session.pendingSource)
    }

    func testRepeatedMissesReuseOneDecodeForTheSameWindow() {
        let timeline = whole()
        var cache = GOPFrameCache()
        var session = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        var starts: [UInt64] = []
        var reuses = 0
        var windows: [ClosedRange<TimeInterval>] = []
        for _ in 0..<6 {
            let effect = press(&session, .forward, timeline: timeline, cache: &cache)
            switch effect {
            case .startDecode(let requestID, let window, _, _):
                starts.append(requestID)
                windows.append(window)
            case .reuseDecode(let requestID, _, _):
                XCTAssertEqual(requestID, starts.first)
                reuses += 1
            default:
                return XCTFail("expected a decode ticket, got \(String(describing: effect))")
            }
        }
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(reuses, 5)
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(session.displayedSource, 1.0, accuracy: 1e-9)
        XCTAssertEqual(session.pendingSource ?? -1, 1.6, accuracy: 1e-9)
        XCTAssertEqual(session.inFlightRequest, starts.first)
    }

    func testRepeatsCoalesceAndStopOnKeyRelease() {
        let timeline = whole()
        var cache = GOPFrameCache()
        var session = HeldStepState(displayedTimeline: 0, displayedSource: 0)
        var request: UInt64 = 0
        for _ in 0..<4 {
            let effect = press(&session, .forward, timeline: timeline, cache: &cache)
            if case .startDecode(let requestID, _, _, _) = effect { request = requestID }
        }
        XCTAssertTrue(session.keyHeld)
        XCTAssertEqual(session.pendingSource ?? -1, 0.4, accuracy: 1e-9)
        XCTAssertEqual(session.displayedSource, 0, accuracy: 1e-9)
        session.releaseKey()
        XCTAssertFalse(session.keyHeld)
        XCTAssertEqual(session.pendingSource ?? -1, 0.4, accuracy: 1e-9)
        let filled = session.receive(
            requestID: request,
            frames: frames(at: [0.1, 0.2, 0.3, 0.4]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertFalse(filled.discarded)
        XCTAssertEqual(filled.shownSource ?? -1, 0.4, accuracy: 1e-9)
        XCTAssertEqual(filled.shownTimeline ?? -1, 0.4, accuracy: 1e-9)
        XCTAssertNil(filled.seekSource)
        XCTAssertEqual(session.displayedSource, 0.4, accuracy: 1e-9)
        XCTAssertNil(session.inFlightRequest)
        XCTAssertNil(session.pendingSource)
        let late = session.receive(
            requestID: request,
            frames: frames(at: [0.5]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(late.discarded)
        XCTAssertNil(late.shownSource)
        XCTAssertEqual(session.displayedSource, 0.4, accuracy: 1e-9)
    }

    func testStaleDecodeResultsAreDiscarded() {
        let timeline = whole()
        var cache = GOPFrameCache()
        var session = HeldStepState(displayedTimeline: 0, displayedSource: 0)
        var first: UInt64?
        var second: UInt64?
        for _ in 0..<6 {
            let effect = press(
                &session,
                .forward,
                timeline: timeline,
                cache: &cache,
                keyframes: [0, 0.5, 1]
            )
            switch effect {
            case .startDecode(let requestID, _, let target, _):
                if first == nil {
                    first = requestID
                    XCTAssertEqual(target, 0.1, accuracy: 1e-9)
                } else {
                    second = requestID
                    XCTAssertEqual(target, 0.6, accuracy: 1e-9)
                }
            case .reuseDecode:
                break
            default:
                return XCTFail("expected decode reuse until the window changes, got \(String(describing: effect))")
            }
        }
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 2)
        XCTAssertNotEqual(first, second)
        let stale = session.receive(
            requestID: first ?? 0,
            frames: frames(at: [0.1, 0.2, 0.3, 0.4, 0.5]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(stale.discarded)
        XCTAssertNil(stale.shownSource)
        XCTAssertEqual(session.displayedSource, 0, accuracy: 1e-9)
        XCTAssertEqual(cache.count, 0)
        let current = session.receive(
            requestID: second ?? 0,
            frames: frames(at: [0.6]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertFalse(current.discarded)
        XCTAssertEqual(current.shownSource ?? -1, 0.6, accuracy: 1e-9)
        XCTAssertEqual(session.displayedSource, 0.6, accuracy: 1e-9)
    }

    func testDecoderFailureFallsBackToAnAbsoluteSeekAndSteppingCanResume() {
        let timeline = whole()
        var cache = loadedCache(times: [1.1])
        var session = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        let blocked = press(&session, .forward, timeline: timeline, cache: &cache, decoderFailed: true)
        guard case .fallback(let blockedTarget, let blockedSeek, _) = blocked else {
            return XCTFail("expected fallback while the decoder is failed, got \(String(describing: blocked))")
        }
        XCTAssertEqual(blockedTarget, 1.1, accuracy: 1e-9)
        XCTAssertEqual(blockedSeek, 1.1, accuracy: 1e-9)
        XCTAssertNil(session.inFlightRequest)

        var empty = GOPFrameCache()
        var live = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        guard case .startDecode(let requestID, _, let target, _) = press(&live, .forward, timeline: timeline, cache: &empty) else {
            return XCTFail("expected a decode to start")
        }
        XCTAssertEqual(target, 1.1, accuracy: 1e-9)
        let failed = live.receive(
            requestID: requestID,
            frames: [],
            cache: &empty,
            generation: empty.generation,
            failed: true
        )
        XCTAssertFalse(failed.discarded)
        XCTAssertNil(failed.shownSource)
        XCTAssertEqual(failed.seekSource ?? -1, 1.1, accuracy: 1e-9)
        XCTAssertNil(live.inFlightRequest)
        XCTAssertEqual(live.displayedSource, 1.0, accuracy: 1e-9)
        let ignored = live.receive(
            requestID: requestID,
            frames: frames(at: [1.1]),
            cache: &empty,
            generation: empty.generation,
            failed: false
        )
        XCTAssertTrue(ignored.discarded)
        XCTAssertEqual(empty.count, 0)

        var backward = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        guard case .startDecode(let backID, _, let backTarget, _) = press(&backward, .backward, timeline: timeline, cache: &empty) else {
            return XCTFail("expected a backward decode")
        }
        let backFail = backward.receive(
            requestID: backID,
            frames: [],
            cache: &empty,
            generation: empty.generation,
            failed: true
        )
        let expected = FrameBackStep.seekSource(frameStart: backTarget, frameEnd: 1.0, fps: 10)
        XCTAssertEqual(backFail.seekSource ?? -1, expected, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(backFail.seekSource ?? -1, 0)
        XCTAssertLessThan(backFail.seekSource ?? 0, 1.0)
        guard case .startDecode = press(&backward, .forward, timeline: timeline, cache: &empty) else {
            return XCTFail("stepping stayed stuck after fallback")
        }
    }

    func testPendingClearsOnTimeoutPlaySeekLoadAndWindowClose() {
        let timeline = whole()
        let reasons: [HeldStepCancel] = [.timedOut, .play, .seek, .load, .windowClosed]
        for reason in reasons {
            var cache = GOPFrameCache()
            var session = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
            guard case .startDecode(let requestID, _, let target, _) = press(&session, .forward, timeline: timeline, cache: &cache) else {
                return XCTFail("expected a decode for \(reason)")
            }
            let cleared = session.clear(reason)
            XCTAssertNil(session.inFlightRequest, "\(reason) left a decode in flight")
            XCTAssertNil(session.pendingSource, "\(reason) left a pending target")
            XCTAssertFalse(session.keyHeld)
            if reason == .timedOut {
                XCTAssertEqual(cleared.seekSource ?? -1, target, accuracy: 1e-9)
            } else {
                XCTAssertNil(cleared.seekSource, "\(reason) should not seek")
            }
            let late = session.receive(
                requestID: requestID,
                frames: frames(at: [target]),
                cache: &cache,
                generation: cache.generation,
                failed: false
            )
            XCTAssertTrue(late.discarded)
            XCTAssertEqual(cache.count, 0)
            guard case .startDecode = press(&session, .forward, timeline: timeline, cache: &cache) else {
                return XCTFail("stepping stayed stuck after \(reason)")
            }
        }
    }

    func testStepUsesTheDisplayedFrameRatherThanADriftedRequest() {
        let timeline = whole()
        let known = [1.00, 1.08, 1.16]
        var cache = loadedCache(times: known)
        var session = HeldStepState(displayedTimeline: 1.08, displayedSource: 1.08)
        let forward = press(&session, .forward, timeline: timeline, cache: &cache, known: known)
        guard case .show(let frame, let timelineTime, _) = forward else {
            return XCTFail("expected the next displayed frame, got \(String(describing: forward))")
        }
        XCTAssertEqual(frame.sourceTime, 1.16, accuracy: 1e-9)
        XCTAssertEqual(timelineTime, 1.16, accuracy: 1e-9)
        let backward = press(&session, .backward, timeline: timeline, cache: &cache, known: known)
        guard case .show(let back, _, _) = backward else {
            return XCTFail("expected to return to the displayed frame, got \(String(describing: backward))")
        }
        XCTAssertEqual(back.sourceTime, 1.08, accuracy: 1e-9)
        XCTAssertEqual(session.displayedSource, 1.08, accuracy: 1e-9)
    }

    func testForwardForwardBackAndBackBackForwardAcrossAGOPBoundary() {
        let fps = 30000.0 / 1001.0
        let frame = 1.0 / fps
        let offset = 12345.678
        var frameTimes: [TimeInterval] = []
        for index in 0..<24 {
            frameTimes.append(offset + Double(index) * frame)
        }
        var known = frameTimes
        for index in 0..<23 {
            known.append(frameTimes[index] + frame * 0.5)
        }
        let keyframes = [frameTimes[0], frameTimes[8], frameTimes[16]]
        let timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: "/tmp/movie.mpg"), duration: offset + 30)
        var cache = loadedCache(times: known)
        let start = 7

        func land(_ directions: [PausedStepDirection]) -> TimeInterval {
            var session = HeldStepState(
                displayedTimeline: frameTimes[start],
                displayedSource: frameTimes[start]
            )
            var shown = frameTimes[start]
            for direction in directions {
                let effect = press(
                    &session,
                    direction,
                    timeline: timeline,
                    cache: &cache,
                    fps: fps,
                    keyframes: keyframes,
                    known: known
                )
                guard case .show(let frame, let timelineTime, let prefetch) = effect else {
                    XCTFail("expected a cached frame, got \(String(describing: effect))")
                    return -1
                }
                shown = frame.sourceTime
                XCTAssertEqual(timelineTime, frame.sourceTime, accuracy: 1e-6)
                if direction == .forward && frame.sourceTime == frameTimes[8] {
                    XCTAssertTrue(prefetch)
                }
            }
            return shown
        }

        XCTAssertEqual(land([.forward]), frameTimes[8], accuracy: 1e-9)
        XCTAssertEqual(
            land([.forward, .forward, .backward, .backward]),
            frameTimes[start],
            accuracy: 1e-9
        )
        XCTAssertEqual(
            land([.backward, .backward, .forward, .forward]),
            frameTimes[start],
            accuracy: 1e-9
        )

        var entry = HeldStepState(displayedTimeline: frameTimes[2], displayedSource: frameTimes[2])
        let first = press(
            &entry,
            .forward,
            timeline: timeline,
            cache: &cache,
            fps: fps,
            keyframes: keyframes,
            known: known
        )
        guard case .show(_, _, let prefetchesOnEntry) = first else {
            return XCTFail("expected a show on entry, got \(String(describing: first))")
        }
        XCTAssertTrue(prefetchesOnEntry)
        let second = press(
            &entry,
            .forward,
            timeline: timeline,
            cache: &cache,
            fps: fps,
            keyframes: keyframes,
            known: known
        )
        guard case .show(let middle, _, let prefetchesInside) = second else {
            return XCTFail("expected a show inside the GOP, got \(String(describing: second))")
        }
        XCTAssertEqual(middle.sourceTime, frameTimes[4], accuracy: 1e-9)
        XCTAssertFalse(prefetchesInside)
    }

    func testCachedReversalOutsideTheInFlightWindowDropsThatDecode() {
        let timeline = whole()
        let keyframes = [0, 0.5, 1.0, 1.5, 2.0]
        var cache = loadedCache(times: [0.8, 0.9])
        var session = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        guard case .startDecode(let requestID, let window, let target, _) = press(
            &session,
            .forward,
            timeline: timeline,
            cache: &cache,
            keyframes: keyframes
        ) else {
            return XCTFail("expected the forward miss to start one decode")
        }
        XCTAssertEqual(target, 1.1, accuracy: 1e-9)
        XCTAssertFalse(window.contains(0.9))
        guard case .reuseDecode(let reused, let inside, _) = press(
            &session,
            .backward,
            timeline: timeline,
            cache: &cache,
            keyframes: keyframes
        ) else {
            return XCTFail("expected the backward step inside the window to keep the decode")
        }
        XCTAssertEqual(reused, requestID)
        XCTAssertEqual(inside, 1.0, accuracy: 1e-9)

        let reversed = press(&session, .backward, timeline: timeline, cache: &cache, keyframes: keyframes)
        guard case .show(let frame, let timelineTime, _) = reversed else {
            return XCTFail("expected the cached frame outside the window, got \(String(describing: reversed))")
        }
        XCTAssertEqual(frame.sourceTime, 0.9, accuracy: 1e-9)
        XCTAssertEqual(timelineTime, 0.9, accuracy: 1e-9)
        XCTAssertEqual(session.displayedSource, 0.9, accuracy: 1e-9)
        XCTAssertNil(session.inFlightRequest)
        XCTAssertNil(session.pendingSource)
        XCTAssertEqual(session.cancelledFill, requestID)

        let stale = session.receive(
            requestID: requestID,
            frames: frames(at: [1.1, 1.2]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(stale.discarded)
        XCTAssertNil(stale.shownSource)
        XCTAssertEqual(session.displayedSource, 0.9, accuracy: 1e-9)
        XCTAssertNil(cache.frame(at: 1.1, fps: 10))

        guard case .startDecode(let resumed, _, let nextTarget, _) = press(
            &session,
            .forward,
            timeline: timeline,
            cache: &cache,
            keyframes: keyframes
        ) else {
            return XCTFail("expected a new decode after the cached reversal")
        }
        XCTAssertNotEqual(resumed, requestID)
        XCTAssertEqual(nextTarget, 1.0, accuracy: 1e-9)
        let late = session.receive(
            requestID: requestID,
            frames: frames(at: [1.1]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(late.discarded)
        XCTAssertEqual(session.inFlightRequest, resumed)
        XCTAssertEqual(session.displayedSource, 0.9, accuracy: 1e-9)
    }

    /// Frames came back, but not the one the step asked for. The fallback still
    /// names that frame: backward seeks are offset, so the seek time is not the target.
    func testSuccessfulDecodeThatMissesTheTargetKeepsSourceAndTimeline() {
        let timeline = whole()
        var forwardCache = GOPFrameCache()
        var forward = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        guard case .startDecode(let requestID, _, let target, let timelineTime) = press(
            &forward,
            .forward,
            timeline: timeline,
            cache: &forwardCache
        ) else {
            return XCTFail("expected a forward decode")
        }
        let missed = forward.receive(
            requestID: requestID,
            frames: frames(at: [1.4]),
            cache: &forwardCache,
            generation: forwardCache.generation,
            failed: false
        )
        XCTAssertFalse(missed.discarded)
        XCTAssertNil(missed.shownSource)
        XCTAssertEqual(missed.seekSource ?? -1, target, accuracy: 1e-9)
        XCTAssertEqual(missed.targetSource ?? -1, target, accuracy: 1e-9)
        XCTAssertEqual(missed.timeline ?? -1, timelineTime, accuracy: 1e-9)
        XCTAssertNil(forwardCache.frame(at: target, fps: 10))

        var backwardCache = GOPFrameCache()
        var backward = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        guard case .startDecode(let backID, _, let backTarget, let backTimeline) = press(
            &backward,
            .backward,
            timeline: timeline,
            cache: &backwardCache
        ) else {
            return XCTFail("expected a backward decode")
        }
        let backMiss = backward.receive(
            requestID: backID,
            frames: frames(at: [0.2]),
            cache: &backwardCache,
            generation: backwardCache.generation,
            failed: false
        )
        let offset = FrameBackStep.seekSource(frameStart: backTarget, frameEnd: 1.0, fps: 10)
        XCTAssertFalse(backMiss.discarded)
        XCTAssertNil(backMiss.shownSource)
        XCTAssertEqual(backMiss.seekSource ?? -1, offset, accuracy: 1e-9)
        XCTAssertNotEqual(backMiss.seekSource ?? -1, backTarget, accuracy: 1e-4)
        XCTAssertEqual(backMiss.targetSource ?? -1, backTarget, accuracy: 1e-9)
        XCTAssertEqual(backMiss.timeline ?? -1, backTimeline, accuracy: 1e-9)
        XCTAssertEqual(backward.displayedSource, 1.0, accuracy: 1e-9)
        XCTAssertEqual(backward.displayedTimeline, 1.0, accuracy: 1e-9)
    }

    /// A prefetch minted by the fill gate must not share an id with the step decode.
    func testStepOutsideAnInFlightPrefetchMintsAFreshRequestID() {
        let timeline = whole()
        var cache = GOPFrameCache()
        var session = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        let effect = session.press(
            direction: .forward,
            timeline: timeline,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 20_000,
            knownFrames: [],
            decoderFailed: false,
            prefetchInFlight: (requestID: 4, window: 8.0...9.0)
        )
        guard case .startDecode(let requestID, _, let target, _) = effect else {
            return XCTFail("expected a new decode outside the prefetch, got \(String(describing: effect))")
        }
        XCTAssertEqual(target, 1.1, accuracy: 1e-9)
        XCTAssertGreaterThan(requestID, 4)
        let stale = session.receive(
            requestID: 4,
            frames: frames(at: [1.1]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(stale.discarded)
        XCTAssertNil(stale.shownSource)
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(session.inFlightRequest, requestID)
        XCTAssertEqual(session.displayedSource, 1.0, accuracy: 1e-9)
    }

    /// Resync and fallback build a new session. It must not mint an id that is still in flight.
    func testRebuiltHeldSessionSkipsIDsAlreadyIssued() {
        let timeline = whole()
        var cache = GOPFrameCache()
        var first = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        guard case .startDecode(let outstanding, _, _, _) = press(
            &first,
            .forward,
            timeline: timeline,
            cache: &cache
        ) else {
            return XCTFail("expected the original decode")
        }
        var second = HeldStepState(
            displayedTimeline: 1.0,
            displayedSource: 1.0,
            issuedThrough: max(first.issuedThrough, outstanding)
        )
        guard case .startDecode(let minted, _, _, _) = press(
            &second,
            .forward,
            timeline: timeline,
            cache: &cache
        ) else {
            return XCTFail("expected the replacement decode")
        }
        XCTAssertGreaterThan(minted, outstanding)
        let stale = second.receive(
            requestID: outstanding,
            frames: frames(at: [1.1]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(stale.discarded)
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(second.inFlightRequest, minted)
        XCTAssertEqual(second.displayedSource, 1.0, accuracy: 1e-9)
    }

    func testCacheMissAttachesToThePrefetchOfThatWindow() {
        let timeline = whole()
        var cache = GOPFrameCache()
        var session = HeldStepState(displayedTimeline: 1.0, displayedSource: 1.0)
        let window = GOPFrameCache.windowBounds(
            around: 1.1,
            keyframes: [0, 5, 10],
            fps: 10,
            duration: 20_000
        )
        let attached = session.press(
            direction: .forward,
            timeline: timeline,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 20_000,
            knownFrames: [],
            decoderFailed: false,
            prefetchInFlight: (requestID: 7, window: window)
        )
        guard case .reuseDecode(let requestID, let target, _) = attached else {
            return XCTFail("expected the miss to join the prefetch, got \(String(describing: attached))")
        }
        XCTAssertEqual(requestID, 7)
        XCTAssertEqual(target, 1.1, accuracy: 1e-9)
        XCTAssertEqual(session.inFlightRequest, 7)
        XCTAssertNil(session.cancelledFill)

        let elsewhere = session.press(
            direction: .forward,
            timeline: timeline,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 20_000,
            knownFrames: [],
            decoderFailed: false,
            prefetchInFlight: (requestID: 7, window: 8.0...9.0)
        )
        guard case .startDecode(let fresh, _, _, _) = elsewhere else {
            return XCTFail("expected a new decode outside the prefetch window, got \(String(describing: elsewhere))")
        }
        XCTAssertNotEqual(fresh, 7)
        XCTAssertEqual(session.inFlightRequest, fresh)
        let stalePrefetch = session.receive(
            requestID: 7,
            frames: frames(at: [1.1]),
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(stalePrefetch.discarded)
        XCTAssertEqual(cache.count, 0)
    }

    func testHeldStepStillJumpsACutInBothDirections() {
        let url = URL(fileURLWithPath: "/tmp/movie.mpg")
        var timeline = ProjectTimeline.whole(url: url, duration: 10)
        timeline.remove(from: 4, to: 6)
        var cache = loadedCache(times: [3.8, 3.9, 6.0, 6.1])
        let known = [3.8, 3.9, 4.0, 6.0, 6.1]
        var forward = HeldStepState(displayedTimeline: 3.9, displayedSource: 3.9)
        let crossed = press(&forward, .forward, timeline: timeline, cache: &cache, known: known)
        guard case .show(let frame, let timelineTime, _) = crossed else {
            return XCTFail("expected the next segment, got \(String(describing: crossed))")
        }
        XCTAssertEqual(frame.sourceTime, 6.0, accuracy: 1e-6)
        XCTAssertEqual(timelineTime, 4.0, accuracy: 1e-6)

        var backward = HeldStepState(displayedTimeline: 4.0, displayedSource: 6.0)
        let returned = press(&backward, .backward, timeline: timeline, cache: &cache, known: known)
        guard case .show(let back, let backTimeline, _) = returned else {
            return XCTFail("expected the previous segment, got \(String(describing: returned))")
        }
        XCTAssertEqual(back.sourceTime, 3.9, accuracy: 1e-6)
        XCTAssertEqual(backTimeline, 3.9, accuracy: 1e-6)
    }

    private func whole() -> ProjectTimeline {
        ProjectTimeline.whole(url: URL(fileURLWithPath: "/tmp/movie.mpg"), duration: 10)
    }

    private func frames(at times: [TimeInterval]) -> [CachedVideoFrame] {
        times.map { time in
            CachedVideoFrame(
                sourceTime: time,
                buffer: FrameBuffer(pixels: Data([1]), width: 1, height: 1, stride: 4)
            )
        }
    }

    private func press(
        _ session: inout HeldStepState,
        _ direction: PausedStepDirection,
        timeline: ProjectTimeline,
        cache: inout GOPFrameCache,
        fps: Double = 10,
        keyframes: [TimeInterval] = [0, 5, 10],
        known: [TimeInterval] = [],
        decoderFailed: Bool = false
    ) -> HeldStepState.Effect? {
        session.press(
            direction: direction,
            timeline: timeline,
            fps: fps,
            cache: &cache,
            keyframes: keyframes,
            sourceDuration: timeline.duration > 0 ? max(timeline.duration, 20_000) : 20_000,
            knownFrames: known,
            decoderFailed: decoderFailed
        )
    }

    private func loadedCache(times: [TimeInterval]) -> GOPFrameCache {
        var cache = GOPFrameCache()
        let generation = cache.generation
        for (index, time) in times.enumerated() {
            _ = cache.insert(
                CachedVideoFrame(
                    sourceTime: time,
                    buffer: FrameBuffer(pixels: Data([UInt8(index & 0xff)]), width: 1, height: 1, stride: 4)
                ),
                generation: generation
            )
        }
        return cache
    }
}
