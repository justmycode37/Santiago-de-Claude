// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Off the vehicle below ground, where no fix or only rough ones say so: by the steps the phone counts, and only at the stop where they want to get off.
struct OwnStepsTests {
    enum Fixes: CaseIterable, Sendable { case none, rough }

    /// - Parameters:
    ///   - walks: from when until when they walk (s from the arrival at their stop)
    /// - Returns: when they were out of it (s from that arrival)
    private func out(_ fixes: Fixes, walks: ClosedRange<Double>, seed: Int, until: Double = 120) -> Double? {
        var d = Dice(70_000 + seed)
        let line = RideLine.bends(9000), real = RealRide(
            line,
            stops: [300, 2600, 5200, 7600],
            from: 100_000,
            cruise: 20,
            dwell: 60
        ), hops = real.hops(&d, off: 3)
        var tracker = OwnTracker(), t = real.dep[0] - 30, steps = 0.0, told = 0.0
        tracker.plan(.init(id: "own", hops: hops, length: 150, isSure: true, from: 0, to: hops[1].nextSeq))
        let there = real.arr[2], dark = there - 25
        while t < there + until {
            t += 1
            let isWalking = walks.contains(t - there), acc = t < dark ? 8.0 : 40 + 20 * d.share()
            if t < dark || fixes == .rough, Int(t) % (t < dark ? 1 : 4) == 0 {
                let p = line.at(real.at(min(t, there + 20)))
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(p, east: d.bell(0.4 * acc), north: d.bell(0.4 * acc)),
                    accuracy: acc,
                    time: t * 1000,
                    speed: t < dark ? real.speed(t) : nil,
                    course: t < dark ? line.course(real.at(t)) : nil
                ))
            }
            if isWalking { steps += 1.8 }
            if t - told >= 3, steps > 0 { told = t; tracker.step(Int(steps), at: t) }
            _ = tracker.show(at: t)
            if t > there - 60, tracker.ride == nil { return t - there }
        }
        return nil
    }

    @Test(arguments: Fixes.allCases) func whoWalksOffIsOut(_ fixes: Fixes) {
        let all = (1 ... 20).map { out(fixes, walks: 8 ... 200, seed: $0) }, took = all.compactMap(\.self)
        print("OWN OFF \(fixes): out \(took.count) of \(all.count), \(whole(share(took, 0.5))) / \(whole(took.max() ?? .nan)) s after the arrival")
        #expect(took.count == all.count)
        #expect(took.allSatisfy { $0 > 5 && $0 < 60 }, "\(took.map { whole($0) })")
    }

    /// To the door before it halts, or through the coach on the way: they are still in it.
    @Test(arguments: Fixes.allCases) func whoWalksInItIsNot(_ fixes: Fixes) {
        for seed in 1 ... 20 {
            #expect(out(fixes, walks: -300 ... -2, seed: seed, until: 6) == nil)
        }
    }
}
