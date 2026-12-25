import Foundation

struct ProgressUpdate: Equatable, Sendable {
    var outTimeUs: Int64?
    var speed: String?
    var ended: Bool
}

/// ffmpeg `-progress` records end at `progress=continue` or `progress=end`.
struct ProgressDecoder {
    private var outTimeUs: Int64?
    private var speed: String?
    private var sawPacketTime = false

    mutating func feed(_ line: String) -> ProgressUpdate? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("out_time_us=") {
            outTimeUs = Int64(line.dropFirst("out_time_us=".count))
            sawPacketTime = true
            return nil
        }
        if line.hasPrefix("out_time="), !sawPacketTime {
            outTimeUs = ProgressMath.microseconds(clock: String(line.dropFirst("out_time=".count)))
            return nil
        }
        if line.hasPrefix("speed=") {
            let raw = String(line.dropFirst("speed=".count))
            speed = (raw.isEmpty || raw == "N/A") ? nil : raw
            return nil
        }
        guard line.hasPrefix("progress=") else { return nil }
        let update = ProgressUpdate(outTimeUs: outTimeUs, speed: speed, ended: line == "progress=end")
        outTimeUs = nil
        speed = nil
        sawPacketTime = false
        return update
    }
}

enum ProgressMath {
    static func fraction(step: Int, count: Int, outTimeUs: Int64?, duration: TimeInterval, ended: Bool) -> Double {
        let steps = max(count, 1)
        let slot = 1.0 / Double(steps)
        let within: Double
        if let outTimeUs, duration > 0 {
            within = min(1, max(0, Double(outTimeUs) / (duration * 1_000_000)))
        } else {
            within = 0
        }
        let used = ended ? 1.0 : within
        return min(1, max(0, (Double(max(step, 0)) + used) * slot))
    }

    static func microseconds(clock: String) -> Int64? {
        let parts = clock.split(separator: ":")
        guard parts.count == 3,
              let hours = Double(parts[0]),
              let minutes = Double(parts[1]),
              let seconds = Double(parts[2]) else { return nil }
        let total = hours * 3600 + minutes * 60 + seconds
        guard total.isFinite, total >= 0 else { return nil }
        return Int64((total * 1_000_000).rounded())
    }
}

struct ProgressGate {
    var interval: TimeInterval = 0.1
    private var lastEmit: TimeInterval?

    mutating func shouldEmit(at time: TimeInterval, force: Bool) -> Bool {
        if force || lastEmit == nil || time - (lastEmit ?? time) >= interval {
            lastEmit = time
            return true
        }
        return false
    }
}
