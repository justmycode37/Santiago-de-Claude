// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The flat map's names as they stand in the world.
struct WorldNamesTests {
    private static let folder = (ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../Santiago/Resources/Data")).appending(path: "Map")
    private static func style(_ name: String = "light") throws -> NameStyle { try NameStyle(Data(contentsOf: folder.appending(path: "ground-\(name).json"))) }

    // MARK: Made-up tiles and letters, as swisstopo's are packed

    private static func number(_ v: UInt64) -> [UInt8] { var v = v, out: [UInt8] = []; repeat { out.append(UInt8(v & 0x7f) | (v > 0x7f ? 0x80 : 0)); v >>= 7 } while v > 0; return out }
    private static func field(_ n: UInt64, _ b: [UInt8]) -> [UInt8] { number(n << 3 | 2) + number(UInt64(b.count)) + b }
    private static func whole(_ n: UInt64, _ v: Int) -> [UInt8] { number(n << 3) + number(UInt64(v)) }
    private static func zig(_ v: Int) -> UInt64 { UInt64(bitPattern: Int64(v << 1 ^ v >> 63)) }

    private struct Thing { var layer: String, points: [SIMD2<Int>], words: [String: String] }
    private static func tile(_ things: [Thing]) throws -> VectorTile { try VectorTile(packed(things), points: true) }
    private static func packed(_ things: [Thing]) -> Data {
        var out: [UInt8] = []
        for (name, list) in Dictionary(grouping: things, by: \.layer) {
            var keys: [String] = [], values: [String] = [], features: [UInt8] = []
            for t in list {
                var tags: [UInt8] = [], shape: [UInt8] = number(1 << 3 | 1), at = SIMD2(0, 0)
                for (k, v) in t.words {
                    if !keys.contains(k) { keys.append(k) }
                    if !values.contains(v) { values.append(v) }
                    tags += number(UInt64(keys.firstIndex(of: k)!)) + number(UInt64(values.firstIndex(of: v)!))
                }
                for (i, p) in t.points.enumerated() {
                    if i == 1 { shape += number(UInt64(t.points.count - 1) << 3 | 2) }
                    shape += number(zig(p.x - at.x)) + number(zig(p.y - at.y))
                    at = p
                }
                features += field(2, field(2, tags) + whole(3, t.points.count == 1 ? 1 : 2) + field(4, shape))
            }
            out += field(3, field(1, Array(name.utf8)) + features + keys.flatMap { field(3, Array($0.utf8)) }
                + values.flatMap { v in field(4, Double(v).map { whole(4, Int($0)) } ?? field(1, Array(v.utf8))) } + whole(5, 4096) + whole(15, 2))
        }
        return Data(out)
    }

    /// Letters that are full squares of 12 × 18 with room of 14.
    private static func letters(_ from: UInt32 = 0) -> Data {
        var stack = field(1, Array("Plain".utf8))
        for id in from..<from + 256 {
            var bits = [UInt8](repeating: 0, count: 18 * 24)
            for y in 0..<24 { for x in 0..<18 {
                // (as far from the edge as the middle of the pixel is, outwards positive)
                let dx = max(3 - Double(x) - 0.5, Double(x) + 0.5 - 15), dy = max(3 - Double(y) - 0.5, Double(y) + 0.5 - 21), d = dx > 0 && dy > 0 ? hypot(dx, dy) : max(dx, dy)
                bits[y * 18 + x] = UInt8(min(255, max(0, 192 - d * 31.875)))
            } }
            stack += field(3, whole(1, Int(id)) + (id == 32 ? [] : field(2, bits)) + whole(3, 12) + whole(4, 18) + number(5 << 3) + number(zig(1)) + number(6 << 3) + number(zig(-8)) + whole(7, 14))
        }
        return Data(field(1, stack))
    }

    private static let look = NameLook(font: "Plain", size: 24, ink: SIMD4(0, 0, 0, 1), halo: SIMD4(1, 1, 1, 1), haloWidth: 1, haloBlur: 0, spacing: 0, line: 1.25, width: 10)

    // MARK: The style

    @Test(arguments: ["light", "dark", "satellite"]) func everyNameOfTheFlatMapIsUnderstood(name: String) throws {
        let s = try Self.style(name)
        #expect(s.left.isEmpty, "\(s.left)")
        #expect(s.layers.count > 10 && s.names.isSuperset(of: ["place", "mountain_peak", "water_name"]))
        let order = s.layers.map(\.name)
        #expect(try #require(order.firstIndex(of: "place_city")) < #require(order.firstIndex(of: "place_other")))
        #expect(!order.contains("road_number"))
    }

    /// A summit is written as the flat map does: its name, and its height smaller under it.
    @Test func aSummitHasItsHeight() throws {
        let s = try Self.style(), t = try Self.tile([Thing(layer: "mountain_peak", points: [SIMD2(100, 100)], words: ["name:latin": "Schwarzmönch", "ele": "2648", "class": "peak", "rank": "1"])])
        let l = try #require(t.layers["mountain_peak"])
        let n = try #require(s.layers.lazy.filter { $0.from == "mountain_peak" }.compactMap { s.name($0, GroundStyle.Scene(zoom: 14, layer: l, feature: l.features[0])) }.first)
        #expect(n.text == "Schwarzmönch\n2648" && n.look.after == 0.75 && n.look.font.hasPrefix("Frutiger Neue") && n.look.size > 8 && n.look.ink.w > 0.5)
    }

    @Test func pointsAreReadOnlyWhereAskedFor() throws {
        let t = GroundStyleTests.tile()
        #expect(try VectorTile(t).layers["transportation"]?.features.count == 2)
        let l = try #require(VectorTile(t, points: true).layers["transportation"])
        #expect(l.features.count == 3 && l.features[2].kind == .point && l.points[l.lines[l.features[2].lines.lowerBound]].count == 1)
    }

    // MARK: Which names

    private static let valley = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
    private static func frame(zoom: Double, pitch: Double = 60, bearing: Double = 0) -> WorldFrame {
        WorldFrame(MapCamera(middle: valley, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874)), anchor: LocalFrame(valley), shift: 800)
    }

    @Test func inTheMiddleItIsTheMapsOwnZoom() {
        for pitch in [0.0, 30, 60] {
            let f = Self.frame(zoom: 14.3, pitch: pitch)
            #expect(abs(WorldNames.zoom(f, at: SIMD3(0, 0, 0)) - 14.3) < 0.01)
            #expect(pitch == 0 || WorldNames.zoom(f, at: SIMD3(0, 8000, 0)) < 14.3 - pitch / 60)
        }
    }

    @Test func farTilesAreCoarserAndThereAreFew() {
        for zoom in [9.0, 12, 14.3, 17] {
            for bearing in [0.0, 77, 200] {
                let f = Self.frame(zoom: zoom, bearing: bearing), t = WorldNames.tiles(f)
                #expect((1...WorldNames.most).contains(t.count))
                #expect(Set(t.map(\.key)).count == t.count)
                #expect(zip(t, t.dropFirst()).allSatisfy { $0.near <= $1.near && $0.key.level >= $1.key.level - 1 })
                #expect(t[0].key.level == UInt8(min(14, zoom.rounded(.down))) || abs(Double(t[0].key.level) - zoom) < 1.6, "\(zoom) \(t[0])")
                // what the eye looks at is among them
                let r = t.map { GroundPages.rect($0.key) }
                #expect(r.contains { f.anchor.x >= $0.west && f.anchor.x < $0.east && f.anchor.y >= $0.north && f.anchor.y < $0.south })
            }
        }
    }

    /// The tile round the valley, and a place in it so many metres from its middle.
    private static let key: TileKey = { let n = 16384.0, f = LocalFrame(valley); return TileKey(14, Int(f.x * n), Int(f.y * n)) }()
    private static func at(_ east: Double, _ north: Double) -> SIMD2<Int> {
        let f = LocalFrame(valley), r = GroundPages.rect(key), k = 4096 / r.width
        return SIMD2(Int((f.x + east * f.metre - r.west) * k), Int((f.y - north * f.metre - r.north) * k))
    }

    @Test func aNameIsThereOnceAndAStreetInItsMiddle() throws {
        let village = Thing(layer: "place", points: [Self.at(0, 0)], words: ["name:latin": "Lauterbrunnen", "class": "village", "rank": "5"])
        let street = Thing(layer: "transportation_name", points: [Self.at(-300, 60), Self.at(-100, 60), Self.at(300, 60)], words: ["name:latin": "Fuhren", "class": "minor"])
        let t = try Self.tile([village, village, street]), s = try Self.style(), f = Self.frame(zoom: 15.4, pitch: 45)
        let n = WorldNames.names([(Self.key, t)], s, f) { _ in 800 }
        #expect(n.filter { $0.text == "Lauterbrunnen" }.count == 1)
        let road = try #require(n.first { $0.text == "Fuhren" }), p = f.anchor.metres(road.at)
        #expect(road.kind == .street && abs(p.x) < 3 && abs(p.y - 60) < 3)
        #expect(try #require(n.first { $0.text == "Lauterbrunnen" }).importance < road.importance)
        #expect(Set(n.map(\.id)).count == n.count)
        // (a river too, though swisstopo's style names it before the villages)
        let river = Thing(layer: "waterway", points: [Self.at(-300, 0), Self.at(300, 0)], words: ["name:latin": "Weisse Lütschine", "class": "river"])
        let both = WorldNames.names([(Self.key, try Self.tile([village, river]))], s, f) { _ in 800 }
        #expect(try #require(both.first { $0.text == "Lauterbrunnen" }).importance < #require(both.first { $0.text == "Weisse Lütschine" }).importance)
        // from far there is no room for a street
        #expect(!WorldNames.names([(Self.key, t)], s, Self.frame(zoom: 13), land: { _ in 800 }).contains { $0.text == "Fuhren" })
    }

    // MARK: Behind a mountain

    @Test func aRidgeHidesWhatIsBehindIt() {
        let f = Self.frame(zoom: 13, pitch: 60), o = f.anchor
        // a wall of 900 m, 1.5 km to the north of the middle; the eye is in the south
        func land(_ c: CLLocationCoordinate2D) -> Double? { let m = o.metres(c); return 800 + max(0, 900 - abs(m.y - 1500) * 3) }
        func hidden(_ north: Double, above: Double = 0) -> Bool { f.hides(o.place(SIMD2(0, north)), above: above, land: land) }
        #expect(!hidden(0) && !hidden(1000))
        #expect(!hidden(1500), "the ridge itself")
        #expect(hidden(2200))
        #expect(!hidden(2200, above: 3000))
        #expect(!hidden(9000) || hidden(3000))
        #expect(!f.hides(o.place(SIMD2(0, 2200)), above: 0) { _ in nil }, "land that is not known hides nothing")
        #expect(!Self.frame(zoom: 13, pitch: 1).hides(o.place(SIMD2(0, 2200)), above: 0, land: land), "nor does any on the flat map")
    }

    // MARK: Letters

    @Test func lettersAreRead() throws {
        let g = try NameGlyphs(Self.letters())
        #expect(g.glyphs.count == 256 && g.glyphs[65]?.bits.count == 18 * 24 && g.glyphs[65]?.top == -8 && g.glyphs[65]?.advance == 14)
        #expect(NameWriting.ranges("Zürich – Œ") == [0, 1, 32])
        let data = Self.letters().prefix(1200)
        for n in stride(from: 1, to: data.count, by: 7) { _ = try? NameGlyphs(data.prefix(n)) }
        // (what can still be read of damaged ones is drawn, wherever it stands)
        let whole = Self.letters()
        for i in stride(from: 0, to: 1200, by: 3) {
            for change in [0x81, 0x7f, 0x40] as [UInt8] {
                var d = whole
                d[i] ^= change
                if let g = try? NameGlyphs(d) { _ = NameWriting("\u{0}\u{1}\u{2}", Self.look) { g.glyphs[$0] }.pixels(scale: 1) }
            }
        }
        for (left, top) in [(0, -120), (0, 120), (-120, 0), (120, 0)] {
            let far = NameGlyphs.Glyph(width: 12, height: 18, left: left, top: top, advance: 14, bits: [UInt8](repeating: 255, count: 18 * 24))
            #expect(NameWriting("A", Self.look) { _ in far }.pixels(scale: 2).bytes.allSatisfy { $0 == 0 })
        }
    }

    /// "Not now" is not "there are none": else names would be without those letters for two weeks.
    @MainActor @Test func lettersThatAreRefusedAreAskedForAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "glyphs-\(UUID())"), key = TileKey(0, 0, 0), letters = Self.letters()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refused = TileFeed(folder: folder, fetch: { _ in (Data(), 403) }), n = refused.add(GlyphSource()) { _, _ in Issue.record("it is not known whether there are any") }
        refused.want(n, [.init(key: key, rank: 0)])
        for _ in 0..<400 where refused.counts.failed == 0 { try await Task.sleep(for: .milliseconds(5)); refused.deliver() }
        #expect(refused.counts.failed == 1 && refused.counts.empty == 0)
        // …and the next start of the app gets them; none are "none" only when the service says so with an empty file.
        let feed = TileFeed(folder: folder, fetch: { $0.path.hasSuffix("/0-255.pbf") ? (letters, 200) : (Data(Self.field(1, Self.field(1, Array("Plain".utf8)))), 200) })
        var got: [TileKey: Bool] = [:]
        let m = feed.add(GlyphSource()) { got[$0] = $1 != nil }
        feed.want(m, [.init(key: key, rank: 0), .init(key: TileKey(0, 3, 0), rank: 1)])
        for _ in 0..<400 where got.count < 2 { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        #expect(got == [key: true, TileKey(0, 3, 0): false])
    }

    @Test func aNameIsWrittenWithItsHalo() throws {
        let g = try NameGlyphs(Self.letters()), w = NameWriting("AB", Self.look) { g.glyphs[$0] }
        #expect(w.width == 28 + 4 && w.height == 30 + 4)
        let p = w.pixels(scale: 2)
        #expect(p.width == 64 && p.height == 68 && p.bytes.count == 64 * 68 * 4)
        func at(_ x: Double, _ y: Double) -> [UInt8] { let i = (Int(y * 2) * p.width + Int(x * 2)) * 4; return Array(p.bytes[i..<i + 4]) }
        // (the first letter is from 3 to 15 and, 17 - 8 above the middle at 17, from 8 to 26)
        #expect(at(9, 17) == [0, 0, 0, 255])
        #expect(at(2.5, 17) == [255, 255, 255, 255], "the halo beside it")
        #expect(at(0.5, 17) == [0, 0, 0, 0] && at(9, 1) == [0, 0, 0, 0])
        #expect(p.bytes.enumerated().allSatisfy { i, v in v <= p.bytes[i | 3] })
    }

    /// An accent apart from its letter, and one swisstopo's typefaces lack: the first is written whole, the second without it, and no letter goes missing.
    @Test func noLetterGoesMissing() {
        #expect(NameWriting.ranges("Zu\u{308}rich") == [0] && NameWriting.ranges("Œ") == [1] && NameWriting.ranges("Hạ") == [0, 30] && NameWriting.ranges("a\u{2011}b") == [0, 32])
        func letters(_ text: String) -> [UInt32] {
            var asked: [UInt32] = []
            _ = NameWriting(text, Self.look) { c in
                guard c < 0x180 else { return nil }
                asked.append(c)
                return NameGlyphs.Glyph(advance: 14)
            }
            // (each is asked for three times: twice how wide it is, and where it stands)
            return Array(asked.suffix(asked.count / 3))
        }
        #expect(letters("Zu\u{308}r") == Array("Zür".unicodeScalars.map(\.value)))
        #expect(letters("Hạ\u{2011}ế") == Array("Ha-e".unicodeScalars.map(\.value)))
        #expect(letters("5\u{2032}\u{202f}山") == Array("5' ".unicodeScalars.map(\.value)))
    }

    /// A map that stands still: names come with their letters, take on the dark map's colours right after, and stand where the land is, not where the map's middle is.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) func namesComeToAMapAtRest() async throws {
        // (one of them on a mountain so high that it is behind the eye)
        let two = Self.packed([Thing(layer: "place", points: [Self.at(0, 0)], words: ["name:latin": "ABCDE", "class": "village", "rank": "5"]),
                               Thing(layer: "place", points: [Self.at(0, 400)], words: ["name:latin": "FGHIJ", "class": "village", "rank": "5"])])
        let here = "/14/\(Self.key.x)/\(Self.key.y).pbf", font = Self.letters(), middle = LocalFrame(Self.valley)
        let feed = TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "names-\(UUID())"), fetch: { url in
            let path = url.path
            if path.hasSuffix("tiles.json") { return (Data("{}".utf8), 200) }
            if path.contains("/fonts/") { return (font, 200) }
            return path.hasSuffix(here) ? (two, 200) : (Data(), 404)
        })
        GroundDrawing.folder = Self.folder
        let part = NamePart(), made = await WorldPicture(feed: feed) { $0.add(GridPart(Self.valley, height: 800, heights: { middle.metres($0).y > 200 ? 4500 : 800 })); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)
        var shown: [NamePart.Shown] = [], shows = 0, vanished = 0
        part.show = { now in
            shows += 1
            if now.isEmpty, !shown.isEmpty { vanished += 1 }
            shown = now
        }
        #expect(await p.rest(camera) { !shown.isEmpty })
        #expect(shown.map(\.name.text) == ["ABCDE"])
        let light = try #require(shown.first).name.look.ink
        p.renderer.context.look = .dark
        #expect(await p.rest(camera) { shown.first.map { $0.name.look.ink.x > light.x } == true }, "the change is not forgotten")
        // …and they stay when memory is short and another page lies over the map, one right after the other.
        p.renderer.shrink()
        p.renderer.sleep()
        let before = shows
        #expect(await p.rest(camera) { shows > before })
        #expect(vanished == 0 && shown.map(\.name.text) == ["ABCDE"])
        // …and also until the tiles are there again after it was out of sight.
        let then = shows
        p.renderer.context.isSeen = false
        part.shrink()
        #expect(await p.rest(camera) { shows > then })
        #expect(vanished == 0 && shown.map(\.name.text) == ["ABCDE"])
    }

    @Test func longNamesAreBrokenAndHeightsAreSmaller() throws {
        let g = try NameGlyphs(Self.letters())
        var look = Self.look
        look.width = 6 // (ten letters)
        let two = NameWriting("Grosse Scheidegg", look) { g.glyphs[$0] }, one = NameWriting("Scheidegg", look) { g.glyphs[$0] }
        #expect(two.height == 64 && one.height == 34 && two.width == one.width)
        let word = NameWriting("Aufdenblattentrift", look) { g.glyphs[$0] }
        #expect(word.height == 34, "a word is not broken")
        look.after = 0.5
        #expect(NameWriting("Eiger\n3967", look) { g.glyphs[$0] }.height == 30 + 15 + 4)
        #expect(NameWriting("", look) { g.glyphs[$0] }.width == 4)
    }
}
