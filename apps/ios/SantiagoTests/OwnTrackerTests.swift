// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// What it costs to find which vehicle they are in. Whether it is the right one is tested where the rules are: `engine/rust/crates/rules/tests/own`.
struct OwnTrackerTests {
    /// Three hundred vehicles around, an answer each few seconds: who sits still costs next to nothing, and who goes little.
    @Test func manyAroundCostLittle() {
        let far = RideLine.bends(9000)
        let all = (0 ..< 300).map { n in
            var dice = Dice(n)
            let real = RealRide(far.beside(Double(n % 40) * 8), stops: [300, 8600], from: 100_000),
                hop = real.hops(&dice)[0]
            return OwnTracker.Near(id: "\(n)", hop: hop, length: 40)
        }
        func seconds(_ tracker: inout OwnTracker, _ t: Double, _ all: [OwnTracker.Near]) -> Double {
            let c = ContinuousClock().measure { tracker.know(all, at: t) }
            return Double(c.components.seconds) + Double(c.components.attoseconds) / 1e18
        }
        func goes(_ tracker: inout OwnTracker, _ mps: Double) {
            for k in 0 ..< 60 {
                tracker.take(LiveFix(
                    coordinate: far.at(2000 + mps * Double(k)),
                    accuracy: 6,
                    time: (100_100 + Double(k)) * 1000,
                    speed: mps
                ))
            }
        }
        var still = OwnTracker(), going = OwnTracker()
        goes(&still, 0)
        goes(&going, 12)
        let a = seconds(&still, 100_161, all), b = seconds(&going, 100_161, all), c = seconds(&going, 100_166, all)
        print("OWN know 300: still \(ms(a)), going \(ms(b)), again \(ms(c)) ms")
        // (by how much is what counts: a slow machine is slow at all of it. Rust is told of all of them each time, but their lines are read once.)
        #expect(a < b && c < b)
    }
    private func ms(_ s: Double) -> String {
        String(format: "%.2f", s * 1000)
    }
}
