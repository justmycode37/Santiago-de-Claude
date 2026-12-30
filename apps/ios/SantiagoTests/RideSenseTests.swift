// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Rough fixes are enough to see that somebody goes in a vehicle, and only then better ones are asked for.
struct RideSenseTests {
    /// Goes at `mps` with a fix each `every` seconds that is off by up to its error, and says when better ones are wanted.
    private func wanted(_ mps: Double, for s: Double, every: Double = 10, accuracy: Double = 80,
                        seed: Int = 1) -> [Double]
    {
        var sense = RideSense(), dice = Dice(seed), out: [Double] = []
        for t in stride(from: 0, to: s, by: every) {
            let at = LiveGeo.offset(
                .init(latitude: 47, longitude: 8),
                east: mps * t + dice.bell(accuracy * 0.6),
                north: dice.bell(accuracy * 0.6)
            )
            sense.take(LiveFix(coordinate: at, accuracy: accuracy, time: (1000 + t) * 1000))
            if sense.wants(isRiding: false, at: 1000 + t) { out.append(t) }
        }
        return out
    }

    @Test func aTrainIsSeenWithinAMinuteOrTwo() {
        for seed in 1 ... 20 {
            #expect((wanted(25, for: 300, seed: seed).first ?? .infinity) <= 60)
            #expect((wanted(12, for: 300, seed: seed).first ?? .infinity) <= 120)
        }
    }
    @Test func whoWalksOrSitsStillIsNot() {
        for seed in 1 ... 20 { for mps in [0, 1.5, 3] { #expect(wanted(mps, for: 1200, seed: seed).isEmpty) } }
    }
    /// It goes on through a stop, and ends some minutes after they have got off.
    @Test func itEndsAWhileAfter() {
        var sense = RideSense()
        let rides = sense.wants(isRiding: true, at: 1000), stands = sense.wants(isRiding: false, at: 1200),
            over = sense.wants(isRiding: false, at: 1241)
        #expect(rides && stands && !over)
    }
}

/// When better fixes are worth it, asked of Rust by itself.
struct RideSense {
    let session = OwnSession()
    func take(_ f: LiveFix) {
        _ = session.ask(.sense, f.time / 1000) { $0.fix = OwnWire.seen(f) }
    }
    func wants(isRiding: Bool, at now: Double) -> Bool {
        session.ask(.sense, now) { $0.isProven = isRiding }!.wantsGps
    }
}
