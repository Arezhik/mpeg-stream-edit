import Foundation
import MediaCore

public struct JobProgress: Sendable {
    public let outTimeUs: Int64
    public let speed: String?
    public let fraction: Double
}

public actor FFmpegRunner {
    private var process: Process?
    
    public func run(arguments: [String], totalDuration: TimeInterval) -> AsyncStream<JobProgress> {
        AsyncStream { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ffmpeg") // replace with bundled path
            proc.arguments = ["-progress", "pipe:1", "-nostats", "-loglevel", "error"] + arguments
            
            let pipe = Pipe()
            proc.standardOutput = pipe
            
            self.process = proc
            
            Task {
                do {
                    try proc.run()
                    for try await line in pipe.fileHandleForReading.bytes.lines {
                        if line.hasPrefix("out_time_us=") {
                            let us = Int64(line.dropFirst(12)) ?? 0
                            let fraction = Double(us) / (totalDuration * 1_000_000.0)
                            continuation.yield(JobProgress(outTimeUs: us, speed: nil, fraction: min(1.0, fraction)))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish()
                }
            }
            
            continuation.onTermination = { _ in
                proc.interrupt()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if proc.isRunning { proc.terminate() }
                }
            }
        }
    }
    
    public func cancel() {
        process?.interrupt()
    }
}
