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
        return MediaAsset(
            url: url,
            formatName: format?["format_name"] as? String,
            duration: seconds(format?["duration"]),
            bitrate: int64(format?["bit_rate"]),
            streams: streams,
            keyframes: []
        )
    }

    static func times(from output: String) -> [TimeInterval] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "N/A" { return nil }
            let field = trimmed.split(separator: ",", maxSplits: 1).first.map(String.init) ?? trimmed
            return Double(field)
        }
    }

    /// `pts_time,flags` rows whose flags contain `K`, or `time,1` key-frame rows.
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
            let parts = trimmed.split(separator: separator, maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let stamp = parts[0].trimmingCharacters(in: .whitespaces)
            if stamp.isEmpty || stamp == "N/A" { continue }
            guard isKeyframeFlag(parts[1]), let time = finiteTime(stamp) else { continue }
            if seen.insert(time).inserted { flagged.append(time) }
        }
        if sawFlags { return flagged.sorted() }
        var bareSeen = Set<TimeInterval>()
        return bare.filter { bareSeen.insert($0).inserted }.sorted()
    }

    static func sawKeyframeFlags(in output: String) -> Bool {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains(",") || trimmed.contains("|") { return true }
        }
        return false
    }

    private static func isKeyframeFlag(_ flags: Substring) -> Bool {
        if flags.contains("K") { return true }
        let token = flags.trimmingCharacters(in: .whitespaces)
        return token == "1"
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
}
