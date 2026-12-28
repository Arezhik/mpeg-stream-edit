import Testing
@testable import PlayerBridge

@Suite("PlayerBridge Swift Testing pilot")
struct PlayerBridgeSwiftTests {
    @Test func lFromPausePlaysForward1x() {
        var clock = PlaybackClock()
        let action = clock.handle(.l)
        #expect(action == .play(rate: 1))
        #expect(clock.rate == 1)
    }

    @Test func repeatedLDoublesUntil8() {
        var clock = PlaybackClock(rate: 1)
        #expect(clock.handle(.l) == .play(rate: 2))
        #expect(clock.handle(.l) == .play(rate: 4))
        #expect(clock.handle(.l) == .play(rate: 8))
        #expect(clock.handle(.l) == .play(rate: 8))
    }

    @Test func jFromForwardHalvesBeforeReverse() {
        var clock = PlaybackClock(rate: 4)
        #expect(clock.handle(.j) == .play(rate: 2))
        #expect(clock.handle(.j) == .play(rate: 1))
        #expect(clock.handle(.j) == .play(rate: -1))
    }
}
