import Foundation
import MediaCore

public enum PreparedExport: Equatable, Sendable {
    case ready(ExportPlan)
    case blocked(ExportError)
}

public enum ExportPrep {
    /// A cut that leaves more than one span is more than one ffmpeg step.
    public static func needsScratch(segmentCount: Int) -> Bool {
        segmentCount > 1
    }

    /// Empty when one step is enough. The directory is created when the runner writes.
    public static func makeScratch(segmentCount: Int) -> String {
        guard needsScratch(segmentCount: segmentCount) else { return "" }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("mse-\(UUID().uuidString)", isDirectory: true)
            .path
    }

    public static func removeScratch(_ path: String) {
        guard !path.isEmpty else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    public static func prepare(
        timeline: ProjectTimeline,
        preset: ExportPreset,
        outputPath: String,
        streams: [MediaStream],
        scratchDirectory: String,
        preserveGOPs: Bool = false,
        trimAsset: MediaAsset? = nil,
        fps: Double = 29.97
    ) -> PreparedExport {
        do {
            let plan = try CommandBuilder.plan(
                timeline: timeline,
                preset: preset,
                outputPath: outputPath,
                streams: streams,
                scratchDirectory: scratchDirectory,
                preserveGOPs: preserveGOPs,
                trimAsset: trimAsset,
                fps: fps
            )
            return .ready(plan)
        } catch let error as ExportError {
            return .blocked(error)
        } catch {
            return .blocked(.invalidOutput)
        }
    }

    public static func message(for error: ExportError) -> String {
        switch error {
        case .overwritesSource:
            return "That would overwrite the source."
        case .emptyTimeline:
            return "Nothing to export."
        case .invalidRange:
            return "A kept span is too short to cut."
        case .invalidOutput:
            return "Choose a destination."
        case .missingScratchDirectory:
            return "This cut needs a scratch folder."
        case .missingStreamInfo:
            return "Demux needs the probed streams."
        }
    }

    public static func runnerMessage(_ error: Error) -> String {
        if error is CancellationError { return "Cancelled." }
        guard let error = error as? RunnerError else { return error.localizedDescription }
        switch error {
        case .failed(_, let status, let message):
            let tail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return tail.isEmpty ? "ffmpeg exited \(status)." : tail
        case .outputTooLarge:
            return "ffmpeg produced too much output."
        }
    }
}

public enum ExportJobState: Equatable, Sendable {
    case waiting
    case running
    case finished
    case failed
    case cancelled
}

public struct ExportJob: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var source: URL
    public var output: URL
    public var state: ExportJobState
    public var fraction: Double
    public var detail: String?

    public init(
        id: UUID = UUID(),
        source: URL,
        output: URL,
        state: ExportJobState = .waiting,
        fraction: Double = 0,
        detail: String? = nil
    ) {
        self.id = id
        self.source = source
        self.output = output
        self.state = state
        self.fraction = fraction
        self.detail = detail
    }
}

/// Copy jobs only. At most two run at once.
public struct ExportQueue: Equatable, Sendable {
    public private(set) var jobs: [ExportJob]
    public private(set) var concurrency: Int

    public init(concurrency: Int = 2) {
        self.jobs = []
        self.concurrency = Self.clamp(concurrency)
    }

    public mutating func setConcurrency(_ value: Int) {
        concurrency = Self.clamp(value)
    }

    public mutating func enqueue(source: URL, output: URL) {
        jobs.append(ExportJob(source: source, output: output))
    }

    /// Waiting jobs that fit in the free slots. Never more than `concurrency`.
    public func runnableIDs() -> [UUID] {
        let running = jobs.reduce(0) { $0 + ($1.state == .running ? 1 : 0) }
        let slots = concurrency - running
        guard slots > 0 else { return [] }
        return jobs.filter { $0.state == .waiting }.prefix(slots).map(\.id)
    }

    public mutating func markRunning(_ id: UUID) {
        update(id) {
            guard $0.state == .waiting else { return }
            $0.state = .running
            $0.fraction = 0
            $0.detail = nil
        }
    }

    public mutating func setFraction(_ id: UUID, _ fraction: Double) {
        update(id) {
            guard $0.state == .running else { return }
            $0.fraction = min(max(fraction, 0), 1)
        }
    }

    public mutating func markFinished(_ id: UUID) {
        update(id) {
            guard $0.state == .running else { return }
            $0.state = .finished
            $0.fraction = 1
            $0.detail = nil
        }
    }

    public mutating func markFailed(_ id: UUID, detail: String) {
        update(id) {
            guard $0.state == .running || $0.state == .waiting else { return }
            $0.state = .failed
            $0.detail = detail
        }
    }

    public mutating func markCancelled(_ id: UUID) {
        update(id) {
            guard $0.state == .waiting || $0.state == .running else { return }
            $0.state = .cancelled
        }
    }

    public func job(_ id: UUID) -> ExportJob? {
        jobs.first { $0.id == id }
    }

    private mutating func update(_ id: UUID, _ body: (inout ExportJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        body(&jobs[index])
    }

    private static func clamp(_ value: Int) -> Int {
        min(2, max(1, value))
    }
}

public enum BatchPaths {
    public static let extensions: Set<String> = [
        "mpg", "mpeg", "vob", "ts", "m2ts", "m2t", "m2p", "dat", "mp4", "mkv", "mov",
    ]

    /// Beside the source, with a `.cut` name, so the source path is never the destination.
    public static func output(for source: URL) -> URL {
        let ext = source.pathExtension.lowercased()
        let kept = ["mpg", "mpeg", "vob", "ts", "m2ts", "m2t", "m2p"].contains(ext) ? ext : "mpg"
        let base = source.deletingPathExtension().lastPathComponent
        return source.deletingLastPathComponent().appendingPathComponent("\(base).cut.\(kept)")
    }

    public static func sources(in directory: URL, names: [String]) -> [URL] {
        names.compactMap { name in
            guard !name.hasPrefix(".") else { return nil }
            let url = directory.appendingPathComponent(name)
            guard extensions.contains(url.pathExtension.lowercased()) else { return nil }
            return url
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
