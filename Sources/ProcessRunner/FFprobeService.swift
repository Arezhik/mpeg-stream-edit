import Foundation
import MediaCore

public struct FFprobeService: Sendable {
    public static func probeMetadata(path: String) async throws -> MediaAsset {
        let args = ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", path]
        let output = try await runProbe(args)
        return try parseAsset(json: output, url: URL(fileURLWithPath: path))
    }
    
    public static func probeKeyframes(path: String) async throws -> [TimeInterval] {
        let args = ["-v", "error", "-select_streams", "v:0", "-skip_frame", "nokey",
                    "-show_entries", "packet=pts_time", "-of", "csv=p=0", path]
        let output = try await runProbe(args)
        return output
            .split(separator: "\n")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            .sorted()
    }
    
    private static func runProbe(_ args: [String]) async throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ffprobe") // replace with bundled
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let str = String(data: data, encoding: .utf8) else {
            throw ProbeError.invalidOutput
        }
        return str
    }
    
    private static func parseAsset(json: String, url: URL) throws -> MediaAsset {
        guard let data = json.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.invalidJSON
        }
        let format = root["format"] as? [String: Any]
        let streamsJSON = root["streams"] as? [[String: Any]] ?? []
        
        let streams: [MediaStream] = streamsJSON.enumerated().map { i, s in
            MediaStream(
                id: i,
                index: s["index"] as? Int ?? i,
                codecType: s["codec_type"] as? String ?? "unknown",
                codecName: s["codec_name"] as? String,
                width: s["width"] as? Int,
                height: s["height"] as? Int,
                frameRate: parseRate(s["r_frame_rate"] as? String),
                duration: (s["duration"] as? String).flatMap(Double.init),
                bitrate: (s["bit_rate"] as? String).flatMap(Int64.init),
                language: (s["tags"] as? [String: Any])?["language"] as? String,
                channels: s["channels"] as? Int,
                sampleRate: (s["sample_rate"] as? String).flatMap(Int.init)
            )
        }
        
        return MediaAsset(
            url: url,
            formatName: format?["format_name"] as? String,
            duration: (format?["duration"] as? String).flatMap(Double.init),
            bitrate: (format?["bit_rate"] as? String).flatMap(Int64.init),
            streams: streams,
            keyframes: []
        )
    }
    
    private static func parseRate(_ s: String?) -> Double? {
        guard let s, s.contains("/") else { return Double(s ?? "") }
        let parts = s.split(separator: "/")
        guard parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]), d != 0 else { return nil }
        return n / d
    }
}

public enum ProbeError: Error {
    case invalidOutput
    case invalidJSON
}
