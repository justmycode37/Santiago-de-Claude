// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Where trains are between two stops and when they leave (docs/map.md, "Where a train is").
struct TrainRunTests {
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
        func gone(_ m: HopMotion) -> Double { (VehicleMotion.wayShare(m, 1108, 50.5 / 1108) - VehicleMotion.wayShare(m, 1108, 33.2 / 1108)) * m.lenM }
        var with = Self.motion
        with.run = run
        #expect(abs(gone(with) - 212) < 25, "\(gone(with)) m")
        #expect(gone(Self.motion) > 330) // (without what the line allows)
    }

    @Test func itNeverGoesBackAndStandsAtBothEnds() throws {
        let run = try #require(TrainRun(Self.motion, seconds: 1108, known: (0, 1, survey())))
        #expect(run.share(0) == 0 && run.share(1) == 1 && run.share(-1) == 0 && run.share(2) == 1)
        var last = 0.0, most = 0.0
        for i in 1...1108 {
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
        let limits = (0...500).map { UInt8((200..<250).contains($0) ? 12 : 28) }, slow = WaySurvey(sea: [], limits: limits)
        let run = try #require(TrainRun(HopMotion(accel: 0.9, brake: 0.8, cruise: 30, lenM: 10_000), seconds: 420, known: (0, 1, slow)))
        func speed(_ at: Double) -> Double { let f = (0...4200).map { Double($0) / 4200 }.first { run.share($0) >= at }!; return (run.share(f + 0.002) - run.share(f)) * 10_000 / (0.002 * 420) * 3.6 }
        #expect(speed(0.45) < 60 && speed(0.45) > 40)
        #expect(speed(0.2) > 1.8 * speed(0.45) && speed(0.75) > 1.8 * speed(0.45))
    }

    /// Of a long hop only the part round the picture is sent: what it does there does not hang on how much that is.
    @Test func aPartOfTheWayIsEnough() throws {
        let s = try survey(), n = s.limits.count / 4, part = WaySurvey(sea: [], limits: Array(s.limits.prefix(n + 1)))
        let whole = try #require(TrainRun(Self.motion, seconds: 1108, known: (0, 1, s))), some = try #require(TrainRun(Self.motion, seconds: 1108, known: (0, Double(n) / Double(s.limits.count - 1), part)))
        #expect(whole.least != nil && some.least == nil)
        for t in [20.0, 60, 120, 200] { #expect(abs(whole.share(t / 1108) - some.share(t / 1108)) * 31456 < 40 + 0.08 * whole.share(t / 1108) * 31456, "after \(t) s") }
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
            var d = try RepoFiles.data("ios/Santiago/Resources/Data/Map/\(name).bin")
            #expect(RailSpeeds(d.prefix(200), for: tracks) == nil && PlatformTracks(d.prefix(200), for: tracks) == nil)
            d[8] ^= 1
            #expect(RailSpeeds(d, for: tracks) == nil && PlatformTracks(d, for: tracks) == nil)
        }
        #expect(RailSpeeds(Data(), for: tracks) == nil && PlatformTracks(Data(), for: tracks) == nil)
    }

    // MARK: Platforms

    /// The boarding point of platform 4 in Bern lies 1.6 m beside platform 4's track, the one of platform 3 right on it: an IC stood in the S 3 there.
    @Test func eachPlatformHasItsOwnTrack() throws {
        let p = try #require(BusyStation.facts.platforms), tracks = try #require(BusyStation.tracks)
        func line(_ lat: Double, _ lon: Double) -> Int32? { let c = CLLocationCoordinate2D(latitude: lat, longitude: lon); return p[c].first ?? tracks.places(near: c, room: 5).first?.line }
        let three = line(46.9489737, 7.4386686), four = line(46.9484453, 7.4372466), five = line(46.9485066, 7.4372079)
        #expect(three != nil && four != nil && five != nil && three != four && four != five && three != five)
        #expect(Set(p[CLLocationCoordinate2D(latitude: 47.3788226, longitude: 8.5387597)]).count == 2) // Zürich HB, "41/42"
        #expect(p[CLLocationCoordinate2D(latitude: 46, longitude: 7)].isEmpty && p[CLLocationCoordinate2D(latitude: 900, longitude: .infinity)].isEmpty)
    }

    // MARK: Times

    private func vehicle(_ category: String, seen: UInt32?, _ kind: Kante_V1_ObservedKind = .unspecified) -> Kante_V1_Vehicle {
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

    /// A hop of a minute does not become one of forty seconds.
    @Test func aShortHopStaysOne() {
        var v = vehicle("IC", seen: nil)
        v.arr = 10_080
        let h = VehicleHop(v, t: 10_000).likely(v)
        #expect(h.arr - h.dep >= 0.9 * 80 - 10.01 && h.arr <= 10_080)
    }

    /// The engine tells the second that has begun: the clock is up to one behind after one answer, and next to none after some.
    @Test func theClockComesNearer() {
        let c = EngineClock(), d = Date().timeIntervalSince1970
        // (it is 100.3 s ahead)
        for i in 0..<12 { let at = d + Double(i) * 15.37; c.note(engine: (at + 100.3).rounded(.down), device: at) }
        let off = c.now(device: d + 200) - (d + 200)
        #expect(off > 100 && off <= 100.31, "\(off)")
        // (a clock that was set is taken as it is)
        c.note(engine: d + 500, device: d + 200)
        #expect(abs(c.now(device: d + 200) - (d + 500)) < 0.001)
    }
}
