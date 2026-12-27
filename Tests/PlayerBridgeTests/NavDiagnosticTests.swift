import Foundation
import XCTest
import MediaCore
@testable import PlayerBridge
import ProcessRunner

/// Temporary harness. Skips unless `MPV_DIAG_FILE` points at a real MPEG file.
final class NavDiagnosticTests: XCTestCase {
    func testNavigationDiagnosticMatrix() async throws {
        guard let path = ProcessInfo.processInfo.environment["MPV_DIAG_FILE"], !path.isEmpty else {
            throw XCTSkip("MPV_DIAG_FILE not set")
        }
        #if os(macOS)
        try await NavMatrix.run(file: path)
        #else
        throw XCTSkip("MPV_DIAG_FILE is set but the matrix runs on macOS with libmpv")
        #endif
    }

    /// Held Left/Right repeats: one decode for the window, latest target wins, absolute fallback seek.
    func testHeldFrameSteppingIntegration() throws {
        #if os(macOS)
        try HeldFrameIntegration.run()
        #else
        throw XCTSkip("held-frame integration runs on macOS")
        #endif
    }

    func testStepExactCoalescesInOrderAndDoesNotRunAfterALaterCommand() {
        let trace = CommandTrace()
        let engine = MPVEngine()
        engine.onCommand = { trace.add($0) }
        engine.enqueueTogether {
            engine.stepExact(to: 1)
            engine.stepExact(to: 2)
            engine.stepBack(to: 0.25)
            engine.perform(.seek(4))
            engine.perform(.reposition(3.5))
            engine.play(rate: 1, anchoredAt: 0.5)
        }
        engine.shutdown()

        let follow = MPVEngine()
        follow.onCommand = { trace.add($0) }
        follow.enqueueTogether {
            follow.stepBack(to: 0.5)
            follow.stepExact(to: 1.5)
            follow.play(rate: 1, anchoredAt: 1.5)
        }
        follow.shutdown()

        XCTAssertEqual(
            trace.lines,
            [
                "stepExact 2.000000",
                "stepBack 0.250000",
                "seek 4.000000",
                "reposition 3.500000",
                "play 0.500000",
                "stepBack 0.500000",
                "stepExact 1.500000",
                "play 1.500000",
            ]
        )
    }

    /// Closing the last player window pauses and leaves the timeline time alone.
    /// One of two shared windows, and the Batch window, do not pause.
    func testLastPlayerWindowClosePausesAndKeepsPosition() async throws {
        #if os(macOS)
        await MainActor.run {
            let model = PlayerModel()
            model.testingSetPlayback(time: 42, rate: 2)
            XCTAssertEqual(model.time, 42)
            XCTAssertEqual(model.shuttleRate, 2)

            model.noteWindowOpened(.player)
            model.noteWindowOpened(.player)
            model.noteWindowClosed(.player)
            XCTAssertEqual(model.shuttleRate, 2, "another player window is still open")
            XCTAssertEqual(model.time, 42)

            model.noteWindowClosed(.batch)
            XCTAssertEqual(model.shuttleRate, 2)
            XCTAssertEqual(model.time, 42)

            model.noteWindowClosed(.player)
            XCTAssertEqual(model.shuttleRate, 0)
            XCTAssertEqual(model.time, 42)
            XCTAssertNil(model.inMark)
            XCTAssertNil(model.outMark)

            model.noteWindowClosed(.player)
            XCTAssertEqual(model.shuttleRate, 0)
            XCTAssertEqual(model.time, 42)

            model.noteWindowOpened(.player)
            model.testingSetPlayback(time: 42, rate: 1)
            XCTAssertEqual(model.shuttleRate, 1, "reopening can play again")
            model.noteWindowClosed(.player)
            XCTAssertEqual(model.shuttleRate, 0)
            XCTAssertEqual(model.time, 42)
        }
        #else
        throw XCTSkip("PlayerModel is macOS-only; WindowCloseTests covers the decision on Linux")
        #endif
    }

    /// A load that would reposition into playback must seek paused when the last window closes.
    func testLastWindowClosePausesAPendingLoadThatWouldResume() async throws {
        #if os(macOS)
        await MainActor.run {
            let model = PlayerModel()
            model.testingArmResumingLoad(at: 6.5)
            XCTAssertFalse(model.testingPendingLoadPauses)
            model.noteWindowOpened(.player)
            model.noteWindowClosed(.player)
            XCTAssertTrue(model.testingPendingLoadPauses)
            XCTAssertEqual(model.shuttleRate, 0)
        }
        #else
        throw XCTSkip("PlayerModel is macOS-only; WindowCloseTests covers the pending-load rule on Linux")
        #endif
    }

    /// Reopening the window restores this file's frame. Opening a different file does not replay it.
    func testNewFileDropsPreviousFrameAndReopenRestoresCurrent() async throws {
        #if os(macOS)
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("issue36-\(UUID().uuidString).mpg")
        FileManager.default.createFile(atPath: path.path, contents: Data([0]))
        defer { try? FileManager.default.removeItem(at: path) }
        await MainActor.run {
            let model = PlayerModel()
            model.testingRetainDisplayedFrame()
            model.noteWindowOpened(.player)
            model.noteWindowClosed(.player)

            var restored = 0
            model.frameHandler = { _ in restored += 1 }
            XCTAssertEqual(restored, 1)

            restored = 0
            model.open(url: path)
            model.frameHandler = nil
            model.frameHandler = { _ in restored += 1 }
            XCTAssertEqual(restored, 0)
        }
        #else
        throw XCTSkip("PlayerModel is macOS-only; WindowCloseTests covers frame restore on Linux")
        #endif
    }
}

#if os(macOS)
private enum NavMatrix {
    static func run(file: String) async throws {
        guard FileManager.default.fileExists(atPath: file) else {
            XCTFail("MPV_DIAG_FILE is missing: \(file)")
            return
        }
        guard let tools = ToolLocator.locate(
            resourceDirectory: Bundle.main.resourceURL,
            exists: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            XCTFail("ffprobe was not found")
            return
        }

        let report = try await FFprobeService(executable: tools.ffprobe).probeReport(path: file)
        let diag = report.diagnostics
        var lines: [String] = []
        var table: [String] = ["trial\tcommand\tbefore\tafter@1s\tverdict"]
        func keep(_ line: String) { lines.append(line) }

        keep("engine=MPVEngine vo=libmpv render=software. No headless vo=null path on this type.")
        keep("GOP targets use GOPStep.previous/next. Each target is issued twice: stepBack (video-sync=desync, hr-seek-framedrop=no) and seek absolute+exact. PlayerModel.stepGOP was not constructed; it would start a second core.")
        keep(diag.summary)
        print(diag.summary)

        let fps = diag.videoFrameRate ?? 29.97
        let frame = 1.0 / max(fps, 1)
        let engine = MPVEngine()
        let box = SnapshotBox()
        engine.onSnapshot = { box.store($0) }
        var changedHW = false
        defer {
            if changedHW {
                _ = engine.diagnosticSet("hwdec", "no")
            }
            engine.shutdown()
        }
        engine.start()
        engine.load(path: file)

        let opened = wait(seconds: 20) { box.loaded || box.failed != nil }
        if let message = box.failed {
            XCTFail("mpv failed to open: \(message)")
            return
        }
        guard opened else {
            XCTFail("mpv did not open \(file)")
            return
        }

        engine.perform(.pause)
        _ = wait(seconds: 2) { !engine.diagnosticProperty("time-pos").isEmpty || box.duration > 0 }
        let duration = (diag.formatDuration ?? 0) > 0 ? (diag.formatDuration ?? 0) : box.duration
        let origin = parkedOrigin(duration: duration)
        engine.perform(.seek(origin))
        settle(engine)
        let settled = parse(engine.diagnosticProperty("time-pos")) ?? origin
        let playback = engine.diagnosticProperty("playback-time")
        let demuxerStartText = engine.diagnosticProperty("demuxer-start-time")
        let hwdec = engine.diagnosticProperty("hwdec-current")
        let seekOffset = engine.diagnosticProperty("hr-seek-demuxer-offset")
        keep("settled time-pos=\(settled) playback-time=\(playback) demuxer-start-time=\(demuxerStartText) hwdec-current=\(hwdec) hr-seek-demuxer-offset=\(seekOffset) origin=\(origin) fps=\(fps)")
        print("settled time-pos=\(settled) playback-time=\(playback) demuxer-start-time=\(demuxerStartText) hwdec-current=\(hwdec) hr-seek-demuxer-offset=\(seekOffset)")

        func park() -> Double {
            engine.perform(.pause)
            engine.perform(.seek(settled))
            settle(engine)
            return parse(engine.diagnosticProperty("time-pos")) ?? settled
        }

        func trial(_ name: String, command: String, body: () -> Void) {
            let before = park()
            body()
            let samples = poll(engine)
            let after = samples.compactMap { parse($0.timePos) }.last
            let result = verdict(before: before, samples: samples, frame: frame)
            let afterText = after.map { String(format: "%.6f", $0) } ?? "nil"
            let row = "\(name)\t\(command)\t\(String(format: "%.6f", before))\t\(afterText)\t\(result)"
            table.append(row)
            print(row)
            keep(row)
            for sample in samples {
                keep("  t=\(String(format: "%.3f", sample.at)) time-pos=\(sample.timePos) playback-time=\(sample.playback)")
            }
        }

        let into = FrameBackStep.seekSource(frameStart: max(0, settled - frame), frameEnd: settled, fps: fps)
        trial("a-stepBack", command: "stepBack absolute+exact \(stamp(into)) video-sync=desync") {
            engine.stepBack(to: into)
        }
        trial("b-relative-1", command: "seek \(stamp(-frame)) relative+exact") {
            _ = engine.diagnosticCommand(["seek", stamp(-frame), "relative+exact"])
        }
        trial("b-relative-2", command: "seek \(stamp(-2 * frame)) relative+exact") {
            _ = engine.diagnosticCommand(["seek", stamp(-2 * frame), "relative+exact"])
        }
        trial("c-frame-back-step", command: "frame-back-step") {
            _ = engine.diagnosticCommand(["frame-back-step"])
        }

        changedHW = true
        let previousHW = engine.diagnosticProperty("hwdec-current")
        let hwRC = engine.diagnosticSet("hwdec", "no")
        keep("trial d set hwdec=no rc=\(hwRC) previous=\(previousHW)")
        let previousFrame = max(0, settled - frame)
        trial("d-hwdec-no", command: "hwdec=no seek \(stamp(previousFrame)) absolute+exact") {
            _ = engine.diagnosticCommand(["seek", stamp(previousFrame), "absolute+exact"])
        }
        let restoreRC = engine.diagnosticSet("hwdec", "no")
        changedHW = false
        keep("restored hwdec=no rc=\(restoreRC)")

        func gopTrial(_ name: String, command: String, body: () -> Void) {
            trial(name, command: command, body: body)
            let sync = engine.diagnosticProperty("video-sync")
            let line = "\(name) video-sync=\(sync)"
            keep(line)
            print(line)
        }

        if let rebased = GOPStep.previous(before: settled, keyframes: diag.rebasedKeyframes) {
            gopTrial("gop-rebased-stepBack", command: "stepBack absolute+exact \(stamp(rebased)) video-sync=desync hr-seek-framedrop=no") {
                engine.stepBack(to: rebased)
            }
            gopTrial("gop-rebased", command: "seek \(stamp(rebased)) absolute+exact rebased-keyframe") {
                _ = engine.diagnosticCommand(["seek", stamp(rebased), "absolute+exact"])
            }
        } else {
            keep("gop-rebased skipped: no previous rebased keyframe before \(settled)")
            print("gop-rebased\tskipped\t\t\tno-keyframe")
        }

        let demuxerStart = parse(demuxerStartText) ?? diag.formatStartTime ?? 0
        let absoluteNow = settled + (demuxerStart > 0.001 ? demuxerStart : diag.rebaseOffset)
        if let raw = GOPStep.previous(before: absoluteNow, keyframes: diag.rawKeyframes) {
            let adjusted = raw - demuxerStart
            keep("gop-raw rawPTS=\(raw) demuxer-start-time=\(demuxerStart) adjusted=\(adjusted)")
            gopTrial("gop-raw-adjusted-stepBack", command: "stepBack absolute+exact \(stamp(adjusted)) video-sync=desync hr-seek-framedrop=no") {
                engine.stepBack(to: adjusted)
            }
            gopTrial("gop-raw-adjusted", command: "seek \(stamp(adjusted)) absolute+exact raw-pts-minus-demuxer-start") {
                _ = engine.diagnosticCommand(["seek", stamp(adjusted), "absolute+exact"])
            }
        } else {
            keep("gop-raw skipped: no previous raw keyframe before absolute \(absoluteNow)")
            print("gop-raw-adjusted\tskipped\t\t\tno-keyframe")
        }

        let video = report.asset.streams.first { $0.codecType == "video" }
        await runPausedGOPCache(
            file: file,
            fps: fps,
            duration: duration,
            keyframes: diag.rebasedKeyframes,
            demuxerStart: demuxerStart,
            interlaced: report.asset.isInterlaced,
            playhead: settled,
            width: video?.width ?? 0,
            height: video?.height ?? 0,
            keep: keep
        )

        keep("")
        keep("summary")
        for row in table { keep(row) }
        let url = NavDiagnostics.diagnosticReportURL()
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
            print("wrote \(url.path)")
        } catch {
            XCTFail("could not write \(url.path): \(error)")
        }
    }

    /// Paused GOP cache: 15 steps each way, edge prefetch, and the play-handoff source time.
    /// Skipped with the rest of this type unless `MPV_DIAG_FILE` is set.
    private static func runPausedGOPCache(
        file: String,
        fps: Double,
        duration: TimeInterval,
        keyframes: [TimeInterval],
        demuxerStart: TimeInterval,
        interlaced: Bool,
        playhead: TimeInterval,
        width: Int,
        height: Int,
        keep: (String) -> Void
    ) async {
        guard width > 1, height > 1 else {
            keep("gop-cache skipped: probe has no video size")
            print("gop-cache skipped: probe has no video size")
            return
        }
        guard let tools = ToolLocator.locate(
            resourceDirectory: Bundle.main.resourceURL,
            exists: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            keep("gop-cache skipped: ffmpeg was not found")
            print("gop-cache skipped: ffmpeg was not found")
            return
        }
        let rate = fps > 1 ? fps : 30
        let frame = 1.0 / rate
        let window = GOPFrameCache.windowBounds(
            around: playhead,
            keyframes: keyframes,
            fps: rate,
            duration: max(duration, playhead + frame)
        )
        keep("gop-cache window=\(stamp(window.lowerBound))...\(stamp(window.upperBound)) interlaced=\(interlaced) demuxer-start=\(stamp(demuxerStart))")
        print("gop-cache window=\(stamp(window.lowerBound))...\(stamp(window.upperBound))")
        let decoder = GOPFrameDecoder(executable: tools.ffmpeg)
        let decoded: [RawVideoFrame]
        do {
            decoded = try await decoder.decode(
                filePath: file,
                windowStart: window.lowerBound,
                windowEnd: window.upperBound,
                fps: rate,
                width: width,
                height: height,
                isInterlaced: interlaced,
                demuxerStartTime: demuxerStart > 0.001 ? demuxerStart : 0
            )
        } catch {
            keep("gop-cache decode-error \(error)")
            print("gop-cache decode-error \(error)")
            return
        }
        var cache = GOPFrameCache()
        let generation = cache.generation
        for raw in decoded {
            let buffer = FrameBuffer(pixels: raw.pixels, width: raw.width, height: raw.height, stride: raw.stride)
            _ = cache.insert(CachedVideoFrame(sourceTime: raw.sourceTime, buffer: buffer), generation: generation)
        }
        let timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: file), duration: max(duration, 0.1))
        var time = min(playhead, timeline.duration)
        var displayed: TimeInterval?
        var hits = 0
        var misses = 0
        var prefetches = 0
        func step(_ direction: PausedStepDirection, label: String) {
            let result = PausedStepNavigator.step(
                timeline: timeline,
                timelineTime: time,
                direction: direction,
                fps: rate,
                cache: &cache,
                keyframes: keyframes,
                sourceDuration: max(duration, timeline.duration)
            )
            switch result {
            case .some(.hit(let cachedFrame, let point)):
                hits += 1
                time = point.timelineTime
                displayed = cachedFrame.sourceTime
                let prefetch = cache.needsPrefetch(at: cachedFrame.sourceTime, direction: direction, fps: rate)
                if prefetch { prefetches += 1 }
                let line = "gop-cache \(label) hit source=\(stamp(cachedFrame.sourceTime)) timeline=\(stamp(point.timelineTime)) prefetch=\(prefetch)"
                keep(line)
                print(line)
            case .some(.miss(let target, let prefetchWindow)):
                misses += 1
                time = target.timelineTime
                displayed = target.sourceTime
                let line = "gop-cache \(label) miss source=\(stamp(target.sourceTime)) window=\(stamp(prefetchWindow.lowerBound))...\(stamp(prefetchWindow.upperBound)) fallback=mpv"
                keep(line)
                print(line)
            case .none:
                let line = "gop-cache \(label) stayed timeline=\(stamp(time))"
                keep(line)
                print(line)
            }
        }
        for index in 1...15 { step(.backward, label: "left-\(index)") }
        for index in 1...15 { step(.forward, label: "right-\(index)") }
        let handoff = displayed ?? playhead
        let summary = "gop-cache summary hits=\(hits) misses=\(misses) prefetches=\(prefetches) play-handoff-source=\(stamp(handoff))"
        keep(summary)
        print(summary)
        NavDiagnostics.shared.log("gop-cache", summary)
    }

    private static func parkedOrigin(duration: TimeInterval) -> TimeInterval {
        if duration > 1 {
            return min(30, max(1, duration * 0.25))
        }
        return 1
    }

    private static func settle(_ engine: MPVEngine) {
        Thread.sleep(forTimeInterval: 0.2)
        let deadline = Date().addingTimeInterval(3)
        var last = engine.diagnosticProperty("time-pos")
        var stable = 0
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            let now = engine.diagnosticProperty("time-pos")
            let seeking = engine.diagnosticProperty("seeking")
            if now == last, !now.isEmpty, seeking == "no" || seeking.isEmpty {
                stable += 1
                if stable >= 3 { return }
            } else {
                stable = 0
            }
            last = now
        }
    }

    private static func poll(_ engine: MPVEngine) -> [(at: TimeInterval, timePos: String, playback: String)] {
        var samples: [(at: TimeInterval, timePos: String, playback: String)] = []
        let start = Date()
        while Date().timeIntervalSince(start) < 1.02 {
            let timePos = engine.diagnosticProperty("time-pos")
            let playback = engine.diagnosticProperty("playback-time")
            samples.append((Date().timeIntervalSince(start), timePos, playback))
            Thread.sleep(forTimeInterval: 0.05)
        }
        return samples
    }

    private static func verdict(before: Double, samples: [(at: TimeInterval, timePos: String, playback: String)], frame: Double) -> String {
        let values = samples.compactMap { parse($0.timePos) }
        guard let final = values.last else { return "no-time-pos" }
        let slack = frame * 0.5
        let wentBack = values.contains { $0 < before - slack }
        if wentBack && final >= before - slack { return "snapped-forward" }
        if final < before - slack { return "backward" }
        if final > before + slack { return "forward" }
        return "stayed"
    }

    private static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "none" { return nil }
        return Double(trimmed)
    }

    private static func stamp(_ time: TimeInterval) -> String {
        String(format: "%.6f", time)
    }

    private static func wait(seconds: TimeInterval, until ready: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if ready() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return ready()
    }
}

private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var failedMessage: String?
    private var sawFile = false
    private var durationValue = 0.0

    func store(_ snapshot: EngineSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        if let message = snapshot.failedMessage { failedMessage = message }
        if snapshot.fileLoaded { sawFile = true }
        if snapshot.duration > 0 { durationValue = snapshot.duration }
    }

    var failed: String? {
        lock.lock()
        defer { lock.unlock() }
        return failedMessage
    }

    var loaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sawFile
    }

    var duration: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return durationValue
    }
}

private enum HeldFrameIntegration {
    static func run() throws {
        let url = URL(fileURLWithPath: "/tmp/movie.mpg")
        let timeline = ProjectTimeline.whole(url: url, duration: 10)
        var cache = GOPFrameCache()
        var session = HeldStepState(displayedTimeline: 1, displayedSource: 1)
        var request: UInt64 = 0
        var window: ClosedRange<TimeInterval>?
        for _ in 0..<5 {
            let effect = session.press(
                direction: .forward,
                timeline: timeline,
                fps: 10,
                cache: &cache,
                keyframes: [0, 5, 10],
                sourceDuration: 10,
                knownFrames: [],
                decoderFailed: false
            )
            switch effect {
            case .startDecode(let id, let bounds, _, _):
                request = id
                window = bounds
            case .reuseDecode(let id, _, _):
                XCTAssertEqual(id, request)
                XCTAssertEqual(window, bounds(of: window))
            default:
                XCTFail("expected one decode reused across repeats, got \(String(describing: effect))")
                return
            }
        }
        XCTAssertEqual(session.pendingSource ?? -1, 1.5, accuracy: 1e-9)
        session.releaseKey()
        XCTAssertFalse(session.keyHeld)
        let shown = session.receive(
            requestID: request,
            frames: [frame(1.5)],
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertEqual(shown.shownSource ?? -1, 1.5, accuracy: 1e-9)
        let stale = session.receive(
            requestID: request,
            frames: [frame(1.6)],
            cache: &cache,
            generation: cache.generation,
            failed: false
        )
        XCTAssertTrue(stale.discarded)

        var failedSession = HeldStepState(displayedTimeline: 2, displayedSource: 2)
        guard case .startDecode(let failedID, _, let target, _) = failedSession.press(
            direction: .forward,
            timeline: timeline,
            fps: 10,
            cache: &cache,
            keyframes: [0, 5, 10],
            sourceDuration: 10,
            knownFrames: [],
            decoderFailed: false
        ) else {
            XCTFail("expected a fallback decode")
            return
        }
        let failure = failedSession.receive(
            requestID: failedID,
            frames: [],
            cache: &cache,
            generation: cache.generation,
            failed: true
        )
        XCTAssertEqual(failure.seekSource ?? -1, target, accuracy: 1e-9)
        let backSeek = FrameBackStep.seekSource(frameStart: 1.9, frameEnd: 2, fps: 10)
        let engine = MPVEngine()
        engine.stepExact(to: failure.seekSource ?? target)
        engine.stepBack(to: backSeek)
        engine.shutdown()
        NavDiagnostics.shared.log(
            "held-step",
            "integration request=\(request) seek=\(failure.seekSource ?? -1) back=\(backSeek)"
        )
    }

    private static func bounds(of window: ClosedRange<TimeInterval>?) -> ClosedRange<TimeInterval>? {
        window
    }

    private static func frame(_ time: TimeInterval) -> CachedVideoFrame {
        CachedVideoFrame(
            sourceTime: time,
            buffer: FrameBuffer(pixels: Data([1]), width: 1, height: 1, stride: 4)
        )
    }
}
#endif

private final class CommandTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func add(_ line: String) {
        lock.lock()
        storage.append(line)
        lock.unlock()
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
