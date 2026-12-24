// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The pool of pages of the ground's picture: which are wanted, which layer they get, and that every place finds the best there is.
@MainActor struct GroundPagesTests {
    static let swiss = MercatorRect(west: LocalFrame.x(5.96), north: LocalFrame.y(47.81), east: LocalFrame.x(10.49), south: LocalFrame.y(45.82))

    static func frame(_ zoom: Double, pitch: Double = 60, bearing: Double = 20, latitude: Double = 46.95, longitude: Double = 7.45, time: Double = 100) -> WorldFrame {
        let at = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return WorldFrame(MapCamera(middle: at, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874)), anchor: LocalFrame(at), shift: 0, rise: 1, scale: 3, time: time)
    }
    static func choose(_ p: inout GroundPages, _ f: WorldFrame, _ count: Int, sharp: Double = 2) { p.choose(f, sharp: sharp, count: count, bounds: swiss) { _ in (0, 0) }; p.fill(f) }

    /// Places of the ground all over the screen: on Mercator's map, and metres from the eye.
    static func places(_ f: WorldFrame) -> [(x: Double, y: Double, away: Double)] {
        var out: [(Double, Double, Double)] = []
        for i in 0..<12 { for j in 0..<24 {
            guard let hit = f.meet(CGPoint(x: 5 + Double(i) * 35, y: 5 + Double(j) * 37), reach: 400_000, land: { _ in 0 }) else { continue }
            let x = LocalFrame.x(hit.place.longitude), y = LocalFrame.y(hit.place.latitude)
            if x > swiss.west, x < swiss.east, y > swiss.north, y < swiss.south { out.append((x, y, simd_length(f.metres(hit.place, height: 0) - f.eye))) }
        } }
        return out
    }

    /// Once all pages are there, each place has one that is sharp enough, by the way the shader looks for it.
    @Test(arguments: [9.6, 12.5, 14.0, 16.0, 18.0]) func everyPlaceIsSharp(_ zoom: Double) {
        let f = Self.frame(zoom)
        var p = GroundPages(count: 200)
        for n in 1...200 {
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
        for n in 1...60 {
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
        MapCamera(middle: .init(latitude: 46.948, longitude: 7.447 + points / (512 * pow(2, zoom)) * 360), zoom: zoom, pitch: 50, bearing: bearing, size: CGSize(width: 402, height: 874))
    }
    /// The seconds after which the world comes, asked ten times in each; nil: not within a minute.
    private static func comes(_ camera: (Double) -> MapCamera = { _ in view() }, isReady: (Double) -> Bool = { _ in false }, isBare: (Double) -> Bool = { _ in false },
                              isLoading: (Double) -> Bool = { _ in true }) -> Double? {
        var e = WorldEntry()
        return (0...600).lazy.map { Double($0) / 10 }.first { e.isTime(100 + $0, camera($0), isReady: isReady($0), isBare: isBare($0), isLoading: isLoading($0)) }
    }

    /// The photos of the flat map are whole when the world takes its place: it waits until it has at least a coarse picture everywhere, but not for what
    /// does not come.
    @Test func theWorldDoesNotComeBare() throws {
        #expect(Self.comes(isReady: { $0 >= 0.5 }) == 0.5)
        #expect(try abs(#require(Self.comes()) - 5) < 0.2, "coarse everywhere")
        #expect(Self.comes(isBare: { $0 < 12 }) == 12)
        #expect(try abs(#require(Self.comes(isBare: { _ in true })) - 20) < 0.2, "not for ever")
        #expect(try abs(#require(Self.comes(isBare: { _ in true }, isLoading: { _ in false })) - 5) < 0.2, "without a network")
        #expect(Self.comes(isBare: { $0 < 8 }, isLoading: { Int($0 * 10) % 8 == 0 }) == 8, "between a tile and the page made of it nothing is loaded")
    }

    /// Who moves the flat map on meanwhile gets the world with the pictures of where they are then.
    @Test func theWorldWaitsForTheViewAsItIsNow() throws {
        let bare: (Double) -> Bool = { _ in true }
        for there in [Self.view(300), Self.view(zoom: 16.5), Self.view(zoom: 13.5), Self.view(bearing: 90)] {
            #expect(try abs(#require(Self.comes({ $0 < 19 ? Self.view() : there }, isBare: bare)) - 39) < 0.2, "not a second after the move")
            #expect(Self.comes({ $0 < 19 ? Self.view() : there }, isBare: { $0 < 22 }) == 22)
            // (in the first frame there nothing is asked for yet)
            #expect(Self.comes({ $0 < 8 ? Self.view() : there }, isBare: { $0 < 10 }, isLoading: { !(8..<8.5 ~= $0) }) == 10)
        }
        // (a hand that trembles, and north is north on both sides)
        #expect(try abs(#require(Self.comes({ Self.view(($0 * 10).truncatingRemainder(dividingBy: 2) * 40) }, isBare: bare)) - 20) < 0.2)
        #expect(try abs(#require(Self.comes({ Self.view(bearing: $0 < 9 ? 359 : 1) }, isBare: bare)) - 20) < 0.2)
        // Along with a train, all the time somewhere else: with a coarse picture everywhere it comes as ever.
        #expect(try abs(#require(Self.comes({ Self.view($0 * 100) })) - 5) < 0.2)
    }

    /// The map is laid over, more is wanted than there is room for, and all becomes coarser at once. A page takes a moment to make: the finer ones that are seen until then stay,
    /// and nothing that was a picture a frame ago is a blur now.
    @Test(arguments: [(24, 16.0), (30, 17.0), (34, 17.0)]) func whatIsSeenStays(_ layers: Int, _ zoom: Double) {
        var p = GroundPages(count: layers), making: [(key: TileKey, ready: Int)] = [], seen: [(x: Double, y: Double, away: Double, level: Int)] = [], lost = 0
        for n in 1...600 {
            let f = Self.frame(zoom, pitch: min(60, max(0, Double(n - 300))), bearing: 80, time: 100 + Double(n) / 60)
            p.choose(f, sharp: 2, count: n, bounds: Self.swiss) { _ in (0, 50) }
            if let i = making.firstIndex(where: { $0.ready <= n }) {
                let k = making.remove(at: i).key
                if p.wishes.contains(where: { $0.key == k }), p.take(k, count: n) != nil { p.made(k, at: f.time, count: n) }
            }
            for w in p.wishes where making.count < 6 && !p.has(w.key) && !making.contains(where: { $0.key == w.key }) { making.append((w.key, n + 6)) }
            p.fill(f)
            guard n > 330, n < 400 else { continue }
            func level(_ x: Double, _ y: Double, _ away: Double) -> (is: Int, wanted: Int) {
                let wanted = min(GroundPages.last, Int(log2(p.near / away).rounded(.up)))
                return (p.look(x, y, level: wanted + 1).map { Int($0.key.level) } ?? 0, wanted)
            }
            lost += seen.count { let l = level($0.x, $0.y, $0.away); return l.is < l.wanted - 3 && l.is < $0.level }
            seen = Self.places(f).enumerated().filter { $0.offset % 3 == 0 }.map { ($1.x, $1.y, $1.away, level($1.x, $1.y, $1.away).is) }
        }
        #expect(lost == 0)
        #expect(p.strain > 1, "there was too much")
        #expect(p.wishes.isEmpty && p.lacking == 0, "in the end all is there")
    }

    /// Views one after the other, so many frames each, the last one until nothing more happens: six pages are asked for at a time, each is ready six frames later.
    /// - Parameter never: those that cannot be had
    /// - Returns: the pages as they are then, and all that were made; nil: it never comes to rest
    private static func fly(_ layers: Int, _ views: [(frames: Int, zoom: Double, pitch: Double, bearing: Double)], never: (TileKey) -> Bool = { _ in false }) -> (pages: GroundPages, frame: WorldFrame, made: [TileKey])? {
        var p = GroundPages(count: layers), making: [(key: TileKey, ready: Int)] = [], made: [TileKey] = [], n = 0
        for (i, v) in views.enumerated() {
            var quiet = 0
            for _ in 0..<(i == views.count - 1 ? 3000 : v.frames) {
                n += 1
                let f = frame(v.zoom, pitch: v.pitch, bearing: v.bearing, time: 100 + Double(n) / 60)
                p.choose(f, sharp: 2, count: n, bounds: swiss) { _ in (0, 50) }
                making.removeAll { m in !p.wishes.contains { $0.key == m.key } }
                for w in p.wishes where making.count < 6 && !never(w.key) && !making.contains(where: { $0.key == w.key }) { making.append((w.key, n + 6)) }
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
        (33, [(frames: 120, zoom: 13.0, pitch: 50.0, bearing: 300.0), (frames: 0, zoom: 17.5, pitch: 60.0, bearing: 200.0)]),
        (33, [(frames: 160, zoom: 12.5, pitch: 20.0, bearing: 200.0), (frames: 0, zoom: 15.0, pitch: 60.0, bearing: 20.0)]),
        (17, [(frames: 100, zoom: 14.5, pitch: 60.0, bearing: 0.0), (frames: 0, zoom: 18.5, pitch: 50.0, bearing: 80.0)]),
    ]) func aFullPoolIsNotStuck(_ layers: Int, _ views: [(frames: Int, zoom: Double, pitch: Double, bearing: Double)]) throws {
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
        for n in 1...400 {
            p.choose(f, sharp: 2, count: 100_000 + n, bounds: Self.swiss) { _ in (0, 50) }
            if n > 200 { strains.insert(p.strain) }
        }
        #expect(strains.count == 1 && p.lacking == 0, "\(strains.sorted())")
        // Somewhere else it may be as sharp as there is room for again.
        f = Self.frame(9.6, pitch: 0, time: 1000)
        for n in 1...400 {
            p.choose(f, sharp: 2, count: 200_000 + n, bounds: Self.swiss) { _ in (0, 50) }
            if let w = p.wishes.first, p.take(w.key, count: 200_000 + n) != nil { p.made(w.key, at: 0) }
        }
        #expect(p.strain == 1)
    }

    /// One picture cannot be had: its place gets one that is a little coarser, and not a hole down to the coarsest there is. It costs nothing where all of them come.
    @Test(arguments: [15.5, 16.5, 17.5]) func whatCannotBeHadLeavesNoHole(_ zoom: Double) throws {
        let x = LocalFrame.x(7.45), y = LocalFrame.y(46.95), view = [(frames: 0, zoom: zoom, pitch: 55.0, bearing: 80.0)]
        func isHere(_ k: TileKey) -> Bool { let n = Double(1 << Int(k.level)); return Int32(x * n) == k.x && Int32(y * n) == k.y }
        let all = try #require(Self.fly(45, view)), fine = try #require(all.pages.look(x, y, level: GroundPages.last)).key
        #expect(all.pages.lacking == 0 && all.made.count == all.pages.wanted, "nothing in vain")
        // (nor any finer one, if there were room for it)
        let some = try #require(Self.fly(45, view) { $0.level >= fine.level && isHere($0) }), got = try #require(some.pages.look(x, y, level: GroundPages.last)).key
        #expect(some.pages.lacking == 1 && some.pages.bare == 0)
        #expect(got.level < fine.level && got.level >= fine.level - 3, "\(got) in the place of \(fine)")
        #expect(Self.places(some.frame).allSatisfy { some.pages.look($0.x, $0.y, level: GroundPages.last) != nil })
    }

    /// The pool never grows. When more is wanted than fits, all of it gets a little less sharp until it does, and no page on the screen is thrown out.
    @Test func theMemoryIsFixed() {
        var p = GroundPages(count: 24)
        for n in 1...400 {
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
        for i in 0..<30 {
            let f = Self.frame(14.5, longitude: 7.45 + Double(i) * 0.01), places = Self.places(f)
            for _ in 0..<12 {
                n += 1
                p.choose(f, sharp: 2, count: n, bounds: Self.swiss) { _ in (0, 0) }
                let before = p.layers, w = p.wishes.first, layer = w.flatMap { p.take($0.key, count: n) }
                p.fill(f)
                guard let w, let layer else { continue }
                if before[layer] != nil { evicted += 1 }
                #expect(!p.table.contains { Int($0 & 0xff) == layer + 1 })
                #expect(places.allSatisfy { q in p.look(q.x, q.y, level: GroundPages.last).map { $0.layer != layer && p.layers[$0.layer]?.key == $0.key } ?? true })
                p.made(w.key, at: 0, count: n)
            }
        }
        #expect(evicted > 20)
    }

    /// Light, dark, satellite: what is there stays until its new picture has come, in its own layer; then nothing of the old look is left.
    @Test func anotherLookComesPageByPage() {
        let f = Self.frame(15), places = Self.places(f)
        var p = GroundPages(count: 40), n = 0
        func look(_ q: (x: Double, y: Double, away: Double)) -> TileKey? { p.look(q.x, q.y, level: GroundPages.last)?.key }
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
        let first = all(), fine = first.filter { $0.level >= 17 }
        #expect(!fine.isEmpty && fine.count < first.count && p.wishes.isEmpty)
        p.show(4, coarse: (17, 2))
        let again = all()
        #expect(Set(again) == Set(fine) && again.count == fine.count)
        // (light and dark concerns all of them)
        p.show(5, coarse: (17, 3))
        let dark = all()
        #expect(Set(dark) == Set(first))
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
        for i in 0..<40 {
            let f = Self.frame(15, longitude: 7.45 + Double(i) * 0.02, time: 100 + Double(i))
            for _ in 0..<40 {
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
        let w = p.wishes[p.lacking - 1] // (after it only what comes in the place of one that cannot be had)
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
}
