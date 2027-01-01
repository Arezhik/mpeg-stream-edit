import SwiftUI
import PlayerBridge

@main
struct MPEGStreamEditApp: App {
    @Environment(\.openWindow) private var openWindow
    @State private var model = PlayerModel()
    @State private var batch = BatchController()

    var body: some Scene {
        WindowGroup {
            PlayerScreen(model: model)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoMenuTitle) { model.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!model.canUndo)
                    .accessibilityIdentifier("mpegStreamEdit.menu.undo")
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
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Mark In") { model.setInAtPlayhead() }
                    .disabled(!model.canMark)
                    .accessibilityIdentifier("mpegStreamEdit.menu.markIn")
                Button("Mark Out") { model.setOutAtPlayhead() }
                    .disabled(!model.canMark)
                    .accessibilityIdentifier("mpegStreamEdit.menu.markOut")
                Button("Go to In") { model.goToMark(.markIn) }
                    .keyboardShortcut(.leftArrow, modifiers: [.option])
                    .disabled(model.inMark == nil)
                    .accessibilityIdentifier("mpegStreamEdit.menu.goToIn")
                Button("Go to Out") { model.goToMark(.markOut) }
                    .keyboardShortcut(.rightArrow, modifiers: [.option])
                    .disabled(model.outMark == nil)
                    .accessibilityIdentifier("mpegStreamEdit.menu.goToOut")
                Button("Cut") { model.deleteSelection() }
                    .disabled(!model.canCut)
                    .accessibilityIdentifier("mpegStreamEdit.menu.cut")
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
            }
            .padding(20)
            .frame(width: 360)
        }
    }

    private var showClosedCaptionsBinding: Binding<Bool> {
        Binding(
            get: { model.showClosedCaptions },
            set: { model.showClosedCaptions = $0 }
        )
    }
}
