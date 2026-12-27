// LOGIC_TEST
import CoreLocation
import CryptoKit
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// What is there on a map that stands still, view by view, written down: for two versions of the app, to be compared. (Side branch only; it asks for nothing that version 14 does not have.)
/// `SEEN`: the file. `SEEN_PART`: "0/2". `SEEN_TILES`: where what came from the network is kept, for both versions.
@MainActor struct SeenTests {
    private static let env = ProcessInfo.processInfo.environment
    static let places: [(name: String, lat: Double, lon: Double)] = [
        ("Luzern", 47.051514, 8.310127), ("ZurichHB", 47.3768, 8.5403), ("Bellevue", 47.3670, 8.5451), ("Bern", 46.9479, 7.4440), ("Basel", 47.5547, 7.5889), ("Geneve", 46.2044, 6.1421),
        ("Lausanne", 46.5167, 6.6291), ("Lugano", 46.0055, 8.9469), ("StGallen", 47.4251, 9.3767), ("Winterthur", 47.5001, 8.7240), ("Fribourg", 46.8065, 7.1519), ("Montreux", 46.4355, 6.9106),
        ("Zermatt", 46.0240, 7.7486), ("Lauterbrunnen", 46.5935, 7.9091), ("Neuchatel", 46.9897, 6.9290), ("Biel", 47.1328, 7.2430), ("Interlaken", 46.6826, 7.8517), ("Chur", 46.8532, 9.5295),
    ]
    struct View { var name: String, lat: Double, lon: Double, zoom: Double, pitch: Double, bearing: Double }
    static var views: [View] {
        if let own = env["SEEN_VIEWS"] { // "name,lat,lon,zoom,pitch,bearing;…"
            return own.split(separator: ";").compactMap { r in let q = r.split(separator: ",").map(String.init), n = q.dropFirst().compactMap(Double.init); return n.count == 5 ? View(name: q[0], lat: n[0], lon: n[1], zoom: n[2], pitch: n[3], bearing: n[4]) : nil }
        }
        // Where pictures are taken of what #614 as it was left out.
        let shots: [(String, Double, Double, Double, Double, Double)] = [
            ("shot-Luzern-Bahnhofquai", 47.051514, 8.310127, 20, 45, 0), ("shot-Zurich-Bellevue", 47.366558, 8.545353, 20, 45, 0), ("shot-Zurich-Bahnhofplatz", 47.377490, 8.542071, 20, 45, 180), ("shot-Bern-Bahnhof", 46.947395, 7.441207, 20, 45, 90),
            ("shot-Basel-Barfuesserplatz", 47.555496, 7.586941, 20, 45, 0), ("shot-Geneve-Bel-Air", 46.204126, 6.140530, 20, 45, 270), ("shot-Lausanne-St-Francois", 46.519472, 6.633960, 20, 60, 90), ("shot-Neuchatel-Pury", 46.990149, 6.928693, 20, 45, 180),
            ("shot-Winterthur-HB", 47.500871, 8.724905, 20, 45, 0), ("shot-Interlaken-Ost", 46.691717, 7.869393, 19, 45, 90), ("shot-Zermatt", 46.024075, 7.748398, 20, 45, 150), ("shot-Lugano-Centro", 46.005953, 8.952432, 20, 60, 150),
            ("shot-Lausanne-eye", 46.5167, 6.6291, 19, 60, 90), ("shot-Montreux-eye", 46.4355, 6.9106, 20, 60, 210), ("shot-Luzern-HB", 47.0502, 8.3102, 18, 60, 200),
        ]
        var all: [View] = []
        let zooms: [Double] = [17, 18, 19, 20], tilts: [Double] = [20, 45, 60]
        for i in places.indices { for j in zooms.indices { for k in tilts.indices { for half in 0..<2 {
            // (all directions, spread over the views)
            let turn: Int = (i * 7 + j * 5 + k * 3 + half * 6) % 12, p = places[i]
            all.append(View(name: p.name, lat: p.lat, lon: p.lon, zoom: zooms[j], pitch: tilts[k], bearing: Double(turn) * 30))
        } } } }
        // (mixed: the first hundred are from everywhere)
        return shots.map { View(name: $0.0, lat: $0.1, lon: $0.2, zoom: $0.3, pitch: $0.4, bearing: $0.5) } + all.indices.map { all[$0 * 167 % all.count] }
    }

    nonisolated private static func kept(_ folder: URL, _ land: LandOverview) -> TileFeed.Fetch {
        { url in
            let n = url.path.split(separator: "/").suffix(3).compactMap { Int($0.prefix { $0.isNumber }) }
            if url.path.hasSuffix(".terrain"), n.count == 3, n[0] <= 9, let d = land.tile(TileKey(n[0], n[1], n[2])) { return (d, 200) }
            let file = folder.appending(path: SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined())
            if let d = try? Data(contentsOf: file), d.count >= 2 { return (Data(d.dropFirst(2)), Int(d[0]) << 8 | Int(d[1])) }
            let r = try await TileFeed.web(url)
            if [200, 204, 403, 404].contains(r.1) { try? (Data([UInt8(r.1 >> 8), UInt8(r.1 & 255)]) + r.0).write(to: file, options: .atomic) }
            return r
        }
    }

    @Test(.enabled(if: env["SEEN"] != nil)) func whatIsThere() async throws {
        let out = URL(filePath: Self.env["SEEN"]!), part = (Self.env["SEEN_PART"] ?? "0/1").split(separator: "/").compactMap { Int($0) }, tiles = URL(filePath: Self.env["SEEN_TILES"] ?? "/tmp/tiles")
        try FileManager.default.createDirectory(at: tiles, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let file = try FileHandle(forWritingTo: out), resources = RepoFiles.root.appending(path: "ios/Santiago/Resources"), map = resources.appending(path: "Data/Map")
        func say(_ s: String) { file.write(Data((s + "\n").utf8)) }
        GroundDrawing.folder = map
        let overview = try #require(LandOverview(Data(contentsOf: map.appending(path: "land-overview.bin"))))
        let stopFile = try StationFile(Data(contentsOf: resources.appending(path: "Stations/stops.bin"))), stationFile = try StationFile(Data(contentsOf: resources.appending(path: "Stations/stations.bin")))
        let bridges = (try? Data(contentsOf: map.appending(path: "bridges.bin"))).flatMap { BridgeFile($0) }, ropes = CablewayFile(try Data(contentsOf: map.appending(path: "cableways.bin")))
        let marks = resources.appending(path: "Landmarks")
        let folder = FileManager.default.temporaryDirectory.appending(path: "seen-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var plans: [Int: WorldStationPlan] = [:]
        for (i, v) in Self.views.prefix(Int(Self.env["SEEN_MOST"] ?? "") ?? 10_000).enumerated() where i % part[1] == part[0] {
            let began = ContinuousClock.now
            // Everything anew for each view, as on a map that is opened there: what an earlier view has brought would fill the gaps.
            let feed = TileFeed(folder: folder, fetch: Self.kept(tiles, overview))
            let land = LandPart(), houses = BuildingPart(sets: .built), stops = StationPart(file: { stopFile }, apart: { [] }, onLand: true), stations = StationPart(file: { stationFile }, apart: { [] })
            let bridge = BridgePart(file: { bridges }, stands: { [] }), masts = CablewayPart(CablewayRopes(file: { ropes }, halls: { [] }, feet: { CablewayFeet() })), tunnels = TunnelPart(), trees = TreePart(), names = NamePart()
            guard let p = await WorldPicture(scale: 1, feed: feed, {
                $0.add(land); $0.add(LandmarkPart(files: { try? Data(contentsOf: marks.appending(path: $0)) })); $0.add(bridge); $0.add(tunnels); $0.add(masts); $0.add(stations); $0.add(stops); $0.add(houses); $0.add(trees); $0.add(names)
            }) else { say("no picture"); return }
            if i == part[0] { for t in p.renderer.troubles { say("trouble \(t.prefix(300))") } }
            p.renderer.context.isSeen = true
            let camera = p.camera(v.lat, v.lon, v.zoom, v.pitch, v.bearing), built = ContinuousClock.now
            // A frame only when the world asks for one, as in the app; it is done when nothing asks for 0.4 s and nothing is on its way.
            var frames = 0, busy = "", isWanted = true
            p.renderer.wantsFrame = { isWanted = true }
            func settle(_ camera: MapCamera, within seconds: Double) async throws -> Bool {
                let began = ContinuousClock.now
                var last = began
                (isWanted, frames) = (true, 0)
                while began.duration(to: .now) < .seconds(seconds) {
                    if isWanted {
                        (isWanted, last, frames) = (false, .now, frames + 1)
                        p.prepare(camera)
                        p.renderer.drawn(whole: true)
                    }
                    try await Task.sleep(for: .milliseconds(5))
                    guard !isWanted, last.duration(to: .now) > .milliseconds(400) else { continue }
                    // (where there is no name in the picture they never call themselves settled)
                    let (coming, making) = (stops.numbers.coming + stations.numbers.coming, bridge.numbers.making)
                    if !feed.isBusy, p.renderer.context.ground?.isAtWork != true, coming + making == 0, names.isSettled || last.duration(to: .now) > .milliseconds(1500) { return true }
                    busy = "feed \(feed.isBusy) land \(p.renderer.context.ground?.isAtWork == true) stations \(coming) bridges \(making)"
                }
                return false
            }
            let isStill = try await settle(camera, within: 30), first = frames
            let took = began.duration(to: .now)
            say("view\t\(v.name),\(v.lat),\(v.lon),\(v.zoom),\(v.pitch),\(v.bearing)")
            say("done\t\(isStill)\t\(first)\t\(Double((took / .milliseconds(1)).rounded()))\t\(Double((began.duration(to: built) / .milliseconds(1)).rounded()))")
            guard let f = p.renderer.frame, let ground = p.renderer.context.ground else { say("nothing"); p.renderer.end(); feed.rest(); continue }
            func inPicture(_ m: SIMD3<Double>) -> Bool { f.point(m).map { $0.x >= 0 && $0.y >= 0 && $0.x <= f.size.width && $0.y <= f.size.height } ?? false }
            /// How much of the picture a piece fills, in square points, and how high that part of it is on the whole; also one whose corners all lie outside.
            func seen(_ corners: [SIMD3<Double>]) -> (area: Double, height: Double)? {
                var poly = corners.map { p in let d = p - f.eye, c = f.clip * SIMD4<Float>(Float(d.x), Float(d.y), Float(d.z), 1); return SIMD4<Double>(Double(c.x), Double(c.y), Double(c.w), p.z) }
                let sides: [(SIMD4<Double>) -> Double] = [{ $0.z - 0.5 }, { $0.z + $0.x }, { $0.z - $0.x }, { $0.z + $0.y }, { $0.z - $0.y }]
                for side in sides {
                    var next: [SIMD4<Double>] = []
                    for i in poly.indices {
                        let a = poly[i], b = poly[(i + 1) % poly.count], da = side(a), db = side(b)
                        if da >= 0 { next.append(a) }
                        if (da >= 0) != (db >= 0) { next.append(a + (b - a) * (da / (da - db))) }
                    }
                    poly = next
                    if poly.count < 3 { return nil }
                }
                let w = Double(f.size.width) / 2, h = Double(f.size.height) / 2, q = poly.map { SIMD2($0.x / $0.z * w, $0.y / $0.z * h) }
                var area = 0.0
                for i in q.indices { let a = q[i], b = q[(i + 1) % q.count]; area += (a.x * b.y - a.y * b.x) / 2 }
                return abs(area) < 0.01 ? nil : (abs(area), poly.reduce(0) { $0 + $1.w } / Double(poly.count))
            }
            func level(_ at: CLLocationCoordinate2D) -> Int {
                var k = LandGrid.key(LandTree.last, at)
                while k.level > LandTree.first, land.store.slots[k] == nil { k = LandGrid.parent(k) }
                return Int(k.level)
            }
            let foot = f.anchor.place(SIMD2(f.eye.x, f.eye.y))
            say("eye\t\(p.renderer.raised)\t\(p.renderer.highest(camera))\t\(level(foot))\t\(ground.height(at: foot) ?? .nan)\t\(f.shift)")
            for y in 0...8 { for x in 0...4 {
                guard let hit = f.meet(CGPoint(x: f.size.width * Double(x) / 4, y: f.size.height * Double(y) / 8), reach: 8000, land: { ground.height(at: $0) }) else { continue }
                let l: [Double] = [Double(level(hit.place)), ground.off(at: hit.place) ?? .nan, ground.height(at: hit.place) ?? .nan, simd_distance(f.metres(hit.place, height: hit.height), f.eye)]
                say("land\t\(x),\(y)\t" + l.map { "\($0)" }.joined(separator: "\t"))
            } }
            // Houses: how many of a cell's have their middle in the picture, at their foot or 10 m higher.
            for c in houses.store.cells.values where c.fade.level != nil {
                var n = 0
                for m in c.middles {
                    let at = c.frame.place(SIMD2<Double>(m)), h = ground.height(at: at) ?? c.head.level
                    if inPicture(f.metres(at, height: h + 1)) || inPicture(f.metres(at, height: h + 10)) { n += 1 }
                }
                let wide: Double = (c.cell.east - c.cell.west) * 55_660 * cos(c.cell.middle.latitude * .pi / 180), high: Double = (c.cell.north - c.cell.south) * 55_600
                let over: [Double] = [Double(n), c.away, Double(c.head.reach.x) - wide, Double(c.head.reach.y) - high, Double(c.head.high - c.head.low)]
                say("house\t\(c.key.level)/\(c.key.x)/\(c.key.y)\t" + over.map { "\($0)" }.joined(separator: "\t"))
            }
            // Stops: every platform and sign with a corner in the picture, and whether it is there: its square is up, and its land is known.
            let up = Dictionary(uniqueKeysWithValues: stops.up.map { ($0.row, $0.level) }), eye = SIMD2(f.eye.x, f.eye.y)
            for (i, r) in stopFile.rows.enumerated() where simd_length(SIMD2(r.frame.x - f.anchor.x, f.anchor.y - r.frame.y) / f.anchor.metre - eye) < r.reach + 800 {
                if plans[i] == nil { plans[i] = try stopFile.plan(i) }
                var all = 0, there = 0, off = 0.0
                func one(_ corners: [SIMD3<Float>]) {
                    let at = corners.map { r.frame.place(SIMD2(Double($0.x), Double($0.y))) }
                    let flat = at.compactMap { q in ground.height(at: q).map { f.metres(q, height: $0) } }
                    guard flat.contains(where: inPicture) || flat.count > 2 && seen(flat) != nil else { return }
                    all += 1
                    guard let l = up[i], at.contains(where: { ground.off(at: $0) ?? 99 <= 12 }) else { return }
                    there += 1
                    off = max(off, abs((at.compactMap { ground.height(at: $0) }.min { abs($0 - l) < abs($1 - l) } ?? l) - l))
                }
                for q in plans[i]!.platforms { one(q.rings.flatMap { $0 }) }
                for t in plans[i]!.things { one([t.at]) }
                if all > 0 || up[i] != nil { say("stop\t\(i)\t\(all)\t\(there)\t\(up[i] ?? .nan)\t\(off)") }
            }
            for s in stations.up { say("station\t\(s.row)\t\(s.level)") }
            for k in p.renderer.context.replacing.keys.sorted() { say("mark\t\(k)") }
            let (m, b, t, w) = (masts.numbers, bridge.numbers, tunnels.numbers, trees.numbers)
            let g = land.picture.numbers
            let all: [(String, Double)] = [
                ("masts", Double(m.masts)), ("beams", Double(m.beams)), ("bridges", Double(b.squares)), ("spans", Double(b.triangles)), ("tunnels", Double(t.squares)), ("mouths", Double(t.drawn)), ("groves", Double(w.seen)), ("placed", Double(w.placed)),
                ("trees", Double(w.triangles)), ("fine", w.fine), ("thin", w.thin), ("names", Double(names.count)), ("pages", Double(g.wanted)), ("lacking", Double(g.missing)), ("strain", land.numbers.strain), ("tight", houses.numbers.tight),
                ("cells", Double(houses.numbers.cells)), ("steps", Double(stations.numbers.pieces)), ("stoppieces", Double(stops.numbers.pieces)),
            ]
            say("num\t" + all.map { "\($0.0)=\($0.1)" }.joined(separator: "\t"))
            // The ground's picture: the finest page there at places in the picture.
            var there: Set<TileKey> = []
            for q in land.picture.pages.layers { if let q, q.born != nil { there.insert(q.key) } }
            for y in 0...16 { for x in 0...8 {
                guard let hit = f.meet(CGPoint(x: f.size.width * Double(x) / 8, y: f.size.height * Double(y) / 16), reach: 8000, land: { ground.height(at: $0) }) else { continue }
                let mx: Double = LocalFrame.x(hit.place.longitude), my: Double = LocalFrame.y(hit.place.latitude)
                var l = GroundPages.last
                while l > 5 {
                    let n = Double(1 << l)
                    if there.contains(TileKey(l, Int(mx * n), Int(my * n))) { break }
                    l -= 1
                }
                say("page\t\(x),\(y)\t\(l)\t\(simd_distance(f.metres(hit.place, height: hit.height), f.eye))")
            } }
            // Bridges made on the land that is there: of each square what has a corner in the picture, and how high that is on the whole.
            if let index = bridge.index {
                for (k, c) in index.cells {
                    let r = c.rect, low = SIMD3((r.west - f.anchor.x) / f.anchor.metre, (f.anchor.y - r.south) / f.anchor.metre, f.up(c.low - 200)), high = SIMD3((r.east - f.anchor.x) / f.anchor.metre, (f.anchor.y - r.north) / f.anchor.metre, f.up(c.high + 10))
                    guard simd_distance(simd_clamp(f.eye, low, high), f.eye) < 2000, f.sees(low: low, high: high) else { continue }
                    let wide = 120 * f.anchor.metre, on = BridgeLand(land.store.sheets(in: MercatorRect(west: r.west - wide, north: r.north - wide, east: r.east + wide, south: r.south + wide)))
                    for isLong in [true, false] {
                        let m = BridgeMesh(index, k, isLong: isLong, tunnels: TunnelIndex.app, rough: on.off, land: on.reader())
                        guard !m.isEmpty else { continue }
                        let one = m.step * m.frame.metre
                        let points: [SIMD3<Double>] = m.vertices.map { v in
                            let x = m.frame.x + Double(v.x) * one, y = m.frame.y - Double(v.y) * one
                            return SIMD3((x - f.anchor.x) / f.anchor.metre, (f.anchor.y - y) / f.anchor.metre, f.up(m.base + Double(v.z) * m.step))
                        }
                        var n = 0, sum = 0.0, area = 0.0
                        for i in stride(from: 0, to: m.indices.count - 2, by: 3) {
                            guard let one = seen([points[Int(m.indices[i])], points[Int(m.indices[i + 1])], points[Int(m.indices[i + 2])]]) else { continue }
                            (n, area, sum) = (n + 1, area + one.area, sum + one.area * one.height)
                        }
                        if n > 0 { say("span\t\(k.x)/\(k.y)/\(isLong)\t\(n)\t\(area.rounded())\t\(((sum / max(area, 1) + f.shift) * 10).rounded() / 10)") }
                    }
                }
            }
            // Tunnels' mouths, galleries and underpasses in the picture, and how far off the land may be there.
            if let index = TunnelIndex.app {
                for c in index.cells.values { for (kind, spots, most) in [("front", c.plain, TunnelPart.rough.fronts), ("gallery", c.others, TunnelPart.rough.others)] { for s in spots {
                    guard let h = ground.height(at: s.place), simd_distance(f.metres(s.place, height: h), f.eye) < 1000, inPicture(f.metres(s.place, height: h)) || inPicture(f.metres(s.place, height: s.sea)) else { continue }
                    say("mouth\t\(kind) \(s.place.latitude),\(s.place.longitude)\t\(ground.off(at: s.place) ?? 99)\t\(most)")
                } } }
            }
            for n in names.places { say("name\t\(n.x.rounded())\t\(n.y.rounded())\t\(n.z.rounded())") }
            // And it comes to rest after a turn, after the way back, and after another page was in front of the map.
            say("rest\tfirst\t\(isStill)\t\(first)\t\(Double((took / .milliseconds(1)).rounded()))\t\(isStill ? "" : busy)")
            for (what, turn) in Self.env["SEEN_QUICK"] == nil ? [("turned", 90.0), ("back", 0), ("other page", 0)] : [] {
                if what == "other page" { p.renderer.sleep(); try await Task.sleep(for: .milliseconds(100)) }
                let c = p.camera(v.lat, v.lon, v.zoom, v.pitch, v.bearing + turn), from = ContinuousClock.now, rests = try await settle(c, within: 30)
                say("rest\t\(what)\t\(rests)\t\(frames)\t\(Double((from.duration(to: .now) / .milliseconds(1)).rounded()))\t\(rests ? "" : busy)")
            }
            p.renderer.end()
            feed.rest()
        }
        say("end")
        try file.close()
    }
}
