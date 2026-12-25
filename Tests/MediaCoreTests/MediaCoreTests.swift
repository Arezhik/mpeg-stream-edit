import XCTest
@testable import MediaCore

final class MediaCoreTests: XCTestCase {
    func testNearestKeyframe() {
        let keyframes: [TimeInterval] = [0.0, 1.0, 2.5, 4.0]
        let asset = MediaAsset(
            url: URL(fileURLWithPath: "/tmp/test.mp4"),
            formatName: "mp4",
            duration: 10,
            bitrate: nil,
            streams: [],
            keyframes: keyframes
        )
        XCTAssertEqual(asset.nearestKeyframe(to: 1.2), 1.0)
        XCTAssertEqual(asset.nearestKeyframe(to: 3.0), 2.5)
    }
    
    func testLosslessTrimCommand() {
        let seg = EditSegment(sourceURL: URL(fileURLWithPath: "/in.mp4"), inPoint: 1.5, outPoint: 5.0)
        let timeline = ProjectTimeline(segments: [seg])
        let args = CommandBuilder.build(timeline: timeline, preset: .losslessTrim, outputPath: "/out.mp4")
        XCTAssertTrue(args.contains("-ss"))
        XCTAssertTrue(args.contains("1.5"))
        XCTAssertTrue(args.contains("-c"))
        XCTAssertTrue(args.contains("copy"))
    }
}
