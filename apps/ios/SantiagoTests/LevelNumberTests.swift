// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// A level has one number, whether the journey planner says it or a station's model (docs/world-levels.md).
struct LevelNumberTests {
    init() throws {
        try RulesDoor.open()
    }

    private struct Planner: Decodable { var stations: [String: [String: [String: [String]]]] }
    private typealias Quay = Kante_V1_Quay
    private static let bridge = Kante_V1_Coord(EngineLevels.bridge)

    /// Each railway platform the planner knows the level of, at every station with a model (its answers of 27 December 2026).
    @Test func thePlannerAndTheModelsSayTheSameOfEveryPlatform() throws {
        let all: Planner = try RepoFiles.json("apps/ios/SantiagoTests/Fixtures/planner-levels.json")
        var n = 0
        for (key, stops) in all.stations {
            let m = try LevelTests.model(key).0
            for (uic, levels) in stops {
                for (level, refs) in levels {
                    var q = Quay()
                    (q.level, q.pos) = (
                        try #require(Float(level)),
                        key == "hardbruecke" ? Self.bridge : Kante_V1_Coord(m.toCoordinate(.zero))
                    )
                    EngineLevels.put(&q)
                    for r in refs {
                        let own = m.stops.filter { $0.uic == uic && $0.ref == r }
                        guard !own.isEmpty else { continue }
                        n += 1
                        #expect(
                            own.contains { m.levels.number($0.level) == Double(q.level) },
                            "\(key), platform \(r): the planner says \(q.level), the model \(own.map { m.levels.number($0.level) })"
                        )
                    }
                }
            }
        }
        #expect(n > 200)
    }

    @Test func atZurichTheNumbersAreThoseOfSBBsPlan() throws {
        let (m, s) = try LevelTests.model("zurich")
        func level(_ ref: String) throws -> String {
            m.levels
                .tag(try #require(m.stops.first { $0.mode == "train" && $0.ref == ref }).level)
        }
        #expect(try ["31", "34", "41", "44", "21", "3", "18"].map(level) == ["−4", "−4", "−3", "−3", "−2", "0", "0"])
        #expect(s.levels.map(\.number) == m.levels.map(\.number), "the drawing and the way have the same")
        #expect(m.levels.number(-4.5) == -3.5 && m.levels.number(-0.6) == -0.6, "on the stairs between two")
        #expect(StationSay.level(-5, in: m.levels).hasPrefix("Level −4"))
    }

    /// From the number back to the floor: also where two have the same, by where one walks.
    @Test(arguments: [
        "zurich",
        "burgdorf",
        "langenthal",
        "lugano",
        "interlaken-west"
    ]) func theWayBack(_ key: String) throws {
        let m = try LevelTests.model(key).0, back = NumberedFloors(m) { $0 }
        #expect(!back.isPlain)
        #expect(m.levels.map(\.number) == m.levels.map(\.number).sorted(), "none over one that lies higher")
        for l in m.levels {
            let nodes = m.graph.nodes.filter { $0.level == l.id }
            let right = nodes.filter { back.floor(m.levels.number($0.level), at: $0.xy) == l.id }
            #expect(right.count == nodes.count, "\(key) \(l.id): \(right.count) of \(nodes.count)")
        }
    }

    /// The change of the picture that showed it: the row said −3, the steps below it −5 and −4.
    @Test func aWalkThroughZurichHasThePlannersNumbers() throws {
        let m = try LevelTests.model("zurich").0, prefs = StationRouter.Prefs()
        let w = try #require(StationWalks.walk(
            in: m,
            from: .platform(uic: "8503000", ref: "34"),
            to: .platform(uic: "8503000", ref: "41"),
            prefs: prefs
        ))
        #expect(w.levels.first == -4 && w.levels.last == -3)
        #expect(w.floors.first?.from == -4 && w.floors.last?.to == -3)
        #expect(w.directions.allSatisfy { !$0.text.contains("−5") })
    }

    @Test func hardbrueckesPlatformsLieOnTheStreet() {
        #expect([
            "Take the lift up to level 2", "Take the stairs up to level 1 (24 steps)", "Start on level 1, heading west",
            "Arrive at platform 2 (level 1)", "Walk 60 m across the footbridge on level 2",
            "Walk 20 m on level 1", "Take the stairs down to level −1 (29 steps)", "Take the ramp up to level 1.5",
        ].map(EngineLevels.said) == [
            "Take the lift up to level 1", "Take the stairs up to ground level (24 steps)", "Head west",
            "Arrive at platform 2",
            "Walk 60 m across the footbridge on level 1",
            "Walk 20 m", "Take the stairs down to level −1 (29 steps)", "Take the ramp up to level 1.5",
        ])
        var w = Kante_V1_Walk()
        w.from.pos = Self.bridge
        w.levels = [1, 1, 2].map { l in .with { $0.level = l } }
        w.steps = [.with { ($0.text, $0.level, $0.toLevel) = ("Take the lift up to level 2", 1, 2) }]
        EngineLevels.put(&w)
        #expect(w.levels.map(\.level) == [0, 0, 1] && w.steps[0].level == 0 && w.steps[0].toLevel == 1)
        // (nowhere else)
        var far = Kante_V1_Quay()
        (far.level, far.pos) = (1, Kante_V1_Coord(LiveGeo.offset(EngineLevels.bridge, east: 900, north: 0)))
        EngineLevels.put(&far)
        #expect(far.level == 1)
    }
}
