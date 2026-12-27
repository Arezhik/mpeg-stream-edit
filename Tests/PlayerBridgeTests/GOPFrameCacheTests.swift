import XCTest
import MediaCore
@testable import PlayerBridge

final class GOPFrameCacheTests: XCTestCase {
    func testLongGOPClampsToMaxFramesAroundThePlayhead() {
        let window = GOPFrameCache.windowBounds(
            around: 1.0,
            keyframes: [0, 2, 4],
            fps: 30,
            maxFrames: 30,
            duration: 10
        )
        XCTAssertEqual(window.lowerBound, 0.5, accuracy: 1e-9)
        XCTAssertEqual(window.upperBound, 1.5, accuracy: 1e-9)
    }

    func testWindowNearZeroStaysAtTheGOPStart() {
        let window = GOPFrameCache.windowBounds(around: 0.1, keyframes: [0, 2], fps: 30, duration: 10)
        XCTAssertEqual(window.lowerBound, 0, accuracy: 1e-9)
        XCTAssertEqual(window.upperBound, 1, accuracy: 1e-9)
    }

    func testWindowNearTheGOPEndStaysInsideThatGOP() {
        let window = GOPFrameCache.windowBounds(around: 1.9, keyframes: [0, 2], fps: 30, duration: 10)
        XCTAssertEqual(window.lowerBound, 1, accuracy: 1e-9)
        XCTAssertEqual(window.upperBound, 2, accuracy: 1e-9)
    }

    func testShortGOPIsBoundedByKeyframes() {
        let window = GOPFrameCache.windowBounds(
            around: 0.25,
            keyframes: [0, 0.5, 1],
            fps: 30,
            duration: 10
        )
        XCTAssertEqual(window.lowerBound, 0, accuracy: 1e-9)
        XCTAssertEqual(window.upperBound, 0.5, accuracy: 1e-9)
    }

    func testEmptyIndexClampsToZeroAndDuration() {
        let start = GOPFrameCache.windowBounds(around: 0, keyframes: [], fps: 30, duration: 10)
        XCTAssertEqual(start.lowerBound, 0, accuracy: 1e-9)
        XCTAssertEqual(start.upperBound, 1, accuracy: 1e-9)
        let end = GOPFrameCache.windowBounds(around: 9.9, keyframes: [], fps: 30, duration: 10)
        XCTAssertEqual(end.lowerBound, 9, accuracy: 1e-9)
        XCTAssertEqual(end.upperBound, 10, accuracy: 1e-9)
        let negative = GOPFrameCache.windowBounds(around: -2, keyframes: [0, 1], fps: 30, duration: 10)
        XCTAssertGreaterThanOrEqual(negative.lowerBound, 0)
    }

    func testBinarySearchHitsInsideHalfAFrameAndMissesBeyondIt() {
        var cache = GOPFrameCache()
        let generation = cache.generation
        XCTAssertTrue(cache.insert(pixel(at: 1, tag: 1), generation: generation))
        XCTAssertTrue(cache.insert(pixel(at: 2, tag: 2), generation: generation))
        XCTAssertEqual(cache.frame(at: 1.01, fps: 30)?.buffer.pixels.first, 1)
        XCTAssertNil(cache.frame(at: 1.02, tolerance: 0.5 / 30))
        XCTAssertNil(cache.frame(at: 1.5, fps: 30))
        let nearest = cache.frame(at: 1.015, tolerance: 0.05)
        XCTAssertEqual(nearest?.sourceTime ?? -1, 1, accuracy: 1e-9)
        let closer = cache.frame(at: 1.012, tolerance: 0.05)
        XCTAssertEqual(closer?.sourceTime ?? -1, 1, accuracy: 1e-9)
    }

    func testNearestFrameWinsWhenTwoFallInsideTolerance() {
        var cache = GOPFrameCache()
        let generation = cache.generation
        _ = cache.insert(pixel(at: 1.0, tag: 1), generation: generation)
        _ = cache.insert(pixel(at: 1.02, tag: 2), generation: generation)
        let hit = cache.frame(at: 1.015, tolerance: 0.05)
        XCTAssertEqual(hit?.sourceTime ?? -1, 1.02, accuracy: 1e-9)
        XCTAssertEqual(hit?.buffer.pixels.first, 2)
    }

    func testStrictFortyFiveFrameLRUEvictsTheLeastRecentlyUsed() {
        var cache = GOPFrameCache()
        XCTAssertEqual(cache.capacity, 45)
        let generation = cache.generation
        for index in 0..<45 {
            XCTAssertTrue(cache.insert(pixel(at: Double(index) / 30, tag: UInt8(index & 0xff)), generation: generation))
        }
        XCTAssertEqual(cache.count, 45)
        _ = cache.frame(at: 0, fps: 30)
        XCTAssertTrue(cache.insert(pixel(at: 45.0 / 30, tag: 99), generation: generation))
        XCTAssertEqual(cache.count, 45)
        XCTAssertNil(cache.frame(at: 1.0 / 30, fps: 30))
        XCTAssertNotNil(cache.frame(at: 0, fps: 30))
        XCTAssertNotNil(cache.frame(at: 45.0 / 30, fps: 30))
        XCTAssertNotNil(cache.frame(at: 2.0 / 30, fps: 30))
    }

    func testReplacingAPTSDoesNotGrowTheCache() {
        var cache = GOPFrameCache(capacity: 2)
        let generation = cache.generation
        _ = cache.insert(pixel(at: 1, tag: 1), generation: generation)
        _ = cache.insert(pixel(at: 2, tag: 2), generation: generation)
        XCTAssertTrue(cache.insert(pixel(at: 1, tag: 7), generation: generation))
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.frame(at: 1, fps: 30)?.buffer.pixels.first, 7)
    }

    func testStaleGenerationIsRejected() {
        var cache = GOPFrameCache()
        let stale = cache.generation
        let fresh = cache.bumpGeneration()
        XCTAssertNotEqual(stale, fresh)
        XCTAssertFalse(cache.insert(pixel(at: 1, tag: 1), generation: stale))
        XCTAssertEqual(cache.count, 0)
        XCTAssertTrue(cache.insert(pixel(at: 1, tag: 4), generation: fresh))
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.frame(at: 1, fps: 30)?.buffer.pixels.first, 4)
    }

    func testPrefetchStartsOnEntryAndEarlierThanFiveFramesWithinFortyFive() {
        var cache = GOPFrameCache()
        XCTAssertEqual(cache.capacity, 45)
        let lead = GOPFrameCache.prefetchLeadFrames
        XCTAssertGreaterThan(lead, 5)
        XCTAssertLessThan(lead, cache.capacity)
        let count = 40
        let generation = cache.generation
        for index in 0..<count {
            _ = cache.insert(pixel(at: Double(index) / 30, tag: 1), generation: generation)
        }
        let fps = 30.0
        XCTAssertTrue(cache.needsPrefetch(at: Double(count - 1 - lead) / fps, direction: .forward, fps: fps))
        XCTAssertFalse(cache.needsPrefetch(at: Double(count - 1 - (lead + 1)) / fps, direction: .forward, fps: fps))
        XCTAssertTrue(cache.needsPrefetch(at: Double(lead) / fps, direction: .backward, fps: fps))
        XCTAssertFalse(cache.needsPrefetch(at: Double(lead + 1) / fps, direction: .backward, fps: fps))
        XCTAssertFalse(cache.needsPrefetch(at: Double(count - 1 - 6) / fps, direction: .forward, edgeMargin: 5, fps: fps))
        XCTAssertTrue(cache.needsPrefetch(at: Double(count - 1 - 5) / fps, direction: .forward, edgeMargin: 5, fps: fps))
        XCTAssertFalse(cache.needsPrefetch(at: 3, direction: .forward, fps: fps))
        let window = GOPFrameCache.windowBounds(
            around: 5,
            keyframes: [0, 100],
            fps: fps,
            maxFrames: cache.capacity,
            duration: 100
        )
        XCTAssertLessThanOrEqual((window.upperBound - window.lowerBound) * fps, Double(cache.capacity) + 0.01)

        XCTAssertTrue(GOPFrameCache.enteredNewWindow(from: nil, to: 0.1, keyframes: [0, 2, 4]))
        XCTAssertFalse(GOPFrameCache.enteredNewWindow(from: 0.2, to: 0.4, keyframes: [0, 2, 4]))
        XCTAssertTrue(GOPFrameCache.enteredNewWindow(from: 1.9, to: 2.0, keyframes: [0, 2, 4]))
        XCTAssertFalse(GOPFrameCache.enteredNewWindow(from: 2.0, to: 2.2, keyframes: [0, 2, 4]))
    }

    func testContainsWindowIsTrueOnlyWhenEveryFrameIsPresent() {
        var cache = GOPFrameCache()
        let fps = 10.0
        let generation = cache.generation
        for index in 0...10 {
            _ = cache.insert(pixel(at: Double(index) / fps, tag: 1), generation: generation)
        }
        XCTAssertTrue(cache.containsWindow(0...1, fps: fps))
        XCTAssertFalse(cache.containsWindow(0...1.2, fps: fps))
        XCTAssertFalse(cache.containsWindow(1.05...1.2, fps: fps))
        let empty = GOPFrameCache()
        XCTAssertFalse(empty.containsWindow(0...0.3, fps: fps))
    }

    func testPrefetchReusesOneFillAndDoesNotRestartACachedNeighbor() {
        var gate = GOPFillGate()
        let current = 0.0...1.0
        let neighbor = 1.0...2.0
        guard case .start(let id, let started, let cancel) = gate.decide(
            window: current,
            kind: .prefetch,
            neighborCached: false
        ) else {
            return XCTFail("expected a prefetch to start")
        }
        XCTAssertEqual(id, 1)
        XCTAssertEqual(started, current)
        XCTAssertNil(cancel)
        guard case .reuse(let reused) = gate.decide(window: current, kind: .prefetch, neighborCached: false) else {
            return XCTFail("in-flight prefetch of the same window was restarted")
        }
        XCTAssertEqual(reused, id)
        guard case .skip = gate.decide(window: neighbor, kind: .prefetch, neighborCached: true) else {
            return XCTFail("cached neighboring window started another prefetch")
        }
        XCTAssertEqual(gate.requestID, id)
        guard case .attach(let attached) = gate.decide(window: current, kind: .step, neighborCached: false) else {
            return XCTFail("cache miss cancelled the prefetch of its window")
        }
        XCTAssertEqual(attached, id)
        let repeated = gate.decide(window: current, kind: .prefetch, neighborCached: true)
        if case .start = repeated {
            XCTFail("prefetch restarted while that window was in flight")
        }
        gate.finish(id)
        XCTAssertNil(gate.requestID)
        XCTAssertNil(gate.window)
        guard case .start(let next, let nextWindow, let nextCancel) = gate.decide(
            window: neighbor,
            kind: .step,
            neighborCached: true
        ) else {
            return XCTFail("expected a new fill after the prefetch finished")
        }
        XCTAssertNil(nextCancel)
        XCTAssertEqual(nextWindow, neighbor)
        XCTAssertNotEqual(next, id)
    }

    /// Cancelling a fill drops the window. The next fill must not attach or reuse that id.
    func testCancelActiveDropsTheFillWithoutReusingItsRequestID() {
        var gate = GOPFillGate()
        guard case .start(let id, let window, let cancel) = gate.decide(
            window: 0...1,
            kind: .step,
            neighborCached: false
        ) else {
            return XCTFail("expected a fill to start")
        }
        XCTAssertNil(cancel)
        XCTAssertEqual(window, 0...1)
        XCTAssertEqual(gate.issuedThrough, id)
        let dropped = gate.cancelActive()
        XCTAssertEqual(dropped, id)
        XCTAssertNil(gate.requestID)
        XCTAssertNil(gate.window)
        XCTAssertEqual(gate.issuedThrough, id)
        guard case .start(let next, _, let nextCancel) = gate.decide(
            window: 0...1,
            kind: .step,
            neighborCached: false
        ) else {
            return XCTFail("cancelled fill was joined again")
        }
        XCTAssertNil(nextCancel)
        XCTAssertGreaterThan(next, id)
        XCTAssertEqual(gate.issuedThrough, next)
        gate.cancelActive()
        XCTAssertNil(gate.requestID)
        let idle = gate.cancelActive()
        XCTAssertNil(idle)
        XCTAssertGreaterThanOrEqual(gate.issuedThrough, next)
    }

    func testPurgeDropsEveryFrame() {
        var cache = GOPFrameCache()
        _ = cache.insert(pixel(at: 1, tag: 1), generation: cache.generation)
        _ = cache.insert(pixel(at: 2, tag: 2), generation: cache.generation)
        cache.purge()
        XCTAssertEqual(cache.count, 0)
        XCTAssertNil(cache.frame(at: 1, fps: 30))
        XCTAssertFalse(cache.needsPrefetch(at: 1, direction: .forward, fps: 30))
    }

    private func pixel(at time: TimeInterval, tag: UInt8) -> CachedVideoFrame {
        CachedVideoFrame(
            sourceTime: time,
            buffer: FrameBuffer(pixels: Data([tag, 0, 0, 0]), width: 1, height: 1, stride: 4)
        )
    }
}
