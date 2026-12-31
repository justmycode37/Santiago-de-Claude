// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The heights of rails in tunnels. How deep they lie is the shared rules' (engine/rust/crates/tunnel, with its tests); here is what the app adds: the
/// heights before the portals, asked where the rules say and remembered.
nonisolated struct TunnelHeightsTests {
    init() throws {
        try RulesDoor.open()
    }

    /// In the middle of the Gotthard base tunnel, from Erstfeld in the north at 460 m to Bodio in the south at 312 m.
    private static let inside: CLLocationCoordinate2D? = {
        guard let text = try? RepoFiles.data("shared/rail-tunnels.txt") else { return nil }
        return String(decoding: text, as: UTF8.self).split(separator: "\n").lazy
            .compactMap { l -> CLLocationCoordinate2D? in
                Polyline.decode(String(l), precision: 5).min { abs($0.latitude - 46.6) < abs($1.latitude - 46.6) }
            }
            .first { p in
                abs(p.latitude - 46.6) < 0.05 && p.longitude > 8.68 && p.longitude < 8.85 && TunnelsWire
                    .portals(.init(at: VehicleBodies.point(p), mode: Kante_V1_Mode.rail.rawValue))?.portals
                    .contains { $0.at[0] > 46.8 } == true
            }
    }()
    private static func way(_ c: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
        c.latitude > 46.6 ? 460 : 312
    }

    @Test func theRailsLieBetweenTheEnds() throws {
        let p = try #require(Self.inside)
        var t = TunnelHeights()
        // (asked outside the macro: it changes what `t` keeps)
        let hAsked = t.height(at: p, .rail, version: 1, ground: 2300, way: Self.way)
        let h = try #require(hAsked)
        #expect(h > 312 && h < 445, "\(h) at \(p)")
        #expect(t.height(at: p, .tram, version: 1, ground: 2300, way: Self.way) == nil, "another kind of rails")
        let far = LiveGeo.offset(p, east: 500, north: 0)
        #expect(t.height(at: far, .rail, version: 1, ground: 2300, way: Self.way) == nil, "beside it")
        // (a valley over it, and no land known)
        let lowAsked = t.height(at: p, .rail, version: 1, ground: 300, way: Self.way)
        let low = try #require(lowAsked)
        #expect(low < 300)
        #expect(t.height(at: p, .rail, version: 1, ground: nil, way: Self.way) == h)
    }

    @Test func thePortalsAreRememberedForAsLongAsTheLandStays() throws {
        let p = try #require(Self.inside)
        var t = TunnelHeights(), asked: [SIMD2<Double>] = [], isThere = false
        func way(_ c: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
            asked.append(toward)
            return isThere || c.latitude > 46.6 ? 400 : nil
        }
        #expect(t.height(at: p, .rail, version: 1, ground: nil, way: way) == nil, "one portal is not known")
        let portals = asked.count
        #expect(portals > 1 && asked.allSatisfy { abs(simd_length($0) - 1) < 1e-6 })
        isThere = true
        #expect(t.height(at: p, .rail, version: 1, ground: nil, way: way) == nil && asked.count == portals)
        #expect(t.height(at: p, .rail, version: 2, ground: nil, way: way) != nil && asked.count == 2 * portals)
        #expect(t.height(at: p, .rail, version: 2, ground: nil, way: way) != nil && asked.count == 2 * portals)
    }

    @Test func alongIsAskedForManyAtOnce() throws {
        let p = try #require(Self.inside), north = LiveGeo.offset(p, east: 0, north: 10),
            far = LiveGeo.offset(p, east: 500, north: 0)
        #expect(TunnelHeights.along(from: [p, far], to: [north, LiveGeo.offset(far, east: 0, north: 10)], .rail) == [
            true,
            false
        ])
        #expect(TunnelHeights.along(from: [p], to: [north], .bus) == [false])
        #expect(TunnelHeights.along(from: [], to: [], .rail).isEmpty)
    }
}
