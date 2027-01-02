import XCTest
import MediaCore
@testable import ProcessRunner

final class TimecodeRepairTests: XCTestCase {
    func testPreservePlanRemuxesElementaryStreams() {
        let plan = TimecodeRepair.preservePlan(
            source: "/in.mpg",
            videoElementary: "/tmp/v.m2v",
            audioElementary: "/tmp/a.ac3",
            output: "/out.mpg",
            frameRate: "30000/1001"
        )
        XCTAssertEqual(plan.steps.count, 3)
        XCTAssertEqual(
            plan.steps[0].arguments,
            ["-nostdin", "-y", "-i", "/in.mpg", "-map", "0:v:0", "-c", "copy", "-f", "mpeg2video", "/tmp/v.m2v"]
        )
        XCTAssertEqual(
            plan.steps[1].arguments,
            ["-nostdin", "-y", "-i", "/in.mpg", "-map", "0:a:0", "-c", "copy", "-f", "ac3", "/tmp/a.ac3"]
        )
        XCTAssertEqual(
            plan.steps[2].arguments,
            [
                "-nostdin", "-y", "-fflags", "+genpts", "-r", "30000/1001",
                "-i", "/tmp/v.m2v", "-i", "/tmp/a.ac3",
                "-map", "0:v", "-map", "1:a", "-c", "copy", "-f", "vob", "/out.mpg",
            ]
        )
        XCTAssertFalse(plan.steps[2].arguments.contains("+genpts+igndts"))
        XCTAssertEqual(TimecodeRepair.frameRateArgument(fps: 30_000.0 / 1_001.0), "30000/1001")
        XCTAssertEqual(TimecodeRepair.frameRateArgument(fps: 25), "25")
    }

    func testBreakScanLabelsVideoAndAudio() {
        let video = """
        0.000,100,K__
        0.040,200,__
        2.040,300,__
        """
        let audio = """
        0.000,80
        0.032,120
        2.032,160
        """
        let videoBreaks = ProbeDecode.timecodeBreaks(from: video, stream: .video)
        let audioBreaks = ProbeDecode.timecodeBreaks(from: audio, stream: .audio)
        XCTAssertEqual(videoBreaks.count, 1)
        XCTAssertEqual(videoBreaks[0].stream, .video)
        XCTAssertEqual(videoBreaks[0].nextPacketPosition, 300)
        XCTAssertEqual(audioBreaks[0].stream, .audio)
        let backward = """
        5.000,100,K__
        3.500,200,__
        """
        let backwardBreaks = ProbeDecode.timecodeBreaks(from: backward, stream: .video)
        XCTAssertEqual(backwardBreaks.count, 1)
        XCTAssertEqual(backwardBreaks[0].previousPTS, 5, accuracy: 0.0001)
        XCTAssertEqual(backwardBreaks[0].nextPTS, 3.5, accuracy: 0.0001)
        let packets = ProbeDecode.packets(from: video)
        let drops = ProbeDecode.gopDrops(packets: packets)
        XCTAssertEqual(drops.count, 1)
        XCTAssertEqual(drops[0].packetPosition, 300)
        XCTAssertEqual(drops[0].firstDroppedPTS, 2.040, accuracy: 0.0001)
    }

    func testPackStartFindsTheLastPackHeader() {
        var data = Data(repeating: 0, count: 64)
        data[8] = 0
        data[9] = 0
        data[10] = 1
        data[11] = 0xBA
        data[40] = 0
        data[41] = 0
        data[42] = 1
        data[43] = 0xBA
        XCTAssertEqual(TimecodeRepair.packStart(in: data, atOrBefore: 50), 40)
        XCTAssertEqual(TimecodeRepair.packStart(in: data, atOrBefore: 20), 8)
        XCTAssertNil(TimecodeRepair.packStart(in: Data([0, 1, 2]), atOrBefore: 2))
    }

    func testDropSplicesAudioPacketsInTheBrokenGOP() {
        let data = Data([10, 11, 12, 13, 14, 15, 16, 17])
        let kept = TimecodeRepair.droppingPackets(
            data: data,
            packets: [
                (pts: 0.0, position: 0, size: 2),
                (pts: 1.0, position: 2, size: 3),
                (pts: 2.0, position: 5, size: 3),
            ],
            from: 1.0,
            until: 2.0
        )
        XCTAssertEqual([UInt8](kept), [10, 11, 15, 16, 17])
    }

    func testDropKeepsUntimedVideoPacketsAndRemovesTheBrokenRange() {
        let data = Data([0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
        let kept = TimecodeRepair.droppingVideoPackets(
            data: data,
            packets: [
                (pts: 0.0, position: 0, size: 2),
                (pts: nil, position: 2, size: 2),
                (pts: 1.5, position: 4, size: 2),
                (pts: 3.0, position: 6, size: 4),
            ],
            from: 1.0,
            until: 2.0
        )
        XCTAssertEqual([UInt8](kept), [0, 1, 2, 3, 6, 7, 8, 9])
    }

    func testOmittingPacketsLeavesAudioAndPackBytes() {
        let data = Data([9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
        let kept = TimecodeRepair.omittingPackets(
            data: data,
            packets: [
                (pts: 0.0, position: 2, size: 2),
                (pts: 1.5, position: 6, size: 2),
            ],
            from: 1.0,
            until: 2.0
        )
        XCTAssertEqual([UInt8](kept), [9, 8, 7, 6, 5, 4, 1, 0])
    }

    func testExportedDurationMatchesTheTrimmedTimeline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mse-gop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mpg")
        try await Self.ffmpeg([
            "-y", "-f", "lavfi", "-i", "testsrc=duration=10:size=160x120:rate=25",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=10",
            "-c:v", "mpeg2video", "-g", "12", "-bf", "2", "-b:v", "200k",
            "-c:a", "ac3", "-b:a", "64k", "-f", "vob", source.path,
        ])
        let probed = try await FFprobeService(executable: Self.ffprobe).probe(path: source.path)
        let fps = probed.streams.first { $0.codecType == "video" }?.frameRate ?? 25
        let tolerance = max(1.0 / fps, 0.04)
        // `-g 12` at 25 fps is one GOP. Display keyframes are that far apart.
        // A shifted index (DTS from `-skip_frame nokey`) leaves gaps of ~0.84 s.
        let gop = 12.0 / fps
        let gaps = zip(probed.keyframes, probed.keyframes.dropFirst()).map { $1 - $0 }
        XCTAssertFalse(gaps.isEmpty, "keyframe index is empty")
        XCTAssertTrue(gaps.allSatisfy { abs($0 - gop) <= 0.08 }, "keyframe gaps \(gaps)")

        let whole = ProjectTimeline.whole(url: source, duration: probed.duration ?? 10)
        let interiorEnd = min(8.0, (probed.duration ?? 10) - 0.5)
        let interior = ProjectTimeline(segments: [
            EditSegment(sourceURL: source, inPoint: 0, outPoint: interiorEnd),
        ])
        for preserve in [false, true] {
            for (label, timeline) in [("whole", whole), ("interior", interior)] {
                let trimmed = timeline.applyingTrimBounds(asset: probed, fps: fps, preserveGOPs: preserve)
                if label == "whole" {
                    XCTAssertEqual(
                        trimmed.duration,
                        timeline.duration,
                        accuracy: tolerance,
                        "preserveGOPs=\(preserve) dropped the final GOP"
                    )
                }
                let output = root.appendingPathComponent("out-\(label)-\(preserve).mpg")
                let plan = try CommandBuilder.plan(
                    timeline: timeline,
                    preset: .losslessTrim,
                    outputPath: output.path,
                    preserveGOPs: preserve,
                    trimAsset: probed,
                    fps: fps
                )
                XCTAssertTrue(plan.steps[0].arguments.contains("vob"), label)
                try await FFmpegRunner(executable: Self.ffmpeg).run(plan: plan, totalDuration: trimmed.duration)
                // VOB `format.duration` is a system-clock estimate. A mid-GOP copy
                // reports ~9.376 s when the video spans ~9.48 s. Compare the decoded span.
                let duration = try await Self.videoContentDuration(output, fps: fps)
                XCTAssertEqual(duration, trimmed.duration, accuracy: tolerance, "\(label) preserveGOPs=\(preserve)")
            }
        }
    }

    func testRepairDetectsBreaksAndRewritesTimestamps() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mse-tc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mpg")
        try await Self.ffmpeg([
            "-y", "-f", "lavfi", "-i", "testsrc=duration=10:size=160x120:rate=25",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=10",
            "-c:v", "mpeg2video", "-g", "12", "-bf", "2", "-b:v", "200k",
            "-c:a", "ac3", "-b:a", "64k", "-f", "vob", source.path,
        ])
        let broken = root.appendingPathComponent("broken.mpg")
        try await Self.spliceMidGOP(source, to: broken)
        let original = try Data(contentsOf: broken)

        let breaks = try await FFprobeService(executable: Self.ffprobe).scanTimecodeBreaks(path: broken.path)
        XCTAssertTrue(breaks.contains { $0.stream == .video })
        XCTAssertTrue(breaks.contains { $0.stream == .audio })
        let videoPackets = ProbeDecode.packets(from: try await Self.packetDump(broken, video: true))
        let beforeFrames = try await Self.videoFrameCount(broken)
        XCTAssertGreaterThan(beforeFrames, 10)
        let expectedDrop = Self.droppedVideoCount(videoPackets)
        XCTAssertGreaterThan(expectedDrop, 0)

        let repairer = TimecodeRepairer(ffmpeg: Self.ffmpeg, ffprobe: Self.ffprobe)
        let preserved = try await repairer.repair(
            source: broken,
            mode: .preserveFrames,
            frameRate: "25",
            hasAudio: true,
            audioCodec: "ac3",
            cachesDirectory: root
        )
        let preservedPackets = ProbeDecode.packets(from: try await Self.packetDump(preserved, video: true))
        let preservedFrames = try await Self.videoFrameCount(preserved)
        XCTAssertEqual(preservedFrames, beforeFrames)
        XCTAssertTrue(Self.isMonotonic(preservedPackets))
        XCTAssertEqual(try Data(contentsOf: broken), original)

        let dropped = try await repairer.repair(
            source: broken,
            mode: .drop,
            frameRate: "25",
            hasAudio: true,
            audioCodec: "ac3",
            cachesDirectory: root
        )
        let droppedPackets = ProbeDecode.packets(from: try await Self.packetDump(dropped, video: true))
        let droppedFrames = try await Self.videoFrameCount(dropped)
        let preservedAudio = ProbeDecode.packets(from: try await Self.packetDump(preserved, video: false))
        let droppedAudio = ProbeDecode.packets(from: try await Self.packetDump(dropped, video: false))
        XCTAssertGreaterThan(droppedAudio.count, 0)
        XCTAssertLessThanOrEqual(droppedAudio.count, preservedAudio.count)
        XCTAssertLessThan(droppedAudio.count, 300)
        XCTAssertEqual(
            droppedPackets.count,
            preservedPackets.count - expectedDrop,
            "dropPackets=\(droppedPackets.count) preservedPackets=\(preservedPackets.count) expectedDrop=\(expectedDrop) dropFrames=\(droppedFrames) preservedFrames=\(preservedFrames)"
        )
        XCTAssertTrue(Self.isMonotonic(droppedPackets))
        XCTAssertEqual(try Data(contentsOf: broken), original)
    }

    func testKeyframeTimesKeepAFlagFirstFrameRowAndNoticeMissingPacketPTS() {
        let frames = """
        1,0.540000,
        1,1.620000,
        0,1.700000,
        """
        XCTAssertEqual(ProbeDecode.keyframeTimes(from: frames), [0.54, 1.62])
        let packets = """
        0.540000,K__
        N/A,K__
        6.540000,K__
        """
        XCTAssertEqual(ProbeDecode.keyframeTimes(from: packets), [0.54, 6.54])
        XCTAssertTrue(ProbeDecode.keyframeRowsLackTimestamps(packets))
        XCTAssertFalse(ProbeDecode.keyframeRowsLackTimestamps("0.000,K__\n0.500,K__\n"))
    }

    private static var ffmpeg: URL { URL(fileURLWithPath: "/usr/bin/ffmpeg") }
    private static var ffprobe: URL { URL(fileURLWithPath: "/usr/bin/ffprobe") }

    private static func ffmpeg(_ arguments: [String]) async throws {
        let box = ProcessBox()
        let output = try await box.run(executable: ffmpeg, arguments: arguments)
        if output.status != 0 {
            XCTFail(output.stderr)
            throw ProbeError.failed(status: output.status, message: output.stderr)
        }
    }

    /// Byte-splice on a pack boundary inside a GOP. `-c copy` seeks land on a keyframe, so Drop would remove nothing.
    private static func spliceMidGOP(_ source: URL, to broken: URL) async throws {
        let packets = ProbeDecode.packets(from: try await packetDump(source, video: true))
        guard let headIndex = packets.lastIndex(where: { $0.pts < 4 }),
              packets.index(after: headIndex) < packets.endIndex else {
            XCTFail("no early packet to end the head")
            throw ProbeError.invalidOutput
        }
        let head = packets[headIndex]
        let after = packets[packets.index(after: headIndex)]
        guard let tailIndex = packets.firstIndex(where: {
            !$0.keyframe && $0.pts > head.pts + 2 && $0.position != nil
        }), packets[tailIndex...].contains(where: \.keyframe) else {
            XCTFail("no mid-GOP packet with a later keyframe")
            throw ProbeError.invalidOutput
        }
        guard let afterPosition = after.position, let tailPosition = packets[tailIndex].position else {
            XCTFail("missing packet position")
            throw ProbeError.invalidOutput
        }
        let data = try Data(contentsOf: source)
        guard let cut = TimecodeRepair.packStart(in: data, atOrBefore: Int(afterPosition)),
              let tailPack = TimecodeRepair.packStart(in: data, atOrBefore: Int(tailPosition)),
              cut > 0, tailPack > cut else {
            XCTFail("pack boundary missing")
            throw ProbeError.invalidOutput
        }
        var bytes = Data(data.prefix(cut))
        bytes.append(data.suffix(from: tailPack))
        try bytes.write(to: broken)
    }

    /// Decoded video span. Last packet PTS in stream order, plus one frame.
    /// VOB `format.duration` is not this number.
    private static func videoContentDuration(_ url: URL, fps: Double) async throws -> TimeInterval {
        let box = ProcessBox()
        let output = try await box.run(
            executable: ffprobe,
            arguments: [
                "-v", "error", "-fflags", "+genpts", "-select_streams", "v:0",
                "-show_entries", "packet=pts_time", "-of", "csv=p=0", url.path,
            ]
        )
        if output.status != 0 {
            throw ProbeError.failed(status: output.status, message: output.stderr)
        }
        let times = output.stdout.split(whereSeparator: \.isNewline).compactMap { line -> Double? in
            let field = line.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
            guard field != "N/A", let value = Double(field), value.isFinite else { return nil }
            return value
        }
        guard let first = times.first, let last = times.last, fps > 1 else { throw ProbeError.invalidOutput }
        return last - first + (1.0 / fps)
    }

    private static func videoFrameCount(_ url: URL) async throws -> Int {
        let box = ProcessBox()
        let output = try await box.run(
            executable: ffprobe,
            arguments: [
                "-v", "error", "-select_streams", "v:0", "-count_frames",
                "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", url.path,
            ]
        )
        if output.status != 0 {
            throw ProbeError.failed(status: output.status, message: output.stderr)
        }
        let field = output.stdout.split(whereSeparator: { $0 == "," || $0.isNewline }).first.map(String.init) ?? ""
        guard let count = Int(field.trimmingCharacters(in: .whitespaces)), count > 0 else {
            throw ProbeError.invalidOutput
        }
        return count
    }

    private static func packetDump(_ url: URL, video: Bool) async throws -> String {
        let box = ProcessBox()
        let output = try await box.run(
            executable: ffprobe,
            arguments: [
                "-v", "quiet", "-select_streams", video ? "v:0" : "a:0",
                "-show_entries", "packet=pts_time,pos,flags",
                "-of", "csv=p=0", url.path,
            ]
        )
        if output.status != 0 {
            throw ProbeError.failed(status: output.status, message: output.stderr)
        }
        return output.stdout
    }

    private static func droppedVideoCount(_ packets: [ProbeDecode.ProbePacket]) -> Int {
        ProbeDecode.gopDrops(packets: packets).reduce(0) { count, drop in
            count + packets.filter { $0.pts >= drop.firstDroppedPTS - 0.000_5 && $0.pts < drop.nextKeyframePTS - 0.000_5 }.count
        }
    }

    private static func isMonotonic(_ packets: [ProbeDecode.ProbePacket]) -> Bool {
        var previous: TimeInterval?
        for packet in packets {
            if let previous, abs(packet.pts - previous) >= 1.0 { return false }
            previous = packet.pts
        }
        return packets.count > 1
    }
}
