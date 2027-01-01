import XCTest
@testable import PlayerBridge

/// ⌘X is the only timeline Cut key. Delete (51) and Forward Delete (117) are not.
final class CutShortcutTests: XCTestCase {
    func testCommandXCutsTimelineOutsideEditableText() {
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: CutShortcut.commandXKeyCode,
                characters: "x",
                command: true,
                focus: .player,
                canCut: true
            ),
            .timelineCut
        )
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: CutShortcut.commandXKeyCode,
                characters: "X",
                command: true,
                focus: .player,
                canCut: true
            ),
            .timelineCut
        )
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: CutShortcut.commandXKeyCode,
                characters: nil,
                command: true,
                focus: .player,
                canCut: true
            ),
            .timelineCut
        )
        XCTAssertTrue(CutShortcut.menuEnabled(canCut: true, focus: .player))
    }

    func testCommandXCutsTextWhenEditableTextIsFocused() {
        for canCut in [true, false] {
            XCTAssertEqual(
                CutShortcut.route(
                    keyCode: CutShortcut.commandXKeyCode,
                    characters: "x",
                    command: true,
                    focus: .editableText,
                    canCut: canCut
                ),
                .textCut
            )
        }
        XCTAssertTrue(CutShortcut.menuEnabled(canCut: true, focus: .editableText))
        XCTAssertTrue(CutShortcut.menuEnabled(canCut: false, focus: .editableText))
    }

    func testCommandXInOtherWindowsNeverCutsTheTimeline() {
        for canCut in [true, false] {
            let route = CutShortcut.route(
                keyCode: CutShortcut.commandXKeyCode,
                characters: "x",
                command: true,
                focus: .otherWindow,
                canCut: canCut
            )
            XCTAssertEqual(route, .textCut)
            XCTAssertNotEqual(route, .timelineCut)
        }
        XCTAssertTrue(CutShortcut.menuEnabled(canCut: false, focus: .otherWindow))
        XCTAssertTrue(CutShortcut.menuEnabled(canCut: true, focus: .otherWindow))
    }

    func testTimelineCutDisabledWhenCanCutIsFalseWhileTextCutStaysAvailable() {
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: CutShortcut.commandXKeyCode,
                characters: "x",
                command: true,
                focus: .player,
                canCut: false
            ),
            .none
        )
        XCTAssertFalse(CutShortcut.menuEnabled(canCut: false, focus: .player))
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: CutShortcut.commandXKeyCode,
                characters: "x",
                command: true,
                focus: .editableText,
                canCut: false
            ),
            .textCut
        )
        XCTAssertTrue(CutShortcut.menuEnabled(canCut: false, focus: .editableText))
    }

    func testDeleteAndForwardDeleteNeverMapToTimelineCut() {
        XCTAssertEqual(CutShortcut.deleteKeyCode, 51)
        XCTAssertEqual(CutShortcut.forwardDeleteKeyCode, 117)
        let keyCodes = [CutShortcut.deleteKeyCode, CutShortcut.forwardDeleteKeyCode]
        let foci: [CutShortcut.Focus] = [.player, .editableText, .otherWindow]
        for keyCode in keyCodes {
            for focus in foci {
                for command in [false, true] {
                    for canCut in [false, true] {
                        let route = CutShortcut.route(
                            keyCode: keyCode,
                            characters: nil,
                            command: command,
                            focus: focus,
                            canCut: canCut
                        )
                        XCTAssertNotEqual(route, .timelineCut)
                        XCTAssertEqual(route, .none)
                    }
                }
            }
        }
    }

    func testDeleteInEditableTextPassesThroughAndPlayerDeleteIsIgnored() {
        XCTAssertEqual(
            CutShortcut.disposition(
                keyCode: CutShortcut.deleteKeyCode,
                characters: nil,
                command: false,
                focus: .editableText,
                canCut: true,
                playerWindowIsKey: true,
                repeated: false
            ),
            .pass
        )
        XCTAssertEqual(
            CutShortcut.disposition(
                keyCode: CutShortcut.forwardDeleteKeyCode,
                characters: nil,
                command: false,
                focus: .editableText,
                canCut: false,
                playerWindowIsKey: true,
                repeated: false
            ),
            .pass
        )
        XCTAssertEqual(
            CutShortcut.disposition(
                keyCode: CutShortcut.deleteKeyCode,
                characters: nil,
                command: false,
                focus: .player,
                canCut: true,
                playerWindowIsKey: true,
                repeated: false
            ),
            .ignore
        )
        XCTAssertEqual(
            CutShortcut.disposition(
                keyCode: CutShortcut.forwardDeleteKeyCode,
                characters: nil,
                command: false,
                focus: .otherWindow,
                canCut: true,
                playerWindowIsKey: false,
                repeated: false
            ),
            .pass
        )
    }

    func testPlainXAndOtherCommandKeysDoNotCutTheTimeline() {
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: CutShortcut.commandXKeyCode,
                characters: "x",
                command: false,
                focus: .player,
                canCut: true
            ),
            .none
        )
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: 0,
                characters: "i",
                command: true,
                focus: .player,
                canCut: true
            ),
            .none
        )
        XCTAssertEqual(
            CutShortcut.route(
                keyCode: 8,
                characters: "c",
                command: true,
                focus: .player,
                canCut: true
            ),
            .none
        )
    }
}
