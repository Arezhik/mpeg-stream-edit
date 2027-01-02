import AppKit
import SwiftUI
import PlayerBridge

@main
struct MPEGStreamEditApp: App {
    @Environment(\.openWindow) private var openWindow
    @State private var model = PlayerModel()
    @State private var batch = BatchController()
    @State private var cutFocus = CutCommandFocus()

    var body: some Scene {
        WindowGroup {
            PlayerScreen(model: model, cutFocus: cutFocus)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoMenuTitle) { model.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!model.canUndo)
                    .accessibilityIdentifier("mpegStreamEdit.menu.undo")
                Button(model.redoMenuTitle) { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
                    .accessibilityIdentifier("mpegStreamEdit.menu.redo")
            }
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.openPanel() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .newItem) {
                Button("Export…") { model.requestExport() }
                    .keyboardShortcut("e")
                    .disabled(model.phase != .ready || model.duration <= 0)
                Button("Batch Queue") { openWindow(id: "batch") }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .pasteboard) {
                Button("Cut", action: performCut)
                    .keyboardShortcut("x", modifiers: [.command])
                    .disabled(!CutShortcut.menuEnabled(canCut: model.canCut, focus: cutFocus.focus))
                    .help(model.cutHelp)
                    .accessibilityIdentifier("mpegStreamEdit.menu.cut")
                Button("Trim") { model.trimSelection() }
                    .keyboardShortcut("t", modifiers: [.command])
                    .disabled(!EditControlsState.trimMenuEnabled(canTrim: model.canTrim, focus: cutFocus.focus))
                    .accessibilityIdentifier("mpegStreamEdit.menu.trim")
                Button("Copy", action: performCopy)
                    .keyboardShortcut("c", modifiers: [.command])
                Button("Paste", action: performPaste)
                    .keyboardShortcut("v", modifiers: [.command])
                Button("Select All", action: performSelectAll)
                    .keyboardShortcut("a", modifiers: [.command])
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Mark In") { model.setInAtPlayhead() }
                    .disabled(!model.canMark)
                    .accessibilityIdentifier("mpegStreamEdit.menu.markIn")
                Button("Mark Out") { model.setOutAtPlayhead() }
                    .disabled(!model.canMark)
                    .accessibilityIdentifier("mpegStreamEdit.menu.markOut")
                Button("Go to In") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.goToMark(.markIn)
                }
                    .keyboardShortcut("i", modifiers: [.shift])
                    .disabled(model.inMark == nil)
                    .accessibilityIdentifier("mpegStreamEdit.menu.goToIn")
                Button("Go to Out") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.goToMark(.markOut)
                }
                    .keyboardShortcut("o", modifiers: [.shift])
                    .disabled(model.outMark == nil)
                    .accessibilityIdentifier("mpegStreamEdit.menu.goToOut")
                Button("Back 60 Seconds") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.jumpTimeline(offset: -60)
                }
                    .keyboardShortcut(.home)
                    .disabled(model.phase != .ready || !NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus))
                    .accessibilityIdentifier("mpegStreamEdit.menu.back60")
                Button("Forward 60 Seconds") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.jumpTimeline(offset: 60)
                }
                    .keyboardShortcut(.end)
                    .disabled(model.phase != .ready || !NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus))
                    .accessibilityIdentifier("mpegStreamEdit.menu.forward60")
                Button("Back 10 Seconds") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.jumpTimeline(offset: -10)
                }
                    .keyboardShortcut(.pageUp)
                    .disabled(model.phase != .ready || !NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus))
                    .accessibilityIdentifier("mpegStreamEdit.menu.back10")
                Button("Forward 10 Seconds") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.jumpTimeline(offset: 10)
                }
                    .keyboardShortcut(.pageDown)
                    .disabled(model.phase != .ready || !NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus))
                    .accessibilityIdentifier("mpegStreamEdit.menu.forward10")
                Button("Go to Time…") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.showGoToTimeSheet = true
                }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(model.phase != .ready || !NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus))
                    .accessibilityIdentifier("mpegStreamEdit.menu.goToTime")
                Button("Go to Keyframe") {
                    guard NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus) else { return }
                    model.goToPreviousKeyframe()
                }
                    .keyboardShortcut("g", modifiers: [.command, .option])
                    .disabled(model.phase != .ready || !NavigationCommandGate.allowsTimelineJump(focus: cutFocus.focus))
                    .accessibilityIdentifier("mpegStreamEdit.menu.goToKeyframe")
                Button("Repeat Selection") { model.toggleRepeatedSelection() }
                    .keyboardShortcut("k", modifiers: [.option])
                    .disabled(model.inMark == nil || model.outMark == nil)
                    .accessibilityIdentifier("mpegStreamEdit.menu.repeatSelection")
                Button("Revert Trimming") { model.revertTrimming() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(!model.canRevertTrimming)
                    .accessibilityIdentifier("mpegStreamEdit.menu.revertTrimming")
                Button("Revert All Changes") { model.revertAllChanges() }
                    .disabled(!model.canRevertAll)
                    .accessibilityIdentifier("mpegStreamEdit.menu.revertAll")
                Button("Fix Timecode Breaks…") { model.beginTimecodeRepair() }
                    .disabled(!model.canFixTimecodeBreaks)
                    .accessibilityIdentifier("mpegStreamEdit.menu.fixTimecodeBreaks")
                Divider()
                Button("Previous GOP") { model.stepGOP(forward: false) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .disabled(model.phase != .ready)
                    .accessibilityIdentifier("mpegStreamEdit.menu.previousGOP")
                Button("Next GOP") { model.stepGOP(forward: true) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .disabled(model.phase != .ready)
                    .accessibilityIdentifier("mpegStreamEdit.menu.nextGOP")
            }
            CommandGroup(after: .toolbar) {
                Toggle(CaptionControl.menuTitle, isOn: showClosedCaptionsBinding)
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .accessibilityIdentifier("mpegStreamEdit.menu.showClosedCaptions")
                Toggle(PreserveGOPsControl.menuTitle, isOn: preserveGOPsBinding)
                    .accessibilityIdentifier("mpegStreamEdit.menu.preserveGOPs")
            }
        }

        Window("Batch", id: "batch") {
            BatchScreen(controller: batch)
                .frame(minWidth: 420, minHeight: 320)
        }
        .defaultSize(width: 560, height: 420)

        Settings {
            Form {
                Toggle(CaptionControl.settingsTitle, isOn: showClosedCaptionsBinding)
                    .accessibilityIdentifier("mpegStreamEdit.settings.showClosedCaptions")
                Toggle(PreserveGOPsControl.settingsTitle, isOn: preserveGOPsBinding)
                    .accessibilityIdentifier("mpegStreamEdit.settings.preserveGOPs")
            }
            .padding(20)
            .frame(width: 360)
        }
    }

    /// One Cut item. ⌘X uses the same route as the player key monitor.
    private func performCut() {
        let focus = CutCommandPerformer.currentFocus(playerWindowIsKey: PlayerCutWindow.isKey)
        switch CutShortcut.route(
            keyCode: CutShortcut.commandXKeyCode,
            characters: "x",
            command: true,
            focus: focus,
            canCut: model.canCut
        ) {
        case .timelineCut:
            model.deleteSelection()
        case .textCut:
            CutCommandPerformer.performTextCut()
        case .none:
            break
        }
    }

    private func performCopy() {
        _ = NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
    }

    private func performPaste() {
        _ = NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
    }

    private func performSelectAll() {
        _ = NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
    }

    private var showClosedCaptionsBinding: Binding<Bool> {
        Binding(
            get: { model.showClosedCaptions },
            set: { model.showClosedCaptions = $0 }
        )
    }

    private var preserveGOPsBinding: Binding<Bool> {
        Binding(
            get: { model.preserveGOPs },
            set: { model.preserveGOPs = $0 }
        )
    }
}
