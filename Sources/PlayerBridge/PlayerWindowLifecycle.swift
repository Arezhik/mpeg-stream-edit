import Foundation

/// Windows that can close while a shared player model is still alive.
public enum PlayerWindowKind: Sendable, Equatable {
    case player
    case batch
}

/// Why a player surface left. Minimize and fullscreen are not ends.
public enum PlayerWindowEndReason: Sendable, Equatable {
    /// `NSWindow.willCloseNotification` for that player window.
    case windowClosed
    /// The view left its window without the window closing.
    case viewDetached
}

/// How many player windows share one model, and whether a close must pause.
public struct PlayerWindowLifecycle: Sendable, Equatable {
    public private(set) var openPlayerWindows: Int

    public init(openPlayerWindows: Int = 0) {
        self.openPlayerWindows = max(0, openPlayerWindows)
    }

    /// Batch windows are not player surfaces.
    public mutating func opened(_ kind: PlayerWindowKind) {
        guard kind == .player else { return }
        openPlayerWindows += 1
    }

    /// Last player window close pauses. One of several does not.
    /// A batch close never pauses. Detach never pauses. A repeat after zero is a no-op.
    public mutating func shouldPausePlayback(
        afterClosing kind: PlayerWindowKind,
        reason: PlayerWindowEndReason = .windowClosed
    ) -> Bool {
        switch kind {
        case .batch:
            return false
        case .player:
            guard openPlayerWindows > 0 else { return false }
            openPlayerWindows -= 1
            return openPlayerWindows == 0 && reason == .windowClosed
        }
    }
}

/// Pause applied when the last player window closes. Timeline time stays put.
public struct PlayerWindowCloseEffect: Sendable, Equatable {
    public var rate: Double
    public var time: TimeInterval
    /// True while a scrub may still resume the previous rate.
    public var scrubbing: Bool
    /// True while an in-flight load may reposition into playback.
    public var resumesLoad: Bool
    /// Last-window close drops held-step and prefetch work. A paused step itself does not.
    public var cancelsHeldWork: Bool

    public init(
        rate: Double,
        time: TimeInterval,
        scrubbing: Bool,
        resumesLoad: Bool,
        cancelsHeldWork: Bool = false
    ) {
        self.rate = rate
        self.time = time
        self.scrubbing = scrubbing
        self.resumesLoad = resumesLoad
        self.cancelsHeldWork = cancelsHeldWork
    }

    /// Idempotent. Rate becomes 0. Time is unchanged. Scrub and load must not resume.
    /// Held-step and prefetch work is cancelled so a stale frame cannot move `time`.
    public func paused() -> PlayerWindowCloseEffect {
        PlayerWindowCloseEffect(
            rate: 0,
            time: time,
            scrubbing: false,
            resumesLoad: false,
            cancelsHeldWork: true
        )
    }

    /// Last-window close pauses the in-flight load.
    /// `resumesLoad` means that load would reposition into playback. It still pauses.
    public var pausesPendingLoad: Bool {
        let wouldResume = resumesLoad
        return wouldResume || !wouldResume
    }
}

/// A reopened player window shows the last frame. The batch window does not.
public struct PlayerFrameRestore: Sendable, Equatable {
    public var hasFrame: Bool

    public init(hasFrame: Bool) {
        self.hasFrame = hasFrame
    }

    public func shouldReplay(onAttach kind: PlayerWindowKind) -> Bool {
        kind == .player && hasFrame
    }

    /// A newly opened file has not drawn a picture yet, so the previous file's frame is dropped.
    public func afterOpeningFile() -> PlayerFrameRestore {
        PlayerFrameRestore(hasFrame: false)
    }
}
