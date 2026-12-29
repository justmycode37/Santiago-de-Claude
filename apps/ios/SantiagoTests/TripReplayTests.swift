// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Whole trips gone through with all parts of the app together (`TripReplay`), and judged by what somebody on them would have been annoyed by (`TripJudge`). All of them are made up.
/// One's own, recorded on the phone: `RIDE_LOG=/path/ride-….jsonl RIDE_OUT=/path apps/ios/scripts/test-logic.sh --filter TripReplayTests` (docs/live.md).
///
/// `open` are the faults a trip is known to have still: none may come to them, and one that is repaired is to be taken out.
@Suite(.serialized) struct TripReplayTests {
    private typealias Kind = TripJudge.Kind
    private static let noon = Town.noon

    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }

    private func judge(_ name: String, _ trip: MadeTrip, _ r: TripReplay, open: Set<TripJudge.Kind> = []) {
        let j = TripJudge(r, trip.truth)
        print("TRIP \(name), version \(ReplayApp.version): \(j.faults.count) faults")
        for f in j.told(from: trip.start) { print("FAULT \(name) | \(f)") }
        if ProcessInfo.processInfo.environment["TRIP_LINES"].map({ name.contains($0) || $0 == "all" }) == true {
            for l in r.timeline(from: trip.start) { print("LINE \(name) | \(l)") }
        }
        #expect(r.moments.count > 60, "it was gone through")
        #expect(j.kinds.subtracting(open).isEmpty, "\(name): new faults")
        #expect(open.subtracting(j.kinds).isEmpty, "\(name): these are repaired, take them out")
    }

    // MARK: The places

    /// A street for a tram, 6 stops 450 m apart: `y` metres north, from the west.
    private func tram(
        _ trip: MadeTrip,
        _ name: String = "6",
        id: String = "6",
        y: Double = 0,
        leaves: Double,
        from: Int = 2,
        to: Int = 4,
        halts: [(at: Double, for: Double)] = [],
        slower: [(from: Double, to: Double, cruise: Double)] = [],
        wrong: Double = 8
    ) -> MadeTrip.Run {
        let names = ["Westend", "Mattweg", "Lindenplatz", "Schulhaus", "Marktgasse", "Ostring"]
        let pts = [
            at(-900, y),
            at(-450, y),
            at(0, y),
            at(450, y),
            at(700, y + 60),
            at(950, y + 60),
            at(1350, y + 60),
            at(1420, y + 60)
        ]
        let ends = LiveLine(pts).lengthKm * 1000
        let stops = names.enumerated().map { k, n in
            MadeTrip.Stop(id: "t\(k)-\(Int(y))", name: "Bern, \(n)", at: min(ends - 5, 30 + 450 * Double(k)))
        }
        return trip.run(
            name,
            id: id,
            "T",
            .tram,
            along: pts,
            stops,
            from: from,
            to: to,
            leaves: leaves,
            halts: halts,
            slower: slower,
            wrong: wrong
        )
    }
    private func foot(
        _ kind: Kante_V1_WalkKind,
        _ pts: [CLLocationCoordinate2D],
        _ dep: Double,
        from: MadeTrip.Run? = nil,
        to: MadeTrip.Run? = nil
    ) -> Kante_V1_Leg {
        Town.walk(
            kind,
            pts,
            dep: dep,
            seconds: (LiveGeo.lengthKm(pts) * 1000 / 1.3).rounded(),
            from: from?.leg.ride.to,
            to: to?.leg.ride.from
        )
    }
    /// Where a stop is.
    private func place(_ r: MadeTrip.Run, _ stop: Int, _ ahead: Double = 0) -> CLLocationCoordinate2D {
        r.real.line.at(r.real.stops[stop] + ahead)
    }

    // MARK: The trips

    /// To the tram stop, a wait, five minutes in the tram, and on foot to the door.
    private func walkRideWalk(halts: [(at: Double, for: Double)] = [],
                              ahead: Double = 0) async -> (MadeTrip, TripReplay)
    {
        let trip = MadeTrip(11), r = tram(trip, leaves: trip.start + 420, halts: halts)
        trip.others(tram(trip, id: "6-back", y: 4, leaves: trip.start + 500))
        let a = place(r, 2), b = place(r, 4), home = LiveGeo.offset(b, east: 20, north: 180)
        let way = [LiveGeo.offset(a, east: -40, north: -230), LiveGeo.offset(a, east: 0, north: -200), a]
        trip.walk(way + (ahead == 0 ? [] : [place(r, 2, ahead)]))
        trip.stand(until: r.leaves - 2, .waits(0))
        trip.ride(r, 0, seat: ahead * 0.4)
        trip.walk([trip.at, LiveGeo.offset(b, east: 20, north: 10), home])
        trip.stand(until: trip.t + 40, .elsewhere)
        let plan = TripReplay.Plan(
            legs: [foot(.access, way, trip.start, to: r), r.leg, foot(.egress, [b, home], r.comes + 10, from: r)],
            to: "Home",
            pin: home,
            lengths: [r.id: 36]
        )
        return (trip, await trip.replay(plan))
    }
    @Test func toTheStopATramAndHome() async {
        let (trip, r) = await walkRideWalk()
        judge("tram", trip, r)
    }
    /// It waits at a light 60 m before the stop where they get off.
    @Test func theTramHaltsAtALightBeforeTheStop() async {
        let (trip, r) = await walkRideWalk(halts: [(30 + 450 * 4 - 60, 40)])
        judge("light", trip, r)
    }

    /// The S-Bahn goes into a tunnel, its last stop is below ground and there is no fix, up and to a tram.
    @Test func theSBahnBelowGroundAndOnWithATram() async {
        let trip = MadeTrip(12), start = trip.start
        let pts = stride(from: 0.0, through: 9000, by: 500).map { at(-9000 + $0, -60 + 40 * sin($0 / 1500)) } + [at(
            300,
            -60
        )]
        let stops = [0.0, 2400, 5200, 8950].enumerated().map { k, s in
            MadeTrip.Stop(
                id: "s\(k)",
                name: ["Feld", "Au", "Wiler", "Tiefbahnhof"][k],
                label: k == 3 ? "2" : "1",
                at: s + 40
            )
        }
        let s = trip.run(
            "S3",
            id: "S3",
            "S",
            .rail,
            along: pts,
            stops,
            from: 1,
            to: 3,
            leaves: start + 300,
            cruise: 25,
            dwell: 35,
            length: 150
        )
        let t = tram(trip, leaves: s.comes + 420)
        let a = place(s, 1), below = place(s, 3), b = place(t, 2), home = LiveGeo.offset(
            place(t, 4),
            east: 0,
            north: 90
        )
        let up = [below, LiveGeo.offset(below, east: 60, north: 0), LiveGeo.offset(below, east: 70, north: 50), b]
        let way = [LiveGeo.offset(a, east: 30, north: 150), a]
        trip.walk(way)
        trip.stand(until: s.leaves - 2, .waits(0))
        trip.ride(s, 0, seat: 30, blind: [6500 ... 99999])
        trip.isBlind = true
        trip.walk(Array(up.prefix(3)))
        trip.isBlind = false
        trip.walk(Array(up.suffix(2)))
        trip.stand(until: t.leaves - 2, .waits(1))
        trip.ride(t, 1)
        trip.walk([trip.at, home])
        trip.stand(until: trip.t + 30, .elsewhere)
        let plan = TripReplay.Plan(legs: [
            foot(.access, way, start, to: s), s.leg, foot(.transfer, up, s.comes, from: s, to: t), t.leg,
            foot(.egress, [place(t, 4), home], t.comes, from: t),
        ], to: "Home", pin: home, lengths: [s.id: 150, t.id: 36])
        judge("underground", trip, await trip.replay(plan))
    }

    /// From one platform of Bern to another, through the passage below: the station's ways lead, by the phone's motion.
    @Test func aChangeOfPlatformInABigStation() async throws {
        let trip = MadeTrip(13), model = try LevelTests.model("bern").0, start = trip.start, bern = "st:Parentch:1:sloid:7000"
        func spot(_ ref: String) throws -> (at: CLLocationCoordinate2D, level: Double) {
            let r = try #require(StationRouter.route(
                model, from: Station3DPoint.platform(uic: "8507000", ref: ref).endpoint(in: model),
                to: Station3DPoint.platform(uic: "8507000", ref: ref == "3" ? "12" : "3").endpoint(in: model),
                prefs: .init(day: "2026-12-08")
            )?.points.first)
            return (model.toCoordinate(r.xy), r.level)
        }
        let a = try spot("3").at, b = try spot("12").at
        /// Straight along the tracks, which go from the south-west to the east there.
        func train(_ name: String, _ p: CLLocationCoordinate2D, _ label: String, inTo: Bool, leaves: Double) -> MadeTrip
            .Run
        {
            let far = { (m: Double) in LiveGeo.offset(p, east: m * 0.96, north: m * 0.28) }
            let pts = stride(from: -6000.0, through: 6000, by: 500).map(far), here = MadeTrip.Stop(
                id: "b\(label)",
                name: "Bern",
                label: label,
                station: bern,
                at: 6000
            )
            let stops = [
                MadeTrip.Stop(id: "w\(label)", name: "Westheim", label: "1", at: 300),
                here,
                .init(id: "e\(label)", name: "Ostheim", label: "2", at: 11_700)
            ]
            return trip.run(
                name,
                id: name,
                "S",
                .rail,
                along: pts,
                stops,
                from: inTo ? 0 : 1,
                to: inTo ? 1 : 2,
                leaves: leaves,
                cruise: 25,
                dwell: 60,
                length: 150
            )
        }
        let s = train("S1", a, "3", inTo: true, leaves: start + 90)
        let route = try #require(StationRouter.plan(
            model, Station3DPoint.platform(uic: "8507000", ref: "3").endpoint(in: model),
            Station3DPoint.platform(uic: "8507000", ref: "12").endpoint(in: model), .init(day: "2026-12-08")
        )).r
        trip.moveTo(place(s, 0))
        trip.stand(until: s.leaves - 2, .waits(0))
        trip.ride(s, 0)
        let walk = MadeStationWalk(model, (route.pts, route.segs.map(\.edge)), from: trip.t)
        for f in walk.fixes { trip.add(.fix(f), at: f.time / 1000 + 0.3) }
        var n = 0.0
        for (k, x) in walk.truth.enumerated() where k % 10 == 0 {
            if x.kind == "walk" || x.kind == "stairs" { n += 1.8 }
            trip.add(.steps(10000 + Int(n), up: model.z(x.p.level), isRaw: true), at: trip.t + x.t)
        }
        let t = train("S2", b, "12", inTo: false, leaves: walk.ends + 150)
        trip.passed(until: walk.ends, at: b, .walks)
        trip.stand(until: t.leaves - 2, .waits(1))
        trip.ride(t, 1)
        trip.stand(until: trip.t + 30, .elsewhere)
        let plan = TripReplay.Plan(
            legs: [s.leg, foot(.transfer, [a, b], s.comes, from: s, to: t), t.leg],
            to: "Ostheim",
            pin: nil,
            lengths: [s.id: 150, t.id: 150]
        )
        judge("station", trip, await trip.replay(plan) { r in
            r.models = [model.key: model]
            r.motion = { await walk.reading($0, $1) }
            r.climbs = { await walk.session.climbs(at: $0, now: $1) }
            // (up on the platform, but the station still has them on the stairs for some seconds)
        }, open: [.hurryThere])
    }

    /// They get off a stop too soon and walk the rest.
    @Test func gettingOffEarly() async {
        let trip = MadeTrip(14), r = tram(trip, leaves: trip.start + 240, to: 5)
        let a = place(r, 2), b = place(r, 5), way = [LiveGeo.offset(a, east: 0, north: -150), a], home = LiveGeo.offset(
            b,
            east: 0,
            north: 60
        )
        trip.walk(way)
        trip.stand(until: r.leaves - 2, .waits(0))
        trip.ride(r, 0, to: 3)
        // (no notice is right there: they got off without being told)
        trip.truth.rides[0]!.stands = nil
        trip.walk([
            trip.at,
            LiveGeo.offset(trip.at, east: 10, north: 70),
            LiveGeo.offset(trip.at, east: 300, north: 160)
        ])
        trip.stand(until: trip.t + 30, .elsewhere)
        let plan = TripReplay.Plan(
            legs: [foot(.access, way, trip.start, to: r), r.leg, foot(.egress, [b, home], r.comes, from: r)],
            to: "Home",
            pin: home,
            lengths: [r.id: 36]
        )
        judge("early", trip, await trip.replay(plan))
    }

    /// …and the ride was the last of the trip: nothing comes after it, and they are there once they stand at their stop.
    @Test func gettingOffEarlyOnTheLastRide() async {
        let trip = MadeTrip(18), r = tram(trip, leaves: trip.start + 240, to: 5)
        let a = place(r, 2), b = place(r, 5), way = [LiveGeo.offset(a, east: 0, north: -150), a]
        trip.walk(way)
        trip.stand(until: r.leaves - 2, .waits(0))
        trip.ride(r, 0, to: 3)
        // (no notice is right there: they got off without being told)
        trip.truth.rides[0]!.stands = nil
        trip.walk([
            trip.at,
            LiveGeo.offset(trip.at, east: 10, north: 70),
            LiveGeo.offset(trip.at, east: 300, north: 60),
            b
        ])
        trip.stand(until: trip.t + 30, .elsewhere)
        let plan = TripReplay.Plan(
            legs: [foot(.access, way, trip.start, to: r), r.leg],
            to: "Bern, Ostring",
            pin: b,
            lengths: [r.id: 36]
        )
        let all = await trip.replay(plan)
        judge("early, last", trip, all)
        #expect(all.moments.last?.isOver == true || all.moments.last?.action == .arrived, "there on foot")
    }

    /// Works on the line: the tram creeps for two minutes at the pace of somebody on foot, and they are in it all the same.
    @Test func theTramCreeps() async {
        let trip = MadeTrip(19), r = tram(trip, leaves: trip.start + 240, slower: [(from: 1000, to: 1180, cruise: 1.5)])
        let a = place(r, 2), b = place(r, 4), way = [LiveGeo.offset(a, east: 0, north: -150), a]
        trip.walk(way)
        trip.stand(until: r.leaves - 2, .waits(0))
        trip.ride(r, 0)
        trip.walk([trip.at, LiveGeo.offset(trip.at, east: 0, north: 60)])
        trip.stand(until: trip.t + 30, .elsewhere)
        let plan = TripReplay.Plan(
            legs: [foot(.access, way, trip.start, to: r), r.leg],
            to: "Bern, Marktgasse",
            pin: b,
            lengths: [r.id: 36]
        )
        judge("creeps", trip, await trip.replay(plan))
    }

    /// The tram goes as they come round the corner; they take the next one, eight minutes later.
    @Test func theTramIsMissed() async {
        let trip = MadeTrip(15), r = tram(trip, leaves: trip.start + 150), next = tram(
            trip,
            id: "6-next",
            leaves: trip.start + 630
        )
        let a = place(r, 2), b = place(r, 4), way = [LiveGeo.offset(a, east: -20, north: -290), a]
        trip.walk(way)
        trip.truth.missed[r.id] = r.leaves
        let plan = { (r: MadeTrip.Run, legs: [Kante_V1_Leg]) in TripReplay.Plan(
            legs: legs + [r.leg],
            to: "Bern, Marktgasse",
            pin: b,
            lengths: [r.id: 36]
        ) }
        trip.stand(until: r.leaves + 260, .elsewhere)
        // (what they do then in the app)
        trip.add(.replan(plan(next, [])), at: trip.t)
        trip.stand(until: next.leaves - 2, .waits(0))
        trip.ride(next, 0)
        trip.stand(until: trip.t + 40, .elsewhere)
        let all = await trip.replay(plan(r, [foot(.access, way, trip.start, to: r)]))
        judge("missed", trip, all)
    }

    /// They wait at the end of a long platform, far from the point the engine has for it.
    @Test func waitingFarAlongThePlatform() async {
        let trip = MadeTrip(16), pts = stride(from: 0.0, through: 9000, by: 500).map { at($0, 30 * sin($0 / 1200)) }
        let stops = [100.0, 2600, 5400, 8800].enumerated().map { k, s in
            MadeTrip.Stop(id: "p\(k)", name: ["Moos", "Riedern", "Halden", "Seefeld"][k], label: "\(k % 2 + 1)", at: s)
        }
        let r = trip.run(
            "S7",
            id: "S7",
            "S",
            .rail,
            along: pts,
            stops,
            from: 1,
            to: 3,
            leaves: trip.start + 420,
            cruise: 25,
            dwell: 35,
            length: 200
        )
        let a = place(r, 1), far = place(r, 1, 95), way = [LiveGeo.offset(a, east: -10, north: -120), a]
        trip.walk(way)
        trip.walk([a, far], .waits(0))
        trip.stand(until: r.leaves - 25, .waits(0))
        trip.stand(until: r.leaves - 2, .waits(0))
        trip.ride(r, 0, seat: 90)
        trip.walk([trip.at, LiveGeo.offset(trip.at, east: 0, north: -120)])
        trip.stand(until: trip.t + 30, .elsewhere)
        let b = place(r, 3), home = LiveGeo.offset(place(r, 3, 90), east: 0, north: -120)
        let plan = TripReplay.Plan(
            legs: [foot(.access, way, trip.start, to: r), r.leg, foot(.egress, [b, home], r.comes, from: r)],
            to: "Home",
            pin: home,
            lengths: [r.id: 200]
        )
        judge("platform", trip, await trip.replay(plan))
    }

    /// Between high houses: fixes of 15 to 30 m, a slow tram, and the trip ends at its stop.
    @Test func poorFixesInTheTown() async {
        let trip = MadeTrip(17), r = tram(trip, leaves: trip.start + 300, to: 5)
        trip.accuracy = 14 ... 28
        let a = place(r, 2), b = place(r, 5), way = [LiveGeo.offset(a, east: 40, north: -160), a]
        trip.walk(way)
        trip.stand(until: r.leaves - 2, .waits(0))
        trip.ride(r, 0, seat: -10)
        trip.walk([trip.at, LiveGeo.offset(trip.at, east: 0, north: 60)])
        trip.stand(until: trip.t + 30, .elsewhere)
        let plan = TripReplay.Plan(
            legs: [foot(.access, way, trip.start, to: r), r.leg],
            to: "Bern, Ostring",
            pin: b,
            lengths: [r.id: 36]
        )
        judge("houses", trip, await trip.replay(plan))
    }

    // MARK: One's own

    nonisolated private static let own = (
        log: ProcessInfo.processInfo.environment["RIDE_LOG"],
        out: ProcessInfo.processInfo.environment["RIDE_OUT"]
    )

    /// Goes through a recorded ride, or all `ride-*.jsonl` of a folder, and writes what there was to read each second, and the faults, into the folder `RIDE_OUT`. The files are as private as the ride:
    /// nothing of it is printed but how many.
    @Test(.enabled(if: own.log != nil && own.out != nil, "no ride is given")) func recordedRides() async throws {
        let log = URL(filePath: try #require(Self.own.log)), out = URL(filePath: try #require(Self.own.out)),
            isFolder = log.pathExtension != "jsonl"
        let files = isFolder ? try FileManager.default.contentsOfDirectory(at: log, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("ride-") && $0.pathExtension == "jsonl" }
            .sorted { $0.path < $1.path } : [log]
        #expect(!files.isEmpty)
        for (n, file) in files.enumerated() {
            let trip = try #require(RecordedTrip(RideLog.read(Data(contentsOf: file))))
            var r = TripReplay()
            await r.run(trip.events, from: trip.from, to: trip.to)
            let j = TripJudge(r, trip.truth),
                to = out.appending(path: "\(file.deletingPathExtension().lastPathComponent)-v\(ReplayApp.version).txt")
            let text = ["WHAT HAPPENED (by the fixes)"] + trip.words + ["", "FAULTS (\(j.faults.count))"] + j
                .told(from: trip.from) + [
                    "",
                    "TIMELINE"
                ]
                + r.timeline(from: trip.from)
            try Data((text.joined(separator: "\n") + "\n").utf8).write(to: to)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
            print("RIDE \(n + 1): \(r.moments.count) seconds, \(j.faults.count) faults of \(j.kinds.count) kinds")
            #expect(r.moments.count > 60)
        }
    }
}
