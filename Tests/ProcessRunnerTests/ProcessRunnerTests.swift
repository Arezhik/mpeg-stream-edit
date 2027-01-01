import XCTest
import MediaCore
@testable import ProcessRunner

final class ProcessRunnerTests: XCTestCase {
    func testLocatorPrefersTheBundleThenHomebrew() {
        let tools = ToolLocator.locate(resourceDirectory: URL(fileURLWithPath: "/tmp/app")) { path in
            path == "/tmp/app/bin/ffmpeg" || path == "/opt/homebrew/bin/ffprobe"
        }
        XCTAssertEqual(tools?.ffmpeg.path, "/tmp/app/bin/ffmpeg")
        XCTAssertEqual(tools?.ffprobe.path, "/opt/homebrew/bin/ffprobe")
    }

    func testLocatorReturnsNilWhenEitherToolIsMissing() {
        let tools = ToolLocator.locate(resourceDirectory: nil, exists: { _ in false })
        XCTAssertNil(tools)
    }

    func testProgressRecordCarriesSpeedAndDoesNotInventAFraction() {
        var decoder = ProgressDecoder()
        XCTAssertNil(decoder.feed("out_time_us=5000000"))
        XCTAssertNil(decoder.feed("speed=1.50x"))
        let update = decoder.feed("progress=continue")
        XCTAssertEqual(update?.outTimeUs, 5_000_000)
        XCTAssertEqual(update?.speed, "1.50x")
        XCTAssertEqual(update?.ended, false)
        XCTAssertEqual(
            ProgressMath.fraction(step: 0, count: 1, outTimeUs: update?.outTimeUs, duration: 10, ended: false),
            0.5,
            accuracy: 0.000_1
        )
    }

    func testUnknownDurationStaysAtZeroUntilTheStepEnds() {
        var decoder = ProgressDecoder()
        XCTAssertNil(decoder.feed("speed=N/A"))
        let update = decoder.feed("progress=continue")
        XCTAssertNil(update?.speed)
        XCTAssertEqual(
            ProgressMath.fraction(step: 0, count: 1, outTimeUs: 5_000_000, duration: 0, ended: false),
            0,
            accuracy: 0.000_1
        )
        XCTAssertEqual(
            ProgressMath.fraction(step: 0, count: 2, outTimeUs: nil, duration: 0, ended: true),
            0.5,
            accuracy: 0.000_1
        )
        XCTAssertEqual(
            ProgressMath.fraction(step: 1, count: 2, outTimeUs: 2_500_000, duration: 5, ended: false),
            0.75,
            accuracy: 0.000_1
        )
    }

    func testClockTimeIsTheFallback() {
        XCTAssertEqual(ProgressMath.microseconds(clock: "00:00:05.500000"), 5_500_000)
        var decoder = ProgressDecoder()
        XCTAssertNil(decoder.feed("out_time=00:00:01.000000"))
        XCTAssertEqual(decoder.feed("progress=end")?.outTimeUs, 1_000_000)
    }

    func testProgressGateAllowsTheFinalMark() {
        var gate = ProgressGate()
        XCTAssertTrue(gate.shouldEmit(at: 0, force: false))
        XCTAssertFalse(gate.shouldEmit(at: 0.05, force: false))
        XCTAssertTrue(gate.shouldEmit(at: 0.05, force: true))
        XCTAssertTrue(gate.shouldEmit(at: 0.2, force: false))
    }

    func testBrokenFrameRateFallsBackToTheAverage() throws {
        let json = """
        {"format":{"format_name":"mpeg","duration":"12.5","bit_rate":"4000000"},
         "streams":[
           {"index":0,"codec_type":"video","codec_name":"mpeg2video","width":720,"height":480,"r_frame_rate":"90000/1","avg_frame_rate":"30000/1001"},
           {"index":1,"codec_type":"audio","codec_name":"ac3","channels":2,"sample_rate":"48000","tags":{"language":"eng"}}
         ]}
        """
        let asset = try ProbeDecode.asset(json: json, url: URL(fileURLWithPath: "/in.mpg"))
        XCTAssertEqual(asset.duration, 12.5)
        XCTAssertEqual(asset.streams.count, 2)
        XCTAssertEqual(asset.streams[0].codecName, "mpeg2video")
        XCTAssertEqual(asset.streams[1].language, "eng")
        let fps = try XCTUnwrap(asset.streams[0].frameRate)
        XCTAssertEqual(fps, 30_000.0 / 1_001.0, accuracy: 0.000_1)
    }

    func testKeyframeLinesSkipMissingTimestamps() {
        XCTAssertEqual(ProbeDecode.times(from: "1.0\nN/A\n2.5,K\n"), [1, 2.5])
    }

    func testKeyframeFlagsKeepOnlyKPackets() {
        let output = """
        0.000000,K__
        0.033367,__
        N/A,K__
        0.500000|K_
        0.500000,K
        1.000000,__D
        1.500000,KD
        not-a-time,K
        """
        XCTAssertEqual(ProbeDecode.keyframeTimes(from: output), [0, 0.5, 1.5])
        XCTAssertTrue(ProbeDecode.sawKeyframeFlags(in: output))
        XCTAssertEqual(ProbeDecode.keyframeTimes(from: "0.033,0\n0.500,1\nN/A,1\n"), [0.5])
        XCTAssertEqual(ProbeDecode.keyframeTimes(from: "1.0,__\n2.0,__\n"), [])
        XCTAssertEqual(ProbeDecode.keyframeTimes(from: "1.0\nN/A\n2.5\n2.5\n"), [1, 2.5])
        XCTAssertFalse(ProbeDecode.sawKeyframeFlags(in: "1.0\n2.5\n"))
    }

    func testStartTimeRebasePutsAbsolutePTSOnThePlayerClock() {
        let json = """
        {"format":{"format_name":"mpegts","duration":"12.5","start_time":"1.5","bit_rate":"4000000"},
         "streams":[]}
        """
        let start = ProbeDecode.startTime(fromJSON: json)
        XCTAssertEqual(start ?? -1, 1.5, accuracy: 0.000_001)
        XCTAssertEqual(
            ProbeDecode.rebasedKeyframeTimes([1.5, 2.0, 2.5], startTime: start),
            [0, 0.5, 1.0]
        )
        XCTAssertEqual(ProbeDecode.rebasedKeyframeTimes([0, 0.5, 1.0], startTime: 1.5), [0, 0.5, 1.0])
        XCTAssertEqual(ProbeDecode.rebasedKeyframeTimes([1.5, 2.0], startTime: 0), [1.5, 2.0])
        XCTAssertEqual(ProbeDecode.rebasedKeyframeTimes([1.5, 2.0], startTime: nil), [1.5, 2.0])
        XCTAssertEqual(ProbeDecode.rebasedKeyframeTimes([1.49, 2.0], startTime: 1.5), [0, 0.5])
        XCTAssertNil(ProbeDecode.startTime(fromJSON: "{\"format\":{}}"))
    }

    func testTimecodeBreakDetectorFindsLargePTSJumpsOnly() {
        let output = """
        0.000000
        0.033367
        0.066734
        2.066734
        2.100101
        0.100101
        0.133468
        """
        let breaks = ProbeDecode.timecodeBreaks(from: output, threshold: 1.0)
        XCTAssertEqual(breaks.count, 2)
        XCTAssertEqual(breaks[0].previousPTS, 0.066734, accuracy: 0.000001)
        XCTAssertEqual(breaks[0].nextPTS, 2.066734, accuracy: 0.000001)
        XCTAssertEqual(breaks[1].previousPTS, 2.100101, accuracy: 0.000001)
        XCTAssertEqual(breaks[1].nextPTS, 0.100101, accuracy: 0.000001)
    }

    func testInvalidProbeJSONThrows() {
        XCTAssertThrowsError(try ProbeDecode.asset(json: "nope", url: URL(fileURLWithPath: "/in.mpg"))) { error in
            XCTAssertEqual(error as? ProbeError, .invalidJSON)
        }
    }

    func testFieldOrderMarksInterlacedVideo() throws {
        for order in ["tt", "bb", "tb", "bt"] {
            let asset = try ProbeDecode.asset(json: Self.probeJSON(fieldOrder: order), url: URL(fileURLWithPath: "/in.mpg"))
            XCTAssertEqual(asset.streams.first?.codecName, "mpeg2video")
            XCTAssertTrue(asset.isInterlaced, "field_order \(order)")
        }
        for order in ["progressive", "unknown"] {
            let asset = try ProbeDecode.asset(json: Self.probeJSON(fieldOrder: order), url: URL(fileURLWithPath: "/in.mpg"))
            XCTAssertFalse(asset.isInterlaced, "field_order \(order)")
        }
        let missing = try ProbeDecode.asset(json: Self.probeJSON(fieldOrder: nil), url: URL(fileURLWithPath: "/in.mpg"))
        XCTAssertFalse(missing.isInterlaced)
    }

    func testProbeKeepsInterlacedWhenKeyframeIndexIsRebuilt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mse-field-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let json = root.appendingPathComponent("meta.json")
        try Self.probeJSON(fieldOrder: "tt").write(to: json, atomically: true, encoding: .utf8)
        let fake = try Self.script(
            """
            #!/bin/sh
            if printf '%s' "$*" | grep -q print_format; then
              cat '\(json.path)'
              exit 0
            fi
            printf '%s\\n' '0.000000,K'
            exit 0
            """,
            directory: root
        )
        let asset = try await FFprobeService(executable: fake).probe(path: "/in.mpg")
        XCTAssertEqual(asset.keyframes, [0])
        XCTAssertTrue(asset.isInterlaced)
    }

    private static func probeJSON(fieldOrder: String?) -> String {
        let field = fieldOrder.map { "\"field_order\":\"\($0)\"," } ?? ""
        return """
        {"format":{"format_name":"mpeg","duration":"4"},
         "streams":[{"index":0,"codec_type":"video","codec_name":"mpeg2video",\(field)"width":720,"height":480}]}
        """
    }

    func testPrepareWritesTheConcatList() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mse-prepare-\(UUID().uuidString)")
        let list = root.appendingPathComponent("concat.ffconcat")
        let output = root.appendingPathComponent("out.mpg")
        let step = ExportStep(
            arguments: ["-i", "in.mpg"],
            outputs: [output.path],
            concatFile: ConcatFile(path: list.path, contents: "ffconcat version 1.0\nfile 'a.ts'\n")
        )
        try FFmpegRunner.prepare(step)
        let written = try String(contentsOf: list, encoding: .utf8)
        XCTAssertTrue(written.contains("ffconcat version 1.0"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
        try? FileManager.default.removeItem(at: root)
    }

    func testFailedEncodeSurfacesStderr() async throws {
        let fake = try Self.script(
            """
            #!/bin/sh
            echo boom >&2
            exit 7
            """
        )
        defer { try? FileManager.default.removeItem(at: fake.deletingLastPathComponent()) }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("mse-out-\(UUID().uuidString).mpg")
        let timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: "/in.mpg"), duration: 2)
        let plan = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: output.path)
        let session = FFmpegRunner(executable: fake).start(plan: plan, totalDuration: 2)
        do {
            try await session.value()
            XCTFail("expected the encode to fail")
        } catch let error as RunnerError {
            guard case .failed(let step, let status, let message) = error else {
                return XCTFail("unexpected \(error)")
            }
            XCTAssertEqual(step, 0)
            XCTAssertEqual(status, 7)
            XCTAssertTrue(message.contains("boom"))
        }
    }

    func testProgressLinesBecomeFractions() async throws {
        let fake = try Self.script(
            """
            #!/bin/sh
            printf '%s\\n' out_time_us=2500000 speed=2.0x progress=continue progress=end
            exit 0
            """
        )
        defer { try? FileManager.default.removeItem(at: fake.deletingLastPathComponent()) }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("mse-out-\(UUID().uuidString).mpg")
        let timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: "/in.mpg"), duration: 5)
        let plan = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: output.path)
        let session = FFmpegRunner(executable: fake).start(plan: plan, totalDuration: 5)
        let collect = Task { () -> [JobProgress] in
            var seen: [JobProgress] = []
            for await event in session.progress {
                seen.append(event)
            }
            return seen
        }
        try await session.value()
        let seen = await collect.value
        XCTAssertTrue(seen.contains { $0.speed == "2.0x" && abs($0.fraction - 0.5) < 0.000_1 })
        XCTAssertEqual(seen.last?.fraction ?? 0, 1, accuracy: 0.000_1)
        XCTAssertFalse(FFmpegRunner.progressPrefix.contains("/bin/sh"))
    }

    func testProbeFallsBackWhenPacketTimesAreMissing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mse-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let json = root.appendingPathComponent("meta.json")
        try #"{"format":{"format_name":"mpeg","duration":"4"},"streams":[{"index":0,"codec_type":"video","codec_name":"mpeg2video"}]}"#.write(
            to: json,
            atomically: true,
            encoding: .utf8
        )
        let fake = try Self.script(
            """
            #!/bin/sh
            if printf '%s' "$*" | grep -q print_format; then
              cat '\(json.path)'
              exit 0
            fi
            if printf '%s' "$*" | grep -q pts_time; then
              exit 0
            fi
            printf '%s\\n' 1.0 2.5
            exit 0
            """,
            directory: root
        )
        let asset = try await FFprobeService(executable: fake).probe(path: "/in.mpg")
        XCTAssertEqual(asset.duration, 4)
        XCTAssertEqual(asset.keyframes, [1, 2.5])
        XCTAssertEqual(asset.streams.first?.codecName, "mpeg2video")
    }

    func testCancelStopsARunningProcess() async throws {
        let sleep = FileManager.default.isExecutableFile(atPath: "/bin/sleep")
            ? URL(fileURLWithPath: "/bin/sleep")
            : URL(fileURLWithPath: "/usr/bin/sleep")
        let box = ProcessBox()
        let started = Date()
        let task = Task {
            try await box.run(executable: sleep, arguments: ["30"])
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        box.cancel()
        let output = try await task.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertNotEqual(output.status, 0)
    }

    private static func script(_ body: String, directory: URL? = nil) throws -> URL {
        let folder = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("mse-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("tool")
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
