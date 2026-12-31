// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Synchronization
import Testing
@testable import Santiago

/// What there is to read on the levels of the real stations, and Zürich Flughafen, which has a plan but no model (docs/world-levels.md).
struct LevelWordsTests {
    init() throws {
        try RulesDoor.open()
    }

    /// (made once each: several tests look at the same station, at the same time)
    nonisolated private static let made = Mutex<[String: Task<LevelScene?, any Error>]>([:])
    /// - Parameter cell: coarser than the app's grid of a metre (`LevelMesh.cell`): on that a big station takes a minute in a debug build
    nonisolated static func scene(_ key: String, cell: Double = 2) async throws -> LevelScene {
        let t = made.withLock { m in
            if let t = m["\(key) \(cell)"] { return t }
            let t = Task.detached { () throws -> LevelScene? in
                try RulesDoor.open()
                let (m, s) = if let uic = StationLayout.uic(ofKey: key) { try StationLayout.decode(
                    RepoFiles.data("data/stations3d/\(StationLayout.pack(ofUic: uic))"),
                    uic: uic
                ) } else { try LevelTests.model(key) }
                return LevelScene(m, s, stations: LevelTests.stations, cell: cell, land: { _ in 400 })
            }
            m["\(key) \(cell)"] = t
            return t
        }
        return try #require(try await t.value)
    }

    nonisolated private static func words(_ s: LevelScene, _ level: Double, _ kind: LevelSign.Kind) -> Set<String> {
        Set(s.signs.filter { s.levels[$0.floor].id == level && $0.kind == kind }.map(\.text))
    }

    @Test nonisolated func zurichsPassagesAndWaysUpHaveTheirNames() async throws {
        let s = try await Self.scene("zurich")
        #expect(Self.words(s, -4, .platform) == ["41", "42", "43", "44"] && Self.words(s, -5, .platform) == [
            "31",
            "32",
            "33",
            "34"
        ])
        // (platforms with one floor between them have one sign from afar)
        #expect(Self.words(s, -4, .island) == ["41/42", "43/44"] && Self.words(s, 0, .island).contains("10/11") && !Self
            .words(
                s,
                0,
                .island
            ).contains("11/12"))
        #expect(s.signs.allSatisfy { ($0.stop != nil) == [.platform, .island].contains($0.kind) } && s.stops
            .contains("8503000"))
        #expect(Self.words(s, -2, .passage).isSuperset(of: [
            "Passage Gessnerallee",
            "Passage Löwenstrasse",
            "Halle Landesmuseum"
        ]))
        #expect(Self.words(s, -1, .passage).contains("Passage Sihlquai"))
        #expect(!Self.words(s, -1, .up).isEmpty, "nobody finds the way out")
        #expect(Self.words(s, 0, .exit).contains("Bahnhofplatz"))
        // (the model has the sectors of the hall's platforms only; an island has each once)
        #expect(
            Self.words(s, 0, .sector) == ["A", "B", "C", "D"] && (24 ..< 40)
                .contains(s.signs.count { $0.kind == .sector }),
            "\(s.signs.count { $0.kind == .sector })"
        )
    }

    @Test(arguments: [
        "bern",
        "basel",
        "luzern",
        "winterthur"
    ]) nonisolated func wordsAreFewAndMeanSomething(_ key: String) async throws {
        let s = try await Self.scene(key)
        for sign in s.signs { #expect(
            !sign.text.contains("(") && sign.text.lowercased() != "vacant" || ![.exit, .up, .passage, .shop]
                .contains(sign.kind),
            "\(sign.text)"
        ) }
        for f in s.levels.indices { #expect(
            s.signs.count { $0.floor == f && [.exit, .up, .passage].contains($0.kind) } < 16,
            "level \(s.levels[f].id)"
        ) }
        // the same words are not said twice in one place
        for a in s.signs
            .indices
        {
            for b in s.signs.indices
                where b > a && s.signs[a].floor == s.signs[b].floor && s.signs[a].text == s.signs[b].text && [
                    .exit,
                    .up,
                    .passage
                ].contains(s.signs[a].kind) && [.exit, .up, .passage].contains(s.signs[b].kind)
            {
                #expect(LiveGeo.distM(s.signs[a].place, s.signs[b].place) > 60, "\(s.signs[a].text)")
            }
        }
    }

    // MARK: Zürich Flughafen

    @Test nonisolated func theAirportHasItsPlatformsAndItsStreet() async throws {
        #expect(await StationLevels.key(uic: "8503016") == "rail-8503016")
        let s = try await Self.scene("rail-8503016")
        #expect(s.levels.map(\.id) == [-2, 0] && s.sea == 430.5)
        #expect(abs(s.height(ofLevel: -2) - 413) < 0.01 && s.height(ofLevel: 0) == 430.5)
        #expect(s.platform("1") == -2 && s.platform("4") == -2 && s.trains == -2)
        #expect(Self.words(s, -2, .platform) == ["1", "2", "3", "4"])
        // (its plan has no ways: an island is one floor)
        #expect(Self.words(s, -2, .island) == ["1/2", "3/4"])
        // its trains stand under its platforms
        let two = try #require(s.signs.first { $0.text == "2" })
        let train = try #require(s.look(
            LevelStationTests.car(s.frame.metres(two.place), sea: 412),
            floor: s.floor(of: -2)
        ))
        #expect(train.on == 1 && abs(train.parts[0].rear - 411.9) < 0.6)
    }

    /// Of other plans nobody knows the heights: no levels, rather than wrong ones.
    @Test nonisolated func aPlanWithoutHeightsHasNoLevels() {
        #expect(StationLevels.key(uic: "8503001") != "rail-8503001" && StationLevels.key(uic: nil) == nil)
    }
}

nonisolated extension LevelScene {
    /// Which of its levels a level of the model belongs to: the nearest.
    func floor(of level: Double) -> Int {
        levels.indices.min { (abs(levels[$0].id - level), $0) < (abs(levels[$1].id - level), $1) } ?? 0
    }
    /// What is seen of a vehicle on one of its levels, from high above.
    func look(_ train: [Traffic.Coach], floor: Int) -> LevelSight.Seen? {
        LevelSight(scene: self, floor: floor, eye: (frame.place(.zero), sea + 5000)).look(at: train, round: frame)
    }
    func look(_ car: Traffic.Coach, floor: Int) -> LevelSight.Seen? {
        look([car], floor: floor)
    }
}
