// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct JourneyMapPartsTests {
    private func c(_ lon: Double, _ lat: Double) -> CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    /// tools/test_infra.mts "stopZoom"
    @Test func stopsAppearOnceTheyHaveRoom() {
        let tram = [c(8.554, 47.377), c(8.552, 47.375), c(8.549, 47.377)], rail = [c(8.54, 47.378), c(8.05, 47.39), c(7.44, 46.948)]
        #expect(JourneyMapParts.stopZoom(rail, 0) <= 7)
        #expect(JourneyMapParts.stopZoom(tram, 0) > 9)
        #expect(JourneyMapParts.stopZoom(tram, 1) > JourneyMapParts.stopZoom(tram, 0))
        #expect(JourneyMapParts.stopZoom(tram, 1) <= 14)
        #expect(JourneyMapParts.stopZoom([tram[0], tram[0], tram[2]], 1).isFinite)
        #expect(JourneyMapParts.stopZoom([tram[0]], 0) == 0)
    }

    /// tools/test_infra.mts "rideStopLabel"
    @Test(arguments: [
        ("Zürich, ETH", "Zürich, Voltastrasse", "Zürich, Platte", "Platte"),
        ("Zürich, ETH", "Zürich, Voltastrasse", "Zürich, Voltastrasse", "Voltastrasse"),
        ("Bern, Bahnhof", "Zürich, Bahnhof", "Zürich, Bahnhof", "Zürich, Bahnhof"),
        ("Bern, Bahnhof", "Bern, Bahnhof", "Muri, Bahnhof", "Muri, Bahnhof"),
        ("Bern", "Zürich HB", "Olten", "Olten"),
    ])
    func theTownIsLeftOutWithinIt(from: String, to: String, name: String, want: String) {
        #expect(JourneyMapParts.stopLabel(from: from, to: to, name: name) == want)
    }

    @Test func aLineThatWouldNotStandOutHasTheOtherOutline() {
        #expect(JourneyMapParts.edge(0x344D77, dark: false) == 0xFFFFFF && JourneyMapParts.edge(0xFDC300, dark: true) == 0x10151E)
        #expect(JourneyMapParts.edge(0xFDC300, dark: false) == 0x151C26 && JourneyMapParts.edge(0x1A1A1A, dark: true) == 0xF5F7FC)
    }

    @Test func aLineIsCutAtItsTunnels() {
        var l = JourneyMapParts.Line(id: "0.0", kind: .ride, step: 0, coordinates: [])
        #expect(l.pieces(tunnels: []).map(\.piece) == l.pieces)
        #expect(l.pieces(tunnels: [0.2...0.4, 0.9...1]).map { "\($0.piece.trim!) \($0.isUnder)" } == ["0.0...0.2 false", "0.2...0.4 true", "0.4...0.9 false", "0.9...1.0 true"])
        // half-way through the first one
        l.passed = 0.3
        let cut = l.pieces(tunnels: [0.2...0.4])
        #expect(cut.map { "\($0.piece.trim!) \($0.isUnder) \($0.piece.isDone)" } == ["0.0...0.2 false true", "0.2...0.3 true true", "0.3...0.4 true false", "0.4...1.0 false false"])
        #expect(Set(cut.map(\.piece.id)).count == 4)
    }

    @Test func fromFurtherAwayItIsAPlan() {
        let p = JourneyMapParts(train())
        #expect(p.isPlan(focus: nil, zoom: 16) && !p.isPlan(focus: nil, zoom: 16.5) && p.isPlan(focus: 1, zoom: 16))
        #expect(!p.isPlan(focus: 0, zoom: 13) && p.isPlan(focus: 0, zoom: 11), "of a walk one looks at one wants the streets")
        #expect(!walk { _ in }.isPlan(focus: nil, zoom: 10))
    }

    @Test func whatIsNotLookedAtFades() {
        #expect(JourneyMapParts.strength(done: false, step: 1, focus: nil) == 1)
        #expect(JourneyMapParts.strength(done: false, step: 1, focus: 1) == 1)
        #expect(JourneyMapParts.strength(done: false, step: 1, focus: 2) == 0.4)
        #expect(abs(JourneyMapParts.strength(done: true, step: 1, focus: 2, dim: 0.5) - 0.135) < 1e-9)
    }

    @Test func theWayBehindIsAShareOfTheLine() {
        let line = [c(7.4, 46.9), c(7.41, 46.9), c(7.42, 46.9)], km = LiveGeo.cumKm(line)[2]
        #expect(abs(JourneyMapParts.share(of: line, atKm: km * 0.75) - 0.75) < 1e-6)
        #expect(JourneyMapParts.share(of: line, atKm: -1) == 0)
        #expect(JourneyMapParts.share(of: line, atKm: km) == 1)
        #expect(JourneyMapParts.share(of: [line[0], line[0]], atKm: 1) == 0)
        // from Chiasso to Basel the half of the way is not the half of the line: the map grows to the north
        let north = [c(8, 45.8), c(8, 46.7), c(8, 47.6)], half = JourneyMapParts.share(of: north, atKm: LiveGeo.cumKm(north)[2] / 2)
        #expect(half < 0.5 && half > 0.48)
    }

    @Test func aLineKeepsItsNameWhileTheTravellerGoesAlongIt() {
        func parts(_ p: JourneyMapParts.Progress?) -> [JourneyMapParts.Line] {
            walk(progress: p) { w in w.levels = ([0, 0, -1, 0, 0] as [Float]).map { l in var f = Kante_V1_Floor(); f.level = l; return f } }.lines
        }
        let ahead = parts(nil), on = parts(.init(step: 0, km: 0.010)), past = parts(.init(step: 1, km: 0))
        #expect(ahead.map(\.id) == on.map(\.id) && ahead.map(\.id) == past.map(\.id) && Set(ahead.map(\.id)).count == 3)
        #expect(ahead.allSatisfy { $0.passed == 0 } && past.allSatisfy { $0.passed == 1 })
        // 10 m into a walk whose first piece is 7.6 m long
        #expect(on[0].passed == 1 && on[1].passed > 0 && on[1].passed < 1 && on[2].passed == 0)
    }

    @Test func arrowsPointAlongTheWalk() {
        let line = [c(7.44, 46.95), c(7.45, 46.95)] // about 760 m due east
        let box = GeoBox(west: 7, south: 46, east: 8, north: 47)
        let arrows = JourneyMapParts.arrows(line, every: 100, in: box)
        #expect(arrows.count == 8)
        #expect(arrows.allSatisfy { abs($0.bearing - 90) < 0.1 })
        #expect(arrows.map(\.n) == Array(0..<8))
        // the same ones keep their number when the first are out of sight
        let east = JourneyMapParts.arrows(line, every: 100, in: GeoBox(west: 7.445, south: 46, east: 8, north: 47))
        #expect(east.map(\.n) == Array(4..<8) && east.allSatisfy { $0.share > 0.5 && $0.share < 1 })
        #expect(JourneyMapParts.arrows(line, every: 1, in: box, limit: 20).count == 20)
        #expect(JourneyMapParts.arrows(line, every: 100, in: GeoBox(west: 8, south: 46, east: 9, north: 47)).isEmpty)
    }

    private func walk(progress: JourneyMapParts.Progress? = nil, _ change: (inout Kante_V1_Walk) -> Void) -> JourneyMapParts {
        var w = Kante_V1_Walk()
        w.kind = .direct
        w.geometry = Self.encode([c(7.4400, 46.95), c(7.4401, 46.95), c(7.4402, 46.95), c(7.4403, 46.95), c(7.4404, 46.95)])
        change(&w)
        var parts = JourneyMapParts()
        parts.walk(w, step: 0, way: .init(Polyline.decode(w.geometry)))
        parts.go(to: progress)
        return parts
    }

    @Test func aWalkBelowGroundIsItsOwnPieceBetweenPortals() {
        let p = walk { w in
            w.levels = ([0, 0, -1, 0, 0] as [Float]).map { l in var f = Kante_V1_Floor(); f.level = l; return f }
        }
        #expect(p.lines.map(\.kind) == [.walk, .under, .walk])
        #expect(p.portals.count == 2)
    }

    /// The engine names no floor on the street: the stairs down from it have their sign all the same, and the line goes down along them.
    @Test func everyFlightHasItsSign() {
        let p = walk { w in
            w.levels = ([nil, nil, nil, -1, 0] as [Float?]).map { l in var f = Kante_V1_Floor(); if let l { f.level = l }; return f }
            w.steps = [
                .with { $0.kind = .stairsDown; $0.from = 1; $0.to = 3; $0.toLevel = -1 },
                .with { $0.kind = .escalatorUp; $0.from = 3; $0.to = 4; $0.level = -1; $0.toLevel = 0 },
            ]
        }
        #expect(p.levels.map(\.level) == ["−1", "0"] && p.levels.map(\.up) == [false, true] && p.levels.map(\.way) == [.stairs, .escalator])
        #expect(p.levels.map { ($0.coordinate.longitude * 1e4).rounded() } == [74401, 74403])
        let below = p.lines.first { $0.kind == .under }?.floors?.levels ?? []
        #expect(below.count == 4 && below.first == 0 && abs((below.dropFirst().first ?? 0) + 0.5) < 0.01 && below.last == 0, "\(below)")
    }

    @Test func theGuessedEndsAreDrawnAsGuesses() {
        let p = walk { w in w.approxStart = 1; w.approxEnd = 3 }
        #expect(p.lines.map(\.kind) == [.guess, .walk, .guess])
        #expect(p.lines.map { $0.coordinates.count } == [2, 3, 2])
    }

    @Test func aRoofIsLaidOverTheWalk() {
        let p = walk { w in
            var roof = Kante_V1_Covered()
            roof.kind = .arcade; roof.from = 1; roof.to = 3
            w.covered = [roof]
        }
        #expect(p.lines.map(\.kind) == [.walk, .walk, .covered, .walk])
        #expect(p.portals.isEmpty)
    }

    // MARK: - Followed

    /// A walk, 40 km by train due east with stops after 0, 6, 20 and 40 km, and a walk.
    private func train(late: UInt32 = 0, platform: String = "7") -> Journey {
        func at(_ km: Double) -> CLLocationCoordinate2D { c(7.44 + km / 75.9, 46.95) }
        let times = [0, 4, 12, 24].map { Fx.at($0) + late }
        let calls = zip([0.0, 6, 20, 40], ["Bern", "Ostermundigen", "Burgdorf", "Olten"]).enumerated().map { n, s in
            Fx.call(UInt32(n + 1), s.1, id: "st:Parentch:1:sloid:\(7000 + n)", label: n == 0 ? platform : "1", arr: times[n], dep: times[n], pos: at(s.0))
        }
        var ride = Fx.ride("ic", line: Fx.ic, headsign: "Olten", from: calls[0], to: calls[3], via: [calls[1], calls[2]])
        ride.ride.path = Self.encode((0...400).map { at(Double($0) / 10) })
        ride.ride.pathAt = [0, 60, 200, 400]
        let door = c(7.4390, 46.95), there = c(at(40).longitude + 0.001, 46.95)
        return Journey(Fx.journey("a", [
            Fx.walk(.access, dep: times[0] - 300, arr: times[0] - 60, geometry: Self.encode([door, at(0)]), from: door, to: at(0)), ride,
            Fx.walk(.egress, dep: times[3], arr: times[3] + 120, geometry: Self.encode([at(40), there]), from: at(40), to: there),
        ]))
    }

    /// Of one minute at 120 km/h, from 5 km into the ride: where they are every second, in steps of 10 m.
    private let minute = (1...60).map { JourneyMapParts.Progress(step: 1, km: ((5 + Double($0) / 30) * 100).rounded() / 100) }

    /// The parts of lines whose drawing has to go to the map again.
    private func uploads(_ a: JourneyMapParts, _ b: JourneyMapParts) -> Int {
        let was = Set(a.lines.flatMap { l in l.pieces.map { "\(l.id)\($0.id)\(String(describing: $0.trim))" } })
        return b.lines.flatMap { l in l.pieces.map { "\(l.id)\($0.id)\(String(describing: $0.trim))" } }.count { !was.contains($0) }
    }

    @Test func aMinuteOfARideReadsNoWayAgain() throws {
        let begin = JourneyMapParts.Progress(step: 1, km: 5)
        // as it was: everything made anew each second
        var ways = 0, sent = 0, last = JourneyMapParts(train(), progress: begin)
        for p in minute {
            var read = JourneyMapParts.Ways()
            let new = JourneyMapParts(train(), progress: p, rerouted: [:], ways: &read)
            (ways, sent, last) = (ways + read.reads, sent + uploads(last, new), new)
        }
        #expect(ways == 180 && sent == 120)

        /// As it is, with live times that change every ten seconds.
        func follow(metresPerPoint: Double) throws -> (reads: Int, builds: Int, uploads: Int, marks: Int) {
            var d = JourneyMapDrawing(), sent = 0, marks = 0
            d.show(train(), progress: begin)
            for (n, p) in minute.enumerated() {
                if n % 10 == 9 { d.show(train(late: UInt32(n)), progress: p) }
                let was = try #require(d.parts), new = d.go(to: p, metresPerPoint: metresPerPoint), now = try #require(d.parts)
                #expect(new.lines == (uploads(was, now) > 0))
                (sent, marks) = (sent + uploads(was, now), marks + (new.marks ? 1 : 0))
            }
            return (d.reads, d.builds, sent, marks)
        }
        // near (zoom 15) each of its steps can be seen, on the flat map; from far away (zoom 9) one in six or seven
        let near = try follow(metresPerPoint: 1.6), far = try follow(metresPerPoint: 104)
        #expect(near.reads == 3 && near.builds == 1 && near.uploads == 120)
        #expect(far.reads == 3 && far.builds == 1 && (16...20).contains(far.uploads))
        // and the stops, with their names, only where one is passed
        #expect(near.marks == 1 && far.marks == 1)
    }

    @Test func goingAlongLooksAsIfMadeThere() {
        func look(_ p: JourneyMapParts) -> [String] {
            p.lines.map { "\($0.id) \($0.passed)" } + p.stops.map { "\($0.step) \($0.done) \($0.next) \($0.name ?? "-")" } + p.signs.map(\.label)
        }
        var on = JourneyMapParts(train())
        let places: [JourneyMapParts.Progress?] = [nil, .init(step: 0, km: 0), .init(step: 0, km: 0.03), .init(step: 1, km: 0), .init(step: 1, km: 0.01), .init(step: 1, km: 7),
                                                   .init(step: 1, km: 39.99), .init(step: 2, km: 0), .init(step: 1, km: 3), nil]
        for p in places {
            on.go(to: p)
            #expect(look(on) == look(JourneyMapParts(train(), progress: p)))
        }
        on.go(to: .init(step: 1, km: 7))
        #expect(on.stops.map(\.done) == [true, true, false, false] && on.stops.map(\.next) == [false, false, true, false])
        #expect(on.stops.map { $0.name != nil } == [true, false, true, true] && on.signs.isEmpty)
    }

    @Test func aJourneyIsPutTogetherAgainWhenItLooksDifferent() {
        var d = JourneyMapDrawing()
        d.show(train())
        d.show(train(late: 120))
        #expect(d.builds == 1)
        // another platform: its sign, but the ways are the same
        d.show(train(platform: "8"))
        #expect(d.builds == 2 && d.parts?.signs.first?.label == "8" && d.reads == 3)
        // a walk asked again, and once more the same
        let way = [c(7.4391, 46.951), c(7.44, 46.95)]
        d.show(train(platform: "8"), rerouted: [0: way])
        d.show(train(platform: "8"), rerouted: [0: way])
        #expect(d.builds == 3 && d.reads == 3 && d.parts?.lines.first?.coordinates.first?.latitude == 46.951)
        // another language: a floor below ground is written otherwise from right to left, also where there is no ride
        d.show(train(platform: "8"), rerouted: [0: way], language: AppLanguage(code: "ar", englishName: "Arabic"))
        #expect(d.builds == 4 && d.reads == 3)
        d.show(nil)
        #expect(d.parts == nil)
    }

    /// A train's line is led to its platforms once for each way and platform, and goes back when that is the usual one again.
    @Test func theLineIsLedToThePlatforms() throws {
        var d = JourneyMapDrawing()
        d.show(train())
        let rides = d.takeNew(), step = try #require(rides.keys.first), way = JourneyGeometry.ridePath(try #require(rides[step]))
        var isNone = d.takeNew().isEmpty
        #expect(isNone, "asked once")
        let led = LiveLine(way.map { LiveGeo.offset($0, east: 0, north: 20) }, cum: LiveGeo.cumKm(way))
        func latitude() -> Double? { d.parts?.lines.first { $0.step == step && $0.kind == .ride }?.coordinates.first?.latitude }
        var isNew = d.lay([step: led], of: rides)
        #expect(isNew && latitude() == led.points[0].latitude)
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

    /// Followed, the journey learns of another platform on the day: its train goes there, and its line with it. Its tunnels are shares of that line and looked for again.
    @Test func theLineGoesToAnotherPlatform() throws {
        var d = JourneyMapDrawing(), journey = train()
        d.show(journey)
        let first = d.takeNew(), step = try #require(first.keys.first), ride = try #require(first[step]), way = JourneyGeometry.ridePath(ride)
        var rides = d.takeRides().count, again = d.takeRides().count
        #expect(rides == 1 && again == 0)
        var isNew = d.lay([step: LiveLine(way.map { LiveGeo.offset($0, east: 0, north: 20) }, cum: LiveGeo.cumKm(way))], of: first)
        (rides, again) = (d.takeRides().count, d.takeRides().count)
        #expect(isNew && rides == 1 && again == 0, "a way that is laid anew")
        // (as the store has it: the ride's own stops change, the plan's legs stay)
        guard case .ride(var live) = journey.parts[step] else { Issue.record("no ride"); return }
        var calls = live.legs[0].calls
        let quay = LiveGeo.offset(calls[2].quay.pos.coordinate, east: 0, north: 12)
        (calls[2].quay.pos, calls[2].quay.label) = (Kante_V1_Coord(quay), "9")
        live.apply(.with { $0.calls = calls }, leg: 0)
        journey.parts[step] = .ride(live)
        d.show(journey)
        let asked = d.takeNew()
        #expect(asked[step].flatMap(JourneyGeometry.rideStops)?.contains { LiveGeo.distM($0.place, quay) < 0.1 } == true)
        isNew = d.lay([step: LiveLine(way.map { LiveGeo.offset($0, east: 0, north: 40) }, cum: LiveGeo.cumKm(way))], of: first)
        #expect(!isNew, "what was looked for with the platform before")
    }

    @Test func anotherStepIsDrawnAtOnce() {
        var d = JourneyMapDrawing()
        d.show(train(), progress: .init(step: 1, km: 39.95))
        func go(_ p: JourneyMapParts.Progress?) -> [Bool] {
            let new = d.go(to: p, metresPerPoint: 50)
            return [new.lines, new.marks]
        }
        #expect(go(.init(step: 1, km: 39.99)) == [false, false])
        #expect(go(.init(step: 2, km: 0)) == [true, true])
        #expect(go(nil) == [true, true])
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
