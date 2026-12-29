// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The land beside the picture (`LandAround`), and stops on land that is fine only where it is seen (`WorldStationPlan.laid`).
@MainActor struct LandAroundTests {
    private static let size = CGSize(width: 402, height: 874)
    private static let towns: [(name: String, at: CLLocationCoordinate2D)] = [
        ("Luzern", CLLocationCoordinate2D(latitude: 47.051514, longitude: 8.310127)), (
            "Zürich",
            CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403)
        ),
        ("Bern", CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4474)), (
            "Lausanne",
            CLLocationCoordinate2D(latitude: 46.5167, longitude: 6.6291)
        ),
    ]
    private static func frame(
        _ at: CLLocationCoordinate2D,
        _ zoom: Double,
        _ pitch: Double,
        _ bearing: Double,
        shift: Double = 434
    ) -> WorldFrame {
        WorldFrame(
            MapCamera(middle: at, zoom: zoom, pitch: pitch, bearing: bearing, size: size),
            anchor: LocalFrame(at),
            shift: shift,
            rise: 1,
            time: 100
        )
    }
    /// Land as the store has it, each tile as high as its level says.
    private struct Land {
        var slots: [TileKey: LandSlot] = [:], made = 0
        let height: (Int) -> Double
        init(_ height: @escaping (Int) -> Double) throws {
            self.height = height
            for level in 6 ... 9 { let b = LandGrid.bounds(level); for y in b.y { for x in b.x { try add(TileKey(
                level,
                x,
                y
            )) } } }
        }
        mutating func add(_ k: TileKey) throws {
            if slots[k] == nil
            { slots[k] = LandSlot(
                try LandTests.sheet(k, 1) { _, _ in height(Int(k.level)) },
                steps: .init(),
                place: made,
                born: 0
            ); made += 1 }
        }
        /// Until nothing is wished for any more, as on a map that stands still.
        mutating func settle(_ f: WorldFrame, error: Double = 0.25, beside: Bool = true,
                             empty: Set<TileKey> = []) throws -> (tree: LandTree, around: LandAround, rounds: Int)
        {
            var tree = LandTree(), around = LandAround()
            for i in 0 ..< 30 {
                tree.choose(f, error: error, slots: slots, empty: empty)
                around.choose(f, slots: slots, empty: empty)
                let next = tree.wishes + (beside ? around.wishes : [])
                if next.isEmpty { return (tree, around, i) }
                for w in next { try add(w.key) }
            }
            return (tree, around, 30)
        }
        func level(at p: CLLocationCoordinate2D) -> Int {
            var k = LandGrid.key(LandTree.last, p)
            while k.level > LandTree.first, slots[k] == nil { k = LandGrid.parent(k) }
            return Int(k.level)
        }
    }

    /// Whichever way one looks, near the ground the land goes on beside the picture and lies under the eye, and a map that stands still has all of that after a few rounds: with a handful of tiles, asked for after all that is seen.
    @Test func theLandGoesOnBesideThePicture() throws {
        let app = try Land { $0 > 9 ? 434 : 500 }
        var views = 0, most = 0, all = 0, bare = 0
        for t in Self.towns { for zoom in [17.0, 18, 19, 20] { for pitch in [0.0, 30, 45, 60] { for bearing in [
            0.0,
            75,
            200
        ] {
            let f = Self.frame(t.at, zoom, pitch, bearing), view = "\(t.name), zoom \(zoom), tilted by \(pitch), towards \(bearing)"
            var land = app, alone = app
            let one = try land.settle(f)
            _ = try alone.settle(f, beside: false)
            #expect(one.rounds < 12 && one.tree.wishes.isEmpty && one.around.wishes.isEmpty, "\(view)")
            var around = LandAround()
            around.choose(f, slots: app.slots, empty: [])
            #expect(
                around.wishes
                    .allSatisfy {
                        $0.rank < TileQueue
                            .offscreenRank && ($0.rank >= TileQueue.lateRank || $0.rank == LandAround.urgent)
                    },
                "\(view)"
            )
            most = max(most, land.slots.count - alone.slots.count)
            all += land.slots.count - alone.slots.count
            // Places on the ground in the picture and beside it.
            for x in stride(from: 0.0, through: 1, by: 0.25) { for y in stride(from: 0.0, through: 1, by: 0.25) {
                guard let hit = f.meet(
                    CGPoint(x: x * Self.size.width, y: y * Self.size.height),
                    reach: 380,
                    land: { _ in 434 }
                ) else { continue }
                let m = f.anchor.metres(hit.place)
                guard simd_distance(f.metres(hit.place, height: 434), f.eye) < 320 else { continue }
                for (metres, least) in [(0.0, 15), (45, 15), (180, 13)] { for way in [
                    SIMD2(1.0, 0),
                    SIMD2(-1, 0),
                    SIMD2(0, 1),
                    SIMD2(0, -1)
                ] {
                    let p = f.anchor.place(m + way * metres)
                    #expect(
                        land.level(at: p) >= least,
                        "\(view): level \(land.level(at: p)) at \(x), \(y) and \(metres) m beside it, \(way)"
                    )
                    if alone.level(at: p) < 10 { bare += 1 }
                } }
            } }
            // Under the eye, as far as the map may tilt.
            for tilt in stride(from: 15.0, through: 60, by: 5) {
                let e = Self.frame(t.at, zoom, tilt, bearing).eye, p = f.anchor.place(SIMD2(e.x, e.y)),
                    level = land.level(at: p), h = level > 9 ? 434.0 : 500
                #expect(
                    level >= 13 || h + LandGrid.nominal(level) + WorldAnchor.clearance - 434 < e.z,
                    "\(view): level \(level) under the eye at \(tilt)"
                )
            }
            views += 1
        } } } }
        #expect(views == 192 && bare > 100, "without it the land beside the picture is coarse at \(bare) places")
        #expect(most <= 12 && all < views * 6, "at most \(most) tiles more in one view, \(all) in \(views)")
        print(
            "BESIDE at most \(most) tiles more in one view, \(all) in \(views); without them the land is the app's at \(bare) places"
        )
    }

    /// A store that is full gives back what is of no use. What was asked for beside the picture is of use as long as the camera stands still, also when by its own heights it lies outside: or it would be asked for again, and so on without end.
    @Test func whatWasAskedForBesideThePictureStays() throws {
        let app = try Land { $0 > 9 ? 434 : 500 }
        var given = 0, most = 0, endless: [String] = []
        for t in Self.towns { for zoom in [17.0, 18, 19, 20] { for pitch in [30.0, 45, 60] { for bearing in [
            0.0,
            75,
            200
        ] {
            let f = Self.frame(t.at, zoom, pitch, bearing)
            var land = app, tree = LandTree(), around = LandAround(), beside: Set<TileKey> = [], isStill = false
            for _ in 0 ..< 40 {
                tree.choose(f, error: 0.25, slots: land.slots, empty: [])
                around.choose(f, slots: land.slots, empty: [])
                let used = Set(tree.visited), idle = beside.filter { k in
                    guard let s = land.slots[k], !used.contains(s.place), !around.held.contains(k) else { return false }
                    return !land.slots.keys.contains { $0.level > k.level && LandGrid.parent(
                        $0,
                        up: Int($0.level - k.level)
                    ) == k }
                }
                if idle.isEmpty, tree.wishes.isEmpty, around.wishes.isEmpty { isStill = true; break }
                for k in idle { land.slots[k] = nil }
                given += idle.count
                beside.formUnion(around.wishes.map(\.key))
                for w in tree.wishes + around.wishes { try land.add(w.key) }
            }
            if !isStill { endless.append("\(t.name), zoom \(zoom), tilted by \(pitch), towards \(bearing)") }
            most = max(most, around.held.count)
        } } } }
        #expect(endless.isEmpty, "tiles go and come without end in \(endless.count) of 144 views: \(endless.prefix(4))")
        #expect(most <= 30, "\(most) are kept")
        print("BESIDE kept at most \(most), given back \(given)")
    }

    /// From higher up, where nothing on the ground beside the picture stands out, no tile is asked for: 3D over a town comes no later.
    @Test func fromHigherUpNothingIsAskedForBesideThePicture() throws {
        let land = try Land { _ in 408 }
        for zoom in [11.0, 13, 15, 15.5] { for bearing in [0.0, 90, 225] { for pitch in [0.0, 45, 55] {
            var around = LandAround()
            around.choose(Self.frame(Self.towns[1].at, zoom, pitch, bearing, shift: 408), slots: land.slots, empty: [])
            #expect(
                around.wishes.isEmpty,
                "zoom \(zoom), tilted by \(pitch), towards \(bearing): \(around.wishes.count)"
            )
        } } }
    }

    /// Coarse land that lifts the eye now is asked for at once; where a tile does not exist, the one above it.
    @Test func whatLiftsTheEyeComesFirst() throws {
        let at = Self.towns[3].at, f = Self.frame(at, 20, 60, 90, shift: 447), foot = f.anchor.place(SIMD2(
            f.eye.x,
            f.eye.y
        ))
        var land = try Land { $0 > 9 ? 447 : 560 }, around = LandAround()
        around.choose(f, slots: land.slots, empty: [])
        #expect(around.wishes.contains { $0.key == LandGrid.key(13, foot) && $0.rank == LandAround.urgent })
        let gone: Set = [LandGrid.key(13, foot), LandGrid.key(12, foot)]
        around.choose(f, slots: land.slots, empty: gone)
        #expect(around.wishes.contains { $0.key == LandGrid.key(11, foot) } && !around.wishes
            .contains { gone.contains($0.key) })
        try land.add(LandGrid.key(13, foot))
        around.choose(f, slots: land.slots, empty: [])
        #expect(around.held.contains(LandGrid.key(13, foot)) && !around.wishes
            .contains { $0.rank < TileQueue.lateRank })
    }

    /// The land under a square of stops is found on the way down to it, not by looking at all there is: it is asked for each of them whenever a tile comes. The same tiles in the same order.
    @Test func theLandInASquareIsFoundWithoutLookingAtAllOfIt() throws {
        func slow(_ r: MercatorRect, _ slots: [TileKey: LandSlot]) -> [TileKey] {
            slots.values
                .filter { s in
                    s.rect.meets(r) && !(0 ..< 4).allSatisfy { slots[LandGrid.child(s.key, $0)]?.sheet != nil }
                }.map(\.key)
                .sorted { (
                    $0.level,
                    $0.x,
                    $0.y
                ) > ($1.level, $1.x, $1.y) }
        }
        var random = LandTests.Seeded(state: 11), looked = 0, all = 0, squares = 0
        for t in Self.towns {
            var land = try Land { $0 > 9 ? 434 : 500 }
            _ = try land.settle(Self.frame(t.at, 17, 60, 75))
            // (one that lies far below the next above it, and one without its heights)
            try land.add(LandGrid.key(
                17,
                CLLocationCoordinate2D(latitude: t.at.latitude + 0.3, longitude: t.at.longitude)
            ))
            let bare = LandGrid.key(14, t.at)
            land.slots[bare]?.sheet = nil
            var under: [TileKey: Int] = [:]
            for k in land.slots.keys { for up in 1 ..< max(1, Int(k.level) - LandTree.first + 1) { under[
                LandGrid.parent(k, up: up),
                default: 0
            ] += 1 } }
            let at = LocalFrame(t.at)
            for i in 0 ..< 120 {
                // Squares of stops near the middle; others anywhere, as small as a point and as large as the country, and such as end where a tile does.
                let isStops = i < 40,
                    wide = (isStops ? 320 : pow(10, Double.random(in: -1 ... 5, using: &random))) * at.metre,
                    away = isStops ? 1500.0 : 60_000
                var x = at.x + Double.random(in: -away ... away, using: &random) * at.metre, y = at.y + Double.random(
                    in: -away ... away,
                    using: &random
                ) * at.metre
                if i % 10 == 9 { let r = LandGrid.rect(LandGrid.key(
                    15,
                    at.place(SIMD2((x - at.x) / at.metre, (at.y - y) / at.metre))
                )); (x, y) = (r.east + wide, r.south + wide) }
                let r = MercatorRect(west: x - wide, north: y - wide, east: x + wide, south: y + wide)
                #expect(
                    LandStore.slots(in: r, land.slots, under: under).map(\.key) == slow(r, land.slots),
                    "\(t.name) \(i)"
                )
                if isStops { looked += LandStore.keys(in: r, under: under).count; all += land.slots.count }
                squares += 1
            }
        }
        #expect(
            squares == 480 && looked * 5 < all,
            "for 160 squares of stops it looks at \(looked) tiles, there are \(all)"
        )
        print("SQUARES of stops: \(looked / 160) of \(all / 160) tiles are looked at")
    }

    // MARK: Stops

    /// Stops that lie on land which is more than 12 m off are left out until finer land comes. On a map that stands still it does come wherever they may be seen, out to where the last of them stand: also through a long lens, with the
    /// coarsest picture there is, and a few metres beside it.
    @Test func whereStopsAreSeenTheLandIsFineEnough() throws {
        let sizes = [
            CGSize(width: 402, height: 874),
            CGSize(width: 874, height: 402),
            CGSize(width: 1032, height: 1376)
        ]
        let app = try Land { $0 > 12 ? 434 : $0 > 9 ? 440 : 500 }
        var places = 0, far = 0, rough: [String] = [], beside: [String] = []
        for t in Self
            .towns
        {
            for size in sizes { for zoom in [15.0, 16, 17, 18.5] { for pitch in [20.0, 45, 60] { for bearing in [
                0.0,
                130
            ] {
                for (radius, error) in [(1.0, 4.0), (0.5, 7)] {
                    let f = WorldFrame(
                        MapCamera(middle: t.at, zoom: zoom, pitch: pitch, bearing: bearing, size: size),
                        anchor: LocalFrame(t.at),
                        shift: 434,
                        rise: 1,
                        time: 100
                    ), most = 800 * min(1.5, f.focal / StationDetail.focal) * radius
                    guard f.eye.z < most else { continue }
                    var land = app
                    // (`LandPart`: the finest there is room for, times four with too many triangles)
                    let end = try land.settle(f, error: 0.5 * error / 2 * 4), view = "\(t.name), \(Int(size.width)) wide, zoom \(zoom), tilted by \(pitch), towards \(bearing), error \(error)"
                    #expect(end.rounds < 12, "\(view)")
                    for x in stride(from: 0.0, through: 1, by: 0.1) { for y in stride(from: 0.0, through: 1, by: 0.05) {
                        guard let hit = f.meet(
                            CGPoint(x: x * size.width, y: y * size.height),
                            reach: most,
                            land: { _ in 434 }
                        ) else { continue }
                        let m = f.anchor.metres(hit.place), away = simd_distance(
                            f.metres(hit.place, height: 434),
                            f.eye
                        )
                        guard away < most else { continue }
                        places += 1
                        if away > most * 0.8 { far += 1 }
                        if land
                            .level(at: hit.place) <
                            13
                        {
                            rough
                                .append(
                                    "\(view): level \(land.level(at: hit.place)) at \(x), \(y), \(Int(away)) m away"
                                )
                        }
                        for way in [SIMD2(4.0, 0), SIMD2(-4, 0), SIMD2(0, 4), SIMD2(0, -4)]
                            where land
                            .level(at: f.anchor.place(m + way)) <
                            13 { beside.append("\(view): at \(x), \(y), \(Int(away)) m away, \(way)") }
                    } }
                }
            } } } }
        }
        #expect(LandGrid.nominal(13) * LandTree.share <= 12 && LandGrid.nominal(12) * LandTree.share > 12)
        #expect(rough.isEmpty, "at \(rough.count) of \(places): \(rough.prefix(4))")
        #expect(beside.isEmpty, "at \(beside.count) of \(places): \(beside.prefix(4))")
        #expect(places > 10_000 && far > 500, "\(places), \(far)")
        print(
            "STOPS \(places) places in reach, \(far) of them near its end; rough: \(rough.count), beside: \(beside.count)"
        )
    }

    private static let square = LocalFrame(CLLocationCoordinate2D(latitude: 47.0530, longitude: 8.3101))
    /// A platform from `west` to `east`, 3 m wide, so many metres north of the middle.
    private static func platform(_ west: Float, _ east: Float, _ north: Float) -> WorldStationPlan.Platform {
        .init(
            rings: [[
                SIMD3(west, north, 0.2),
                SIMD3(east, north, 0.2),
                SIMD3(east, north + 3, 0.2),
                SIMD3(west, north + 3, 0.2)
            ]],
            corners: [0, 1, 2, 0, 2, 3],
            kerbs: [false, false, false, false],
            over: 0.2,
            deep: 1.5
        )
    }
    private static func sheet(_ level: Int, _ x: Double, _ y: Double,
                              _ height: Double) throws -> LandSheet
    {
        try LandTests.sheet(
            LandGrid.key(level, square.place(SIMD2(x, y))),
            1
        ) { _, _ in height }
    }

    /// Each platform, sign and roof goes by the land under itself: what lies on land that is only roughly known is left out until that comes, and nothing else.
    @Test func whatLiesOnRoughLandIsLeftOutAlone() throws {
        var plan = WorldStationPlan()
        let here = LandGrid.key(17, Self.square.place(.zero)), r = LandGrid.rect(here),
            east = Float((r.east - Self.square.x) / Self.square.metre)
        plan.platforms = [Self.platform(-2, 2, 0), Self.platform(300, 320, 0)]
        plan.things = [
            .init(kind: .stop, at: SIMD3(1, 1, 0), turn: 0, text: "", size: 1),
            .init(kind: .stop, at: SIMD3(310, 1, 0), turn: 0, text: "", size: 1)
        ]
        plan.bodies = [.init(
            kind: .roof,
            key: 0,
            points: [SIMD3(-1, 0, 2.5), SIMD3(1, 0, 2.5), SIMD3(0, 2, 2.5)],
            corners: [0, 1, 2],
            columns: [SIMD4(0, 1, 0, 2.5)]
        )]
        let coarse = try [Self.sheet(9, 0, 0, 520), Self.sheet(9, 310, 0, 520)],
            fine = try LandTests.sheet(here, 1) { _, _ in 434 }
        #expect(plan.laid(on: coarse, round: Self.square, rough: 12) == nil)
        let some = try #require(plan.laid(on: [fine] + coarse, round: Self.square, rough: 12))
        #expect(some.isPart && some.plan.platforms.count == 1 && some.plan.things.count == 1 && some.plan.bodies
            .count == 1)
        #expect(some.plan.platforms
            .allSatisfy { $0.rings[0].allSatisfy { abs(some.level + Double($0.z) - 434.2) < 0.05 } })
        #expect(abs(some.level + Double(some.plan.bodies[0].points[0].z) - 436.5) < 0.05 &&
            abs(some.level + Double(some.plan.bodies[0].columns[0].z) - 434) < 0.05)
        let all = try #require(plan.laid(
            on: [fine] + [try Self.sheet(13, 310, 0, 436)] + coarse,
            round: Self.square,
            rough: 12
        ))
        #expect(!all.isPart && all.plan.platforms.count == 2 && all.plan.things.count == 2)
        #expect(all.plan.platforms[1].rings[0].allSatisfy { abs(all.level + Double($0.z) - 436.2) < 0.05 })

        // (`[fine] + […]`: a list written into the call in one, `[fine, …]`, came in empty with -O, Swift 6.3.3)
        // One that reaches out onto rough land stays level, and stands on its own land when that comes.
        plan = WorldStationPlan()
        plan.platforms = [Self.platform(-2, east + 20, 0)]
        for (beside, height) in [(9, 520.0), (13, 445)] {
            let l = try #require(plan.laid(
                on: [fine] + [try Self.sheet(beside, Double(east) + 20, 0, height)],
                round: Self.square,
                rough: 12
            ))
            #expect(
                !l.isPart && l.plan.platforms[0].rings[0].allSatisfy { abs(l.level + Double($0.z) - 434.2) < 0.05 },
                "level \(beside)"
            )
        }
        let right = try #require(plan.laid(
            on: [fine] + [try Self.sheet(15, Double(east) + 20, 0, 435)],
            round: Self.square,
            rough: 12
        ))
        #expect(right.plan.platforms[0].rings[0].map { (right.level + Double($0.z) - 0.2).rounded() } == [
            434,
            435,
            435,
            434
        ])
    }

    /// Where there is no finer tile the land is as good as it gets: a stop there does not wait for ever.
    @Test func whereNoFinerLandExistsAStopLiesOnWhatThereIs() throws {
        var plan = WorldStationPlan()
        plan.platforms = [Self.platform(-2, 2, 0)]
        let sheet = try Self.sheet(11, 0, 0, 434), next = LandGrid.key(12, Self.square.place(.zero))
        #expect(plan.laid(on: [sheet], round: Self.square, rough: 12) == nil)
        #expect(plan.laid(on: [sheet], round: Self.square, rough: 12) { $0 == next }?.isPart == false)
    }

    /// The place of a houses' cell that is nearest to the picture's middle, by which it is told whether its land is there.
    @Test func aCellsNearestPlace() {
        let set = BuildingSets.built.sets[0], c = BuildingCell(set, 1183, 1273), m = c.middle
        let inside = c.nearest(to: m), beside = c.nearest(to: CLLocationCoordinate2D(
            latitude: m.latitude,
            longitude: c.east + 1
        ))
        #expect(inside.latitude == m.latitude && inside.longitude == m.longitude && beside.longitude == c.east && beside
            .latitude == m.latitude)
    }
}
