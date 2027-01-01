import XCTest
import MediaCore
@testable import ProcessRunner

/// Lossless `.mpg` export must be an MPEG-2 program stream. FFmpeg's default
/// `mpeg` muxer writes an MPEG-1 system stream (the byte after `00 00 01 BA` is 0x21).
final class MPEG2ProgramStreamTests: XCTestCase {
    func testLosslessCutWritesAnMPEG2ProgramStream() async throws {
        let tools = try locatedTools()
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mpg")
        let output = root.appendingPathComponent("cut.mpg")
        try await writeProgramStreamFixture(ffmpeg: tools.ffmpeg, to: source)
        try await assertProgramStreamSource(source, tools: tools)

        let timeline = ProjectTimeline(segments: [
            EditSegment(sourceURL: source, inPoint: 0.5, outPoint: 2.5),
        ])
        try await exportCopy(
            ffmpeg: tools.ffmpeg,
            timeline: timeline,
            preset: .losslessTrim,
            output: output,
            scratch: ""
        )
        try await assertMPEG2ProgramStream(output, source: source, tools: tools)
    }

    func testLosslessJoinWritesAnMPEG2ProgramStream() async throws {
        let tools = try locatedTools()
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mpg")
        let output = root.appendingPathComponent("join.mpg")
        try await writeProgramStreamFixture(ffmpeg: tools.ffmpeg, to: source)
        try await assertProgramStreamSource(source, tools: tools)

        let timeline = ProjectTimeline(segments: [
            EditSegment(sourceURL: source, inPoint: 0, outPoint: 1.5),
            EditSegment(sourceURL: source, inPoint: 2, outPoint: 3.5),
        ])
        try await exportCopy(
            ffmpeg: tools.ffmpeg,
            timeline: timeline,
            preset: .losslessJoin,
            output: output,
            scratch: root.appendingPathComponent("scratch", isDirectory: true).path
        )
        try await assertMPEG2ProgramStream(output, source: source, tools: tools)
    }

    private func locatedTools() throws -> MediaExecutable {
        try XCTUnwrap(ToolLocator.locate(), "ffmpeg and ffprobe were not found")
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mse-ps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Four seconds of low-resolution MPEG-2 video plus an audible AC-3 5.1 sine, already a program stream.
    private func writeProgramStreamFixture(ffmpeg: URL, to url: URL) async throws {
        let output = try await ProcessBox().run(executable: ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=25:duration=4",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=4",
            "-map", "0:v", "-map", "1:a",
            "-c:v", "mpeg2video", "-b:v", "400k", "-g", "12",
            "-c:a", "ac3", "-ac", "6", "-b:a", "192k",
            "-f", "vob",
            url.path,
        ])
        XCTAssertEqual(output.status, 0, output.stderr)
    }

    private func exportCopy(
        ffmpeg: URL,
        timeline: ProjectTimeline,
        preset: ExportPreset,
        output: URL,
        scratch: String
    ) async throws {
        let plan = try CommandBuilder.plan(
            timeline: timeline,
            preset: preset,
            outputPath: output.path,
            scratchDirectory: scratch
        )
        try await FFmpegRunner(executable: ffmpeg).run(plan: plan, totalDuration: timeline.duration)
    }

    private func assertProgramStreamSource(_ url: URL, tools: MediaExecutable) async throws {
        let marker = try firstPackMarker(in: url)
        XCTAssertEqual(marker & 0xC0, 0x40, "fixture must already be an MPEG-2 program stream")
        let audio = try await audioProbe(ffprobe: tools.ffprobe, path: url.path)
        XCTAssertEqual(audio.count, 1)
        XCTAssertEqual(audio.codec, "ac3")
        XCTAssertEqual(audio.channels, 6)
    }

    private func assertMPEG2ProgramStream(_ url: URL, source: URL, tools: MediaExecutable) async throws {
        let marker = try firstPackMarker(in: url)
        XCTAssertEqual(
            marker & 0xC0,
            0x40,
            "byte after 00 00 01 BA is 0x\(String(format: "%02x", marker)); MPEG-2 program streams use marker bits 0x40"
        )
        let sourceAudio = try await audioProbe(ffprobe: tools.ffprobe, path: source.path)
        let audio = try await audioProbe(ffprobe: tools.ffprobe, path: url.path)
        XCTAssertEqual(audio.count, 1)
        XCTAssertEqual(audio.codec, sourceAudio.codec)
        XCTAssertEqual(audio.channels, sourceAudio.channels)
        let peak = try await decodedPeak(ffmpeg: tools.ffmpeg, path: url.path)
        XCTAssertGreaterThan(peak, 500, "decoded audio is silent")
    }

    private func firstPackMarker(in url: URL) throws -> UInt8 {
        let bytes = try Data(contentsOf: url)
        let pattern = Data([0x00, 0x00, 0x01, 0xBA])
        guard let range = bytes.range(of: pattern), range.upperBound < bytes.count else {
            XCTFail("no MPEG pack header 00 00 01 BA in \(url.lastPathComponent)")
            throw PackHeaderError.missing
        }
        return bytes[range.upperBound]
    }

    private struct AudioProbe {
        var count: Int
        var codec: String?
        var channels: Int?
    }

    private func audioProbe(ffprobe: URL, path: String) async throws -> AudioProbe {
        let output = try await ProcessBox().run(executable: ffprobe, arguments: [
            "-v", "error", "-print_format", "json", "-show_streams", path,
        ])
        XCTAssertEqual(output.status, 0, output.stderr)
        let object = try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any]
        let rows = object?["streams"] as? [[String: Any]] ?? []
        let audio = rows.filter { ($0["codec_type"] as? String) == "audio" }
        return AudioProbe(
            count: audio.count,
            codec: audio.first?["codec_name"] as? String,
            channels: audio.first?["channels"] as? Int
        )
    }

    /// Downmixed PCM peak. A 440 Hz AC-3 sine in the fixture is far above the silence floor.
    private func decodedPeak(ffmpeg: URL, path: String) async throws -> Int {
        let output = try await ProcessBox().runBinary(
            executable: ffmpeg,
            arguments: [
                "-hide_banner", "-loglevel", "error",
                "-i", path,
                "-map", "0:a:0",
                "-f", "s16le",
                "-acodec", "pcm_s16le",
                "-ac", "1",
                "pipe:1",
            ],
            stdoutLimit: 4_000_000,
            stderrLimit: 32_768
        )
        XCTAssertEqual(output.status, 0, output.stderr)
        XCTAssertFalse(output.stdoutTruncated)
        var peak = 0
        let data = output.stdout
        var index = 0
        while index + 1 < data.count {
            let sample = Int(Int16(bitPattern: UInt16(data[index]) | (UInt16(data[index + 1]) << 8)))
            let magnitude = sample < 0 ? -sample : sample
            if magnitude > peak { peak = magnitude }
            index += 2
        }
        return peak
    }

    private enum PackHeaderError: Error {
        case missing
    }
}
