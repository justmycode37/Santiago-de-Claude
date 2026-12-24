// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The last way home (tools/test_app_journey.mts, "The last way home").
final class LastWayTests: XCTestCase {
    private func at(_ hm: String) -> Double { SwissTime.moment(date: hm < "04" ? "2027-01-14" : "2027-01-13", time: hm)!.timeIntervalSince1970 }
    /// (a 10 min walk to its stop)
    private func way(_ dep: String) -> LastWay.Way { .init(leave: at(dep) - 600, ride: at(dep)) }
    private let here = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    private let key = LastWay.Key(evening: "2027-01-13", home: "h", options: .init(), lessOutside: false)

    /// What the engine says, asked for as the app does, every ten seconds.
    private struct Night {
        var now: Double, last: LastWay.Way, asks = 0
        var known: LastWay.Answer?, warning = LastWay.Warning(), line = ""
        var orders: [NoticeOrder] = []
        /// When each notification came, and what it said.
        var came: [String] = []
        private var booked: TripNotice?

        init(now: Double, last: LastWay.Way) { (self.now, self.last) = (now, last) }

        mutating func until(_ end: Double, from here: CLLocationCoordinate2D, _ key: LastWay.Key) {
            while now < end {
                if known?.isDue(now: now) ?? true { known = .init(from: here, key: key, at: now, isIn: true, way: last); asks += 1 }
                line = LastWay.Line(known!.way!, now: now).text
                if let b = booked, b.at! <= now { came.append(b.title); booked = nil }
                let new = warning.look(.way(known!.way!), now: now).orders
                orders += new
                for o in new {
                    switch o {
                    case .book(let n): if n.at == nil { came.append(n.title); booked = nil } else { booked = n }
                    case .cancel: booked = nil
                    }
                }
                now += 10
            }
        }
    }

    func testWarnedOnceAgainWhenItIsSoonerOrGoneAskedEveryMinuteFromTheWarningOn() {
        var n = Night(now: at("23:00"), last: way("00:11"))
        n.until(at("23:29"), from: here, key)
        XCTAssertEqual([n.line, "\(n.asks)"], ["Leave by 00:01", "3"], "every 10 min")
        XCTAssertEqual(n.came, [])
        XCTAssertEqual(n.orders, [.book(.init(id: "santiago.home", kind: .home, title: "Last way home: leave by 00:01", body: "", at: at("23:31")))], "booked ahead, once")
        n.until(at("23:35"), from: here, key)
        XCTAssertEqual(n.came, ["Last way home: leave by 00:01"])
        XCTAssertEqual([n.line, "\(n.asks)"], ["Leave in 27 min", "8"], "every minute from the warning on")
        n.last = way("23:56")
        n.until(at("23:37"), from: here, key)
        XCTAssertEqual(Array(n.came.dropFirst()), ["Last way home: leave by 23:46"], "cancelled: the one before, within a minute or so")
        n.until(at("23:57"), from: here, key)
        n.last = way("00:06")
        n.until(at("23:59"), from: here, key)
        XCTAssertEqual([n.line, "\(n.came.count)"], ["Time to leave", "2"], "only delayed, known after its old time")
        n.last = way("23:26")
        n.until(at("00:01"), from: here, key)
        XCTAssertEqual(n.line, "Left at 23:26")
        XCTAssertEqual(Array(n.came.dropFirst(2)), ["The last way home has already left, at 23:26"], "that one too, on the walk to its stop and after its old time")
        n.until(at("00:05"), from: here, key)
        XCTAssertEqual([n.came.count, n.asks], [3, 33], "said once")
    }

    func testABookedWarningMovesAndIsTakenBack() throws {
        var w = LastWay.Warning(), now = at("22:00")
        func booked(_ o: [NoticeOrder]) -> [String] { o.map { switch $0 { case .book(let n): Guidance.clock(n.at ?? 0); case .cancel(let id): "-\(id)" } } }
        XCTAssertEqual(booked(w.look(.way(way("00:11")), now: now).orders), ["23:31"])
        XCTAssertEqual(booked(w.look(.unknown, now: now).orders), [], "no position for a moment")
        XCTAssertEqual(booked(w.look(.way(way("00:16")), now: now).orders), ["23:36"], "delayed")
        // (kept over the end of the app)
        w = try JSONDecoder().decode(LastWay.Warning.self, from: JSONEncoder().encode(w))
        XCTAssertEqual(booked(w.look(.way(way("00:16")), now: now).orders), [])
        XCTAssertEqual(booked(w.look(.none, now: now).orders), ["-santiago.home"], "at home, or on the way")
        XCTAssertEqual(booked(w.look(.none, now: now).orders), [])
        XCTAssertEqual(booked(w.look(.way(way("00:16")), now: now).orders), ["23:36"])
        XCTAssertEqual(booked(w.look(.way(way("21:50")), now: now).orders), ["-santiago.home"], "all later ones are cancelled")
        // it has come with the app closed: said there, not once more
        _ = w.look(.way(way("00:16")), now: now)
        now = at("23:40")
        XCTAssertEqual(w.look(.unknown, now: now).said, "Last way home: leave by 00:06", "for a phone that lets no notification come")
        XCTAssertTrue(w.look(.way(way("00:16")), now: now) == ([], nil))
        XCTAssertTrue(w.look(.way(way("00:12")), now: now) == ([], nil), "4 minutes sooner")
        XCTAssertEqual(booked(w.look(.way(way("00:47")), now: at("00:05")).orders), ["00:07"], "more than half an hour later")
    }

    func testWhatIsKnownHoldsForAboutThePlaceAndAWhile() {
        let a = LastWay.Answer(from: here, key: key, at: at("22:00"), isIn: true, way: way("00:11")), east = { LiveGeo.offset(self.here, east: $0, north: 0) }
        XCTAssertEqual([a.isFor(east(490), key), a.isFor(east(510), key)], [true, false])
        var other = key
        other.options.maxWalkMin = 5
        XCTAssertFalse(a.isFor(here, other), "other settings")
        XCTAssertEqual(["22:09", "22:10"].map { a.isDue(now: at($0)) }, [false, true])
        var down = a
        down.isDown = true
        XCTAssertTrue(down.isDue(now: at("22:01")))
        // half an hour after its ride has left it is not asked for that often any more
        func after(_ hm: String, _ dep: String) -> Bool { LastWay.Answer(from: here, key: key, at: at(hm), isIn: true, way: way(dep)).isDue(now: at(hm) + 60) }
        XCTAssertEqual([after("23:32", "00:11"), after("00:39", "00:11"), after("00:41", "00:11")], [true, true, false])
    }

    func testTheWay() {
        func go(_ id: String, _ legs: [Kante_V1_Leg]) -> Journey { Journey(Fx.journey(id, legs)) }
        let t = UInt32(at("00:11")), ride = Fx.ride("r", line: Fx.s3, headsign: "Thun", from: Fx.call(1, "Bern", dep: t), to: Fx.call(9, "Thun", arr: t + 1800))
        let last = go("a", [Fx.walk(.access, dep: t - 600, arr: t), ride]), w = LastWay.Way(.init(last: last), maxWalkMin: 20)
        XCTAssertEqual([w?.leave, w?.ride], [at("00:01"), at("00:11")])
        XCTAssertEqual(w?.words, "The \(last.rides[0].line.label) at 00:11 from Bern")
        let foot = { (min: UInt32) in go("w", [Fx.walk(.direct, dep: t, arr: t + min * 60)]) }
        XCTAssertNil(LastWay.Way(.init(last: last, walk: foot(20)), maxWalkMin: 20), "home is no longer a walk than their maximum")
        XCTAssertNotNil(LastWay.Way(.init(last: last, walk: foot(21)), maxWalkMin: 20))
        XCTAssertNil(LastWay.Way(.init(), maxWalkMin: 20))
    }

    func testWhatTheOpenJourneySaysAndWhenTheWayIsPlannedFor() {
        let ends = LastWay.Back(way("00:11"), arrives: at("23:30")), late = LastWay.Back(way("00:11"), arrives: at("00:05"))
        XCTAssertEqual([ends.title, ends.detail], ["Last way home from there", "Leave by 00:01"])
        XCTAssertEqual([late.title, late.detail], ["You arrive after the last way home from there (00:01).", nil])
        XCTAssertEqual(LastWay.start(way("00:11"), movedM: 300, now: at("23:00")), at("23:56"), "300 m further on: 5 minutes earlier")
        XCTAssertNil(LastWay.start(way("00:11"), movedM: 300, now: at("23:57")), "now")
        XCTAssertNil(LastWay.start(nil, movedM: 0, now: 0))
    }

    func testRidingByThePositions() {
        let now = at("23:00")
        func fixes(_ mps: Double, age: Double = 0) -> [LiveFix] {
            (0..<10).map { i in LiveFix(coordinate: LiveGeo.offset(here, east: mps * Double(i), north: 0), accuracy: 5, time: (now - age - 9 + Double(i)) * 1000, speed: 0) }
        }
        XCTAssertTrue(LastWay.isRiding(fixes(10), now: now), "the phone says 0 at a stop")
        XCTAssertFalse(LastWay.isRiding(fixes(1.4), now: now))
        XCTAssertFalse(LastWay.isRiding(fixes(10, age: 100), now: now), "long ago")
        XCTAssertFalse(LastWay.isRiding([], now: now))
    }
}
