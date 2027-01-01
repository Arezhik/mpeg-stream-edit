import Foundation
import Testing
@testable import MediaCore

@Suite("MediaCore Swift Testing pilot")
struct MediaCoreSwiftTests {
    @Test func snapBackwardLandsOnOrBeforeMark() {
        let asset = MediaAsset(
            url: URL(fileURLWithPath: "/tmp/test.mpg"),
            formatName: "mpeg",
            duration: 10,
            bitrate: nil,
            streams: [],
            keyframes: [0, 1, 2.5, 4]
        )
        let result = asset.snap(1.2, direction: .backward, fps: 10)
        #expect(result.time == 1)
        #expect(result.landedOnKeyframe)
        #expect(result.direction == .backward)
    }

    @Test func snapForwardLandsOnOrAfterMark() {
        let asset = MediaAsset(
            url: URL(fileURLWithPath: "/tmp/test.mpg"),
            formatName: "mpeg",
            duration: 10,
            bitrate: nil,
            streams: [],
            keyframes: [0, 1, 2.5, 4]
        )
        let result = asset.snap(1.2, direction: .forward, fps: 10)
        #expect(result.time == 2.5)
        #expect(result.landedOnKeyframe)
    }

    @Test func snapWithNoEarlierKeyframeDoesNotMove() {
        let asset = MediaAsset(
            url: URL(fileURLWithPath: "/tmp/test.mpg"),
            formatName: "mpeg",
            duration: 10,
            bitrate: nil,
            streams: [],
            keyframes: [1, 2]
        )
        let result = asset.snap(0.25, direction: .backward, fps: 30)
        #expect(result.time == 0.25)
        #expect(!result.landedOnKeyframe)
    }
}
