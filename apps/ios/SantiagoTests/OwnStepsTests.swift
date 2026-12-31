// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Two corners of being in and out of a vehicle that no ride in `engine/rust/crates/rules/tests/own` has: there the steps, the signals and the stops are tested.
struct OwnStepsTests {
    /// Taken out of their own tram in a jam, wrongly, and it is minutes later after that than anybody knows: from its next stop on they are in it again.
    @Test func aWrongGoodbyeInAJamDoesNotLast() {
        for seed in 1 ... 20 {
            var d = Dice(71_970 + seed)
            let line = RideLine.bends(8000), real = RealRide(
                line, stops: [200, 1500, 3000, 7000], from: 100_000, cruise: 12, slower: [(2000, 2300, 1.5)]
            )
            var hops = real.hops(&d, off: 3, beside: 3, mode: .tram)
            hops[1].arr -= 175
            (hops[2].dep, hops[2].arr) = (hops[2].dep - 175, hops[2].arr - 175)
            var tracker = OwnTracker(), t = real.dep[0] - 30, isOut = false, back: Double?
            tracker.plan(.init(id: "own", hops: hops, length: 36, isSure: true, from: 0, to: hops[2].nextSeq))
            while t < real.arr[3] - 5 {
                t += 1
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(real.at(t)), east: d.bell(2), north: d.bell(2)),
                    accuracy: 8, time: t * 1000, speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(real.at(t)) : nil
                ))
                _ = tracker.show(at: t)
                if !isOut, real.at(t) > 2030 { isOut = true; tracker.leave(t, .beside) }
                if isOut, back == nil, real.at(t) > 2300, tracker.ride?.id == "own" { back = real.at(t) - 3000 }
            }
            #expect(back.map { $0 < 900 } == true, "seed \(seed): \(back ?? -1) m")
        }
    }

    /// A rough fix had the dot 60 m too far on as they were known to be in it, and it halts: the dot is with it a few seconds later.
    @Test func theDotDoesNotHangAheadOfOneThatHalts() throws {
        var d = Dice(72_000)
        let line = RideLine.bends(3000), real = RealRide(line, stops: [200, 1500, 2800], from: 100_000, cruise: 12)
        let way = OwnWay(mode: .tram)
        way.take(real.hops(&d, off: 0, mode: .tram))
        func fix(_ t: Double) -> LiveFix {
            LiveFix(coordinate: line.at(900), accuracy: 6, time: t * 1000, speed: 0)
        }
        var ride = OwnRide(
            id: "own", way: way, length: 36, at: fix(200_000), place: 700, seat: 0,
            entry: .init(body: nil, dot: 760, east: 0, north: 0)
        ), last = Double.infinity
        for k in 0 ..< 150 {
            let t = 200_000 + Double(k) / 10
            if k % 10 == 0 { ride.take(fix(t)) }
            let now = ride.show(at: t), dot = now.s + ride.seatDrawn + ride.ahead
            #expect(k == 0 || last - dot < 6, "no leap back")
            last = dot
        }
        #expect(!ride.isEntering)
        #expect(abs(last - 700) < 15, "\(last)")
    }
}
