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
