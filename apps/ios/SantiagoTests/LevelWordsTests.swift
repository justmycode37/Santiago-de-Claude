// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Synchronization
import Testing
@testable import Santiago

/// What there is to read on the levels of the real stations, the edge round them, and Zürich Flughafen, which has a plan but no model (docs/world-levels.md).
struct LevelWordsTests {
    /// (made once each: several tests look at the same station, at the same time)
    nonisolated private static let made = Mutex<[String: Task<LevelScene?, any Error>]>([:])
    /// - Parameter cell: coarser than the app's grid of a metre (`LevelMesh.cell`): on that a big station takes a minute in a debug build
    nonisolated static func scene(_ key: String, cell: Double = 2) async throws -> LevelScene {
        let t = made.withLock { m in
            if let t = m["\(key) \(cell)"] { return t }
            let t = Task.detached { () throws -> LevelScene? in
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

    /// Whoever changes trains looks for a number: each platform has one, and those of islands side by side do not cover each other.
    @Test(arguments: [
        "zurich",
        "bern",
        "basel",
        "winterthur"
    ]) nonisolated func everyPlatformHasItsSignToItself(_ key: String) throws {
        let (m, s) = try LevelTests.model(key), some = StationLevels.offered(StationLevels.placed(m, s).solid)
        let all = LevelSign.all(m, s) { l in some.firstIndex { $0.id == l } }
        for (n, l) in some.enumerated() {
            let edges = all.filter { $0.floor == n && $0.kind == .platform },
                islands = all.filter { $0.floor == n && $0.kind == .island }
            #expect(
                Set(edges.map(\.text))
                    .isSuperset(of: Set(m.stops.filter { $0.mode == "train" && $0.level == l.id && !$0.ref.isEmpty }
                            .map(\.ref)).filter { !$0.contains("/") }),
                "level \(l.id)"
            )
            for a in islands.indices { for b in islands.indices where b > a { #expect(
                LiveGeo.distM(islands[a].place, islands[b].place) > 30,
                "\(islands[a].text) and \(islands[b].text)"
            ) } }
        }
        if key == "zurich" { #expect(Set(all.filter { $0.kind == .island && some[$0.floor].id == -5 }.map(\.text)) == [
            "31/32",
            "33/34"
        ]) }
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
        let track = try #require(s.rails.rail(at: s.frame.metres(two.place), sea: 412))
        #expect(s.levels[track.floor].id == -2 && abs(track.up - 411.9) < 0.6)
    }

    /// Of other plans nobody knows the heights: no levels, rather than wrong ones.
    @Test nonisolated func aPlanWithoutHeightsHasNoLevels() {
        #expect(StationLevels.key(uic: "8503001") != "rail-8503001" && StationLevels.key(uic: nil) == nil)
    }

    // MARK: The edge

    /// One closed line round each place, and an edge that lies over the land all along it, without steps: two stations as the app has them, the biggest on the coarser grid.
    @Test(arguments: [
        ("stadelhofen", LevelMesh.cell),
        ("lausanne", LevelMesh.cell),
        ("zurich", 2),
        ("bern", 2)
    ]) nonisolated func theEdgeIsOneSmoothLine(_ key: String, _ cell: Double) async throws {
        let s = try await Self.scene(key, cell: cell)
        // (land as rough as the survey has it: a wall of a metre here and there)
        func land(_ c: CLLocationCoordinate2D) -> Double {
            let p = s.frame.metres(c); return s
                .sea + 0.4 * sin(p.x / 3) * cos(p.y / 4) + (Int(p.x / 11) % 5 == 0 ? 0.8 : 0)
        }
        for f in s.mesh.floors where f.id < 0 {
            let rings = f.field.rings()
            #expect(!rings.isEmpty)
            for r in rings { for k in r.points.indices { #expect(
                simd_distance(r.points[k], r.points[(k + 1) % r.points.count]) < 3 * cell,
                "level \(f.id): it is open"
            ) } }
            let rim = LevelRim(f, frame: s.frame, sea: s.sea, land: land),
                top = rim.vertices.filter { $0.tone == LevelTone.lip.rawValue && $0.u == 1570 }
            #expect(top.count == 2 * rings.reduce(0) { $0 + $1.points.count })
            var last: Double?
            for (n, v) in top.enumerated() where n % 2 == 0 {
                let at = SIMD2(Double(v.x), Double(v.y)) * LevelMesh.step, z = Double(v.z) * LevelMesh.step
                #expect(s.sea + z > land(s.frame.place(at)), "the land pokes through")
                if let l = last,
                   simd_distance(at, SIMD2(Double(top[n - 2].x), Double(top[n - 2].y)) * LevelMesh.step) < 3
                { #expect(
                    abs(z - l) < 0.35,
                    "a step"
                ) }
                last = z
            }
        }
    }

    /// Two places a few metres apart are one, and the corner between two that meet is round.
    @Test nonisolated func placesSideBySideAreOne() {
        let like = LevelField(low: SIMD2(-40, -40), high: SIMD2(80, 60), cell: 1)
        func box(_ x: Double, _ y: Double) -> [SIMD2<Double>] {
            [
                SIMD2(x, y),
                SIMD2(x + 20, y),
                SIMD2(x + 20, y + 20),
                SIMD2(x, y + 20)
            ]
        }
        func rings(_ gap: Double) -> Int {
            LevelField.outline(
                [box(0, 0), box(20 + gap, 0)],
                close: 1,
                margin: 3,
                like: like
            ).rings().count
        }
        #expect(rings(10) == 1 && rings(24) == 2)
    }
}
