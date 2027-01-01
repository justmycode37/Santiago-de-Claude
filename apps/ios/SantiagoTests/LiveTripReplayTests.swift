// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// A whole journey played through, a fix a second with the jitter of a phone: to the stop, a late bus through a tunnel, a change
/// that no longer holds, the next train instead, and home.
final class LiveTripReplayTests: XCTestCase {
    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }
    private let start = Town.noon
    private var busDep: Double { start + 360 }
    private var busArr: Double { busDep + 400 }
    private var trainDep: Double { busArr + 300 }

    /// 300 m to the bus, 4 km east with it, 100 m to the train, 9 km on, 200 m home.
    private func journey(train name: String = "1", leaves: Double) -> [Kante_V1_Leg] {
        let q = T.stop(1, "q", "Bern, Zytglogge", at(300, 0), at: busDep, live: true), mid = T.stop(
            2,
            "m",
            "Bern, Rosengarten",
            at(2300, 0),
            at: busDep + 200,
            live: true
        )
        let r = T.stop(3, "r", "Bern, Ostring", at(4300, 0), at: busArr, live: true)
        let s = T.stop(1, "s", "Ostring", at(4300, 100), at: leaves, live: true, label: "2"), z = T.stop(
            4,
            "z",
            "Thun",
            at(13_300, 100),
            at: leaves + 450,
            live: true,
            label: "1"
        )
        return [
            T.walk(.access, [at(0, 0), at(300, 0)], dep: start + 60, seconds: 230, to: q),
            T.ride("10", q, r, via: [mid]),
            T.walk(.transfer, [at(4300, 0), at(4300, 100)], dep: busArr, seconds: 125, from: r, to: s),
            T.ride(name, s, z, category: "S", mode: .rail),
            T.walk(.egress, [at(13_300, 100), at(13_300, 300)], dep: leaves + 450, seconds: 154, from: z),
        ]
    }

    /// What was said, each thing once.
    private struct Log {
        var titles: [String] = [], pocket = Pocket()
        /// Every second, as the app goes round; and what would still ring for each stop if iOS ended the app then.
        var ifClosed: [(at: Double, rings: [(stop: String, at: Double)])] = []
        mutating func add(_ m: Traveller) {
            if let t = m.says?.title, !titles.contains(t) { titles.append(t) }
            pocket.look(m)
            ifClosed.append((m.now, Array(pocket.booked.values)))
        }
    }
    private var seed: UInt64 = 7
    private func jitter(_ m: Double) -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return (Double(seed >> 33) / Double(1 << 31) * 2 - 1) * m
    }
    /// From one place to another in a straight line, a fix a second; `tunnel`: the seconds without any.
    private func go(
        _ m: inout Traveller,
        _ log: inout Log,
        from a: (Double, Double),
        to b: (Double, Double),
        _ t0: Double,
        _ t1: Double,
        tunnel: ClosedRange<Double>? = nil
    ) {
        var t = t0
        while t <= t1 {
            let f = t1 > t0 ? (t - t0) / (t1 - t0) : 1
            if tunnel?.contains(t) == true { m.wait(until: t) } else { m.fix(
                a.0 + (b.0 - a.0) * f + jitter(4),
                a.1 + (b.1 - a.1) * f + jitter(4),
                t,
                acc: 8
            ) }
            log.add(m)
            t += 1
        }
    }

    func testAWholeJourneyWithADelayATunnelAndAMissedChange() throws {
        var m = Traveller(journey(leaves: trainDep), to: "Home", pin: at(13_300, 300)), log = Log()
        log.add(m)

        // to the stop, and there until the bus comes, two minutes late
        func bus(late: Double, atEnd: Double, observed: UInt32? = nil) {
            m.live(0, state: observed == nil ? .predicted : .observed, observed: observed) { t in
                for k in t.calls.indices {
                    let s = UInt32(k == 0 ? late : atEnd)
                    (t.calls[k].arr, t.calls[k].dep) = (t.calls[k].aimedArr + s, t.calls[k].aimedDep + s)
                }
            }
        }
        go(&m, &log, from: (0, 0), to: (300, 0), start + 60, start + 290)
        let dep = busDep + 120, arr = busArr + 240, tunnel = (dep + 130) ... (dep + 210)
        bus(late: 120, atEnd: 120)
        XCTAssertEqual(m.says?.late, 2)
        go(&m, &log, from: (300, 0), to: (300, 0), start + 291, dep)
        XCTAssertEqual(log.titles, ["Walk to Bern, Zytglogge", "Bern, Zytglogge"])

        // aboard, 80 s of it in a tunnel: on with the bus, never back. It loses two minutes more: the train waits for nobody, five
        // minutes to change, four of them gone, and the walk takes 125 s
        bus(late: 120, atEnd: 120, observed: 1)
        var last = 0.0, t = dep
        while t < arr {
            let e = 300 + 4000 * (t - dep) / (arr - dep)
            if tunnel.contains(t) { m.wait(until: t) } else { m.fix(e + jitter(4), jitter(4), t, acc: 8, speed: 8) }
            if Int(t - dep) % 30 == 0 { t > dep + 300 ? bus(late: 120, atEnd: 240, observed: 2) : bus(
                late: 120,
                atEnd: 120,
                observed: 1
            ) }
            log.add(m)
            let share = m.f.share(now: t)
            // (out of the tunnel GPS corrects where the timetable had taken them)
            if t < dep + 300, t < tunnel.upperBound || t > tunnel.upperBound + 5 { XCTAssertGreaterThanOrEqual(
                share,
                last - 0.004,
                "\(t - dep) s aboard"
            ) }
            last = share
            if t == dep + 200 {
                let p = try XCTUnwrap(m.f.progress(now: t))
                XCTAssertEqual(p.i, 1)
                XCTAssertGreaterThan(p.kmIn, 1.2, "in the tunnel, on with the bus")
            }
            t += 1
        }
        XCTAssertFalse(m.f.track?.off ?? true)
        XCTAssertEqual(Array(log.titles.dropFirst(2)), ["Get off at Ostring", "Not enough time to change at Ostring"])

        // out, and over to the platform as the train leaves
        go(&m, &log, from: (4300, 0), to: (4300, 100), arr, arr + 80)
        m.live(1, state: .observed, observed: 1)
        go(&m, &log, from: (4300, 100), to: (4300, 100), arr + 81, trainDep + 100)
        XCTAssertEqual(m.says?.action, .missed)
        XCTAssertEqual(m.says?.title, "Missed S1?")
        XCTAssertEqual(m.says?.details, ["It left at \(Guidance.clock(trainDep))"])
        XCTAssertTrue(m.says?.replan == true)
        XCTAssertEqual(m.f.surePlace(now: m.now).place?.i, 2)

        // the next one, half an hour later, planned from where they are
        let next = trainDep + 1800
        m.f = m.f.on(JourneyTimeline(
            Journey(Fx.journey("next", Array(journey(train: "31", leaves: next)[2...]))),
            destination: "Home"
        ))
        // In the pocket all the way: it has rung once for the bus, 90 s before it is there, and not after they have got off. The alarm for the train that left without them is taken back.
        let bus = "Bern, Ostring"
        XCTAssertEqual(log.pocket.rung.map(\.stop), [bus])
        XCTAssertEqual(arr - (log.pocket.rung.first?.at ?? 0), 90, accuracy: 2)
        XCTAssertEqual(log.pocket.takenBack.map(\.stop), ["Thun"])
        XCTAssertTrue(log.pocket.booked.isEmpty)
        // Had iOS ended the app at any second before: once too, and before the bus is there; by what was known then, so sooner while nobody knew how late it would be.
        for c in log.ifClosed {
            let left = c.rings.filter { $0.stop == bus }.map { arr - $0.at }, said = c.at >= arr - 90
            XCTAssertEqual(left.count, said ? 0 : 1, "\(c.at - dep) s aboard")
            guard let left = left.first else { continue }
            let most = c.at >= dep + 330 ? 92.0 : c
                .at >= start + 291 ? 212 : 332 // (all of its delay is known, two minutes of it, none)
            XCTAssertTrue((60 ... most).contains(left), "\(c.at - dep) s aboard: \(left) s before")
        }
        let pocket = log.pocket
        log = Log()
        log.pocket = pocket
        go(&m, &log, from: (4300, 100), to: (4300, 100), next - 60, next)
        XCTAssertEqual(m.says?.action, .wait)
        XCTAssertEqual(m.says?.title, "Platform 2")
        go(&m, &log, from: (4300, 100), to: (13_300, 100), next, next + 450)
        go(&m, &log, from: (13_300, 100), to: (13_300, 300), next + 460, next + 620)
        XCTAssertEqual(m.says?.title, "You have arrived")
        XCTAssertEqual(m.f.view?.settled, true)
        XCTAssertEqual(log.titles, ["Platform 2", "Get off at Thun", "Walk to Home", "You have arrived"])
        XCTAssertEqual(log.pocket.rung.map(\.stop), [bus, "Thun"], "and once for the next train")
        XCTAssertEqual(next + 450 - (log.pocket.rung.last?.at ?? 0), 90, accuracy: 3)
        XCTAssertTrue(log.pocket.booked.isEmpty)
    }
}
