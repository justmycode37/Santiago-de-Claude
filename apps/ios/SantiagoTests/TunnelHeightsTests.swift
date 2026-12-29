// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The heights of rails in tunnels: straight between the portals, whatever OpenStreetMap cut them into.
nonisolated struct TunnelHeightsTests {
    private static let frame = LocalFrame(CLLocationCoordinate2D(latitude: 46.6, longitude: 8.6))
    private static func at(_ x: Double, _ y: Double = 0) -> CLLocationCoordinate2D {
        frame.place(SIMD2(x, y))
    }
    /// Rails that rise by one metre in ten to the east, and a mountain that begins in a cliff some metres before the portals.
    private static func way(_ c: CLLocationCoordinate2D,
                            _ toward: SIMD2<Double>) -> Double?
    {
        let x = frame.metres(c).x; return 500 + min(
            10_000,
            max(0, x)
        ) / 10 + (x > -5 && x < 10_005 ? 800 : 0)
    }

    @Test func straightFromPortalToPortal() throws {
        var t = TunnelHeights(trains: [[Self.at(0), Self.at(4000), Self.at(10_000)]])
        for x in [0.0, 1234, 4000, 9000, 10_000] {
            let h = t.height(at: Self.at(x, 1), .rail, version: 1, way: Self.way)
            #expect(try abs(#require(h) - (500 + x / 10)) < 0.5)
        }
        #expect(t.height(at: Self.at(5000, 9), .rail, version: 1, way: Self.way) == nil, "beside it")
        #expect(t.height(at: Self.at(10_020), .rail, version: 1, way: Self.way) == nil, "past it")
        #expect(t.height(at: Self.at(5000), .tram, version: 1, way: Self.way) == nil, "another kind of rails")
        #expect(t.portals(at: Self.at(5000), .rail).count == 2 && t.portals(at: Self.at(5000, 50), .rail).isEmpty)
    }

    /// Cut into three, one of them the other way round, the ends a metre or two apart.
    @Test func cutPiecesAreOne() throws {
        var t = TunnelHeights(trains: [
            [Self.at(0), Self.at(3000)],
            [Self.at(7000, 1), Self.at(3001)],
            [Self.at(7001), Self.at(10_000)]
        ])
        let h = t.height(at: Self.at(5000), .rail, version: 1, way: Self.way)
        #expect(try abs(#require(h) - 1000) < 1)
        #expect(t.portals(at: Self.at(5000), .rail).count == 2)
    }

    /// A second track joins in the middle, at a corner of the first: no portal there.
    @Test func aForkIsNoPortal() throws {
        var t = TunnelHeights(trains: [
            [Self.at(0), Self.at(5000), Self.at(10_000)],
            [Self.at(5000), Self.at(10_000, 3000)]
        ])
        #expect(t.portals(at: Self.at(5000), .rail).count == 3)
        let middle = t.height(at: Self.at(5000), .rail, version: 1, way: Self.way), before = t.height(
            at: Self.at(2500),
            .rail,
            version: 1,
            way: Self.way
        )
        let fork = try #require(middle)
        #expect(fork > 1100 && fork < 1250, "between 500 and twice 1500: \(fork)")
        #expect(try abs(#require(before) - (500 + fork) / 2) < 1)
    }

    @Test func thePortalsAreRememberedForAsLongAsTheLandStays() {
        var t = TunnelHeights(trains: [[Self.at(0), Self.at(1000)]]), asked = 0, isThere = false
        func way(_ c: CLLocationCoordinate2D,
                 _ toward: SIMD2<Double>) -> Double?
        {
            asked += 1; return isThere || Self.frame.metres(c)
                .x < 500 ? 700 : nil
        }
        #expect(t.height(at: Self.at(500), .rail, version: 1, way: way) == nil, "one portal is not known")
        isThere = true
        #expect(t.height(at: Self.at(400), .rail, version: 1, way: way) == nil && asked == 2)
        #expect(t.height(at: Self.at(400), .rail, version: 2, way: way) == 700 && t.height(
            at: Self.at(600),
            .rail,
            version: 2,
            way: way
        ) == 700 && asked == 4)
    }

    /// Asked ten metres before the portal, along the rails and not where their last metre points: there may be a bridge.
    @Test func theHeightIsThatBeforeThePortal() {
        var t = TunnelHeights(trains: [[Self.at(0, 0.5), Self.at(0.5), Self.at(1000)]]), asked: [(
            SIMD2<Double>,
            SIMD2<Double>
        )] = []
        #expect(t
            .height(at: Self.at(500), .rail, version: 1) { asked.append((Self.frame.metres($0), $1)); return 700 } ==
            700)
        let ends = asked.sorted { $0.0.x < $1.0.x }
        #expect(ends.count == 2 && simd_length(ends[0].0 - SIMD2(-10, 0.5)) < 0.1 && simd_length(ends[1].0 - SIMD2(
            1010,
            0
        )) < 0.1)
        #expect(ends.count == 2 && ends[0].1.x < -0.99 && ends[1].1.x > 0.99)
    }

    @Test func oddLinesDoNoHarm() {
        var t = TunnelHeights(
            trains: [[], [Self.at(0)], [Self.at(5), Self.at(5)], [
                Self.at(100),
                Self.at(200),
                Self.at(200, 100),
                Self.at(100)
            ]],
            trams: []
        )
        #expect(t.height(at: Self.at(150), .rail, version: 1, way: Self.way) == nil, "a ring has no portal")
        #expect(t.height(at: Self.at(5), .rail, version: 1, way: Self.way) == nil)
    }

    /// The app's own: in the middle of the Gotthard base tunnel, 2 km under the mountain, the rails are between the heights of its ends.
    @Test func theLongestOfAll() throws {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"] ?? URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appending(path: "../Santiago/Resources/Data").path
        let text = try String(contentsOf: URL(fileURLWithPath: dir + "/Map/rail-tunnels.txt"), encoding: .utf8),
            began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let all = RailTunnels.heights(text: text)
        #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began < 5_000_000_000)
        // (Erstfeld in the north at 460 m, Bodio in the south at 312 m)
        func way(_ c: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
            c.latitude > 46.6 ? 460 : 312
        }
        var heights = all, seen = 0
        for line in text.split(separator: "\n").map({ Polyline.decode(String($0), precision: 5) }) {
            // (where it is about half way)
            guard let p = line.min(by: { abs($0.latitude - 46.6) < abs($1.latitude - 46.6) }),
                  abs(p.latitude - 46.6) < 0.05, p.longitude > 8.68, p.longitude < 8.85, heights.portals(
                      at: p,
                      .rail
                  ).contains(where: { $0.latitude > 46.8 }) else { continue }
            let found = heights.height(at: p, .rail, version: 1, way: way), h = try #require(found)
            #expect(h > 330 && h < 445, "\(h) at \(p)")
            seen += 1
        }
        #expect(seen > 0)
    }
}
