import XCTest
@testable import PlayerBridge

final class EditControlsStateTests: XCTestCase {
    func testCanMarkRequiresReadyAndPositiveDuration() {
        XCTAssertFalse(EditControlsState.canMark(isReady: false, duration: 10))
        XCTAssertFalse(EditControlsState.canMark(isReady: true, duration: 0))
        XCTAssertTrue(EditControlsState.canMark(isReady: true, duration: 12.5))
    }

    func testCanCutRequiresReadyFileAndOrderedMarks() {
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 0, inMark: nil, outMark: nil))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: nil, outMark: nil))
        XCTAssertTrue(EditControlsState.canCut(isReady: true, duration: 10, inMark: 1, outMark: nil))
        XCTAssertTrue(EditControlsState.canCut(isReady: true, duration: 10, inMark: nil, outMark: 4))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: 2, outMark: 2))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: 5, outMark: 2))
        XCTAssertTrue(EditControlsState.canCut(isReady: true, duration: 10, inMark: 1, outMark: 4))
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 10, inMark: 1, outMark: 4))
    }

    func testTooltips() {
        XCTAssertEqual(EditControlsState.markInHelp(canMark: true), "Mark In (I)")
        XCTAssertEqual(EditControlsState.markInHelp(canMark: false), "No file open")
        XCTAssertEqual(EditControlsState.markOutHelp(canMark: true), "Mark Out (O)")
        XCTAssertEqual(EditControlsState.markOutHelp(canMark: false), "No file open")
        XCTAssertEqual(EditControlsState.cutHelp(canMark: true, canCut: true), "Cut (⌘X)")
        XCTAssertEqual(EditControlsState.cutHelp(canMark: false, canCut: false), "No file open")
        XCTAssertEqual(EditControlsState.cutHelp(canMark: true, canCut: false), "Set In or Out to cut")
    }

    func testCanCutRejectsAnEmptySingleMark() {
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: 10, outMark: nil))
        XCTAssertFalse(EditControlsState.canCut(isReady: true, duration: 10, inMark: nil, outMark: 0))
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 10, inMark: 1, outMark: nil))
        XCTAssertFalse(EditControlsState.canCut(isReady: false, duration: 10, inMark: nil, outMark: 4))
        XCTAssertFalse(EditControlsState.canCut(
            isReady: true,
            duration: 10,
            inMark: 1,
            outMark: nil,
            cutRangeAvailable: false
        ))
        XCTAssertFalse(EditControlsState.canCut(
            isReady: true,
            duration: 10,
            inMark: nil,
            outMark: 4,
            cutRangeAvailable: false
        ))
    }

    func testCutIsDisabledWhenTheInwardRangeIsEmpty() {
        XCTAssertFalse(EditControlsState.canCut(
            isReady: true,
            duration: 10,
            inMark: 3,
            outMark: 6,
            cutRangeAvailable: false
        ))
        XCTAssertEqual(
            EditControlsState.cutHelp(canMark: true, canCut: false, preserveGOPsBlocksCut: true),
            "Selection is inside one GOP; turn off Preserve GOPs to cut it."
        )
        XCTAssertEqual(
            EditControlsState.cutHelp(canMark: true, canCut: true, preserveGOPsBlocksCut: true),
            "Cut (⌘X)"
        )
    }
}
