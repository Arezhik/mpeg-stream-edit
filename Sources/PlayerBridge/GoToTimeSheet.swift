#if os(macOS)
import MediaCore
import SwiftUI

struct GoToTimeSheet: View {
    @Bindable var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Go to Time")
                .font(.headline)
            TextField("HH:MM:SS:FF", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
                .accessibilityIdentifier("mpegStreamEdit.goToTime.field")
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Go") { go() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func go() {
        guard let seconds = TimecodeParser.seconds(text, fps: model.fps) else {
            errorMessage = "Enter HH:MM:SS:FF, HH:MM:SS.mmm, or MM:SS."
            return
        }
        model.jumpToTime(seconds)
        dismiss()
    }
}
#endif
