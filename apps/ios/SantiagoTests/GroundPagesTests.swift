// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The pool of pages of the ground's picture: which are wanted, which layer they get, and that every place finds the best there is.
@MainActor struct GroundPagesTests {
    static let swiss = MercatorRect(
        west: LocalFrame.x(5.96),
        north: LocalFrame.y(47.81),
        east: LocalFrame.x(10.49),
        south: LocalFrame.y(45.82)
    )

    static func frame(
        _ zoom: Double,
        pitch: Double = 60,
        bearing: Double = 20,
        latitude: Double = 46.95,
        longitude: Double = 7.45,
        time: Double = 100
    ) -> WorldFrame {
        let at = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return WorldFrame(
            MapCamera(middle: at, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(at),
            shift: 0,
            rise: 1,
            scale: 3,
            time: time
        )
    }
    static func choose(_ p: inout GroundPages, _ f: WorldFrame, _ count: Int, sharp: Double = 2) {
        p.choose(
            f,
            sharp: sharp,
            count: count,
            bounds: swiss
        ) { _ in (0, 0) }; p.fill(f)
    }

    /// Places of the ground all over the screen: on Mercator's map, and metres from the eye.
    static func places(_ f: WorldFrame) -> [(x: Double, y: Double, away: Double)] {
        var out: [(Double, Double, Double)] = []
        for i in 0 ..< 12 { for j in 0 ..< 24 {
            guard let hit = f.meet(
                CGPoint(x: 5 + Double(i) * 35, y: 5 + Double(j) * 37),
                reach: 400_000,
                land: { _ in 0 }
            ) else { continue }
            let x = LocalFrame.x(hit.place.longitude), y = LocalFrame.y(hit.place.latitude)
            if x > swiss.west, x < swiss.east, y > swiss.north, y < swiss.south { out.append((
                x,
                y,
                simd_length(f.metres(hit.place, height: 0) - f.eye)
            )) }
        } }
        return out
    }

    /// Once all pages are there, each place has one that is sharp enough, by the way the shader looks for it.
    @Test(arguments: [9.6, 12.5, 14.0, 16.0, 18.0]) func everyPlaceIsSharp(_ zoom: Double) {
        let f = Self.frame(zoom)
        var p = GroundPages(count: 200)
        for n in 1 ... 200 {
            Self.choose(&p, f, n)
            guard let w = p.wishes.first else { break }
            #expect(p.take(w.key, count: n) != nil)
            p.made(w.key, at: 0)
        }
        #expect(p.wishes.isEmpty && p.strain == 1)
        let places = Self.places(f)
        #expect(places.count > 100)
        for q in places {
            let wanted = Int((log2(p.near / q.away)).rounded(.up))
            guard let got = p.look(q.x, q.y, level: wanted + 1) else { Issue.record("nothing at \(q)"); continue }
            #expect(Int(got.key.level) >= min(GroundPages.last, wanted), "\(got.key) \(wanted)")
            #expect(got.shown == 1 && p.layers[got.layer]?.key == got.key)
        }
    }

    /// The first few pages cover all of the screen, coarsely; from then on no place is ever empty, whatever is still missing.
    @Test func coarseFirstAndNeverEmpty() {
        let f = Self.frame(15)
        var p = GroundPages(count: 32), covered = false
        for n in 1 ... 60 {
            Self.choose(&p, f, n)
            let empty = Self.places(f).count { p.look($0.x, $0.y, level: GroundPages.last) == nil }
            if empty == 0 { covered = true }
            #expect(!covered || empty == 0)
            // (asked before the page of this round comes: nothing bare, nothing empty)
            #expect(p.bare > 0 || empty == 0)
            if n == 12 { #expect(covered) }
            guard let w = p.wishes.first else { break }
            if p.take(w.key, count: n) != nil { p.made(w.key, at: 0) }
        }
        #expect(covered && p.bare == 0)
    }

    /// Bern, some points to the east.
    private nonisolated static func view(_ points: Double = 0, zoom: Double = 15, bearing: Double = 0) -> MapCamera {
        MapCamera(
            middle: .init(latitude: 46.948, longitude: 7.447 + points / (512 * pow(2, zoom)) * 360),
            zoom: zoom,
            pitch: 50,
            bearing: bearing,
            size: CGSize(width: 402, height: 874)
        )
    }
    /// The seconds after which the world comes, asked ten times in each; nil: not within a minute.
    private static func comes(
        _ camera: (Double) -> MapCamera = { _ in view() },
        isReady: (Double) -> Bool = { _ in false },
        isBare: (Double) -> Bool = { _ in false },
        isLoading: (Double) -> Bool = { _ in true }
    ) -> Double? {
        var e = WorldEntry()
        return (0 ... 600).lazy.map { Double($0) / 10 }.first { e.isTime(
            100 + $0,
            camera($0),
            isReady: isReady($0),
            isBare: isBare($0),
            isLoading: isLoading($0)
        ) }
    }

    /// The photos of the flat map are whole when the world takes its place: it waits until it has at least a coarse picture everywhere, but not for what
    /// does not come.
    @Test func theWorldDoesNotComeBare() throws {
        #expect(Self.comes(isReady: { $0 >= 0.5 }) == 0.5)
        #expect(try abs(#require(Self.comes()) - 5) < 0.2, "coarse everywhere")
        #expect(Self.comes(isBare: { $0 < 12 }) == 12)
        #expect(try abs(#require(Self.comes(isBare: { _ in true })) - 20) < 0.2, "not for ever")
        #expect(
            try abs(#require(Self.comes(isBare: { _ in true }, isLoading: { _ in false })) - 5) < 0.2,
            "without a network"
        )
        #expect(
            Self.comes(isBare: { $0 < 8 }, isLoading: { Int($0 * 10) % 8 == 0 }) == 8,
            "between a tile and the page made of it nothing is loaded"
        )
    }

    /// The seconds after which the world's own ground is asked for, looked at ten times in each.
    /// - Parameter tiles: when the network brings the flat map's tiles
    private static func turn(
        _ turns: inout WorldTurns,
        from: Double = 100,
        picture: Double = .infinity,
        tiles: [Double] = (0 ... 600).map { Double($0) / 10 },
        houses: Double = .infinity,
        isShown: (Double) -> Bool = { _ in false },
        quick: Double = .infinity
    ) -> Double? {
        for k in 0 ... 600 {
            let t = Double(k) / 10, last: Double = tiles.last { $0 <= t } ?? -.infinity
            let waits = turns.groundWaits(
                from + t,
                hasPicture: t >= picture,
                cameAt: from + last,
                isShown: isShown(t),
                hasHouses: t >= houses,
                isQuick: t >= quick
            )
            if waits == nil { return t }
        }
        return nil
    }

    /// First the flat map, then the houses nearby, then the world's own ground; and none of them waits for ever.
    @Test func theOwnGroundWaitsForTheFlatMapAndTheHouses() throws {
        var t = WorldTurns()
        #expect(Self.turn(&t, picture: 1.5, houses: 4) == 4)
        #expect(Self.turn(&t, from: 200) == 0, "once it had its turn it keeps it, wherever the map goes")
        t.begin()
        #expect(Self.turn(&t, picture: 2, houses: 1) == 2, "the houses were there first")
        t.begin()
        #expect(try abs(#require(Self.turn(&t)) - WorldTurns.most) < 0.2, "the flat map is never whole")
        t.begin()
        #expect(try abs(#require(Self.turn(&t, picture: 3)) - 3 - WorldTurns.most) < 0.2, "the houses never come")
        t.begin()
        #expect(Self.turn(&t, isShown: { $0 >= 1 }) == 1, "seen without the flat map's picture")
        // (the map goes elsewhere: that picture is no longer under it)
        t.begin()
        #expect(t.groundWaits(100, hasPicture: true, cameAt: 100, isShown: false, hasHouses: false) != nil)
        #expect(t.groundWaits(101, hasPicture: true, cameAt: 100, isShown: true, hasHouses: false) != nil)
        #expect(t.groundWaits(102, hasPicture: false, cameAt: 100, isShown: true, hasHouses: false) == nil)
    }

    /// Where the network is quick nobody has to wait for anybody: the own ground came 0.6 s later than without any order.
    @Test func onAQuickNetworkTheOwnGroundDoesNotWait() {
        var t = WorldTurns()
        #expect(Self.turn(&t, picture: 0.6, houses: 1.2, quick: 0) == 0, "known from before")
        t.begin()
        #expect(Self.turn(&t, picture: 0.6, houses: 1.2, quick: 0.3) == 0.3)
        t.begin()
        #expect(Self.turn(&t, picture: 0.6, houses: 1.2, quick: 0.8) == 0.8, "while the houses come")
        #expect(
            t.groundWaits(300, hasPicture: false, cameAt: 300, isShown: false, hasHouses: false, isQuick: false) == nil,
            "once it had its turn it keeps it"
        )
    }

    /// Eight tiles of the flat map, all asked for at once, as they came in Bern on 27 December 2026 on a quick line, and with 20 and 4 Mbit/s.
    private static let quickLine = [0.08, 0.09, 0.1, 0.11, 0.18, 0.2, 0.22, 0.24], mbit20 = [
        0.24,
        0.28,
        0.36,
        0.4,
        0.43,
        0.47,
        0.5,
        0.51
    ], mbit4 = [0.47, 0.8, 1.1, 1.3, 1.54, 1.7, 1.8, 1.89]
    private static func ask(_ pace: inout FlatPace, _ n: Int, from: Int = 0, at now: Double) {
        for i in from ..< from + n { pace.asked(
            .init(source: "base", x: i, y: 0, z: 14),
            at: now
        ) }
    }
    /// When it is first known that the network is quick, looked at a hundred times a second.
    private static func known(_ pace: inout FlatPace, _ tiles: [Double], from: Int = 0,
                              at start: Double = 100) -> Double?
    {
        ask(&pace, tiles.count, from: from, at: start)
        var next = 0
        for k in 0 ... 600 {
            let s = Double(k) / 100
            while next < tiles.count, tiles[next] <= s { pace.came(
                .init(source: "base", x: from + next, y: 0, z: 14),
                at: start + tiles[next],
                fromNetwork: true
            ); next += 1 }
            if pace.isQuick(start + s) { return s }
        }
        return nil
    }

    @Test func aNetworkIsQuickByWhatItsTilesTake() throws {
        var p = FlatPace()
        #expect(!p.isQuick(100), "nothing is known yet")
        #expect(
            try abs(#require(Self.known(&p, Self.quickLine)) - 0.24) < 0.015,
            "not before all are there: the first are the small ones"
        )
        #expect(abs(p.cameAt - 100.24) < 1e-9)
        #expect(p.isQuick(160), "remembered: the map may be tilted a minute later")
        #expect(Self.known(&p, Self.mbit20, from: 10, at: 200) == nil, "it got slower")
        for tiles in [Self.mbit20, Self.mbit4, Array(Self.quickLine.prefix(3))] {
            var p = FlatPace()
            #expect(Self.known(&p, tiles) == nil, "\(tiles)")
        }
    }

    /// What the map gives up without a word, and what it has from its cache, does not keep it from being known.
    @Test func whatNeverComesDoesNotHideAQuickNetwork() {
        var p = FlatPace()
        Self.ask(&p, 1, from: 50, at: 100)
        #expect(Self.known(&p, Self.quickLine) == FlatPace.given, "given up")
        let kept = FlatPace.Tile(source: "relief", x: 1, y: 1, z: 13), other = FlatPace.Tile(
            source: "relief",
            x: 2,
            y: 1,
            z: 13
        )
        p.asked(kept, at: 200)
        #expect(!p.isQuick(200.1))
        p.came(kept, at: 200.1, fromNetwork: false)
        p.asked(kept, at: 200.2)
        #expect(p.isQuick(200.3), "from the cache: that request goes out in an hour")
        p.asked(other, at: 201)
        p.gone(other)
        #expect(p.isQuick(201.1), "cancelled")
    }

    /// Without the flat map's picture the world comes with its own ground: where the network brings nothing, or hardly anything, that is asked for nearly at once.
    @Test func theOwnGroundDoesNotWaitForAFlatMapThatStalls() throws {
        func waits(_ tiles: [Double]) throws -> Double {
            var t = WorldTurns()
            return try #require(Self.turn(&t, tiles: tiles))
        }
        #expect(try abs(waits([]) - WorldTurns.quiet) < 0.2, "nothing comes")
        #expect(try abs(waits([-3]) - WorldTurns.quiet) < 0.2, "the last one came long before")
        #expect(try abs(waits([0.4, 0.8, 1.2]) - 1.2 - WorldTurns.quiet) < 0.2, "one of them hangs")
        #expect(try abs(waits([1, 4]) - 1 - WorldTurns.quiet) < 0.2, "one every three seconds")
        #expect(try abs(waits([1, 2, 3, 4, 5, 6, 7]) - WorldTurns.most) < 0.2, "slow, but they come")
        // A network that answers nothing, and says so at once: the world comes when it would without any order.
        var t = WorldTurns(), e = WorldEntry()
        let comes = (0 ... 600).lazy.map { Double($0) / 10 }.first { s in
            let isHolding = t.groundWaits(
                100 + s,
                hasPicture: false,
                cameAt: -.infinity,
                isShown: false,
                hasHouses: false
            ) != nil
            return e.isTime(100 + s, Self.view(), isReady: false, isBare: true, isLoading: isHolding)
        }
        #expect(try abs(#require(comes) - 5) < 0.2)
    }

    /// Who moves the flat map on meanwhile gets the world with the pictures of where they are then.
    @Test func theWorldWaitsForTheViewAsItIsNow() throws {
        let bare: (Double) -> Bool = { _ in true }
        for there in [Self.view(300), Self.view(zoom: 16.5), Self.view(zoom: 13.5), Self.view(bearing: 90)] {
            #expect(
                try abs(#require(Self.comes({ $0 < 19 ? Self.view() : there }, isBare: bare)) - 39) < 0.2,
                "not a second after the move"
            )
            #expect(Self.comes({ $0 < 19 ? Self.view() : there }, isBare: { $0 < 22 }) == 22)
            // (in the first frame there nothing is asked for yet)
            #expect(Self.comes(
                { $0 < 8 ? Self.view() : there },
                isBare: { $0 < 10 },
                isLoading: { !(8 ..< 8.5 ~= $0) }
            ) == 10)
        }
        // (a hand that trembles, and north is north on both sides)
        #expect(try abs(#require(Self.comes(
            { Self.view(($0 * 10).truncatingRemainder(dividingBy: 2) * 40) },
            isBare: bare
        )) - 20) < 0.2)
        #expect(try abs(#require(Self.comes({ Self.view(bearing: $0 < 9 ? 359 : 1) }, isBare: bare)) - 20) < 0.2)
        // Along with a train, all the time somewhere else: with a coarse picture everywhere it comes as ever.
        #expect(try abs(#require(Self.comes({ Self.view($0 * 100) })) - 5) < 0.2)
    }

    /// The map is laid over, more is wanted than there is room for, and all becomes coarser at once. A page takes a moment to make: the finer ones that are seen until then stay,
    /// and nothing that was a picture a frame ago is a blur now.
    @Test(arguments: [(24, 16.0), (30, 17.0), (34, 17.0)]) func whatIsSeenStays(_ layers: Int, _ zoom: Double) {
        var p = GroundPages(count: layers), making: [(key: TileKey, ready: Int)] = [], seen: [(
            x: Double,
            y: Double,
            away: Double,
            level: Int
        )] = [], lost = 0
        for n in 1 ... 600 {
            let f = Self.frame(zoom, pitch: min(60, max(0, Double(n - 300))), bearing: 80, time: 100 + Double(n) / 60)
            p.choose(f, sharp: 2, count: n, bounds: Self.swiss) { _ in (0, 50) }
            if let i = making.firstIndex(where: { $0.ready <= n }) {
                let k = making.remove(at: i).key
                if p.wishes.contains(where: { $0.key == k }), p.take(k, count: n) != nil { p.made(
                    k,
                    at: f.time,
                    count: n
                ) }
            }
            for w in p.wishes
                where making.count < 6 && !p.has(w.key) && !making
                .contains(where: { $0.key == w.key })
            { making.append((
                w.key,
                n + 6
            )) }
            p.fill(f)
            guard n > 330, n < 400 else { continue }
            func level(_ x: Double, _ y: Double, _ away: Double) -> (is: Int, wanted: Int) {
                let wanted = min(GroundPages.last, Int(log2(p.near / away).rounded(.up)))
                return (p.look(x, y, level: wanted + 1).map { Int($0.key.level) } ?? 0, wanted)
            }
            lost += seen.count { let l = level($0.x, $0.y, $0.away); return l.is < l.wanted - 3 && l.is < $0.level }
            seen = Self.places(f).enumerated().filter { $0.offset % 3 == 0 }.map { (
                $1.x,
                $1.y,
                $1.away,
                level($1.x, $1.y, $1.away).is
            ) }
        }
        #expect(lost == 0)
        #expect(p.strain > 1, "there was too much")
        #expect(p.wishes.isEmpty && p.lacking == 0, "in the end all is there")
    }

    /// Views one after the other, so many frames each, the last one until nothing more happens: six pages are asked for at a time, each is ready six frames later. As in the app only the
    /// first 24 wishes are made.
    /// - Parameter never: those that cannot be had. That is known once they were asked for.
    /// - Returns: the pages as they are then, and all that were made; nil: it never comes to rest
    private static func fly(
        _ layers: Int,
        _ views: [(frames: Int, zoom: Double, pitch: Double, bearing: Double)],
        never: (TileKey) -> Bool = { _ in false }
    ) -> (pages: GroundPages, frame: WorldFrame, made: [TileKey])? {
        var p = GroundPages(count: layers), making: [(key: TileKey, ready: Int)] = [], made: [TileKey] = [],
            failed: Set<TileKey> = [], n = 0
        for (i, v) in views.enumerated() {
            var quiet = 0
            for _ in 0 ..< (i == views.count - 1 ? 3000 : v.frames) {
                n += 1
                let f = frame(v.zoom, pitch: v.pitch, bearing: v.bearing, time: 100 + Double(n) / 60)
                p.choose(f, sharp: 2, count: n, bounds: swiss, lacks: { failed.contains($0) }) { _ in (0, 50) }
                making.removeAll { m in !p.wishes.contains { $0.key == m.key } }
                for m in making where m.ready <= n && never(m.key) { failed.insert(m.key) }
                making.removeAll { failed.contains($0.key) }
                for w in p.wishes
                    where making.count < 4 && !failed.contains(w.key) && !making
                    .contains(where: { $0.key == w.key })
                { making.append((
                    w.key,
                    n + 6
                )) }
                if let next = making.firstIndex(where: { $0.ready <= n }), p.take(making[next].key, count: n) != nil {
                    made.append(making[next].key)
                    p.made(making.remove(at: next).key, at: f.time, count: n)
                }
                p.fill(f)
                quiet = making.isEmpty && !p.moving ? quiet + 1 : 0
                if quiet > 1, i == views.count - 1 { return (p, f, made) }
            }
        }
        return nil
    }

    /// From one view to the next with a full pool: what is still seen keeps its layer, and what should come in its place needs one. There is always a way on, also when the map stands still.
    @Test(arguments: [
        (
            33,
            [
                (frames: 120, zoom: 13.0, pitch: 50.0, bearing: 300.0),
                (frames: 0, zoom: 17.5, pitch: 60.0, bearing: 200.0)
            ]
        ),
        (
            33,
            [
                (frames: 160, zoom: 12.5, pitch: 20.0, bearing: 200.0),
                (frames: 0, zoom: 15.0, pitch: 60.0, bearing: 20.0)
            ]
        ),
        (
            17,
            [(frames: 100, zoom: 14.5, pitch: 60.0, bearing: 0.0), (frames: 0, zoom: 18.5, pitch: 50.0, bearing: 80.0)]
        ),
    ]) func aFullPoolIsNotStuck(
        _ layers: Int,
        _ views: [(frames: Int, zoom: Double, pitch: Double, bearing: Double)]
    ) throws {
        let p = try #require(Self.fly(layers, views)).pages
        #expect(p.lacking == 0 && p.bare == 0, "\(p.lacking) of \(p.wanted) lacking, strain \(p.strain)")
        #expect(p.strain < 4)
    }

    /// Just a little too much is wanted, and just a little coarser it is far less: a map at rest, whose trains go on, does not go to and fro between the two.
    @Test(arguments: [
        [(frames: 120, zoom: 12.5, pitch: 40.0, bearing: 200.0), (frames: 0, zoom: 13.5, pitch: 0.0, bearing: 120.0)],
        [(frames: 20, zoom: 12.0, pitch: 20.0, bearing: 40.0), (frames: 0, zoom: 12.5, pitch: 0.0, bearing: 20.0)],
    ]) func aMapAtRestStaysAsItIs(_ views: [(frames: Int, zoom: Double, pitch: Double, bearing: Double)]) throws {
        var (p, f, _) = try #require(Self.fly(17, views)), strains: Set<Double> = []
        for n in 1 ... 200 {
            p.choose(f, sharp: 2, count: 100_000 + n, bounds: Self.swiss) { _ in (0, 50) }
            if n > 100 { strains.insert(p.strain) }
        }
        #expect(strains.count == 1 && p.lacking == 0, "\(strains.sorted())")
        // Where far fewer are wanted all is as sharp as can be again.
        #expect(p.strain > 1)
        f = Self.frame(7, pitch: 0, time: 1000)
        for n in 1 ... 1000 {
            p.choose(f, sharp: 2, count: 200_000 + n, bounds: Self.swiss) { _ in (0, 50) }
            if let w = p.wishes.first { if p.take(w.key, count: 200_000 + n) != nil { p.made(w.key, at: 0) } }
            else if !p.moving { break } // (then the map draws no more frames)
        }
        #expect(p.strain == 1)
    }

    /// One picture cannot be had: its place gets one that is a little coarser, and not a hole down to the coarsest there is. It costs nothing where all of them come.
    @Test(arguments: [15.5, 16.5, 17.5]) func whatCannotBeHadLeavesNoHole(_ zoom: Double) throws {
        let x = LocalFrame.x(7.45), y = LocalFrame.y(46.95), view = [(
            frames: 0,
            zoom: zoom,
            pitch: 55.0,
            bearing: 80.0
        )]
        func isHere(_ k: TileKey) -> Bool {
            let n = Double(1 << Int(k.level)); return Int32(x * n) == k
                .x && Int32(y * n) == k.y
        }
        let all = try #require(Self.fly(45, view)),
            fine = try #require(all.pages.look(x, y, level: GroundPages.last)).key
        let wantedMade = all.made.filter { k in all.pages.layers.contains { $0?.key == k && !$0!.isCover } }
        #expect(all.pages.lacking == 0 && wantedMade.count == all.pages.wanted, "nothing in vain")
        // (nor any finer one, if there were room for it)
        let some = try #require(Self.fly(45, view) { $0.level >= fine.level && isHere($0) }),
            got = try #require(some.pages.look(
                x,
                y,
                level: GroundPages.last
            ))
        #expect(some.pages.lacking == 1 && some.pages.bare == 0)
        #expect(got.key.level < fine.level && got.key.level >= fine.level - 3, "\(got.key) in the place of \(fine)")
        #expect(got.shown == 1, "the map rests only when it has faded in")
        #expect(Self.places(some.frame).allSatisfy { some.pages.look($0.x, $0.y, level: GroundPages.last) != nil })
    }

    /// Two pictures cannot be had, and there is one layer for what comes in the place of both: neither takes it from the other, for ever.
    @Test func twoThatCannotBeHadLeaveEachOtherAlone() throws {
        let two: Set<TileKey> = [TileKey(17, 68247, 46128), TileKey(17, 68248, 46128)]
        let some = try #require(
            Self.fly(13, [
                (frames: 60, zoom: 12.0, pitch: 0.0, bearing: 0.0),
                (frames: 0, zoom: 16.0, pitch: 0.0, bearing: 0.0)
            ]) { two.contains($0) },
            "it never comes to rest"
        )
        #expect(
            some.pages.lacking <= 2 && some.pages.wishes.allSatisfy { two.contains($0.key) },
            "\(some.pages.wishes)"
        )
    }

    /// Further away with a full pool, and one place cannot be had: the fine pages that are still seen there do not keep the layers all the others need.
    @Test(arguments: [
        (
            33,
            14,
            [
                (frames: 120, zoom: 18.0, pitch: 60.0, bearing: 200.0),
                (frames: 0, zoom: 12.5, pitch: 40.0, bearing: 180.0)
            ]
        ),
        (
            33,
            13,
            [(frames: 60, zoom: 18.0, pitch: 30.0, bearing: 60.0), (frames: 0, zoom: 13.0, pitch: 60.0, bearing: 220.0)]
        ),
        (
            17,
            13,
            [(frames: 160, zoom: 18.0, pitch: 0.0, bearing: 240.0), (frames: 0, zoom: 13.0, pitch: 0.0, bearing: 200.0)]
        ),
        // (nothing at all can come in its place)
        (
            17,
            13,
            [(frames: 60, zoom: 18.0, pitch: 30.0, bearing: 60.0), (frames: 0, zoom: 13.0, pitch: 60.0, bearing: 220.0)]
        ),
    ]) func whatCannotBeHadKeepsNoLayers(
        _ layers: Int,
        _ from: Int,
        _ views: [(frames: Int, zoom: Double, pitch: Double, bearing: Double)]
    ) throws {
        let x = LocalFrame.x(7.45), y = LocalFrame.y(46.95)
        func never(_ k: TileKey) -> Bool {
            let n = Double(1 << Int(k.level)); return Int(k.level) >= from &&
                Int32(x * n) == k.x && Int32(y * n) == k.y
        }
        func key(_ level: Int, _ x: Double, _ y: Double) -> TileKey {
            let n = Double(1 << level); return TileKey(
                level,
                Int(x * n),
                Int(y * n)
            )
        }
        let some = try #require(Self.fly(layers, views, never: never)), p = some.pages
        #expect(
            p.strain < 3 && p.wishes.allSatisfy { never($0.key) },
            "\(p.lacking) of \(p.wanted) lacking, strain \(p.strain)"
        )
        for q in Self.places(some.frame) where !(GroundPages.first ... GroundPages.last).contains(where: { never(key(
            $0,
            q.x,
            q.y
        )) }) {
            let wanted = min(GroundPages.last, Int(log2(p.near / q.away).rounded(.up))), got = try #require(p.look(
                q.x,
                q.y,
                level: GroundPages.last
            ))
            #expect(Int(got.key.level) >= wanted && got.shown == 1, "\(got.key) where \(wanted) is wanted")
        }
    }

    /// None of the fine ones can be had, more than are asked for at a time: each place has a coarser one all the same.
    @Test func manyThatCannotBeHadLeaveNoHole() throws {
        let some = try #require(Self.fly(45, [(frames: 0, zoom: 17.5, pitch: 60.0, bearing: 80.0)]) { $0.level >= 15 })
        #expect(some.pages.lacking > 24 && some.made.allSatisfy { $0.level < 15 }, "\(some.pages.lacking)")
        for q in Self.places(some.frame) {
            let wanted = min(GroundPages.last, Int(log2(some.pages.near / q.away).rounded(.up)))
            guard wanted >= 15 else { continue }
            let got = try #require(some.pages.look(q.x, q.y, level: GroundPages.last))
            #expect(got.key.level >= min(14, wanted - 5) && got.shown == 1, "\(got.key) where \(wanted) is wanted")
        }
    }

    /// The drawn pages from level 14 on are all made of the same tile. Is it that one that is missing, what comes in their place is made of another.
    @Test func whatComesInItsPlaceNeedsAnotherTile() throws {
        let x = LocalFrame.x(7.45), y = LocalFrame.y(46.95), n = Double(1 << 14), tile = TileKey(
            14,
            Int(x * n),
            Int(y * n)
        )
        let some = try #require(Self
            .fly(45, [(frames: 0, zoom: 16.5, pitch: 55.0, bearing: 80.0)]) { $0.level >= 14 && GroundPages.parent(
                $0,
                up: Int($0.level) - 14
            ) == tile })
        let got = try #require(some.pages.look(x, y, level: GroundPages.last))
        #expect(got.key.level == 13 && got.shown == 1, "\(got.key)")
    }

    /// One picture cannot be had, and before there was too much: all the others are as sharp again as there is room for, and nothing waits for that one.
    @Test func whatCannotBeHadBlursNothingElse() throws {
        let x = LocalFrame.x(7.45), y = LocalFrame.y(46.95), busy = (
            frames: 100,
            zoom: 14.5,
            pitch: 60.0,
            bearing: 0.0
        ),
            calm = (
                frames: 0,
                zoom: 7.0,
                pitch: 0.0,
                bearing: 20.0
            )
        func isHere(_ k: TileKey) -> Bool {
            let n = Double(1 << Int(k.level)); return Int32(x * n) == k
                .x && Int32(y * n) == k.y
        }
        #expect(try #require(Self.fly(17, [busy])).pages.strain > 1.1)
        let all = try #require(Self.fly(17, [calm])).pages
        let fine = try #require(all.look(x, y, level: GroundPages.last)).key
        let some = try #require(Self.fly(17, [busy, calm]) { $0.level >= fine.level && isHere($0) }).pages
        #expect(some.lacking == 1 && some.strain == 1, "\(some.lacking) \(some.strain)")
    }

    /// As long as the land's heights are not known far more pages are wanted, and all becomes coarser. That does not stay so once they are.
    @Test func allIsSharpAgainOnceTheLandIsKnown() throws {
        var p = GroundPages(count: 33), n = 0
        let f = Self.frame(15.5, pitch: 55, bearing: 80)
        func rest(_ heights: (Double, Double)) {
            for _ in 0 ..< 2000 {
                n += 1
                p.choose(f, sharp: 2, count: n, bounds: Self.swiss) { _ in heights }
                if let w = p.wishes.first { if p.take(w.key, count: n) != nil { p.made(w.key, at: 0) } }
                else if !p.moving { return }
            }
            Issue.record("it never comes to rest")
        }
        rest((150, 4700))
        let coarse = p.strain
        rest((500, 550))
        let tries = p.landIsKnown()
        #expect(coarse > 1.1 && tries)
        rest((500, 550))
        // (all that are wanted there one step finer: more than there is room for)
        var finer = GroundPages(count: 200)
        finer.choose(f, sharp: 2 * max(1, p.strain * 0.99), count: 1, bounds: Self.swiss) { _ in (500, 550) }
        #expect(
            p.strain < coarse && p.wanted <= 33 && (p.strain == 1 || finer.wanted > 33),
            "strain \(coarse) → \(p.strain), \(p.wanted) wanted, a step finer \(finer.wanted)"
        )
    }

    /// The pool never grows. When more is wanted than fits, all of it gets a little less sharp until it does, and no page on the screen is thrown out.
    @Test func theMemoryIsFixed() {
        var p = GroundPages(count: 24)
        for n in 1 ... 400 {
            Self.choose(&p, Self.frame(14.5), n, sharp: 1)
            let before = p.layers.compactMap { $0 }.filter { $0.used == n }.map(\.key)
            if let w = p.wishes.first, p.take(w.key, count: n) != nil { p.made(w.key, at: 0) }
            #expect(before.allSatisfy { p.has($0) })
            #expect(p.layers.count == 24)
        }
        #expect(p.wanted <= 24 && p.wishes.isEmpty && p.strain > 1)
    }

    /// A page that comes takes the layer of another one: in the very frame that copies it no place may be looked up in that layer any more.
    @Test func noPictureIsSeenInAnothersPlace() {
        var p = GroundPages(count: 24), n = 0, evicted = 0
        for i in 0 ..< 30 {
            let f = Self.frame(14.5, longitude: 7.45 + Double(i) * 0.01), places = Self.places(f)
            for _ in 0 ..< 12 {
                n += 1
                p.choose(f, sharp: 2, count: n, bounds: Self.swiss) { _ in (0, 0) }
                let before = p.layers, w = p.wishes.first, layer = w.flatMap { p.take($0.key, count: n) }
                p.fill(f)
                guard let w, let layer else { continue }
                if before[layer] != nil { evicted += 1 }
                #expect(!p.table.contains { Int($0 & 0xff) == layer + 1 })
                #expect(places.allSatisfy { q in
                    p.look(q.x, q.y, level: GroundPages.last)
                        .map { $0.layer != layer && p.layers[$0.layer]?.key == $0.key } ?? true
                })
                p.made(w.key, at: 0, count: n)
            }
        }
        #expect(evicted > 20)
    }

    /// Light, dark, satellite: what is there stays until its new picture has come, in its own layer; then nothing of the old look is left.
    @Test func anotherLookComesPageByPage() {
        let f = Self.frame(15), places = Self.places(f)
        var p = GroundPages(count: 40), n = 0
        func look(_ q: (x: Double, y: Double, away: Double)) -> TileKey? {
            p.look(q.x, q.y, level: GroundPages.last)?
                .key
        }
        func one() -> Bool {
            n += 1
            p.choose(f, sharp: 2, count: n, bounds: Self.swiss) { _ in (0, 0) }
            guard let w = p.wishes.first, p.take(w.key, count: n) != nil else { p.fill(f); return false }
            p.fill(f)
            p.made(w.key, at: 0, count: n)
            return true
        }
        while one() {}
        // (one that is not on the screen any more)
        let there = places.map(look), full = p.layers.compactMap { $0 }.count
        #expect(there.allSatisfy { $0 != nil })
        p.show(3)
        var steps = 0
        while one() { steps += 1; #expect(places.map(look) == there) }
        #expect(steps == p.wanted && steps <= full && p.wishes.isEmpty)
        #expect(places.map(look) == there && p.layers.allSatisfy { $0?.look ?? 3 == 3 })
        // Back again half way: nothing is made twice.
        p.show(1); _ = one(); _ = one()
        p.show(3); steps = 0
        while one() { steps += 1 }
        #expect(steps == 2)
    }

    /// Only the fine pages leave the bridges out: when these are known the others stay as they are.
    @Test func anotherLookOfTheFineOnesOnly() {
        let f = Self.frame(17)
        var p = GroundPages(count: 200), n = 0
        func all() -> [TileKey] {
            var out: [TileKey] = []
            while n < 999 {
                n += 1
                Self.choose(&p, f, n)
                guard let w = p.wishes.first, p.take(w.key, count: n) != nil else { break }
                p.made(w.key, at: 0, count: n)
                out.append(w.key)
            }
            return out
        }
        p.show(2, coarse: (17, 2))
        let first = all(), wantedFirst = first.filter { k in p.layers.contains { $0?.key == k && !$0!.isCover } },
            fine = wantedFirst.filter { $0.level >= 17 }
        #expect(!fine.isEmpty && fine.count < wantedFirst.count && p.wishes.isEmpty)
        p.show(4, coarse: (17, 2))
        let again = all()
        #expect(Set(again) == Set(fine) && again.count == fine.count)
        // (light and dark concerns all resting wanted pages; no coarse covers are needed when the old look already covers the screen)
        p.show(5, coarse: (17, 3))
        let dark = all()
        #expect(Set(dark) == Set(wantedFirst))
    }

    /// A frame the graphics chip lost, or one that was not drawn after all: what it was to copy is made again.
    @Test func whatWasNotCopiedIsMadeAgain() {
        let f = Self.frame(15)
        var p = GroundPages(count: 40)
        Self.choose(&p, f, 1)
        let (a, b) = (p.wishes[0].key, p.wishes[1].key)
        _ = p.take(a, count: 1); p.made(a, at: 0, count: 1)
        Self.choose(&p, f, 2)
        _ = p.take(b, count: 2); p.made(b, at: 0, count: 2)
        p.lost(2)
        Self.choose(&p, f, 3)
        #expect(p.has(a) && !p.has(b) && p.wishes.contains { $0.key == b })
        _ = p.take(b, count: 3)
        p.leave(b)
        Self.choose(&p, f, 4)
        #expect(!p.has(b) && p.wishes.contains { $0.key == b })
    }

    /// A page fades in over what was there, and what a flight leaves behind makes room.
    @Test func pagesFadeInAndMakeRoom() throws {
        var p = GroundPages(count: 32), n = 0
        for i in 0 ..< 40 {
            let f = Self.frame(15, longitude: 7.45 + Double(i) * 0.02, time: 100 + Double(i))
            for _ in 0 ..< 40 {
                n += 1
                Self.choose(&p, f, n)
                guard let w = p.wishes.first else { break }
                try #require(p.take(w.key, count: n) != nil)
                p.made(w.key, at: f.time - 1)
            }
            #expect(p.wishes.isEmpty)
        }
        let f = Self.frame(16.5, longitude: 8.23, time: 200)
        Self.choose(&p, f, n + 1)
        let w = try #require(p.wishes.last)
        _ = p.take(w.key, count: n + 1)
        let r = GroundPages.rect(w.key), x = (r.west + r.east) / 2, y = (r.north + r.south) / 2
        Self.choose(&p, f, n + 2)
        #expect(p.look(x, y, level: Int(w.key.level))?.key != w.key) // (taken, but its picture is not there yet)
        p.made(w.key, at: 200)
        Self.choose(&p, Self.frame(16.5, longitude: 8.23, time: 200.125), n + 3)
        let half = try #require(p.look(x, y, level: Int(w.key.level)))
        #expect(half.key == w.key && abs(half.shown - 0.5) < 0.02 && p.moving)
        Self.choose(&p, Self.frame(16.5, longitude: 8.23, time: 201), n + 4)
        #expect(p.look(x, y, level: Int(w.key.level))?.shown == 1)
    }

    /// A leap to a new place wishes uncounted coarse covers (3 levels above bare pages) first so nothing stays bare while sharp pages arrive.
    @Test func aLeapIsCoveredCoarselyBeforeSharpPagesArrive() throws {
        var withCovers = GroundPages(count: 45), withoutCovers = GroundPages(count: 45)
        let f1 = Self.frame(15.5, pitch: 55, bearing: 90, latitude: 46.9489, longitude: 7.4391, time: 100)
        // First settle Bern on both pools, then leap to Zürich.
        for n in 1 ... 80 {
            withCovers.choose(f1, sharp: 2, count: n, bounds: Self.swiss, covers: true) { _ in (540, 560) }
            if let w = withCovers.wishes.first, withCovers.take(w.key, count: n) != nil { withCovers.made(
                w.key,
                at: 100,
                count: n
            ) }
            withoutCovers.choose(f1, sharp: 2, count: n, bounds: Self.swiss, covers: false) { _ in (540, 560) }
            if let w = withoutCovers.wishes.first, withoutCovers.take(w.key, count: n) != nil { withoutCovers.made(
                w.key,
                at: 100,
                count: n
            ) }
        }
        let f2 = Self.frame(15.5, pitch: 55, bearing: 15, latitude: 47.3779, longitude: 8.5402, time: 200)
        var bareFramesWith = 0, bareFramesWithout = 0
        for step in 1 ... 80 {
            let n = 100 + step
            withCovers.choose(f2, sharp: 2, count: n, bounds: Self.swiss, covers: true) { _ in (410, 440) }
            if withCovers.bare > 0 { bareFramesWith += 1 }
            if let w = withCovers.wishes.first, withCovers.take(w.key, count: n) != nil { withCovers.made(
                w.key,
                at: 200,
                count: n
            ) }

            withoutCovers.choose(f2, sharp: 2, count: n, bounds: Self.swiss, covers: false) { _ in (410, 440) }
            if withoutCovers.bare > 0 { bareFramesWithout += 1 }
            if let w = withoutCovers.wishes.first, withoutCovers.take(w.key, count: n) != nil { withoutCovers.made(
                w.key,
                at: 200,
                count: n
            ) }
        }
        #expect(withCovers.bare == 0 && withCovers.lacking == 0)
        #expect(
            bareFramesWith <= 8 && bareFramesWith * 2 < bareFramesWithout,
            "coarse covers must clear bare ground much faster after a leap (with=\(bareFramesWith) vs without=\(bareFramesWithout))"
        )
    }

    /// Uncounted coarse covers leave resting `strain`, `wanted`, and every visible page on screen identical to `covers: false` (including Bern's tight 33-layer pool).
    @Test(arguments: [
        (33, 46.9489, 7.4391, 90.0),
        (45, 47.3779, 8.5402, 15.0)
    ]) func coarseCoversLeaveStrainWantedAndRestingPagesIdentical(
        _ layers: Int,
        _ lat: Double,
        _ lon: Double,
        _ bearing: Double
    ) {
        let f = Self.frame(15.5, pitch: 55, bearing: bearing, latitude: lat, longitude: lon, time: 100)
        func run(covers: Bool) -> (pages: GroundPages, lastCount: Int) {
            var p = GroundPages(count: layers), last = 0
            for n in 1 ... 300 {
                last = n
                p.choose(f, sharp: 2, count: n, bounds: Self.swiss, covers: covers) { _ in (0, 0) }
                if let w = p.wishes.first, p.take(w.key, count: n) != nil { p.made(w.key, at: 0, count: n) }
                p.fill(f)
                if p.wishes.isEmpty && !p.moving { break }
            }
            return (p, last)
        }
        let withC = run(covers: true), withoutC = run(covers: false)
        #expect(withC.pages.lacking == 0 && withoutC.pages.lacking == 0)
        #expect(
            withC.pages.strain == withoutC.pages.strain,
            "strain must match (\(withC.pages.strain) vs \(withoutC.pages.strain))"
        )
        #expect(
            withC.pages.wanted == withoutC.pages.wanted,
            "wanted must match (\(withC.pages.wanted) vs \(withoutC.pages.wanted))"
        )
        let keysWith = Set(withC.pages.layers.compactMap { $0 }.filter { $0.used == withC.lastCount }.map(\.key))
        let keysWithout = Set(withoutC.pages.layers.compactMap { $0 }.filter { $0.used == withoutC.lastCount }
            .map(\.key))
        #expect(keysWith == keysWithout, "resting wanted pages must be identical")
        for q in Self.places(f) {
            #expect(withC.pages.look(q.x, q.y, level: GroundPages.last)?.key == withoutC.pages.look(
                q.x,
                q.y,
                level: GroundPages.last
            )?.key)
        }
    }

    /// A full pool (`layers == wanted`, e.g. Zürich at 60° = 45/45) with coarse covers exercises `soloCover`, rests at `strain == 1`, never drops any covered place back to `z6`, and makes a page reclaiming its own cover appear immediately (`shown == 1`) without a 0.25 s coarse flash.
    @Test(arguments: [
        (47.3779, 8.5402, 15.5, 60.0, 15.0),
        (46.9489, 7.4391, 15.5, 55.0, 90.0)
    ]) func aFullPoolWithCoarseCoversRests(
        _ lat: Double,
        _ lon: Double,
        _ zoom: Double,
        _ pitch: Double,
        _ bearing: Double
    ) throws {
        let f0 = Self.frame(zoom, pitch: pitch, bearing: bearing, latitude: lat, longitude: lon, time: 100)
        var probe = GroundPages(count: 80)
        probe.choose(f0, sharp: 2, count: 1, bounds: Self.swiss, covers: false, coverFloor: 14) { _ in (0, 0) }
        let exact = probe.wanted
        try #require(exact >= 20)

        var p = GroundPages(count: exact)
        let places = Self.places(f0)
        var coveredPlace = [Bool](repeating: false, count: places.count)
        var tookCover = false, hitFullWithLacking = false, reclaimedOwnCover = false
        for n in 1 ... 300 {
            let f = Self.frame(
                zoom,
                pitch: pitch,
                bearing: bearing,
                latitude: lat,
                longitude: lon,
                time: 100 + Double(n) / 60
            )
            p.choose(f, sharp: 2, count: n, bounds: Self.swiss, covers: true, coverFloor: 14) { _ in (0, 0) }
            if p.lacking > 0 && p.layers.allSatisfy({ $0 != nil }) { hitFullWithLacking = true }
            if let w = p.wishes.first {
                let wasCoverWish = p.isCoverWish(w.key)
                let hadCover = !wasCoverWish && (1 ... 3).contains { up in
                    Int(w.key.level) - up > GroundPages.first && p.has(GroundPages.parent(w.key, up: up))
                }
                if p.take(w.key, count: n) != nil {
                    if wasCoverWish { tookCover = true }
                    let tookOwnCover = hadCover && !(1 ... 3).contains { up in
                        Int(w.key.level) - up > GroundPages.first && p.has(GroundPages.parent(w.key, up: up))
                    }
                    p.made(w.key, at: f.time, count: n)
                    p.fill(f)
                    if tookOwnCover {
                        reclaimedOwnCover = true
                        let r = GroundPages.rect(w.key)
                        let seen = p.look((r.west + r.east) / 2, (r.north + r.south) / 2, level: Int(w.key.level))
                        #expect(
                            seen?.key == w.key && seen?.shown == 1,
                            "page \(w.key) reclaiming its own coarse cover must appear immediately (shown=\(seen?.shown ?? -1)) instead of fading from z6"
                        )
                    }
                } else {
                    p.fill(f)
                }
            } else {
                p.fill(f)
            }
            for (idx, q) in places.enumerated() {
                if let seen = p.look(q.x, q.y, level: GroundPages.last) {
                    if seen.key.level > GroundPages.first { coveredPlace[idx] = true }
                    if coveredPlace[idx] {
                        #expect(seen.key.level > GroundPages.first, "covered place fell back to z6 at step \(n)")
                    }
                }
            }
            if p.wishes.isEmpty && !p.moving { break }
        }
        #expect(
            tookCover && hitFullWithLacking && reclaimedOwnCover,
            "test must exercise cover creation, full-pool soloCover, and own-cover reclamation (tookCover=\(tookCover), full=\(hitFullWithLacking), reclaimed=\(reclaimedOwnCover))"
        )
        #expect(
            p.lacking == 0 && p.bare == 0 && p.strain == 1.0,
            "exact layers==wanted pool must rest at strain 1 (lacking=\(p.lacking), bare=\(p.bare), strain=\(p.strain))"
        )

        // Also keep the multi-view transition check on a tight pool.
        let views = [
            (frames: 100, zoom: 14.5, pitch: 60.0, bearing: 0.0),
            (frames: 0, zoom: 16.5, pitch: 55.0, bearing: 120.0)
        ]
        let res = try #require(Self.fly(33, views), "full pool with coarse covers must rest")
        #expect(res.pages.lacking == 0 && res.pages.bare == 0 && res.pages.strain < 4)
    }

    /// An unavailable coarse cover (`lacks(cover) == true`) is not re-wished, `lacks` is queried at most once per unique cover, and unavailable covers never keep `isWaiting` true so the map can sleep.
    @Test func unavailableCoarseCoverLetsMapSleep() {
        let f = Self.frame(15.5, pitch: 55, bearing: 90, latitude: 46.9489, longitude: 7.4391, time: 100)
        var p = GroundPages(count: 33)
        // First verify coarse covers are wished when available.
        p.choose(f, sharp: 2, count: 1, bounds: Self.swiss, covers: true) { _ in (520, 560) }
        let coverKeys = Set(p.wishes.filter { p.isCoverWish($0.key) }.map(\.key))
        #expect(!coverKeys.isEmpty, "expected uncounted coarse covers on bare initial frame")
        // Mark ONLY the coarse covers unavailable (fine pages remain available so the cover loop actually runs and hits `!lacks(a)`).
        var lacksCalls: [TileKey: Int] = [:]
        p.choose(f, sharp: 2, count: 2, bounds: Self.swiss, lacks: { k in
            lacksCalls[k, default: 0] += 1
            return coverKeys.contains(k)
        }, covers: true) { _ in (520, 560) }
        #expect(p.wishes.allSatisfy { !coverKeys.contains($0.key) }, "unavailable coarse covers must not be re-wished")
        #expect(
            coverKeys.allSatisfy { (lacksCalls[$0] ?? 0) == 1 },
            "lacks(a) must be called once per unique cover candidate, got \(coverKeys.map { ($0, lacksCalls[$0] ?? 0) })"
        )
        // Now mark all wishes unavailable too: covers stay absent and `isWaiting` must be false.
        p.choose(f, sharp: 2, count: 3, bounds: Self.swiss, lacks: { _ in true }, covers: true) { _ in (520, 560) }
        #expect(p.wishes.allSatisfy { !p.isCoverWish($0.key) }, "unavailable coarse covers must not be re-wished")
        #expect(!p.isWaiting, "unavailable coarse covers must never keep the map awake")
    }

    /// A coarse cover holding a lost sibling must NOT be reclaimed by `soloCover` when another sibling under the same cover arrives.
    @Test func soloCoverDoesNotEvictCoverUsedByLostSibling() throws {
        let f = Self.frame(15.5, pitch: 55, bearing: 90, latitude: 46.9489, longitude: 7.4391, time: 100)
        // Measure exact wanted count so `wanted == layers.count` (strain stays 1.0) while every layer is occupied on frame 2.
        var probe = GroundPages(count: 60)
        probe.choose(f, sharp: 2, count: 1, bounds: Self.swiss, covers: true, coverFloor: 14) { _ in (0, 0) }
        var p = GroundPages(count: probe.wanted)
        p.choose(f, sharp: 2, count: 1, bounds: Self.swiss, covers: true, coverFloor: 14) { _ in (0, 0) }
        #expect(p.wanted == probe.wanted && p.strain == 1.0)

        let wantedFine = p.wishes.filter { !p.isCoverWish($0.key) && $0.key.level > 14 }.map(\.key)
        let coverWishes = p.wishes.filter { p.isCoverWish($0.key) }.map(\.key)
        // Pick a z14 cover with >= 2 descendants at level >= cover+2 so `stead(for: lostSibling)` sees the cover (`born != nil`) and returns nil, removing `lostSibling` from `missing`.
        let coverKey = try #require(coverWishes.first { c in
            wantedFine.count(where: { $0.level >= c.level + 2 && GroundPages.parent(
                $0,
                up: Int($0.level) - Int(c.level)
            ) == c }) >= 2
        })
        let siblings = wantedFine.filter { $0.level >= coverKey.level + 2 && GroundPages.parent(
            $0,
            up: Int($0.level) - Int(coverKey.level)
        ) == coverKey }
        let readySibling = siblings[0], lostSibling = siblings[1]
        let otherWanted = p.wishes.filter { !p.isCoverWish($0.key) && $0.key != readySibling && $0.key != lostSibling }
            .map(\.key)
        // A second cover held by one fading page fills the last layer so zero free/idle layers exist while `wanted == layers.count`.
        let cover2 = try #require(coverWishes.first { c in
            c != coverKey && otherWanted.contains(where: { $0.level > c.level && GroundPages.parent(
                $0,
                up: Int($0.level) - Int(c.level)
            ) == c })
        })
        let fadingPage = try #require(otherWanted.first { $0.level > cover2.level && GroundPages.parent(
            $0,
            up: Int($0.level) - Int(cover2.level)
        ) == cover2 })

        try #require(p.take(coverKey, count: 1) != nil)
        p.made(coverKey, at: 0, count: 1)
        try #require(p.take(cover2, count: 1) != nil)
        p.made(cover2, at: 0, count: 1)
        for k in otherWanted {
            try #require(p.take(k, count: 1) != nil)
            p.made(k, at: k == fadingPage ? 99.9 : 0, count: 1)
        }
        #expect(p.layers.allSatisfy { $0 != nil }, "pool must be completely full")

        // Frame 2: lostSibling lacks (lives off coverKey and is removed from `missing`), while readySibling is available.
        p
            .choose(f, sharp: 2, count: 2, bounds: Self.swiss, lacks: { $0 == lostSibling }, covers: true,
                    coverFloor: 14)
            { _ in (
                0,
                0
            ) }
        #expect(p.has(coverKey))
        #expect(
            !p.wishes.contains(where: { $0.key == readySibling }),
            "choose must not keep readySibling reclaimable via soloCover while lostSibling relies on coverKey"
        )
        let reclaimed = p.take(readySibling, count: 2)
        #expect(
            reclaimed == nil && p.has(coverKey),
            "readySibling must not evict shared coarse cover while lostSibling still relies on it"
        )
    }

    /// Coarse covers are skipped when `covers: false` (sight active or Low Data Mode), and switching dark/light keeps existing covers while loading (never flashing z6) then drops old-look covers once the new look finishes.
    @Test func coarseCoversRespectDisabledFlagAndLookSwitch() throws {
        let f = Self.frame(15.5, pitch: 55, bearing: 90, latitude: 46.9489, longitude: 7.4391, time: 100)
        var disabled = GroundPages(count: 45)
        disabled.choose(f, sharp: 2, count: 1, bounds: Self.swiss, covers: false) { _ in (520, 560) }
        #expect(disabled.wishes.allSatisfy { !disabled.isCoverWish($0.key) })

        // Load a coarse cover in light look (2), then switch to dark look (3): cover stays while dark loads (no drop to z6), and is freed once all dark wanted pages arrive (`isMixed`).
        var p = GroundPages(count: 45)
        p.show(2, coarse: (17, 2))
        p.choose(f, sharp: 2, count: 1, bounds: Self.swiss, covers: true) { _ in (520, 560) }
        let coverKey = try #require(p.wishes.first { p.isCoverWish($0.key) }?.key)
        try #require(p.take(coverKey, count: 1) != nil)
        p.made(coverKey, at: 100, count: 1)
        #expect(p.has(coverKey))
        p.show(5, coarse: (17, 3))
        #expect(
            p.has(coverKey),
            "switching light/dark must keep existing covers until the new look arrives so the ground never drops to z6"
        )
        for n in 2 ... 200 {
            p.choose(f, sharp: 2, count: n, bounds: Self.swiss, covers: true) { _ in (520, 560) }
            guard let w = p.wishes.first else { break }
            if p.take(w.key, count: n) != nil { p.made(w.key, at: 100, count: n) }
        }
        #expect(
            !p.has(coverKey),
            "once the new look finishes, isMixed must drop old-look covers so they can never flash later"
        )
    }

    /// Vector maps pass `coverFloor: 14`: bare `z15..z17` pages are covered by `z14` covers (reusing the `z14` vector tile) with zero `< z14` cover requests.
    @Test func vectorCoverFloorReusesZ14WithoutCoarserDownloads() {
        let f = Self.frame(15.5, pitch: 55, bearing: 15, latitude: 47.3779, longitude: 8.5402, time: 100)
        var p = GroundPages(count: 45)
        p.choose(f, sharp: 2, count: 1, bounds: Self.swiss, covers: true, coverFloor: 14) { _ in (0, 0) }
        #expect(
            p.wishes.contains { !p.isCoverWish($0.key) && ($0.key.level == 15 || $0.key.level == 16) },
            "view must contain bare z15/z16 pages"
        )
        let covers = p.wishes.filter { p.isCoverWish($0.key) }
        #expect(!covers.isEmpty, "expected z14 coarse covers for bare z15..z17 pages")
        #expect(
            covers.allSatisfy { $0.key.level >= 14 },
            "vector coverFloor 14 must never request throwaway < z14 cover tiles: \(covers.map(\.key))"
        )
        // Make ONLY the z6 root + z14 coarse covers: every z15..z17 page must now be covered (`bare == 0`).
        for n in 1 ... (covers.count + 2) {
            p.choose(f, sharp: 2, count: n, bounds: Self.swiss, covers: true, coverFloor: 14) { _ in (0, 0) }
            guard let w = p.wishes.first, p.isCoverWish(w.key) || w.key.level == GroundPages.first else { break }
            if p.take(w.key, count: n) != nil { p.made(w.key, at: 100, count: n) }
        }
        p.choose(f, sharp: 2, count: 20, bounds: Self.swiss, covers: true, coverFloor: 14) { _ in (0, 0) }
        #expect(
            p.bare == 0,
            "z14 covers alone must cover all z15..z17 pages without downloading z12/z13 tiles (bare=\(p.bare))"
        )
    }

    /// Zooming out from a settled town (`z15.5`) to `z12` and back to `z15.5` covers bare ground via coarse covers in both directions and rests with identical pages & strain.
    @Test func zoomOutToZ12AndBackIsCoveredQuickly() {
        let town = Self.frame(15.5, pitch: 55, bearing: 90, latitude: 46.9489, longitude: 7.4391, time: 100)
        let wide = Self.frame(12.0, pitch: 55, bearing: 90, latitude: 46.9489, longitude: 7.4391, time: 200)
        let back = Self.frame(15.5, pitch: 55, bearing: 90, latitude: 46.9489, longitude: 7.4391, time: 300)
        func run(covers: Bool)
            -> (bareOut: Int, bareBack: Int, strainOut: Double, wantedOut: Int, strainBack: Double, wantedBack: Int)
        {
            var p = GroundPages(count: 45), n = 0
            // 1. Settle at z15.5
            for _ in 1 ... 120 {
                n += 1
                p.choose(town, sharp: 2, count: n, bounds: Self.swiss, covers: covers, coverFloor: 14) { _ in (0, 0) }
                if let w = p.wishes.first, p.take(w.key, count: n) != nil { p.made(w.key, at: 100, count: n) }
                p.fill(town)
                if p.wishes.isEmpty && !p.moving { break }
            }
            // 2. Zoom out to z12
            var bareOut = 0
            for _ in 1 ... 120 {
                n += 1
                p.choose(wide, sharp: 2, count: n, bounds: Self.swiss, covers: covers, coverFloor: 14) { _ in (0, 0) }
                if p.bare > 0 { bareOut += 1 }
                if let w = p.wishes.first, p.take(w.key, count: n) != nil { p.made(w.key, at: 200, count: n) }
                p.fill(wide)
                if p.wishes.isEmpty && !p.moving { break }
            }
            let strainOut = p.strain, wantedOut = p.wanted
            // 3. Zoom back in to z15.5
            var bareBack = 0
            for _ in 1 ... 120 {
                n += 1
                p.choose(back, sharp: 2, count: n, bounds: Self.swiss, covers: covers, coverFloor: 14) { _ in (0, 0) }
                if p.bare > 0 { bareBack += 1 }
                if let w = p.wishes.first, p.take(w.key, count: n) != nil { p.made(w.key, at: 300, count: n) }
                p.fill(back)
                if p.wishes.isEmpty && !p.moving { break }
            }
            return (bareOut, bareBack, strainOut, wantedOut, p.strain, p.wanted)
        }
        let withC = run(covers: true), withoutC = run(covers: false)
        #expect(
            withC.bareOut * 2 < withoutC.bareOut,
            "zooming out to z12 must clear bare ground >2x faster with coarse covers (with=\(withC.bareOut) vs without=\(withoutC.bareOut))"
        )
        #expect(
            withC.bareBack <= withoutC.bareBack && withC.bareBack <= 6,
            "zooming back in to z15.5 must clear bare ground promptly (with=\(withC.bareBack) vs without=\(withoutC.bareBack))"
        )
        #expect(
            withC.strainOut == withoutC.strainOut && withC.wantedOut == withoutC.wantedOut,
            "z12 resting strain/wanted must match"
        )
        #expect(
            withC.strainBack == withoutC.strainBack && withC.wantedBack == withoutC.wantedBack,
            "z15.5 resting strain/wanted must match"
        )
    }

    /// Resting `wanted`, `strain`, and every visible page are identical with and without coarse covers across Zürich, Bern, and Lauterbrunnen at 50° and 60° on both 33-layer (48 MB) and 45-layer (64 MB) pools.
    @Test(arguments: [
        (33, 50.0, 47.3779, 8.5402, 15.5, 15.0), (33, 60.0, 47.3779, 8.5402, 15.5, 15.0),
        (33, 50.0, 46.9489, 7.4391, 15.5, 90.0), (33, 60.0, 46.9489, 7.4391, 15.5, 90.0),
        (33, 50.0, 46.5935, 7.9091, 14.2, 180.0), (33, 60.0, 46.5935, 7.9091, 14.2, 180.0),
        (45, 50.0, 46.9489, 7.4391, 15.5, 90.0), (45, 60.0, 46.5935, 7.9091, 14.2, 180.0),
    ]) func coarseCoversKeepPoolUnchangedAt50And60Degrees(
        _ layers: Int,
        _ pitch: Double,
        _ lat: Double,
        _ lon: Double,
        _ zoom: Double,
        _ bearing: Double
    ) {
        let f = Self.frame(zoom, pitch: pitch, bearing: bearing, latitude: lat, longitude: lon, time: 100)
        func run(covers: Bool) -> (pages: GroundPages, last: Int) {
            var p = GroundPages(count: layers), last = 0
            for n in 1 ... 300 {
                last = n
                p.choose(f, sharp: 2, count: n, bounds: Self.swiss, covers: covers, coverFloor: 14) { _ in (0, 0) }
                if let w = p.wishes.first, p.take(w.key, count: n) != nil { p.made(w.key, at: 0, count: n) }
                p.fill(f)
                if p.wishes.isEmpty && !p.moving { break }
            }
            return (p, last)
        }
        let withC = run(covers: true), withoutC = run(covers: false)
        #expect(withC.pages.lacking == 0 && withoutC.pages.lacking == 0)
        #expect(
            withC.pages.strain == withoutC.pages.strain && withC.pages.wanted == withoutC.pages.wanted,
            "wanted/strain changed: (\(withC.pages.wanted),\(withC.pages.strain)) vs (\(withoutC.pages.wanted),\(withoutC.pages.strain))"
        )
        for q in Self.places(f) {
            #expect(withC.pages.look(q.x, q.y, level: GroundPages.last)?.key == withoutC.pages.look(
                q.x,
                q.y,
                level: GroundPages.last
            )?.key)
        }
    }

    /// Stale page heights (`old.version != store.version`) refresh by `heightPrepBudget` beyond 8/frame while keeping `Self.looks = 8` as a guaranteed per-frame floor.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func staleHeightsRefreshWithinBudgetBeyondFixedEight() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-b1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let tileData = LandTests.tile(4, low: 500, high: 560) { _, _ in 530 }
        let store = LandStore()
        func addLand(_ k: TileKey) async throws {
            let blob = try LandMesh(QuantizedMesh(tileData), k).blob()
            store.put(k, blob, gpu, now: { 1 }) {}
            for _ in 0 ..< 400 where store.slots[k]?.sheet == nil { try await Task.sleep(for: .milliseconds(2)) }
            #expect(store.slots[k]?.sheet != nil)
        }
        try await addLand(LandGrid.key(6, bern))

        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.heightPrepBudget = 1.0

        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(bern)
        func step(_ time: Double) async throws {
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(
                WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: time),
                ctx,
                store,
                isBusy: false
            )
            cmd.commit(); await cmd.completed()
        }

        // Prime cached heights for > 16 visible pages so all entries have `old != nil`.
        for i in 0 ..< 3 { try await step(1.0 + Double(i)) }
        #expect(picture.pages.wanted > GroundPicture.looks * 2 && picture.knownLandVersion == store.version)

        // Bump `store.version` so every cached height becomes stale: 1 single frame with generous budget must refresh all of them (old 8/frame cap took 3+ frames).
        try await addLand(LandGrid.key(7, bern))
        try await step(10.0)
        #expect(
            picture.knownLandVersion == store.version,
            "stale height refresh must burst within heightPrepBudget instead of stopping at 8/frame (known=\(String(describing: picture.knownLandVersion)), ver=\(store.version), wanted=\(picture.pages.wanted))"
        )

        // With `heightPrepBudget = 0`, the `Self.looks = 8` floor must still guarantee completion in bounded frames without livelock.
        try await addLand(LandGrid.key(8, bern))
        picture.heightPrepBudget = 0
        for i in 0 ..< 30 {
            try await step(20.0 + Double(i) * 0.05)
            if picture.knownLandVersion == store.version { break }
        }
        #expect(
            picture.knownLandVersion == store.version,
            "guaranteed 8/frame stale floor must resolve even with heightPrepBudget == 0"
        )
        feed.rest()
    }

    /// Pages copied before the 3D world is visible (`!world.isSeen`) start opaque and use the larger pre-show batch (always >= 1 under budget), while pages copied when visible (`world.isSeen`, including after a #470 far jump) still respect `batchLimit` and fade in smoothly.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func preShowCopiesOpaqueAndLargerBatchWhileSeenStillFades() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-b2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let store = LandStore()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 30, bearing: 90, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(bern)
        let styleHashes = await GroundMaker.resolvedStyleHashes()

        func makeReadyPicture(isSeen: Bool, copyBudget: Double = 1.0) async throws -> (GroundPicture, WorldContext) {
            let subFeed = TileFeed(folder: folder.appending(path: UUID().uuidString), fetch: { _ in (minimalPbf, 200) })
            let ctx = WorldContext(gpu: gpu, feed: subFeed)
            ctx.isSeen = isSeen
            let picture = GroundPicture(memory: 64 << 20)
            try await picture.build(gpu)
            picture.configure(styleHashes: styleHashes)
            picture.copyPrepBudget = copyBudget
            let frame = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 1.0)
            for _ in 0 ..< 250 where picture.took.count < GroundPicture.maxBatch {
                subFeed.deliver()
                let cmd = try #require(queue.makeCommandBuffer())
                gpu.ring.begin(cmd)
                _ = picture.prepare(frame, ctx, store, isBusy: false)
                cmd.commit(); await cmd.completed()
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(picture.took.count >= GroundPicture.maxBatch && picture.pages.strain == 1)
            return (picture, ctx)
        }

        // 1. Hidden (`!world.isSeen`, blend == 0): copies up to `maxBatch` (6), does not distort `batchLimit`, and starts opaque (no 0.25 s fade).
        let (hiddenPic, hiddenCtx) = try await makeReadyPicture(isSeen: false)
        let f10 = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 10.0)
        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        _ = hiddenPic.prepare(f10, hiddenCtx, store, isBusy: false)
        hiddenPic.before(cmd1, f10, hiddenCtx)
        cmd1.commit(); await cmd1.completed()
        #expect(
            hiddenPic.lastCopied == GroundPicture.maxBatch,
            "pre-show frame must copy up to maxBatch (\(GroundPicture.maxBatch), got \(hiddenPic.lastCopied))"
        )
        #expect(hiddenPic.batchLimit == GroundPicture.startBatch)
        // Next frame at same timestamp `t = 10.0`: copied pages must already be opaque (`moving == false`).
        let cmd1b = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1b)
        _ = hiddenPic.prepare(f10, hiddenCtx, store, isBusy: false)
        cmd1b.commit(); await cmd1b.completed()
        #expect(
            !hiddenPic.pages.moving,
            "pages laid while nothing of the world is visible must start opaque without fading"
        )
        let bornLayers = hiddenPic.pages.layers.compactMap { $0 }.filter { $0.born != nil }
        #expect(bornLayers.count == GroundPicture.maxBatch && bornLayers
            .allSatisfy { f10.time - $0.born! >= GroundPages.fade })

        // 2. Hidden with `copyPrepBudget == 0`: must still let at least 1 page through.
        let (zeroPic, zeroCtx) = try await makeReadyPicture(isSeen: false, copyBudget: 0)
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        _ = zeroPic.prepare(f10, zeroCtx, store, isBusy: false)
        zeroPic.before(cmd2, f10, zeroCtx)
        cmd2.commit(); await cmd2.completed()
        #expect(zeroPic.lastCopied == 1, "copy budget must always let 1 page through")

        // 3. Visible (`world.isSeen == true`, e.g., after 3D is shown or during a #470 far jump): must respect `batchLimit` (`startBatch = 2`) and fade in smoothly.
        let (seenPic, seenCtx) = try await makeReadyPicture(isSeen: true)
        let f20 = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 20.0)
        let cmd3 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd3)
        _ = seenPic.prepare(f20, seenCtx, store, isBusy: false)
        seenPic.before(cmd3, f20, seenCtx)
        cmd3.commit(); await cmd3.completed()
        #expect(
            seenPic.lastCopied == GroundPicture.startBatch,
            "visible world must stay on adaptive batchLimit (got \(seenPic.lastCopied))"
        )
        let f20b = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 20.05)
        let cmd3b = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd3b)
        _ = seenPic.prepare(f20b, seenCtx, store, isBusy: false)
        cmd3b.commit(); await cmd3b.completed()
        let seenBorn = seenPic.pages.layers.compactMap { $0 }.filter { $0.born != nil }
        #expect(
            seenPic.pages.moving && seenBorn.count == GroundPicture.startBatch && seenBorn
                .allSatisfy { f20b.time - $0.born! < GroundPages.fade },
            "pages laid while world is visible (blend > 0, e.g. #470 far jump) must fade in and not pop opaque"
        )

        // 4. Already-lowered `batchLimit` (below `startBatch`, e.g., after slow GPU/light-quality frames) must be respected even when `!world.isSeen`.
        let (lowPic, lowCtx) = try await makeReadyPicture(isSeen: true)
        lowCtx.quality = Budget.Quality(isLight: true)
        let f21 = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 21.0)
        let cmd4a = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd4a)
        let frame4a = gpu.ring.frame
        _ = lowPic.prepare(f21, lowCtx, store, isBusy: false)
        lowPic.before(cmd4a, f21, lowCtx)
        cmd4a.commit(); await cmd4a.completed()
        for _ in 0 ..< 200 where gpu.ring.finished < frame4a { try await Task.sleep(for: .milliseconds(2)) }
        #expect(lowPic.lastCopied == GroundPicture.startBatch)
        let cmd4b = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd4b)
        _ = lowPic.prepare(
            WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 21.1),
            lowCtx,
            store,
            isBusy: false
        )
        cmd4b.commit(); await cmd4b.completed()
        #expect(
            lowPic.batchLimit == GroundPicture.minBatch,
            "light quality copy frame must lower batchLimit to minBatch (got \(lowPic.batchLimit))"
        )

        // Switch back to hidden (`!isSeen`) with normal quality and a fresh look so pages are re-rendered: must keep lowered `batchLimit` (`1`), not burst to `maxBatch` (`6`).
        lowCtx.isSeen = false
        lowCtx.quality = Budget.Quality()
        lowCtx.look = .dark
        let tookBefore = lowPic.took.count
        for _ in 0 ..< 250 where lowPic.took.count < tookBefore + GroundPicture.maxBatch {
            lowCtx.feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = lowPic.prepare(
                WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 22.0),
                lowCtx,
                store,
                isBusy: false
            )
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(5))
        }
        let cmd4c = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd4c)
        let f23 = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 23.0)
        _ = lowPic.prepare(f23, lowCtx, store, isBusy: false)
        lowPic.before(cmd4c, f23, lowCtx)
        cmd4c.commit(); await cmd4c.completed()
        #expect(
            lowPic.lastCopied == GroundPicture.minBatch,
            "hidden pre-show batch must respect already-lowered batchLimit (got \(lowPic.lastCopied))"
        )
        for ctx in [hiddenCtx, zeroCtx, seenCtx, lowCtx] { ctx.feed.rest() }
    }

    /// When `world.isSeen` flips from `false` to `true` between `GroundPicture.prepare` and `before` (as in `WorldRenderer.draw` on the first visible frame), `before` must check the live `world.isSeen`: pages must fade in rather than popping opaque, and the copy must steer `batchLimit`.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func groundPictureChecksIsSeenInBeforeWhenVisibilityFlipsAfterPrepare() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-flip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let feed = TileFeed(folder: folder, fetch: { _ in (minimalPbf, 200) })
        let store = LandStore()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 30, bearing: 90, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(bern)
        let ctx = WorldContext(gpu: gpu, feed: feed)
        ctx.isSeen = false
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.copyPrepBudget = 1.0

        let f1 = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 1.0)
        for _ in 0 ..< 250 where picture.took.count < GroundPicture.startBatch {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(f1, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(picture.took.count >= GroundPicture.startBatch)

        // `prepare` sees `isSeen == false`, then `WorldRenderer` transitions `blend` > 0 (`isSeen = true`) BEFORE `before` runs.
        ctx.quality = Budget.Quality(isLight: true)
        let f10 = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 10.0)
        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        _ = picture.prepare(f10, ctx, store, isBusy: false)
        ctx.isSeen = true
        picture.before(cmd1, f10, ctx)
        cmd1.commit(); await cmd1.completed()
        #expect(picture.lastCopied > 0)

        // Pages copied on the first visible frame must fade in (`born == f10.time`, `moving == true`), AND `pendingBatch` must adapt `batchLimit` once GPU finishes.
        let f10b = WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 10.05)
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        _ = picture.prepare(f10b, ctx, store, isBusy: false)
        cmd2.commit(); await cmd2.completed()
        let born = picture.pages.layers.compactMap { $0 }.filter { $0.born != nil }
        #expect(
            picture.pages.moving && !born.isEmpty && born.allSatisfy { f10b.time - $0.born! < GroundPages.fade },
            "pages copied when isSeen turned true before `before` must fade in, not pop opaque"
        )
        #expect(
            picture.batchLimit == GroundPicture.minBatch,
            "visible copy pass must be tracked by pendingBatch/batchLimit (got \(picture.batchLimit))"
        )
        feed.rest()
    }
}
