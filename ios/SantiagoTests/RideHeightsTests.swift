// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Real rides of 24 December 2026 (the engine's ways) over the real land (swisstopo's finest mesh under them, `Fixtures/ride-heights.json`), with the app's own tracks, bridges and stations:
/// a train is one smooth line from the open track down the ramp, through the tunnel and up again.
nonisolated struct RideHeightsTests {
    struct Fixture: Decodable {
        struct Ride: Decodable { var name: String, mode: Int, ways: [Int], now: Int }
        struct Way: Decodable { var path: String, land: String }
        var rides: [Ride], ways: [Way]
    }

    /// The land under the ways, asked by places on them.
    struct Land: Sendable {
        private var cells: [SIMD2<Int32>: [(CLLocationCoordinate2D, Double)]] = [:]
        private static func key(_ c: CLLocationCoordinate2D) -> SIMD2<Int32> { SIMD2(Int32((c.latitude * 5000).rounded(.down)), Int32((c.longitude * 4000).rounded(.down))) }
        mutating func add(_ c: CLLocationCoordinate2D, _ h: Double) { cells[Self.key(c), default: []].append((c, h)) }
        /// Of the nearest known place, not further than `room` metres.
        func at(_ c: CLLocationCoordinate2D, room: Double = 25) -> Double? {
            let k = Self.key(c)
            var best = room, out: Double?
            for x in k.x - 1...k.x + 1 { for y in k.y - 1...k.y + 1 { for (p, h) in cells[SIMD2(x, y)] ?? [] { let d = LiveGeo.distM(p, c); if d < best { (best, out) = (d, h) } } } }
            return out
        }
    }

    struct World: Sendable {
        var fixture: Fixture, land = Land(), tracks: RailTracks, tunnels: RailTunnels, text: String, bridges: BridgeIndex, stations: StationFile
        /// The rails of the stations a way comes by.
        func rails(_ places: [CLLocationCoordinate2D]) -> [StationRails] {
            stations.rows.indices.compactMap { i in
                let r = stations.rows[i], step = max(1, Int(r.reach / 10))
                guard stride(from: 0, to: places.count, by: step).contains(where: { LiveGeo.distM(places[$0], r.place) < r.reach + 100 }) else { return nil }
                return (try? stations.plan(i)).map { StationRails($0.tracks, frame: r.frame, level: r.level) }
            }
        }
    }
    static let world: World? = try? {
        let data = "ios/Santiago/Resources/", text = String(decoding: try RepoFiles.data(data + "Data/Map/rail-tunnels.txt"), as: UTF8.self)
        guard let tracks = RailTracks(try RepoFiles.data(data + "Data/Map/rails.bin")), let bridges = BridgeFile(try RepoFiles.data(data + "Data/Map/bridges.bin")) else { return nil }
        var w = World(fixture: try RepoFiles.json("ios/SantiagoTests/Fixtures/ride-heights.json"), tracks: tracks, tunnels: RailTunnels(text: text), text: text, bridges: BridgeIndex(bridges),
                      stations: try StationFile(RepoFiles.data(data + "Stations/stations.bin")))
        for way in w.fixture.ways {
            guard let t = RideTrack(EncodedPath(way.path), .bus, nil), let packed = Data(base64Encoded: way.land), let raw = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
            var h = 0, value = 0, shift = 0, i = 0
            for b in raw {
                value |= Int(b & 127) << shift
                shift += 7
                guard b < 128 else { continue }
                h += value >> 1 ^ -(value & 1)
                if i < t.places.count { w.land.add(t.places[i], Double(h) / 20) }
                (value, shift, i) = (0, 0, i + 1)
            }
            guard i == t.places.count else { return nil }
        }
        return w
    }()

    static func ground(_ w: World, _ stations: [StationRails]) -> RideGround {
        RideGround(land: { p in w.land.at(p).map { ($0, 0.41) } }, rails: { p in stations.lazy.compactMap { $0.height(at: p) }.first }, decks: { p, toward, onRails, add in
            w.bridges.each(at: p, toward: toward, room: onRails ? 4 : 2.5) { s in
                guard s.along > 0.85, (onRails ? BridgeFile.Ways.rails : .roads).has(w.bridges.file.pieces[s.piece].way) else { return }
                add(w.bridges.height(s, at: p) { w.land.at($0) }, s.beside)
            }
        })
    }

    /// One ride, sampled every 5 m.
    struct Walk { var places: [CLLocationCoordinate2D] = [], toward: [SIMD2<Double>] = [], new: [Double] = [], old: [Double] = [], under: [Bool] = [], tracks: [RideTrack] = []
        /// What is drawn there and carries it: a station's rails, a deck, the land of the open line. Not a number in a tunnel, or where nothing is.
        var drawn: [Double] = []
        /// Where a way begins that does not go on from the one before (what the engine tells of a ride leaves out some), and how much two neighbours may differ.
        var breaks: Set<Int> = [], most: [Double] = []
    }

    static func walk(_ w: World, _ r: Fixture.Ride) throws -> Walk {
        let mode = Kante_V1_Mode(rawValue: r.mode) ?? .rail
        var out = Walk(), parts: [(track: RideTrack, heights: WayHeights)] = []
        for (n, i) in r.ways.enumerated() {
            let track = try #require(RideTrack(EncodedPath(w.fixture.ways[i].path), mode, w.tracks, w.tunnels)), rails = w.rails(track.places)
            let found = try #require(RideProfile.heights(track, ground(w, rails), in: 0..<track.places.count))
            parts.append((track, WayHeights(found.heights, under: found.under, version: n)))
            // as it was: each place by itself
            let stations = rails, bridges = w.bridges
            func way(_ p: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
                if RideTrack.runsOnRails(mode), let h = stations.lazy.compactMap({ $0.height(at: p) }).first { return h }
                if let s = bridges.carries(RideTrack.runsOnRails(mode) ? .rails : .roads, at: p, toward: toward) { return bridges.height(s, at: p) { w.land.at($0) } }
                if let l = w.land.at(p) { return l }
                var near: [RailTracks.Spot] = []
                w.tracks.near(p, toward: toward, room: 30, into: &near)
                return near.min { $0.away < $1.away }?.sea
            }
            var deep = tunnels
            for k in track.places.indices {
                let p = track.places[k], isUnder = RideTrack.runsOnRails(mode) && w.tunnels.isUnder(track.places[max(0, k - 2)], track.places[min(track.places.count - 1, k + 2)], mode)
                out.old.append((isUnder ? deep.height(at: p, mode, version: 1, way: way) : nil) ?? way(p, track.toward[k]) ?? .nan)
            }
            if let a = out.places.last, LiveGeo.distM(a, track.places[0]) > 30 { out.breaks.insert(out.places.count) }
            for k in track.places.indices {
                let p = track.places[k], a = max(0, k - 20), b = min(track.places.count - 1, k + 20), isKnown = !track.sea[k].isNaN
                var deck: (Double, Double)?
                ground(w, rails).decks(p, track.toward[k], RideTrack.runsOnRails(mode)) { h, beside in if !isKnown || abs(h - track.sea[k]) < 2.5, beside < deck?.1 ?? .infinity { deck = (h, beside) } }
                let station = isKnown ? rails.lazy.compactMap { $0.height(at: p) }.first.flatMap { abs($0 - track.sea[k]) < 2.5 ? $0 : nil } : nil
                out.drawn.append(track.kinds[k].contains(.under) ? .nan : station ?? deck?.0 ?? (track.kinds[k].isDisjoint(with: [.bridge, .inside]) ? w.land.at(p) ?? .nan : .nan))
                // (as steep as the survey says of a rack railway, and a road as the land)
                let own = isKnown ? abs(track.sea[b] - track.sea[a]) / Double(b - a) * 1.3 : 0
                out.most.append(max(0.3, RideProfile.steepest(mode) * 5 * 1.2, own.isNaN ? 0 : own))
            }
            out.places += track.places
            out.toward += track.toward
            out.tracks.append(track)
        }
        for n in parts.indices {
            let first = out.new.count, last = first + parts[n].track.places.count
            let behind = n > 0 && !out.breaks.contains(first) ? parts[n - 1] : nil, next = n + 1 < parts.count && !out.breaks.contains(last) ? parts[n + 1] : nil
            let ride = RideWay(behind: behind.map { _ in EncodedPath("b") }, now: EncodedPath("n"), next: next.map { _ in EncodedPath("x") }, mode: mode, length: parts[n].track.length, back: behind?.track.length ?? 0)
            let h = RideHeights(ride, now: parts[n].heights, behind: behind?.heights, next: next?.heights)
            for k in parts[n].track.places.indices { let a = h.at(min(parts[n].track.length, Double(k) * 5), now: 0); out.new.append(a.sea); out.under.append(a.under) }
        }
        return out
    }
    static let tunnels = RailTunnels.heights(text: world?.text ?? "")

    /// The largest step between neighbours, how many are larger than they may be, and where the worst of these is.
    static func roughness(_ h: [Double], _ w: Walk) -> (step: Double, count: Int, at: Int) {
        let d = h.indices.dropLast().map { w.breaks.contains($0 + 1) || h[$0].isNaN || h[$0 + 1].isNaN ? 0 : abs(h[$0 + 1] - h[$0]) }
        return (d.max() ?? 0, d.indices.count { d[$0] > max(w.most[$0], w.most[$0 + 1]) }, d.indices.max { d[$0] / w.most[$0] < d[$1] / w.most[$1] } ?? 0)
    }

    @Test func realRidesAreOneSmoothLine() throws {
        let w = try #require(Self.world)
        #expect(w.fixture.rides.count > 40)
        var before = 0, after = 0, metres = 0.0, lines: [String] = []
        // (until Bern's Nydeggbrücke is among the bridges, bus 12 has nothing to go on there but the land deep under it)
        var hasNydegg = false
        w.bridges.each(at: CLLocationCoordinate2D(latitude: 46.94845, longitude: 7.45875)) { _ in hasNydegg = true }
        for r in w.fixture.rides where hasNydegg || !r.name.hasPrefix("12 Bern") {
            let walk = try Self.walk(w, r), old = Self.roughness(walk.old, walk), new = Self.roughness(walk.new, walk)
            before += old.count
            after += new.count
            metres += Double(walk.places.count) * 5
            // (it stands on what is drawn, but for the land's own unevenness)
            let off = walk.places.indices.filter { !walk.drawn[$0].isNaN && !walk.under[$0] }.map { (abs(walk.new[$0] - walk.drawn[$0]), $0) }.sorted { $0.0 < $1.0 }
            let share = off.isEmpty ? (0, 0) : off[off.count * 98 / 100], p = walk.places[new.at], q = walk.places[off.last?.1 ?? 0]
            var line = "\(r.name): \(walk.places.count * 5) m, before \(old.count) steps, up to \(Self.short(old.step)) m; now \(new.count), up to \(Self.short(new.step)) m"
            line += "; off what is drawn 98 % \(Self.short(share.0)), at most \(Self.short(off.last?.0 ?? 0)) at \(q.latitude), \(q.longitude); worst step at \(p.latitude), \(p.longitude)"
            lines.append(line)
            #expect(new.count == 0, "\(line)")
            // (where the land dips under a track for a few metres it goes on straight)
            #expect(share.0 < 1.5, "\(line)")
        }
        lines.append("All: \(Int(metres / 1000)) km, before \(before) steps, now \(after)")
        if let to = ProcessInfo.processInfo.environment["RIDE_REPORT"] { try lines.joined(separator: "\n").write(toFile: to, atomically: true, encoding: .utf8) }
        #expect(before > 100, "each place by itself was rough: \(before) steps in \(Int(metres / 1000)) km")
    }
    private static func short(_ h: Double) -> String { String(format: "%.2f", h) }
}
