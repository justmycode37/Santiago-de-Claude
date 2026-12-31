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
}
