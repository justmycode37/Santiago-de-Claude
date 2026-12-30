// LOGIC_TEST
import CoreLocation
import CryptoKit
import Foundation
import Testing
@testable import Santiago

/// Where trains are between two stops and when they leave (docs/map.md, "Where a train is").
struct TrainRunTests {
    init() throws {
        try RulesDoor.open()
    }

    /// The engine's way from Thun to Bern.
    private static let thun = "stj|Gehqm@m[hg@uArCaHzPUz@WnAQvAItA?xBVrIAbBIbBS~A]~Ao@fBu@tAwF`IucBv}BoDtEsCdDuBvBiBdBeCtB{C~BeC`BcCxA}C`B_EfB}CjAwC|@eEdAyzBlc@y^nHeH~A{GrAmkFxdAwxCpl@uThEiEbAmCz@uAf@mClAkCtAwA|@{AdAuAfA_CrBkAhAqH~HwBpBgDlCiEpCe@Xyq@x[}fAfh@kCvAcC~AoDpC_CxBuCvCyDjEuJlKyBdCqBjC}A|BgAfBuAbCaC`F_aApuBcJjSiCvFiEpImB`EmIjRiEdJmEdJiBjDaBjCaCfDaCtCoDrDij@di@cBxAaBfAuAl@iCr@_KdBkFr@}ZnFiCx@{@`@{@h@uAfAsBxBwAnB_BdCoAdCkAnCaAnC_@nA_@vA_@nBkCrOsBbNiA|G_AvG[vCMfCGjC@nCJxCJpAPvAzCjRf@|Df@dF\\fC~CbT|DhVh@rCn@bCj@zAp@vAd@v@x@jAvAxAhI~HtAdAh@ZzAn@n@N|ATn@DdJJ`BNp@Ln@PzAn@|G|C~C|AlFtClAb@xEjAhAj@XPb@b@\\h@x@lB`@`APl@J`@`@fC"

    private static let motion = HopMotion(accel: 0.5, brake: 0.6, cruise: 32.5, lenM: 31456)
    private func survey() throws -> WaySurvey {
        let tracks = try #require(BusyStation.tracks)
        return try #require(WaySurvey(EncodedPath(Self.thun).line, tracks, BusyStation.facts.speeds))
    }

    /// The IC 8 of 27 December 2026, left Thun at 19:33:44 and was in Bern at 19:52:12: a phone in it went 212 m from second 33 to second 50.5, measured on a recording of its screen.
    @Test func aTrainIsWhereOneReallyWas() throws {
        let run = try #require(TrainRun(Self.motion, seconds: 1108, known: (0, 1, survey())))
        func gone(_ m: HopMotion) -> Double {
            (VehicleMotion.wayShare(m, 1108, 50.5 / 1108) - VehicleMotion.wayShare(
                m,
                1108,
                33.2 / 1108
            )) * m.lenM
        }
        var with = Self.motion
        with.run = run
        #expect(abs(gone(with) - 212) < 25, "\(gone(with)) m")
        #expect(gone(Self.motion) > 330) // (without what the line allows)
    }

    @Test func itNeverGoesBackAndStandsAtBothEnds() throws {
        let run = try #require(TrainRun(Self.motion, seconds: 1108, known: (0, 1, survey())))
        #expect(run.share(0) == 0 && run.share(1) == 1 && run.share(-1) == 0 && run.share(2) == 1)
        var last = 0.0, most = 0.0
        for i in 1 ... 1108 {
            let s = run.share(Double(i) / 1108)
            #expect(s >= last)
            most = max(most, s - last)
            last = s
        }
        #expect(run.share(1 / 1108) * 31456 < 1 && (1 - run.share(1107 / 1108)) * 31456 < 1)
        #expect(most * 31456 < 200 / 3.6)
    }

    @Test func slowWhereTheLineIsSlow() throws {
        // 10 km: the middle one at 60 km/h, the rest at 140.
        let limits = (0 ... 500).map { UInt8((200 ..< 250).contains($0) ? 12 : 28) }, slow = WaySurvey(
            sea: [],
            limits: limits
        )
        let run = try #require(TrainRun(
            HopMotion(accel: 0.9, brake: 0.8, cruise: 30, lenM: 10_000),
            seconds: 420,
            known: (0, 1, slow)
        ))
        func speed(_ at: Double) -> Double {
            let f = (0 ... 4200).map { Double($0) / 4200 }
                .first { run.share($0) >= at }!; return (run.share(f + 0.002) - run.share(f)) * 10_000 / (0.002 * 420) *
                3.6
        }
        #expect(speed(0.45) < 60 && speed(0.45) > 40)
        #expect(speed(0.2) > 1.8 * speed(0.45) && speed(0.75) > 1.8 * speed(0.45))
    }

    /// Of a long hop only the part round the picture is sent: what it does there does not hang on how much that is.
    @Test func aPartOfTheWayIsEnough() throws {
        let s = try survey(), n = s.limits.count / 4, part = WaySurvey(sea: [], limits: Array(s.limits.prefix(n + 1)))
        let whole = try #require(TrainRun(Self.motion, seconds: 1108, known: (0, 1, s))), some = try #require(TrainRun(
            Self.motion,
            seconds: 1108,
            known: (0, Double(n) / Double(s.limits.count - 1), part)
        ))
        for t in [20.0, 60, 120, 200] { #expect(
            abs(whole.share(t / 1108) - some.share(t / 1108)) * 31456 < 40 + 0.08 * whole.share(t / 1108) * 31456,
            "after \(t) s"
        ) }
    }

    /// When it arrives does not hang on how much of its way the picture has, nor on what the survey knows of it.
    @Test func whenItArrivesDoesNotHangOnThePicture() throws {
        let s = try survey(), n = s.limits.count
        func arrives(_ seconds: Double, _ from: Double, _ to: Double, _ limits: [UInt8]) -> Double {
            var way = HopWayData(start: from, end: to, motion: Self.motion)
            way.path = EncodedPath("\(from) \(to)").surveyed(WaySurvey(sea: [], limits: limits))
            var v = VehicleHop(
                from: .init(latitude: 46.7, longitude: 7.6),
                to: .init(latitude: 46.9, longitude: 7.4),
                dep: 0,
                arr: seconds,
                nextSeq: 2,
                way: way,
                mode: .rail
            )
            v.isLikely = true
            var runs = TrainRuns()
            return runs.run(v).arr
        }
        for seconds in [400.0, 700, 900, 1108] {
            let whole = arrives(seconds, 0, 1, s.limits)
            for (a, b) in [(0.0, 0.25), (0.25, 0.6), (0.6, 1)] { #expect(
                arrives(seconds, a, b, Array(s.limits[Int(a * Double(n - 1)) ... Int(b * Double(n - 1))])) == whole,
                "\(seconds) s, \(a) to \(b)"
            ) }
            // (only its first piece is known: a slow one, at the platform)
            #expect(arrives(seconds, 0, 1, (0 ..< n).map { $0 < 20 ? 8 : 0 }) == whole)
            #expect(whole <= seconds * 1.1 + 0.01, "\(whole) of \(seconds)")
        }
    }

    /// A slow piece at the platform says nothing of the line after it, of which nothing is known: there it goes as on most lines.
    @Test func whatIsNotKnownIsNotSlow() throws {
        let part = WaySurvey(sea: [], limits: (0 ... 550).map { $0 < 20 ? 8 : 0 })
        let run = try #require(TrainRun(
            HopMotion(accel: 0.5, brake: 0.6, cruise: 30, lenM: 11_000),
            seconds: 480,
            known: (0, 1, part)
        ))
        let halfway = (0 ... 480).first { run.share(Double($0) / 480) >= 0.5 }!
        #expect(halfway > 240 && halfway < 275, "\(halfway) s")
        #expect((run.share(41.0 / 480) - run.share(40.0 / 480)) * 11_000 < 45 / 3.6)
    }

    @Test func whatIsTooShortHasNone() {
        #expect(TrainRun(HopMotion(accel: 0.9, brake: 0.8, cruise: 10, lenM: 100), seconds: 60, known: nil) == nil)
        #expect(TrainRun(HopMotion(accel: 0.9, brake: 0.8, cruise: 10, lenM: 5000), seconds: 0, known: nil) == nil)
        #expect(TrainRun(HopMotion(accel: 0, brake: 0, cruise: 10, lenM: 5000), seconds: 200, known: nil) == nil)
    }

    // MARK: Files

    @Test func filesOfOtherTracksAreNotRead() throws {
        let tracks = try #require(BusyStation.tracks)
        #expect(BusyStation.facts.speeds != nil && BusyStation.facts.platforms != nil)
        for name in ["rail-speeds", "platform-tracks"] {
            var d = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/\(name).bin")
            #expect(RailSpeeds(d.prefix(200), for: tracks) == nil && PlatformTracks(d.prefix(200), for: tracks) == nil)
            d[8] ^= 1
            #expect(RailSpeeds(d, for: tracks) == nil && PlatformTracks(d, for: tracks) == nil)
        }
        #expect(RailSpeeds(Data(), for: tracks) == nil && PlatformTracks(Data(), for: tracks) == nil)
    }

    /// The boarding points of the platforms are the table's keys: a new `platforms.bin` needs a new table (`scripts/make-platform-tracks.py`).
    @Test func theTableIsOfThePlatformsInTheApp() throws {
        let table = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/platform-tracks.bin"),
            platforms = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Stops/platforms.bin")
        #expect(Array(table[16 ..< 20]) == Array(SHA256.hash(data: platforms).prefix(4)))
    }

    // MARK: Platforms

    /// The boarding point of platform 4 in Bern lies 1.6 m beside platform 4's track, the one of platform 3 right on it: an IC stood in the S 3 there.
    @Test func eachPlatformHasItsOwnTrack() throws {
        let p = try #require(BusyStation.facts.platforms), tracks = try #require(BusyStation.tracks)
        func line(_ lat: Double, _ lon: Double) -> Int32? {
            let c = CLLocationCoordinate2D(
                latitude: lat,
                longitude: lon
            ); return p[c].first ?? tracks.places(near: c, room: 5).first?.line
        }
        let three = line(46.9489737, 7.4386686), four = line(46.9484453, 7.4372466), five = line(46.9485066, 7.4372079)
        #expect(three != nil && four != nil && five != nil && three != four && four != five && three != five)
        #expect(Set(p[CLLocationCoordinate2D(latitude: 47.3788226, longitude: 8.5387597)])
            .count == 2) // Zürich HB, "41/42"
        #expect(p[CLLocationCoordinate2D(latitude: 46, longitude: 7)].isEmpty && p[CLLocationCoordinate2D(
            latitude: 900,
            longitude: .infinity
        )].isEmpty)
    }

    // MARK: Times

    private func vehicle(_ category: String, seen: UInt32?,
                         _ kind: Kante_V1_ObservedKind = .unspecified) -> Kante_V1_Vehicle
    {
        var v = Kante_V1_Vehicle()
        v.line.mode = .rail
        v.line.category = category
        (v.from.latE7, v.to.latE7) = (469_000_000, 470_000_000)
        (v.dep, v.arr, v.nextSeq, v.frac) = (10_000, 11_000, 5, 0.3)
        if let seen { v.liveInfo.observedSeq = seen }
        v.liveInfo.observedKind = kind
        return v
    }

    @Test func aTrainLeavesLaterThanForecastAndArrivesEarlier() {
        let v = vehicle("IC", seen: 3, .arrAndDep), h = VehicleHop(v, t: 10_300).likely(v)
        #expect(h.dep == 10_018 && h.arr == 10_978 && h.frac == nil)
        let s = vehicle("S", seen: 4, .arr), r = VehicleHop(s, t: 10_300).likely(s)
        #expect(r.dep == 10_012 && r.arr == 10_994)
    }

    @Test func whatWasMeasuredStays() {
        for (seen, kind) in [(4, .dep), (4, .arrAndDep)] as [(UInt32, Kante_V1_ObservedKind)] {
            let v = vehicle("IC", seen: seen, kind), h = VehicleHop(v, t: 10_300).likely(v)
            #expect(h.dep == 10_000 && h.arr == 10_978)
        }
        var bus = vehicle("B", seen: nil)
        bus.line.mode = .bus
        #expect(VehicleHop(bus, t: 10_300).likely(bus).dep == 10_000)
    }

    /// An engine that lets a train leave some time after its timetabled one says what the forecast was: it is not made later twice, and no earlier than with one that does not.
    @Test func aTimeTheEngineMovedIsNotMovedAgain() {
        for (category, by, held) in [("IC", 18.0, 45.0), ("S", 12, 30)] {
            let was = vehicle(category, seen: nil)
            var v = was
            v.dep += UInt32(held)
            v.forecastDep = was.dep
            #expect(VehicleHop(v, t: 10_300).likely(v).dep == Double(v.dep))
            // (one that is late was moved by little, or not at all)
            v.dep = was.dep + 5
            #expect(VehicleHop(v, t: 10_300).likely(v).dep == Double(was.dep) + by)
            #expect(VehicleHop(was, t: 10_300).likely(was).dep == Double(was.dep) + by)
            // the hop after it, and one that stands
            var o = was
            o.to = o.from
            (o.dep, o.forecastDep) = (was.dep + UInt32(held), was.dep)
            o.onward.to.latE7 = 471_000_000
            (o.onward.nextSeq, o.onward.dep, o.onward.arr, o.onward.forecastDep) = (
                6,
                12_000 + UInt32(held),
                13_000,
                12_000
            )
            let h = VehicleHop(o, t: 9_990).likely(o)
            #expect(h.standing && h.dep == 10_000 + held && h.onward?.dep == 12_000 + held)
        }
    }

    /// The train of the ride under way is where the ride's progress has it, also where no position says so: both go by the times that "Get off" goes by.
    @Test func theTrainOfTheRideIsWhereItsProgressIs() throws {
        for (dep, arr) in [(10_000, 10_090), (10_000, 11_000)] as [(UInt32, UInt32)] {
            var v = vehicle("IC", seen: nil)
            (v.dep, v.arr) = (dep, arr)
            v.way.motion = .with { ($0.accel, $0.brake, $0.cruise, $0.lenM) = (0.5, 0.6, 40, 2500) }
            let position = Kante_V1_Position.with { ($0.state, $0.seq, $0.nextSeq, $0.dep, $0.arr, $0.t) = (
                .between,
                4,
                5,
                dep,
                arr,
                dep
            ) }
            var runs = TrainRuns()
            let ridden = runs.run(VehicleHop(v, t: Double(dep)).likely(v, isRidden: true)), other = runs.run(VehicleHop(
                v,
                t: Double(dep)
            ).likely(v))
            let progress = try #require(TripVehicle.advance(position, calls: [], tNow: Double(dep) + 60))
            #expect(ridden.dep == progress.dep && ridden.arr == progress.arr)
            #expect(other.dep != progress.dep)
        }
    }

    /// A stop that is left out leaves a gap in the numbers: that its departure was measured the engine says itself.
    @Test func aMeasuredDepartureStaysAcrossAStopThatIsLeftOut() {
        var v = vehicle("IC", seen: 3, .dep)
        v.basis = .observedStop
        #expect(VehicleHop(v, t: 10_300).likely(v).dep == 10_000)
        v.basis = .forecast
        #expect(VehicleHop(v, t: 10_300).likely(v).dep == 10_018)
    }

    /// A hop gets no shorter than nine tenths of what it was told, however short it is: what it leaves later it arrives later.
    @Test func aShortHopStaysOne() {
        for category in ["IC", "S"] {
            for seconds in [5, 17, 24, 60, 80, 150, 300] as [UInt32] {
                var v = vehicle(category, seen: nil)
                v.arr = v.dep + seconds
                v.onward.to.latE7 = 471_000_000
                (v.onward.nextSeq, v.onward.dep, v.onward.arr) = (6, v.arr, v.arr + seconds)
                let h = VehicleHop(v, t: 10_000).likely(v), least = 0.9 * Double(seconds) - 0.001
                #expect(h.arr - h.dep >= least, "\(category), \(seconds) s")
                #expect(h.onward!.arr - h.onward!.dep >= least, "\(category), \(seconds) s")
                // (and is no later than it left later)
                #expect(h.arr - Double(v.arr) <= h.dep - Double(v.dep))
            }
        }
    }

    /// Over many short hops a train keeps its nine tenths on each, is at every stop before it leaves it, and is never seen to go back: with the engine of today, and with one that moves departures itself,
    /// by much or by little.
    @Test func aChainOfShortHopsHoldsTogether() throws {
        for category in ["IC", "S"] {
            for (stand, held) in [(0, nil), (10, nil), (0, 30), (10, 30), (0, 5), (10, 5)] as [(UInt32, UInt32?)] {
                var at: UInt32 = 10_000, times: [(dep: UInt32, arr: UInt32)] = []
                for n in [17, 24, 40, 21, 65, 30, 18, 90, 25] as [UInt32] { times.append((at, at + n)); at += n + stand
                }
                func place(_ k: Int) -> Kante_V1_Coord {
                    .with { ($0.latE7, $0.lonE7) = (
                        469_000_000 + Int32(k) * 50_000,
                        75_000_000
                    ) }
                }
                let answers = times.indices.map { k in
                    var v = vehicle(category, seen: nil)
                    (v.from, v.to, v.nextSeq) = (place(k), place(k + 1), UInt32(k + 1))
                    (v.dep, v.arr) = times[k]
                    if let held { v.forecastDep = v.dep - held }
                    if k + 1 < times.count {
                        (v.onward.to, v.onward.nextSeq, v.onward.dep, v.onward.arr) = (
                            place(k + 2),
                            UInt32(k + 2),
                            times[k + 1].dep,
                            times[k + 1].arr
                        )
                        if let held { v.onward.forecastDep = times[k + 1].dep - held }
                    }
                    return v
                }
                var runs = TrainRuns()
                let hops = answers.map { runs.run(VehicleHop($0, t: Double($0.dep)).likely($0)) }
                for (k, h) in hops.enumerated() {
                    #expect(h.arr - h.dep >= 0.9 * Double(times[k].arr - times[k].dep) - 0.001)
                    guard k + 1 < hops.count else { continue }
                    #expect(h.onward!.dep >= h.arr && h.onward!.arr - h.onward!
                        .dep >= 0.9 * Double(times[k + 1].arr - times[k + 1].dep) - 0.001)
                    // (the answer after it has it leave when this one said)
                    #expect(
                        hops[k + 1].dep >= h.arr && abs(hops[k + 1].dep - h.onward!.dep) < 0.001,
                        "\(category), \(stand), hop \(k)"
                    )
                }
                // as it is drawn, with the answer there is at the time
                let paths = HopPaths()
                var shown: VehicleMotion.Shown?, most = 0.0
                for i in 0 ..< Int((hops.last!.arr - 10_000 + 30) * 4) {
                    let t = 10_000 + Double(i) / 4, k = times.lastIndex { Double($0.dep) <= t } ?? 0
                    shown = VehicleMotion.show(shown, answer: hops[k], at: t, dt: 0.25, paths: paths)
                    let on = try #require(shown).coordinate.latitude
                    #expect(on >= most - 1e-9, "\(category), \(stand), at \(t)")
                    most = max(most, on)
                }
                #expect(abs(most - place(times.count).coordinate.latitude) < 1e-6)
            }
        }
    }

    /// The engine tells the second that has begun: the clock is up to one behind after one answer, and next to none after some.
    @Test func theClockComesNearer() {
        let c = EngineClock(), d = Date().timeIntervalSince1970
        // (it is 100.3 s ahead)
        for i in 0 ..< 12 { let at = d + Double(i) * 15.37; c.note(engine: (at + 100.3).rounded(.down), device: at) }
        let off = c.now(device: d + 200) - (d + 200)
        #expect(off > 100 && off <= 100.31, "\(off)")
        // (a clock that was set is taken as it is)
        c.note(engine: d + 500, device: d + 200)
        #expect(abs(c.now(device: d + 200) - (d + 500)) < 0.001)
    }
}
