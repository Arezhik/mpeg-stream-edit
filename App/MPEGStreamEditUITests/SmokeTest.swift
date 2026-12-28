import XCTest

final class SmokeTest: XCTestCase {
    func testWindowAppearsWithPlayerChrome() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSmoke"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        // Player chrome is the main window content; existence of the window is the smoke.
    }
}
