// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Walk rerouting of apps/web/tests/test_walk_nav.mts, part A: noise, a parallel street, no way there, the engine down, late answers,
/// a change with a moved platform, coarse GPS, missed rides, and where a step was left.
final class LiveTripRerouteTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }
    private let NOW = Town.noon + 3600
    private var DEP: Double { NOW + 600 }

    private func town(
        live: Bool = true,
        via: JourneyVia? = nil,
        category: String = "B",
        answer: ((WalkAsk) -> Traveller.Answer)? = nil
    ) -> Traveller {
        let q = T.stop(1, "q", "Bern, Zytglogge", at(300, 0), at: DEP, live: live), r = T.stop(
            2,
            "r",
            "Bern, Kornhausplatz",
            at(300, -500),
            at: DEP + 300,
            live: live
        )
        var m = Traveller([
            T.walk(.access, [at(0, 0), at(100, 0), at(200, 0), at(300, 0)], dep: NOW, seconds: 230, to: q),
            T.ride("10", q, r, category: category, mode: category == "S" ? .rail : .bus),
            T.walk(.egress, [at(300, -500), at(300, -520)], dep: DEP + 300, seconds: 20, from: r),
        ], to: "Kunsthaus", pin: at(300, -520), via: via)
        if let answer { m.answer = answer }
        return m
    }
    private func approx(_ a: WalkAsk) -> Traveller.Answer {
        .walk(Town.way(a.request, approxStart: 1))
    }
    /// Along the way for 60 m, then up a side street.
    @discardableResult
    private func walkOff(_ m: inout Traveller, upTo: Double,
                         course: Bool = false) -> (out: [Traveller.Shown], t: Double)
    {
        var out = (0 ..< 10).map { m.fix(min(Double($0) * 6.5, 60), 0, NOW + Double($0) * 5) }
        let n = Int((upTo + 0.01) / 1.3), t = NOW + 60 / 1.3
        for k in 0 ..< n { out.append(m.fix(
            60,
            1.3 * Double(k + 1),
            t + Double(k + 1),
            speed: course ? 1.3 : nil,
            course: course ? 3 : nil
        )) }
        return (out, t + Double(n))
    }
    private func start(_ m: Traveller, _ i: Int = 0) -> (e: Double, n: Double) {
        T.en(m.f.trip.steps[i].lines[0][0])
    }

    func testNoiseAsksForNothing() {
        var m = town(), s: [Traveller.Shown] = (0 ..< 16).map { m.fix(Double($0) * 6.5, 0, NOW + Double($0) * 5) },
            t = NOW + 100 / 1.3
        for p in [(105.0, 40.0), (106, 1), (110, 50), (111, 52)] { t += 1; s.append(m.fix(p.0, p.1, t)) }
        for k in 0 ..< 22 { t += 1; s.append(m.fix(112 + Double(k) * 1.3, 0, t)) }
        XCTAssertTrue(m.asked.isEmpty)
        XCTAssertFalse(s.contains { $0.off || $0.isOff })
    }

    func testAnotherStreetIsTakenAsTheWay() throws {
        var m = town()
        let w = walkOff(&m, upTo: 50, course: true)
        XCTAssertEqual(m.asked.count, 1)
        let r = m.asked[0].ask.request, from = T.en(r.from.pos)
        XCTAssertEqual(r.from.heading, 3)
        XCTAssertEqual(from.e, 60, accuracy: 1)
        XCTAssertTrue(from.n > 32 && from.n < 46, "\(from.n)")
        XCTAssertEqual(r.to.quay, "q")
        XCTAssertEqual(Double(r.time), m.asked[0].at.rounded(.down))
        XCTAssertGreaterThan(r.limitS, 0)
        XCTAssertFalse(w.out.contains { $0.off || $0.isOff })
        XCTAssertEqual(start(m).n, from.n, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(w.out.last).done, 110, accuracy: 3)
        XCTAssertEqual(m.f.trip.steps[0].lines.count, 1)
        m.fix(60, 60, w.t + 8)
        let a = m.fix(150, 60, w.t + 80), b = m.fix(250, 60, w.t + 156)
        XCTAssertEqual(a.says?.metres ?? 0, 210, accuracy: 1)
        XCTAssertEqual(b.says?.metres ?? 0, 110, accuracy: 1)
        XCTAssertGreaterThanOrEqual(b.done, 297)
        XCTAssertEqual(m.asked.count, 1)
        let eta = try XCTUnwrap(m.f.trip.steps[0].reroute).eta
        XCTAssertEqual(eta, m.now + 110 / 1.3, accuracy: 1.5)
        XCTAssertEqual(m.f.trip.steps[0].t1, eta)
    }

    func testWhereTheEngineHasThemOnNoWayTheyAreOffTheRoute() throws {
        var m = town(answer: approx)
        let w = walkOff(&m, upTo: 56), last = try XCTUnwrap(w.out.last), lastOn = try XCTUnwrap(m.f.track?.lastOn)
        XCTAssertEqual(m.asked.count, 1)
        XCTAssertEqual(start(m).e, 0, accuracy: 0.5)
        XCTAssertTrue(m.f.walked.isEmpty)
        XCTAssertTrue(last.off && last.isOff)
        XCTAssertEqual(lastOn.i, 0)
        XCTAssertEqual(lastOn.kmIn * 1000, 60, accuracy: 25)
        let on = (0 ..< 45).map { m.fix(60 + Double($0) * 1.3, 58, w.t + Double($0) + 1) }
        XCTAssertGreaterThanOrEqual(m.asked.count, 2)
        XCTAssertTrue(on.allSatisfy(\.isOff), "not taken back while asking again")
    }

    func testTheEngineDownIsAskedAgainAfterHalfAMinute() {
        var m = town { _ in .down }
        let w = walkOff(&m, upTo: 56)
        XCTAssertEqual(m.asked.count, 1)
        XCTAssertEqual(w.out.last?.isOff, true)
        for k in 0 ..< 40 { m.fix(60 + Double(k) * 1.3, 58, w.t + Double(k) + 1) }
        XCTAssertEqual(m.asked.count, 2)
        XCTAssertEqual(m.asked[1].at - m.asked[0].at, 31, accuracy: 1.01)
        m = town()
        let v = walkOff(&m, upTo: 50)
        for k in 0 ..< 25 { m.fix(60 - Double(k + 1) * 2, 50, v.t + Double(k) + 1) }
        XCTAssertGreaterThanOrEqual(m.asked.count, 2)
        XCTAssertGreaterThanOrEqual(m.asked[1].at - m.asked[0].at, 10)
    }

    func testAnAnswerThatComesTooLateIsLeftOut() {
        // the trip's lines have changed meanwhile
        var m = town { _ in .none }
        var w = walkOff(&m, upTo: 50)
        m.f.relaid()
        m.give(m.asked[0].ask, .walk(T.way(m.asked[0].ask.request)))
        XCTAssertTrue(m.f.walked.isEmpty)
        // on the bus
        m = town { _ in .none }
        for k in 0 ..< 21 { m.fix(Double(k) * 13, 0, NOW + Double(k) * 10) }
        for k in 0 ..< 38 { m.fix(260, 1.3 * Double(k + 1), NOW + 201 + Double(k)) }
        XCTAssertEqual(m.asked.count, 1)
        for k in 0 ..< 4 { m.fix(300, -20 - Double(k) * 40, DEP + 10 + 3 * Double(k)) }
        m.give(m.asked[0].ask, .walk(T.way(m.asked[0].ask.request)))
        XCTAssertEqual(m.f.track?.i, 1)
        XCTAssertTrue(m.f.walked.isEmpty)
        // back on the way
        m = town { _ in .none }
        w = walkOff(&m, upTo: 46)
        XCTAssertEqual(m.asked.count, 1)
        m.fix(60, 20, w.t + 15)
        m.fix(64, 5, w.t + 26)
        m.give(m.asked[0].ask, .walk(T.way(m.asked[0].ask.request)))
        XCTAssertTrue(m.f.walked.isEmpty)
    }

    func testAChangeIsRoutedAgainAndSoIsItsMovedPlatform() throws {
        let arr = NOW + 300, dep = arr + 600
        let i = T.stop(2, "i", "Bern, Rathaus", at(0, 0), at: arr, live: true), j = T.stop(
            1,
            "j",
            "Bern, Theaterplatz",
            at(300, 0),
            at: dep,
            live: true
        )
        var m = Traveller([
            T.ride("a", T.stop(1, "q", "Bern, Zytglogge", at(300, 0), at: NOW, live: true), i),
            T.walk(.transfer, [at(0, 0), at(100, 0), at(200, 0), at(300, 0)], dep: arr, seconds: 230, from: i, to: j),
            T.ride("b", j, T.stop(2, "r", "Bern, Kornhausplatz", at(300, -500), at: dep + 300, live: true)),
        ], to: "Kornhausplatz", pin: at(300, -500))
        XCTAssertEqual(m.f.trip.steps[1].kind, .change)
        var t = arr + 5
        m.fix(0, 0, t)
        for k in 1 ... 9 { t += 5; m.fix(Double(k) * 6.5, 0, t) }
        for k in 1 ... 38 { t += 1; m.fix(60, 1.3 * Double(k), t) }
        func spare() throws -> Double {
            try XCTUnwrap(m.f.trip.spare(at: 1, place: m.f.track?.snap.place, now: m.now))
                .seconds
        }
        let s0 = try spare()
        XCTAssertEqual(m.asked.count, 1)
        XCTAssertNotNil(m.f.walked[1])
        XCTAssertEqual(s0, dep - m.now - Double(T.way(m.asked[0].ask.request).durationS), accuracy: 15)
        let walked = m.f.walkedKm(1), from = start(m, 1)
        m.live(1) { $0.calls[0].dep = UInt32(dep + 120) }
        XCTAssertEqual(m.asked.count, 1, "a delay keeps the walk")
        XCTAssertEqual(try spare(), s0 + 120, accuracy: 2)
        m.live(1) { c in
            c.calls[0].dep = UInt32(dep + 120)
            c.calls[0].quay.id = "j2"
            c.calls[0].quay.pos = Kante_V1_Coord(self.at(300, 40))
        }
        XCTAssertEqual(m.asked.count, 2)
        let r = m.asked[1].ask.request
        XCTAssertEqual(T.en(r.from.pos).n, from.n, accuracy: 0.1)
        XCTAssertEqual(r.to.quay, "j2")
        XCTAssertEqual(Double(r.time), m.now.rounded(.down))
        XCTAssertEqual(Double(r.limitS), dep + 120 - m.now, accuracy: 1)
        XCTAssertEqual(m.f.walkedKm(1), walked)
        XCTAssertLessThan(LiveGeo.distM(try XCTUnwrap(m.f.trip.steps[1].footEnd), at(300, 40)), 1)
        for p in [(150.0, 60.0), (300, 60), (300, 40)] { t += 60; m.fix(p.0, p.1, t) }
        let there = try XCTUnwrap(m.f.trip.steps[1].got?.at)
        XCTAssertTrue(there >= t - 60 && there <= t, "\(t - there)")

        // the via is where they change: its stay counts from when they got there
        m.f.trip.via = JourneyVia(
            place: .init(title: "J", latitude: at(300, 40).latitude, longitude: at(300, 40).longitude, kanteID: "st:j"),
            stayS: 900
        )
        t += 240; m.fix(300, 41, t)
        let stayed = try spare()
        XCTAssertEqual(stayed, dep + 120 - there - 900, accuracy: 1)
        t += 5; m.fix(270, 60, t)
        XCTAssertFalse(m.f.isViaDone(now: m.now) || m.f.isViaDone(onBoard: true, now: m.now))
        for p in [(280.0, 75.0), (300, 200), (300, 41)] { t += 5; m.fix(p.0, p.1, t) }
        XCTAssertEqual(m.f.trip.steps[1].got?.at, there)
        XCTAssertEqual(try spare(), stayed, accuracy: 1)
        for n in [200.0, 205, 210, 215] { t += 10; m.fix(300, n, t) }
        XCTAssertEqual(m.f.trip.steps[1].got?.at, there)
        for p in [(340.0, 40.0), (300, 41)] { t += 30; m.fix(p.0, p.1, t) }
        XCTAssertEqual(try spare(), stayed, accuracy: 1)
        m.wait(until: m.now + 120)
        XCTAssertFalse(m.f.isViaDone(now: m.now), "GPS is gone")
        m.f.trip.via = nil

        // boarded: when they got to the end of the walk stays as it was
        let eta = m.f.trip.steps[1].reroute?.eta
        m.fix(300, 10, dep + 140)
        m.fix(300, -40, dep + 150)
        m
            .live(1) {
                $0.calls[0].dep = UInt32(dep + 180); $0.calls[0].quay.id = "j2"; $0.calls[0].quay
                    .pos = Kante_V1_Coord(self.at(
                        300,
                        40
                    ))
            }
        XCTAssertEqual(m.f.track?.i, 2)
        XCTAssertEqual(m.f.trip.steps[1].reroute?.eta, eta)
    }

    func testSparseFixesOffTheWayAreOffTheRoute() {
        var m = town()
        for k in 0 ..< 10 { m.fix(Double(k) * 6.5, 0, NOW + Double(k) * 5) }
        let s = (0 ..< 4).map { m.fix(60 + 15 * Double($0), 60, NOW + 60 / 1.3 + 12 * Double($0 + 1)) }
        XCTAssertTrue(m.asked.isEmpty)
        XCTAssertTrue(s[2].isOff && s[3].isOff)
        m = town()
        for k in 0 ..< 10 { m.fix(Double(k) * 6.5, 0, NOW + Double(k) * 5) }
        let t = NOW + 60 / 1.3, u = [(38.0, 10.0), (46, 11), (46.5, 12), (47, 13)].map { m.fix(60, $0.0, t + $0.1) }
        XCTAssertEqual(m.asked.count, 1)
        XCTAssertFalse(u.contains(where: \.isOff))
    }

    func testAWalkToTheDestinationGetsItsArrivalFromTheNewWay() throws {
        var m = Traveller(
            [T.walk(.direct, [at(0, 0), at(100, 0), at(200, 0), at(300, 0)], dep: NOW, seconds: 230)],
            to: "Kunsthaus",
            pin: at(300, 0)
        )
        let w = walkOff(&m, upTo: 50), left = LiveGeo.lengthKm(m.f.trip.steps[0].lines[0]) * 1000 - (50 - start(m).n)
        XCTAssertEqual(m.asked.count, 1)
        XCTAssertEqual(try XCTUnwrap(m.f.trip.steps[0].reroute).eta, m.now + left / 1.3, accuracy: 2)
        XCTAssertEqual(
            try XCTUnwrap(m.f.trip.steps[1].time),
            try XCTUnwrap(m.f.trip.steps[0].reroute).eta,
            accuracy: 60
        )
        let s = m.fix(150, 60, w.t + 100)
        XCTAssertEqual(s.says?.metres ?? 0, 210, accuracy: 1)
        XCTAssertEqual(s.says?.title, "Walk to Kunsthaus")
        XCTAssertEqual(try XCTUnwrap(m.f.trip.steps[0].reroute).eta, m.now + 210 / 1.3, accuracy: 2)
    }

    func testOnCoarseGPS() {
        var seed = 3.0
        func wob() -> Double {
            seed = (seed * 16807)
                .truncatingRemainder(dividingBy: 2_147_483_647); return (seed / 2_147_483_647 - 0.5) * 30
        }
        func box(_ m: inout Traveller, _ acc: Double) -> [Traveller.Shown] {
            var way: [(Double, Double)] = (0 ..< 47).map { (Double($0) * 1.3, 0.0) }
            way += (0 ..< 47).map { (60.0, Double($0) * 1.3) }
            way += (0 ..< 62).map { (60.0 + Double($0) * 1.3, 60.0) }
            return way.enumerated().map { k, p in let e = p.0 + wob(); return m.fix(
                e,
                p.1 + wob(),
                NOW + Double(k + 1),
                acc: acc
            ) }
        }
        var m = town()
        XCTAssertFalse(box(&m, 45).contains(where: \.isOff))
        XCTAssertEqual(m.asked.count, 1)
        XCTAssertGreaterThan(T.en(m.asked[0].ask.from).n, 35)
        m = town()
        let drift = (0 ..< 154).map { k -> Traveller.Shown in
            let e = Double(k) * 1.3 + wob(), n: Double = k > 50 && k < 75 ? 50 * sin(Double(k - 50) / 25 * .pi) : 0
            return m.fix(e, n + wob(), NOW + Double(k + 1), acc: 45)
        }
        XCTAssertTrue(m.asked.isEmpty)
        XCTAssertFalse(drift.contains(where: \.isOff))
        m = town()
        XCTAssertFalse(box(&m, 80).contains(where: \.isOff))
        XCTAssertTrue(m.asked.isEmpty)
    }

    func testWhenABusHasGoneWithoutThem() {
        var m = town(live: false)
        let wait = m.fix(300, 3, DEP + 270).says
        XCTAssertEqual(wait?.action, .wait)
        XCTAssertTrue(wait?.leaves?.contains("no departure reported yet") == true)
        m.live()
        XCTAssertEqual(m.fix(300, 2, DEP + 360).says?.action, .wait)
        XCTAssertEqual(m.fix(300, 3, DEP + 900).says?.action, .wait)
        m = town(live: false)
        m.now = DEP + 60
        m.live(state: .observed, observed: 1)
        XCTAssertEqual(m.fix(300, 3, DEP + 100).says?.title, "Missed 10?")
        XCTAssertEqual(m.says?.details, ["It left at \(Guidance.clock(DEP))"])
        for (live, ok, missed) in [(true, 120.0, 250.0), (false, 420, 485)] {
            m = town(live: live)
            m.now = DEP + ok
            if live { m.live() }
            XCTAssertNotEqual(m.fix(150, 0, DEP + ok).says?.action, .missed)
            if live { m.now = DEP + missed; m.live() }
            XCTAssertEqual(m.fix(152, 0, DEP + missed).says?.action, .missed, "live: \(live)")
        }
    }

    func testAStartPickedElsewhereLeavesThemAloneUntilTheyAreThere() {
        var m = town()
        m.f.startsElsewhere = true
        XCTAssertEqual(m.fix(0, 900, NOW).i, -1)
        XCTAssertEqual(m.fix(100, 0, NOW + 100 / 1.3).i, 0)
    }

    // MARK: Where a step was left

    func testWhenTheyGotToTheStopAndOffTheBus() throws {
        var m = town(), first: Double?
        for k in 0 ... 46 {
            let e = Double(k) * 6.5, s = m.fix(e, 0, NOW + e / 1.3)
            if e == 260 { XCTAssertEqual(s.i, 0); XCTAssertNil(m.f.trip.steps[0].got) }
            if first == nil, 300 - e < 30 { first = m.now }
        }
        XCTAssertEqual(try XCTUnwrap(m.f.trip.steps[0].got).at, try XCTUnwrap(first), accuracy: 0.01)
        m.fix(260, 0, NOW + 300 / 1.3 + 5)
        XCTAssertEqual(try XCTUnwrap(m.f.trip.steps[0].got).at, try XCTUnwrap(first), accuracy: 0.01)
        for k in 0 ... 8 { m.fix(300, -50 * Double(k), DEP + 30 * Double(k)) }
        XCTAssertEqual(m.f.track?.i, 1)
        XCTAssertNil(m.f.trip.steps[1].got)
        m.fix(300, -460, DEP + 290)
        XCTAssertEqual(try XCTUnwrap(m.f.trip.steps[1].got).at, DEP + 290, accuracy: 0.01)
    }

    func testTheViaIsBehindOnlyOnceItsStayIsOver() throws {
        let q = JourneyVia(
            place: .init(title: "Zytglogge", latitude: at(300, 0).latitude, longitude: at(300, 0).longitude,
                         kanteID: "st:q"),
            stayS: 600
        )
        var m = town(via: q)
        for k in 0 ... 30 { m.fix(Double(k) * 6.5, 0, NOW + Double(k) * 5) }
        let t1 = try XCTUnwrap(m.f.trip.steps[0].t1)
        m.fix(300, 0, t1 + 300)
        XCTAssertEqual(m.f.trip.steps[0].got?.at, t1)
        for k in 1 ... 4 { m.fix(300, 100, t1 + 300 + 10 * Double(k)) }
        m.fix(300, 2, t1 + 350)
        XCTAssertEqual(m.f.trip.steps[0].got?.at, t1)
        XCTAssertFalse(m.f.isViaDone(now: m.now))
        m.fix(300, 300, t1 + 420)
        m.fix(305, 300, t1 + 425)
        XCTAssertFalse(m.f.isViaDone(now: m.now))
        m.fix(310, 300, t1 + 610)
        XCTAssertEqual(m.f.track?.off, true)
        XCTAssertTrue(m.f.isViaDone(now: m.now), "off the way, and the stay is over")

        for train in [true, false] {
            let r = JourneyVia(
                place: .init(title: "Kornhausplatz", latitude: at(300, -500).latitude,
                             longitude: at(300, -500).longitude, kanteID: "st:r"),
                stayS: 600
            )
            m = town(via: r, category: train ? "S" : "B")
            for k in 0 ... 6 { m.fix(300, -60 * Double(k), DEP + 30 * Double(k)) }
            m.fix(300, -420, DEP + 300)
            m.fix(301, -420, DEP + 360)
            XCTAssertEqual(m.f.trip.steps[1].got?.at, train ? m.f.trip.steps[1].t1 : nil, "train: \(train)")
            XCTAssertFalse(m.f.isViaDone(now: m.now))
        }
    }

    func testPastAViaThatWasNoStop() throws {
        let v = at(200, 0), q = T.stop(1, "q", "Bern, Zytglogge", at(200, 200), at: NOW + 154 + 900 + 154 + 120),
            pin = at(
                200,
                -300
            )
        let via = JourneyVia(place: .init(title: "Pin", latitude: v.latitude, longitude: v.longitude), stayS: 0)
        func legs() -> [Kante_V1_Leg] {
            [
                T.walk(.toVia, [at(0, 0), at(100, 0), v], dep: NOW, seconds: 154),
                T.walk(.fromVia, [v, at(200, 100), at(200, 200)], dep: NOW + 1054, seconds: 154, to: q),
                T.ride("10", q, T.stop(2, "r", "Bern, Kornhausplatz", pin, at: NOW + 1700))
            ]
        }
        var m = Traveller(legs(), to: "Kornhausplatz", pin: pin, via: via)
        m.answer = { _ in .down }
        for k in 0 ... 25 { m.fix(Double(k) * 6.5, 0, NOW + Double(k) * 5) }
        var t = NOW + 150
        let seen = m.now
        m.fix(200, 4, t)
        for k in 1 ... 20 { t += 7.7; m.fix(200, 10 * Double(k), t) }
        let got = try XCTUnwrap(m.f.trip.steps[0].got)
        XCTAssertTrue(got.at >= seen && got.at <= seen + 25)
        XCTAssertTrue(m.f.isViaDone(now: m.now))

        m = Traveller(legs(), to: "Kornhausplatz", pin: pin, via: via)
        m.fix(0, 0, NOW)
        m.wait(until: NOW + 274)
        XCTAssertFalse(m.f.isViaDone(now: m.now), "GPS lost: not known")
    }
}
