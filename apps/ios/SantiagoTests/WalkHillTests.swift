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
    /// - Parameter grade: how much the land rises to the north, of 1
    private func word(_ grade: Double, _ w: WalkParts, _ streets: [WalkCues.Street]? = nil) -> WalkCues.Hill? {
        WalkCues.hill(w, height: { 500 + grade * Town.en($0).n }) { streets ?? [self.along] }
    }

    func testASteepStartIsSaid() throws {
        let w = try way()
        XCTAssertEqual(word(0.1, w), .up)
        XCTAssertEqual(word(-0.1, w), .down)
        XCTAssertNil(word(0, w))
        XCTAssertNil(word(0.05, w), "that is not steep")
        XCTAssertEqual(try word(0.1, way([Town.at(0, 200), Town.at(0, 0)])), .down, "the other way round")
        XCTAssertNil(try word(0.1, way([Town.at(0, 0), Town.at(0, 50)])), "too short to say")
        XCTAssertNil(try word(0.1, way([Town.at(0, 0), Town.at(0, 15), Town.at(80, 15)])), "round a corner")
    }

    func testTheLandHasToLeaveNoDoubt() throws {
        let w = try way()
        XCTAssertNil(
            WalkCues.hill(w, height: { let n = Town.en($0).n; return n > 40 ? nil : 500 + 0.1 * n }) { [self.along] },
            "not known up to its end"
        )
        XCTAssertNil(
            WalkCues.hill(w, height: { let q = Town.en($0); return 500 + (q.e > 2 ? 0 : 0.1 * q.n) }) { [self.along] },
            "a wall beside it"
        )
        XCTAssertNil(WalkCues.hill(w, height: { 500 + 0.1 * min(20, Town.en($0).n) }) { [self.along] }, "only a ramp")
    }

    func testTheStreetsHaveToLeaveNoDoubt() throws {
        let w = try way()
        XCTAssertNil(word(0.1, w, []), "no street is known there")
        XCTAssertNil(word(0.1, w, [street((0, 0), (0, 250))]), "it only begins there")
        XCTAssertNil(
            word(0.1, w, [along, street((-30, 10), (30, 10))]),
            "another one crosses: which way are they looking?"
        )
        XCTAssertEqual(word(0.1, w, [along, street((-30, 40), (30, 40))]), .up, "further on it may")
        XCTAssertNil(
            word(0.1, w, [along, street((3, 25), (3, 60), isSeparated: true)]),
            "a bridge or a stairway along it"
        )
    }

    func testOnlyAtTheStartOfAnOpenWay() throws {
        let now = Town.noon * 1000
        func may(_ w: WalkParts, _ e: Double = 0, acc: Double = 8, age: Double = 0) -> Bool {
            WalkCues.mayTellHill(
                w,
                at: LiveFix(coordinate: Town.at(e, 0), accuracy: acc, time: now - age * 1000),
                now: now
            )
        }
        let w = try way()
        XCTAssertTrue(may(w))
        XCTAssertFalse(may(w, 16))
        XCTAssertFalse(may(w, acc: 16))
        XCTAssertFalse(may(w, age: 21))
        XCTAssertFalse(WalkCues.mayTellHill(w, at: nil, now: now))
        XCTAssertFalse(may(try way { $0.stairsUp = 12 }))
        XCTAssertFalse(may(try way { $0.lifts = 1 }))
        XCTAssertFalse(may(try way { $0.approximate = true }))
    }

    /// What there is to be known is where the rule looks.
    func testTheLandIsAskedForWhereItIsLookedAt() throws {
        let north = WalkCues.hillPoints(try way()).map { Town.en($0).n }
        XCTAssertEqual(north.map { $0.rounded() }, [-18, 0, 15, 30, 48, 65])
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
