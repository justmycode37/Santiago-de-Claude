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

    /// Each railway platform the planner knows the level of, at every station with a model (its answers of 27 December 2026).
    @Test func thePlannerAndTheModelsSayTheSameOfEveryPlatform() throws {
        let all: Planner = try RepoFiles.json("apps/ios/SantiagoTests/Fixtures/planner-levels.json")
        var n = 0
        for (key, stops) in all.stations {
            let m = try LevelWordsTests.model(key).0
            for (uic, levels) in stops {
                for (level, refs) in levels {
                    let said = try #require(Double(level))
                    // (the engine tells Hardbrücke's a level lower than they are mapped: `mapped_level` in crates/ways/src/numbers.rs)
                    let number = key == "hardbruecke" && [1, 2].contains(said) ? said - 1 : said
                    for r in refs {
                        let own = m.stops.filter { $0.uic == uic && $0.ref == r }
                        guard !own.isEmpty else { continue }
                        n += 1
                        #expect(
                            own.contains { m.levels.number($0.level) == number },
                            "\(key), platform \(r): the planner says \(number), the model \(own.map { m.levels.number($0.level) })"
                        )
                    }
                }
            }
        }
        #expect(n > 200)
    }

    @Test func atZurichTheNumbersAreThoseOfSBBsPlan() throws {
        let (m, s) = try LevelWordsTests.model("zurich")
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
        let m = try LevelWordsTests.model(key).0
        #expect(m.levels.contains { $0.number != $0.id })
        #expect(m.levels.map(\.number) == m.levels.map(\.number).sorted(), "none over one that lies higher")
        for l in m.levels {
            let nodes = m.graph.nodes.filter { $0.level == l.id }
            let back = m.level(numbered: nodes.map { .init(xy: $0.xy, number: l.number) })
            let right = back.count { $0 == l.id }
            #expect(right == nodes.count, "\(key) \(l.id): \(right) of \(nodes.count)")
        }
    }

    /// The change of the picture that showed it: the row said −3, the steps below it −5 and −4.
    @Test func aWalkThroughZurichHasThePlannersNumbers() throws {
        let m = try LevelWordsTests.model("zurich").0, prefs = StationRouter.Prefs()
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
}
