import XCTest
@testable import MediaCore

final class MediaCoreTests: XCTestCase {
    private func asset(keys: [TimeInterval] = [0, 1, 2.5, 4], duration: TimeInterval = 10) -> MediaAsset {
        MediaAsset(
            url: URL(fileURLWithPath: "/tmp/test.mpg"),
            formatName: "mpeg",
            duration: duration,
            bitrate: nil,
            streams: [],
            keyframes: keys
        )
    }

    private func segment(_ path: String, _ start: TimeInterval, _ end: TimeInterval) -> EditSegment {
        EditSegment(sourceURL: URL(fileURLWithPath: path), inPoint: start, outPoint: end)
    }

    func testEditSegmentRowsAreInTimelineOrderAndUpdateAfterCut() {
        let url = URL(fileURLWithPath: "/tmp/test.mpg")
        var timeline = ProjectTimeline.whole(url: url, duration: 10)

        timeline.remove(from: 3, to: 7)
        let rows = timeline.segmentRows

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].timelineStart, 0)
        XCTAssertEqual(rows[0].sourceIn, 0)
        XCTAssertEqual(rows[0].sourceOut, 3)
        XCTAssertEqual(rows[1].timelineStart, 3)
        XCTAssertEqual(rows[1].sourceIn, 7)
        XCTAssertEqual(rows[1].sourceOut, 10)

        timeline.remove(from: 0, to: 2)
        XCTAssertEqual(timeline.segmentRows.count, 2)
        XCTAssertEqual(timeline.segmentRows[0].timelineStart, 0)
        XCTAssertEqual(timeline.segmentRows[0].timelineEnd, 1)
        XCTAssertEqual(timeline.segmentRows[0].sourceIn, 2)
        XCTAssertEqual(timeline.segmentRows[0].sourceOut, 3)
        XCTAssertEqual(timeline.segmentRows[1].timelineStart, 1)
        XCTAssertEqual(timeline.segmentRows[1].timelineEnd, 4)
        XCTAssertEqual(timeline.segmentRows[1].sourceIn, 7)
        XCTAssertEqual(timeline.segmentRows[1].sourceOut, 10)

        timeline.remove(from: 0, to: 1)
        XCTAssertEqual(timeline.segmentRows.count, 1)
        XCTAssertEqual(timeline.segmentRows[0].timelineStart, 0)
        XCTAssertEqual(timeline.segmentRows[0].timelineEnd, 3)
        XCTAssertEqual(timeline.segmentRows[0].sourceIn, 7)
        XCTAssertEqual(timeline.segmentRows[0].sourceOut, 10)
    }

    func testTimecodeParserAcceptsSupportedFormatsAndRejectsInvalidInput() {
        XCTAssertEqual(TimecodeParser.seconds("01:01:01:15", fps: 30), 3661.5)
        XCTAssertEqual(TimecodeParser.seconds("01:01:01.500", fps: 30), 3661.5)
        XCTAssertEqual(TimecodeParser.seconds("05:12", fps: 30), 312)
        XCTAssertEqual(TimecodeParser.seconds("5:12", fps: 30), 312)
        XCTAssertNil(TimecodeParser.seconds("1:2", fps: 30))
        XCTAssertNil(TimecodeParser.seconds("12:99", fps: 30))
        XCTAssertNil(TimecodeParser.seconds("", fps: 30))
    }

    private func containsSequence(_ args: [String], _ sequence: [String]) -> Bool {
        guard sequence.count <= args.count else { return false }
        if sequence.isEmpty { return true }
        for start in 0...(args.count - sequence.count) {
            if Array(args[start..<(start + sequence.count)]) == sequence { return true }
        }
        return false
    }

    func testSnapBackwardStaysOnOrBeforeTheMark() {
        let clip = asset()
        let between = clip.snap(1.2, direction: .backward, fps: 10)
        XCTAssertEqual(between.time, 1)
        XCTAssertEqual(between.frames, 2)
        XCTAssertTrue(between.landedOnKeyframe)
        XCTAssertEqual(between.direction, .backward)

        let exact = clip.snap(1, direction: .backward, fps: 30)
        XCTAssertEqual(exact.time, 1)
        XCTAssertEqual(exact.frames, 0)
        XCTAssertTrue(exact.landedOnKeyframe)
    }

    func testSnapForwardStaysOnOrAfterTheMark() {
        let clip = asset()
        let between = clip.snap(1.2, direction: .forward, fps: 10)
        XCTAssertEqual(between.time, 2.5)
        XCTAssertEqual(between.frames, 13)
        XCTAssertTrue(between.landedOnKeyframe)

        let afterLast = clip.snap(5, direction: .forward, fps: 30)
        XCTAssertEqual(afterLast.time, 5)
        XCTAssertFalse(afterLast.landedOnKeyframe)
        XCTAssertEqual(afterLast.frames, 0)
    }

    func testSnapWithoutAnEarlierKeyframeDoesNotMove() {
        let clip = asset(keys: [1, 2])
        let result = clip.snap(0.25, direction: .backward, fps: 30)
        XCTAssertEqual(result.time, 0.25)
        XCTAssertFalse(result.landedOnKeyframe)
    }

    func testEmptyKeyframeIndexLeavesTheMark() {
        let result = asset(keys: []).snap(1.2, direction: .backward, fps: 30)
        XCTAssertEqual(result.time, 1.2)
        XCTAssertFalse(result.landedOnKeyframe)
    }

    func testKeyframeIndexIsSortedAndUnique() {
        let clip = asset(keys: [4, 1, 1, 0])
        XCTAssertEqual(clip.keyframes, [0, 1, 4])
    }

    func testRemoveMiddleLeavesBothSides() {
        var timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: "/in.mpg"), duration: 10)
        timeline.remove(from: 2, to: 4)
        XCTAssertEqual(timeline.segments.map(\.inPoint), [0, 4])
        XCTAssertEqual(timeline.segments.map(\.outPoint), [2, 10])
        XCTAssertEqual(timeline.duration, 8)
    }

    func testRemoveAcrossTwoFilesUsesTimelineTime() {
        var timeline = ProjectTimeline(segments: [
            segment("/a.mpg", 0, 10),
            segment("/b.mpg", 0, 10),
        ])
        timeline.remove(from: 8, to: 12)
        XCTAssertEqual(timeline.segments.count, 2)
        XCTAssertEqual(timeline.segments[0].sourceURL.path, "/a.mpg")
        XCTAssertEqual(timeline.segments[0].inPoint, 0)
        XCTAssertEqual(timeline.segments[0].outPoint, 8)
        XCTAssertEqual(timeline.segments[1].sourceURL.path, "/b.mpg")
        XCTAssertEqual(timeline.segments[1].inPoint, 2)
        XCTAssertEqual(timeline.segments[1].outPoint, 10)
        XCTAssertEqual(timeline.duration, 16)
    }

    func testRemoveOutsideAndEmptyRangeAreNoOps() {
        var timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: "/in.mpg"), duration: 10)
        let before = timeline
        timeline.remove(from: 4, to: 4)
        timeline.remove(from: 20, to: 30)
        XCTAssertEqual(timeline, before)
    }

    func testKeepRangeOnTwoFiles() {
        var timeline = ProjectTimeline(segments: [
            segment("/a.mpg", 0, 10),
            segment("/b.mpg", 0, 10),
        ])
        timeline.keep(from: 8, to: 12)
        XCTAssertEqual(timeline.segments.map(\.sourceURL.path), ["/a.mpg", "/b.mpg"])
        XCTAssertEqual(timeline.segments[0].inPoint, 8)
        XCTAssertEqual(timeline.segments[0].outPoint, 10)
        XCTAssertEqual(timeline.segments[1].inPoint, 0)
        XCTAssertEqual(timeline.segments[1].outPoint, 2)
    }

    func testPointMapsTimelineTimeOntoTheSecondFile() {
        let timeline = ProjectTimeline(segments: [
            segment("/a.mpg", 0, 10),
            segment("/b.mpg", 0, 10),
        ])
        let point = timeline.point(at: 12)
        XCTAssertEqual(point?.sourceURL.path, "/b.mpg")
        XCTAssertEqual(point?.sourceTime, 2)
        XCTAssertNil(timeline.point(at: -1))
        XCTAssertEqual(timeline.point(at: 20)?.sourceTime, 10)
    }

    func testLosslessTrimUsesThePreserveGOPTable() throws {
        let url = URL(fileURLWithPath: "/in.mpg")
        let clip = MediaAsset(
            url: url,
            formatName: "mpeg",
            duration: 10,
            bitrate: nil,
            streams: [],
            keyframes: [0, 2.4, 4.8, 7.2]
        )
        let selection = ProjectTimeline(segments: [segment("/in.mpg", 3, 6)])
        let on = try CommandBuilder.plan(
            timeline: selection,
            preset: .losslessTrim,
            outputPath: "/out.mpg",
            preserveGOPs: true,
            trimAsset: clip,
            fps: 25
        )
        XCTAssertTrue(containsSequence(on.steps[0].arguments, ["-ss", "2.400000", "-i", "/in.mpg", "-t", "4.800000"]))
        XCTAssertTrue(containsSequence(on.steps[0].arguments, ["-f", "vob", "/out.mpg"]))

        XCTAssertThrowsError(
            try CommandBuilder.plan(
                timeline: selection,
                preset: .losslessTrim,
                outputPath: "/out.mpg",
                preserveGOPs: false,
                trimAsset: clip,
                fps: 25
            )
        ) { error in
            XCTAssertEqual(error as? ExportError, .emptyTimeline)
        }

        let aligned = ProjectTimeline(segments: [segment("/in.mpg", 2.4, 7.2)])
        let offAligned = try CommandBuilder.plan(
            timeline: aligned,
            preset: .losslessTrim,
            outputPath: "/out.mpg",
            preserveGOPs: false,
            trimAsset: clip,
            fps: 25
        )
        let onAligned = try CommandBuilder.plan(
            timeline: aligned,
            preset: .losslessTrim,
            outputPath: "/out.mpg",
            preserveGOPs: true,
            trimAsset: clip,
            fps: 25
        )
        XCTAssertEqual(offAligned.steps[0].arguments, onAligned.steps[0].arguments)
        XCTAssertTrue(containsSequence(offAligned.steps[0].arguments, ["-ss", "2.400000", "-i", "/in.mpg", "-t", "4.800000"]))

        let whole = ProjectTimeline.whole(url: url, duration: 10)
        let trimmed = whole.applyingTrimBounds(asset: clip, fps: 25, preserveGOPs: false)
        XCTAssertEqual(trimmed.duration, 10, accuracy: 0.0001)
        let kept = whole.applyingTrimBounds(asset: clip, fps: 25, preserveGOPs: true)
        XCTAssertEqual(kept.duration, 10, accuracy: 0.0001)
        let mid = ProjectTimeline(segments: [segment("/in.mpg", 0, 8.5)])
        let snapped = mid.applyingTrimBounds(asset: clip, fps: 25, preserveGOPs: false)
        XCTAssertEqual(snapped.duration, 7.2, accuracy: 0.0001)
        XCTAssertEqual(snapped.segments.first?.outPoint, 7.2)
    }

    func testLosslessTrimCopiesVideoAndAudioForTheWholeKeep() throws {
        let timeline = ProjectTimeline(segments: [segment("/in.mpg", 1.5, 5)])
        let plan = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.mpg")
        XCTAssertEqual(plan.steps.count, 1)
        let args = plan.steps[0].arguments
        XCTAssertTrue(containsSequence(args, ["-ss", "1.500000", "-i", "/in.mpg", "-t", "3.500000"]))
        XCTAssertTrue(containsSequence(args, ["-map", "0:v", "-map", "0:a?"]))
        XCTAssertTrue(containsSequence(args, ["-c", "copy"]))
        XCTAssertTrue(containsSequence(args, ["-f", "vob", "/out.mpg"]))
        XCTAssertEqual(args.last, "/out.mpg")
        XCTAssertFalse(args.contains("hevc_videotoolbox"))
        XCTAssertFalse(args.contains("-vf"))
        XCTAssertNil(plan.steps[0].concatFile)
        let ss = try XCTUnwrap(args.firstIndex(of: "-ss"))
        let input = try XCTUnwrap(args.firstIndex(of: "-i"))
        XCTAssertLessThan(ss, input)
    }

    func testLosslessTrimOfSeveralSegmentsDoesNotDropTheTail() throws {
        let timeline = ProjectTimeline(segments: [
            segment("/a.mpg", 0, 8),
            segment("/b.mpg", 2, 10),
        ])
        let trim = try CommandBuilder.plan(
            timeline: timeline,
            preset: .losslessTrim,
            outputPath: "/out.mpg",
            scratchDirectory: "/tmp/scratch"
        )
        let join = try CommandBuilder.plan(
            timeline: timeline,
            preset: .losslessJoin,
            outputPath: "/out.mpg",
            scratchDirectory: "/tmp/scratch"
        )
        XCTAssertEqual(trim, join)
        XCTAssertEqual(trim.steps.count, 3)
        XCTAssertTrue(containsSequence(trim.steps[0].arguments, ["-ss", "0.000000", "-i", "/a.mpg", "-t", "8.000000"]))
        XCTAssertTrue(containsSequence(trim.steps[1].arguments, ["-ss", "2.000000", "-i", "/b.mpg", "-t", "8.000000"]))
        XCTAssertTrue(containsSequence(trim.steps[0].arguments, ["-f", "mpegts"]))
        XCTAssertFalse(trim.steps[0].arguments.contains("vob"))
        XCTAssertTrue(containsSequence(trim.steps[2].arguments, ["-f", "concat", "-safe", "0"]))
        XCTAssertTrue(containsSequence(trim.steps[2].arguments, ["-c", "copy"]))
        XCTAssertTrue(containsSequence(trim.steps[2].arguments, ["-f", "vob", "/out.mpg"]))
        XCTAssertEqual(trim.steps[2].arguments.last, "/out.mpg")
        let list = try XCTUnwrap(trim.steps[2].concatFile)
        XCTAssertTrue(list.contents.hasPrefix("ffconcat version 1.0\n"))
        XCTAssertFalse(list.contents.contains("inpoint"))
        XCTAssertFalse(list.contents.contains("outpoint"))
    }

    func testConcatPathEscapesApostrophes() {
        XCTAssertEqual(
            CommandBuilder.concatLine("/tmp/Mom's tape.mpg"),
            "file '/tmp/Mom'\\''s tape.mpg'"
        )
    }

    func testTimestampRepairIsTheDefaultAndCanBeTurnedOff() throws {
        var timeline = ProjectTimeline(segments: [segment("/in.mpg", 0, 2)])
        let repaired = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.mpg")
        XCTAssertTrue(containsSequence(repaired.steps[0].arguments, ["-fflags", "+genpts+igndts", "-err_detect", "ignore_err"]))
        XCTAssertTrue(containsSequence(repaired.steps[0].arguments, ["-avoid_negative_ts", "make_zero"]))

        timeline.fixTimecodeBreaks = false
        let plain = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.mpg")
        XCTAssertFalse(plain.steps[0].arguments.contains("+genpts+igndts"))
        XCTAssertFalse(plain.steps[0].arguments.contains("make_zero"))
    }

    func testSelectedStreamsReplaceTheDefaultMap() throws {
        var timeline = ProjectTimeline(segments: [segment("/in.mpg", 0, 2)])
        timeline.selectedStreamIndices = [2, 0]
        let plan = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.mpg")
        XCTAssertTrue(containsSequence(plan.steps[0].arguments, ["-map", "0:0", "-map", "0:2"]))
        XCTAssertFalse(plan.steps[0].arguments.contains("0:a?"))
    }

    func testCopyIntoMp4WarnsAndStillRefusesTheSourcePath() throws {
        let timeline = ProjectTimeline(segments: [segment("/in.mpg", 0, 2)])
        let plan = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.mp4")
        XCTAssertEqual(plan.warning, "MPEG-2 stream copy into .mp4 often fails. Use .mpg, .vob, or .ts.")
        XCTAssertFalse(plan.steps[0].arguments.contains("vob"))
        XCTAssertNil(CommandBuilder.copyContainerWarning(outputPath: "/out.mpg"))
        XCTAssertThrowsError(
            try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/in.mpg")
        ) { error in
            XCTAssertEqual(error as? ExportError, .overwritesSource("/in.mpg"))
        }
    }

    func testEmptyAndZeroLengthTimelinesFail() {
        XCTAssertThrowsError(
            try CommandBuilder.plan(timeline: ProjectTimeline(), preset: .losslessTrim, outputPath: "/out.mpg")
        ) { error in
            XCTAssertEqual(error as? ExportError, .emptyTimeline)
        }
        let timeline = ProjectTimeline(segments: [segment("/in.mpg", 2, 2)])
        XCTAssertThrowsError(
            try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.mpg")
        ) { error in
            XCTAssertEqual(error as? ExportError, .invalidRange)
        }
    }

    func testDemuxUsesElementaryExtensionsNotMp4() throws {
        let timeline = ProjectTimeline(segments: [segment("/in.mpg", 1, 4)])
        let streams = [
            stream(0, "video", "mpeg2video"),
            stream(1, "audio", "ac3"),
            stream(2, "audio", "mp2"),
            stream(3, "data", "dvd_nav_packet"),
        ]
        let plan = try CommandBuilder.plan(
            timeline: timeline,
            preset: .demux,
            outputPath: "/exports",
            streams: streams
        )
        let outputs = plan.steps[0].outputs
        XCTAssertTrue(outputs.contains("/exports/video.m2v"))
        XCTAssertTrue(outputs.contains("/exports/audio.ac3"))
        XCTAssertTrue(outputs.contains("/exports/audio-2.mp2"))
        XCTAssertFalse(outputs.contains { $0.hasSuffix(".mp4") || $0.hasSuffix(".m4a") })
        XCTAssertFalse(plan.steps[0].arguments.contains("dvd_nav_packet"))
        XCTAssertFalse(plan.steps[0].arguments.contains("vob"))
        XCTAssertTrue(containsSequence(plan.steps[0].arguments, ["-ss", "1.000000", "-i", "/in.mpg", "-t", "3.000000"]))
    }

    func testDemuxWithoutStreamInfoFails() {
        let timeline = ProjectTimeline(segments: [segment("/in.mpg", 0, 2)])
        XCTAssertThrowsError(
            try CommandBuilder.plan(timeline: timeline, preset: .demux, outputPath: "/exports")
        ) { error in
            XCTAssertEqual(error as? ExportError, .missingStreamInfo)
        }
    }

    func testVideoToolboxHonorsTheKeepAndDeinterlaceIsOptional() throws {
        let timeline = ProjectTimeline(segments: [segment("/in.mpg", 1.5, 5)])
        let plain = try CommandBuilder.plan(
            timeline: timeline,
            preset: .videotoolboxTranscode(deinterlace: false),
            outputPath: "/out.mp4"
        )
        XCTAssertTrue(containsSequence(plain.steps[0].arguments, ["-ss", "1.500000", "-i", "/in.mpg", "-t", "3.500000"]))
        XCTAssertTrue(containsSequence(plain.steps[0].arguments, ["-c:v", "hevc_videotoolbox", "-q:v", "65"]))
        XCTAssertTrue(containsSequence(plain.steps[0].arguments, ["-c:a", "aac", "-b:a", "256k"]))
        XCTAssertFalse(plain.steps[0].arguments.contains("yadif=1"))
        XCTAssertFalse(plain.steps[0].arguments.contains("copy"))

        let fields = try CommandBuilder.plan(
            timeline: timeline,
            preset: .videotoolboxTranscode(deinterlace: true),
            outputPath: "/out.mp4"
        )
        XCTAssertTrue(fields.steps[0].arguments.contains("yadif=1"))
    }

    func testMultiSegmentTranscodeCutsThenEncodesOnce() throws {
        let timeline = ProjectTimeline(segments: [
            segment("/a.mpg", 0, 2),
            segment("/a.mpg", 6, 8),
        ])
        let plan = try CommandBuilder.plan(
            timeline: timeline,
            preset: .videotoolboxTranscode(deinterlace: true),
            outputPath: "/out.mp4",
            scratchDirectory: "/tmp/scratch"
        )
        XCTAssertEqual(plan.steps.count, 3)
        XCTAssertTrue(plan.steps[0].arguments.contains("copy"))
        XCTAssertTrue(plan.steps[2].arguments.contains("hevc_videotoolbox"))
        XCTAssertTrue(plan.steps[2].arguments.contains("yadif=1"))
        XCTAssertFalse(plan.steps[2].arguments.contains("copy"))
        XCTAssertFalse(plan.steps[0].arguments.contains("yadif=1"))
    }

    func testLosslessProgramStreamUsesTheVobMuxer() throws {
        let timeline = ProjectTimeline(segments: [segment("/in.mpg", 0, 2)])
        for ext in ["mpg", "mpeg", "vob", "m2p"] {
            let plan = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.\(ext)")
            XCTAssertTrue(
                containsSequence(plan.steps[0].arguments, ["-f", "vob", "/out.\(ext)"]),
                ext
            )
        }
        for ext in ["ts", "m2ts", "m2t", "mp4", "mkv", "mov"] {
            let plan = try CommandBuilder.plan(timeline: timeline, preset: .losslessTrim, outputPath: "/out.\(ext)")
            XCTAssertFalse(plan.steps[0].arguments.contains("vob"), ext)
            XCTAssertFalse(containsSequence(plan.steps[0].arguments, ["-f", "mpeg"]), ext)
        }
        let multi = ProjectTimeline(segments: [
            segment("/in.mpg", 0, 1),
            segment("/in.mpg", 2, 3),
        ])
        let joined = try CommandBuilder.plan(
            timeline: multi,
            preset: .losslessJoin,
            outputPath: "/out.mpg",
            scratchDirectory: "/tmp/scratch"
        )
        XCTAssertTrue(containsSequence(joined.steps[0].arguments, ["-f", "mpegts"]))
        XCTAssertFalse(joined.steps[0].arguments.contains("vob"))
        XCTAssertTrue(containsSequence(joined.steps[2].arguments, ["-f", "vob", "/out.mpg"]))
        let transport = try CommandBuilder.plan(
            timeline: multi,
            preset: .losslessJoin,
            outputPath: "/out.ts",
            scratchDirectory: "/tmp/scratch"
        )
        XCTAssertFalse(transport.steps.last?.arguments.contains("vob") ?? true)
    }

    func testMultiSegmentPlanRequiresAScratchDirectory() {
        let timeline = ProjectTimeline(segments: [
            segment("/a.mpg", 0, 2),
            segment("/a.mpg", 4, 6),
        ])
        XCTAssertThrowsError(
            try CommandBuilder.plan(timeline: timeline, preset: .losslessJoin, outputPath: "/out.mpg")
        ) { error in
            XCTAssertEqual(error as? ExportError, .missingScratchDirectory)
        }
    }

    private func stream(_ index: Int, _ type: String, _ codec: String) -> MediaStream {
        MediaStream(
            id: index,
            index: index,
            codecType: type,
            codecName: codec,
            width: nil,
            height: nil,
            frameRate: nil,
            duration: nil,
            bitrate: nil,
            language: nil,
            channels: nil,
            sampleRate: nil
        )
    }
}
