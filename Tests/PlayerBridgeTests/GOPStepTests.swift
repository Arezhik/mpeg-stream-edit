import XCTest
@testable import PlayerBridge

final class GOPStepTests: XCTestCase {
    private let keys: [TimeInterval] = [0, 0.5, 1, 1.5]

    func testNextAndPreviousAtTheStart() {
        XCTAssertNil(GOPStep.previous(before: 0, keyframes: keys))
        XCTAssertEqual(GOPStep.next(after: 0, keyframes: keys), 0.5)
        XCTAssertNil(GOPStep.previous(before: -1, keyframes: keys))
        XCTAssertEqual(GOPStep.next(after: -1, keyframes: keys), 0)
    }

    func testNextAndPreviousInTheMiddleAndOnABoundary() {
        XCTAssertEqual(GOPStep.previous(before: 0.75, keyframes: keys), 0.5)
        XCTAssertEqual(GOPStep.next(after: 0.75, keyframes: keys), 1)
        XCTAssertEqual(GOPStep.previous(before: 0.5, keyframes: keys), 0)
        XCTAssertEqual(GOPStep.next(after: 0.5, keyframes: keys), 1)
    }

    func testNextAndPreviousAtTheEnd() {
        XCTAssertEqual(GOPStep.previous(before: 1.5, keyframes: keys), 1)
        XCTAssertNil(GOPStep.next(after: 1.5, keyframes: keys))
        XCTAssertNil(GOPStep.next(after: 2, keyframes: keys))
        XCTAssertEqual(GOPStep.previous(before: 2, keyframes: keys), 1.5)
    }

    func testEmptyIndexDoesNotMove() {
        XCTAssertNil(GOPStep.next(after: 1, keyframes: []))
        XCTAssertNil(GOPStep.previous(before: 1, keyframes: []))
    }
}
