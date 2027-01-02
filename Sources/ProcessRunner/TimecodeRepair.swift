import Foundation
import MediaCore

public enum TimecodeRepairMode: Equatable, Sendable {
    case preserveFrames
    case drop
}

public enum TimecodeRepair {
    /// `-r` value. NTSC and film rates stay exact fractions.
    public static func frameRateArgument(fps: Double) -> String {
        let known: [(Double, String)] = [
            (24_000.0 / 1_001.0, "24000/1001"),
            (30_000.0 / 1_001.0, "30000/1001"),
            (60_000.0 / 1_001.0, "60000/1001"),
            (24, "24"),
            (25, "25"),
            (30, "30"),
            (50, "50"),
            (60, "60"),
        ]
        if let match = known.first(where: { abs(fps - $0.0) < 0.02 }) {
            return match.1
        }
        return String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), arguments: [fps])
    }

    public static func audioContainer(codec: String?) -> (format: String, ext: String) {
        switch codec {
        case "mp2":
            return ("mp2", "mp2")
        case "mp3":
            return ("mp3", "mp3")
        default:
            return ("ac3", "ac3")
        }
    }

    public static func outputURL(cachesDirectory: URL, source: URL) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        let name = "\(base)-timecode-\(UUID().uuidString).mpg"
        return cachesDirectory.appendingPathComponent(name)
    }

    /// Last `00 00 01 BA` at or before `position`. MPEG program-stream pack start.
    public static func packStart(in data: Data, atOrBefore position: Int) -> Int? {
        guard !data.isEmpty else { return nil }
        let last = min(max(position, 0), data.count - 1)
        if last < 3 { return nil }
        var index = last
        while index >= 3 {
            if data[index - 3] == 0, data[index - 2] == 0, data[index - 1] == 1, data[index] == 0xBA {
                return index - 3
            }
            index -= 1
        }
        return nil
    }

    /// Demux elementary streams (timestamps fall away), then remux with regenerated PTS.
    /// Output is an MPEG-2 program stream (`-f vob`). No re-encode.
    public static func preservePlan(
        source: String,
        videoElementary: String,
        audioElementary: String?,
        output: String,
        frameRate: String
    ) -> ExportPlan {
        var steps: [ExportStep] = []
        steps.append(ExportStep(
            arguments: [
                "-nostdin", "-y", "-i", source,
                "-map", "0:v:0", "-c", "copy", "-f", "mpeg2video", videoElementary,
            ],
            outputs: [videoElementary]
        ))
        var remux = ["-nostdin", "-y", "-fflags", "+genpts", "-r", frameRate, "-i", videoElementary]
        if let audioElementary {
            steps.append(ExportStep(
                arguments: [
                    "-nostdin", "-y", "-i", source,
                    "-map", "0:a:0", "-c", "copy", "-f", TimecodeRepair.audioFormat(for: audioElementary), audioElementary,
                ],
                outputs: [audioElementary]
            ))
            remux += ["-i", audioElementary, "-map", "0:v", "-map", "1:a"]
        } else {
            remux += ["-map", "0:v"]
        }
        remux += ["-c", "copy", "-f", "vob", output]
        steps.append(ExportStep(arguments: remux, outputs: [output]))
        return ExportPlan(steps: steps, warning: nil)
    }

    /// Rebuild an elementary stream, dropping packets whose PTS is in `[from, until)`.
    /// `packets` are in file order and use positions inside `data`.
    public static func droppingPackets(
        data: Data,
        packets: [(pts: TimeInterval, position: Int64, size: Int64)],
        from: TimeInterval,
        until: TimeInterval
    ) -> Data {
        var kept = Data()
        for packet in packets {
            if packet.pts >= from - 0.000_5 && packet.pts < until - 0.000_5 { continue }
            let start = Int(packet.position)
            let end = start + Int(packet.size)
            guard start >= 0, end <= data.count, end > start else { continue }
            kept.append(data[start..<end])
        }
        return kept
    }

    /// Same range as `droppingPackets`, but a packet with no PTS stays.
    /// `packets` are in file order. Positions refer to `data`.
    public static func droppingVideoPackets(
        data: Data,
        packets: [(pts: TimeInterval?, position: Int64, size: Int64)],
        from: TimeInterval,
        until: TimeInterval
    ) -> Data {
        var kept = Data()
        for packet in packets {
            if let pts = packet.pts, pts >= from - 0.000_5, pts < until - 0.000_5 { continue }
            let start = Int(packet.position)
            let end = start + Int(packet.size)
            guard start >= 0, end <= data.count, end > start else { continue }
            kept.append(data[start..<end])
        }
        return kept
    }

    /// Copy `data`, skipping packets whose PTS is in `[from, until)`.
    /// Bytes that are not in `packets` stay, so a program stream keeps audio and pack headers.
    public static func omittingPackets(
        data: Data,
        packets: [(pts: TimeInterval?, position: Int64, size: Int64)],
        from: TimeInterval,
        until: TimeInterval
    ) -> Data {
        var removed: [(Int, Int)] = []
        for packet in packets {
            guard let pts = packet.pts, pts >= from - 0.000_5, pts < until - 0.000_5 else { continue }
            let start = Int(packet.position)
            let end = start + Int(packet.size)
            guard start >= 0, end <= data.count, end > start else { continue }
            removed.append((start, end))
        }
        removed.sort { $0.0 < $1.0 }
        var kept = Data()
        var cursor = 0
        for (start, end) in removed {
            if start > cursor {
                kept.append(data[cursor..<start])
            }
            cursor = max(cursor, end)
        }
        if cursor < data.count {
            kept.append(data[cursor..<data.count])
        }
        return kept
    }

    private static func audioFormat(for path: String) -> String {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "mp2":
            return "mp2"
        case "mp3":
            return "mp3"
        default:
            return "ac3"
        }
    }
}

public struct TimecodeRepairer: Sendable {
    public var ffmpeg: URL
    public var ffprobe: URL

    public init(ffmpeg: URL, ffprobe: URL) {
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
    }

    /// Lossless working copy. The source file is only read.
    public func repair(
        source: URL,
        mode: TimecodeRepairMode,
        frameRate: String,
        hasAudio: Bool,
        audioCodec: String?,
        cachesDirectory: URL
    ) async throws -> URL {
        let output = TimecodeRepair.outputURL(cachesDirectory: cachesDirectory, source: source)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mse-tc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        switch mode {
        case .preserveFrames:
            try await preserve(source: source, output: output, scratch: scratch, frameRate: frameRate, hasAudio: hasAudio, audioCodec: audioCodec)
        case .drop:
            try await drop(source: source, output: output, scratch: scratch, frameRate: frameRate, hasAudio: hasAudio, audioCodec: audioCodec)
        }
        return output
    }

    private func preserve(
        source: URL,
        output: URL,
        scratch: URL,
        frameRate: String,
        hasAudio: Bool,
        audioCodec: String?
    ) async throws {
        let audio = hasAudio ? scratch.appendingPathComponent("a.\(TimecodeRepair.audioContainer(codec: audioCodec).ext)") : nil
        let plan = TimecodeRepair.preservePlan(
            source: source.path,
            videoElementary: scratch.appendingPathComponent("v.m2v").path,
            audioElementary: audio?.path,
            output: output.path,
            frameRate: frameRate
        )
        try await FFmpegRunner(executable: ffmpeg).run(plan: plan, totalDuration: 1)
    }

    private func drop(
        source: URL,
        output: URL,
        scratch: URL,
        frameRate: String,
        hasAudio: Bool,
        audioCodec: String?
    ) async throws {
        let videoText = try await probe([
            "-v", "quiet", "-select_streams", "v:0",
            "-show_entries", "packet=pts_time,pos,flags",
            "-of", "csv=p=0", source.path,
        ])
        let videoPackets = ProbeDecode.packets(from: videoText)
        // An empty interval (no later keyframe with a pts) has nothing to remove.
        // Splitting the program stream there drops pictures the range does not name.
        let drops = ProbeDecode.gopDrops(packets: videoPackets).filter {
            $0.nextKeyframePTS > $0.firstDroppedPTS + 0.000_5
        }
        if drops.isEmpty {
            try await preserve(source: source, output: output, scratch: scratch, frameRate: frameRate, hasAudio: hasAudio, audioCodec: audioCodec)
            return
        }
        let data = try Data(contentsOf: source)
        var splits: [(pack: Int, drop: ProbeDecode.GOPDrop)] = []
        for drop in drops {
            let position = Int(drop.packetPosition)
            guard let pack = TimecodeRepair.packStart(in: data, atOrBefore: position), pack > 0 else { continue }
            if splits.contains(where: { $0.pack == pack }) { continue }
            splits.append((pack, drop))
        }
        splits.sort { $0.pack < $1.pack }
        if splits.isEmpty {
            try await preserve(source: source, output: output, scratch: scratch, frameRate: frameRate, hasAudio: hasAudio, audioCodec: audioCodec)
            return
        }
        var edges = [0]
        var pieceDrops: [ProbeDecode.GOPDrop?] = [nil]
        for split in splits {
            edges.append(split.pack)
            pieceDrops.append(split.drop)
        }
        edges.append(data.count)
        let container = TimecodeRepair.audioContainer(codec: audioCodec)
        var videoParts: [URL] = []
        var audioParts: [URL] = []
        for index in 0..<(edges.count - 1) {
            let slice = data[edges[index]..<edges[index + 1]]
            let piece = scratch.appendingPathComponent(String(format: "piece-%02d.mpg", index))
            try slice.write(to: piece)
            if let drop = pieceDrops[index] {
                try await stripBrokenVideo(piece: piece, drop: drop)
            }
            let video = scratch.appendingPathComponent(String(format: "v-%02d.m2v", index))
            let plan = ExportPlan(steps: [
                ExportStep(
                    arguments: [
                        "-nostdin", "-y", "-i", piece.path,
                        "-map", "0:v:0", "-c", "copy", "-f", "mpeg2video", video.path,
                    ],
                    outputs: [video.path]
                ),
            ], warning: nil)
            try await FFmpegRunner(executable: ffmpeg).run(plan: plan, totalDuration: 1)
            videoParts.append(video)
            guard hasAudio else { continue }
            let audio = scratch.appendingPathComponent(String(format: "a-%02d.\(container.ext)", index))
            let audioPlan = ExportPlan(steps: [
                ExportStep(
                    arguments: [
                        "-nostdin", "-y", "-i", piece.path,
                        "-map", "0:a:0", "-c", "copy", "-f", container.format, audio.path,
                    ],
                    outputs: [audio.path]
                ),
            ], warning: nil)
            try await FFmpegRunner(executable: ffmpeg).run(plan: audioPlan, totalDuration: 1)
            var audioFile = audio
            if let drop = pieceDrops[index] {
                audioFile = try await cutAudio(
                    file: audio,
                    piece: piece,
                    drop: drop,
                    scratch: scratch,
                    index: index
                )
            }
            audioParts.append(audioFile)
        }
        let videoCat = scratch.appendingPathComponent("v.m2v")
        try concatenate(videoParts, to: videoCat)
        let audioCat: URL?
        if hasAudio {
            let joined = scratch.appendingPathComponent("a.\(container.ext)")
            try concatenate(audioParts, to: joined)
            audioCat = joined
        } else {
            audioCat = nil
        }
        let remux = TimecodeRepair.preservePlan(
            source: source.path,
            videoElementary: videoCat.path,
            audioElementary: audioCat?.path,
            output: output.path,
            frameRate: frameRate
        )
        // The elementary streams already exist. Run only the remux step.
        let last = ExportPlan(steps: [remux.steps[remux.steps.count - 1]], warning: nil)
        try await FFmpegRunner(executable: ffmpeg).run(plan: last, totalDuration: 1)
    }

    /// Remove video PES in the broken GOP. ffprobe writes `pts_time,size,pos`.
    private func stripBrokenVideo(piece: URL, drop: ProbeDecode.GOPDrop) async throws {
        let text = try await probe([
            "-v", "quiet", "-select_streams", "v:0",
            "-show_entries", "packet=pts_time,size,pos",
            "-of", "csv=p=0", piece.path,
        ])
        var rows: [(pts: TimeInterval?, position: Int64, size: Int64)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count >= 3, let size = Int64(parts[1]), let position = Int64(parts[2]), size > 0 else { continue }
            let pts = Double(parts[0])
            let time = (pts?.isFinite == true) ? pts : nil
            rows.append((pts: time, position: position, size: size))
        }
        let data = try Data(contentsOf: piece)
        let cut = TimecodeRepair.omittingPackets(
            data: data,
            packets: rows,
            from: drop.firstDroppedPTS,
            until: drop.nextKeyframePTS
        )
        if cut.isEmpty || cut.count == data.count { return }
        try cut.write(to: piece)
    }

    private func cutAudio(
        file: URL,
        piece: URL,
        drop: ProbeDecode.GOPDrop,
        scratch: URL,
        index: Int
    ) async throws -> URL {
        let pieceAudio = ProbeDecode.packets(from: try await probe([
            "-v", "quiet", "-select_streams", "a:0",
            "-show_entries", "packet=pts_time",
            "-of", "csv=p=0", piece.path,
        ]))
        // ffprobe CSV always emits pts_time,size,pos. ProbeDecode.packets reads
        // column 2 as position, which would swap size and pos and cut mid-packet.
        let text = try await probe([
            "-v", "quiet",
            "-show_entries", "packet=pts_time,size,pos",
            "-of", "csv=p=0", file.path,
        ])
        var elementary: [(position: Int64, size: Int64)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count >= 3, let size = Int64(parts[1]), let position = Int64(parts[2]), size > 0 else { continue }
            elementary.append((position: position, size: size))
        }
        let count = min(pieceAudio.count, elementary.count)
        guard count > 0 else { return file }
        var rows: [(pts: TimeInterval, position: Int64, size: Int64)] = []
        for offset in 0..<count {
            let packet = elementary[offset]
            rows.append((pts: pieceAudio[offset].pts, position: packet.position, size: packet.size))
        }
        let data = try Data(contentsOf: file)
        let cut = TimecodeRepair.droppingPackets(
            data: data,
            packets: rows,
            from: drop.firstDroppedPTS,
            until: drop.nextKeyframePTS
        )
        if cut.isEmpty { return file }
        let ext = file.pathExtension.isEmpty ? "" : ".\(file.pathExtension)"
        let url = scratch.appendingPathComponent(String(format: "a-cut-%02d\(ext)", index))
        try cut.write(to: url)
        return url
    }

    private func concatenate(_ parts: [URL], to destination: URL) throws {
        var data = Data()
        for part in parts {
            data.append(try Data(contentsOf: part))
        }
        try data.write(to: destination)
    }

    private func probe(_ arguments: [String]) async throws -> String {
        let box = ProcessBox()
        let output = try await box.run(executable: ffprobe, arguments: arguments)
        if output.status != 0 {
            throw ProbeError.failed(status: output.status, message: output.stderr)
        }
        return output.stdout
    }
}
