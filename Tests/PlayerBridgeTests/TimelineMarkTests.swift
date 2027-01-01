import XCTest
@testable import PlayerBridge

final class TimelineMarkTests: XCTestCase {
    func testInOutMarksUseThinVerticalLines() {
        XCTAssertEqual(TimelineMarkStyle.lineWidth, 2)
        XCTAssertEqual(TimelineMarkStyle.verticalInset, 5)
    }
}
