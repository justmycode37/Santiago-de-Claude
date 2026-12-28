// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The levels of the real stations: which are offered, what is opened for them, and what goes on them (docs/world-levels.md).
struct LevelStationTests {

    @Test(arguments: [
        ("zurich", [-5.0, -4, -3, -2, -1, 0]),
        ("basel", [-1, 0, 1]),
        ("stadelhofen", [-1, 0, 1]),
        ("luzern", [-1, 0, 1]),
        ("lausanne", [-2, -1, 0])
    ])
    func aStationOffersTheLevelsItHasAFloorOf(_ key: String, _ levels: [Double]) throws {
        #expect(StationLevels.offered(try LevelTests.model(key).1).map(\.id) == levels)
    }

    @Test func aStationWithOneFloorOffersNone() throws {
        var s = Station3D.Solid(
            key: "t",
            name: "T",
            levels: try LevelTests.model("zurich").1.levels.filter { $0.id == 0 || $0.id == -1 }
        )
        s.slabs = [.init(level: 0, z: 0, rings: [[SIMD2(0, 0), SIMD2(40, 0), SIMD2(40, 40), SIMD2(0, 40)]])]
        #expect(StationLevels.offered(s).isEmpty)
    }

    /// Whatever belongs to a level is in what is opened for it: nothing of it is behind the land, and beside it there is ground to cut.
    @Test(arguments: ["zurich", "bern", "basel", "geneve", "lausanne", "luzern", "winterthur", "stadelhofen"])
    nonisolated func aLevelIsOpenedWhole(_ key: String) async throws {
        // (the small one on the grid the app has)
        let s = try await LevelWordsTests.scene(key, cell: key == "stadelhofen" ? LevelMesh.cell : 2)
        #expect(s.mesh.bytes < LevelPart.limit, "\(s.mesh.bytes / 1024) KB")
        for f in s.mesh.floors {
            var out = 0
            for i in s.mesh.indices[f.solid] {
                let v = s.mesh.vertices[Int(i)]
                // (a pane's breadth beside it is as good as in it)
                if f.field.at(SIMD2(Double(v.x), Double(v.y)) * LevelMesh.step) < -1 { out += 1 }
            }
            #expect(Double(out) < 0.01 * Double(f.solid.count), "level \(f.id): \(out) of \(f.solid.count) corners")
            #expect(!f.solid.isEmpty)
        }
    }

    /// Two stations lie one below the other at Zürich HB: 41 to 44 and 31 to 34 are less than two metres apart in height.
    @Test nonisolated func aTrainIsOnTheLevelOfItsTrack() async throws {
        let s = try await LevelWordsTests.scene("zurich"), model = try LevelTests.model("zurich").0
        #expect(s.platform("41") == -4 && s.platform("41/42") == -4 && s.platform("33") == -5 && s
            .platform("21") == -3 && s.platform("7") == 0 && s.platform("99") == nil)
        for ref in ["33", "42", "21", "7"] {
            let stop = try #require(model.stops.first { $0.ref == ref && $0.mode == "train" }),
                n = s.floor(of: stop.level), at = s.frame.metres(model.toCoordinate(stop.xy))
            // (the train stands on its track, not on the platform's middle)
            let track = try #require(s.plans[n].tracks.flatMap { $0 }
                .min { simd_distance(s.frame.metres($0), at) < simd_distance(
                    s.frame.metres($1),
                    at
                ) }), up = s.height(ofLevel: stop.level)
            // (the survey of a tunnel is a metre or two off)
            for off in [-1.5, 0, 1.5] { #expect(
                s.rails.rail(at: s.frame.metres(track), sea: up - 0.9 + off)?.floor == n,
                "track \(ref), \(off) m"
            ) }
            let isSeen = LevelSight(scene: s, floor: n).sees(track, sea: up - 0.9), isSeenOver = LevelSight(
                scene: s,
                floor: n
            ).sees(track, sea: up + 12)
            #expect(isSeen && !isSeenOver, "track \(ref)")
            // (and as clear as the level, which all round it is not)
            let t = SIMD2<Float>(s.frame.metres(track)), car = Traffic.Coach(
                rear: SIMD3(t, Float(up - 0.9)),
                width: 3,
                front: SIMD3(t.x + 1, t.y, Float(up - 0.9)),
                height: 4
            )
            #expect(
                LevelSight(scene: s, floor: n).seen([car], round: s.frame)
                    .map { $0.flags & Traffic.Coach.clear } == [Traffic.Coach.clear],
                "track \(ref)"
            )
            #expect(LevelSight(scene: s, floor: n).seen(
                [Traffic.Coach(rear: SIMD3(5000, 5000, 400), width: 3, front: SIMD3(5010, 5000, 400), height: 4)],
                round: s.frame
            ).map(\.flags) == [0])
            // on the flat map, where nobody knows how high it is: there on its own level, on no other one that is open there
            for other in s.levels.indices {
                let on = LevelSight(scene: s, floor: other)
                #expect(
                    on
                        .sees(track, isUnder: stop.level < 0) ==
                        (other == n || !s.mesh.floors[other].field.contains(s.frame.metres(track))),
                    "track \(ref) on \(s.levels[other].id)"
                )
            }
        }
    }

    /// A tram has a "1" as well, and does not stop where the trains do.
    @Test nonisolated func aTramStopsWhereItsStopIs() async throws {
        for (key, mode, trains) in [
            ("hardbruecke", LineMode.tram, 1.0),
            ("geneve", .tram, 0),
            ("vevey", .bus, 0),
            ("stettbach", .tram, 0)
        ] {
            let s = try await LevelWordsTests.scene(key), m = StationLevels.placed(
                try LevelTests.model(key).0,
                try LevelTests.model(key).1
            ).model
            let stop = try #require(m.stops.first { $0.mode == mode.rawValue }, "\(key)"), at = m.toCoordinate(stop.xy)
            for label in ["1", "", stop.ref] { #expect(
                s.level(of: mode, platform: label, at: at) == trains,
                "\(key), \(label)"
            ) }
            let train = try #require(m.stops.first { $0.mode == "train" && !$0.ref.isEmpty })
            #expect(
                s.level(of: .train, platform: train.ref, at: m.toCoordinate(train.xy)) == train.level && train
                    .level != trains,
                "\(key)"
            )
        }
        // a train nobody knows the platform of: as its walk ends, or where all of them stop
        let hb = try await LevelWordsTests.scene("zurich"), at = CLLocationCoordinate2D(
            latitude: 47.378823,
            longitude: 8.53876
        )
        #expect(hb.level(of: .train, platform: "", at: at) == nil && hb.level(
            of: .train,
            platform: "",
            at: at,
            walk: -4
        ) == -4)
        #expect(hb
            .level(of: .bus, platform: "41", at: CLLocationCoordinate2D(latitude: 47.3790, longitude: 8.5300)) == 0)
    }

    // MARK: The journey's line

    private let line = (0 ..< 5).map { CLLocationCoordinate2D(latitude: 47, longitude: 8 + Double($0) * 0.001) }

    @Test func aWalkIsStrongOnTheLevelThatIsShown() {
        let levels: [Double] = [0, 0, -1, -1, -2]
        func made(_ shown: Double) -> LevelStretches {
            LevelStretches(
                line,
                levels: levels,
                share: { Double($0) / 4 },
                isIn: { $0.longitude > 8.0015 },
                isOn: { abs($0 - shown) < 0.999 },
                height: { 400 + 5 * $0 }
            )
        }
        let up = made(0), down = made(-2)
        #expect(up.parts == [
            .init(span: 0 ... 0.5, strength: 1),
            .init(span: 0.5 ... 1, strength: LevelStretches.other)
        ])
        // (outside, on the land, it is what it was)
        #expect(down.parts.map(\.strength) == [1, LevelStretches.other, 1] && down.parts[0].span == 0 ... 0.25)
        #expect(up.heights[0].isNaN && up.heights[2] == 395 && up.heights[4] == 390)
        // each piece of what is behind and before the traveller, with nothing drawn twice
        #expect(up.pieces(0 ... 0.6).map(\.trim) == [0 ... 0.5, 0.5 ... 0.6] && up.pieces(0.6 ... 1)
            .map(\.trim) == [0.6 ... 1])
        #expect(LevelStretches.whole.pieces(nil).map(\.trim) == [nil] && LevelStretches.whole.pieces(0.2 ... 1)
            .map(\.trim) == [0.2 ... 1])
    }

    @Test func aRideOnAnotherLevelIsNotDrawn() {
        let on = LevelStretches(
            line,
            levels: Array(repeating: -4, count: 5),
            share: { Double($0) / 4 },
            other: 0,
            isIn: { $0.longitude > 8.0015 },
            isOn: { $0 == 0 },
            height: { $0 }
        )
        #expect(on.pieces(nil).map(\.trim) == [0 ... 0.25])
    }
}
