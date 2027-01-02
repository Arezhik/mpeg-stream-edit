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
        let timeline = ProjectTimeline.whole(url: source, duration: probed.duration ?? 10)
        for preserve in [false, true] {
            let trimmed = timeline.applyingTrimBounds(asset: probed, fps: fps, preserveGOPs: preserve)
            let output = root.appendingPathComponent("out-\(preserve).mpg")
            let plan = try CommandBuilder.plan(
                timeline: timeline,
                preset: .losslessTrim,
                outputPath: output.path,
                preserveGOPs: preserve,
                trimAsset: probed,
                fps: fps
            )
            XCTAssertTrue(plan.steps[0].arguments.contains("vob"))
            try await FFmpegRunner(executable: Self.ffmpeg).run(plan: plan, totalDuration: trimmed.duration)
            let exported = try await FFprobeService(executable: Self.ffprobe).probe(path: output.path)
            let duration = try XCTUnwrap(exported.duration)
            // Stream copy finishes on a packet boundary, so the container can sit
            // about one video frame, plus a few milliseconds of 90 kHz rounding, past the keyframe span.
            let tolerance = max(1.0 / fps, 0.04) + 0.015
            XCTAssertEqual(duration, trimmed.duration, accuracy: tolerance, "preserveGOPs=\(preserve)")
        }
    }

    func testRepairDetectsBreaksAndRewritesTimestamps() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mse-tc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mpg")
        try await Self.ffmpeg([
            "-y", "-f", "lavfi", "-i", "testsrc=duration=12:size=160x120:rate=25",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=12",
            "-c:v", "mpeg2video", "-g", "15", "-bf", "2", "-b:v", "250k",
            "-c:a", "ac3", "-b:a", "64k", "-f", "vob", source.path,
        ])
        let head = root.appendingPathComponent("head.mpg")
        let tail = root.appendingPathComponent("tail.mpg")
        try await Self.ffmpeg(["-y", "-ss", "0", "-t", "4", "-i", source.path, "-c", "copy", "-copyts", "-f", "vob", head.path])
        try await Self.ffmpeg(["-y", "-ss", "8", "-i", source.path, "-c", "copy", "-copyts", "-f", "vob", tail.path])
        let broken = root.appendingPathComponent("broken.mpg")
        var bytes = try Data(contentsOf: head)
        bytes.append(try Data(contentsOf: tail))
        try bytes.write(to: broken)
        let original = try Data(contentsOf: broken)

        let breaks = try await FFprobeService(executable: Self.ffprobe).scanTimecodeBreaks(path: broken.path)
        XCTAssertTrue(breaks.contains { $0.stream == .video })
        XCTAssertTrue(breaks.contains { $0.stream == .audio })
        let videoPackets = ProbeDecode.packets(from: try await Self.packetDump(broken, video: true))
        let before = videoPackets.count
        XCTAssertGreaterThan(before, 10)
        let expectedDrop = Self.droppedVideoCount(videoPackets)
        // `-c copy` starts the tail on a keyframe. That key packet's pts_time is often N/A,
        // so the timestamped break is not a removable mid-GOP span.
        XCTAssertEqual(expectedDrop, 0)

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
        // `+genpts` stamps packets that had no pts_time, so the timestamped count can grow.
        XCTAssertGreaterThanOrEqual(preservedPackets.count, before)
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
        XCTAssertEqual(droppedPackets.count, preservedPackets.count - expectedDrop)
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
