// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The vehicle the phone is in among the others on the map, and what the app knows of a ride's vehicle by itself.
struct OwnVehicleTests {
    init() throws {
        try RulesDoor.open()
    }

    private let zero = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    private func at(_ e: Double, _ n: Double = 0) -> CLLocationCoordinate2D {
        LiveGeo.offset(zero, east: e, north: n)
    }
    private func way(_ pts: CLLocationCoordinate2D...) -> HopWayData {
        HopWayData(path: Polyline.encode(
            pts,
            precision: Polyline.hopPrecision
        ))
    }
    private func train(_ id: String, _ hop: VehicleHop) -> MapVehicle {
        MapVehicle(
            id: id,
            hop: hop,
            make: .of(mode: .rail, category: "S", operator: "SBB", name: "S1"),
            line: ShownLine(category: "S", number: "1"),
            headsign: ""
        )
    }
    private func east(_ c: CLLocationCoordinate2D) -> Double {
        LiveGeo.xy(c, from: zero).x
    }

    /// Two trains on one track, by their times one in the other: the other one makes way, whichever is in front.
    @Test(arguments: [-60.0, 60]) func theOthersMakeWay(ahead: Double) throws {
        let line = way(at(0), at(8000)), hop = VehicleHop(
            from: at(0),
            to: at(8000),
            dep: 0,
            arr: 400,
            nextSeq: 2,
            way: line,
            mode: .rail
        )
        var late = hop
        (late.dep, late.arr) = (hop.dep - ahead / 20, hop.arr - ahead / 20)
        let all = [train("own", hop), train("other", late)], layout = VehicleLayout()
        layout.own = (
            "own",
            { t in .init(hop: hop, f: t * 20 / 8000, before: nil, speed: 20) }
        )
        var placed: [VehicleLayout.Placed] = []
        for k in 0 ..< 400 {
            let t = 100 + Double(k) / 20
            layout.step(all, at: t, clock: t)
            placed = layout.place(all, clock: t) { _, _ in .yes }
            let own = try #require(placed.first { $0.vehicle.id == "own" })
            #expect(abs(east(own.middle) - t * 20) < 1, "it is where the phone says")
            #expect(own.seen.count == own.cars?.count, "all of it")
        }
    }

    /// Its tracks are read while they are under way, nine metres beside the line it was sent with. With Reduce Motion it comes over only as it drives, though neither the clock's tick nor the camera's own step says so; else unseen, at once.
    @Test(arguments: [false, true]) func itsTrackIsKnownBetterOnTheWay(isCalm: Bool) throws {
        let sent = way(at(0), at(8000)), layout = VehicleLayout(), known = 110.0
        var better = sent
        better.path = EncodedPath(try #require(sent.path).text, laid: LiveLine([at(0, 9), at(8000, 9)]))
        func hop(_ t: Double) -> VehicleHop {
            VehicleHop(
                from: at(0),
                to: at(8000),
                dep: 0,
                arr: 400,
                nextSeq: 2,
                way: t < known ? sent : better,
                mode: .rail
            )
        }
        layout.own = ("own", { t in .init(hop: hop(t), f: t * 20 / 8000, before: nil, speed: 20) })
        var last = 0.0, most = 0.0, changes = 0
        for k in 0 ..< 300 {
            let t = 105 + Double(k) / 10, all = [train("own", hop(t))]
            if k % 10 == 0 { layout.step(all, at: t, clock: t, focus: "own") }
            layout.step(one: all[0], at: t, clock: t)
            layout.step(all, at: t, clock: t, led: "own", isCalm: isCalm)
            let own = try #require(layout.place(all, clock: t) { _, _ in .yes }.first)
            #expect(abs(east(own.middle) - t * 20) < 1, "it is where the phone says")
            let aside = LiveGeo.xy(own.middle, from: zero).y
            (most, last) = (max(most, abs(aside - last)), aside)
            changes += own.shown.change == nil ? 0 : 1
        }
        #expect(abs(last - 9) < 0.1, "on it at the end: \(last) m")
        // (two metres in a picture, at most 4 cm to the side for each)
        #expect(isCalm ? most < 0.1 && changes == 0 : most > 8 && changes > 3, "\(most) m, \(changes) pictures")
    }

    /// The box round two rides was small enough for the engine, but not with its margin: then nobody was asked, and the ride's own train was missing.
    @Test func aLongJourneyHasItsVehicles() throws {
        func c(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D {
            .init(latitude: lat, longitude: lon)
        }
        let first = [c(47.5000, 8.7240), c(47.3780, 8.5400)], second = [c(47.3780, 8.5400), c(46.9490, 7.4390)],
            both = try #require(LiveBox.watched([first]))
        #expect(both.contains(point: first[0]))
        let box = try #require(LiveBox.watched([first, second])), asked = try #require(box.cover()).box
        #expect(asked.isAskable)
        #expect(asked.contains(point: first[0]) && asked.contains(point: first[1]))
        // one that is as large as the engine answers for by itself is asked for with next to none
        let long = LiveBox(south: 46.95, west: 7.44, north: 47.5, east: 8.72)
        #expect(long.isAskable && !long.padded(0.3).isAskable)
        #expect(long.cover()?.box.contains(long) == true)
        #expect(LiveBox(south: 46, west: 6, north: 47.5, east: 9).cover() == nil)
    }

    private func call(_ seq: UInt32, _ p: CLLocationCoordinate2D, arr: UInt32?, dep: UInt32?) -> Kante_V1_StopCall {
        var c = Kante_V1_StopCall()
        c.seq = seq
        c.quay.pos = Kante_V1_Coord(p)
        if let arr { c.arr = arr }
        if let dep { c.dep = dep }
        return c
    }

    /// The vehicle of a ride by itself: at its first stop, between two, at one, and gone.
    @Test func theRideHasItsVehicleWithoutAnAnswer() throws {
        var line = Kante_V1_Line()
        line.mode = .rail
        let path = [at(0), at(1000), at(2000), at(5000)], calls = [
            call(3, path[0], arr: nil, dep: 100),
            call(4, path[2], arr: 200, dep: 240),
            call(6, path[3], arr: 400, dep: nil)
        ]
        let hops = OwnPlan.hops(calls, path, [0, 2, 3], line), bodies = VehicleBodies()
        #expect(hops.map(\.nextSeq) == [4, 6])
        func east(_ t: Double) throws -> Double {
            self.east(bodies.position(try #require(OwnPlan.hop(hops, at: t)), at: t))
        }
        #expect(OwnPlan.hop(hops, at: 5) == nil && OwnPlan.hop(hops, at: 500) == nil)
        #expect(abs(try east(60)) < 1)
        #expect(abs(try east(150) - 1000) < 30)
        #expect(abs(try east(220) - 2000) < 1)
        #expect(abs(try east(320) - 3500) < 60)
        #expect(OwnPlan.hop(hops, at: 150)?.onward?.nextSeq == 6)
        #expect(OwnPlan.hop(hops, at: 320)?.behind != nil)
    }

    @Test func theTimesFollowThePlaceOfTheVehicle() {
        var trip = Kante_V1_Trip()
        trip.calls = [
            call(3, at(0), arr: nil, dep: 100),
            call(4, at(2000), arr: 200, dep: 240),
            call(6, at(5000), arr: 400, dep: nil)
        ]
        let now = OwnPlan.corrected(trip, by: [.init(seq: 4, arr: 380, dep: 405), .init(seq: 6, arr: 565, dep: nil)])
        #expect(now.calls.map { $0.hasArr ? $0.arr : 0 } == [0, 380, 565])
        #expect(now.calls[1].dep == 405 && now.calls[1].aimedArr == 200 && now.calls[1].hasForecast(arrival: true))
        #expect(now.calls[0] == trip.calls[0])
        #expect(OwnPlan.corrected(trip, by: []) == trip)
    }

    /// The journey is looked at again only where a time by the place is another one than it shows, by a quarter of a minute.
    @Test func onlyOtherTimesAreNews() {
        var trip = Kante_V1_Trip()
        trip.calls = [call(3, at(0), arr: nil, dep: 100), call(4, at(2000), arr: 200, dep: nil)]
        func isNews(_ arr: Double) -> Bool {
            OwnPlan.isNews([.init(seq: 4, arr: arr, dep: nil)], for: trip)
        }
        #expect(isNews(380) && !OwnPlan.isNews([], for: trip))
        trip = OwnPlan.corrected(trip, by: [.init(seq: 4, arr: 380, dep: nil)])
        #expect(!isNews(380) && !isNews(394) && !isNews(366))
        #expect(isNews(396) && isNews(364))
    }

    /// Without a signal it is as late as it was when it was seen last: nobody observes that.
    @Test func whatIsReckonedIsNotObserved() {
        var trip = Kante_V1_Trip()
        trip.calls = [call(3, at(0), arr: nil, dep: 100), call(4, at(2000), arr: 200, dep: nil)]
        trip.liveInfo.state = .timetable
        #expect(OwnPlan.corrected(trip, by: [.init(seq: 4, arr: 380, dep: nil)], isSeen: true).liveInfo
            .state == .observed)
        #expect(OwnPlan.corrected(trip, by: [.init(seq: 4, arr: 380, dep: nil)], isSeen: false).liveInfo
            .state == .predicted)
        trip.liveInfo.state = .predicted
        #expect(OwnPlan.corrected(trip, by: [.init(seq: 4, arr: 380, dep: nil)], isSeen: false).liveInfo
            .state == .predicted)
    }

    /// "16:19", "16:19 +1" and "16:20 +1" within a minute: another minute is said only once it is clearly another one, and seconds are never far off.
    @Test func theMinuteThatIsSaidIsSteady() {
        var own = OwnTimes(), said: [Double] = [], dice = Dice(4)
        for k in 0 ..< 120 { said.append(own.take(
            [.init(seq: 4, arr: 60_000 + 8 * sin(Double(k) / 3) + dice.bell(3), dep: nil)],
            of: "a"
        )[0].arr) }
        #expect(Set(said.dropFirst().map { Int($0 / 60) }).count == 1)
        #expect(said.allSatisfy { abs($0 - 60_000) < 40 })
        // clearly later, clearly earlier
        #expect(own.take([.init(seq: 4, arr: 60_085, dep: 60_100)], of: "a")[0] == .init(
            seq: 4,
            arr: 60_085,
            dep: 60_100
        ))
        #expect(own.take([.init(seq: 4, arr: 60_055, dep: nil)], of: "a")[0].arr == 60_060)
        #expect(own.take([.init(seq: 4, arr: 60_030, dep: nil)], of: "a")[0].arr == 60_030)
        #expect(OwnTimes.steady(60_059.9, was: 60_010) == 60_059.9 && OwnTimes
            .steady(60_079, was: 60_010) == 60_059 && OwnTimes.steady(
                60_081,
                was: 60_010
            ) == 60_081)
    }

    /// Its times are sure when somebody has seen it within the last minutes; and it is another plan when its times are, not with each answer.
    @Test func howSureItsTimesAre() {
        var trip = Kante_V1_Trip()
        trip.calls = [call(3, at(0), arr: nil, dep: 100), call(4, at(2000), arr: 200, dep: nil)]
        #expect(!OwnPlan.isSure(trip))
        let mark = OwnPlan.mark(trip)
        trip.calls[1].occupancy.second = .low
        #expect(OwnPlan.mark(trip) == mark)
        trip.calls[1].arr = 230
        #expect(OwnPlan.mark(trip) != mark)
        trip.liveInfo.state = .predicted
        trip.liveInfo.ageS = 40
        #expect(!OwnPlan.isSure(trip), "reckoned from the timetable")
        trip.liveInfo.observedSeq = 3
        #expect(OwnPlan.isSure(trip))
        trip.liveInfo.ageS = 400
        #expect(!OwnPlan.isSure(trip))
        (trip.liveInfo.ageS, trip.liveInfo.inaccurate) = (40, true)
        #expect(!OwnPlan.isSure(trip))
        // a stop on request stays one on the way there
        trip.calls[1].onRequest = true
        #expect(OwnPlan.hops(trip.calls, [], [], Kante_V1_Line()).map(\.onRequest) == [true])
    }
}

nonisolated struct OwnTimes {
    let session = OwnSession()
    func take(_ times: [OwnRide.Times], of id: String) -> [OwnRide.Times] {
        session.ask(.steady, 0) { $0.id = id; $0.times = times.map(\.wire) }!.times.map(\.local)
    }
    static func steady(_ t: Double, was: Double) -> Double {
        let clock = Self()
        _ = clock.take([.init(seq: 1, arr: was, dep: nil)], of: "a")
        return clock.take([.init(seq: 1, arr: t, dep: nil)], of: "a")[0].arr
    }
}
