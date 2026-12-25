import SwiftUI
import PlayerBridge

@main
struct MPEGStreamEditApp: App {
    @State private var model = PlayerModel()

    var body: some Scene {
        WindowGroup {
            PlayerScreen(model: model)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.openPanel() }
                    .keyboardShortcut("o")
            }
        }
    }
}
