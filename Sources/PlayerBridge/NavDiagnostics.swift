import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Append-only navigation log. Reads and writes stay off the playback decisions.
public final class NavDiagnostics: @unchecked Sendable {
    public static let shared = NavDiagnostics()

    private struct RingEntry {
        var mono: TimeInterval
        var line: String
        var written: Bool
    }

    private let lock = NSLock()
    private var handle: FileHandle?
    private var opened = false
    private var gaveUp = false
    private var libraryPath: String?
    private var announcedPath = false
    private var navigationUntil = Date.distantPast
    private var ring: [RingEntry] = []
    private let startMono: TimeInterval

    private static let watchedPrefixes = ["cplayer", "demux", "ffmpeg", "vd", "vo", "ad"]

    private init() {
        startMono = NavClock.monotonic()
    }

    /// True for about two seconds after `markNavigation`.
    public var navigationActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return Date() < navigationUntil
    }

    public func log(_ category: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        openLocked()
        emitLocked(category: category, message: message)
    }

    /// Opens the mpv-log window and flushes the recent ring (~0.5 s) the first time.
    public func markNavigation(seconds: TimeInterval = 2) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let already = now < navigationUntil
        navigationUntil = now.addingTimeInterval(seconds)
        if already { return }
        openLocked()
        let nowMono = NavClock.monotonic() - startMono
        for index in ring.indices {
            if ring[index].written { continue }
            if nowMono - ring[index].mono <= 0.5 {
                emitLocked(category: "mpv", message: ring[index].line)
                ring[index].written = true
            }
        }
    }

    /// Keeps a short ring of watched mpv lines. Writes them while navigation is active.
    public func recordMPV(level: String, prefix: String, text: String) {
        guard Self.watches(prefix) else { return }
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let line = "mpv[\(level)] \(prefix): \(cleaned)"
        lock.lock()
        defer { lock.unlock() }
        var entry = RingEntry(mono: NavClock.monotonic() - startMono, line: line, written: false)
        if Date() < navigationUntil {
            openLocked()
            emitLocked(category: "mpv", message: line)
            entry.written = true
        }
        ring.append(entry)
        if ring.count > 80 {
            ring.removeFirst(ring.count - 80)
        }
    }

    public func noteLibraryPath(_ path: String) {
        lock.lock()
        defer { lock.unlock() }
        libraryPath = path
        guard opened, !announcedPath else { return }
        emitLocked(category: "session", message: "libmpv=\(path)")
        announcedPath = true
    }

    /// `nav-diag-test.log` beside `MPEG_STREAM_EDIT_NAV_LOG`, or the default logs directory.
    public static func diagnosticReportURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["MPEG_STREAM_EDIT_NAV_LOG"], !override.isEmpty {
            let directory = (override as NSString).deletingLastPathComponent
            return URL(fileURLWithPath: directory).appendingPathComponent("nav-diag-test.log")
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Logs/MPEGStreamEdit/nav-diag-test.log")
    }

    private static func watches(_ prefix: String) -> Bool {
        watchedPrefixes.contains { prefix == $0 || prefix.hasPrefix($0) }
    }

    private func resolvedPath() -> String {
        if let override = ProcessInfo.processInfo.environment["MPEG_STREAM_EDIT_NAV_LOG"], !override.isEmpty {
            return override
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/MPEGStreamEdit/nav-debug.log")
    }

    private func openLocked() {
        if opened || gaveUp { return }
        let path = resolvedPath()
        let directory = (path as NSString).deletingLastPathComponent
        if !FileManager.default.fileExists(atPath: directory) {
            do {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            } catch {
                gaveUp = true
                return
            }
        }
        if !FileManager.default.fileExists(atPath: path) {
            guard FileManager.default.createFile(atPath: path, contents: nil) else {
                gaveUp = true
                return
            }
        }
        do {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            _ = try handle.seekToEnd()
            self.handle = handle
            opened = true
            emitHeaderLocked()
        } catch {
            gaveUp = true
        }
    }

    private func emitHeaderLocked() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let pid = ProcessInfo.processInfo.processIdentifier
        let lib = libraryPath ?? "unknown"
        if libraryPath != nil { announcedPath = true }
        let stamp = isoNow()
        emitLocked(
            category: "session",
            message: "version=\(version) build=\(build) os=\(os) pid=\(pid) date=\(stamp) libmpv=\(lib)"
        )
    }

    private func emitLocked(category: String, message: String) {
        guard let handle else { return }
        let mono = NavClock.monotonic() - startMono
        let line = "\(isoNow()) mono=\(String(format: "%.3f", mono)) [\(category)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        do {
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            return
        }
    }

    private func isoNow() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
        return formatter.string(from: Date())
    }
}

private enum NavClock {
    static func monotonic() -> TimeInterval {
        var ts = timespec()
        if clock_gettime(CLOCK_MONOTONIC, &ts) != 0 {
            return Date().timeIntervalSince1970
        }
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
    }
}
