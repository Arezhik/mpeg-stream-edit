import Testing
@testable import ProcessRunner

@Suite("ProcessRunner Swift Testing pilot")
struct ProcessRunnerSwiftTests {
    @Test func progressFractionMidway() {
        let fraction = ProgressMath.fraction(
            step: 0,
            count: 1,
            outTimeUs: 5_000_000,
            duration: 10,
            ended: false
        )
        #expect(abs(fraction - 0.5) < 0.0001)
    }

    @Test func progressFractionUnknownDurationIsZero() {
        let fraction = ProgressMath.fraction(
            step: 0,
            count: 1,
            outTimeUs: 5_000_000,
            duration: 0,
            ended: false
        )
        #expect(fraction == 0)
    }

    @Test func progressFractionEndedIsOne() {
        let fraction = ProgressMath.fraction(
            step: 0,
            count: 1,
            outTimeUs: 0,
            duration: 10,
            ended: true
        )
        #expect(fraction == 1)
    }
}
