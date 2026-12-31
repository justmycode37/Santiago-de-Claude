// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// Which level of a station the map shows (docs/world-levels.md). The shared rules decide, and their own tests look at each case (engine/rust/crates/rules/src/architecture/levels/tests.rs): here is that all of it
/// reaches them and comes back.
struct LevelGuideTests {
    init() throws {
        try RulesDoor.open()
    }

    private static let floors = [-4.0, -2, 0]
    /// From platform 11 down to the passage, along it, and down to platform 41.
    private let down = LevelGuide.Walk(
        way: .init(
            start: 0,
            changes: [.init(from: 60, to: 80, start: 0, end: -2), .init(from: 150, to: 170, start: -2, end: -4)]
        ),
        span: [40, 200],
        end: -4
    )
    private func at(_ m: Double) -> LevelGuide.Play {
        .init(step: "3", walk: down, metres: m)
    }

    @Test func itGoesDownOnTheStairsAndNotBackAndForth() {
        var g = LevelGuide(), shown: [Double?] = []
        #expect(!g.go(at(10), floors: Self.floors) && g.level == nil && g.here == nil, "not there yet")
        for m in stride(from: 40.0, through: 200, by: 2) {
            if g.go(at(m), floors: Self.floors) { shown.append(g.level) }
        }
        #expect(shown == [0, -2, -4] && g.here == -4)
        #expect(!g.go(at(148), floors: Self.floors) && g.go(at(140), floors: Self.floors) && g.level == -2)
        #expect(down.way.level(at: 69) == 0 && down.way.level(at: 71) == -2)
    }

    @Test func theSensorsKnowBetterOnceTheyAreSure() {
        var g = LevelGuide()
        func go(_ indoor: Double?, _ now: Double, isMatched: Bool = false) -> Bool {
            g.go(at(100), floors: Self.floors, indoor: indoor, isMatched: isMatched, now: now)
        }
        #expect(go(nil, 0) && !go(-4, 1) && !go(-4, 2.5) && go(-4, 3) && g.level == -4)
        #expect(!go(nil, 20) && go(nil, 25) && g.level == -2)
        #expect(go(0, 26, isMatched: true) && g.level == 0, "their place on the station's own ways, at once")
    }

    @Test func whatIsChosenByHandHoldsUntilTheNextStep() {
        var g = LevelGuide()
        g.go(at(50), floors: Self.floors)
        g.choose(-4)
        #expect(g.isByHand && !g.go(at(70), floors: Self.floors) && g.level == -4 && g.here == -2)
        g.choose(-2)
        #expect(!g.isByHand && g.level == -2)
        g.choose(nil)
        #expect(g.level == nil && g.isByHand)
        #expect(g.go(.init(step: "4", level: -4), floors: Self.floors) && g.level == -4 && !g.isByHand)
    }

    @Test func aStepThatIsLookedAtShowsWhereItLeads() {
        var g = LevelGuide()
        g.go(.init(step: "1", followed: false, walk: down), floors: Self.floors)
        #expect(g.level == -4 && g.here == nil)
        g.go(nil, floors: Self.floors)
        #expect(g.level == nil)
    }

    @Test func aStationComesWhenTheMapIsOverIt() {
        #expect(LevelGuide.Near(zoom: 15.6).answer.asks && !LevelGuide.Near(zoom: 15.4).answer.asks)
        #expect(LevelGuide.Near(zoom: 16.5, other: 10).answer.comes)
        #expect(LevelGuide.Near(zoom: 15.8, standing: 100).answer.stays)
        #expect(!LevelGuide.Near(zoom: 15.6, standing: 0).answer.stays)
    }
}
