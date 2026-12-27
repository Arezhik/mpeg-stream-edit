import XCTest
@testable import MediaCore

final class MediaAssetKeyframeTests: XCTestCase {
    func testReplacingKeyframesKeepsInterlaced() {
        let asset = MediaAsset(
            url: URL(fileURLWithPath: "/tmp/clip.ts"),
            formatName: "mpegts",
            duration: 12,
            bitrate: 4_000_000,
            streams: [],
            keyframes: [0, 0.5, 1],
            isInterlaced: true
        )
        let replaced = asset.replacingKeyframes([1, 0.2, 0.2, 0.7])
        XCTAssertTrue(replaced.isInterlaced)
        XCTAssertEqual(replaced.keyframes, [0.2, 0.7, 1])
        XCTAssertEqual(replaced.url, asset.url)
        XCTAssertEqual(replaced.formatName, asset.formatName)
        XCTAssertEqual(replaced.duration, asset.duration)
        XCTAssertEqual(replaced.bitrate, asset.bitrate)
        XCTAssertEqual(replaced.streams, asset.streams)
    }

    func testReplacingKeyframesKeepsProgressive() {
        let asset = MediaAsset(
            url: URL(fileURLWithPath: "/tmp/clip.mpg"),
            formatName: "mpeg",
            duration: 8,
            bitrate: nil,
            streams: [],
            keyframes: [0, 1]
        )
        let replaced = asset.replacingKeyframes([0.4])
        XCTAssertFalse(replaced.isInterlaced)
        XCTAssertEqual(replaced.keyframes, [0.4])
    }
}
