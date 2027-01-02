#if os(macOS)
import MediaCore
import SwiftUI

struct FixTimecodeBreaksSheet: View {
    @Bindable var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var preserveFrames = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fix Timecode Breaks")
                .font(.headline)
            if let note = model.timecodeRepairNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.scannedBreaks.isEmpty {
                Text("No timecode breaks found.")
                    .font(.callout)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.scannedBreaks) { item in
                            Button {
                                model.seekToBreak(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(item.stream.label)  \(TimecodeFormat.string(seconds: model.timelineTime(for: item), fps: model.fps))")
                                        .font(.system(.body, design: .monospaced))
                                    Text(detail(item))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("mpegStreamEdit.timecodeBreak.\(item.stream.rawValue)")
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            Picker("Repair", selection: $preserveFrames) {
                Text("Preserve frames").tag(true)
                Text("Drop").tag(false)
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("mpegStreamEdit.timecodeRepair.mode")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Fix") {
                    Task { await model.repairTimecode(preserveFrames: preserveFrames) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.timecodeRepairBusy || model.scannedBreaks.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task { await model.refreshTimecodeScan() }
    }

    private func detail(_ item: TimecodeBreak) -> String {
        let sign = item.delta >= 0 ? "+" : ""
        return "PTS \(stamp(item.previousPTS)) → \(stamp(item.nextPTS)) (\(sign)\(stamp(item.delta)) s)"
    }

    private func stamp(_ value: TimeInterval) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), arguments: [value])
    }
}
#endif
