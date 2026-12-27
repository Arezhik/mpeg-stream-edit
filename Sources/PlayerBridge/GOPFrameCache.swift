import Foundation

public struct CachedVideoFrame: Sendable {
    public var sourceTime: TimeInterval
    public var buffer: FrameBuffer

    public init(sourceTime: TimeInterval, buffer: FrameBuffer) {
        self.sourceTime = sourceTime
        self.buffer = buffer
    }
}

public enum PausedStepDirection: Sendable {
    case forward
    case backward
}

/// LRU of paused-step frames. Capacity is 45. Lookups within half a frame hit.
public struct GOPFrameCache {
    /// Frames of runway that start a prefetch. Larger than the old 5-frame edge so a held key does not run out of the cache.
    public static let prefetchLeadFrames = 15
    public let capacity: Int
    public private(set) var generation: UInt64 = 0

    private struct Entry {
        var sourceTime: TimeInterval
        var frame: CachedVideoFrame
        var stamp: UInt64
    }

    private var entries: [Entry] = []
    private var clock: UInt64 = 0

    public init(capacity: Int = 45) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    public func sourceTimes() -> [TimeInterval] {
        entries.map(\.sourceTime)
    }

    public mutating func bumpGeneration() -> UInt64 {
        generation &+= 1
        return generation
    }

    public mutating func purge() {
        entries.removeAll(keepingCapacity: false)
    }

    @discardableResult
    public mutating func insert(_ frame: CachedVideoFrame, generation token: UInt64) -> Bool {
        guard token == generation else { return false }
        clock &+= 1
        if let index = entries.firstIndex(where: { $0.sourceTime == frame.sourceTime }) {
            entries[index].frame = frame
            entries[index].stamp = clock
            return true
        }
        if entries.count >= capacity, let victim = lruIndex() {
            entries.remove(at: victim)
        }
        entries.append(Entry(sourceTime: frame.sourceTime, frame: frame, stamp: clock))
        entries.sort { $0.sourceTime < $1.sourceTime }
        return true
    }

    public mutating func frame(at time: TimeInterval, tolerance: TimeInterval) -> CachedVideoFrame? {
        guard let index = nearestIndex(to: time, tolerance: tolerance) else { return nil }
        clock &+= 1
        entries[index].stamp = clock
        return entries[index].frame
    }

    public mutating func frame(at time: TimeInterval, fps: Double) -> CachedVideoFrame? {
        frame(at: time, tolerance: 0.5 / Self.rate(fps))
    }

    public func needsPrefetch(
        at time: TimeInterval,
        direction: PausedStepDirection,
        edgeMargin: Int = GOPFrameCache.prefetchLeadFrames,
        fps: Double
    ) -> Bool {
        guard let index = nearestIndex(to: time, tolerance: 0.5 / Self.rate(fps)) else { return false }
        switch direction {
        case .forward:
            return (entries.count - 1 - index) <= edgeMargin
        case .backward:
            return index <= edgeMargin
        }
    }

    /// True when every frame slot in `window` is already stored.
    public func containsWindow(_ window: ClosedRange<TimeInterval>, fps: Double) -> Bool {
        let step = 1 / Self.rate(fps)
        let tolerance = step * 0.5
        guard window.upperBound >= window.lowerBound, step > 0 else { return false }
        var time = window.lowerBound
        let limit = max(1, Int(((window.upperBound - window.lowerBound) / step).rounded(.up)) + 2)
        for _ in 0..<limit {
            let sample = min(time, window.upperBound)
            if nearestIndex(to: sample, tolerance: tolerance) == nil { return false }
            if sample >= window.upperBound - 1e-9 { return true }
            let next = time + step
            if next <= time { return false }
            time = next
        }
        return nearestIndex(to: window.upperBound, tolerance: tolerance) != nil
    }

    /// True when `current` sits in a different GOP from `previous`, or when there is no previous frame yet.
    public static func enteredNewWindow(
        from previous: TimeInterval?,
        to current: TimeInterval,
        keyframes: [TimeInterval]
    ) -> Bool {
        guard let previous else { return true }
        return bracket(previous, keyframes: keyframes) != bracket(current, keyframes: keyframes)
    }

    private static func bracket(_ time: TimeInterval, keyframes: [TimeInterval]) -> TimeInterval {
        let sliver = 0.0005
        return keyframes.sorted().last { $0 <= time + sliver } ?? -.infinity
    }

    /// Active window around `sourceTime`, bounded by the surrounding keyframes and by `maxFrames`.
    public static func windowBounds(
        around sourceTime: TimeInterval,
        keyframes: [TimeInterval],
        fps: Double,
        maxFrames: Int = 30,
        duration: TimeInterval
    ) -> ClosedRange<TimeInterval> {
        let endLimit = max(duration, 0)
        let time = min(max(sourceTime, 0), endLimit)
        let span = Double(max(maxFrames, 1)) / rate(fps)
        let sliver = 0.0005
        let sorted = keyframes.sorted()
        let gopStart = sorted.last { $0 <= time + sliver } ?? 0
        let gopEnd = sorted.first { $0 > time + sliver } ?? endLimit
        let lower = min(max(gopStart, 0), endLimit)
        let upper = min(max(gopEnd, lower), endLimit)
        if upper - lower > span {
            var start = time - span / 2
            var end = time + span / 2
            if start < lower {
                start = lower
                end = lower + span
            }
            if end > upper {
                end = upper
                start = upper - span
            }
            if start < lower { start = lower }
            return start...end
        }
        return lower...upper
    }

    private static func rate(_ fps: Double) -> Double {
        fps > 1 ? fps : 30
    }

    private func nearestIndex(to time: TimeInterval, tolerance: TimeInterval) -> Int? {
        guard !entries.isEmpty else { return nil }
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].sourceTime < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var best: Int?
        var bestDistance = tolerance
        for index in [low - 1, low] where entries.indices.contains(index) {
            let distance = abs(entries[index].sourceTime - time)
            guard distance <= tolerance else { continue }
            let later = best.map { entries[index].sourceTime >= entries[$0].sourceTime } ?? true
            if best == nil || distance < bestDistance || (distance == bestDistance && later) {
                best = index
                bestDistance = distance
            }
        }
        return best
    }

    private func lruIndex() -> Int? {
        entries.enumerated().min { $0.element.stamp < $1.element.stamp }?.offset
    }
}

public enum GOPFillKind: Sendable, Equatable {
    case prefetch
    case step
}

public enum GOPFillDecision: Sendable, Equatable {
    case start(requestID: UInt64, window: ClosedRange<TimeInterval>, cancel: UInt64?)
    case reuse(requestID: UInt64)
    case attach(requestID: UInt64)
    case skip
}

/// One paused-step decode at a time. A second request for the same window joins it.
public struct GOPFillGate: Sendable {
    public private(set) var requestID: UInt64?
    public private(set) var window: ClosedRange<TimeInterval>?

    private var nextID: UInt64 = 0

    public init() {}

    public mutating func decide(
        window: ClosedRange<TimeInterval>,
        kind: GOPFillKind,
        neighborCached: Bool
    ) -> GOPFillDecision {
        if kind == .prefetch, neighborCached {
            return .skip
        }
        if let current = requestID, let open = self.window, same(open, window) {
            switch kind {
            case .prefetch:
                return .reuse(requestID: current)
            case .step:
                return .attach(requestID: current)
            }
        }
        let cancel = requestID
        nextID &+= 1
        let id = nextID
        requestID = id
        self.window = window
        return .start(requestID: id, window: window, cancel: cancel)
    }

    public mutating func finish(_ requestID: UInt64) {
        guard self.requestID == requestID else { return }
        self.requestID = nil
        window = nil
    }

    /// Highest request id this gate has minted or adopted. Cancel does not rewind it.
    public var issuedThrough: UInt64 { nextID }

    /// Drops the open fill. The id stays spent so a later fill cannot attach to it or reuse it.
    @discardableResult
    public mutating func cancelActive() -> UInt64? {
        let cancelled = requestID
        requestID = nil
        window = nil
        return cancelled
    }

    /// The step navigator minted this id. Later prefetches of this window must join it.
    public mutating func note(requestID: UInt64, window: ClosedRange<TimeInterval>) {
        nextID = max(nextID, requestID)
        self.requestID = requestID
        self.window = window
    }

    private func same(_ existing: ClosedRange<TimeInterval>, _ requested: ClosedRange<TimeInterval>) -> Bool {
        let sliver = 0.000_5
        if abs(existing.lowerBound - requested.lowerBound) <= sliver,
           abs(existing.upperBound - requested.upperBound) <= sliver {
            return true
        }
        let overlap = min(existing.upperBound, requested.upperBound) - max(existing.lowerBound, requested.lowerBound)
        return overlap > sliver
    }
}
