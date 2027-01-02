import Foundation

public enum ExportPreset: Equatable, Sendable {
    case losslessTrim
    case losslessJoin
    case demux
    case videotoolboxTranscode(deinterlace: Bool)
}

public struct ConcatFile: Equatable, Sendable {
    public var path: String
    public var contents: String

    public init(path: String, contents: String) {
        self.path = path
        self.contents = contents
    }
}

public struct ExportStep: Equatable, Sendable {
    public var arguments: [String]
    public var outputs: [String]
    public var concatFile: ConcatFile?

    public init(arguments: [String], outputs: [String], concatFile: ConcatFile? = nil) {
        self.arguments = arguments
        self.outputs = outputs
        self.concatFile = concatFile
    }
}

public struct ExportPlan: Equatable, Sendable {
    public var steps: [ExportStep]
    /// Shown before export. Nil when the output container is a normal MPEG copy target.
    public var warning: String?

    public init(steps: [ExportStep], warning: String? = nil) {
        self.steps = steps
        self.warning = warning
    }
}

public enum ExportError: Error, Equatable, Sendable {
    case emptyTimeline
    case invalidRange
    case invalidOutput
    case missingScratchDirectory
    case missingStreamInfo
    case overwritesSource(String)
}

public enum CommandBuilder {
    /// Builds ffmpeg arguments only. The runner supplies the binary and the progress flags.
    /// Copy mode never uses concat `inpoint`: MPEG-2 is not intra-only, so each keep is
    /// its own `-ss` (before `-i`) plus `-t` cut, then the pieces are joined.
    public static func plan(
        timeline: ProjectTimeline,
        preset: ExportPreset,
        outputPath: String,
        streams: [MediaStream] = [],
        scratchDirectory: String = "",
        preserveGOPs: Bool = false,
        trimAsset: MediaAsset? = nil,
        fps: Double = 29.97
    ) throws -> ExportPlan {
        if outputPath.isEmpty { throw ExportError.invalidOutput }
        let timeline = projectedTimeline(
            timeline,
            preset: preset,
            preserveGOPs: preserveGOPs,
            trimAsset: trimAsset,
            fps: fps
        )
        try validate(timeline)
        switch preset {
        case .losslessTrim, .losslessJoin:
            return try copyPlan(timeline: timeline, outputPath: outputPath, scratchDirectory: scratchDirectory, encode: nil)
        case .videotoolboxTranscode(let deinterlace):
            return try transcodePlan(timeline: timeline, outputPath: outputPath, scratchDirectory: scratchDirectory, deinterlace: deinterlace)
        case .demux:
            return try demuxPlan(timeline: timeline, directory: outputPath, streams: streams, scratchDirectory: scratchDirectory)
        }
    }

    public static func copyContainerWarning(outputPath: String) -> String? {
        let ext = URL(fileURLWithPath: outputPath).pathExtension.lowercased()
        guard ["mp4", "m4v", "mov"].contains(ext) else { return nil }
        return "MPEG-2 stream copy into .\(ext) often fails. Use .mpg, .vob, or .ts."
    }

    /// Active trim first, then the Lossless Trim GOP adjustment, then clip so that adjustment cannot reveal hidden footage.
    /// An empty trim stack keeps the previous export path.
    static func projectedTimeline(
        _ timeline: ProjectTimeline,
        preset: ExportPreset,
        preserveGOPs: Bool,
        trimAsset: MediaAsset?,
        fps: Double
    ) -> ProjectTimeline {
        let window = timeline.trimStack.last
        let base = timeline.trimStack.isEmpty ? timeline : timeline.visibleTimeline
        let adjusted = trimmed(
            base,
            preset: preset,
            preserveGOPs: preserveGOPs,
            trimAsset: trimAsset,
            fps: fps
        )
        guard let window, !timeline.trimStack.isEmpty else { return adjusted }
        return clipping(adjusted, to: window)
    }

    private static func clipping(_ timeline: ProjectTimeline, to window: TimeRange) -> ProjectTimeline {
        var copy = timeline
        copy.segments = timeline.segments.compactMap { segment in
            let start = max(segment.inPoint, window.start)
            let end = min(segment.outPoint, window.end)
            guard end - start > sliver else { return nil }
            return EditSegment(
                id: segment.id,
                sourceURL: segment.sourceURL,
                inPoint: start,
                outPoint: end
            )
        }
        return copy
    }

    /// Lossless Trim uses the trim column of the Preserve GOPs table. Other presets export the timeline as stored.
    private static func trimmed(
        _ timeline: ProjectTimeline,
        preset: ExportPreset,
        preserveGOPs: Bool,
        trimAsset: MediaAsset?,
        fps: Double
    ) -> ProjectTimeline {
        guard preset == .losslessTrim, let trimAsset else { return timeline }
        return timeline.applyingTrimBounds(asset: trimAsset, fps: fps, preserveGOPs: preserveGOPs)
    }

    private static func copyPlan(
        timeline: ProjectTimeline,
        outputPath: String,
        scratchDirectory: String,
        encode: [String]?
    ) throws -> ExportPlan {
        let inputs = sourcePaths(timeline)
        if timeline.segments.count == 1, encode == nil {
            try rejectSource(outputPath, sources: inputs)
            let segment = timeline.segments[0]
            let args = cutArguments(
                segment: segment,
                timeline: timeline,
                output: outputPath,
                format: programStreamMuxer(for: outputPath)
            )
            return ExportPlan(
                steps: [ExportStep(arguments: args, outputs: [outputPath], concatFile: nil)],
                warning: copyContainerWarning(outputPath: outputPath)
            )
        }

        if scratchDirectory.isEmpty { throw ExportError.missingScratchDirectory }
        var steps: [ExportStep] = []
        var lines = ["ffconcat version 1.0"]
        for (offset, segment) in timeline.segments.enumerated() {
            let piece = child(scratchDirectory, String(format: "seg-%02d.ts", offset))
            try rejectSource(piece, sources: inputs)
            let args = cutArguments(segment: segment, timeline: timeline, output: piece, format: "mpegts")
            steps.append(ExportStep(arguments: args, outputs: [piece], concatFile: nil))
            lines.append(concatLine(piece))
        }
        let listPath = child(scratchDirectory, "concat.ffconcat")
        try rejectSource(listPath, sources: inputs)
        let concat = ConcatFile(path: listPath, contents: lines.joined(separator: "\n") + "\n")

        if let encode {
            try rejectSource(outputPath, sources: inputs)
            var args = ["-nostdin", "-y", "-f", "concat", "-safe", "0", "-i", listPath]
            args += encode
            args.append(outputPath)
            steps.append(ExportStep(arguments: args, outputs: [outputPath], concatFile: concat))
            return ExportPlan(steps: steps, warning: nil)
        }

        try rejectSource(outputPath, sources: inputs)
        var join = ["-nostdin", "-y", "-f", "concat", "-safe", "0", "-i", listPath, "-map", "0", "-c", "copy"]
        join += outputRepair(
            timeline.fixTimecodeBreaks,
            preserveFrames: timeline.preserveFramesOnTimecodeBreaks
        )
        if let muxer = programStreamMuxer(for: outputPath) {
            join += ["-f", muxer]
        }
        join.append(outputPath)
        steps.append(ExportStep(arguments: join, outputs: [outputPath], concatFile: concat))
        return ExportPlan(steps: steps, warning: copyContainerWarning(outputPath: outputPath))
    }

    private static func transcodePlan(
        timeline: ProjectTimeline,
        outputPath: String,
        scratchDirectory: String,
        deinterlace: Bool
    ) throws -> ExportPlan {
        let inputs = sourcePaths(timeline)
        try rejectSource(outputPath, sources: inputs)
        let encode = encodeArguments(deinterlace: deinterlace)
        if timeline.segments.count == 1 {
            let segment = timeline.segments[0]
            var args = ["-nostdin", "-y"]
            args += inputRepair(timeline.fixTimecodeBreaks)
            args += ["-ss", timestamp(segment.inPoint), "-i", segment.sourceURL.path, "-t", timestamp(segment.duration)]
            args += streamMaps(timeline)
            args += encode
            args.append(outputPath)
            return ExportPlan(
                steps: [ExportStep(arguments: args, outputs: [outputPath], concatFile: nil)],
                warning: nil
            )
        }
        return try copyPlan(timeline: timeline, outputPath: outputPath, scratchDirectory: scratchDirectory, encode: encode)
    }

    private static func demuxPlan(
        timeline: ProjectTimeline,
        directory: String,
        streams: [MediaStream],
        scratchDirectory: String
    ) throws -> ExportPlan {
        let outputs = elementaryOutputs(streams: streams, selected: timeline.selectedStreamIndices, directory: directory)
        if outputs.isEmpty { throw ExportError.missingStreamInfo }
        let inputs = sourcePaths(timeline)
        for output in outputs {
            try rejectSource(output.path, sources: inputs)
        }

        if timeline.segments.count == 1 {
            let segment = timeline.segments[0]
            var args = ["-nostdin", "-y"]
            args += inputRepair(timeline.fixTimecodeBreaks)
            args += ["-ss", timestamp(segment.inPoint), "-i", segment.sourceURL.path, "-t", timestamp(segment.duration)]
            for output in outputs {
                args += ["-map", output.map, "-c", "copy", output.path]
            }
            return ExportPlan(
                steps: [ExportStep(arguments: args, outputs: outputs.map(\.path), concatFile: nil)],
                warning: nil
            )
        }

        let joined = try copyPlan(
            timeline: timeline,
            outputPath: child(scratchDirectory, "joined.ts"),
            scratchDirectory: scratchDirectory,
            encode: nil
        )
        guard let source = joined.steps.last?.outputs.first else { throw ExportError.missingScratchDirectory }
        var args = ["-nostdin", "-y", "-i", source]
        for output in outputs {
            args += ["-map", output.map, "-c", "copy", output.path]
        }
        var steps = joined.steps
        steps.append(ExportStep(arguments: args, outputs: outputs.map(\.path), concatFile: nil))
        return ExportPlan(steps: steps, warning: nil)
    }

    /// `.mpg` and `.mpeg` select FFmpeg's MPEG-1 `mpeg` muxer. `-f vob` writes an MPEG-2 program stream.
    private static func programStreamMuxer(for outputPath: String) -> String? {
        switch URL(fileURLWithPath: outputPath).pathExtension.lowercased() {
        case "mpg", "mpeg", "vob", "m2p":
            return "vob"
        default:
            return nil
        }
    }

    private static func cutArguments(segment: EditSegment, timeline: ProjectTimeline, output: String, format: String?) -> [String] {
        var args = ["-nostdin", "-y"]
        args += inputRepair(timeline.fixTimecodeBreaks)
        args += ["-ss", timestamp(segment.inPoint), "-i", segment.sourceURL.path, "-t", timestamp(segment.duration)]
        args += streamMaps(timeline)
        args += ["-c", "copy"]
        args += outputRepair(
            timeline.fixTimecodeBreaks,
            preserveFrames: timeline.preserveFramesOnTimecodeBreaks
        )
        if let format {
            args += ["-f", format]
        }
        args.append(output)
        return args
    }

    private static func streamMaps(_ timeline: ProjectTimeline) -> [String] {
        if timeline.selectedStreamIndices.isEmpty {
            return ["-map", "0:v", "-map", "0:a?"]
        }
        return timeline.selectedStreamIndices.sorted().flatMap { ["-map", "0:\($0)"] }
    }

    private static func encodeArguments(deinterlace: Bool) -> [String] {
        var args = ["-c:v", "hevc_videotoolbox", "-q:v", "65"]
        if deinterlace {
            args += ["-vf", "yadif=1"]
        }
        args += ["-c:a", "aac", "-b:a", "256k"]
        return args
    }

    private static func elementaryOutputs(
        streams: [MediaStream],
        selected: Set<Int>,
        directory: String
    ) -> [(map: String, path: String)] {
        let chosen = streams.filter { stream in
            let wanted = selected.isEmpty || selected.contains(stream.index)
            guard wanted else { return false }
            if selected.isEmpty {
                return stream.codecType == "video" || stream.codecType == "audio"
            }
            return true
        }
        var videoCount = 0
        var audioCount = 0
        return chosen.map { stream in
            let ext = elementaryExtension(codec: stream.codecName, type: stream.codecType)
            let name: String
            switch stream.codecType {
            case "video":
                videoCount += 1
                name = videoCount == 1 ? "video.\(ext)" : "video-\(videoCount).\(ext)"
            case "audio":
                audioCount += 1
                name = audioCount == 1 ? "audio.\(ext)" : "audio-\(audioCount).\(ext)"
            default:
                name = "stream-\(stream.index).\(ext)"
            }
            return ("0:\(stream.index)", child(directory, name))
        }
    }

    private static func elementaryExtension(codec: String?, type: String) -> String {
        switch codec {
        case "mpeg1video", "mpeg2video":
            return "m2v"
        case "h264":
            return "h264"
        case "hevc", "h265":
            return "h265"
        case "ac3", "eac3":
            return "ac3"
        case "mp2":
            return "mp2"
        case "mp3":
            return "mp3"
        case "aac":
            return "aac"
        case "dts":
            return "dts"
        case "pcm_dvd", "pcm_s16le", "pcm_s16be", "pcm_s24le":
            return "pcm"
        default:
            return type == "video" ? "m2v" : "bin"
        }
    }

    private static func inputRepair(_ enabled: Bool) -> [String] {
        guard enabled else { return [] }
        return ["-fflags", "+genpts+igndts", "-err_detect", "ignore_err"]
    }

    private static func outputRepair(_ enabled: Bool, preserveFrames: Bool) -> [String] {
        guard enabled else { return [] }
        var args = ["-avoid_negative_ts", "make_zero"]
        if preserveFrames {
            args += ["-fps_mode", "passthrough"]
        }
        return args
    }

    private static func validate(_ timeline: ProjectTimeline) throws {
        if timeline.segments.isEmpty { throw ExportError.emptyTimeline }
        if timeline.segments.contains(where: { $0.duration <= sliver }) {
            throw ExportError.invalidRange
        }
    }

    private static func sourcePaths(_ timeline: ProjectTimeline) -> [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for segment in timeline.segments {
            let key = standardized(segment.sourceURL.path)
            if seen.insert(key).inserted {
                paths.append(segment.sourceURL.path)
            }
        }
        return paths
    }

    private static func rejectSource(_ path: String, sources: [String]) throws {
        let output = standardized(path)
        if sources.contains(where: { standardized($0) == output }) {
            throw ExportError.overwritesSource(path)
        }
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func child(_ directory: String, _ name: String) -> String {
        URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name).path
    }

    /// Concat demuxer quoting. A quote ends the quoted path and is escaped on its own.
    static func concatLine(_ path: String) -> String {
        let quoted = path.replacingOccurrences(of: "'", with: "'\\''")
        return "file '\(quoted)'"
    }

    private static func timestamp(_ time: TimeInterval) -> String {
        let value: CVarArg = time < 0 ? 0.0 : time
        return String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), arguments: [value])
    }
}

private let sliver = 0.000_5
