import Foundation
import XCTest
#if os(macOS)
import Observation
#endif
@testable import PlayerBridge

/// Issue #76: reading mapped keyframe times must not invalidate observation.
/// A warm cache still writes `keyframeCache` because `times` is `mutating`.
final class KeyframeObservationTests: XCTestCase {
    func testKeyframeCacheIsExcludedFromObservationWhileEditSourcesStayObserved() throws {
        let source = try playerModelSource()
        let lines = source.components(separatedBy: "\n")
        let cache = try XCTUnwrap(
            storedProperty(in: lines, named: "keyframeCache"),
            "PlayerModel is missing keyframeCache"
        )
        XCTAssertTrue(
            cache.contains("@ObservationIgnored"),
            "keyframeCache must be @ObservationIgnored so a cache hit does not notify. Declaration: \(cache)"
        )

        for name in ["openedURL", "asset", "timeline"] {
            let declaration = try XCTUnwrap(
                storedProperty(in: lines, named: name),
                "PlayerModel is missing \(name)"
            )
            XCTAssertFalse(
                declaration.contains("@ObservationIgnored"),
                "\(name) must stay observed so loads and edits still refresh keyframe ticks. Declaration: \(declaration)"
            )
        }
    }

    #if os(macOS)
    func testRepeatedKeyframeReadsDoNotNotifyAfterTheCacheIsWarm() async {
        await MainActor.run {
            let model = installedModel(keyframes: [0, 0.5, 1, 2, 2.5, 4])
            XCTAssertEqual(model.keyframeTimes, [0, 0.5, 1, 2, 2.5, 4])

            let flag = ObservationFlag()
            trackKeyframes(of: model, flag: flag)
            for _ in 0..<8 {
                _ = model.keyframeTimes
            }
            XCTAssertFalse(flag.fired)
        }
    }

    func testKeyframeSourceChangeNotifiesAndReturnsTheNewIndex() async {
        await MainActor.run {
            let model = installedModel(keyframes: [0, 0.5, 1, 2, 2.5, 4])
            _ = model.keyframeTimes

            let flag = ObservationFlag()
            trackKeyframes(of: model, flag: flag)
            model.testingReplaceKeyframes([0, 3])
            XCTAssertTrue(flag.fired)
            XCTAssertEqual(model.keyframeTimes, [0, 3])
        }
    }

    func testTimelineEditNotifiesAndReturnsMappedKeyframes() async {
        await MainActor.run {
            let model = installedModel(keyframes: [0, 0.5, 1, 2, 2.5, 4])
            _ = model.keyframeTimes

            let flag = ObservationFlag()
            trackKeyframes(of: model, flag: flag)
            model.testingRemoveTimeline(from: 2, to: 4)
            XCTAssertTrue(flag.fired)
            XCTAssertEqual(model.keyframeTimes, [0, 0.5, 1, 2])
        }
    }

    private func installedModel(keyframes: [TimeInterval]) -> PlayerModel {
        let model = PlayerModel()
        model.testingInstallKeyframeSource(
            url: URL(fileURLWithPath: "/tmp/issue76-keyframes.mpg"),
            keyframes: keyframes,
            duration: 10
        )
        return model
    }

    private func trackKeyframes(of model: PlayerModel, flag: ObservationFlag) {
        withObservationTracking {
            MainActor.assumeIsolated {
                _ = model.keyframeTimes
            }
        } onChange: {
            flag.fire()
        }
    }
    #endif

    private func playerModelSource() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PlayerBridge/PlayerModel.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The declaration line plus an attribute on the line above it.
    private func storedProperty(in lines: [String], named name: String) -> String? {
        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard let range = trimmed.range(of: "private var \(name)") else { continue }
            let after = trimmed[range.upperBound...]
            if let first = after.first, first.isLetter || first.isNumber || first == "_" {
                continue
            }
            var declaration = trimmed
            if index > 0 {
                let previous = lines[index - 1].trimmingCharacters(in: .whitespaces)
                if previous.hasPrefix("@") {
                    declaration = previous + " " + declaration
                }
            }
            return declaration
        }
        return nil
    }
}

#if os(macOS)
private final class ObservationFlag: @unchecked Sendable {
    private(set) var fired = false

    func fire() {
        fired = true
    }
}
#endif
