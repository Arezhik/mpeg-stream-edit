import XCTest
@testable import PlayerBridge

final class EditStripLayoutTests: XCTestCase {
    func testStripInsetsTwelvePointsAndKeepsCaptionsOffTheMarkCluster() {
        XCTAssertEqual(EditStripLayout.horizontalPadding, 12)
        XCTAssertEqual(EditStripLayout.captionsEdge, .trailingOverlay)
        XCTAssertFalse(EditStripLayout.captionsEdge.joinsMarkCluster)
    }
}
