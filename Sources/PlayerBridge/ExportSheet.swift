#if os(macOS)
import AppKit
import MediaCore
import Observation
import ProcessRunner
import SwiftUI
import UniformTypeIdentifiers

enum ExportChoice: String, CaseIterable, Identifiable {
    case trim = "Lossless Trim"
    case join = "Lossless Join"
    case demux = "Demux"
    case videotoolbox = "VideoToolbox"

    var id: String { rawValue }

    func preset(deinterlace: Bool) -> ExportPreset {
        switch self {
        case .trim: .losslessTrim
        case .join: .losslessJoin
        case .demux: .demux
        case .videotoolbox: .videotoolboxTranscode(deinterlace: deinterlace)
        }
    }

    var types: [UTType] {
        let names: [String]
        switch self {
        case .videotoolbox:
            names = ["mp4", "m4v", "mov"]
        case .trim, .join:
            names = ["mpg", "mpeg", "vob", "ts", "m2ts", "mp4", "m4v", "mov"]
        case .demux:
            names = []
        }
        return names.compactMap { UTType(filenameExtension: $0) }
    }

    func filename(for timeline: ProjectTimeline) -> String {
        let source = timeline.segments.first?.sourceURL.lastPathComponent ?? "Export"
        let base = URL(fileURLWithPath: source).deletingPathExtension().lastPathComponent
        switch self {
        case .demux: return base
        case .videotoolbox: return base + ".mp4"
        case .trim, .join: return base + ".mpg"
        }
    }
}

enum ExportPhase: Equatable {
    case idle
    case warning
    case running
    case finished
    case failed
    case cancelled
}

@MainActor
@Observable
final class ExportRun {
    var choice: ExportChoice = .trim
    var deinterlace = false
    var fixTimecodeBreaks = true
    var preserveFramesOnTimecodeBreaks = false
    var fraction = 0.0
    var speed: String?
    var phase: ExportPhase = .idle
    var message: String?

    private var session: ExportSession?
    private var pending: ExportPlan?
    private var pendingDuration: TimeInterval = 0
    private var scratch = ""
    private var didCancel = false

    func resetIfIdle() {
        guard phase != .running, phase != .warning else { return }
        phase = .idle
        message = nil
        fraction = 0
        speed = nil
        didCancel = false
    }

    func chooseDestination(snapshot: EditSnapshot?) {
        guard phase != .running else { return }
        guard let snapshot else {
            message = "Nothing to export."
            phase = .failed
            return
        }
        discardPending()
        let visible = snapshot.timeline.visibleTimeline
        guard visible.duration > 0 else {
            message = "Nothing to export."
            phase = .failed
            return
        }
        message = nil
        let panel = makePanel(visible)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scratch = ExportPrep.makeScratch(segmentCount: visible.segments.count)
        var preparedTimeline = snapshot.timeline
        preparedTimeline.fixTimecodeBreaks = fixTimecodeBreaks
        preparedTimeline.preserveFramesOnTimecodeBreaks = preserveFramesOnTimecodeBreaks
        let exportDuration = Self.exportDuration(snapshot: snapshot, choice: choice)
        switch ExportPrep.prepare(
            timeline: preparedTimeline,
            preset: choice.preset(deinterlace: deinterlace),
            outputPath: url.path,
            streams: snapshot.streams,
            scratchDirectory: scratch,
            preserveGOPs: snapshot.preserveGOPs,
            trimAsset: choice == .trim ? snapshot.trimAsset : nil,
            fps: snapshot.fps
        ) {
        case .blocked(let error):
            ExportPrep.removeScratch(scratch)
            message = ExportPrep.message(for: error)
            phase = .failed
        case .ready(let plan):
            if let warning = plan.warning {
                pending = plan
                pendingDuration = exportDuration
                self.scratch = scratch
                message = warning
                phase = .warning
            } else {
                start(plan: plan, duration: exportDuration, scratch: scratch)
            }
        }
    }

    func confirmWarning() {
        guard phase == .warning, let plan = pending else { return }
        let duration = pendingDuration
        let scratch = self.scratch
        pending = nil
        message = nil
        start(plan: plan, duration: duration, scratch: scratch)
    }

    func discardPending() {
        guard phase == .warning else { return }
        ExportPrep.removeScratch(scratch)
        scratch = ""
        pending = nil
        phase = .idle
        message = nil
    }

    func cancel() {
        guard phase == .running else { return }
        didCancel = true
        session?.cancel()
    }

    func stop() {
        switch phase {
        case .running:
            cancel()
        case .warning:
            discardPending()
        default:
            break
        }
    }

    private func start(plan: ExportPlan, duration: TimeInterval, scratch: String) {
        guard let tools = ToolLocator.locate() else {
            ExportPrep.removeScratch(scratch)
            message = "ffmpeg was not found. Install it with Homebrew, or bundle it in the app."
            phase = .failed
            return
        }
        didCancel = false
        self.scratch = scratch
        fraction = 0
        speed = nil
        phase = .running
        let session = FFmpegRunner(executable: tools.ffmpeg).start(plan: plan, totalDuration: duration)
        self.session = session
        let follow = Task { @MainActor in
            for await event in session.progress {
                self.fraction = event.fraction
                self.speed = event.speed
            }
        }
        Task { @MainActor in
            do {
                try await session.value()
                follow.cancel()
                self.finish(scratch: scratch, ok: true)
            } catch {
                follow.cancel()
                self.finish(scratch: scratch, ok: false, error: error)
            }
        }
    }

    private func finish(scratch: String, ok: Bool, error: Error? = nil) {
        ExportPrep.removeScratch(scratch)
        if self.scratch == scratch { self.scratch = "" }
        session = nil
        if ok {
            fraction = 1
            phase = .finished
            message = "Finished."
            return
        }
        if didCancel {
            phase = .cancelled
            message = "Cancelled."
            return
        }
        phase = .failed
        message = error.map { ExportPrep.runnerMessage($0) } ?? "Export failed."
    }

    /// Visible timeline. Lossless Trim then applies the Preserve GOPs column and clips any outward expansion to the active trim.
    static func exportDuration(snapshot: EditSnapshot, choice: ExportChoice) -> TimeInterval {
        projected(snapshot: snapshot, choice: choice).duration
    }

    /// Same projection as `CommandBuilder.plan`: visible window, then Lossless Trim bounds, then clip to `trimStack.last`.
    private static func projected(snapshot: EditSnapshot, choice: ExportChoice) -> ProjectTimeline {
        let timeline = snapshot.timeline
        let base = timeline.trimStack.isEmpty ? timeline : timeline.visibleTimeline
        let adjusted: ProjectTimeline
        if choice == .trim, let asset = snapshot.trimAsset {
            adjusted = base.applyingTrimBounds(
                asset: asset,
                fps: snapshot.fps,
                preserveGOPs: snapshot.preserveGOPs
            )
        } else {
            adjusted = base
        }
        guard let window = timeline.trimStack.last, !timeline.trimStack.isEmpty else { return adjusted }
        return clipping(adjusted, to: window)
    }

    /// Drops overlaps of `0.0005` s or less, matching the edit sliver used by the export plan.
    private static func clipping(_ timeline: ProjectTimeline, to window: TimeRange) -> ProjectTimeline {
        var copy = timeline
        copy.segments = timeline.segments.compactMap { segment in
            let start = max(segment.inPoint, window.start)
            let end = min(segment.outPoint, window.end)
            guard end - start > 0.000_5 else { return nil }
            return EditSegment(
                id: segment.id,
                sourceURL: segment.sourceURL,
                inPoint: start,
                outPoint: end
            )
        }
        return copy
    }

    private func makePanel(_ timeline: ProjectTimeline) -> NSSavePanel {
        if choice == .demux {
            let open = NSOpenPanel()
            open.canChooseDirectories = true
            open.canChooseFiles = false
            open.canCreateDirectories = true
            open.prompt = "Export"
            open.message = "Choose a folder for the elementary streams."
            return open
        }
        let save = NSSavePanel()
        save.canCreateDirectories = true
        save.allowedContentTypes = choice.types
        save.nameFieldStringValue = choice.filename(for: timeline)
        save.prompt = "Export"
        return save
    }
}

struct ExportSheet: View {
    var model: PlayerModel
    @Bindable var run: ExportRun
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Export", selection: $run.choice) {
                ForEach(ExportChoice.allCases) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .pickerStyle(.radioGroup)
            .disabled(run.phase == .running)
            .onChange(of: run.choice) { _, _ in run.discardPending() }

            if run.choice == .videotoolbox {
                Toggle("Deinterlace", isOn: $run.deinterlace)
                    .disabled(run.phase == .running)
                    .onChange(of: run.deinterlace) { _, _ in run.discardPending() }
            }
            Toggle("Fix Timecode Breaks", isOn: $run.fixTimecodeBreaks)
                .disabled(run.phase == .running)
                .onChange(of: run.fixTimecodeBreaks) { _, _ in run.discardPending() }
            Toggle("Preserve Frames", isOn: $run.preserveFramesOnTimecodeBreaks)
                .disabled(run.phase == .running || !run.fixTimecodeBreaks)
                .onChange(of: run.preserveFramesOnTimecodeBreaks) { _, _ in run.discardPending() }

            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)

            if let message = run.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(run.phase == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if run.phase == .running || run.phase == .finished {
                ProgressView(value: run.fraction)
                Text(statusLine)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                switch run.phase {
                case .warning:
                    Button("Cancel", action: run.discardPending)
                    Button("Export Anyway", action: run.confirmWarning)
                        .keyboardShortcut(.defaultAction)
                case .running:
                    Button("Cancel", action: run.cancel)
                case .finished, .cancelled:
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                case .idle, .failed:
                    Button("Choose Destination…") { run.chooseDestination(snapshot: model.editSnapshot()) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canExportVisibleTimeline)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { run.resetIfIdle() }
        .onDisappear { run.stop() }
    }

    private var canExportVisibleTimeline: Bool {
        guard let snapshot = model.editSnapshot() else { return false }
        return snapshot.timeline.visibleTimeline.duration > 0
    }

    private var summary: String {
        let seconds = model.editSnapshot().map { ExportRun.exportDuration(snapshot: $0, choice: run.choice) } ?? model.duration
        let keep = TimecodeFormat.string(seconds: seconds, fps: model.fps)
        switch run.choice {
        case .trim, .join:
            return "Keep \(keep). Stream copy, audio included."
        case .demux:
            return "Keep \(keep). Elementary streams, no re-encode."
        case .videotoolbox:
            return "Keep \(keep). VideoToolbox re-encodes. Stream copy stays the default."
        }
    }

    private var statusLine: String {
        let percent = Int((run.fraction * 100).rounded())
        if let speed = run.speed, !speed.isEmpty {
            return "\(percent)%   \(speed)"
        }
        return "\(percent)%"
    }
}
#endif
