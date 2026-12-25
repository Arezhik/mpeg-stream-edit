import Foundation
import MediaCore

public struct JobProgress: Equatable, Sendable {
    public var step: Int
    public var stepCount: Int
    public var outTimeUs: Int64
    public var speed: String?
    public var fraction: Double
}

public enum RunnerError: Error, Equatable, Sendable {
    case failed(step: Int, status: Int32, message: String)
    case outputTooLarge
}

public final class ExportSession: Sendable {
    public let progress: AsyncStream<JobProgress>
    private let task: Task<Void, Error>

    init(progress: AsyncStream<JobProgress>, task: Task<Void, Error>) {
        self.progress = progress
        self.task = task
    }

    public func cancel() {
        task.cancel()
    }

    public func value() async throws {
        try await task.value
    }
}

public struct FFmpegRunner: Sendable {
    public var executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    /// Progress flags in front of an `ExportPlan` step. The plan's own arguments stay a plain array.
    public static let progressPrefix = ["-hide_banner", "-nostdin", "-progress", "pipe:1", "-nostats", "-loglevel", "error"]

    public func start(plan: ExportPlan, totalDuration: TimeInterval) -> ExportSession {
        let box = ProcessBox()
        let executable = self.executable
        let (stream, continuation) = AsyncStream.makeStream(of: JobProgress.self)
        let task = Task {
            do {
                try await Self.execute(
                    plan: plan,
                    executable: executable,
                    totalDuration: totalDuration,
                    box: box,
                    continuation: continuation
                )
                continuation.finish()
            } catch {
                continuation.finish()
                throw error
            }
        }
        continuation.onTermination = { termination in
            if case .cancelled = termination {
                box.cancel()
                task.cancel()
            }
        }
        return ExportSession(progress: stream, task: task)
    }

    public func run(plan: ExportPlan, totalDuration: TimeInterval) async throws {
        try await start(plan: plan, totalDuration: totalDuration).value()
    }

    private static func execute(
        plan: ExportPlan,
        executable: URL,
        totalDuration: TimeInterval,
        box: ProcessBox,
        continuation: AsyncStream<JobProgress>.Continuation
    ) async throws {
        let pump = ProgressPump(stepCount: plan.steps.count, duration: totalDuration, continuation: continuation)
        try await withTaskCancellationHandler {
            for (index, step) in plan.steps.enumerated() {
                try Task.checkCancellation()
                try prepare(step)
                pump.setStep(index)
                let arguments = progressPrefix + step.arguments
                let output = try await box.run(executable: executable, arguments: arguments) { line in
                    pump.feed(line)
                }
                if output.stdoutTruncated {
                    throw RunnerError.outputTooLarge
                }
                if output.status != 0 {
                    throw RunnerError.failed(step: index, status: output.status, message: output.stderr)
                }
            }
        } onCancel: {
            box.cancel()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
    }

    static func prepare(_ step: ExportStep) throws {
        let manager = FileManager.default
        if let concat = step.concatFile {
            let url = URL(fileURLWithPath: concat.path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try concat.contents.write(to: url, atomically: true, encoding: .utf8)
        }
        for output in step.outputs {
            let folder = URL(fileURLWithPath: output).deletingLastPathComponent()
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }
}

private final class ProgressPump: @unchecked Sendable {
    private var step = 0
    private let stepCount: Int
    private let duration: TimeInterval
    private let continuation: AsyncStream<JobProgress>.Continuation
    private let lock = NSLock()
    private var decoder = ProgressDecoder()
    private var gate = ProgressGate()

    init(stepCount: Int, duration: TimeInterval, continuation: AsyncStream<JobProgress>.Continuation) {
        self.stepCount = stepCount
        self.duration = duration
        self.continuation = continuation
    }

    func setStep(_ step: Int) {
        lock.lock()
        self.step = step
        lock.unlock()
    }

    func feed(_ line: String) {
        lock.lock()
        guard let update = decoder.feed(line) else {
            lock.unlock()
            return
        }
        let step = self.step
        let allow = gate.shouldEmit(at: Date().timeIntervalSinceReferenceDate, force: update.ended)
        let progress = JobProgress(
            step: step,
            stepCount: stepCount,
            outTimeUs: update.outTimeUs ?? 0,
            speed: update.speed,
            fraction: ProgressMath.fraction(
                step: step,
                count: stepCount,
                outTimeUs: update.outTimeUs,
                duration: duration,
                ended: update.ended
            )
        )
        lock.unlock()
        if allow {
            continuation.yield(progress)
        }
    }
}
