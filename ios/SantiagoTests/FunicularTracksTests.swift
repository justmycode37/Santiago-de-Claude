// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The two cars of a funicular on their own tracks, with Zürich's Polybahn as the hard one: out of a building, over a street on a bridge, a loop half way (the engine's ways of 26 December 2026).
struct FunicularTracksTests {
    static let up = "gfd`Hgycs@AeBIqBEYk@uC", down = "ehd`Hoeds@j@tCDXHpB@dB"
    static func all() throws -> FunicularTracks { FunicularTracks(text: String(decoding: try RepoFiles.data("ios/Santiago/Resources/Data/Map/funiculars.txt"), as: UTF8.self)) }
    private static func way(_ text: String, _ f: FunicularTracks) -> LiveLine {
        LiveLine(TrackSide(passes: true).lay(Polyline.decode(text, precision: Polyline.hopPrecision), on: f))
    }
    /// The place so many metres along it.
    private static func at(_ l: LiveLine, _ metres: Double) -> CLLocationCoordinate2D {
        let km = min(max(0, metres / 1000), l.lengthKm), k = max(1, l.cum.firstIndex { $0 >= km } ?? l.cum.count - 1), d = l.cum[k] - l.cum[k - 1], t = d > 0 ? (km - l.cum[k - 1]) / d : 0, a = l.points[k - 1], b = l.points[k]
        return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t)
    }

    @Test func thereAreAllWithALoop() throws {
        let f = try Self.all()
        #expect(f.lines.count > 40)
        #expect(FunicularTracks(text: "").lines.isEmpty && FunicularTracks(text: "a b\n\nabc d e f").lines.isEmpty)
        #expect(TrackSide.of(.funicular, from: nil, to: nil) == TrackSide(passes: true))
    }

    /// Up and down at once, as they go: beside each other in the loop, on one track before and after it.
    @Test func theCarsPassEachOther() throws {
        let f = try Self.all(), up = Self.way(Self.up, f), down = Self.way(Self.down, f), length = up.lengthKm * 1000
        #expect(abs(length - down.lengthKm * 1000) < 2)
        #expect(LiveGeo.distM(up.points[0], down.points[down.points.count - 1]) < 1 && LiveGeo.distM(up.points[up.points.count - 1], down.points[0]) < 1)
        // (cars of 2.6 m, 12 m long)
        for x in stride(from: -6.0, through: 6, by: 1) { for y in stride(from: -6.0, through: 6, by: 1) {
            #expect(LiveGeo.distM(Self.at(up, length / 2 + x), Self.at(down, length / 2 + y)) > 2.6)
        } }
        // as the engine has them they go right through each other
        let plain = LiveLine(Polyline.decode(Self.up, precision: Polyline.hopPrecision)), back = LiveLine(Polyline.decode(Self.down, precision: Polyline.hopPrecision))
        #expect(LiveGeo.distM(Self.at(plain, plain.lengthKm * 500), Self.at(back, back.lengthKm * 500)) < 1)
        // the one that goes up is on the right of the one that comes down
        let a = Self.at(up, length / 2), d = LiveGeo.xy(Self.at(up, length / 2 + 5), from: a), o = LiveGeo.xy(Self.at(down, length / 2), from: a)
        #expect(d.x * o.y - d.y * o.x > 0)
        // before the loop both are on one track
        #expect(LiveGeo.distM(Self.at(up, 15), Self.at(down, length - 15)) < 0.5)
    }

    /// Everywhere on the surveyed track: up at an even slope, also in both stations and over the street, whatever the land under it is.
    @Test(arguments: [up, down]) func itStaysOnItsTrack(text: String) throws {
        let tracks = try #require(RideHeightsTests.world?.tracks), f = try Self.all()
        let t = try #require(RideTrack(Self.way(text, f), .funicular, tracks))
        #expect(t.sea.allSatisfy { !$0.isNaN })
        func heights(_ land: Double?) throws -> [Double] {
            let g = RideGround(land: { _ in land.map { ($0, 0.4) } }, rails: { _ in nil }, decks: { _, _, _, _ in })
            return try #require(RideProfile.heights(t, g, in: 0..<t.places.count)).heights.map(Double.init)
        }
        let h = try heights(nil)
        for street in [405.0, 412, 430] { #expect(zip(h, try heights(street)).allSatisfy { abs($0 - $1) < 0.01 }) }
        // (26 % at most is what is told of it; the last place may be nearer than 5 m)
        let slopes = zip(h, h.dropFirst()).dropLast().map { abs($0 - $1) / WayHeights.step }
        #expect(slopes.allSatisfy { $0 > 0.17 && $0 < 0.27 }, "\(slopes)")
        #expect(zip(slopes, slopes.dropFirst()).allSatisfy { abs($0 - $1) < 0.03 }, "\(slopes)")
        // over the street the car is well above the trams, or whatever goes there on rails
        var near: [RailTracks.Spot] = [], over: [Double] = []
        for (k, p) in t.places.enumerated() {
            tracks.near(p, toward: .zero, room: 4, into: &near)
            for s in near where s.kind.contains(.tram) && !s.kind.contains(.under) { over.append(h[k] - s.sea) }
        }
        #expect(!over.isEmpty && over.allSatisfy { $0 > 4 }, "\(over)")
        #expect(abs(h[0] - h[h.count - 1]) > 33)
    }

    /// A car that stands at an end, half of it beyond, is as steep there as on its way; a train does not climb on.
    @Test func atTheEndsItIsAsSteep() {
        let h = WayHeights((0..<30).map { 410 + Float($0) * 5 * 0.24 }, under: [Bool](repeating: false, count: 30), version: 1), p = EncodedPath("p")
        func ride(_ m: Kante_V1_Mode) -> RideHeights { RideHeights(RideWay(now: p, mode: m, length: 145, back: 0), now: h) }
        for (rear, front) in [(-8.8, 0.0), (-4.4, 4.4), (70, 78.8), (145, 153.8), (140.6, 149.4)] {
            #expect(abs(ride(.funicular).at(front, now: 0).sea - ride(.funicular).at(rear, now: 0).sea - 8.8 * 0.24) < 0.02, "\(rear)")
        }
        #expect(ride(.rail).at(-100, now: 0).sea == 410)
    }

    /// Every one of them: the two tracks lie apart in the middle, and a way between its ends goes over its own one.
    @Test func allOfThemPass() throws {
        let f = try Self.all()
        for l in f.lines {
            let ends = [l.right[0], l.right[l.right.count - 1]], a = LiveLine(f.lay(l.right)), b = LiveLine(f.lay(l.left.reversed())), m = a.lengthKm * 500
            #expect(LiveGeo.distM(a.points[0], ends[0]) < 1 && LiveGeo.distM(b.points[0], ends[1]) < 1)
            // (the middle of the loop, which is not always that of the way)
            let apart = stride(from: m * 0.7, through: m * 1.3, by: 2).map { d in b.points.indices.dropFirst().map { k in Self.away(Self.at(a, d), b.points[k - 1], b.points[k]) }.min() ?? 0 }.max() ?? 0
            #expect(apart > 2 && apart < 15, "\(ends[0]): \(apart) m")
        }
        // what is none of them stays as it is
        let other = [CLLocationCoordinate2D(latitude: 47.3765, longitude: 8.5444), CLLocationCoordinate2D(latitude: 47.3795, longitude: 8.5444)]
        #expect(f.lay(other).map(\.latitude) == other.map(\.latitude) && f.lay([]).isEmpty)
    }
    private static func away(_ p: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let u = LiveGeo.xy(a, from: p), v = LiveGeo.xy(b, from: p), d = SIMD2(v.x - u.x, v.y - u.y), l = simd_length_squared(d), o = SIMD2(u.x, u.y)
        return simd_length(o + d * (l > 0 ? min(1, max(0, -simd_dot(o, d) / l)) : 0))
    }
}
