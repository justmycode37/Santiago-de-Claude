// LOGIC_TEST, and in the simulator (there it is not quite the same code)
import CoreLocation
import Testing
#if canImport(UIKit)
    import UIKit
#endif
@testable import Santiago

struct JourneyMapPartsTests {
    private func c(_ lon: Double, _ lat: Double) -> CLLocationCoordinate2D {
        .init(latitude: lat, longitude: lon)
    }

    #if canImport(UIKit) // (a shape of the map has UIKit's colours)
        /// Which lines there are and how they look comes from the engine (`Laid` in engine/rust/crates/map/src/transit/route.rs, whose test
        /// `a_host_with_a_ground_of_its_own_lays_the_same_lines` says what it chooses).
        @Test @MainActor func theWorldGetsTheEnginesLines() throws {
            let said = """
            {"past":0.27,"lines":[
                {"leg":1,"from":0,"to":2,"tunnels":[[0.25,0.5]],"looks":[
                    {"part":"edge","colors":[11896320,null],"width":[[10.0,9.0],[17.0,10.5]],"round":true,"strength":0.4,"order":1},
                    {"part":"line","colors":[16630528,16630528],"width":[[10.0,6.5],[17.0,8.0]],"round":true,"strength":0.4,"order":2}]},
                {"leg":2,"from":0,"to":0,"join":[[7.44,46.95],[7.4401,46.95]],"tunnels":[],"looks":[
                    {"part":"line","colors":[4473924,15066597],"width":[[10.0,3.5],[17.0,6.0]],"dash":[0.01,1.75],"round":true,
                     "strength":1.0,"order":4}]}]}
            """
            let told = try JSONDecoder().decode(TransitLines.self, from: Data(said.utf8))
            #expect(told.past == 0.27 && told.lines.map(\.leg) == [1, 2] && told.lines[0].tunnels == [[0.25, 0.5]])
            #expect(told.lines.map { $0.join?.count } == [nil, 2])
            let shapes = told.lines[0].looks.map { MapShape(id: $0.part, geometry: .line([c(7, 46), c(8, 46)]), $0) }
            #expect(shapes.map(\.isEdge) == [true, false] && shapes.map(\.order) == [1, 2] && shapes
                .allSatisfy { $0.flows && $0.alpha == 0.4 })
            #expect(shapes[0].width.value(at: 13.5) == 9.75 && shapes[0].dash == nil)
            // yellow has an edge on the light map only
            let night = UITraitCollection(userInterfaceStyle: .dark)
            #expect(shapes[0].stroke?.resolvedColor(with: night).cgColor.alpha == 0)
            #expect(shapes[1].stroke?.resolvedColor(with: night) == UIColor(hex: 0xFDC300))
            // the same look is the same shape: nothing is drawn anew for it
            #expect(shapes == told.lines[0].looks
                .map { MapShape(id: $0.part, geometry: .line([c(7, 46), c(8, 46)]), $0) })
        }
    #endif

    @Test func theWayBehindIsAShareOfTheLine() {
        let line = [c(7.4, 46.9), c(7.41, 46.9), c(7.42, 46.9)], km = LiveGeo.cumKm(line)[2]
        #expect(abs(JourneyMapParts.share(of: line, atKm: km * 0.75) - 0.75) < 1e-6)
        #expect(JourneyMapParts.share(of: line, atKm: -1) == 0)
        #expect(JourneyMapParts.share(of: line, atKm: km) == 1)
        #expect(JourneyMapParts.share(of: [line[0], line[0]], atKm: 1) == 0)
        // from Chiasso to Basel the half of the way is not the half of the line: the map grows to the north
        let north = [c(8, 45.8), c(8, 46.7), c(8, 47.6)], half = JourneyMapParts.share(
            of: north,
            atKm: LiveGeo.cumKm(north)[2] / 2
        )
        #expect(half < 0.5 && half > 0.48)
    }

    private func walk(_ change: (inout Kante_V1_Walk) -> Void) -> JourneyMapParts {
        var w = Kante_V1_Walk()
        w.kind = .direct
        w.geometry = Self.encode([
            c(7.4400, 46.95),
            c(7.4401, 46.95),
            c(7.4402, 46.95),
            c(7.4403, 46.95),
            c(7.4404, 46.95)
        ])
        change(&w)
        var parts = JourneyMapParts()
        parts.walk(w, step: 0, way: .init(Polyline.decode(w.geometry)))
        return parts
    }

    /// The dot goes down with them, where a level or a roof says so.
    @Test func aWalkKnowsWhereItIsBelowTheGround() throws {
        let levels = walk { w in
            w.levels = ([0, 0, -1, 0, 0] as [Float]).map { l in var f = Kante_V1_Floor(); f.level = l; return f }
        }
        let roofs = walk { w in
            w.covered = [
                .with { ($0.kind, $0.from, $0.to) = (.arcade, 0, 2) },
                .with { ($0.kind, $0.from, $0.to) = (.underpass, 2, 3) }
            ]
        }
        let under = try [levels, roofs].map { p in
            let line = try #require(p.lines.first)
            return line.coordinates.indices.dropLast().map(line.isUnder)
        }
        #expect(under == [[false, true, true, false], [false, false, true, false]])
        #expect(levels.lines.count == 1 && levels.lines[0].leg == 0 && levels.lines[0].coordinates.count == 5)
    }

    /// The engine gets the walk as the planner has it, and chooses itself what is dots, what a roof, and where the levels change.
    @Test func theEngineGetsAWalkAsItsRecord() throws {
        let p = walk { w in
            w.levels = ([0, 0, -1, -1, -1] as [Float]).map { l in .with { $0.level = l } }
            w.covered = [.with { ($0.kind, $0.from, $0.to) = (.underpass, 2, 4) }]
            w.steps = [.with { ($0.kind, $0.from, $0.to, $0.level, $0.toLevel) = (.stairsDown, 1, 2, 0, -1) }]
            w.approxEnd = 3
        }
        let leg = try #require(p.legs.first)
        #expect(p.legs.count == 1 && leg.path.count == 5)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(leg)) as? [String: Any])
        #expect(json["kind"] as? String == "walk" && json["path"] == nil && json["floors"] == nil && json["mode"] ==
            nil)
        let bytes = try #require((json["walk"] as? String).flatMap { Data(base64Encoded: $0) })
        let told = try Kante_V1_Walk(serializedBytes: bytes)
        #expect(told.steps.map(\.toLevel) == [-1] && told.covered.count == 1 && told.approxEnd == 3)
        // one that goes another way than its record says takes that along
        var moved = JourneyMapParts()
        let line = [c(7.44, 46.95), c(7.45, 46.95), c(7.46, 46.95)]
        moved.walk(told, step: 0, way: .init(line), isMoved: true)
        let first = try #require(moved.legs.first)
        let own = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
        #expect((own["path"] as? [[Double]]) == line.map(\.pair) && own["walk"] != nil)
    }

    /// Its words come from the app, and the engine puts the way and the level into them.
    @Test func theEngineGetsItsWords() {
        let w = TransitWords()
        #expect(w.up.contains("{way}") && w.up.contains("{level}") && w.down.contains("{level}") && w.up != w.down)
    }

    // MARK: - Followed

    /// A walk, 40 km by train due east with stops after 0, 6, 20 and 40 km, and a walk.
    private func train(late: UInt32 = 0, platform: String = "7") -> Journey {
        func at(_ km: Double) -> CLLocationCoordinate2D {
            c(7.44 + km / 75.9, 46.95)
        }
        let times = [0, 4, 12, 24].map { Fx.at($0) + late }
        let calls = zip([0.0, 6, 20, 40], ["Bern", "Ostermundigen", "Burgdorf", "Olten"]).enumerated().map { n, s in
            Fx.call(
                UInt32(n + 1),
                s.1,
                id: "st:Parentch:1:sloid:\(7000 + n)",
                label: n == 0 ? platform : "1",
                arr: times[n],
                dep: times[n],
                pos: at(s.0)
            )
        }
        var ride = Fx.ride(
            "ic",
            line: Fx.ic,
            headsign: "Olten",
            from: calls[0],
            to: calls[3],
            via: [calls[1], calls[2]]
        )
        ride.ride.path = Self.encode((0 ... 400).map { at(Double($0) / 10) })
        ride.ride.pathAt = [0, 60, 200, 400]
        let door = c(7.4390, 46.95), there = c(at(40).longitude + 0.001, 46.95)
        return Journey(Fx.journey("a", [
            Fx.walk(
                .access,
                dep: times[0] - 300,
                arr: times[0] - 60,
                geometry: Self.encode([door, at(0)]),
                from: door,
                to: at(0)
            ), ride,
            Fx.walk(
                .egress,
                dep: times[3],
                arr: times[3] + 120,
                geometry: Self.encode([at(40), there]),
                from: at(40),
                to: there
            ),
        ]))
    }

    /// Its live times change every ten seconds: its ways are read once.
    @Test func aRideWithLiveTimesReadsNoWayAgain() throws {
        var d = JourneyMapDrawing()
        for n in 0 ..< 6 { d.show(train(late: UInt32(n))) }
        #expect(d.reads == 3 && d.builds == 1)
        let legs = try #require(d.parts).legs
        #expect(legs.map(\.kind) == ["walk", "ride", "walk"] && legs.map(\.step) == [0, 1, 2])
        #expect(legs[1].calls.count == 4)
        #expect(legs[1].calls.first?.platform == "7" && legs[1].path.count == 401)
    }

    @Test func aJourneyIsPutTogetherAgainWhenItLooksDifferent() {
        var d = JourneyMapDrawing()
        d.show(train())
        d.show(train(late: 120))
        #expect(d.builds == 1)
        // another platform: its sign, but the ways are the same
        d.show(train(platform: "8"))
        #expect(d.builds == 2 && d.parts?.legs[1].calls.first?.platform == "8" && d.reads == 3)
        // a walk asked again, and once more the same
        let way = [c(7.4391, 46.951), c(7.44, 46.95)]
        d.show(train(platform: "8"), rerouted: [0: .init(line: way)])
        d.show(train(platform: "8"), rerouted: [0: .init(line: way)])
        #expect(d.builds == 3 && d.reads == 3 && d.parts?.lines.first?.coordinates.first?.latitude == 46.951)
        d.show(nil)
        #expect(d.parts == nil)
    }

    /// A train's line is led to its platforms once for each way and platform, and goes back when that is the usual one again.
    @Test func theLineIsLedToThePlatforms() throws {
        var d = JourneyMapDrawing()
        d.show(train())
        let rides = d.takeNew(), step = try #require(rides.keys.first),
            way = JourneyGeometry.ridePath(try #require(rides[step]))
        var isNone = d.takeNew().isEmpty
        #expect(isNone, "asked once")
        let led = LiveLine(way.map { LiveGeo.offset($0, east: 0, north: 20) }, cum: LiveGeo.cumKm(way))
        func latitude() -> Double? {
            d.parts?.lines.first { $0.step == step && $0.kind == .ride }?.coordinates.first?
                .latitude
        }
        var isNew = d.lay([step: led], of: rides)
        #expect(isNew && latitude() == led.points[0].latitude)
        let bored = LiveLine(led.points, cum: led.cum, levels: led.points.map { _ in 1 })
        _ = d.lay([step: bored], of: rides)
        #expect(d.parts?.legs.first { $0.step == step }?.bores == bored.levels, "with the tunnels the survey has on it")
        d.show(train(late: 120))
        isNone = d.takeNew().isEmpty
        #expect(isNone && latitude() == led.points[0].latitude, "other times are the same line")
        isNew = d.lay([:], of: rides)
        #expect(isNew && latitude() == way[0].latitude)
        isNew = d.lay([:], of: rides)
        #expect(!isNew)
        d.show(nil)
        (isNone, isNew) = (d.takeNew().isEmpty, d.lay([step: led], of: rides))
        #expect(isNone && !isNew)
    }

    /// A ride on rails is not drawn before it is known which tracks it goes on, or after a while without an answer; what it is once is not taken off the map again.
    @Test func theLineWaitsForItsTracks() throws {
        var d = JourneyMapDrawing()
        d.show(train())
        let rides = d.takeNew(), step = try #require(rides.keys.first),
            way = JourneyGeometry.ridePath(try #require(rides[step]))
        #expect(d.waiting == Set(rides.filter { TrackNet.lays($0.value.mode) }.keys) && d.waiting.contains(step))
        var isNew = d.lay([:], of: rides)
        #expect(isNew && d.waiting.isEmpty, "it is drawn now, on the engine's way")
        isNew = d.lay(
            [step: LiveLine(way.map { LiveGeo.offset($0, east: 0, north: 20) }, cum: LiveGeo.cumKm(way))],
            of: rides
        )
        d.show(train(late: 120))
        #expect(isNew && d.waiting.isEmpty)
        d.show(nil)
        d.show(train())
        var hasWaited = d.stopWaiting()
        #expect(hasWaited && d.waiting.isEmpty)
        hasWaited = d.stopWaiting()
        #expect(!hasWaited)
    }

    /// Followed, the journey learns of another platform on the day: its train goes there, and its line with it. (Where that goes underground the engine finds for each way: `Known` in engine/rust/crates/map/src/transit/rails.rs.)
    @Test func theLineGoesToAnotherPlatform() throws {
        var d = JourneyMapDrawing(), journey = train()
        d.show(journey)
        let first = d.takeNew(), step = try #require(first.keys.first), ride = try #require(first[step]),
            way = JourneyGeometry.ridePath(ride)
        var isNew = d.lay(
            [step: LiveLine(way.map { LiveGeo.offset($0, east: 0, north: 20) }, cum: LiveGeo.cumKm(way))],
            of: first
        )
        #expect(isNew, "a way that is laid anew")
        // (as the store has it: the ride's own stops change, the plan's legs stay)
        guard case .ride(var live) = journey.parts[step] else { Issue.record("no ride"); return }
        var calls = live.legs[0].calls
        let quay = LiveGeo.offset(calls[2].quay.pos.coordinate, east: 0, north: 12)
        (calls[2].quay.pos, calls[2].quay.label) = (Kante_V1_Coord(quay), "9")
        live.apply(.with { $0.calls = calls }, leg: 0)
        journey.parts[step] = .ride(live)
        d.show(journey)
        let asked = d.takeNew()
        #expect(asked[step].flatMap(JourneyGeometry.rideStops)?
            .contains { LiveGeo.distM($0.place, quay) < 0.1 } == true)
        isNew = d.lay(
            [step: LiveLine(way.map { LiveGeo.offset($0, east: 0, north: 40) }, cum: LiveGeo.cumKm(way))],
            of: first
        )
        #expect(!isNew, "what was looked for with the platform before")
    }

    private static func encode(_ pts: [CLLocationCoordinate2D]) -> String {
        var out = "", last = (0, 0)
        func put(_ v: Int) {
            var n = v < 0 ? ~(v << 1) : v << 1
            while n >= 0x20 { out.unicodeScalars.append(UnicodeScalar(UInt8((0x20 | (n & 0x1f)) + 63))); n >>= 5 }
            out.unicodeScalars.append(UnicodeScalar(UInt8(n + 63)))
        }
        for p in pts {
            let q = (Int((p.latitude * 1e7).rounded()), Int((p.longitude * 1e7).rounded()))
            put(q.0 - last.0); put(q.1 - last.1)
            last = q
        }
        return out
    }
}
