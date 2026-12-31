// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Synchronization
import Testing
@testable import Santiago

/// The flat map's names as they stand in the world.
struct WorldNamesTests {
    private static let folder = (ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
        .map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../Santiago/Resources/Data"))
        .appending(path: "Map")
    private static func style(_ name: String = "light") throws
        -> NameStyle
    {
        try NameStyle(Data(contentsOf: folder.appending(path: "ground-\(name).json")))
    }

    // MARK: Made-up tiles and letters, as swisstopo's are packed

    private static func number(_ v: UInt64) -> [UInt8] {
        var v = v,
            out: [UInt8] = []; repeat
        {
            out
                .append(UInt8(v & 0x7f) | (v > 0x7f ? 0x80 : 0)); v >>= 7
        } while v > 0; return out
    }
    private static func field(_ n: UInt64, _ b: [UInt8]) -> [UInt8] {
        number(n << 3 | 2) + number(UInt64(b.count)) + b
    }
    private static func whole(_ n: UInt64, _ v: Int) -> [UInt8] {
        number(n << 3) + number(UInt64(v))
    }
    private static func zig(_ v: Int) -> UInt64 {
        UInt64(bitPattern: Int64(v << 1 ^ v >> 63))
    }

    private struct Thing { var layer: String, points: [SIMD2<Int>], words: [String: String] }
    private static func tile(_ things: [Thing]) throws -> VectorTile {
        try VectorTile(packed(things), points: true)
    }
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
                + values
                .flatMap { v in field(4, Double(v).map { whole(4, Int($0)) } ?? field(1, Array(v.utf8))) } + whole(
                    5,
                    4096
                ) + whole(15, 2))
        }
        return Data(out)
    }

    /// Letters that are full squares of 12 × 18 with room of 14.
    private static func letters(_ from: UInt32 = 0) -> Data {
        var stack = field(1, Array("Plain".utf8))
        for id in from ..< from + 256 {
            var bits = [UInt8](repeating: 0, count: 18 * 24)
            for y in 0 ..< 24 { for x in 0 ..< 18 {
                // (as far from the edge as the middle of the pixel is, outwards positive)
                let dx = max(3 - Double(x) - 0.5, Double(x) + 0.5 - 15), dy = max(
                    3 - Double(y) - 0.5,
                    Double(y) + 0.5 - 21
                ), d = dx > 0 && dy > 0 ? hypot(dx, dy) : max(dx, dy)
                bits[y * 18 + x] = UInt8(min(255, max(0, 192 - d * 31.875)))
            } }
            stack += field(
                3,
                whole(1, Int(id)) + (id == 32 ? [] : field(2, bits)) + whole(3, 12) + whole(4, 18) + number(5 << 3) +
                    number(zig(1)) + number(6 << 3) + number(zig(-8)) + whole(
                        7,
                        14
                    )
            )
        }
        return Data(field(1, stack))
    }

    private static let look = NameLook(
        font: "Plain",
        size: 24,
        ink: SIMD4(0, 0, 0, 1),
        halo: SIMD4(1, 1, 1, 1),
        haloWidth: 1,
        haloBlur: 0,
        spacing: 0,
        line: 1.25,
        width: 10
    )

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
        let s = try Self.style(), t = try Self.tile([Thing(
            layer: "mountain_peak",
            points: [SIMD2(100, 100)],
            words: ["name:latin": "Schwarzmönch", "ele": "2648", "class": "peak", "rank": "1"]
        )])
        let l = try #require(t.layers["mountain_peak"])
        let n = try #require(s.layers.lazy.filter { $0.from == "mountain_peak" }.compactMap { s.name(
            $0,
            GroundStyle.Scene(zoom: 14, layer: l, feature: l.features[0])
        ) }.first)
        #expect(n.text == "Schwarzmönch\n2648" && n.look.after == 0.75 && n.look.font.hasPrefix("Frutiger Neue") && n
            .look.size > 8 && n.look.ink.w > 0.5)
    }

    @Test func pointsAreReadOnlyWhereAskedFor() throws {
        let t = GroundStyleTests.tile()
        #expect(try VectorTile(t).layers["transportation"]?.features.count == 2)
        let l = try #require(VectorTile(t, points: true).layers["transportation"])
        #expect(l.features.count == 3 && l.features[2].kind == .point && l
            .points[l.lines[l.features[2].lines.lowerBound]].count == 1)
    }

    // MARK: Which names

    private static let valley = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
    private static func frame(zoom: Double, pitch: Double = 60, bearing: Double = 0, time: Double = 0) -> WorldFrame {
        WorldFrame(
            MapCamera(middle: valley, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(
                width: 402,
                height: 874
            )),
            anchor: LocalFrame(valley),
            shift: 800,
            time: time
        )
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
                #expect((1 ... WorldNames.most).contains(t.count))
                #expect(Set(t.map(\.key)).count == t.count)
                #expect(zip(t, t.dropFirst()).allSatisfy { $0.near <= $1.near && $0.key.level >= $1.key.level - 1 })
                #expect(
                    t[0].key.level == UInt8(min(14, zoom.rounded(.down))) || abs(Double(t[0].key.level) - zoom) < 1.6,
                    "\(zoom) \(t[0])"
                )
                // what the eye looks at is among them
                let r = t.map { GroundPages.rect($0.key) }
                #expect(r
                    .contains {
                        f.anchor.x >= $0.west && f.anchor.x < $0.east && f.anchor.y >= $0.north && f.anchor.y < $0.south
                    })
            }
        }
    }

    /// The tile round the valley, and a place in it so many metres from its middle.
    private static let key: TileKey = { let n = 16384.0, f = LocalFrame(valley); return TileKey(
        14,
        Int(f.x * n),
        Int(f.y * n)
    ) }()
    private static func at(_ east: Double, _ north: Double) -> SIMD2<Int> {
        let f = LocalFrame(valley), r = GroundPages.rect(key), k = 4096 / r.width
        return SIMD2(Int((f.x + east * f.metre - r.west) * k), Int((f.y - north * f.metre - r.north) * k))
    }

    @Test func aNameIsThereOnceAndAStreetInItsMiddle() throws {
        let village = Thing(
            layer: "place",
            points: [Self.at(0, 0)],
            words: ["name:latin": "Lauterbrunnen", "class": "village", "rank": "5"]
        )
        let street = Thing(
            layer: "transportation_name",
            points: [Self.at(-300, 60), Self.at(-100, 60), Self.at(300, 60)],
            words: ["name:latin": "Fuhren", "class": "minor"]
        )
        let t = try Self.tile([village, village, street]), s = try Self.style(), f = Self.frame(zoom: 15.4, pitch: 45)
        let n = WorldNames.names([(Self.key, t)], s, f) { _ in 800 }
        #expect(n.filter { $0.text == "Lauterbrunnen" }.count == 1)
        let road = try #require(n.first { $0.text == "Fuhren" }), p = f.anchor.metres(road.at)
        #expect(road.kind == .street && abs(p.x) < 3 && abs(p.y - 60) < 3)
        #expect(try #require(n.first { $0.text == "Lauterbrunnen" }).importance < road.importance)
        #expect(Set(n.map(\.id)).count == n.count)
        // (a river too, though swisstopo's style names it before the villages)
        let river = Thing(
            layer: "waterway",
            points: [Self.at(-300, 0), Self.at(300, 0)],
            words: ["name:latin": "Weisse Lütschine", "class": "river"]
        )
        let both = WorldNames.names([(Self.key, try Self.tile([village, river]))], s, f) { _ in 800 }
        #expect(try #require(both.first { $0.text == "Lauterbrunnen" })
            .importance < #require(both.first { $0.text == "Weisse Lütschine" }).importance)
        // from far there is no room for a street
        #expect(!WorldNames.names([(Self.key, t)], s, Self.frame(zoom: 13), land: { _ in
            800
        }).contains { $0.text == "Fuhren" })
    }

    // MARK: Behind a mountain

    @Test func aRidgeHidesWhatIsBehindIt() {
        let f = Self.frame(zoom: 13, pitch: 60), o = f.anchor
        // a wall of 900 m, 1.5 km to the north of the middle; the eye is in the south
        func land(_ c: CLLocationCoordinate2D) -> Double? {
            let m = o.metres(c); return 800 + max(
                0,
                900 - abs(m.y - 1500) * 3
            )
        }
        func hidden(_ north: Double, above: Double = 0) -> Bool {
            f.hides(
                o.place(SIMD2(0, north)),
                above: above,
                land: land
            )
        }
        #expect(!hidden(0) && !hidden(1000))
        #expect(!hidden(1500), "the ridge itself")
        #expect(hidden(2200))
        #expect(!hidden(2200, above: 3000))
        #expect(!hidden(9000) || hidden(3000))
        #expect(!f.hides(o.place(SIMD2(0, 2200)), above: 0) { _ in nil }, "land that is not known hides nothing")
        #expect(
            !Self.frame(zoom: 13, pitch: 1).hides(o.place(SIMD2(0, 2200)), above: 0, land: land),
            "nor does any on the flat map"
        )
    }

    // MARK: Letters

    @Test func lettersAreRead() throws {
        let g = try NameGlyphs(Self.letters())
        #expect(g.glyphs.count == 256 && g.glyphs[65]?.bits.count == 18 * 24 && g.glyphs[65]?.top == -8 && g.glyphs[65]?
            .advance == 14)
        #expect(NameWriting.ranges("Zürich – Œ") == [0, 1, 32])
        let data = Self.letters().prefix(1200)
        for n in stride(from: 1, to: data.count, by: 7) { _ = try? NameGlyphs(data.prefix(n)) }
        // (what can still be read of damaged ones is drawn, wherever it stands)
        let whole = Self.letters()
        for i in stride(from: 0, to: 1200, by: 3) {
            for change in [0x81, 0x7f, 0x40] as [UInt8] {
                var d = whole
                d[i] ^= change
                if let g = try? NameGlyphs(d) {
                    _ = NameWriting("\u{0}\u{1}\u{2}", Self.look) { g.glyphs[$0] }.pixels(scale: 1)
                }
            }
        }
        for (left, top) in [(0, -120), (0, 120), (-120, 0), (120, 0)] {
            let far = NameGlyphs.Glyph(
                width: 12,
                height: 18,
                left: left,
                top: top,
                advance: 14,
                bits: [UInt8](repeating: 255, count: 18 * 24)
            )
            #expect(NameWriting("A", Self.look) { _ in far }.pixels(scale: 2).bytes.allSatisfy { $0 == 0 })
        }
    }

    /// "Not now" is not "there are none": else names would be without those letters for two weeks.
    @MainActor @Test func lettersThatAreRefusedAreAskedForAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "glyphs-\(UUID())"), key = TileKey(0, 0, 0),
            letters = Self.letters()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refused = TileFeed(folder: folder, fetch: { _ in (Data(), 403) }),
            n = refused.add(GlyphSource()) { _, _ in Issue.record("it is not known whether there are any") }
        refused.want(n, [.init(key: key, rank: 0)])
        for _ in 0 ..< 400
            where refused.counts.failed == 0 { try await Task.sleep(for: .milliseconds(5)); refused.deliver() }
        #expect(refused.counts.failed == 1 && refused.counts.empty == 0)
        // …and the next start of the app gets them; none are "none" only when the service says so with an empty file.
        let feed = TileFeed(
            folder: folder,
            fetch: { $0.path.hasSuffix("/0-255.pbf") ? (letters, 200) : (
                Data(Self.field(1, Self.field(1, Array("Plain".utf8)))),
                200
            ) }
        )
        var got: [TileKey: Bool] = [:]
        let m = feed.add(GlyphSource()) { got[$0] = $1 != nil }
        feed.want(m, [.init(key: key, rank: 0), .init(key: TileKey(0, 3, 0), rank: 1)])
        for _ in 0 ..< 400 where got.count < 2 { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        #expect(got == [key: true, TileKey(0, 3, 0): false])
    }

    @Test func aNameIsWrittenWithItsHalo() throws {
        let g = try NameGlyphs(Self.letters()), w = NameWriting("AB", Self.look) { g.glyphs[$0] }
        #expect(w.width == 28 + 4 && w.height == 30 + 4)
        let p = w.pixels(scale: 2)
        #expect(p.width == 64 && p.height == 68 && p.bytes.count == 64 * 68 * 4)
        func at(_ x: Double,
                _ y: Double) -> [UInt8]
        {
            let i = (Int(y * 2) * p.width + Int(x * 2)) *
                4; return Array(p.bytes[i ..< i + 4])
        }
        // (the first letter is from 3 to 15 and, 17 - 8 above the middle at 17, from 8 to 26)
        #expect(at(9, 17) == [0, 0, 0, 255])
        #expect(at(2.5, 17) == [255, 255, 255, 255], "the halo beside it")
        #expect(at(0.5, 17) == [0, 0, 0, 0] && at(9, 1) == [0, 0, 0, 0])
        #expect(p.bytes.enumerated().allSatisfy { i, v in v <= p.bytes[i | 3] })
    }

    /// An accent apart from its letter, and one swisstopo's typefaces lack: the first is written whole, the second without it, and no letter goes missing.
    @Test func noLetterGoesMissing() {
        #expect(NameWriting.ranges("Zu\u{308}rich") == [0] && NameWriting.ranges("Œ") == [1] && NameWriting
            .ranges("Hạ") == [
                0,
                30
            ] && NameWriting.ranges("a\u{2011}b") == [0, 32])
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

    @Test func longNamesAreBrokenAndHeightsAreSmaller() throws {
        let g = try NameGlyphs(Self.letters())
        var look = Self.look
        look.width = 6 // (ten letters)
        let two = NameWriting("Grosse Scheidegg", look) { g.glyphs[$0] },
            one = NameWriting("Scheidegg", look) { g.glyphs[$0] }
        #expect(two.height == 64 && one.height == 34 && two.width == one.width)
        let word = NameWriting("Aufdenblattentrift", look) { g.glyphs[$0] }
        #expect(word.height == 34, "a word is not broken")
        look.after = 0.5
        #expect(NameWriting("Eiger\n3967", look) { g.glyphs[$0] }.height == 30 + 15 + 4)
        #expect(NameWriting("", look) { g.glyphs[$0] }.width == 4)
    }

    // MARK: One picture for all

    private static func picture(_ text: String, _ kind: NameStyle.Kind,
                                _ stand: NameStand = NameStand()) throws -> NamePicture
    {
        let g = try NameGlyphs(letters())
        return try #require(NamePicture(.init(text: text, look: look, stand: stand, kind: kind, isDark: false)) {
            g.glyphs[$0]
        })
    }
    /// Red, green, blue and alpha of a name's picture, so many points from its place.
    private static func colour(_ p: NamePicture, _ bytes: [UInt8], _ x: Double, _ y: Double) -> [UInt8] {
        let q = (SIMD2(x, y) - p.corner) * NamePicture.scale, i = (Int(q.y) * p.width + Int(q.x)) * 4
        return Array(bytes[i ..< i + 4])
    }

    /// The sign is in the name's picture, at its place, and an empty pixel is all round.
    @Test func aSignIsInItsNamesPicture() throws {
        let town = try Self.picture(
            "AB",
            .place,
            NameStand(anchor: SIMD2(0, 0.5), moved: SIMD2(8, 0), spot: "circle_dark_grey_8")
        )
        let summit = try Self.picture("AB\n12", .peak), quarter = try Self.picture("AB", .place)
        for p in [town, summit, quarter] {
            let b = p.pixels()
            #expect(b.count == p.width * p.height * 4)
            #expect((0 ..< p.height).allSatisfy { y in
                b[(y * p.width) * 4 + 3] == 0 && b[(y * p.width + p.width - 1) * 4 + 3] == 0
            })
            #expect((0 ..< p.width).allSatisfy { x in
                b[x * 4 + 3] == 0 && b[((p.height - 1) * p.width + x) * 4 + 3] == 0
            })
            #expect(b.enumerated().allSatisfy { i, v in v <= b[i | 3] })
        }
        // (a ring: the colour of the ground in it)
        let t = town.pixels()
        #expect(Self.colour(town, t, 0.1, 0.1) == [255, 255, 255, 255] && Self.colour(town, t, 3.4, 0.1) == [
            0,
            0,
            0,
            255
        ] && Self.colour(town, t, -4.6, 0.1)[3] < 60)
        // (on the pictures from above swisstopo's rings are black, whatever colour the letters have)
        let above = try Self.picture(
            "AB",
            .place,
            NameStand(anchor: SIMD2(0, 0.5), moved: SIMD2(8, 0), spot: "circle_black_8")
        ), a = above.pixels()
        #expect(Self.colour(above, a, 0.1, 0.1) == [255, 255, 255, 255] && Self.colour(above, a, 3.4, 0.1) == [
            48,
            48,
            48,
            255
        ])
        #expect(town.sign.width == 8 && town.places == [CGRect(x: 8, y: -15, width: 28, height: 30)])
        // The line goes up from the summit to under its height; the letters are above it.
        let s = summit.pixels()
        #expect(Self.colour(summit, s, 0.05, -7) == [0, 0, 0, 255] && Self.colour(summit, s, 3, -7)[3] == 0 && Self
            .colour(
                summit,
                s,
                0.05,
                -1.5
            ) == [0, 0, 0, 255])
        #expect(summit.places
            .count == 1 && abs(summit.places[0].maxY + NameSign.line) < 0.01 && abs(summit.places[0].midX) < 0.01)
        #expect(quarter.lower == [0, -13, 13] && quarter.places[1].minY == quarter.places[0].minY - 13)
    }

    @Test func swisstoposSpotsAreDiscs() {
        #expect(NameSign.discs("dot_dark_grey_4")?.map(\.size) == [4] && NameSign.discs("dark|circle_dark_grey_8")?
            .map(\.size) == [
                8,
                5.5
            ])
        #expect(NameSign.discs("circle_circle_dark_grey_12")?.map(\.isLine) == [true, false, true, false] && NameSign
            .discs("dot_circle_dark_grey_12")?.map(\.size) == [
                12,
                9.5,
                6.5
            ])
        #expect(NameSign.discs("box_white_grey_casing_3") == nil && NameSign.discs("dot_blue") == nil && NameSign
            .discs("") == nil)
    }

    /// However names come and go, no two are in one place, and all of the room comes back.
    @Test func picturesNeverLieOnEachOther() throws {
        var atlas = NameAtlas(width: 512, height: 256), there: [NameAtlas.Spot] = [], seed: UInt64 = 11, full = 0
        func some(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) %
                n
        }
        for _ in 0 ..< 3000 {
            if let s = atlas.take(20 + some(150), 14 + some(50)) {
                #expect(s.x >= 0 && s.y >= 0 && s.x + s.width <= 512 && s.y + s.height <= 256)
                #expect(!there
                    .contains {
                        $0.x < s.x + s.width && s.x < $0.x + $0.width && $0.y < s.y + s.height && s.y < $0.y + $0.height
                    })
                there.append(s)
            } else { full += 1; for _ in 0 ..< min(5, there.count) { atlas.give(there.remove(at: some(there.count))) } }
        }
        #expect(full > 100 && there.count > 5)
        there.forEach { atlas.give($0) }
        #expect(atlas.take(512, 256) != nil && atlas.take(1, 1) == nil)
        var other = NameAtlas(width: 512, height: 256)
        #expect(other.take(513, 10) == nil && other.take(10, 257) == nil)
    }

    /// Beside a stop, not over it; not behind a mountain; the more important first, and where it is it stays.
    @Test func namesHaveTheirPlaceInTheWorld() {
        let f = Self.frame(zoom: 13, pitch: 60), o = f.anchor
        func name(_ east: Double, _ north: Double, stays: Int? = nil) -> NameBoard.Name {
            NameBoard.Name(
                at: o.place(SIMD2(east, north)),
                sign: CGRect(x: -0.5, y: -0.5, width: 1, height: 1),
                places: [0, -13, 13].map { CGRect(x: -30, y: -6 + $0, width: 60, height: 12) },
                stays: stays
            )
        }
        func land(_ c: CLLocationCoordinate2D) -> Double? {
            800
        }
        func place(
            _ n: [NameBoard.Name],
            _ signs: [WorldSign] = [],
            _ labels: [CGRect] = [],
            land: (CLLocationCoordinate2D) -> Double? = land
        ) -> [Int?] {
            NameBoard.place(n, beside: signs, labels: labels, f, land: land)
        }
        #expect(place([name(0, 0), name(5, 0)]) == [0, nil] && place([name(0, 0), name(1000, 0)]) == [0, 0])
        #expect(place([name(0, 90_000), name(0, -30_000)]) == [nil, nil], "not on the screen")
        let stop = WorldSign(at: o.place(.zero), area: CGRect(x: -20, y: 4, width: 40, height: 12))
        #expect(place([name(0, 0)], [stop]) == [1] && place([name(0, 0, stays: 2)]) == [2])
        #expect(place([name(0, 0)], [], [CGRect(origin: .zero, size: f.size)]) == [nil])
        #expect(
            NameBoard.place([name(0, 0, stays: 0)], beside: [], labels: [], reserved: [CGRect(
                x: 215,
                y: 433,
                width: 30,
                height: 8
            )], f, land: land) == [1],
            "who the map is from"
        )
        #expect(place([name(0, 2200)]) == [0] && place(
            [name(0, 2200)],
            land: { let m = o.metres($0); return 800 + max(0, 900 - abs(m.y - 1500) * 3) }
        ) == [nil])
        var many: [NameBoard.Name] = []
        for x in -10 ..< 10 { for y in -4 ..< 16 { many.append(name(Double(x) * 300, Double(y) * 600)) } }
        let shown = place(many).count { $0 != nil }
        #expect(shown > 5 && shown <= MapLabelLayout.most)
    }

    // MARK: From one answer to the next

    /// What is asked of a `NameMaker`, with tiles and letters that are there.
    private static func ask(_ zoom: Double, at time: Double, _ tiles: [TileKey: TileBlob], nothing: Set<TileKey> = [],
                            fonts: [Int] = Array(NameStyle.fonts.indices), style: String = "ground-light",
                            shownAt: Double = 0, generation: Int = 0, land: Double = 800,
                            isCalm: Bool = false) throws -> NameMaker.Ask
    {
        GroundDrawing.folder = folder
        let font = try #require(try GlyphSource().decode(letters(), TileKey(0, 0, 0)))
        return NameMaker.Ask(
            frame: frame(zoom: zoom, pitch: 50, time: time),
            style: style,
            tiles: tiles,
            nothing: nothing,
            letters: Dictionary(uniqueKeysWithValues: fonts.map { (TileKey($0, 0, 0), font) }),
            noLetters: [],
            signs: [],
            labels: [],
            land: { _ in land },
            shownAt: shownAt,
            generation: generation,
            isCalm: isCalm
        )
    }
    private static func blob(_ things: [Thing]) throws -> TileBlob {
        try #require(try VectorSource(name: "base").decode(
            packed(things),
            key
        ))
    }
    private static func answer(_ maker: NameMaker, _ a: NameMaker.Ask) async throws -> NameMaker
        .Answer
    {
        try #require(await maker.make(a))
    }
    /// How many of them stay.
    private static func stay(_ b: NameBatch) -> Int {
        b.names.count { $0.left == NameShader.Name.stays }
    }

    /// The map is zoomed out, or in, and no tile of the new level is there: who is seen stands, a coarser tile says who else there is, and only who is known to have gone goes.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameStandsUntilItIsKnownThatItHasGone() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), maker = NameMaker(device),
            tiles = [Self.key: try Self.blob([Self.quarter(
                "ABCDE",
                0,
                0
            )])]
        let first = try await Self.answer(maker, Self.ask(14.5, at: 1, tiles))
        #expect(first.keys.contains(Self.key) && first.batch.map(Self.stay) == 1)
        // zoomed out: another tile is wished for, and is not there
        let far = 13.0, out = try await Self.answer(maker, Self.ask(far, at: 2, tiles, shownAt: 1))
        #expect(!out.keys.contains(Self.key))
        #expect(out.batch == nil, "nothing has changed")
        // there is nothing in it: now it goes
        let gone = try await Self.answer(maker, Self.ask(far, at: 3, tiles, nothing: out.keys, shownAt: 1))
        #expect(gone.batch.map { $0.names.count } == 1 && gone.batch.map(Self.stay) == 0)
        // …and once it has faded away it is no longer drawn
        let after = try await Self.answer(maker, Self.ask(far, at: 4, tiles, nothing: out.keys, shownAt: 3))
        #expect(after.batch?.names.isEmpty == true)

        // zoomed in: the tile that is there is a coarser one
        let up = GroundPages.parent(Self.key, up: 2), r = GroundPages.rect(up), f = LocalFrame(Self.valley),
            k = 4096 / r.width
        func thing(_ name: String, _ east: Double) -> Thing {
            Thing(
                layer: "place",
                points: [SIMD2(Int((f.x + east * f.metre - r.west) * k), Int((f.y - r.north) * k))],
                words: ["name:latin": name, "class": "suburb", "rank": "5"]
            )
        }
        let coarse = [up: try Self.blob([thing("ABCDE", 0)])], near = 15.0
        let filled = try await Self.answer(maker, Self.ask(near, at: 5, coarse, shownAt: 4))
        #expect(filled.used.contains(up) && !filled.keys.contains(up))
        #expect(filled.batch.map(Self.stay) == 1)
        // (only where the finer one is not there: that one knows better)
        let known = try await Self.answer(maker, Self.ask(near, at: 6, coarse, nothing: filled.keys, shownAt: 5))
        #expect(known.batch.map(Self.stay) == 0 && !known.used.contains(up))
    }

    /// Finer land comes: a name goes to its new height softly, as the map's own signs do, also when still finer land comes on its way; with Reduce Motion it is there at once.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameGoesSoftlyToFinerLand() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), maker = NameMaker(device),
            tiles = [Self.key: try Self.blob([Self.quarter(
                "ABCDE",
                0,
                0
            )])]
        func names(_ time: Double, _ land: Double, shownAt: Double,
                   isCalm: Bool = false) async throws -> NameBatch?
        {
            try await Self.answer(
                maker,
                Self.ask(14.5, at: time, tiles, shownAt: shownAt, land: land, isCalm: isCalm)
            ).batch
        }
        let first = try #require(try await names(1, 800, shownAt: 0)), n = try #require(first.names.first)
        #expect(n.z == 800 && n.off == 0 && !first.isMoving, "one that comes is where it belongs")
        let lower = try #require(try await names(2, 772, shownAt: 1)), l = try #require(lower.names.first)
        #expect(l.z == 772 && l.off == 28 && l.moved < 0 && lower.isMoving)
        // half way there: 786
        let on = try #require(try await names(3.15, 774, shownAt: 3)), o = try #require(on.names.first)
        #expect(o.z == 774 && abs(o.off - 12) < 0.01 && o.moved < 0)
        #expect(try await names(9, 774, shownAt: 4) == nil, "it is there: nothing has changed")
        let little = try #require(try await names(10, 774.3, shownAt: 4)?.names.first)
        #expect(little.off == 0, "nobody sees that")
        let calm = try #require(try await names(11, 800, shownAt: 10, isCalm: true)), c = try #require(calm.names.first)
        #expect(c.z == 800 && c.off == 0 && !calm.isMoving)
    }

    /// Height of the land that changes.
    private nonisolated final class Ground: Sendable {
        let height = Mutex(800.0)
        func now() -> Double {
            height.withLock { $0 }
        }
    }
    /// On a map at rest frames follow until the name is there; in the first of them it is still where it was.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameIsSeenAtItsNewHeight() async throws {
        let part = NamePart(), ground = Ground()
        let made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)])) { $0.add(GridPart(
            Self.valley,
            height: 800,
            heights: { _ in ground.now() }
        )); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)
        #expect(await p.rest(camera) { part.isSettled && Self.letters(p, at: 0) > 0.4 })
        let higher = 172.0
        ground.height.withLock { $0 += higher }
        _ = part.stand(beside: [], labels: [CGRect(x: 0, y: 0, width: 4, height: 4)])
        // (some 80 points higher, and nearer to the eye)
        let tilt = 50 * Double.pi / 180, away = 874 / MapZoom.viewPerDistance,
            h = try #require(p.renderer.frame.map { higher * MapCamera.pointsPerMetre(
                $0.middle.latitude,
                15
            ) })
        let up = h * sin(tilt) * away / (away - h * cos(tilt))
        #expect(up > 70)
        var first: (there: Double, was: Double)?
        #expect(await p.rest(camera) {
            // (`places` has the height it goes to from the frame on in which it sets out)
            if first == nil, part.places.first?.z == Float(800 + higher) { first = (
                Self.letters(p, at: -up),
                Self.letters(p, at: 0)
            ) }
            return Self.letters(p, at: -up) > 0.4 && Self.letters(p, at: 0) < 0.1
        }, "\(Self.letters(p, at: -up))")
        let f = try #require(first)
        #expect(f.was > 0.4 && f.there < 0.1, "\(f)")
    }

    /// Beside a dot a name stands higher or lower than the flat map writes it. When 3D is left it is where that one has it before that one's names come: else it was to be read twice.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameGoesBackToItsPlaceAsTheMapGetsFlat() async throws {
        let part = NamePart(),
            made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)])) { $0.add(GridPart(
                Self.valley,
                height: 800
            )); $0.add(part) }
        let p = try #require(made), r = p.renderer
        r.fades = true
        _ = part.stand(
            beside: [WorldSign(at: Self.valley, area: CGRect(x: -30, y: 3, width: 60, height: 8))],
            labels: []
        )
        // (until they are the world's altogether: before that the flat map's never went, and the world's would only go again. No flat map draws here, and its time does not run out)
        var isOurs = false
        r.naming = { isOurs = $0 }
        r.returns = 1000
        #expect(await p.rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)) { isOurs && Self.letters(
            p,
            at: -13
        ) > 0.4 })
        #expect(Self.letters(p, at: 13) < 0.1)
        // (from 6° down the flat map's may be there: `WorldRenderer.hides`)
        #expect(
            await p
                .rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 6)) {
                    Self.letters(p, at: 0) > 0.4 && Self.letters(
                        p,
                        at: -13
                    ) < 0.1
                },
            "\(Self.letters(p, at: 0)) \(Self.letters(p, at: -13))"
        )
        // (the flat map has not drawn a frame yet: they are the world's still)
        #expect(
            await p
                .rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 2.5)) {
                    Self.letters(p, at: 0) > 0.4 && Self.letters(
                        p,
                        at: -13
                    ) < 0.1
                },
            "\(Self.letters(p, at: 0)) \(Self.letters(p, at: -13))"
        )
    }

    /// Zoomed out faster than new names come: those that are there go, and do not lie in a heap in the middle. What the next answer finds right for there comes back softly.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func namesOfATownDoNotPileUp() async throws {
        let part = NamePart(),
            made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)])) { $0.add(GridPart(
                Self.valley,
                height: 800
            )); $0.add(part) }
        let p = try #require(made)
        func camera(_ zoom: Double) -> MapCamera {
            p.camera(Self.valley.latitude, Self.valley.longitude, zoom, 50)
        }
        #expect(await p.rest(camera(16)) { Self.letters(p, at: 0) > 0.4 && part.isSettled })
        // (its tile is one of level 14: further out there would be none)
        // (the frame right after a leap: the answer for there is not made yet)
        await p.draw(camera(14.4))
        #expect(Self.letters(p, at: 0) < 0.1)
        #expect(await p.rest(camera(14.4)) { Self.letters(p, at: 0) > 0.4 && part.isSettled })
        // From zoom 16 on a quarter's name is written the same: the answer has nothing new, and says that it is right there too.
        #expect(await p.rest(camera(18)) { Self.letters(p, at: 0) > 0.4 && part.rightFor == 18 })
        await p.draw(camera(16.4))
        #expect(Self.letters(p, at: 0) < 0.1)
        #expect(
            await p.rest(camera(16.4)) { Self.letters(p, at: 0) > 0.4 },
            "it was last found right for \(part.rightFor ?? 0)"
        )
    }

    /// Names that had gone by the zoom do not flash up when the next ones take their place, and those that stay come back in the time a name takes.
    @Test func whatHasGoneByTheZoomDoesNotFlashUp() {
        #expect([(15.0, 14.0), (14, 15), (13.75, 15), (13.5, 15), (12, 15)]
            .map { NameFade.share(at: $0.0, from: $0.1) } == [
                1,
                1,
                0.5,
                0,
                0
            ])
        let first = NameFade().with(15, at: 15, 10), fade = NameShader.fade
        #expect(first.shown(at: 15, 10) == (1, 1, 1) && !first.isMoving(10) && first.shown(at: 13, 11) == (0, 0, 0))
        let next = first.with(13, at: 13, 11), half = next.shown(at: 13, 11 + fade / 2), done = next.shown(
            at: 13,
            11 + fade
        )
        #expect(next.shown(at: 13, 11) == (0, 0, 0) && next.isMoving(11 + fade / 2) && !next
            .isMoving(11 + fade + 0.001))
        #expect(abs(half.stay - 0.5) < 1e-9 && half.leave == 0 && abs(done.stay - 1) < 1e-9 && done.leave == 0)
        // (one that comes while the last still comes in goes on from there)
        #expect(abs(next.with(13, at: 13, 11 + fade / 2).shown(at: 13, 11 + fade / 2).stay - 0.5) < 1e-9)
        // Those that were going already are seen no more than before, however much of the others is by now.
        let some = first.with(14, at: 13.75, 11), before = some.shown(at: 13.75, 11 + fade / 2), after = some.with(
            13.75,
            at: 13.75,
            11 + fade / 2
        ).shown(at: 13.75, 11 + fade / 2)
        #expect(
            before.leave == 0.5 && after.gone == before.leave && abs(after.leave - before.stay) < 1e-9 && after
                .leave > 0.7,
            "\(before) \(after)"
        )
    }

    /// The same name further along the street, or in a part of the map that is there already, takes nobody's place; close by it does. And far above, a street's name is not left standing.
    @Test func theSameNameFarAwayTakesNoPlace() throws {
        let street = Thing(
            layer: "transportation_name",
            points: [Self.at(-300, 0), Self.at(300, 0)],
            words: ["name:latin": "Fuhren", "class": "minor"]
        ), near = Self.frame(zoom: 15.4, pitch: 45)
        let n = try #require(WorldNames.names([(Self.key, try Self.tile([street]))], try Self.style(), near) { _ in
            800
        }.first), gaps = [GroundPages.parent(
            Self.key,
            up: 4
        )], o = near.anchor
        #expect(n.tile == Self.key && n.isLine && abs(n.zoom - 15.4) < 0.1)
        func other(_ east: Double) -> WorldName {
            var m = n; (m.id, m.at) = (
                "\(east)",
                o.place(SIMD2(east, 0))
            ); return m
        }
        func stay(_ list: [WorldName], beside found: [WorldName] = [],
                  zoom: Double = 14.4) -> [String]
        {
            WorldNames.staying(
                list,
                gaps: gaps,
                beside: found,
                Self.frame(zoom: zoom, pitch: 45)
            ) { _ in 800 }.map(\.id)
        }
        #expect(stay([n]) == [n.id] && stay([n], beside: [other(2000)]) == [n.id] && stay([n], beside: [other(300)]) ==
            [] && stay(
                [n],
                beside: [n]
            ) == [])
        #expect(stay([n, other(2000)]).count == 2 && stay([n, other(300)]).count == 1)
        #expect(stay([n], zoom: 13.2) == [])
        #expect(WorldNames.staying([n], gaps: [], beside: [], near) { _ in 800 }.isEmpty)
    }

    /// The tile of the new level is not there, and the map changes its colours: the name takes them on from the tile it is from.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameThatStandsTakesOnOtherColours() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), maker = NameMaker(device),
            tiles = [Self.key: try Self.blob([Self.quarter(
                "ABCDE",
                0,
                0
            )])]
        _ = try await Self.answer(maker, Self.ask(14.5, at: 1, tiles))
        let dark = try await Self.answer(maker, Self.ask(13, at: 2, tiles, style: "ground-dark", shownAt: 1))
        #expect(!dark.keys.contains(Self.key) && dark.used.contains(Self.key))
        #expect(dark.batch.map(Self.stay) == 1 && dark.load?.copies.count == 1)
        // (without that tile it stands as it is)
        let light = try await Self.answer(maker, Self.ask(13, at: 3, [:], shownAt: 2))
        #expect(light.batch == nil)
    }

    /// Other colours have another typeface for summits: until its letters are there the name stays as it was.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameStandsUntilItsNewLettersAreThere() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), maker = NameMaker(device), f = 15.0
        let summit = Thing(
            layer: "mountain_peak",
            points: [Self.at(0, 0)],
            words: ["name:latin": "ABCDE", "class": "peak", "rank": "1"]
        ), tiles = [Self.key: try Self.blob([summit])]
        let italic = try #require(NameStyle.fonts.firstIndex(of: "Frutiger Neue Italic"))
        let first = try await Self.answer(maker, Self.ask(f, at: 1, tiles, fonts: [italic]))
        #expect(first.batch.map(Self.stay) == 1)
        let waits = try await Self.answer(
            maker,
            Self.ask(f, at: 2, tiles, fonts: [italic], style: "ground-satellite", shownAt: 1)
        )
        #expect(!waits.missing.isEmpty && waits.batch == nil)
        let there = try await Self.answer(maker, Self.ask(f, at: 3, tiles, style: "ground-satellite", shownAt: 1))
        #expect(there.missing.isEmpty && there.batch.map(Self.stay) == 1 && there.load?.copies.count == 1)
    }

    /// A picture with room for one name alone: the next one waits until the one before has faded away, and is only then copied to its place.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aPlaceInThePictureIsFreeOnceItsNameHasGone() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), f = 15.0,
            tiles = [Self.key: try Self.blob([Self.quarter(
                "ABCDE",
                0,
                0
            )])]
        let alone = try await Self.answer(NameMaker(device), Self.ask(f, at: 1, tiles)),
            size = try #require(alone.load?.copies.first).spot
        let maker = NameMaker(device, wide: size.width + 8, high: size.height + 8)
        let first = try await Self.answer(maker, Self.ask(f, at: 1, tiles))
        #expect(first.load?.copies.map(\.spot) == [size] && !first.isShort)
        let full = try await Self.answer(maker, Self.ask(f, at: 2, tiles, style: "ground-dark", shownAt: 1))
        #expect(full.isShort && full.load == nil && full.batch.map(Self.stay) == 0 && full.batch?.names.count == 1)
        let fading = try await Self.answer(maker, Self.ask(f, at: 2.1, tiles, style: "ground-dark", shownAt: 2))
        #expect(fading.isShort && fading.load == nil)
        let next = try await Self.answer(maker, Self.ask(f, at: 2.5, tiles, style: "ground-dark", shownAt: 2))
        #expect(!next.isShort && next.load?.copies.map(\.spot) == [size] && next.batch.map(Self.stay) == 1)
    }

    /// A name without room for its new look keeps the old one while another goes, whose room it gets then.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameWaitsForTheRoomOfOneThatGoes() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), f = 15.0, both = [Self.key: try Self.blob([
            Self.quarter("ABCDE", 0, 0),
            Self.quarter("FGHIJ", 0, 250)
        ])]
        let spots = try #require(try await Self.answer(NameMaker(device), Self.ask(f, at: 1, both)).load).copies
            .map(\.spot), size = try #require(spots.first)
        try #require(spots.count == 2)
        let maker = NameMaker(device, wide: size.width + 8, high: 2 * (size.height + 8))
        let first = try await Self.answer(maker, Self.ask(f, at: 1, both))
        #expect(first.batch.map(Self.stay) == 2 && !first.isShort)
        // the second one is hidden by a vehicle's label, the first is to have other colours
        var ask = try Self.ask(f, at: 2, both, style: "ground-dark", shownAt: 1)
        let up = try #require(ask.frame.point(ask.frame.metres(
            LocalFrame(Self.valley).place(SIMD2(0, 250)),
            height: 800
        )))
        ask.labels = [CGRect(x: up.x - 60, y: up.y - 30, width: 120, height: 60)]
        let waits = try await Self.answer(maker, ask)
        #expect(waits.isShort && waits.load == nil && waits.batch.map(Self.stay) == 1 && waits.batch?.names.count == 2)
        var again = try Self.ask(f, at: 3, both, style: "ground-dark", shownAt: 2)
        again.labels = ask.labels
        let next = try await Self.answer(maker, again)
        #expect(!next.isShort && next.load?.copies.count == 1 && next.batch.map(Self.stay) == 1 && next.batch?.names
            .count == 1)
    }

    /// Two gaps, one with a coarser tile right above it, one with only the one above that: each speaks only for its own.
    @Test func aCoarserTileSpeaksOnlyForItsOwnGap() throws {
        let up = GroundPages.parent(Self.key), m = LocalFrame(Self.valley), n = Double(1 << 13), at = SIMD2(
            Int((m.x * n - Double(up.x)) * 4096),
            Int((m.y * n - Double(up.y)) * 4096)
        )
        let t = try Self.tile([Thing(
            layer: "place",
            points: [at],
            words: ["name:latin": "ABCDE", "class": "suburb", "rank": "5"]
        )]), s = try Self.style(), f = Self.frame(zoom: 15, pitch: 30)
        func names(_ gaps: [TileKey]) -> Int {
            WorldNames.names([], coarser: [(up, t, gaps)], s, f) { _ in 800 }.count
        }
        let beside = try #require((0 ..< 4).map { GroundPages.child(up, $0) }.first { $0 != Self.key })
        #expect(names([Self.key]) == 1 && names([beside]) == 0 && names([]) == 0)
    }

    /// Whatever comes first, an old question or the word that all has gone: of what was before nothing is left, and nothing of it is answered.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func anOldQuestionIsNotAnswered() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), maker = NameMaker(device), f = 15.0,
            tiles = [Self.key: try Self.blob([Self.quarter(
                "ABCDE",
                0,
                0
            )])]
        let first = try await Self.answer(maker, Self.ask(f, at: 1, tiles))
        #expect(first.load != nil)
        await maker.clear(for: 1)
        let old = await maker.make(try Self.ask(f, at: 2, tiles))
        #expect(old == nil)
        // (the new one can be here before the word is)
        let new = try await Self.answer(maker, Self.ask(f, at: 3, tiles, generation: 2))
        #expect(new.generation == 2 && new.load?.copies.count == 1 && new.batch.map(Self.stay) == 1)
        await maker.clear(for: 2)
        let same = try await Self.answer(maker, Self.ask(f, at: 4, tiles, shownAt: 3, generation: 2))
        #expect(same.batch == nil, "it is there")
    }

    /// Not in every frame, whatever the reason; other colours at once.
    @Test func namesAreAskedForInTheirTurn() {
        func seen(_ zoom: Double, _ style: String = "ground-light") -> NameTurn.Seen {
            .init(
                latitude: 46,
                longitude: 7,
                zoom: zoom,
                pitch: 50,
                bearing: 0,
                shift: 0,
                style: style,
                version: 0,
                land: 0
            )
        }
        var turn = NameTurn()
        #expect(turn.wait(seen(12), 5) == 0)
        turn.ask(seen(12), 5)
        #expect(turn.wait(seen(12), 5.1) == nil && turn.wait(seen(12), 9) == nil)
        #expect(abs((turn.wait(seen(13), 5.1) ?? 0) - 0.15) < 0.001 && turn.wait(seen(13), 5.3) == 0)
        #expect(turn.wait(seen(12, "ground-dark"), 5.1) == 0)
        // (not all had room in the picture)
        turn.again()
        #expect(abs((turn.wait(seen(12), 5.1) ?? 0) - 0.15) < 0.001 && turn.wait(seen(12), 5.3) == 0)
    }

    /// While a question holds the tiles nothing is put among them: what comes then is there after the answer.
    @Test func whatComesDuringAnAnswerIsThereAfterIt() throws {
        let blob = try Self.blob([Self.quarter("ABCDE", 0, 0)]), other = TileKey(3, 1, 1), none = TileKey(3, 2, 2)
        var s = NameStock()
        s.came(Self.key, blob)
        s.ask()
        s.came(other, blob)
        s.came(none, nil)
        #expect(Set(s.there.keys) == [Self.key] && s.none.isEmpty)
        s.answered()
        #expect(Set(s.there.keys) == [Self.key, other] && s.none == [none] && s.knows(none) && !s.knows(TileKey(
            3,
            3,
            3
        )))
        s.keep([other])
        #expect(Set(s.there.keys) == [other])
        // (all of it goes while a question is asked)
        s.ask()
        s.came(Self.key, blob)
        s.clear()
        s.answered()
        #expect(s.there.isEmpty && s.none.isEmpty)
    }

    /// Pictures of names on their way into the one of all: each once and in their order, but after a lost frame all of those again that may not have come.
    @Test func whatALostFrameWasToCopyIsCopiedAgain() {
        var l = NameLoads<Int>()
        var follows = false
        func due(_ finished: Int, _ failures: Int, in frame: Int) -> [Int] {
            follows = l.look(finished: finished, failures: failures)
            var out: [Int] = []
            while let n = l.next { out.append(n); l.sent(in: frame) }
            return out
        }
        l.add(1)
        #expect(due(0, 0, in: 1) == [1] && due(0, 0, in: 2) == [] && follows)
        l.add(2)
        #expect(due(1, 0, in: 3) == [2])
        // Frame 3 is lost; what came with frame 1 is there.
        l.add(3)
        #expect(due(3, 1, in: 4) == [2, 3])
        #expect(due(3, 1, in: 5) == [] && follows && due(4, 1, in: 6) == [] && follows)
        #expect(due(5, 1, in: 7) == [] && !follows, "then the map rests")
    }

    // MARK: On the screen

    /// What is held back until a test lets it go.
    private nonisolated final class Door: Sendable {
        let isOpen = Mutex(false)
        func pass() async throws {
            while !isOpen.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
        }
    }
    /// Tiles with these things in the one round the valley, and letters.
    /// - Parameters:
    ///   - letters: they wait there
    ///   - isOffline: tiles beside the one that is there cannot be had
    @MainActor private static func feed(_ things: [Thing], letters door: Door? = nil,
                                        isOffline: Bool = false) -> TileFeed
    {
        GroundDrawing.folder = folder
        let tile = packed(things), font = letters(), here = "/14/\(key.x)/\(key.y).pbf"
        return TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "names-\(UUID())"),
            fetch: { url in
                let path = url.path
                if path.hasSuffix("tiles.json") { return (Data("{}".utf8), 200) }
                if path
                    .contains("/fonts/")
                { try await door?.pass(); return path.hasSuffix("/0-255.pbf") ? (font, 200) : (
                    Data(),
                    404
                ) }
                if isOffline, !path.hasSuffix(here) { throw URLError(.notConnectedToInternet) }
                return path.hasSuffix(here) ? (tile, 200) : (Data(), 404)
            }
        )
    }
    /// A quarter: its name stands in its middle.
    private static func quarter(_ name: String, _ east: Double, _ north: Double) -> Thing {
        Thing(
            layer: "place",
            points: [at(east, north)],
            words: ["name:latin": name, "class": "suburb", "rank": "5"]
        )
    }
    /// The share of points round the middle of the screen, or so much lower, that have the letters' grey: the grid has other colours.
    @MainActor private static func letters(_ p: WorldPicture, at y: Double, grey: Double = 0x76) -> Double {
        let all = stride(from: -22.0, through: 22, by: 1)
            .flatMap { x in stride(from: -4.0, through: 4, by: 1).map { CGPoint(
                x: 201 + x,
                y: 437 + y + $0
            ) } }
        return Double(p.colours(all).count { simd_length($0 - grey / 255) < 0.05 }) / Double(all.count)
    }

    /// A map that stands still: names come with their letters, take on the dark map's colours right after, stand where the land is, not where the map's middle is,
    /// and stay when memory is short and when another page lies over the map.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func namesComeToAMapAtRest() async throws {
        // (one of them on a mountain so high that it is far above the screen, 80 metres in front of the eye)
        let middle = LocalFrame(Self.valley), part = NamePart()
        let made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0), Self.quarter("FGHIJ", 0, 400)])) {
            $0.add(GridPart(Self.valley, height: 800, heights: { middle.metres($0).y > 200 ? 4500 : 800 }))
            $0.add(part)
        }
        let p = try #require(made), camera = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)
        func seen(_ grey: Double) -> String {
            let f = p.renderer.frame
            return "letters \(Self.letters(p, at: 0, grey: grey)), names at \(part.places), settled \(part.isSettled), plane \(f?.shift ?? -1), rise \(f?.rise ?? -1), eye \(f?.eye ?? .zero)"
        }
        let came = await p.rest(camera) { Self.letters(p, at: 0) > 0.4 && part.count == 1 }
        #expect(came, "\(seen(0x76))")
        p.renderer.context.look = .dark
        #expect(await p.rest(camera) { Self.letters(p, at: 0, grey: 0x9A) > 0.4 }, "the change is not forgotten")
        p.renderer.shrink()
        p.renderer.sleep()
        var least = 1.0
        for _ in 0 ..< 60 {
            await p.draw(camera)
            least = min(least, Self.letters(p, at: 0, grey: 0x9A))
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(least > 0.4 && part.count == 1, "in no frame without it: \(least); \(seen(0x9A))")
        // Out of sight they go, and are there again after that.
        p.renderer.context.isSeen = false
        part.shrink()
        #expect(part.count == 0)
        #expect(await p.rest(camera) { Self.letters(p, at: 0, grey: 0x9A) > 0.4 })
    }

    /// The flat map's names stay until the world's own stand, whatever that waits for, and are there again before the world goes.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"),
        arguments: [false, true]
    ) func theFlatMapsNamesStayUntilOursStand(isOffline: Bool) async throws {
        let door = Door(), part = NamePart()
        let made = await WorldPicture(feed: Self.feed(
            [Self.quarter("ABCDE", 0, 0)],
            letters: door,
            isOffline: isOffline
        )) { $0.add(GridPart(Self.valley, height: 800)); $0.add(part) }
        // (however long the letters take)
        part.standing.most = .infinity
        let p = try #require(made), r = p.renderer, camera = p.camera(
            Self.valley.latitude,
            Self.valley.longitude,
            15,
            50
        )
        r.fades = true
        var told: [Bool] = []
        r.naming = { told.append($0) }
        #expect(await p.rest(camera) { r.blend == 1 })
        for _ in 0 ..< 60 {
            await p.draw(camera)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(told.isEmpty && !part.hasNames, "its letters are not there")
        door.isOpen.withLock { $0 = true }
        #expect(await p.rest(camera) { !told.isEmpty })
        #expect(told == [true] && Self.letters(p, at: 0) > 0.4)
        // (somewhere else in 3D they are the world's still)
        for _ in 0 ..< 3 { await p.draw(p.camera(Self.valley.latitude + 0.05, Self.valley.longitude, 15, 50)) }
        #expect(told == [true])
        // Hardly tilted any more they are asked for, and ours stay until those are there.
        let low = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 4)
        #expect(await p.rest(low) { told == [true, false] })
        #expect(await p.rest(low) { Self.letters(p, at: 0) > 0.4 })
        r.drawn(whole: true)
        #expect(await p.rest(low) { Self.letters(p, at: 0) < 0.1 } && r.blend == 1)
        #expect(await p.rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 0)) { r.blend == 0 })
        #expect(told == [true, false])
    }

    /// Frames of a map that moves a little in each. - Returns: whether it came to `isDone`
    @MainActor private static func move(_ p: WorldPicture, _ pitch: Double,
                                        until isDone: () -> Bool) async throws -> Bool
    {
        let began = ContinuousClock.now
        var i = 0.0
        while began.duration(to: .now) < .seconds(30) {
            i += 1
            await p.draw(p.camera(valley.latitude + i * 1e-7, valley.longitude, 15, pitch))
            if isDone() { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// A map that follows a train through a tunnel: there is always something missing and never a moment of rest, and the names change over all the same. Not before there are any: letters that are slow leave the flat map's.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"),
        arguments: [false, true]
    ) func namesChangeOverWhileTheMapMoves(hasLetters: Bool) async throws {
        let door = Door(), part = NamePart()
        door.isOpen.withLock { $0 = hasLetters }
        let made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)], letters: door, isOffline: true)) {
            $0.add(GridPart(
                Self.valley,
                height: 800
            )); $0.add(part)
        }
        let p = try #require(made), r = p.renderer
        r.fades = true
        // (with letters it is the quiet that ends the wait; without them the limit is over at once)
        part.standing.most = hasLetters ? .infinity : 0
        var told: [Bool] = []
        r.naming = { told.append($0) }
        if !hasLetters {
            #expect(try await Self.move(p, 50) { r.blend == 1 })
            var frames = 0
            #expect(try await Self.move(p, 50) { frames += 1; return frames > 40 })
            #expect(told.isEmpty && !part.hasNames, "there would be none at all")
            door.isOpen.withLock { $0 = true }
        }
        #expect(try await Self.move(p, 50) { !told.isEmpty })
        #expect(told == [true] && Self.letters(p, at: 0) > 0.4)
        r.context.feed.rest()
        door.isOpen.withLock { $0 = true }
    }

    /// Something else that is loaded, houses for one, is nothing the names wait for.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func namesWaitForNothingButTheirOwn() async throws {
        let part = NamePart(), door = Door(), inner = Self.feed([Self.quarter("ABCDE", 0, 0)], isOffline: true).fetch
        let feed = TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "names-\(UUID())"),
            fetch: { url in
                if url.path.contains("/9/") { try await door.pass() }
                return try await inner(url)
            }
        )
        let other = feed.add(VectorSource(name: "base")) { _, _ in }
        let made = await WorldPicture(feed: feed) { $0.add(GridPart(Self.valley, height: 800)); $0.add(part) }
        let p = try #require(made), r = p.renderer
        part.standing.most = .infinity
        feed.want(other, [TileQueue.Wish(key: TileKey(9, 266, 180), rank: 0)])
        #expect(await p.rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)) { part.hasNames })
        #expect(feed.isBusy && r.blend == 1)
        feed.rest()
        door.isOpen.withLock { $0 = true }
    }

    /// The flat map moved on a slow network never has all of its tiles: ours go all the same, or both would be seen for good.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func ourNamesGoThoughTheFlatMapIsNeverWhole() async throws {
        let part = NamePart(),
            made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)])) { $0.add(GridPart(
                Self.valley,
                height: 800
            )); $0.add(part) }
        let p = try #require(made), r = p.renderer
        r.fades = true
        var told: [Bool] = []
        r.naming = { told.append($0) }
        #expect(await p
            .rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)) { told == [true] && Self.letters(
                p,
                at: 0
            ) > 0.4 })
        r.drawn(whole: false)
        (r.returns, r.flatReturns) = (0, 1e6)
        let low = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 4)
        #expect(
            await p.rest(low) { told == [true, false] } && Self.letters(p, at: 0) > 0.4,
            "not before the flat map is asked"
        )
        // (a frame it had begun before that)
        r.drawn(whole: true)
        for _ in 0 ..< 20 { await p.draw(low) }
        #expect(Self.letters(p, at: 0) > 0.4, "nor before it is back itself")
        r.flatReturns = 0
        #expect(await p.rest(low) { Self.letters(p, at: 0) < 0.1 } && r.blend == 1)
    }

    /// The world hides the flat map before it has names of its own: a frame the flat map had begun before it was asked for is none with all of it.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aFrameBegunBeforeIsNotWaitedFor() async throws {
        final class Mute: WorldPart {
            func build(_ gpu: WorldGPU) async throws {}
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ encoder: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            var hasNames: Bool { false }
        }
        let made = await WorldPicture(feed: Self.feed([])) { $0.add(GridPart(Self.valley, height: 800)); $0.add(Mute())
        }
        let p = try #require(made), r = p.renderer, flat = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 0)
        (r.fades, r.flatReturns) = (true, 1e6)
        var told: [Bool] = [], named = 0
        (r.covering, r.naming) = ({ told.append($0) }, { _ in named += 1 })
        #expect(await p.rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)) { told == [true] })
        #expect(await p.rest(flat) { told == [true, false] })
        r.drawn(whole: true)
        for _ in 0 ..< 20 { await p.draw(flat) }
        #expect(r.blend == 1 && named == 0)
        r.drawn(whole: true)
        #expect(await p.rest(flat) { r.blend == 0 })
    }

    /// Moved to where the ground has no pictures the world makes room for the flat map, though that is not whole itself, and comes back when it has some. The app has no picture of
    /// the flat map to lay on the land (`FlatSight`).
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theWorldStepsAsideWhereItHasNoGround() async throws {
        let ground = GridPart(Self.valley, height: 800), made = await WorldPicture(feed: Self.feed([])) { $0.add(ground)
        }
        let p = try #require(made), r = p.renderer,
            camera = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)
        (r.fades, r.flatReturns, p.flat, p.flatIsWhole) = (true, 1e6, { _, _ in }, false)
        var told: [Bool] = [], isHeld = false
        (r.covering, r.isHeld) = ({ told.append($0) }, { isHeld })
        #expect(!r.context.sight.isPossible)
        #expect(await p.rest(camera) { told == [true] })
        // (for a moment, as on a quick way over the map; and under a finger)
        ground.isLost = true
        for _ in 0 ..< 3 { await p.draw(camera) }
        ground.isLost = false
        for _ in 0 ..< 5 { await p.draw(camera) }
        #expect(told == [true] && r.blend == 1)
        (ground.isLost, isHeld) = (true, true)
        for _ in 0 ..< 100 { await p.draw(camera); try await Task.sleep(for: .milliseconds(10)) }
        #expect(told == [true] && r.blend == 1)
        isHeld = false
        #expect(await p.rest(camera) { r.blend == 0 && told == [true, false] })
        // (longer than it would take to come and to go once more)
        var most = 0.0
        for _ in 0 ..< 150 {
            await p.draw(camera)
            most = max(most, r.blend)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(most == 0 && told == [true, false], "there is no ground yet")
        ground.isLost = false
        #expect(await p.rest(camera) { r.blend == 1 && told == [true, false, true] })
    }

    /// Left behind another page it goes at once. The next time the flat map was under it all along: nothing is waited for.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aWorldThatHidNothingGoesAtOnce() async throws {
        let made = await WorldPicture(feed: Self.feed([])) { $0.add(GridPart(Self.valley, height: 800)) }
        let p = try #require(made), r = p.renderer
        (r.fades, r.flatReturns) = (true, 1e6)
        var told: [Bool] = []
        r.covering = { told.append($0) }
        func camera(_ pitch: Double) -> MapCamera {
            p.camera(Self.valley.latitude, Self.valley.longitude, 15, pitch)
        }
        #expect(await p.rest(camera(50)) { told == [true] })
        r.isBehind = true
        #expect(await p.rest(camera(0)) { r.blend == 0 && told == [true, false] })
        r.isBehind = false
        #expect(await p.rest(camera(5)) { r.blend == 1 })
        #expect(await p.rest(camera(0)) { r.blend == 0 })
        #expect(told == [true, false])
    }

    /// Names that are there are those of one place in one map's colours: in another one the flat map's stay until the new ones stand.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"),
        arguments: ["dark", "elsewhere", "back"]
    ) func oldNamesDoNotStandForNewOnes(change: String) async throws {
        let part = NamePart(),
            made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)])) { $0.add(GridPart(
                Self.valley,
                height: 800
            )); $0.add(part) }
        let p = try #require(made), r = p.renderer
        r.fades = true
        var told: [Bool] = []
        r.naming = { told.append($0) }
        // (tilted so little the flat map's are still seen)
        #expect(await p
            .rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 4)) { r.blend == 1 && part.hasNames })
        #expect(told.isEmpty)
        var to = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)
        switch change {
        case "dark": r.context.look = .dark
        case "elsewhere": to = p.camera(Self.valley.latitude + 0.05, Self.valley.longitude, 15, 50)
        default: #expect(await p.rest(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 0)) { r.blend == 0 })
        }
        p.prepare(to)
        #expect(!part.hasNames, "those are the old ones")
        #expect(await p.rest(to) { told == [true] })
        #expect(change != "dark" || Self.letters(p, at: 0, grey: 0x9A) > 0.4)
    }

    /// Without the world's names the flat map's stay, and the map is whole with those.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theFlatMapsNamesStayWhereOursCannotBeBuilt() async throws {
        final class Broken: WorldPart {
            struct Fault: Error {}
            func build(_ gpu: WorldGPU) async throws {
                throw Fault()
            }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ encoder: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            var hasNames: Bool { false }
        }
        let made = await WorldPicture(feed: Self.feed([])) {
            $0.add(GridPart(Self.valley, height: 800)); $0.add(Broken())
        }
        let p = try #require(made), r = p.renderer, camera = p.camera(
            Self.valley.latitude,
            Self.valley.longitude,
            15,
            50
        )
        r.fades = true
        var told: [Bool] = []
        r.naming = { told.append($0) }
        #expect(await p.rest(camera) { r.blend == 1 && r.isWhole })
        for _ in 0 ..< 30 { await p.draw(camera) }
        #expect(told.isEmpty && r.isWhole && r.troubles.count == 1)
    }

    /// What a world says that is gone by the time it is heard counts for nothing.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aWorldThatIsGoneSaysNothing() async throws {
        var said = 0
        // (all is built a moment before the task that built it ends, and as long as that holds the world this says nothing: then with another one)
        for _ in 0 ..< 50 {
            weak var world: WorldRenderer?
            var made = await WorldPicture(feed: Self.feed([])) { $0.add(GridPart(Self.valley, height: 800)) }
            said = 0
            do {
                let p = try #require(made)
                world = p.renderer
                (p.renderer.covering, p.renderer.naming) = ({ _ in said += 1 }, { _ in said += 1 })
                let camera = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)
                // (the frame in which both are said, and nothing between that and its end)
                for _ in 0 ..< 5 { p.prepare(camera) }
                p.renderer.end()
            }
            made = nil
            guard world == nil else { continue }
            for _ in 0 ..< 20 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(said == 0)
            return
        }
        Issue.record("it is held by something")
    }

    /// When ours stand, by the clock of the frames.
    @Test func whenNamesStand() {
        func view(_ north: Double = 0, _ style: String = "light", zoom: Double = 15) -> NameTurn.Seen {
            NameTurn.Seen(
                latitude: 46.9 + north,
                longitude: 7.4,
                zoom: zoom,
                pitch: 50,
                bearing: 0,
                shift: 500,
                style: style,
                version: 0,
                land: 0
            )
        }
        func ask(
            _ s: inout NameStanding,
            _ v: NameTurn.Seen,
            _ time: Double,
            isComing: Bool = false,
            changed: Double? = nil,
            hasSome: Bool = true,
            isOnItsWay: Bool = false
        ) -> Double? {
            s.wait(v, time, isComing: isComing, changed: changed, hasSome: hasSome, isOnItsWay: isOnItsWay)
        }
        // All is there: in the frame after the first that has it.
        var s = NameStanding()
        #expect(ask(&s, view(), 10) == nil)
        s.answered(view(), 10, isAll: true)
        #expect(ask(&s, view(), 10.01, isComing: true).map { $0 > 0 } == true)
        #expect(ask(&s, view(), 10.02, changed: 10.02).map { $0 > 0 } == true)
        #expect(ask(&s, view(), 10.03, changed: 10.02) == 0)
        // Other colours, another place, another zoom: not until the first answer to that.
        for other in [view(0, "dark"), view(0.05), view(zoom: 12)] {
            var t = s
            #expect(ask(&t, other, 11, changed: 10.02) == nil)
            t.answered(view(), 11, isAll: true)
            #expect(ask(&t, other, 11.1, changed: 10.02) == nil, "the answer to an older question")
            t.answered(other, 20, isAll: false)
            #expect(
                ask(&t, other, 20.1, changed: 10.02, isOnItsWay: true).map { $0 > 0 } == true,
                "the limit counts anew"
            )
        }
        s.begin()
        #expect(ask(&s, view(), 12, changed: 10.02) == nil)
        // Something is missing, the map moves and each answer brings other names: a second after the last of it was on its way.
        s = NameStanding()
        var time = 0.0, stood: Double?, latest: Double?
        func run(someFrom: Double = 0, isAll: Bool = false, _ isOnItsWay: (Double) -> Bool) {
            (time, stood, latest) = (0, nil, nil)
            while time < 10, stood == nil {
                time += 1 / 60.0
                if latest.map({ time - $0 >= 0.25 }) ?? true { latest = time; s.answered(
                    view(time * 1e-5),
                    time,
                    isAll: isAll
                ) }
                if ask(
                    &s,
                    view(time * 1e-5),
                    time + 0.001,
                    changed: latest,
                    hasSome: time >= someFrom,
                    isOnItsWay: isOnItsWay(time)
                ) == 0 { stood = time }
            }
        }
        run { $0 < 0.5 }
        #expect(stood.map { abs($0 - 1.5) < 0.1 } == true, "\(stood ?? -1)")
        // It never ends: after two.
        s = NameStanding()
        run { _ in true }
        #expect(stood.map { abs($0 - 2) < 0.1 } == true, "\(stood ?? -1)")
        // As long as there is none of ours the flat map's stay, and go with the first of them.
        s = NameStanding()
        run(someFrom: 6) { _ in true }
        #expect(stood.map { abs($0 - 6) < 0.1 } == true, "\(stood ?? -1)")
        // (not in the very frame in which it comes: it is not seen yet)
        s = NameStanding()
        s.answered(view(), 1, isAll: false)
        #expect(ask(&s, view(), 1.1, hasSome: false, isOnItsWay: true).map { $0 > 0 } == true)
        #expect(ask(&s, view(), 6, changed: 6, isOnItsWay: true).map { $0 > 0 } == true)
        #expect(ask(&s, view(), 6.02, changed: 6, isOnItsWay: true) == 0)
        // The letters have failed: they go with the first that comes later.
        s = NameStanding()
        run(someFrom: 99) { $0 < 0.5 }
        #expect(stood == nil, "to none at all")
        s = NameStanding()
        run(someFrom: 6) { $0 < 0.5 }
        #expect(stood.map { abs($0 - 6) < 0.1 } == true, "\(stood ?? -1)")
        // A place that has no names.
        s = NameStanding()
        run(someFrom: 99, isAll: true) { _ in false }
        #expect(stood.map { $0 < 0.1 } == true, "\(stood ?? -1)")
    }

    /// Behind another page the map falls asleep once it is whole: not before its names are the world's, and those come at once there. Else they would change in front of who opens it.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"),
        arguments: [false, true]
    ) func theMapIsNotWholeBeforeItsNamesAre(isOffline: Bool) async throws {
        let door = Door(), part = NamePart()
        let made = await WorldPicture(feed: Self.feed(
            [Self.quarter("ABCDE", 0, 0)],
            letters: door,
            isOffline: isOffline
        )) { $0.add(GridPart(Self.valley, height: 800)); $0.add(part) }
        // (however long the letters take)
        part.standing.most = .infinity
        let p = try #require(made), r = p.renderer, camera = p.camera(
            Self.valley.latitude,
            Self.valley.longitude,
            15,
            50
        )
        (r.fades, r.isBehind) = (true, true)
        var told: [Bool] = [], late = Set<Double>(), early = 0
        r.naming = { told.append($0) }
        #expect(await p.rest(camera) { r.blend == 1 })
        door.isOpen.withLock { $0 = true }
        #expect(await p.rest(camera) {
            if part.hasNames, told.isEmpty, let f = r.frame { late.insert(f.time) }
            if told.isEmpty, r.isWhole || r.hasWhatThereIs { early += 1 }
            return r.isWhole && r.hasWhatThereIs
        })
        #expect(told == [true] && early == 0, "\(told), \(early) times too early")
        #expect(late.count < 4, "no fade: \(late.count) frames")
    }

    /// Coming, both are seen only while ours fade in; going, ours stay until the flat map has drawn its own again.
    @Test func oneTakesTheOthersPlace() {
        var n = NameShift()
        #expect(!n.frame(isWanted: true, hasNames: false, step: 0.5) && n.share == 0 && !n.isOurs)
        #expect(n.frame(isWanted: true, hasNames: true, step: 0.5) && n.share == 0.5 && !n.isOurs)
        // (the map has moved on, and new ones are on their way: they come in all the same)
        #expect(!n.frame(isWanted: true, hasNames: false, step: 0.5) && n.share == 1 && n.isOurs)
        n.flatIsThere()
        #expect(
            !n.frame(isWanted: false, hasNames: true, step: 0.5) && n.share == 1 && !n.isOurs,
            "the flat map's are asked for"
        )
        n.flatIsThere()
        #expect(n.frame(isWanted: false, hasNames: true, step: 0.5) && n.share == 0.5)
        #expect(!n.frame(isWanted: false, hasNames: true, step: 0.5) && n.share == 0)
    }

    /// The world's big buffers are full: names do not need them, and one that is seen does not go. A frame that asks just as all of it goes gets nothing old, and names come again after that.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func namesComeWhereThereIsNoRoomForMore() async throws {
        let part = NamePart(),
            made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)])) { $0.add(GridPart(
                Self.valley,
                height: 800
            )); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50)
        p.renderer.gpu.arena.limit = 0
        #expect(await p.rest(camera) { Self.letters(p, at: 0) > 0.4 && part.isSettled })
        p.renderer.context.look = .dark
        #expect(await p.rest(camera) { Self.letters(p, at: 0, grey: 0x9A) > 0.4 && part.isSettled })
        // An answer is on its way when all of it goes.
        p.renderer.context.look = .light
        p.prepare(camera)
        #expect(!part.isSettled)
        p.renderer.context.isSeen = false
        part.shrink()
        for _ in 0 ..< 40 {
            #expect(part.count == 0)
            try await Task.sleep(for: .milliseconds(5))
        }
        await p.draw(camera)
        #expect(part.count == 0, "the old answer is not shown")
        #expect(await p.rest(camera) { Self.letters(p, at: 0) > 0.4 && part.count == 1 })
    }

    /// The whole way: tiles and letters are asked for, and the name stands upright at its place, however the map is turned; beside a stop it is moved, and it goes when there is no room.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aNameIsDrawnAtItsPlace() async throws {
        let part = NamePart(),
            made = await WorldPicture(feed: Self.feed([Self.quarter("ABCDE", 0, 0)])) { $0.add(GridPart(
                Self.valley,
                height: 800
            )); $0.add(part) }
        let p = try #require(made)
        #expect(p.renderer.troubles == [])
        func letters(at y: Double) -> Double {
            Self.letters(p, at: y)
        }
        func draw(_ bearing: Double, _ isThere: () -> Bool) async throws {
            for _ in 0 ..< 600 {
                await p.draw(p.camera(Self.valley.latitude, Self.valley.longitude, 15, 50, bearing))
                if part.isSettled, isThere() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        for bearing in [0.0, 90, 215] {
            try await draw(bearing) { letters(at: 0) > 0.4 }
            #expect(part.count == 1 && letters(at: 0) > 0.4 && letters(at: 40) < 0.1, "\(bearing): \(letters(at: 0))")
        }
        let stop = WorldSign(at: Self.valley, area: CGRect(x: -30, y: 3, width: 60, height: 8))
        #expect(part.stand(beside: [stop], labels: []) && !part.stand(beside: [stop], labels: []))
        try await draw(0) { letters(at: -13) > 0.4 && letters(at: 0) < 0.3 }
        #expect(letters(at: -13) > 0.4)
        _ = part.stand(beside: [], labels: [CGRect(x: 0, y: 0, width: 402, height: 874)])
        try await draw(0) { letters(at: 0) < 0.1 && letters(at: -13) < 0.1 }
        #expect(letters(at: 0) < 0.1 && letters(at: -13) < 0.1)
        // …and there again after its memory was given back.
        _ = part.stand(beside: [], labels: [])
        p.renderer.shrink()
        try await draw(0) { letters(at: 0) > 0.4 }
        #expect(letters(at: 0) > 0.4)
    }
}
