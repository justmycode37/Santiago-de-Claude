// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Which level of a station the map shows: by itself on the way, and by hand (docs/world-levels.md).
struct LevelGuideTests {
    /// From platform 11 down to the passage, along it, and down to platform 41.
    private let down = LevelWay(start: 0, changes: [.init(from: 60, to: 80, start: 0, end: -2), .init(from: 150, to: 170, start: -2, end: -4)])
    private func at(_ m: Double) -> LevelGuide.Play { .init(step: 3, way: down, metres: m) }

    @Test func theLevelsOfAWalkAreRead() {
        // (a degree of latitude is some 111 km: each step here is 10 m)
        func line(_ n: Int) -> [CLLocationCoordinate2D] { (0..<n).map { CLLocationCoordinate2D(latitude: 47 + Double($0) * 10 / 111_195, longitude: 8) } }
        let way = LevelWay(line(8), levels: [0, 0, -0.5, -1, -1, -2.4, -4, -4])
        #expect(way.start == 0 && way.end == -4 && way.changes.count == 2)
        #expect(zip(way.changes, [(10.0, 30.0, 0.0, -1.0), (40, 60, -1, -4)]).allSatisfy { abs($0.from - $1.0) < 0.1 && abs($0.to - $1.1) < 0.1 && $0.start == $1.2 && $0.end == $1.3 }, "\(way.changes)")
        // a lift is one place
        let p = line(3), lift = LevelWay([p[0], p[1], p[1], p[2]], levels: [0, 0, -4, -4])
        #expect(lift.changes == [.init(from: lift.changes[0].from, to: lift.changes[0].from, start: 0, end: -4)])
        // flights one after the other
        #expect(LevelWay(line(3), levels: [0, -2, -4]).changes.map(\.end) == [-2, -4])
        #expect(LevelWay(line(3), levels: [nil, nil, nil]) == LevelWay(start: 0, changes: []))
    }

    @Test func itGoesDownOnTheStairsAndNotBackAndForth() {
        var g = LevelGuide()
        var shown: [Double?] = []
        for m in stride(from: 0.0, through: 200, by: 2) { if g.go(at(m)) { shown.append(g.level) } }
        #expect(shown == [0, -2, -4])
        // the place of somebody underground jumps about: not the map
        g = LevelGuide()
        g.go(at(50))
        #expect(g.level == 0 && !g.go(at(64)))
        #expect(g.go(at(67)) && g.level == -2, "on the stairs")
        for m in [62.0, 70, 58, 66, 55] { #expect(g.go(at(m)) == false, "still, at \(m) m") }
        #expect(g.go(at(50)) && g.level == 0, "turned round")
    }

    @Test func theSensorsKnowBetterOnceTheyAreSure() {
        var g = LevelGuide()
        g.go(at(100), now: 0)
        #expect(g.level == -2)
        #expect(!g.go(at(100), indoor: -4, now: 1) && !g.go(at(100), indoor: -4, now: 2.5))
        #expect(g.go(at(100), indoor: -4, now: 3) && g.level == -4)
        #expect(g.go(at(100), indoor: -4, now: 4) == false, "and stays")
        #expect(g.go(at(100), indoor: nil, now: 5) && g.level == -2)
        // now one level, now the other: neither
        for n in 0..<20 { #expect(g.go(at(100), indoor: n % 2 == 0 ? -4 : 0, now: 10 + Double(n)) == false) }
    }

    @Test func whatIsChosenByHandHoldsUntilTheNextStep() {
        var g = LevelGuide()
        g.go(at(10))
        g.choose(-4)
        #expect(g.level == -4 && g.isByHand && !g.go(at(70)) && g.level == -4)
        // the one they are on: by itself again
        g.choose(-2)
        #expect(!g.isByHand && g.level == -2)
        #expect(g.go(at(160)) && g.level == -4)
        // from outside is a choice, too
        g.choose(nil)
        #expect(g.level == nil && g.isByHand)
        #expect(g.go(.init(step: 4, way: nil, level: -4)) && g.level == -4 && !g.isByHand, "the next step")
        g.choose(0)
        g.leave()
        #expect(g == LevelGuide())
    }

    @Test func aStepThatIsLookedAtShowsWhereItLeads() {
        var g = LevelGuide()
        g.go(.init(step: 1, way: down))
        #expect(g.level == -4)
        g.go(nil)
        #expect(g.level == nil)
        // chosen with nothing going on: as long as the map is there
        g.choose(-1)
        #expect(!g.go(nil) && g.level == -1)
        g.choose(nil)
        #expect(!g.isByHand && g.level == nil)
    }
}
