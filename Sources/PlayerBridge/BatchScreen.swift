#if os(macOS)
import AppKit
import MediaCore
import Observation
import ProcessRunner
import SwiftUI

@MainActor
@Observable
public final class BatchController {
    public private(set) var queue = ExportQueue(concurrency: 2)
    public private(set) var notice: String?

    private var sessions: [UUID: ExportSession] = [:]
    private var cancelled: Set<UUID> = []

    public init() {}

    public var concurrency: Int { queue.concurrency }

    public func setConcurrency(_ value: Int) {
        queue.setConcurrency(value)
        kick()
    }

    public func receive(_ url: URL) {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else {
            notice = "File not found."
            return
        }
        if directory.boolValue {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            let files = BatchPaths.sources(in: url, names: names)
            guard !files.isEmpty else {
                notice = "No MPEG-2, VOB, or TS files in that folder."
                return
            }
            add(files)
        } else if BatchPaths.extensions.contains(url.pathExtension.lowercased()) {
            add([url])
        } else {
            notice = "That file is not an MPEG-2, VOB, or TS file."
        }
    }

    public func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        panel.message = "Choose a folder of recordings."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        receive(url)
    }

    public func cancel(_ id: UUID) {
        cancelled.insert(id)
        if let session = sessions[id] {
            session.cancel()
        } else {
            queue.markCancelled(id)
        }
    }

    public func cancelAll() {
        for id in queue.jobs.map(\.id) {
            cancel(id)
        }
    }

    private func add(_ urls: [URL]) {
        notice = nil
        if ToolLocator.locate() == nil {
            notice = "ffmpeg was not found. Install it with Homebrew, or bundle it in the app."
        }
        for url in urls {
            queue.enqueue(source: url, output: BatchPaths.output(for: url))
        }
        kick()
    }

    private func kick() {
        for id in queue.runnableIDs() {
            queue.markRunning(id)
            Task { await self.run(id) }
        }
    }

    private func run(_ id: UUID) async {
        guard let job = queue.job(id) else { return }
        if cancelled.contains(id) {
            queue.markCancelled(id)
            cancelled.remove(id)
            kick()
            return
        }
        guard let tools = ToolLocator.locate() else {
            queue.markFailed(id, detail: "ffmpeg was not found. Install it with Homebrew, or bundle it in the app.")
            kick()
            return
        }
        let source = job.source
        let output = job.output
        let ffprobe = tools.ffprobe
        let ffmpeg = tools.ffmpeg
        let asset: MediaAsset
        do {
            asset = try await Task.detached {
                try await FFprobeService(executable: ffprobe).probe(path: source.path)
            }.value
        } catch {
            if cancelled.contains(id) {
                queue.markCancelled(id)
            } else {
                queue.markFailed(id, detail: "Could not read the file.")
            }
            cancelled.remove(id)
            kick()
            return
        }
        if cancelled.contains(id) {
            queue.markCancelled(id)
            cancelled.remove(id)
            kick()
            return
        }
        guard let duration = asset.duration, duration > 0 else {
            queue.markFailed(id, detail: "The file has no duration.")
            kick()
            return
        }
        let timeline = ProjectTimeline.whole(url: source, duration: duration)
        if cancelled.contains(id) {
            queue.markCancelled(id)
            cancelled.remove(id)
            kick()
            return
        }
        switch ExportPrep.prepare(
            timeline: timeline,
            preset: .losslessTrim,
            outputPath: output.path,
            streams: asset.streams,
            scratchDirectory: ""
        ) {
        case .blocked(let error):
            queue.markFailed(id, detail: ExportPrep.message(for: error))
            kick()
        case .ready(let plan):
            let session = FFmpegRunner(executable: ffmpeg).start(plan: plan, totalDuration: timeline.duration)
            sessions[id] = session
            let follow = Task { @MainActor in
                for await event in session.progress {
                    self.queue.setFraction(id, event.fraction)
                }
            }
            do {
                try await session.value()
                follow.cancel()
                sessions[id] = nil
                queue.markFinished(id)
            } catch {
                follow.cancel()
                sessions[id] = nil
                if cancelled.contains(id) {
                    queue.markCancelled(id)
                } else {
                    queue.markFailed(id, detail: ExportPrep.runnerMessage(error))
                }
            }
            cancelled.remove(id)
            kick()
        }
    }
}

public struct BatchScreen: View {
    @Bindable var controller: BatchController
    @State private var targeted = false

    public init(controller: BatchController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let notice = controller.notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            if controller.queue.jobs.isEmpty {
                dropWell
            } else {
                list
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onDrop(of: [.fileURL], isTargeted: $targeted, perform: drop)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Picker("At once", selection: Binding(
                get: { controller.concurrency },
                set: { controller.setConcurrency($0) }
            )) {
                Text("1").tag(1)
                Text("2").tag(2)
            }
            .pickerStyle(.segmented)
            .frame(width: 120)
            .help("Copy jobs at once")
            Spacer()
            Button("Choose Folder…", action: controller.chooseFolder)
            if controller.queue.jobs.contains(where: { $0.state == .waiting || $0.state == .running }) {
                Button("Cancel All", action: controller.cancelAll)
            }
        }
        .padding(16)
    }

    private var dropWell: some View {
        VStack(spacing: 8) {
            Spacer()
            Text(targeted ? "Drop to add" : "Drop a folder of MPEG-2, VOB, or TS files")
                .foregroundStyle(.secondary)
            Text("Each file is saved beside itself as a .cut copy. One or two at a time.")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(controller.queue.jobs) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(job.source.lastPathComponent)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(BatchScreen.label(job))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if job.state == .waiting || job.state == .running {
                                Button("Cancel") { controller.cancel(job.id) }
                                    .buttonStyle(.borderless)
                            }
                        }
                        ProgressView(value: job.fraction)
                        Text(job.output.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        if job.state == .failed, let detail = job.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(3)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private static func label(_ job: ExportJob) -> String {
        switch job.state {
        case .waiting: return "Waiting"
        case .running: return "\(Int((job.fraction * 100).rounded()))%"
        case .finished: return "Finished"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let target = BatchDrop()
        target.bind(controller)
        for provider in providers {
            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                guard let url else { return }
                target.open(url)
            }
        }
        return true
    }
}

private final class BatchDrop: @unchecked Sendable {
    nonisolated(unsafe) weak var controller: BatchController?

    func bind(_ controller: BatchController) {
        self.controller = controller
    }

    func open(_ url: URL) {
        Task { @MainActor in
            self.controller?.receive(url)
        }
    }
}
#endif
