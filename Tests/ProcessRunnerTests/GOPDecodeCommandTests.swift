import XCTest
import MediaCore
@testable import ProcessRunner

/// Argument list, padding, showinfo PTS, and a synthetic ffmpeg decode.
///
/// ffmpeg 7.1 with `-copyts` (verified on a 30 fps MPEG-2 clip):
/// input `-ss` is seconds from the start of the file, output `-ss` is original PTS,
/// and output `-t` is a duration on that original clock. Seeking the input only one
/// frame early still lands on the next keyframe, so the input seek is one second
/// earlier (`inputPreroll`) and the output `-ss`/`-t` keep the padded window.
/// `showinfo` runs before that output trim, so raw frames line up with the
/// `pts_time` values inside `[trimOffset, trimOffset + duration)`.
final class GOPDecodeCommandTests: XCTestCase {
    func testProgressiveCommandCopiesTimestampsAndUsesShowinfo() {
        let start = 2.0
        let end = 3.0
        let fps = 30.0
        let frame = 1.0 / fps
        let paddedStart = start - frame
        let paddedEnd = end + frame
        let seek = max(0, paddedStart - GOPDecodeCommand.inputPreroll)
        let args = GOPDecodeCommand.arguments(
            filePath: "/tmp/clip.mpg",
            windowStart: start,
            windowEnd: end,
            fps: fps,
            isInterlaced: false,
            demuxerStartTime: 0
        )
        XCTAssertEqual(args, [
            "-hide_banner", "-nostdin",
            "-ss", stamp(seek),
            "-i", "/tmp/clip.mpg",
            "-ss", stamp(paddedStart),
            "-t", stamp(paddedEnd - paddedStart),
            "-copyts",
            "-map", "0:v:0",
            "-vf", "showinfo",
            "-pix_fmt", "bgr0",
            "-f", "rawvideo",
            "pipe:1",
        ])
        XCTAssertFalse(args.contains("/bin/sh"))
        XCTAssertFalse(args.contains("-c"))
    }

    func testInterlacedCommandInsertsBwdifBeforeShowinfo() {
        let args = GOPDecodeCommand.arguments(
            filePath: "/tmp/clip.mpg",
            windowStart: 1,
            windowEnd: 2,
            fps: 25,
            isInterlaced: true,
            demuxerStartTime: 0
        )
        XCTAssertEqual(args[args.firstIndex(of: "-vf")! + 1], "bwdif=mode=send_frame,showinfo")
        XCTAssertTrue(args.contains("-copyts"))
    }

    func testPaddingClampsTheStartAtZeroAndKeepsOneFrameOnEachSide() {
        let window = GOPDecodeCommand.paddedWindow(start: 0, end: 0.5, fps: 30, demuxerStartTime: 0)
        let frame = 1.0 / 30.0
        XCTAssertEqual(window.paddedStart, 0, accuracy: 1e-9)
        XCTAssertEqual(window.requestedStart, 0, accuracy: 1e-9)
        XCTAssertEqual(window.requestedEnd, 0.5, accuracy: 1e-9)
        XCTAssertEqual(window.paddedEnd, 0.5 + frame, accuracy: 1e-9)
        XCTAssertEqual(window.seekPrerollStart, 0, accuracy: 1e-9)
        XCTAssertEqual(window.trimOffset, 0, accuracy: 1e-9)
        XCTAssertEqual(window.paddedWindowDuration, 0.5 + frame, accuracy: 1e-9)
    }

    func testDemuxerStartPutsOnlyTheOutputSeekOnTheOriginalPTSClock() {
        let frame = 1.0 / 30.0
        let window = GOPDecodeCommand.paddedWindow(start: 1, end: 2, fps: 30, demuxerStartTime: 10)
        XCTAssertEqual(window.paddedStart, 1 - frame, accuracy: 1e-9)
        XCTAssertEqual(window.seekPrerollStart, 0, accuracy: 1e-9)
        XCTAssertEqual(window.trimOffset, 10 + (1 - frame), accuracy: 1e-9)
        XCTAssertEqual(window.paddedWindowDuration, (2 + frame) - (1 - frame), accuracy: 1e-9)
        let args = GOPDecodeCommand.arguments(
            filePath: "/tmp/clip.ts",
            windowStart: 1,
            windowEnd: 2,
            fps: 30,
            isInterlaced: false,
            demuxerStartTime: 10
        )
        XCTAssertEqual(args.count > 3 ? args[3] : "", stamp(window.seekPrerollStart))
        XCTAssertEqual(args.count > 7 ? args[7] : "", stamp(window.trimOffset))
        XCTAssertEqual(args.count > 9 ? args[9] : "", stamp(window.paddedWindowDuration))
    }

    func testShowinfoParserReadsPTSTime() {
        let stderr = """
        [Parsed_showinfo_0 @ 0x1] n:   0 pts:  5400 pts_time:1.500000 duration:   3000 duration_time:0.033333 fmt:bgr0
        noise pts_time:not-a-number
        [Parsed_showinfo_0 @ 0x1] n:   1 pts:  8400 pts_time:1.533333 duration:   3000 duration_time:0.033333 fmt:bgr0
        """
        let times = GOPDecodeCommand.showinfoPTS(from: stderr)
        XCTAssertEqual(times.count, 2)
        XCTAssertEqual(times.count > 0 ? times[0] : -1, 1.5, accuracy: 1e-6)
        XCTAssertEqual(times.count > 1 ? times[1] : -1, 1.533333, accuracy: 1e-6)
    }

    func testReconcileSubtractsDemuxerStartTheWayKeyframesAreRebased() {
        let source = GOPDecodeCommand.reconcile(ptsTimes: [10, 10.5, 11], demuxerStartTime: 10)
        XCTAssertEqual(source.count, 3)
        XCTAssertEqual(source.count > 0 ? source[0] : -1, 0, accuracy: 1e-9)
        XCTAssertEqual(source.count > 1 ? source[1] : -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(source.count > 2 ? source[2] : -1, 1, accuracy: 1e-9)
        XCTAssertEqual(GOPDecodeCommand.reconcile(ptsTimes: [0, 0.5], demuxerStartTime: 10), [0, 0.5])
        XCTAssertEqual(GOPDecodeCommand.reconcile(ptsTimes: [1.5, 2], demuxerStartTime: 0), [1.5, 2])
    }

    func testTrimDropsTheOneFramePadOnEachSide() {
        let frame = 1.0 / 30.0
        let start = 1.0
        let end = 2.0
        let samples = [
            start - frame,
            start,
            start + frame,
            end - frame,
            end,
            end + frame,
        ]
        let kept = GOPDecodeCommand.trimmedSourceTimes(samples, requestedStart: start, requestedEnd: end)
        XCTAssertEqual(kept.count, 3)
        XCTAssertEqual(kept.count > 0 ? kept[0] : -1, start, accuracy: 1e-9)
        XCTAssertEqual(kept.count > 1 ? kept[1] : -1, start + frame, accuracy: 1e-9)
        XCTAssertEqual(kept.count > 2 ? kept[2] : -1, end - frame, accuracy: 1e-9)
    }

    func testPairRawFramesWithShowinfoAndDropThePad() {
        let width = 2
        let height = 2
        let plane = width * height * 4
        var stdout = Data()
        stdout.append(Data(repeating: 1, count: plane))
        stdout.append(Data(repeating: 2, count: plane))
        stdout.append(Data(repeating: 3, count: plane))
        stdout.append(Data(repeating: 9, count: 3))
        let frame = 1.0 / 30.0
        let stderr = """
        n:0 pts_time:\(stamp(1 - frame))
        n:1 pts_time:1.000000
        n:2 pts_time:\(stamp(1 + frame))
        """
        let frames = GOPFrameDecoder.pair(
            stdout: stdout,
            stderr: stderr,
            width: width,
            height: height,
            demuxerStartTime: 0,
            requestedStart: 1,
            requestedEnd: 1 + 2 * frame
        )
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames.count > 0 ? frames[0].sourceTime : -1, 1, accuracy: 1e-6)
        XCTAssertEqual(frames.count > 0 ? frames[0].pixels : Data(), Data(repeating: 2, count: plane))
        XCTAssertEqual(frames.count > 1 ? frames[1].sourceTime : -1, 1 + frame, accuracy: 1e-4)
        XCTAssertEqual(frames.count > 1 ? frames[1].width : 0, 2)
        XCTAssertEqual(frames.count > 1 ? frames[1].height : 0, 2)
        XCTAssertEqual(frames.count > 1 ? frames[1].stride : 0, 8)
    }

    func testSyntheticDecodeKeepsOriginalPTSAndTrimsThePad() async throws {
        let ffmpeg = URL(fileURLWithPath: "/usr/bin/ffmpeg")
        guard FileManager.default.isExecutableFile(atPath: ffmpeg.path) else {
            throw XCTSkip("ffmpeg is not installed")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mse-gop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appendingPathComponent("clip.mpg")
        let shifted = directory.appendingPathComponent("shifted.ts")
        let box = ProcessBox()
        let made = try await box.run(executable: ffmpeg, arguments: [
            "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30",
            "-t", "4", "-c:v", "mpeg2video", "-g", "30", clip.path,
        ])
        XCTAssertEqual(made.status, 0, made.stderr)
        let shiftedBox = ProcessBox()
        let shiftedRun = try await shiftedBox.run(executable: ffmpeg, arguments: [
            "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30",
            "-t", "4", "-c:v", "mpeg2video", "-g", "30",
            "-output_ts_offset", "10", "-f", "mpegts", shifted.path,
        ])
        XCTAssertEqual(shiftedRun.status, 0, shiftedRun.stderr)

        let fps = 30.0
        let frame = 1.0 / fps
        let windowStart = 2.0
        let windowEnd = 2.0 + 10 * frame
        let clipStart = try await Self.formatStart(ffprobe: URL(fileURLWithPath: "/usr/bin/ffprobe"), path: clip.path)
        let shiftedStart = try await Self.formatStart(ffprobe: URL(fileURLWithPath: "/usr/bin/ffprobe"), path: shifted.path)
        let decoder = GOPFrameDecoder(executable: ffmpeg)
        let progressive = try await decoder.decode(
            filePath: clip.path,
            windowStart: windowStart,
            windowEnd: windowEnd,
            fps: fps,
            width: 320,
            height: 240,
            isInterlaced: false,
            demuxerStartTime: clipStart
        )
        XCTAssertEqual(progressive.count, 10, "trimmed window keeps the requested frames")
        XCTAssertEqual(progressive.first?.sourceTime ?? -1, windowStart, accuracy: frame * 0.6)
        XCTAssertEqual(progressive.last?.sourceTime ?? -1, windowEnd - frame, accuracy: frame * 0.6)
        XCTAssertEqual(progressive.first?.pixels.count ?? 0, 320 * 240 * 4)
        for pair in zip(progressive, progressive.dropFirst()) {
            XCTAssertGreaterThan(pair.1.sourceTime, pair.0.sourceTime)
        }

        let offset = try await decoder.decode(
            filePath: shifted.path,
            windowStart: windowStart,
            windowEnd: windowEnd,
            fps: fps,
            width: 320,
            height: 240,
            isInterlaced: false,
            demuxerStartTime: shiftedStart
        )
        XCTAssertFalse(offset.isEmpty, "offset file still yields frames under -copyts")
        XCTAssertEqual(offset.first?.sourceTime ?? -1, windowStart, accuracy: frame * 0.75)
        XCTAssertLessThan(offset.first?.sourceTime ?? 99, 5, "source time is rebased off the container start")
    }

    private static func formatStart(ffprobe: URL, path: String) async throws -> TimeInterval {
        guard FileManager.default.isExecutableFile(atPath: ffprobe.path) else { return 0 }
        let listed = try await ProcessBox().run(executable: ffprobe, arguments: [
            "-v", "quiet", "-print_format", "json", "-show_format", path,
        ])
        return ProbeDecode.startTime(fromJSON: listed.stdout) ?? 0
    }

    private func stamp(_ time: TimeInterval) -> String {
        String(format: "%.6f", time)
    }
}
