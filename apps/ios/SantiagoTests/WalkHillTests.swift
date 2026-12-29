// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// "Walk uphill", "Walk downhill" at the start of a walk.
final class WalkHillTests: XCTestCase {
    private let NOW = Town.noon + 3600

    /// 200 m to the north from the middle of the town.
    private func way(
        _ pts: [CLLocationCoordinate2D] = [Town.at(0, 0), Town.at(0, 60), Town.at(0, 200)],
        _ change: (inout Kante_V1_Walk) -> Void = { _ in }
    ) throws -> WalkParts {
        var leg = Town.walk(.direct, pts, dep: Town.noon, seconds: 150)
        change(&leg.walk)
        return try XCTUnwrap(WalkParts(leg.walk))
    }
    private func street(_ a: (Double, Double), _ b: (Double, Double), isSeparated: Bool = false) -> WalkCues
        .Street
    {
        .init(
            a: Town.at(a.0, a.1),
            b: Town.at(b.0, b.1),
            isSeparated: isSeparated
        )
    }
    private var along: WalkCues.Street { street((0, -50), (0, 250)) }
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testSamplingTheMap() throws {
        let plan = try XCTUnwrap(WalkCues.hillSamples(way()))
        let north = plan.coverage.map { Town.en($0).n.rounded() }
        XCTAssertEqual(north, [-18, 0, 15, 30, 48, 65])
        XCTAssertEqual(WalkCues.hill(plan, height: { 500 + 0.1 * Town.en($0).n }) { [self.along] }, .up)
        XCTAssertEqual(WalkCues.hill(plan, height: { 500 - 0.1 * Town.en($0).n }) { [self.along] }, .down)
        XCTAssertNil(WalkCues.hill(plan, height: { _ in nil }) { XCTFail("no land"); return [] })
        XCTAssertNil(WalkCues.hillSamples(try way { $0.stairsUp = 12 }))
        XCTAssertNil(WalkCues.hillSamples(try way { $0.approximate = true }))
    }

    func testItIsTheHeadingAndWhereToStays() throws {
        var g = Guidance(kind: .gps, action: .walk, key: "walk|0")
        (g.place, g.metres) = ("Platform 7", 330)
        XCTAssertEqual(g.headline, g.title)
        XCTAssertNil(g.onward)
        g.hill = .up
        XCTAssertEqual(g.headline, "Walk uphill")
        XCTAssertEqual(g.onward, "Platform 7")
        XCTAssertEqual(g.title, "Walk to Platform 7", "on the lock screen, where the way is not seen")
        XCTAssertTrue(g.spoken.hasPrefix("Walk uphill · 330 m · Platform 7"), g.spoken)
    }

    /// Only in the first steps, by a good fix, and never beside another hint.
    func testWhenItIsLookedUp() throws {
        let dep = NOW + 600, pin = Town.at(0, 0)
        var m = Traveller([Town.walk(.direct, [Town.at(0, -400), pin], dep: dep, seconds: 300)], to: "Park", pin: pin)
        func asks(_ m: Traveller) -> Int? {
            m.f.hillWalk(m.says, now: m.now)?.step
        }
        XCTAssertNil(asks(m), "no position")
        m.fix(0, -400, dep, acc: 5)
        m.fix(0, -396, dep + 3, acc: 5)
        XCTAssertEqual(asks(m), 0)
        var g = try XCTUnwrap(m.says)
        g.cue = "Head toward the front of the bus"
        XCTAssertNil(m.f.hillWalk(g, now: m.now))
        for s in 1 ... 10 { m.fix(0, -396 + 3 * Double(s), dep + 3 + 2 * Double(s), acc: 5) }
        XCTAssertEqual(m.says?.action, .walk)
        XCTAssertNil(asks(m), "well on the way")
    }

    // MARK: The streets of a map tile

    func testTheStreetsOfATile() throws {
        let key = TileKey(14, 8530, 5800)
        func pieces(_ words: [String: String]) throws -> [WalkCues.Street] {
            NearStreets.pieces(
                try VectorTile(Self.tile([(0, 0), (2048, 2048), (4096, 2048)], words)),
                key
            )
        }
        let plain = try pieces(["class": "minor"])
        XCTAssertEqual(plain.count, 2)
        XCTAssertEqual(plain[0].a.longitude, 8530.0 / 16384 * 360 - 180, accuracy: 1e-9)
        XCTAssertEqual(LocalFrame.y(plain[0].b.latitude) * 16384, 5800.5, accuracy: 1e-6)
        XCTAssertFalse(plain[0].isSeparated)
        XCTAssertEqual(try pieces(["class": "rail"]).count, 0)
        XCTAssertEqual(try pieces(["class": "minor", "brunnel": "bridge"]).map(\.isSeparated), [true, true])
        XCTAssertEqual(try pieces(["class": "path", "subclass": "steps"]).map(\.isSeparated), [true, true])
        XCTAssertEqual(try pieces(["class": "minor", "layer": "-1"]).map(\.isSeparated), [true, true])
        XCTAssertEqual(try pieces(["class": "minor", "layer": "0"]).map(\.isSeparated), [false, false])
    }

    func testAtATilesEdgeNothingIsSaid() {
        let west = 8530.0 / 16384 * 360 - 180
        XCTAssertNil(NearStreets.key(LiveGeo.offset(.init(latitude: 46.9485, longitude: west), east: 20, north: 0)))
        XCTAssertEqual(
            NearStreets.key(LiveGeo.offset(.init(latitude: 46.9485, longitude: west), east: 200, north: 0))?.x,
            8530
        )
    }

    /// A tile with one line, as swisstopo's are packed.
    private static func tile(_ way: [(Int, Int)], _ words: [String: String]) -> Data {
        func number(_ v: Int) -> [UInt8] {
            var v = UInt64(bitPattern: Int64(v)),
                out: [UInt8] = []; repeat
            {
                out.append(UInt8(v & 0x7f) | (v > 0x7f ? 0x80 : 0)); v >>= 7
            } while v >
                0; return out
        }
        func field(_ n: Int, _ b: [UInt8]) -> [UInt8] {
            number(n << 3 | 2) + number(b.count) + b
        }
        func zig(_ v: Int) -> [UInt8] {
            number(v << 1 ^ v >> 63)
        }
        let list = words.sorted { $0.key < $1.key }
        let steps = zip(way, way.dropFirst()).flatMap { zig($1.0 - $0.0) + zig($1.1 - $0.1) }
        let line = field(2, list.indices.flatMap { number($0) + number($0) }) + [0x18, 2] + field(
            4,
            number(9) + zig(way[0].0) + zig(way[0].1) + number((way.count - 1) << 3 | 2) + steps
        )
        return Data(field(
            3,
            field(1, Array("transportation".utf8)) + field(2, line) + list
                .flatMap { field(3, Array($0.key.utf8)) } + list.flatMap { field(
                    4,
                    field(1, Array($0.value.utf8))
                ) } + [0x28] + number(4096) + [0x78, 2]
        ))
    }
}
