// LOGIC_TEST
import CoreLocation
import CryptoKit
import Foundation
import Testing
@testable import Santiago

/// Where trains are between two stops and when they leave (docs/map.md, "Where a train is").
struct RailFactsTests {
    init() throws {
        try RulesDoor.open()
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

    /// What the shared rules need to know of a forecast goes with the hop, whose own times stay as they were told.
    @Test func aHopTellsHowItsTimesWereFound() throws {
        var v = vehicle("IC", seen: 4, .arrAndDep)
        (v.basis, v.forecastDep, v.onward.forecastDep) = (.observedStop, 9_980, 11_100)
        let f = try #require(OwnWire.Forecast(v))
        #expect(f == .init(basis: 1, category: "IC", dep: 9_980, observedKind: 3, observedSeq: 4, onward: 11_100))
        let on = VehicleDrive().show(VehicleHop(likely: vehicle("IC", seen: 3), t: 9_990), at: 10_010, dt: 0)
        #expect(on.f == 0 && VehicleHop(likely: v, t: 10_300).dep == 10_000)
        v.line.mode = .bus
        #expect(OwnWire.Forecast(v) == nil)
    }

    /// The train of the ride under way is where the ride's progress has it, also where no position says so: both go by the times that "Get off" goes by.
    @Test func theTrainOfTheRideIsWhereItsProgressIs() {
        for (dep, arr) in [(10_000, 10_090), (10_000, 11_000)] as [(UInt32, UInt32)] {
            var v = vehicle("IC", seen: nil)
            (v.dep, v.arr, v.frac) = (dep, arr, 0)
            func leaves(_ hop: VehicleHop) -> Bool {
                VehicleDrive().show(hop, at: Double(dep) + 10, dt: 0).f > 0
            }
            #expect(leaves(VehicleHop(v, t: Double(dep))) && !leaves(VehicleHop(likely: v, t: Double(dep))))
        }
    }

    /// Over many short hops a train is never seen to go back: with the engine of today, and with one that moves departures itself,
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
                let hops = answers.map { VehicleHop(likely: $0, t: Double($0.dep)) }
                // as it is drawn, with the answer there is at the time
                let drive = VehicleDrive()
                var most = 0.0
                // (it arrives some time after it was told to: it leaves later than forecast)
                for i in 0 ..< Int((hops.last!.arr - 10_000 + 60) * 4) {
                    let t = 10_000 + Double(i) / 4, k = times.lastIndex { Double($0.dep) <= t } ?? 0
                    let on = drive.show(hops[k], at: t, dt: 0.25).coordinate.latitude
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
