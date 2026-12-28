// LOGIC_TEST
import Testing
@testable import Santiago

struct LiveNetworkTests {
    private let t0 = ContinuousClock.now
    private func at(_ s: Double) -> ContinuousClock.Instant {
        t0 + .seconds(s)
    }

    @Test func aShortGapIsNotSaid() {
        var n = NetworkWatch()
        n.look(isOnline: true, at: at(0))
        n.look(isOnline: false, at: at(1))
        n.look(isOnline: false, at: at(9))
        #expect(!n.isOffline(at: at(10.9)) && n.isOffline(at: at(11)))
        n.look(isOnline: true, at: at(12))
        n.look(isOnline: false, at: at(13))
        #expect(!n.isOffline(at: at(22)), "counted from the last time it went")
    }

    @Test func itsReturnIsAskedForOnceAndNotAtEveryFlicker() {
        var n = NetworkWatch(), asked = 0
        n.look(isOnline: true, at: at(0))
        #expect(!n.isDue(at: at(0)), "it was there all along")
        // gone and back every second, for twenty seconds
        for s in 1 ... 20 {
            n.look(isOnline: s % 2 == 0, at: at(Double(s)))
            if n.isDue(at: at(Double(s))) { asked += 1; n.asked(at: at(Double(s))) }
        }
        #expect(asked == 4) // (after 2, 8, 14 and 20)
        #expect(!n.isDue(at: at(60)))
    }

    @Test func whatIsUnderWayMayStillAnswer() {
        var n = NetworkWatch()
        n.asked(at: at(0))
        n.look(isOnline: false, at: at(1))
        n.look(isOnline: true, at: at(8))
        #expect(n.isDue(at: at(8)))
        n.answered()
        #expect(!n.isDue(at: at(8)))
    }
}
