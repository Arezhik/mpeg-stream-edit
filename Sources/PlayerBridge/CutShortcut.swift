import Foundation
import Observation

/// Routes Cut keys. Timeline Cut is ⌘X only, and only on the player when no
/// editable text is focused. Delete (key code 51) and Forward Delete (117) do not cut.
public enum CutShortcut: Sendable {
    /// macOS virtual key code for Delete (⌫).
    public static let deleteKeyCode: UInt16 = 51
    /// macOS virtual key code for Forward Delete.
    public static let forwardDeleteKeyCode: UInt16 = 117
    /// macOS virtual key code for ANSI X.
    public static let commandXKeyCode: UInt16 = 7

    public enum Focus: Equatable, Sendable {
        /// Player window, and the first responder is not editable text.
        case player
        /// An editable text field is first responder. ⌘X must cut text.
        case editableText
        /// Batch, Settings, or any window that is not the player.
        case otherWindow
    }

    public enum Route: Equatable, Sendable {
        /// `PlayerModel.deleteSelection()`.
        case timelineCut
        /// Standard text `cut:`. Never removes a timeline span.
        case textCut
        /// This key does not cut.
        case none
    }

    /// ⌘X outside editable text cuts the timeline when `canCut` is true.
    /// ⌘X in editable text, and ⌘X in any non-player window, cuts text.
    /// Delete and Forward Delete never take either cut route.
    public static func route(
        keyCode: UInt16,
        characters: String?,
        command: Bool,
        focus: Focus,
        canCut: Bool
    ) -> Route {
        guard command, isCommandX(keyCode: keyCode, characters: characters) else {
            return .none
        }
        switch focus {
        case .editableText, .otherWindow:
            return .textCut
        case .player:
            return canCut ? .timelineCut : .none
        }
    }

    /// What the key monitor does. `ignore` swallows the key. `pass` leaves it alone.
    public enum Disposition: Equatable, Sendable {
        case timelineCut
        case textCut
        case ignore
        case pass
    }

    /// Delete and Forward Delete are ignored on the player timeline and passed
    /// through when an editable text field, or any other window, has the key.
    public static func disposition(
        keyCode: UInt16,
        characters: String?,
        command: Bool,
        focus: Focus,
        canCut: Bool,
        playerWindowIsKey: Bool,
        repeated: Bool
    ) -> Disposition {
        switch route(
            keyCode: keyCode,
            characters: characters,
            command: command,
            focus: focus,
            canCut: canCut
        ) {
        case .timelineCut:
            guard playerWindowIsKey else { return .pass }
            return repeated ? .ignore : .timelineCut
        case .textCut:
            return repeated ? .ignore : .textCut
        case .none:
            if command { return .pass }
            if playerWindowIsKey, focus != .editableText,
               (keyCode == deleteKeyCode || keyCode == forwardDeleteKeyCode) {
                return .ignore
            }
            return .pass
        }
    }

    /// Timeline Cut is disabled when `canCut` is false.
    /// Editable text and other windows stay enabled so ⌘X can still cut text.
    public static func menuEnabled(canCut: Bool, focus: Focus) -> Bool {
        switch focus {
        case .player:
            return canCut
        case .editableText, .otherWindow:
            return true
        }
    }

    private static func isCommandX(keyCode: UInt16, characters: String?) -> Bool {
        if let raw = characters?.lowercased(), !raw.isEmpty {
            return raw == "x"
        }
        return keyCode == commandXKeyCode
    }
}

/// Latest cut focus for the Edit menu's enabled state. The key monitor writes it.
@MainActor
@Observable
public final class CutCommandFocus {
    public var focus: CutShortcut.Focus

    public init(focus: CutShortcut.Focus = .player) {
        self.focus = focus
    }

    public func apply(_ focus: CutShortcut.Focus) {
        guard self.focus != focus else { return }
        self.focus = focus
    }
}

#if os(macOS)
import AppKit

/// Player window registered by the video view, so the Edit menu can see which window is key.
@MainActor
public enum PlayerCutWindow {
    public static weak var window: NSWindow?

    public static var isKey: Bool {
        guard let window else { return false }
        return window === NSApp.keyWindow
    }
}

/// macOS side of `CutShortcut.route`: who is focused, and how to send a text cut.
@MainActor
public enum CutCommandPerformer {
    public static func currentFocus(playerWindowIsKey: Bool) -> CutShortcut.Focus {
        if editableTextIsFirstResponder() {
            return .editableText
        }
        return playerWindowIsKey ? .player : .otherWindow
    }

    public static func performTextCut() {
        _ = NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
    }

    private static func editableTextIsFirstResponder() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if let text = responder as? NSText {
            return text.isEditable
        }
        if let field = responder as? NSTextField {
            return field.isEditable
        }
        return false
    }
}
#endif
