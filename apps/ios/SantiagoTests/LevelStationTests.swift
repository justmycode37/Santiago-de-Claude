// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The levels of the real stations: which are offered, what is opened for them, and what goes on them (docs/world-levels.md).
struct LevelStationTests {
    init() throws {
        try RulesDoor.open()
    }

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
            let sight = LevelSight(scene: s, floor: n), own = sight.seen([car], round: s.frame, on: 1)
            #expect(
                sight.has([car], round: s.frame) && own.map(\.cut) == [0] && own.allSatisfy { $0.clear == (1, 1) },
                "track \(ref)"
            )
            let far = Traffic.Coach(rear: SIMD3(5000, 5000, 400), width: 3, front: SIMD3(5010, 5000, 400), height: 4)
            #expect(!sight.has([far], round: s.frame) && sight.out([far], round: s.frame) == 1)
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
                other: 0,
                isIn: { $0.longitude > 8.0015 },
                isOn: { abs($0 - shown) < 0.999 },
                height: { 400 + 5 * $0 }
            )
        }
        let up = made(0), down = made(-2)
        #expect(up.parts == [.init(span: 0 ... 0.5, strength: 1), .init(span: 0.5 ... 1, strength: 0)])
        // (outside, on the land, it is what it was)
        #expect(down.parts.map(\.strength) == [1, 0, 1] && down.parts[0].span == 0 ... 0.25)
        #expect(up.heights[0].isNaN && up.heights[2] == 395 && up.heights[4] == 390)
        // each piece of what is behind and before the traveller, with nothing drawn twice
        #expect(up.pieces(0 ... 0.6).map(\.trim) == [0 ... 0.5] && up.pieces(0.6 ... 1).isEmpty)
        #expect(LevelStretches.whole.pieces(nil).map(\.trim) == [nil] && LevelStretches.whole.pieces(0.2 ... 1)
            .map(\.trim) == [0.2 ... 1])
    }

    /// A ride on another level is faint there, and nowhere cut off; on its own it lies on the level, also where its straight track has no point in all of the station.
    @Test func aRideGoesThroughAStationAsOneLine() {
        let line = [0.0, 1, 5, 6].map { CLLocationCoordinate2D(latitude: 47, longitude: 8 + $0 / 100) },
            middle = CLLocationCoordinate2D(
                latitude: 47,
                longitude: 8.03
            )
        func isIn(_ c: CLLocationCoordinate2D) -> Bool {
            abs(c.longitude - middle.longitude) < 0.002
        }
        let fine = LevelStretches.fine(line, round: middle, isIn: isIn), cum = LiveLine(fine).cum
        #expect(
            fine.count > 290 && fine.count < 320 && fine[0].longitude == 8 && fine.last!.longitude == 8.06,
            "only the piece through it is a finer one"
        )
        #expect(zip(fine, fine.dropFirst()).allSatisfy { $0.longitude < $1.longitude } && LevelStretches.fine(
            line,
            round: Self.far,
            isIn: isIn
        ).count == 4)
        func on(_ shown: Double) -> LevelStretches {
            LevelStretches(
                fine,
                levels: Array(repeating: -4, count: fine.count),
                share: { cum[$0] / cum.last! },
                isIn: isIn,
                isOn: { $0 == shown },
                height: { 400 + 5 * $0 }
            )
        }
        #expect(on(-4).pieces(nil).map(\.strength) == [1] && on(0).pieces(nil).map(\.strength) == [
            1,
            LevelStretches.other,
            1
        ])
        let parts = on(0).pieces(nil).compactMap(\.trim)
        #expect(parts.count == 3 && parts[0].upperBound == parts[1].lowerBound && parts[1].upperBound == parts[2]
            .lowerBound)
        #expect(on(-4).heights.contains(380) && on(-4).heights.first!.isNaN && on(-4).heights.last!.isNaN)
    }
    private static let far = CLLocationCoordinate2D(latitude: 47.2, longitude: 8.03)

    /// Out of the open level into its tunnel a train stays whole, as one body; on another level it comes softly at the edge.
    @Test nonisolated func aTrainLeavesALevelAsAWhole() async throws {
        let s = try await LevelWordsTests.scene("zurich"), n = s.floor(of: -4), field = s.mesh.floors[n].field,
            up = s.height(ofLevel: -4) - 0.9
        let ends = s.plans[n].tracks.flatMap { t -> [(at: SIMD2<Double>, way: SIMD2<Double>)] in
            let m = t.map(s.frame.metres)
            guard m.count > 1 else { return [] }
            return [
                (m[0], simd_normalize(m[0] - m[1])),
                (m[m.count - 1], simd_normalize(m[m.count - 1] - m[m.count - 2]))
            ]
        }
        let end = try #require(ends.first { e in
            field.contains(e.at) && s.rails.rail(at: e.at, sea: up)?.floor == n && stride(
                from: 60.0,
                to: 200,
                by: 5
            ).allSatisfy { !field.contains(e.at + e.way * $0) }
        })
        // eight coaches, from 60 m before the track's end on; in the tunnel its survey is 2 m higher
        func corner(_ k: Int) -> SIMD3<Float> {
            let p = end.at + end.way * (Double(k) * 25 - 60); return SIMD3(
                Float(p.x),
                Float(p.y),
                Float(up + (field.contains(p) ? 0 : 2))
            )
        }
        let train = (0 ..< 8).map { Traffic.Coach(
            rear: corner($0),
            width: 3,
            front: corner($0 + 1),
            height: 4,
            colour: 0xff20_4060
        ) }
        let sight = LevelSight(scene: s, floor: n), seen = sight.seen(train, round: s.frame, on: 1)
        #expect(sight.has(train, round: s.frame) && seen.count == 8 && seen.allSatisfy { $0.cut == 0 })
        // (as clear as the level in there, and as pale as its tunnel further on, without a step from one coach to the next)
        #expect(seen[0].clear == (1, 1) && seen[7].clear == (0, 0))
        #expect(zip(seen, seen.dropFirst()).allSatisfy { abs($0.clear.front - $1.clear.rear) < 0.01 })
        #expect(
            zip(seen, seen.dropFirst()).allSatisfy { abs($0.front.z - $1.rear.z) < 0.7 },
            "\(seen.map { [$0.rear.z, $0.front.z] })"
        )
        // on another level none of its coaches goes: the shaders end it at the rim
        let other = LevelSight(scene: s, floor: s.floor(of: 0))
        #expect(!other.has(train, round: s.frame) && other.seen(train, round: s.frame, on: 0).map(\.cut) == Array(
            repeating: 1,
            count: 8
        ))
    }

    /// Into the open level, metre by metre: whole from the first to the last, in one piece, and no part of it jumps, however far its tunnel's survey is from the station's tracks.
    @Test(arguments: [-5.0, 2, 5]) nonisolated func aTrainComesIntoALevelAsAWhole(_ off: Double) async throws {
        let s = try await LevelWordsTests.scene("zurich"), n = s.floor(of: -4), field = s.mesh.floors[n].field,
            up = s.height(ofLevel: -4) - 0.9, sight = LevelSight(
                scene: s,
                floor: n
            )
        let ends = s.plans[n].tracks.flatMap { t -> [(at: SIMD2<Double>, way: SIMD2<Double>)] in
            let m = t.map(s.frame.metres)
            guard m.count > 1 else { return [] }
            return [
                (m[0], simd_normalize(m[0] - m[1])),
                (m[m.count - 1], simd_normalize(m[m.count - 1] - m[m.count - 2]))
            ]
        }
        let end = try #require(ends.first { e in
            field.contains(e.at) && s.rails.rail(at: e.at, sea: up)?.floor == n && stride(
                from: 60.0,
                to: 200,
                by: 5
            ).allSatisfy { !field.contains(e.at + e.way * $0) }
        })
        // eight coaches; `x`: metres the first is before the track's end
        func train(_ x: Double) -> [Traffic.Coach] {
            func corner(_ k: Int) -> SIMD3<Float> {
                let d = x + Double(k) * 25, p = end.at + end.way * d; return SIMD3(
                    Float(p.x),
                    Float(p.y),
                    Float(up + off * min(1, max(0, d / 20)))
                )
            }
            return (0 ..< 8).map { Traffic.Coach(
                rear: corner($0),
                width: 3,
                front: corner($0 + 1),
                height: 4,
                colour: 0xff20_4060
            ) }
        }
        var last: [Traffic.Coach]?, most: Float = 0, clearFrom: Double?
        for x in stride(from: 150.0, through: -60, by: -1) {
            let isClear = sight.has(train(x), round: s.frame),
                seen = sight.seen(train(x), round: s.frame, on: isClear ? 1 : 0)
            #expect(seen.count == 8, "\(seen.count) parts \(x) m before the track")
            if isClear, clearFrom == nil { clearFrom = x }
            #expect(clearFrom == nil || isClear, "\(x)")
            #expect(zip(seen, seen.dropFirst()).allSatisfy { abs($0.front.z - $1.rear.z) < 0.01 })
            if let last, last.count == seen.count { most = max(
                most,
                zip(last, seen).map { abs($0.rear.z - $1.rear.z) }.max()!
            ) }
            last = seen
        }
        #expect(try #require(clearFrom) > 60 && most < 0.45, "clear from \(clearFrom ?? -1) m on, \(most) m in a metre")
        #expect(abs(last![0].rear.z - Float(up)) < 1)
    }
}
