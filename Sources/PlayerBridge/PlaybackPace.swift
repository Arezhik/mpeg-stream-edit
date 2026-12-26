import Foundation
import MediaCore

/// Publishes the playhead when it moves by at least half a frame.
/// Sub-frame mpv polls (about 50 Hz) would otherwise redraw SwiftUI for the same timecode.
enum PlayheadCadence {
    static func shouldPublish(from current: TimeInterval, to next: TimeInterval, fps: Double) -> Bool {
        if current == next { return false }
        let rate = fps > 1 ? fps : 30
        return abs(next - current) >= 0.5 / rate
    }
}

/// A one-frame step must ignore a `time-pos` that is still on the frame we left.
enum FrameStepGuard {
    static func tolerance(fps: Double) -> TimeInterval {
        0.9 / max(fps, 1)
    }

    static func landed(reported: TimeInterval, target: TimeInterval, fps: Double) -> Bool {
        abs(reported - target) <= tolerance(fps: fps)
    }
}

/// `frame-back-step` rewinds to a keyframe, then decodes forward. Time samples during that walk must not count as the landing, or the picture is pulled back to the frame it left.
struct BackStepWatch: Equatable {
    var anchor: TimeInterval
    var fps: Double
    var deadline: Date
    private var previous: TimeInterval?
    private var stableHits = 0

    init(anchor: TimeInterval, fps: Double, deadline: Date) {
        self.anchor = anchor
        self.fps = fps
        self.deadline = deadline
    }

    enum Decision: Equatable {
        case wait
        case landed
        case giveUp
    }

    mutating func observe(_ reported: TimeInterval, now: Date = Date()) -> Decision {
        if now >= deadline { return .giveUp }
        let frame = 1 / max(fps, 1)
        let oneFrameBack = reported <= anchor - (frame * 0.5) && reported >= anchor - (frame * 1.5)
        let stillAdvancing = previous.map { reported > $0 + frame * 0.25 } ?? false
        previous = reported
        if oneFrameBack && !stillAdvancing {
            stableHits += 1
        } else {
            stableHits = 0
        }
        return stableHits >= 2 ? .landed : .wait
    }
}

/// Timeline keyframe ticks for one loaded asset. Rebuilt only when the path, index, or edit changes.
struct KeyframeTimelineCache: Equatable {
    private var path: String?
    private var keyframes: [TimeInterval] = []
    private var timeline = ProjectTimeline()
    private var cached: [TimeInterval] = []
    private(set) var rebuilds = 0

    mutating func times(
        sourceURL: URL?,
        keyframes: [TimeInterval],
        timeline: ProjectTimeline
    ) -> [TimeInterval] {
        guard let sourceURL else {
            if path != nil || !cached.isEmpty {
                path = nil
                self.keyframes = []
                self.timeline = ProjectTimeline()
                cached = []
                rebuilds += 1
            }
            return []
        }
        if path == sourceURL.path, self.keyframes == keyframes, self.timeline == timeline {
            return cached
        }
        path = sourceURL.path
        self.keyframes = keyframes
        self.timeline = timeline
        cached = timeline.keyframeTimes(sourceURL: sourceURL, keyframes: keyframes)
        rebuilds += 1
        return cached
    }
}

/// One in-flight video frame. A newer frame replaces the one still waiting.
final class LatestFrameSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: FrameBuffer?
    private var scheduled = false
    private var dropped = 0

    var droppedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return dropped
    }

    /// `true` when the caller must schedule a delivery. Later offers stay in the slot.
    func offer(_ frame: FrameBuffer) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if latest != nil { dropped += 1 }
        latest = frame
        if scheduled { return false }
        scheduled = true
        return true
    }

    func take() -> FrameBuffer? {
        lock.lock()
        defer { lock.unlock() }
        let frame = latest
        latest = nil
        scheduled = false
        return frame
    }
}

/// One in-flight engine snapshot. One-shot flags survive if a newer tick replaces the body.
struct SnapshotDelivery {
    private var pending: EngineSnapshot?
    private var scheduled = false
    private(set) var dropped = 0

    mutating func offer(_ snapshot: EngineSnapshot) -> Bool {
        if let pending {
            self.pending = Self.merge(pending, snapshot)
            dropped += 1
        } else {
            pending = snapshot
        }
        if scheduled { return false }
        scheduled = true
        return true
    }

    mutating func take() -> EngineSnapshot? {
        let snapshot = pending
        pending = nil
        scheduled = false
        return snapshot
    }

    static func merge(_ older: EngineSnapshot, _ newer: EngineSnapshot) -> EngineSnapshot {
        var merged = newer
        merged.fileLoaded = older.fileLoaded || newer.fileLoaded
        merged.endError = older.endError || newer.endError
        merged.audioPlayable = older.audioPlayable || newer.audioPlayable
        if merged.failedMessage == nil {
            merged.failedMessage = older.failedMessage
        }
        if merged.fps == 0 { merged.fps = older.fps }
        if merged.duration == 0 { merged.duration = older.duration }
        if merged.displayWidth == 0 {
            merged.displayWidth = older.displayWidth
            merged.displayHeight = older.displayHeight
        }
        return merged
    }
}

final class LatestSnapshotSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var delivery = SnapshotDelivery()

    func offer(_ snapshot: EngineSnapshot) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return delivery.offer(snapshot)
    }

    func take() -> EngineSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return delivery.take()
    }
}
