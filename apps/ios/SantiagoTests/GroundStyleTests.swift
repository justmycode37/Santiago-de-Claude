// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The flat map's style and swisstopo's vector tiles, as the ground of the world reads them.
@MainActor struct GroundStyleTests {
    /// A tile with one layer "transportation" of one line and one area, in the format of vector tiles.
    /// - Parameter line: where it begins, and each step from there
    static func tile(
        _ key: String = "class",
        _ value: String = "motorway",
        line way: [(Int, Int)] = [(10, 20), (5, 0), (-3, 7)]
    ) -> Data {
        func number(_ v: UInt64) -> [UInt8] {
            var v = v,
                out: [UInt8] = []; repeat
            {
                out.append(UInt8(v & 0x7f) | (v > 0x7f ? 0x80 : 0)); v >>= 7
            } while v > 0; return out
        }
        func field(_ n: UInt64, _ b: [UInt8]) -> [UInt8] {
            number(n << 3 | 2) + number(UInt64(b.count)) + b
        }
        func zig(_ v: Int) -> [UInt8] {
            number(UInt64(bitPattern: Int64(v << 1 ^ v >> 63)))
        }
        let steps = way.dropFirst().flatMap { zig($0.0) + zig($0.1) },
            line = field(2, [0, 0, 1, 1]) + [0x18, 2] + field(
                4,
                number(9) + zig(way[0].0) + zig(way[0].1) + number(UInt64(way.count - 1) << 3 | 2) + steps
            )
        let area = field(2, [0, 2]) + [0x18, 3] + field(
            4,
            number(9) + zig(0) + zig(0) + number(3 << 3 | 2) + zig(8) + zig(0) + zig(0) + zig(8) + zig(-8) + zig(0) +
                number(15)
        )
        let point = [0x18, 1] + field(4, number(9) + zig(1) + zig(1))
        let layer = field(1, Array("transportation".utf8)) + field(2, line) + field(2, area) + field(2, point) + field(
            3,
            Array(key.utf8)
        ) + field(3, Array("layer".utf8))
            + field(4, field(1, Array(value.utf8))) + field(4, [0x20, 1]) + field(4, field(1, Array("path".utf8))) +
            [0x28] + number(4096) + [
                0x78,
                2
            ]
        return Data(field(3, layer))
    }

    static func rule(_ json: String) throws -> GroundStyle.Rule {
        let s =
            try GroundStyle(
                Data(#"{"layers":[{"id":"a","type":"line","source":"base","source-layer":"transportation","paint":{"line-width":\#(json)}}]}"#
                    .utf8)
            )
        return try #require(s.layers.first, "\(s.left)").width
    }
    static func value(_ json: String, zoom: Double = 12, feature: Int = 0) throws -> MapValue {
        let l = try #require(VectorTile(tile()).layers["transportation"])
        return try rule(json).value(GroundStyle.Scene(zoom: zoom, layer: l, feature: l.features[feature]))
    }

    @Test func aVectorTileIsRead() throws {
        let l = try #require(VectorTile(Self.tile()).layers["transportation"])
        #expect(l.features.count == 2 && l.extent == 4096)
        #expect(l.points[l.lines[0]].map { [$0.x, $0.y] } == [[10, 20], [15, 20], [12, 27]])
        #expect(l.features[1].kind == .area && l.features[1].high == SIMD2(8, 8))
        #expect(l.value(l.features[0], "class") == .text("motorway") && l.value(l.features[0], "layer") == .number(1))
        #expect(l.value(l.features[1], "class") == .text("path") && l.value(l.features[1], "layer") == .none)
        #expect(try VectorTile(Self.tile(), names: ["water"]).layers.isEmpty)
    }

    /// Cut off or with a byte wrong it is refused or read, never a crash.
    @Test func brokenVectorTilesDoNotCrash() {
        let good = Self.tile()
        for n in 0 ..< good.count { _ = try? VectorTile(good.prefix(n)) }
        for i in 0 ..< good
            .count { for x: UInt8 in [0x80, 0x7f, 0x01] { var d = good; d[i] ^= x; _ = try? VectorTile(d) } }
    }

    @Test func rulesAreMapLibres() throws {
        #expect(try Self.value(#"["interpolate",["linear"],["zoom"],10,1,14,3]"#) == .number(2))
        #expect(try Self.value(#"["interpolate",["exponential",2],["zoom"],11,0,13,3]"#) == .number(1))
        #expect(try Self.value(#"{"base":1,"stops":[[10,0],[14,8]]}"#) == .number(4))
        #expect(try Self.value(#"["match",["get","class"],["trunk","motorway"],5,"path",2,1]"#) == .number(5))
        #expect(try Self
            .value(#"["match",["get","class"],["trunk","motorway"],5,"path",2,1]"#, feature: 1) == .number(2))
        #expect(try Self.value(#"["case",["has","layer"],[">",["get","layer"],0],false]"#) == .flag(true))
        #expect(try Self.value(#"["step",["zoom"],1,12,2,14,3]"#) == .number(2))
        #expect(try Self.value(#"["match",["%",["to-number",["get","layer"]],100],1,7,0]"#) == .number(7))
        #expect(try Self.value(#"["match",["to-string",["get","layer"]],["1"],7,0]"#) == .number(7))
        #expect(try Self.value(#"["==",["typeof",["get","class"]],"string"]"#) == .flag(true))
        // Old filters: the first word is a property, and one that is missing is not equal to anything.
        #expect(try Self
            .value(#"["all",["in","class","motorway","trunk"],["==","$type","LineString"],["!in","layer",2,3]]"#) ==
            .flag(true))
        #expect(try Self.value(#"["!=","layer",1]"#, feature: 1) == .flag(true))
        #expect(try Self.value(#"[">","layer",0]"#, feature: 1) == .flag(false))
    }

    /// What it does not know is left out and said, the rest is drawn.
    /// Light and dark have different layers, but share the tiles they are drawn from: going from one to the other and back draws the same page.
    @Test func lightAndDarkDoNotMix() async throws {
        func style(_ layers: [(kind: String, name: String, colour: String)]) throws -> GroundStyle {
            try GroundStyle(Data(("{\"layers\":[" + layers.map {
                #"{"id":"\#($0.name)","type":"\#($0.kind)","source":"base","source-layer":"transportation","filter":["==",["get","class"],"\#($0.name)"],"paint":{"\#($0.kind)-color":"\#($0.colour)"\#($0.kind == "line" ? #","line-width":4"# : "")}}"#
            }.joined(separator: ",") + "]}").utf8))
        }
        let styles = [
            false: try style([("line", "motorway", "#ff0000"), ("fill", "path", "#00ff00")]),
            true: try style([("fill", "path", "#0000ff"), ("line", "motorway", "#ffff00")])
        ]
        let page = TileKey(18, 0, 0), blob = try #require(try VectorSource(name: "base").decode(Self.tile(), page)),
            size = GroundPages.full * GroundPages.full * 4
        func draw(_ d: GroundDrawing, _ dark: Bool) async -> Data {
            let m = GroundMaker.Memory(to: .allocate(byteCount: size, alignment: 16))
            defer { m.to.deallocate() }
            memset(m.to, 0, size)
            _ = await d.map(page, dark: dark, base: blob, relief: nil, m)
            return Data(bytes: m.to, count: size)
        }
        let light = await draw(GroundDrawing(styles), false), dark = await draw(GroundDrawing(styles), true),
            both = GroundDrawing(styles)
        #expect(Set(light).count > 2 && Set(dark).count > 2 && light != dark)
        for _ in 0 ..< 2 {
            #expect(await draw(both, false) == light)
            #expect(await draw(both, true) == dark)
        }
    }

    /// A path is as wide as a path from close by, however many points the flat map gives it; from afar, and for a road, it stays as the flat map has it.
    @Test func aPathIsNotAsWideAsARoad() async throws {
        func style(_ name: String, _ width: Double) throws -> GroundStyle {
            try GroundStyle(
                Data(##"{"layers":[{"id":"\##(name)","type":"line","source":"base","source-layer":"transportation","filter":["==",["get","class"],"motorway"],"paint":{"line-width":\##(width),"line-color":"#ff0000"}}]}"##
                    .utf8)
            ).world(dark: false)
        }
        let dashed = #"{"layers":[{"id":"tunnel","type":"line","source":"base","source-layer":"transportation","paint":{"line-width":9,"line-dasharray":[2,1]}},{"id":"road","type":"line","source":"base","source-layer":"transportation","paint":{"line-width":9}},{"id":"road_pedestrian","type":"line","source":"base","source-layer":"transportation","paint":{"line-width":9}}]}"#
        let world = try GroundStyle(Data(dashed.utf8)).world(dark: false)
        #expect(["tunnel", "road", "road_pedestrian"].map { n in world.layers.first { $0.name == n }?.widest } == [
            1.5,
            nil,
            1.5
        ])

        let size = GroundPages.full * GroundPages.full * 4, blob = try #require(try VectorSource(name: "base").decode(
            Self.tile(),
            TileKey(14, 0, 0)
        ))
        /// How many pixels are red.
        func red(_ page: TileKey, _ name: String, _ width: Double) async throws -> Int {
            let s = try style(name, width)
            let m = GroundMaker.Memory(to: .allocate(byteCount: size, alignment: 16))
            defer { m.to.deallocate() }
            memset(m.to, 0, size)
            _ = await GroundDrawing([false: s]).map(page, dark: false, base: blob, relief: nil, m)
            let px = m.to.bindMemory(to: UInt32.self, capacity: size / 4)
            return (0 ..< size / 4).count { px[$0] >> 16 & 0xff > 128 && px[$0] & 0xff < 64 }
        }
        // (in the middle of Switzerland: a pixel is 0.2 m in the first, 3.3 m in the second)
        let near = TileKey(18, 16 * 8500, 16 * 5767), far = TileKey(14, 8500, 5767)
        let wide = try await red(near, "road", 10), narrow = try await red(near, "road_pedestrian", 10),
            same = try await red(
                near,
                "road",
                1.5 / 0.2036 / GroundDrawing.points
            )
        #expect(narrow * 2 < wide && abs(narrow - same) < 12, "\(wide) \(narrow) \(same)")
        let afar = try await red(far, "road_pedestrian", 0.8), before = try await red(far, "road", 0.8)
        #expect(afar == before)
    }

    /// The near pages leave out what a bridge carries that is drawn for itself; from afar it stays in the picture, and always what is on the land and a bridge the app has none of.
    @Test func bridgesLeaveTheNearPages() async throws {
        // (the tile's area has a line round it, too: that is no bridge)
        let s =
            try GroundStyle(
                Data(##"{"layers":[{"id":"road","type":"line","source":"base","source-layer":"transportation","filter":["!=",["get","brunnel"],"path"],"paint":{"line-width":9,"line-color":"#ff0000"}}]}"##
                    .utf8)
            ), size = GroundPages.full * GroundPages.full * 4
        // (the line of the tile, and a deck along it or elsewhere)
        let key = TileKey(14, 8500, 5767), r = GroundPages.rect(key)
        func decks(_ y: Double) throws -> BridgeIndex {
            let line = [-20.0, 40].map { x in
                let n = r.north + r.width * y / 4096, p = CLLocationCoordinate2D(
                    latitude: atan(sinh(.pi * (1 - 2 * n))) * 180 / .pi,
                    longitude: (r.west + r.width * x / 4096) * 360 - 180
                ), m = BridgeTests.frame.metres(p)
                return SIMD3(m.x, m.y, 500)
            }
            return try BridgeTests.index([BridgeTests.Piece(way: 2, width: 12, line: line)])
        }
        let there = try decks(20), elsewhere = try decks(400)
        func isDrawn(_ value: String, _ level: Int, decks: BridgeIndex?) async throws -> Bool {
            let blob = try #require(try VectorSource(name: "base").decode(Self.tile("brunnel", value), key)),
                m = GroundMaker.Memory(to: .allocate(
                    byteCount: size,
                    alignment: 16
                ))
            defer { m.to.deallocate() }
            memset(m.to, 0, size)
            _ = await GroundDrawing([false: s]).map(
                TileKey(level, Int(key.x) << (level - 14), Int(key.y) << (level - 14)),
                dark: false,
                decks: decks,
                base: blob,
                relief: nil,
                m
            )
            let px = m.to.bindMemory(to: UInt32.self, capacity: size / 4)
            return (0 ..< size / 4).contains { px[$0] >> 16 & 0xff > 128 && px[$0] & 0xff < 64 }
        }
        #expect(try await isDrawn("bridge", BridgePart.level, decks: nil))
        #expect(try await isDrawn("tunnel", BridgePart.level, decks: there))
        #expect(try await isDrawn("bridge", BridgePart.level, decks: there) == false)
        #expect(try await isDrawn("bridge", BridgePart.level, decks: elsewhere))
        #expect(try await isDrawn("bridge", BridgePart.level - 1, decks: there))
        // A page from further away is the same whether a near one of the same tile was drawn before or not: what its bridges cut off is for the near ones only.
        let blob = try #require(try VectorSource(name: "base").decode(Self.tile("brunnel", "ford"), key)),
            cut = try BridgeTests.index([BridgeTests.Piece(
                way: 2,
                width: 12,
                isCut: true,
                line: try decks(20).file.points.map { let m = BridgeTests.frame.metres(
                    BridgeFile.place($0)
                ); return SIMD3(
                    m.x,
                    m.y,
                    500
                ) }
            )])
        func far(after near: Bool) async throws -> Data {
            let d = GroundDrawing([false: s]), m = GroundMaker.Memory(to: .allocate(byteCount: size, alignment: 16))
            defer { m.to.deallocate() }
            for level in near ? [BridgePart.level, BridgePart.level - 1] : [BridgePart.level - 1] {
                memset(m.to, 0, size)
                _ = await d.map(
                    TileKey(level, Int(key.x) << (level - 14), Int(key.y) << (level - 14)),
                    dark: false,
                    decks: cut,
                    base: blob,
                    relief: nil,
                    m
                )
            }
            return Data(bytes: m.to, count: size)
        }
        let alone = try await far(after: false), second = try await far(after: true)
        #expect(alone == second)
    }

    /// A road that ends at a bridge ends there, also with its round end: that is not half its width further, under the bridge. Its other end, and a line that is not marked, stay as they are.
    @Test func aRoadEndsWhereItsBridgeBegins() {
        let points = [SIMD2<Int32>(0, 0), SIMD2(10, 0), SIMD2(100, 0), SIMD2(0, 50), SIMD2(8, 50)]
        func ends(_ marks: [UInt8]) -> [[SIMD2<Int32>]] {
            let s = GroundDrawing.shortened(
                points,
                [0 ..< 3, 3 ..< 5],
                marks,
                by: 15
            ); return s.lines.map { Array(s.points[$0]) }
        }
        #expect(ends([0, 0]) == [[SIMD2(0, 0), SIMD2(10, 0), SIMD2(100, 0)], [SIMD2(0, 50), SIMD2(8, 50)]])
        // (over a point of it, too; and a short one keeps most of what it has)
        #expect(ends([1, 2]) == [[SIMD2(15, 0), SIMD2(100, 0)], [SIMD2(0, 50), SIMD2(5, 50)]])
        #expect(ends([3, 0])[0] == [SIMD2(15, 0), SIMD2(85, 0)])
    }

    /// The app's own two styles, softened for the world: a track is a pale bed with rails near by and one line from afar, never both, and the edge of a road is a little wider than the road.
    @Test(arguments: [false, true]) func tracksAndRoadsAreSoft(_ dark: Bool) throws {
        let json = #"{"layers":[{"id":"road_casing","type":"line","source":"base","source-layer":"transportation","paint":{"line-width":9}},{"id":"road_fill","type":"line","source":"base","source-layer":"transportation","paint":{"line-width":4}},{"id":"public_transport","type":"line","source":"base","source-layer":"transportation","filter":["in","class","rail","transit"],"paint":{"line-width":2}}]}"#
        let s = try GroundStyle(Data(json.utf8)).world(dark: dark),
            names = s.layers.filter { $0.from == "transportation" }.map(\.name)
        #expect(names == [
            "road_casing",
            "road_fill",
            "public_transport",
            "public_transport",
            "public_transport-bed",
            "public_transport-rails",
            "public_transport-gap"
        ])
        let tracks = s.layers.filter { $0.name.hasPrefix("public_transport") }
        #expect(tracks[0].most == tracks[2].least && tracks[1].least == tracks[2].least && tracks.dropFirst(2)
            .allSatisfy { $0.metres != nil })
        #expect(s.layers.first { $0.name == "road_casing" }?.round != nil && s.layers
            .filter { $0.from == "transportation" }.allSatisfy { $0.bend > 0 })
    }

    /// A line of three points: it begins and ends where it did, cuts the corner by less than the bend is long, and what is straight stays straight.
    @Test func cornersBecomeBends() {
        let points: [SIMD2<Int32>] = [SIMD2(0, 0), SIMD2(100, 0), SIMD2(150, 87), SIMD2(200, 174)],
            path = CGMutablePath()
        GroundDrawing.bent(0 ..< 4, points, 20, tight: 3, isRing: false, path) { CGPoint(
            x: Double($0.x),
            y: Double($0.y)
        ) }
        #expect(path.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 200, height: 174) && path.currentPoint == CGPoint(
            x: 200,
            y: 174
        ))
        let wide = path.copy(strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        #expect(!wide.contains(CGPoint(x: 100, y: 0)) && wide.contains(CGPoint(x: 80, y: 0)) && wide.contains(CGPoint(
            x: 150,
            y: 87
        )))
        // A square stays closed, and only its tips go.
        let ring = CGMutablePath()
        GroundDrawing.bent(
            0 ..< 4,
            [SIMD2(0, 0), SIMD2(100, 0), SIMD2(100, 100), SIMD2(0, 100)],
            20,
            tight: 3,
            isRing: true,
            ring
        ) { CGPoint(x: Double($0.x), y: Double($0.y)) }
        ring.closeSubpath()
        #expect(ring.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 100, height: 100) && ring.contains(CGPoint(
            x: 97,
            y: 97
        )) && !ring.contains(CGPoint(x: 99.7, y: 99.7)))
    }

    @Test func unknownRulesAreSaid() throws {
        let s =
            try GroundStyle(
                Data(##"{"layers":[{"id":"g","type":"background","paint":{"background-color":"#F8F8F8"}},{"id":"a","type":"fill","source":"base","source-layer":"x","paint":{"fill-color":["magic",1]}},{"id":"b","type":"fill","source":"base","source-layer":"y","paint":{"fill-color":"rgba(255,0,0,0.5)"}}]}"##
                    .utf8)
            )
        #expect(s.layers.map(\.name) == ["b"] && s.left.count == 1)
        #expect(abs(s.ground.x - 248 / 255) < 0.001)
    }

    /// Where swisstopo has no photo the ground is the flat map's green, in light and dark: no white town behind the border.
    @MainActor @Test func whereThereIsNoPhotoItIsGreen() {
        for l in [WorldLook.light, .dark] {
            var l = l
            #expect(GroundPicture.plain(l) != WorldLook.rgb(0x5A6A54))
            l.satellite = true
            #expect(GroundPicture.plain(l) == SIMD3<Float>(90, 106, 84) / 255)
        }
        // Lyon's side of Geneva and Como have photos, Milan's south has none.
        let b = GroundMaker.Kind.photo.bounds
        func has(_ lat: Double, _ lon: Double) -> Bool {
            let x = LocalFrame.x(lon),
                y = LocalFrame.y(lat); return x > b.west && x < b
                .east && y > b.north && y < b.south
        }
        #expect(has(46.2, 5.0) && has(45.81, 9.08) && has(48.7, 11.5) && !has(45.1, 9.2) && !has(48.8, 9.2))
    }

    /// Encodes a vector tile containing a single area layer (`layerName`) with the given clockwise polygon rings (extent 4096).
    private static func areaTile(layerName: String, polygons: [[(Int, Int)]]) -> Data {
        func number(_ v: UInt64) -> [UInt8] {
            var v = v,
                out: [UInt8] = []; repeat
            {
                out.append(UInt8(v & 0x7f) | (v > 0x7f ? 0x80 : 0)); v >>= 7
            } while v > 0; return out
        }
        func field(_ n: UInt64, _ b: [UInt8]) -> [UInt8] {
            number(n << 3 | 2) + number(UInt64(b.count)) + b
        }
        func zig(_ v: Int) -> [UInt8] {
            number(UInt64(bitPattern: Int64(v << 1 ^ v >> 63)))
        }
        var layerBytes = field(1, Array(layerName.utf8))
        for ring in polygons {
            guard ring.count >= 3 else { continue }
            var geom = number(9) + zig(ring[0].0) + zig(ring[0].1)
            geom += number(UInt64(ring.count - 1) << 3 | 2)
            for i in 1 ..< ring.count {
                geom += zig(ring[i].0 - ring[i - 1].0) + zig(ring[i].1 - ring[i - 1].1)
            }
            geom += number(15)
            let feat: [UInt8] = [0x18, 3] + field(4, geom)
            layerBytes += field(2, feat)
        }
        layerBytes += [0x28] + number(4096) + [0x78, 2]
        return Data(field(3, layerBytes))
    }

    /// Adjacent water polygons meeting at a 3-way river confluence (like Vorderrhein / Hinterrhein / Rhein at Reichenau) or a T-junction
    /// must leave zero background-colored slivers or anti-aliased seam hairlines in light and dark styles, while free shoreline corners still bend smoothly.
    @Test(arguments: [false, true]) func adjacentWaterPolygonsLeaveNoSliversOrHairlines(_ dark: Bool) async throws {
        // Three adjacent water polygons meeting at a 3-way confluence `(512, 512)` (quadrant (0,0) of z14 -> z16 page center (264, 264)):
        // - Upper-left river (`A`): turns ~107° at `(512, 512)`
        // - Upper-right river (`B`): turns ~66° at `(512, 512)`
        // - Lower river (`C`): passes nearly straight (173°) across `(512, 512)`
        // Plus a T-junction tributary (`D`) meeting `C`'s straight southern bank at `y = 740` with no shared vertex on `C`.
        // Also an isolated pond (`E`) at `(100..250, 100..250)` with free 90° outer corners to verify shoreline rounding stays active.
        let polyA: [(Int, Int)] = [(320, 280), (540, 280), (512, 512), (320, 490)]
        let polyB: [(Int, Int)] = [(540, 280), (720, 280), (720, 540), (512, 512)]
        let polyC: [(Int, Int)] = [(320, 490), (512, 512), (720, 540), (720, 740), (320, 740)]
        let polyD: [(Int, Int)] = [(430, 740), (590, 740), (590, 890), (430, 890)]
        let polyE: [(Int, Int)] = [(100, 100), (250, 100), (250, 250), (100, 250)]
        let raw = Self.areaTile(layerName: "water", polygons: [polyA, polyB, polyC, polyD, polyE])

        // 1. Direct verification of `pinnedAreaVertices`: shared confluence/seam + T-junction vertices pinned; free pond corners unpinned.
        let vt = try #require(VectorTile(raw).layers["water"])
        let pinned = GroundDrawing.pinnedAreaVertices(layer: vt, features: [0, 1, 2, 3, 4])
        #expect(pinned.contains(SIMD2(512, 512)), "3-way confluence vertex must be pinned")
        #expect(
            pinned.contains(SIMD2(540, 280)) && pinned.contains(SIMD2(320, 490)) && pinned.contains(SIMD2(720, 540)),
            "shared seam vertices must be pinned"
        )
        #expect(
            pinned.contains(SIMD2(430, 740)) && pinned.contains(SIMD2(590, 740)),
            "T-junction vertices touching another water edge must be pinned"
        )
        #expect(
            !pinned.contains(SIMD2(100, 100)) && !pinned.contains(SIMD2(250, 250)),
            "free shoreline corners must stay unpinned so bending softens them"
        )

        // 2. Render full z16 page (Reichenau latitude, `bend = 4 m / 0.83 m/px ≈ 4.8 px > 0.7`, `scale = 0.5`) through `GroundDrawing.map` + `GroundDrawing.water`.
        let bg = dark ? "#151515" : "#F8F8F8"
        let waterHex = dark ? "#1A2B33" : "#D9E7ED"
        let styleJSON = """
        {"layers":[
          {"id":"bg","type":"background","paint":{"background-color":"\(bg)"}},
          {"id":"water","type":"fill","source":"base","source-layer":"water","paint":{"fill-color":"\(waterHex)"}}
        ]}
        """
        let style = try GroundStyle(Data(styleJSON.utf8)).world(dark: dark)
        let page = TileKey(16, 8620 << 2,
                           5774 <<
                               2) // quadrant (0, 0) of z14 (8620, 5774) -> MVT 0..1024 maps to page 0..512 (scale = 0.5)
        let blob = try #require(try VectorSource(name: "base").decode(raw, GroundPages.parent(page, up: 2)))
        let full = GroundPages.full, size = full * full * 4
        let mem = GroundMaker.Memory(to: .allocate(byteCount: size, alignment: 16))
        defer { mem.to.deallocate() }
        memset(mem.to, 0, size)
        _ = await GroundDrawing([dark: style]).map(page, dark: dark, base: blob, relief: nil, mem)
        let px = mem.to.bindMemory(to: UInt32.self, capacity: full * full)

        // Convert MVT coords (0..1024) to page buffer pixels (`scale = 0.5`, `GroundPages.margin = 8`).
        let m = GroundPages.margin
        func toPixel(_ mx: Int, _ my: Int) -> (Int, Int) {
            (m + mx / 2, m + my / 2)
        }
        let waterRGB: UInt32 = {
            let c = SIMD3<UInt32>(SIMD3<Float>(style.water.x, style.water.y, style.water.z) * 255 + 0.5)
            return c.x << 16 | c.y << 8 | c.z
        }()
        func isPureWater(_ x: Int, _ y: Int) -> Bool {
            // (a step beside it along a seam: nobody sees that, but it has to count as water)
            let v = px[y * full + x]
            for shift: UInt32 in [0, 8, 16] {
                let own = Int((v >> shift) & 0xff), water = Int((waterRGB >> shift) & 0xff)
                if abs(own - water) > 1 { return false }
            }
            return (v >> 24) == 0xff
        }

        // Check entire 3-way confluence interior box (`x in 360..680`, `y in 320..700`) — covers `(512, 512)` and all 3 radiating shared seams!
        let (x0, y0) = toPixel(360, 320), (x1, y1) = toPixel(680, 700)
        var nonWaterConfluence = 0, others: Set<String> = []
        for y in y0 ... y1 {
            for x in x0 ... x1 {
                if !isPureWater(x, y) { nonWaterConfluence += 1; others.insert("\(x),\(y): " + String(
                    px[y * full + x],
                    radix: 16
                )) }
            }
        }
        #expect(
            nonWaterConfluence == 0,
            "dark=\(dark): 3-way river confluence and shared seams must have 0 non-water pixels, got \(nonWaterConfluence) that are not \(String(waterRGB, radix: 16)): \(others.sorted().prefix(12))"
        )

        // Check T-junction seam (`x in 460..560`, `y in 700..840` crossing `y = 740`) plus right inside the pinned T-junction corners.
        let (tx0, ty0) = toPixel(460, 700), (tx1, ty1) = toPixel(560, 840)
        var nonWaterTJunction = 0
        for y in ty0 ... ty1 {
            for x in tx0 ... tx1 {
                if !isPureWater(x, y) { nonWaterTJunction += 1 }
            }
        }
        #expect(
            nonWaterTJunction == 0,
            "dark=\(dark): water T-junction seam must have 0 non-water pixels, got \(nonWaterTJunction)"
        )
        let (tcx, tcy) = toPixel(430, 740)
        #expect(
            isPureWater(tcx + 2, tcy + 1),
            "dark=\(dark): corner interior right beside T-junction must stay sharp water (no rounding notch)"
        )

        // Verify free pond corner `(100, 100)` still rounds smoothly (exact tip pixel is ground, interior 10 px in is pure water).
        let (ex, ey) = toPixel(100, 100)
        #expect(!isPureWater(ex, ey), "free outer shoreline corner tip should stay rounded")
        #expect(isPureWater(ex + 10, ey + 10), "interior of free pond should be pure water")
    }
}
