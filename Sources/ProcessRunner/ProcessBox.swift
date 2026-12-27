import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct ProcessOutput: Equatable, Sendable {
    var status: Int32
    var stdout: String
    var stderr: String
    var stdoutTruncated: Bool
}

/// One child process. Pipe drains run off the cooperative pool. Cancel is SIGTERM, then SIGKILL after 2 seconds.
final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var runningPID: Int32?
    private var cancelRequested = false
    private var killItem: DispatchWorkItem?

    func cancel() {
        lock.lock()
        cancelRequested = true
        let process = self.process
        lock.unlock()
        guard let process else { return }
        stop(process)
    }

    func run(
        executable: URL,
        arguments: [String],
        stdoutLimit: Int = 8_000_000,
        onLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let output = try self.runBlocking(
                        executable: executable,
                        arguments: arguments,
                        stdoutLimit: stdoutLimit,
                        onLine: onLine
                    )
                    continuation.resume(returning: output)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runBlocking(
        executable: URL,
        arguments: [String],
        stdoutLimit: Int,
        onLine: @escaping @Sendable (String) -> Void
    ) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let stdoutDrain = PipeDrain(handle: stdout.fileHandleForReading, limit: stdoutLimit, onLine: onLine)
        let stderrDrain = PipeDrain(handle: stderr.fileHandleForReading, limit: 16_384, onLine: { _ in })
        let group = DispatchGroup()
        group.enter()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutDrain.readToEnd()
            group.leave()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            stderrDrain.readToEnd()
            group.leave()
        }

        lock.lock()
        self.process = process
        let alreadyCancelled = cancelRequested
        lock.unlock()

        do {
            try process.run()
        } catch {
            closeWriteEnds(stdout: stdout, stderr: stderr)
            group.wait()
            throw error
        }
        if alreadyCancelled {
            stop(process)
        }
        group.wait()
        process.waitUntilExit()
        lock.lock()
        killItem?.cancel()
        killItem = nil
        runningPID = nil
        self.process = nil
        lock.unlock()
        return ProcessOutput(
            status: process.terminationStatus,
            stdout: stdoutDrain.text,
            stderr: stderrDrain.text,
            stdoutTruncated: stdoutDrain.truncated
        )
    }

    private func stop(_ process: Process) {
        let pid = process.processIdentifier
        guard process.isRunning else { return }
        process.terminate()
        lock.lock()
        runningPID = pid
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let pid = self.runningPID
            self.lock.unlock()
            guard let pid else { return }
            _ = kill(pid, SIGKILL)
        }
        killItem?.cancel()
        killItem = item
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func closeWriteEnds(stdout: Pipe, stderr: Pipe) {
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
    }

    /// Raw stdout for `bgr0` frames. `run` stays a UTF-8 string with the 8 MB cap.
    func runBinary(
        executable: URL,
        arguments: [String],
        stdoutLimit: Int,
        stderrLimit: Int
    ) async throws -> BinaryProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let output = try self.runBinaryBlocking(
                        executable: executable,
                        arguments: arguments,
                        stdoutLimit: stdoutLimit,
                        stderrLimit: stderrLimit
                    )
                    continuation.resume(returning: output)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runBinaryBlocking(
        executable: URL,
        arguments: [String],
        stdoutLimit: Int,
        stderrLimit: Int
    ) throws -> BinaryProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let stdoutDrain = BinaryDrain(handle: stdout.fileHandleForReading, limit: stdoutLimit)
        let stderrDrain = BinaryDrain(handle: stderr.fileHandleForReading, limit: stderrLimit)
        let group = DispatchGroup()
        group.enter()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutDrain.readToEnd()
            group.leave()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            stderrDrain.readToEnd()
            group.leave()
        }

        lock.lock()
        self.process = process
        let alreadyCancelled = cancelRequested
        lock.unlock()

        do {
            try process.run()
        } catch {
            closeWriteEnds(stdout: stdout, stderr: stderr)
            group.wait()
            throw error
        }
        if alreadyCancelled {
            stop(process)
        }
        group.wait()
        process.waitUntilExit()
        lock.lock()
        killItem?.cancel()
        killItem = nil
        runningPID = nil
        self.process = nil
        lock.unlock()
        let stderrText = String(data: stderrDrain.data, encoding: .utf8) ?? ""
        return BinaryProcessOutput(
            status: process.terminationStatus,
            stdout: stdoutDrain.data,
            stderr: stderrText,
            stdoutTruncated: stdoutDrain.truncated,
            stderrTruncated: stderrDrain.truncated
        )
    }
}

struct BinaryProcessOutput: Equatable, Sendable {
    var status: Int32
    var stdout: Data
    var stderr: String
    var stdoutTruncated: Bool
    var stderrTruncated: Bool
}

/// Byte drain. Does not decode UTF-8, so `bgr0` planes stay intact.
private final class BinaryDrain: @unchecked Sendable {
    let handle: FileHandle
    let limit: Int
    private let lock = NSLock()
    private var storage = Data()
    private var didTruncate = false

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var truncated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didTruncate
    }

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = limit
    }

    func readToEnd() {
        var kept = 0
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            if kept < limit {
                let room = limit - kept
                if chunk.count > room {
                    lock.lock()
                    storage.append(chunk.prefix(room))
                    didTruncate = true
                    lock.unlock()
                    kept = limit
                } else {
                    lock.lock()
                    storage.append(chunk)
                    lock.unlock()
                    kept += chunk.count
                }
            } else {
                lock.lock()
                didTruncate = true
                lock.unlock()
            }
        }
    }
}

private final class PipeDrain: @unchecked Sendable {
    let handle: FileHandle
    let limit: Int
    let onLine: @Sendable (String) -> Void
    private let lock = NSLock()
    private var storage = ""
    private var didTruncate = false

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var truncated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didTruncate
    }

    init(handle: FileHandle, limit: Int, onLine: @escaping @Sendable (String) -> Void) {
        self.handle = handle
        self.limit = limit
        self.onLine = onLine
    }

    func readToEnd() {
        var pending = Data()
        var kept = 0
        while true {
            let chunk = handle.readData(ofLength: 65_536)
            if chunk.isEmpty { break }
            if kept < limit {
                let room = limit - kept
                let piece = chunk.prefix(room)
                if let string = String(data: piece, encoding: .utf8) {
                    lock.lock()
                    storage.append(string)
                    lock.unlock()
                    kept += piece.count
                }
            } else {
                lock.lock()
                didTruncate = true
                lock.unlock()
            }
            pending.append(chunk)
            if pending.count > 1_000_000 {
                pending.removeAll(keepingCapacity: false)
                continue
            }
            while let newline = pending.firstIndex(of: 10) {
                let row = pending.prefix(upTo: newline)
                pending.removeSubrange(pending.startIndex...newline)
                emit(row)
            }
        }
        if !pending.isEmpty {
            emit(pending)
        }
    }

    private func emit(_ row: Data) {
        guard var text = String(data: row, encoding: .utf8) else { return }
        if text.hasSuffix("\r") { text.removeLast() }
        if !text.isEmpty { onLine(text) }
    }
}
