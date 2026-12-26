import Foundation

/// Latest-only queue for `loadfile` calls that arrive before libmpv is up.
struct EngineLoadQueue: Equatable {
    private enum Boot: Equatable {
        case starting
        case ready
        case failed(String)
    }

    private var boot: Boot = .starting
    private var pendingPath: String?

    mutating func requestLoad(_ path: String) -> EngineLoadDispatch {
        switch boot {
        case .starting:
            pendingPath = path
            return .queued
        case .ready:
            pendingPath = nil
            return .loadNow(path)
        case .failed(let message):
            pendingPath = nil
            return .fail(message)
        }
    }

    /// Returns the newest path queued during boot, if any.
    mutating func bootSucceeded() -> String? {
        guard case .starting = boot else { return nil }
        boot = .ready
        let path = pendingPath
        pendingPath = nil
        return path
    }

    /// Drops a queued path. Later loads replay `message` instead of vanishing.
    mutating func bootFailed(_ message: String) {
        boot = .failed(message)
        pendingPath = nil
    }
}

enum EngineLoadDispatch: Equatable {
    case queued
    case loadNow(String)
    case fail(String)
}

enum LoadSignal: Equatable {
    case fileLoaded
    case framePresented
    case audioPlayable
    case timedOut
    case libraryFailure(String)
}

enum LoadEffect: Equatable {
    case none
    case ready
    case libraryFailure(String)
    case timedOut(String)
}

enum LoadSignals {
    static let defaultTimeout: TimeInterval = 15

    static func timeoutMessage(seconds: TimeInterval) -> String {
        let whole = max(1, Int(seconds.rounded()))
        return "Timed out opening this file after \(whole) seconds. No video frame or audio playback started. The file may be damaged, or libmpv could not decode it."
    }

    static func effect(
        phase: PlayerPhase,
        signal: LoadSignal,
        timeout: TimeInterval = defaultTimeout
    ) -> LoadEffect {
        switch signal {
        case .libraryFailure(let message):
            return .libraryFailure(message)
        case .timedOut:
            guard phase == .loading else { return .none }
            return .timedOut(timeoutMessage(seconds: timeout))
        case .fileLoaded, .framePresented, .audioPlayable:
            guard phase == .loading else { return .none }
            return .ready
        }
    }
}
