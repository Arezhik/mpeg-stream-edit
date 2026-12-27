import MediaCore
import XCTest
@testable import PlayerBridge

final class PlaybackPaceTests: XCTestCase {
    private let file = URL(fileURLWithPath: "/tmp/show.mpg")

    func testScrubKeepsTheRateFromTheStartOfTheGesture() {
        var gesture = ScrubGesture()
        gesture.begin(rate: 2)
        gesture.begin(rate: 0)
        XCTAssertFalse(gesture.pauses)
        XCTAssertEqual(gesture.resumeRate, 2)
        gesture.end()
        XCTAssertTrue(gesture.pauses)
        gesture.begin(rate: 0)
        XCTAssertTrue(gesture.pauses)
        gesture.end()
        gesture.begin(rate: -4)
        XCTAssertFalse(gesture.pauses)
        XCTAssertEqual(gesture.resumeRate, -4)
    }

    func testPlayheadSkipsSubFrameNoise() {
        XCTAssertFalse(PlayheadCadence.shouldPublish(from: 1, to: 1, fps: 29.97))
        XCTAssertFalse(PlayheadCadence.shouldPublish(from: 1, to: 1.01, fps: 29.97))
        XCTAssertTrue(PlayheadCadence.shouldPublish(from: 1, to: 1.04, fps: 29.97))
        XCTAssertTrue(PlayheadCadence.shouldPublish(from: 10, to: 0, fps: 29.97))
    }

    func testKeyframeTimesRebuildOnlyWhenTheAssetOrEditChanges() {
        var cache = KeyframeTimelineCache()
        let keys: [TimeInterval] = [0, 0.5, 1, 2, 2.5, 4]
        let whole = ProjectTimeline.whole(url: file, duration: 10)
        let first = cache.times(sourceURL: file, keyframes: keys, timeline: whole)
        let second = cache.times(sourceURL: file, keyframes: keys, timeline: whole)
        XCTAssertEqual(first, [0, 0.5, 1, 2, 2.5, 4])
        XCTAssertEqual(second, first)
        XCTAssertEqual(cache.rebuilds, 1)

        var cut = whole
        cut.remove(from: 2, to: 4)
        let edited = cache.times(sourceURL: file, keyframes: keys, timeline: cut)
        XCTAssertEqual(edited, [0, 0.5, 1, 2])
        XCTAssertEqual(cache.rebuilds, 2)
        _ = cache.times(sourceURL: file, keyframes: keys, timeline: cut)
        XCTAssertEqual(cache.rebuilds, 2)

        let replaced = cache.times(sourceURL: file, keyframes: [0, 3], timeline: cut)
        XCTAssertEqual(replaced, [0])
        XCTAssertEqual(cache.rebuilds, 3)

        XCTAssertEqual(cache.times(sourceURL: nil, keyframes: keys, timeline: cut), [])
        XCTAssertEqual(cache.rebuilds, 4)
        XCTAssertEqual(cache.times(sourceURL: nil, keyframes: [], timeline: ProjectTimeline()), [])
        XCTAssertEqual(cache.rebuilds, 4)
    }

    func testRapidFramesKeepOnlyTheLatestUntilItIsTaken() {
        let slot = LatestFrameSlot()
        XCTAssertTrue(slot.offer(frame(1)))
        XCTAssertFalse(slot.offer(frame(2)))
        XCTAssertFalse(slot.offer(frame(3)))
        XCTAssertEqual(slot.droppedCount, 2)
        let taken = slot.take()
        XCTAssertEqual(taken?.width, 3)
        XCTAssertNil(slot.take())
        XCTAssertTrue(slot.offer(frame(4)))
        XCTAssertEqual(slot.take()?.width, 4)
    }

    func testCoalescedSnapshotsKeepOneShotLoadFlags() {
        var delivery = SnapshotDelivery()
        var loaded = EngineSnapshot(time: 0, duration: 0, fps: 29.97)
        loaded.fileLoaded = true
        loaded.demuxerStartTime = 10.5
        var tick = EngineSnapshot(time: 1.25, duration: 1800, fps: 0)
        tick.audioPlayable = true
        XCTAssertTrue(delivery.offer(loaded))
        XCTAssertFalse(delivery.offer(tick))
        XCTAssertEqual(delivery.dropped, 1)
        let merged = delivery.take()
        XCTAssertEqual(merged?.fileLoaded, true)
        XCTAssertEqual(merged?.audioPlayable, true)
        XCTAssertEqual(merged?.time, 1.25)
        XCTAssertEqual(merged?.duration, 1800)
        XCTAssertEqual(merged?.fps, 29.97)
        XCTAssertEqual(merged?.demuxerStartTime, 10.5)
        XCTAssertNil(delivery.take())
    }

    private func frame(_ width: Int) -> FrameBuffer {
        FrameBuffer(pixels: Data([UInt8(width)]), width: width, height: 1, stride: 4)
    }
}
