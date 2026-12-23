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

    @Test func onlyALineThatWouldNotStandOutHasAnOutline() throws {
        #expect(JourneyMapParts.edge(0x344D77, dark: false) == nil)
        #expect(JourneyMapParts.edge(0xFDC300, dark: true) == nil)
        // a colour near the ground's has a deeper tone of itself round it, or a lighter one
        for (color, ground, dark) in [(0xFDC300, 0xFFFFFF, false), (0x1A1A1A, 0x151515, true)] as [(UInt32, UInt32, Bool)] {
            let edge = try #require(JourneyMapParts.edge(color, dark: dark))
            #expect(LineColors.contrast(edge, ground) > LineColors.contrast(color, ground))
        }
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
        parts.walk(w, step: 0, progress)
        return parts
    }

    @Test func aWalkBelowGroundIsItsOwnPieceBetweenPortals() {
        let p = walk { w in
            w.levels = ([0, 0, -1, 0, 0] as [Float]).map { l in var f = Kante_V1_Floor(); f.level = l; return f }
        }
        #expect(p.lines.map(\.kind) == [.walk, .under, .walk])
        #expect(p.portals.count == 2)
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
