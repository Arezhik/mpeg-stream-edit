import XCTest
import MediaCore
@testable import ProcessRunner

final class ExportQueueTests: XCTestCase {
    func testQueueRunsOneThenTheNext() {
        var queue = ExportQueue(concurrency: 1)
        queue.enqueue(source: URL(fileURLWithPath: "/a.mpg"), output: URL(fileURLWithPath: "/a.cut.mpg"))
        queue.enqueue(source: URL(fileURLWithPath: "/b.mpg"), output: URL(fileURLWithPath: "/b.cut.mpg"))
        let first = queue.runnableIDs()
        XCTAssertEqual(first.count, 1)
        queue.markRunning(first[0])
        XCTAssertTrue(queue.runnableIDs().isEmpty)
        queue.markFinished(first[0])
        let next = queue.runnableIDs()
        XCTAssertEqual(next.count, 1)
        XCTAssertNotEqual(next[0], first[0])
    }

    func testQueueRunsTwoCopyJobsAndHoldsTheThird() {
        var queue = ExportQueue(concurrency: 2)
        for name in ["a", "b", "c"] {
            queue.enqueue(source: URL(fileURLWithPath: "/\(name).mpg"), output: URL(fileURLWithPath: "/\(name).cut.mpg"))
        }
        let started = queue.runnableIDs()
        XCTAssertEqual(started.count, 2)
        for id in started { queue.markRunning(id) }
        XCTAssertTrue(queue.runnableIDs().isEmpty)
        queue.markFinished(started[0])
        XCTAssertEqual(queue.runnableIDs().count, 1)
    }

    func testConcurrencyStaysBetweenOneAndTwo() {
        var queue = ExportQueue(concurrency: 8)
        XCTAssertEqual(queue.concurrency, 2)
        queue.setConcurrency(0)
        XCTAssertEqual(queue.concurrency, 1)
        queue.enqueue(source: URL(fileURLWithPath: "/a.mpg"), output: URL(fileURLWithPath: "/a.cut.mpg"))
        queue.enqueue(source: URL(fileURLWithPath: "/b.mpg"), output: URL(fileURLWithPath: "/b.cut.mpg"))
        XCTAssertEqual(queue.runnableIDs().count, 1)
    }

    func testCancelRemovesAWaitingJobFromTheSlots() {
        var queue = ExportQueue(concurrency: 1)
        queue.enqueue(source: URL(fileURLWithPath: "/a.mpg"), output: URL(fileURLWithPath: "/a.cut.mpg"))
        queue.enqueue(source: URL(fileURLWithPath: "/b.mpg"), output: URL(fileURLWithPath: "/b.cut.mpg"))
        let first = queue.runnableIDs()[0]
        queue.markCancelled(first)
        XCTAssertEqual(queue.job(first)?.state, .cancelled)
        XCTAssertNotEqual(queue.runnableIDs().first, first)
    }

    func testFinishedProgressDoesNotMoveADoneJob() {
        var queue = ExportQueue(concurrency: 1)
        queue.enqueue(source: URL(fileURLWithPath: "/a.mpg"), output: URL(fileURLWithPath: "/a.cut.mpg"))
        let id = queue.runnableIDs()[0]
        queue.markRunning(id)
        queue.setFraction(id, 0.4)
        queue.markFinished(id)
        queue.setFraction(id, 0.2)
        XCTAssertEqual(queue.job(id)?.state, .finished)
        XCTAssertEqual(queue.job(id)?.fraction ?? 0, 1, accuracy: 0.000_1)
    }

    func testCopyBesideTheSourceDoesNotUseTheSourcePath() {
        let source = URL(fileURLWithPath: "/tmp/show.mpg")
        let output = BatchPaths.output(for: source)
        XCTAssertEqual(output.path, "/tmp/show.cut.mpg")
        XCTAssertNotEqual(output.path, source.path)
        let program = BatchPaths.output(for: URL(fileURLWithPath: "/tmp/tape.VOB"))
        XCTAssertEqual(program.path, "/tmp/tape.cut.vob")
        let other = BatchPaths.output(for: URL(fileURLWithPath: "/tmp/clip.mkv"))
        XCTAssertEqual(other.path, "/tmp/clip.cut.mpg")
    }

    func testFolderListingKeepsMpegAndSkipsOtherFiles() {
        let files = BatchPaths.sources(in: URL(fileURLWithPath: "/in"), names: ["a.mpg", "notes.txt", ".hidden.mpg", "b.VOB"])
        XCTAssertEqual(files.map(\.lastPathComponent), ["a.mpg", "b.VOB"])
    }

    func testPrepareBlocksAnOverwriteAndWarnsOnMP4() {
        let timeline = ProjectTimeline.whole(url: URL(fileURLWithPath: "/in.mpg"), duration: 2)
        let blocked = ExportPrep.prepare(
            timeline: timeline,
            preset: .losslessTrim,
            outputPath: "/in.mpg",
            streams: [],
            scratchDirectory: ""
        )
        guard case .blocked(let error) = blocked, case .overwritesSource = error else {
            return XCTFail("expected overwrite, got \(blocked)")
        }
        XCTAssertEqual(ExportPrep.message(for: error), "That would overwrite the source.")

        let mp4 = ExportPrep.prepare(
            timeline: timeline,
            preset: .losslessTrim,
            outputPath: "/out.mp4",
            streams: [],
            scratchDirectory: ""
        )
        guard case .ready(let warned) = mp4 else { return XCTFail("\(mp4)") }
        XCTAssertEqual(warned.warning, "MPEG-2 stream copy into .mp4 often fails. Use .mpg, .vob, or .ts.")

        let mpg = ExportPrep.prepare(
            timeline: timeline,
            preset: .losslessTrim,
            outputPath: "/out.mpg",
            streams: [],
            scratchDirectory: ""
        )
        guard case .ready(let plain) = mpg else { return XCTFail("\(mpg)") }
        XCTAssertNil(plain.warning)
        XCTAssertEqual(plain.steps.count, 1)
        XCTAssertTrue(plain.steps[0].arguments.contains("vob"))
        XCTAssertFalse(warned.steps[0].arguments.contains("vob"))
    }

    func testTwoSpansNeedScratchAndThenPlan() {
        XCTAssertFalse(ExportPrep.needsScratch(segmentCount: 1))
        XCTAssertTrue(ExportPrep.needsScratch(segmentCount: 2))
        let timeline = ProjectTimeline(segments: [
            EditSegment(sourceURL: URL(fileURLWithPath: "/in.mpg"), inPoint: 0, outPoint: 1),
            EditSegment(sourceURL: URL(fileURLWithPath: "/in.mpg"), inPoint: 3, outPoint: 4),
        ])
        let missing = ExportPrep.prepare(
            timeline: timeline,
            preset: .losslessJoin,
            outputPath: "/out.mpg",
            streams: [],
            scratchDirectory: ""
        )
        guard case .blocked(let missingError) = missing, case .missingScratchDirectory = missingError else {
            return XCTFail("expected scratch, got \(missing)")
        }
        let ready = ExportPrep.prepare(
            timeline: timeline,
            preset: .losslessTrim,
            outputPath: "/out.mpg",
            streams: [],
            scratchDirectory: "/tmp/mse-scratch"
        )
        guard case .ready(let plan) = ready else { return XCTFail("\(ready)") }
        XCTAssertGreaterThan(plan.steps.count, 1)
        XCTAssertNil(plan.warning)
        XCTAssertTrue(plan.steps[0].arguments.contains("mpegts"))
        XCTAssertFalse(plan.steps[0].arguments.contains("vob"))
        XCTAssertTrue(plan.steps.last?.arguments.contains("vob") ?? false)
    }
}
