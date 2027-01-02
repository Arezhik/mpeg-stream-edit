import Foundation
import MediaCore

enum ProbeDecode {
    static func asset(json: String, url: URL) throws -> MediaAsset {
        guard let data = json.data(using: .utf8) else { throw ProbeError.invalidOutput }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ProbeError.invalidJSON
        }
        guard let root = object as? [String: Any] else { throw ProbeError.invalidJSON }
        let format = root["format"] as? [String: Any]
        let streamsJSON = root["streams"] as? [[String: Any]] ?? []
        let streams = streamsJSON.enumerated().map { offset, stream in
            MediaStream(
                id: offset,
                index: stream["index"] as? Int ?? offset,
                codecType: stream["codec_type"] as? String ?? "unknown",
                codecName: stream["codec_name"] as? String,
                width: stream["width"] as? Int,
                height: stream["height"] as? Int,
                frameRate: frameRate(r: stream["r_frame_rate"] as? String, avg: stream["avg_frame_rate"] as? String),
                duration: seconds(stream["duration"]),
                bitrate: int64(stream["bit_rate"]),
                language: (stream["tags"] as? [String: Any])?["language"] as? String,
                channels: stream["channels"] as? Int,
                sampleRate: intValue(stream["sample_rate"])
            )
        }
        let fieldOrder = streamsJSON.first { ($0["codec_type"] as? String) == "video" }?["field_order"] as? String
        return MediaAsset(
            url: url,
            formatName: format?["format_name"] as? String,
            duration: seconds(format?["duration"]),
            bitrate: int64(format?["bit_rate"]),
            streams: streams,
            keyframes: [],
            isInterlaced: isInterlaced(fieldOrder: fieldOrder)
        )
    }

    /// Interlaced when ffprobe reports a field order. Progressive, unknown, and absent stay false.
    static func isInterlaced(fieldOrder: String?) -> Bool {
        switch fieldOrder?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "tt", "bb", "tb", "bt":
            return true
        default:
            return false
        }
    }

    /// `format.start_time` from an ffprobe `-show_format` JSON document.
    static func startTime(fromJSON json: String) -> TimeInterval? {
        guard let data = json.data(using: .utf8) else { return nil }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let format = root["format"] as? [String: Any] else { return nil }
        guard let time = seconds(format["start_time"]), time.isFinite else { return nil }
        return time
    }

    /// Put ffprobe `pts_time` on the same clock as mpv `time-pos`.
    ///
    /// mpv `--rebase-start-time` defaults to yes, so `time-pos` is 0 at the
    /// first presented packet. ffprobe `pts_time` stays absolute. MPEG-TS and
    /// TiVo files often have a non-zero `format.start_time`, which shifts every
    /// GOP snap by that offset. An index that already starts near 0 is left
    /// alone so a relative index is not shifted twice.
    static func rebasedKeyframeTimes(_ times: [TimeInterval], startTime: TimeInterval?) -> [TimeInterval] {
        guard let start = startTime, start.isFinite, start > 0.001 else { return times }
        guard let first = times.first, first.isFinite else { return times }
        if first + 0.05 < start { return times }
        var seen = Set<TimeInterval>()
        var rebased: [TimeInterval] = []
        for time in times {
            var value = time - start
            if value < 0 {
                if value > -0.05 {
                    value = 0
                } else {
                    continue
                }
            }
            if seen.insert(value).inserted {
                rebased.append(value)
            }
        }
        return rebased.sorted()
    }

    static func times(from output: String) -> [TimeInterval] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "N/A" { return nil }
            let field = trimmed.split(separator: ",", maxSplits: 1).first.map(String.init) ?? trimmed
            return Double(field)
        }
    }

    /// `pts_time,flags` rows whose flags contain `K`, `time,1` key-frame rows,
    /// or ffprobe frame rows printed as `key_frame,best_effort_timestamp_time`.
    /// Bare timestamps are kept only when ffprobe printed no flag column at all.
    static func keyframeTimes(from output: String) -> [TimeInterval] {
        var flagged: [TimeInterval] = []
        var bare: [TimeInterval] = []
        var seen = Set<TimeInterval>()
        var sawFlags = false
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let separator: Character? = trimmed.contains(",") ? "," : (trimmed.contains("|") ? "|" : nil)
            guard let separator else {
                if let time = finiteTime(trimmed) { bare.append(time) }
                continue
            }
            sawFlags = true
            guard let time = keyframeStamp(in: trimmed, separator: separator) else { continue }
            if seen.insert(time).inserted { flagged.append(time) }
        }
        if sawFlags { return flagged.sorted() }
        var bareSeen = Set<TimeInterval>()
        return bare.filter { bareSeen.insert($0).inserted }.sorted()
    }

    /// True when a keyframe row was printed without a presentation time.
    /// `keyframeTimes` skips that picture, so the index is missing a GOP.
    static func keyframeRowsLackTimestamps(_ output: String) -> Bool {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let separator: Character? = trimmed.contains(",") ? "," : (trimmed.contains("|") ? "|" : nil)
            guard let separator else { continue }
            let fields = fields(in: trimmed, separator: separator)
            guard fields.contains(where: { isKeyframeFlag($0) }) else { continue }
            let timed = fields.contains { $0 != "1" && finiteTime($0) != nil }
            if !timed { return true }
        }
        return false
    }

    /// Packet rows lead with the timestamp. Frame rows from ffprobe lead with `1`.
    private static func keyframeStamp(in line: String, separator: Character) -> TimeInterval? {
        let fields = fields(in: line, separator: separator)
        guard let first = fields.first else { return nil }
        if let time = finiteTime(first), fields.dropFirst().contains(where: { isKeyframeFlag($0) }) {
            return time
        }
        if isKeyframeFlag(first) {
            return fields.dropFirst().compactMap { finiteTime($0) }.first
        }
        return nil
    }

    private static func fields(in line: String, separator: Character) -> [String] {
        line.split(separator: separator, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    static func sawKeyframeFlags(in output: String) -> Bool {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains(",") || trimmed.contains("|") { return true }
        }
        return false
    }

    private static func isKeyframeFlag(_ flags: some StringProtocol) -> Bool {
        if flags.contains("K") { return true }
        return flags.trimmingCharacters(in: .whitespaces) == "1"
    }

    private static func finiteTime(_ text: String) -> TimeInterval? {
        guard let time = Double(text), time.isFinite else { return nil }
        return time
    }

    static func frameRate(r: String?, avg: String?) -> Double? {
        let raw = rate(r)
        let average = rate(avg)
        if let raw, (1...120).contains(raw) { return raw }
        if let average, (1...120).contains(average) { return average }
        return raw ?? average
    }

    private static func rate(_ text: String?) -> Double? {
        guard let text, !text.isEmpty else { return nil }
        if text.contains("/") {
            let parts = text.split(separator: "/")
            guard parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator != 0 else {
                return nil
            }
            let value = numerator / denominator
            return value.isFinite ? value : nil
        }
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }

    private static func seconds(_ value: Any?) -> Double? {
        if let text = value as? String { return Double(text) }
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        return nil
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let text = value as? String { return Int64(text) }
        if let number = value as? Int { return Int64(number) }
        if let number = value as? Int64 { return number }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        if let number = value as? Int { return number }
        return nil
    }

    struct ProbeFormatFacts: Equatable, Sendable {
        var formatName: String?
        var formatStartTime: TimeInterval?
        var formatDuration: TimeInterval?
        var videoStartTime: TimeInterval?
        var rFrameRate: String?
        var avgFrameRate: String?
        var videoCodec: String?
        var videoFrameRate: Double?
    }

    struct KeyframeClockFacts: Equatable, Sendable {
        var ptsPresent: Bool
        var dtsPresent: Bool
    }

    /// Container and first video stream fields used only by the navigation log.
    static func formatFacts(fromJSON json: String) -> ProbeFormatFacts {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ProbeFormatFacts()
        }
        let format = root["format"] as? [String: Any]
        let streams = root["streams"] as? [[String: Any]] ?? []
        let video = streams.first { ($0["codec_type"] as? String) == "video" }
        let rRate = video?["r_frame_rate"] as? String
        let avgRate = video?["avg_frame_rate"] as? String
        return ProbeFormatFacts(
            formatName: format?["format_name"] as? String,
            formatStartTime: seconds(format?["start_time"]),
            formatDuration: seconds(format?["duration"]),
            videoStartTime: seconds(video?["start_time"]),
            rFrameRate: rRate,
            avgFrameRate: avgRate,
            videoCodec: video?["codec_name"] as? String,
            videoFrameRate: frameRate(r: rRate, avg: avgRate)
        )
    }

    /// Whether a packet dump contained finite `pts_time` and `pkt_dts_time`.
    /// A two-column `time,flags` row counts as PTS only. The third column is DTS.
    static func keyframeClockFacts(from output: String) -> KeyframeClockFacts {
        var ptsPresent = false
        var dtsPresent = false
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let separator: Character? = trimmed.contains(",") ? "," : (trimmed.contains("|") ? "|" : nil)
            guard let separator else { continue }
            let parts = trimmed.split(separator: separator, omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            if parts.count >= 3 {
                if finiteTime(parts[0]) != nil { ptsPresent = true }
                if finiteTime(parts[1]) != nil { dtsPresent = true }
            } else if parts.count == 2 {
                if finiteTime(parts[0]) != nil { ptsPresent = true }
            }
        }
        return KeyframeClockFacts(ptsPresent: ptsPresent, dtsPresent: dtsPresent)
    }

    /// The `format.start_time` subtracted by `rebasedKeyframeTimes`, or 0 when that function leaves the index alone.
    static func appliedRebaseOffset(raw: [TimeInterval], startTime: TimeInterval?) -> TimeInterval {
        guard let start = startTime, start.isFinite, start > 0.001 else { return 0 }
        guard let first = raw.first, first.isFinite else { return 0 }
        if first + 0.05 < start { return 0 }
        return start
    }

    struct ProbePacket: Equatable, Sendable {
        var pts: TimeInterval
        var position: Int64?
        var size: Int64?
        var keyframe: Bool
    }

    /// `pts_time` rows, or `pts_time,pos,flags` / `pts_time,pos,size` rows.
    static func packets(from output: String) -> [ProbePacket] {
        var rows: [ProbePacket] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard let pts = finiteTime(parts[0]) else { continue }
            var position: Int64?
            var size: Int64?
            var keyframe = false
            if parts.count >= 2, let pos = Int64(parts[1]) {
                position = pos
            }
            if parts.count >= 3 {
                if let number = Int64(parts[2]), !parts[2].contains(where: \.isLetter) {
                    size = number
                } else if parts[2].contains("K") {
                    keyframe = true
                }
            }
            if parts.count >= 4, parts[3].contains("K") {
                keyframe = true
            }
            rows.append(ProbePacket(pts: pts, position: position, size: size, keyframe: keyframe))
        }
        return rows
    }

    static func timecodeBreaks(
        from output: String,
        threshold: TimeInterval = 1.0,
        stream: TimecodeStream = .video
    ) -> [TimecodeBreak] {
        let rows = packets(from: output)
        var found: [TimecodeBreak] = []
        var previous: ProbePacket?
        for row in rows {
            if let previous, abs(row.pts - previous.pts) >= threshold {
                found.append(TimecodeBreak(
                    previousPTS: previous.pts,
                    nextPTS: row.pts,
                    stream: stream,
                    nextPacketPosition: row.position
                ))
            }
            previous = row
        }
        return found
    }

    /// Mid-GOP discontinuities. A break that lands on a keyframe drops nothing.
    struct GOPDrop: Equatable, Sendable {
        var packetPosition: Int64
        var firstDroppedPTS: TimeInterval
        var nextKeyframePTS: TimeInterval
    }

    static func gopDrops(packets: [ProbePacket], threshold: TimeInterval = 1.0) -> [GOPDrop] {
        var drops: [GOPDrop] = []
        for index in packets.indices.dropFirst() {
            let previous = packets[index - 1]
            let current = packets[index]
            guard abs(current.pts - previous.pts) >= threshold, let position = current.position else { continue }
            if current.keyframe { continue }
            let nextKey = packets[index...].first(where: \.keyframe)?.pts ?? current.pts
            drops.append(GOPDrop(
                packetPosition: position,
                firstDroppedPTS: current.pts,
                nextKeyframePTS: nextKey
            ))
        }
        return drops
    }
}
