// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The pool of pages of the ground's picture: which are wanted, which layer they get, and that every place finds the best there is.
@MainActor struct GroundPagesTests {
    static let swiss = MercatorRect(west: LocalFrame.x(5.96), north: LocalFrame.y(47.81), east: LocalFrame.x(10.49), south: LocalFrame.y(45.82))

    static func frame(_ zoom: Double, pitch: Double = 60, bearing: Double = 20, latitude: Double = 46.95, longitude: Double = 7.45, time: Double = 100) -> WorldFrame {
        let at = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return WorldFrame(MapCamera(middle: at, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874)), anchor: LocalFrame(at), shift: 0, rise: 1, scale: 3, time: time)
    }
    static func choose(_ p: inout GroundPages, _ f: WorldFrame, _ count: Int, sharp: Double = 2) { p.choose(f, sharp: sharp, count: count, bounds: swiss) { _ in (0, 0) } }

    /// Places of the ground all over the screen: on Mercator's map, and metres from the eye.
    static func places(_ f: WorldFrame) -> [(x: Double, y: Double, away: Double)] {
        var out: [(Double, Double, Double)] = []
        for i in 0..<12 { for j in 0..<24 {
            guard let hit = f.meet(CGPoint(x: 5 + Double(i) * 35, y: 5 + Double(j) * 37), reach: 400_000, land: { _ in 0 }) else { continue }
            let x = LocalFrame.x(hit.place.longitude), y = LocalFrame.y(hit.place.latitude)
            if x > swiss.west, x < swiss.east, y > swiss.north, y < swiss.south { out.append((x, y, simd_length(f.metres(hit.place, height: 0) - f.eye))) }
        } }
        return out
    }

    /// Once all pages are there, each place has one that is sharp enough, by the way the shader looks for it.
    @Test(arguments: [9.6, 12.5, 14.0, 16.0, 18.0]) func everyPlaceIsSharp(_ zoom: Double) {
        let f = Self.frame(zoom)
        var p = GroundPages(count: 200)
        for n in 1...200 {
            Self.choose(&p, f, n)
            guard let w = p.wishes.first else { break }
            #expect(p.take(w.key, count: n) != nil)
            p.made(w.key, at: 0)
        }
        #expect(p.wishes.isEmpty && p.strain == 1)
        let places = Self.places(f)
        #expect(places.count > 100)
        for q in places {
            let wanted = Int((log2(p.near / q.away)).rounded(.up))
            guard let got = p.look(q.x, q.y, level: wanted + 1) else { Issue.record("nothing at \(q)"); continue }
            #expect(Int(got.key.level) >= min(GroundPages.last, wanted), "\(got.key) \(wanted)")
            #expect(got.shown == 1 && p.layers[got.layer]?.key == got.key)
        }
    }

    /// The first few pages cover all of the screen, coarsely; from then on no place is ever empty, whatever is still missing.
    @Test func coarseFirstAndNeverEmpty() {
        let f = Self.frame(15)
        var p = GroundPages(count: 32), covered = false
        for n in 1...60 {
            Self.choose(&p, f, n)
            let empty = Self.places(f).count { p.look($0.x, $0.y, level: GroundPages.last) == nil }
            if empty == 0 { covered = true }
            #expect(!covered || empty == 0)
            if n == 12 { #expect(covered) }
            guard let w = p.wishes.first else { break }
            if p.take(w.key, count: n) != nil { p.made(w.key, at: 0) }
        }
        #expect(covered)
    }

    /// The pool never grows. When more is wanted than fits, all of it gets a little less sharp until it does, and no page on the screen is thrown out.
    @Test func theMemoryIsFixed() {
        var p = GroundPages(count: 24)
        for n in 1...400 {
            Self.choose(&p, Self.frame(14.5), n, sharp: 1)
            let before = p.layers.compactMap { $0 }.filter { $0.used == n }.map(\.key)
            if let w = p.wishes.first, p.take(w.key, count: n) != nil { p.made(w.key, at: 0) }
            #expect(before.allSatisfy { p.has($0) })
            #expect(p.layers.count == 24)
        }
        #expect(p.wanted <= 24 && p.wishes.isEmpty && p.strain > 1)
    }

    /// A page fades in over what was there, and what a flight leaves behind makes room.
    @Test func pagesFadeInAndMakeRoom() throws {
        var p = GroundPages(count: 32), n = 0
        for i in 0..<40 {
            let f = Self.frame(15, longitude: 7.45 + Double(i) * 0.02, time: 100 + Double(i))
            for _ in 0..<40 {
                n += 1
                Self.choose(&p, f, n)
                guard let w = p.wishes.first else { break }
                try #require(p.take(w.key, count: n) != nil)
                p.made(w.key, at: f.time - 1)
            }
            #expect(p.wishes.isEmpty)
        }
        let f = Self.frame(16.5, longitude: 8.23, time: 200)
        Self.choose(&p, f, n + 1)
        let w = try #require(p.wishes.last)
        _ = p.take(w.key, count: n + 1)
        let r = GroundPages.rect(w.key), x = (r.west + r.east) / 2, y = (r.north + r.south) / 2
        Self.choose(&p, f, n + 2)
        #expect(p.look(x, y, level: Int(w.key.level))?.key != w.key) // (taken, but its picture is not there yet)
        p.made(w.key, at: 200)
        Self.choose(&p, Self.frame(16.5, longitude: 8.23, time: 200.125), n + 3)
        let half = try #require(p.look(x, y, level: Int(w.key.level)))
        #expect(half.key == w.key && abs(half.shown - 0.5) < 0.02 && p.moving)
        Self.choose(&p, Self.frame(16.5, longitude: 8.23, time: 201), n + 4)
        #expect(p.look(x, y, level: Int(w.key.level))?.shown == 1)
    }
}
