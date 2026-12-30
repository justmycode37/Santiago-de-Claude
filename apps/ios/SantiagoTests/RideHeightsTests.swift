// LOGIC_TEST
import CoreLocation
import Foundation
import QuartzCore
import simd
import Testing
@testable import Santiago

/// Real rides of 24 December 2026 (the engine's ways) over the real land (swisstopo's finest mesh under them, `Fixtures/ride-heights.json`), with the app's own tracks, bridges and stations:
/// a train is one smooth line from the open track down the ramp, through the tunnel and up again.
nonisolated struct RideHeightsTests {
    init() throws {
        try RulesDoor.open()
    }

    struct Fixture: Decodable {
        struct Ride: Decodable { var name: String, mode: Int, ways: [Int], now: Int }
        struct Way: Decodable { var path: String, land: String }
        var rides: [Ride], ways: [Way]
    }

    /// The land under the ways, asked by places on them.
    struct Land: Sendable {
        private var cells: [SIMD2<Int32>: [(CLLocationCoordinate2D, Double)]] = [:]
        private static func key(_ c: CLLocationCoordinate2D) -> SIMD2<Int32> {
            SIMD2(
                Int32((c.latitude * 5000).rounded(.down)),
                Int32((c.longitude * 4000).rounded(.down))
            )
        }
        mutating func add(_ c: CLLocationCoordinate2D, _ h: Double) {
            cells[Self.key(c), default: []].append((c, h))
        }
        /// Of the nearest known place, not further than `room` metres.
        func at(_ c: CLLocationCoordinate2D, room: Double = 25) -> Double? {
            let k = Self.key(c)
            var best = room, out: Double?
            for x in k.x - 1 ... k
                .x + 1
            { for y in k.y - 1 ... k.y + 1 { for (p, h) in cells[SIMD2(x, y)] ?? [] { let d = LiveGeo.distM(
                p,
                c
            ); if d < best { (best, out) = (d, h) } } } }
            return out
        }
    }

    struct World: Sendable {
        var fixture: Fixture, land = Land(), tracks: RailTracks, tunnels: RailTunnels, text: String,
            bridges: BridgeIndex, stations: StationFile
        /// The rails of the stations a way comes by.
        func rails(_ places: [CLLocationCoordinate2D]) -> [StationRails] {
            stations.rows.indices.compactMap { i in
                let r = stations.rows[i], step = max(1, Int(r.reach / 10))
                guard stride(from: 0, to: places.count, by: step)
                    .contains(where: { LiveGeo.distM(places[$0], r.place) < r.reach + 100 }) else { return nil }
                return (try? stations.plan(i)).map { StationRails($0.tracks, frame: r.frame, level: r.level) }
            }
        }
    }
    static let world: World? = try? {
        let data = "apps/ios/Santiago/Resources/", text = String(
            decoding: try RepoFiles.data(data + "Data/Map/rail-tunnels.txt"),
            as: UTF8.self
        )
        guard let tracks = RailTracks(try RepoFiles.data(data + "Data/Map/rails.bin")),
              let bridges = BridgeFile(try RepoFiles.data(data + "Data/Map/bridges.bin")) else { return nil }
        var w = World(
            fixture: try RepoFiles.json("apps/ios/SantiagoTests/Fixtures/ride-heights.json"),
            tracks: tracks,
            tunnels: RailTunnels(text: text),
            text: text,
            bridges: BridgeIndex(bridges),
            stations: try StationFile(RepoFiles.data(data + "Stations/stations.bin"))
        )
        for way in w.fixture.ways {
            guard let t = RideTrack(EncodedPath(way.path), .bus, nil), let packed = Data(base64Encoded: way.land),
                  let raw = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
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
        RideGround(
            land: { p in w.land.at(p).map { ($0, 0.41) } },
            rails: { p in stations.lazy.compactMap { $0.height(at: p) }.first },
            decks: { p, toward, mode, add in
                WorldRides.decks(w.bridges, p, toward, mode, land: { w.land.at($0) }, add)
            }
        )
    }

    /// One ride, sampled every 5 m.
    struct Walk { var places: [CLLocationCoordinate2D] = [], toward: [SIMD2<Double>] = [], new: [Double] = [],
                      old: [Double] = [], under: [Bool] = [], tracks: [RideTrack] = []
        /// What is drawn there and carries it: a station's rails, a deck, the land of the open line (a funicular lies on its survey). Not a number in a tunnel, or where nothing is.
        var drawn: [Double] = []
        /// Where a way begins that does not go on from the one before (what the engine tells of a ride leaves out some), and how much two neighbours may differ.
        var breaks: Set<Int> = [], most: [Double] = []
    }

    static func walk(_ w: World, _ r: Fixture.Ride, withOld: Bool = true) throws -> Walk {
        let mode = Kante_V1_Mode(rawValue: r.mode) ?? .rail
        var out = Walk(), parts: [(track: RideTrack, heights: WayHeights)] = []
        for (n, i) in r.ways.enumerated() {
            let track = try #require(RideTrack(EncodedPath(w.fixture.ways[i].path), mode, w.tracks, w.tunnels)),
                rails = w.rails(track.places)
            let found = try #require(RideProfile.heights(track, ground(w, rails), in: 0 ..< track.places.count))
            parts.append((track, WayHeights(found.heights, under: found.under, version: n)))
            // as it was: each place by itself
            let stations = rails, bridges = w.bridges
            func way(_ p: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
                if RideTrack.runsOnRails(mode),
                   let h = stations.lazy.compactMap({ $0.height(at: p) }).first { return h }
                if let s = bridges
                    .carries(RideTrack.runsOnRails(mode) ? .rails : .roads, at: p, toward: toward)
                {
                    return bridges.height(
                        s,
                        at: p
                    ) { w.land.at($0) }
                }
                if let l = w.land.at(p) { return l }
                var near: [RailTracks.Spot] = []
                w.tracks.near(p, toward: toward, room: 30, into: &near)
                return near.min { $0.away < $1.away }?.sea
            }
            var deep = tunnels
            if !withOld { out.old += [Double](repeating: .nan, count: track.places.count) }
            for k in track.places.indices where withOld {
                let p = track.places[k], isUnder = RideTrack.runsOnRails(mode) && w.tunnels.isUnder(
                    track.places[max(0, k - 2)],
                    track.places[min(track.places.count - 1, k + 2)],
                    mode
                )
                out.old.append((isUnder ? deep.height(at: p, mode, version: 1, way: way) : nil) ?? way(
                    p,
                    track.toward[k]
                ) ?? .nan)
            }
            if let a = out.places.last, LiveGeo.distM(a, track.places[0]) > 30 { out.breaks.insert(out.places.count) }
            for k in track.places.indices {
                let p = track.places[k], a = max(0, k - 20), b = min(track.places.count - 1, k + 20),
                    isKnown = !track.sea[k].isNaN
                var deck: (Double, Double)?
                ground(w, rails)
                    .decks(p, track.toward[k], mode) { h, beside in
                        if !isKnown || abs(h - track.sea[k]) < 2.5, beside < deck?.1 ?? .infinity { deck = (
                            h,
                            beside
                        ) }
                    }
                let station = isKnown ? rails.lazy.compactMap { $0.height(at: p) }.first
                    .flatMap { abs($0 - track.sea[k]) < 2.5 ? $0 : nil } : nil
                out.drawn
                    .append(track.kinds[k].contains(.under) ? .nan : station ?? deck?
                        .0 ?? (mode != .funicular && track.kinds[k].isDisjoint(with: [
                            .bridge,
                            .inside
                        ]) ? w.land.at(p) ?? .nan : .nan))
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
            let behind = n > 0 && !out.breaks.contains(first) ? parts[n - 1] : nil,
                next = n + 1 < parts.count && !out.breaks.contains(last) ? parts[n + 1] : nil
            let ride = RideWay(
                behind: behind.map { _ in EncodedPath("b") },
                now: EncodedPath("n"),
                next: next.map { _ in EncodedPath("x") },
                mode: mode,
                length: parts[n].track.length,
                back: behind?.track.length ?? 0
            )
            let h = RideHeights(ride, now: parts[n].heights, behind: behind?.heights, next: next?.heights)
            for k in parts[n].track.places
                .indices
            {
                let a = h.at(min(parts[n].track.length, Double(k) * 5), now: 0); out.new.append(a.sea); out.under
                    .append(a.under)
            }
        }
        return out
    }
    static let tunnels = RailTunnels.heights(text: world?.text ?? "")

    /// The largest step between neighbours, how many are larger than they may be, and where the worst of these is.
    static func roughness(_ h: [Double], _ w: Walk) -> (step: Double, count: Int, at: Int) {
        let d = h.indices.dropLast()
            .map { w.breaks.contains($0 + 1) || h[$0].isNaN || h[$0 + 1].isNaN ? 0 : abs(h[$0 + 1] - h[$0]) }
        return (
            d.max() ?? 0,
            d.indices.count { d[$0] > max(w.most[$0], w.most[$0 + 1]) },
            d.indices.max { d[$0] / w.most[$0] < d[$1] / w.most[$1] } ?? 0
        )
    }

    @Test func realRidesAreOneSmoothLine() async throws {
        let w = try #require(Self.world)
        var before = 0, after = 0, metres = 0.0, lines: [String] = []
        var walked = 0
        // (how it was before is told of a few, or of all in a report: that takes longer than the rest)
        let all = w.fixture.rides.filter { RideProfile.isOnGround(Kante_V1_Mode(rawValue: $0.mode) ?? .rail) },
            to = ProcessInfo.processInfo.environment["RIDE_REPORT"]
        let walks = try await withThrowingTaskGroup(of: (Int, Walk).self) { g in
            for (i, r) in all.enumerated() { g.addTask { (i, try Self.walk(w, r, withOld: to != nil || i % 8 == 0)) } }
            return try await g.reduce(into: [Int: Walk]()) { $0[$1.0] = $1.1 }
        }
        for (i, r) in all.enumerated() {
            walked += 1
            let walk = try #require(walks[i]), old = Self.roughness(walk.old, walk), new = Self.roughness(
                walk.new,
                walk
            )
            before += old.count
            after += new.count
            metres += Double(walk.places.count) * 5
            // (it stands on what is drawn, but for the land's own unevenness)
            let off = walk.places.indices.filter { !walk.drawn[$0].isNaN && !walk.under[$0] }.map { (
                abs(walk.new[$0] - walk.drawn[$0]),
                $0
            ) }.sorted { $0.0 < $1.0 }
            let share = off.isEmpty ? (0, 0) : off[off.count * 98 / 100], p = walk.places[new.at],
                q = walk.places[off.last?.1 ?? 0]
            var line = "\(r.name): \(walk.places.count * 5) m, before \(old.count) steps, up to \(Self.short(old.step)) m; now \(new.count), up to \(Self.short(new.step)) m"
            line += "; off what is drawn 98 % \(Self.short(share.0)), at most \(Self.short(off.last?.0 ?? 0)) at \(q.latitude), \(q.longitude); worst step at \(p.latitude), \(p.longitude)"
            lines.append(line)
            #expect(new.count == 0, "\(line)")
            // (where the land dips under a track for a few metres it goes on straight)
            #expect(share.0 < 1.5, "\(line)")
        }
        lines.append("All: \(Int(metres / 1000)) km, before \(before) steps, now \(after)")
        if let to { try lines.joined(separator: "\n").write(toFile: to, atomically: true, encoding: .utf8) }
        #expect(walked >= 68)
        #expect(before > 100, "each place by itself was rough: \(before) steps in \(Int(metres / 1000)) km")
    }
    private static func short(_ h: Double) -> String {
        String(format: "%.2f", h)
    }

    // MARK: One way

    /// A straight way to the east, a place every 5 m.
    static func way(_ metres: Double, _ mode: Kante_V1_Mode, _ heights: [Double] = []) throws -> RideTrack {
        let a = CLLocationCoordinate2D(latitude: 47, longitude: 8),
            points = stride(from: 0, through: metres, by: 100).map { LiveGeo.offset(
                a,
                east: $0,
                north: 0
            ) }
        return try #require(RideTrack(LiveLine(points), mode, nil))
    }
    static func east(_ p: CLLocationCoordinate2D) -> Double {
        LiveGeo.xy(
            p,
            from: CLLocationCoordinate2D(latitude: 47, longitude: 8)
        ).x
    }
    static func ground(_ land: @escaping @Sendable (Double) -> Double?) -> RideGround {
        RideGround(
            land: { p in land(east(p)).map { ($0, 0.4) } },
            rails: { _ in nil },
            decks: { _, _, _, _ in }
        )
    }

    /// What hangs from a rope and what swims has no line on the ground.
    @Test func cableCarsAndShipsHaveNone() {
        for m in [Kante_V1_Mode.cableway, .lift, .boat] { #expect(!RideProfile.isOnGround(m)) }
        for m in [Kante_V1_Mode.rail, .tram, .metro, .bus, .funicular, .rack] { #expect(RideProfile.isOnGround(m)) }
    }

    /// A road of 22 % for 200 m is followed to the metre, and a wall on it is not.
    @Test func aSteepRoadIsFollowed() throws {
        let t = try Self.way(1000, .bus)
        func land(_ x: Double) -> Double {
            500 + 0.22 * min(200, max(0, x - 400))
        }
        let h = try #require(RideProfile.heights(t, Self.ground { land($0) }, in: 0 ..< t.places.count)).heights
        // (where it begins and ends all at once, as no real road does, the line goes round the corner)
        for (k, p) in t.places.enumerated() { let x = Self.east(p); #expect(
            abs(Double(h[k]) - land(x)) < (min(abs(x - 400), abs(x - 600)) < 8 ? 1.4 : 0.7),
            "at \(k * 5) m"
        ) }
        let wall = try #require(RideProfile.heights(t, Self.ground { $0 < 500 ? 500 : 510 }, in: 0 ..< t.places.count))
            .heights
        #expect(zip(wall, wall.dropFirst()).allSatisfy { abs($0 - $1) <= 0.15 * 5 * 1.01 })
    }

    /// The buses 61 and 759 up the ramp from the south and round the ring: for 35 m no deck is in reach of the street their way follows.
    @Test func aBusStaysOnItsRampAtGlatt() throws {
        let bridges = BridgeIndex(try #require(BridgeFile.whole))
        let way = [
            (47.406303, 8.591530),
            (47.407197, 8.592159),
            (47.407513, 8.592411),
            (47.407662, 8.592560),
            (47.407701, 8.592592),
            (47.408376, 8.593123),
            (47.408528, 8.593266),
            (47.408563, 8.593306),
            (47.408724, 8.593538),
            (47.408751, 8.593591),
            (47.408882, 8.593861),
            (47.408906, 8.593917),
            (47.408928, 8.593976),
            (47.409055, 8.594327),
            (47.409087, 8.594374)
        ]
        let t = try #require(RideTrack(
            LiveLine(way.map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }),
            .bus,
            nil
        )), land = 429.0
        let g = RideGround(
            land: { _ in (land, 0.4) },
            rails: { _ in nil },
            decks: { p, toward, mode, add in WorldRides.decks(bridges, p, toward, mode, land: { _ in land }, add) }
        )
        let h = try #require(RideProfile.heights(t, g, in: 0 ..< t.places.count)).heights
        var on = 0, without = 0
        // (without the feet of the ramps: the land is level here, and the step up to the deck is evened)
        for (k, p) in t.places.enumerated().dropFirst(2).dropLast(4) {
            var off = Double.infinity
            g.decks(p, t.toward[k], .bus) { deck, _ in off = min(off, abs(Double(h[k]) - deck)) }
            guard off < .infinity
            else { without += 1; #expect(h[k] > 436, "\(p.latitude), \(p.longitude): \(h[k])"); continue }
            on += 1
            #expect(off < 0.9, "\(p.latitude), \(p.longitude): \(h[k]) is \(off) m off its deck")
        }
        #expect(on > 60 && without >= 5, "\(on) \(without)")
    }

    /// Only between two decks a street stays up without one, and for no more than 40 m: over land at 500 m, decks at 509 m but for a gap.
    @Test func onlyAShortGapIsBridged() throws {
        let t = try Self.way(1000, .bus)
        func heights(
            land: @escaping @Sendable (Double) -> Double? = { _ in 500 },
            below: @escaping @Sendable (Double) -> Double? = { _ in nil },
            _ deck: @escaping @Sendable (Double) -> Double?
        ) throws -> (Double) -> Double {
            let g = RideGround(
                land: { p in land(Self.east(p)).map { ($0, 0.4) } },
                rails: { _ in nil },
                decks: { p, _, _, add in for d in [deck(Self.east(p)), below(Self.east(p))] { if let d { add(d, 0) } } }
            )
            let h = try #require(RideProfile.heights(t, g, in: 0 ..< t.places.count)).heights
            return { Double(h[Int($0 / 5)]) }
        }
        // a gap of 15 m: over it
        let short = try heights { (300 ... 497).contains($0) || (513 ... 700).contains($0) ? 509 : nil }
        #expect([400, 495, 505, 515, 600].allSatisfy { abs(short($0) - 509) < 0.5 })
        // one of 35 m too
        let wide = try heights { (300 ... 497).contains($0) || (533 ... 700).contains($0) ? 509 : nil }
        #expect([400, 495, 505, 515, 525, 600].allSatisfy { abs(wide($0) - 509) < 0.5 })
        // one of 60 m: down
        let open = try heights { (200 ... 470).contains($0) || (530 ... 800).contains($0) ? 509 : nil }
        #expect(abs(open(500) - 500) < 2)
        // one of 200 m: down to the land in between
        let long = try heights { $0 < 400 || $0 > 600 ? 509 : nil }
        #expect(abs(long(500) - 500) < 0.5 && abs(long(300) - 509) < 0.5)
        // the last deck ends: down, and as soon as without the rule (a road falls 9 m in 60 m, half of them before the end)
        let end = try heights { (300 ... 600).contains($0) ? 509 : nil }
        #expect(abs(end(650) - 500) < 0.5 && end(605) < 506)
        // the same 35 m before the way does, and 35 m before land that is not known: down
        let last = try heights { (300 ... 965).contains($0) ? 509 : nil }
        #expect(abs(last(1000) - 500) < 0.8, "\(last(1000))")
        let unknown = try heights(land: { (636 ... 800).contains($0) ? nil : 500 }) {
            (300 ... 600).contains($0) ? 509 : nil
        }
        #expect(abs(unknown(635) - 500) < 0.8 && abs(unknown(700) - 500) < 0.5, "\(unknown(635)) \(unknown(700))")
        // with a lower deck in reach in the gap: still over it
        let over = try heights(below: { (490 ... 530).contains($0) ? 504.5 : nil }) {
            (300 ... 497).contains($0) || (518 ... 700).contains($0) ? 509 : nil
        }
        #expect([400, 495, 505, 515, 600].allSatisfy { abs(over($0) - 509) < 0.5 }, "\(over(505))")
        // under one bridge after the other, 75 m in reach and 30 m not: never up on them
        let below = try heights {
            (100 ... 930).contains($0) && ($0 - 100).truncatingRemainder(dividingBy: 105) < 74 ? 507 : nil
        }
        #expect(stride(from: 0.0, through: 1000, by: 5).allSatisfy { abs(below($0) - 500) < 0.5 }, "\(below(500))")
        for apart in [15.0, 35] {
            // down a ramp to the land, with another bridge further on over the street, which goes under it
            let ramp = try heights { x in
                (300 ... 500).contains(x) ? 509 - max(0, x - 410) / 10 : (500 + apart ... 510 + apart)
                    .contains(x) ? 507 : nil
            }
            #expect([500, 510, 505 + apart, 515 + apart].allSatisfy { abs(ramp($0) - 500) < 0.8 })
            // under two bridges: on the land all the way
            let under = try heights {
                (300 ... 310).contains($0) || (310 + apart ... 320 + apart).contains($0) ? 507 : nil
            }
            #expect([290, 305, 320, 315 + apart, 330 + apart].allSatisfy { abs(under($0) - 500) < 0.5 })
        }
    }

    // MARK: Beside their way

    /// Which places of a bus's way lie more than 30 cm beside the drawn road that carries it there: the timetable's way, 1.7 m to the right, and pulled onto the deck. All of the bus counts, 2.55 m.
    private static func hanging(_ way: [(Double, Double)],
                                land: Double) throws -> (before: Int, after: Int, aside: [Double])
    {
        let bridges =
            BridgeIndex(try #require(BridgeFile(try RepoFiles
                    .data("apps/ios/Santiago/Resources/Data/Map/bridges.bin"))))
        let line = LiveLine(TrackSide(right: TrackSide.lane).lay(way.map { CLLocationCoordinate2D(
            latitude: $0.0,
            longitude: $0.1
        ) }))
        let t = try #require(RideTrack(line, .bus, nil))
        let g = RideGround(
            land: { _ in (land, 0.4) },
            rails: { _ in nil },
            decks: { p, toward, mode, add in WorldRides.decks(bridges, p, toward, mode, land: { _ in land }, add) },
            road: { bridges.road(at: $0, toward: $1, height: $2) }
        )
        let h = try #require(RideProfile.heights(t, g, in: 0 ..< t.places.count)),
            aside = t.places.indices.map { h.aside.isEmpty ? 0 : Double(h.aside[$0]) * 0.06 }
        func hangs(_ k: Int, _ aside: Double) -> Bool {
            let u = simd_normalize(t.toward[k])
            return [-1.275, 1.275].contains { edge in
                var isOn = false
                bridges.each(
                    at: LiveGeo.offset(t.places[k], east: u.y * (aside + edge), north: -u.x * (aside + edge)),
                    toward: u,
                    room: 0.75,
                    asDrawn: true
                ) { s in if abs(s.height - Double(h.heights[k])) < 2, s.along > 0.6,
                            BridgeFile.Ways.roads.has(bridges.file.pieces[s.piece].way) || bridges.file.pieces[s.piece]
                                .way == .tram { isOn = true }
                }
                return !isOn
            }
        }
        // (where it is on a deck, some metres from the ramps' feet)
        let on = t.places.indices.filter { k in Double(h.heights[k]) > land + 3 && bridges.road(
            at: t.places[k],
            toward: t.toward[k],
            height: Double(h.heights[k])
        ) != nil }
        return (on.count { hangs($0, 0) }, on.count { hangs($0, aside[$0]) }, aside)
    }

    /// Bus 42 at Basel's Schwarzwaldbrücke came off the edge by 5.5 m where the road goes over to the deck beside it, and 61 and 759 at Glatt hung 4.8 m over the ramp's.
    @Test func aBusDrivesOnItsDeck() throws {
        let basel = [
            (47.55721, 7.61419),
            (47.5563, 7.61463),
            (47.55584, 7.6149),
            (47.55531, 7.6154),
            (47.55485, 7.61573),
            (47.55405, 7.61611),
            (47.5536, 7.61622)
        ]
        let glatt = [
            (47.406303, 8.591530),
            (47.407197, 8.592159),
            (47.407513, 8.592411),
            (47.407662, 8.592560),
            (47.407701, 8.592592),
            (47.408376, 8.593123),
            (47.408528, 8.593266),
            (47.408563, 8.593306),
            (47.408724, 8.593538),
            (47.408751, 8.593591),
            (47.408882, 8.593861),
            (47.408906, 8.593917),
            (47.408928, 8.593976),
            (47.409055, 8.594327),
            (47.409087, 8.594374)
        ]
        for (way, land) in [(basel, 254.5), (glatt, 429)] {
            let found = try Self.hanging(way, land: land)
            #expect(found.before >= 5 && found.after <= found.before / 5, "\(found)")
            // (it comes and goes evenly, 5 m in 30, and never is more than 5 m and the lane)
            #expect(
                zip(found.aside, found.aside.dropFirst()).allSatisfy { abs($0 - $1) < 0.95 } && found.aside
                    .allSatisfy { abs($0) <= 6.71 },
                "\(found.aside)"
            )
        }
    }

    /// How far to the right a bus drives at each place of a way: `road` says from where to where the deck reaches at a metre of it, nil: there is none.
    private static func asides(
        _ t: RideTrack,
        _ road: @escaping @Sendable (CLLocationCoordinate2D) -> ClosedRange<Double>?
    ) throws -> [Double] {
        let g = RideGround(
            land: { _ in (500, 0.4) },
            rails: { _ in nil },
            decks: { p, _, _, add in if road(p) != nil { add(509, 0) } },
            road: { p, _, _ in road(p) }
        )
        return try #require(RideProfile.heights(t, g, in: 0 ..< t.places.count)).aside.map { Double($0) * 0.06 }
    }
    private static func aside(
        _ mode: Kante_V1_Mode = .bus,
        _ road: @escaping @Sendable (Double) -> ClosedRange<Double>?
    ) throws -> [Double] {
        try asides(way(1000, mode)) { road(east($0)) }
    }

    /// As little as it needs to have all of it on the deck, in the middle where there is room for one only, and nothing where the deck is too far away to be its own, or on rails.
    @Test func aBusIsPulledOnlyOntoItsOwnDeck() throws {
        let deck = 300.0 ... 600
        let left = try Self.aside { deck.contains($0) ? -8 ... 0 : nil }
        #expect(
            left[62 ... 118].allSatisfy { abs($0 + 1.475) < 0.1 } && left[..<40].allSatisfy { $0 == 0 } && left[140...]
                .allSatisfy { $0 == 0 },
            "\(left)"
        )
        #expect(zip(left, left.dropFirst()).allSatisfy { abs($0 - $1) < 0.95 })
        let narrow = try Self.aside { deck.contains($0) ? -3 ... 1 : nil }
        #expect(abs(narrow[90] + 1) < 0.1)
        for (mode, road) in [(Kante_V1_Mode.bus, -5.0 ... 5), (.bus, -12 ... -7), (.tram, -8 ... 0), (
            .rail,
            -8 ... 0
        )] {
            #expect(try Self.aside(mode) { deck.contains($0) ? road : nil }.isEmpty)
        }
        // (under a bridge)
        let t = try Self.way(1000, .bus), under = RideGround(
            land: { _ in (500, 0.4) },
            rails: { _ in nil },
            decks: { p, _, _, add in if (300 ... 310).contains(Self.east(p)) { add(507, 0) } },
            road: { p, _, _ in (300 ... 310).contains(Self.east(p)) ? -8 ... 0 : nil }
        )
        #expect(try #require(RideProfile.heights(t, under, in: 0 ..< t.places.count)).aside.isEmpty)
    }

    /// Where the left edge of a road lies on its way, the nearest place with all of it on the deck is the lane of those that come towards it: it goes over to its own, as far as 5 m from the engine's way lead.
    @Test func aBusKeepsToItsOwnHalfOfTheDeck() throws {
        // (6 m wide: its own half is from 1.6 m on. 8 m: from 3.9 m on, of which it may go 3.3)
        let two = try Self.aside { (300 ... 600).contains($0) ? -1.4 ... 4.6 : nil },
            wide = try Self.aside { (300 ... 600).contains($0) ? -0.1 ... 7.9 : nil }
        #expect(
            two[70 ... 110].allSatisfy { abs($0 - 3.1) < 0.1 } && wide[70 ... 110].allSatisfy { abs($0 - 3.3) < 0.1 },
            "\(two[90]) \(wide[90])"
        )
        // (room for one and a half, and one that is on it already)
        let one = try Self.aside { (300 ... 600).contains($0) ? -1 ... 4 : nil },
            on = try Self.aside { (300 ... 600).contains($0) ? -2 ... 6 : nil }
        #expect(abs(one[90] - 0.475) < 0.1 && on.isEmpty, "\(one[90])")
        // (less than 5 cm is nothing, also where another place needs something: 4.5 cm there, and 6 on the 20 m before 500 m)
        let hardly = try Self
            .aside { !(300 ... 600).contains($0) ? nil : (480 ..< 500).contains($0) ? -1.415 ... 3.6 : -1.43 ... 4.6 }
        #expect(!hardly.isEmpty && hardly.allSatisfy { abs($0) < 0.13 }, "\(hardly)")
    }

    /// Where the deck changes, what one place needs pulls no bus further off the other, not even where that one is too far to its other side to count itself.
    @Test func aPullNeverTakesABusOffItsDeck() throws {
        func off(_ road: ClosedRange<Double>, _ x: Double) -> Double {
            max(
                0,
                road.lowerBound + 1.275 - x,
                x - road.upperBound + 1.275
            )
        }
        for then in [-2.3 ... 2.3, 5.0 ... 13, 0.2 ... 8.2, -1.0 ... 12] {
            for there in [449.0 ..< 456, 449 ..< 700] {
                @Sendable func road(_ x: Double) -> ClosedRange<Double>? {
                    !(300 ... 600).contains(x) ? nil : there
                        .contains(x) ? then : -8 ... -2
                }
                let found = try Self.aside(.bus, road)
                for k in found.indices { if let r = road(Double(k) * 5) { #expect(
                    off(r, found[k]) <= off(r, 0) + 0.3,
                    "\(then) \(there) at \(k * 5) m: \(found[k])"
                ) } }
                // (and further on it is on its deck)
                if there.upperBound < 600 { #expect(found[70] < -3.4 && found[110] < -3.4, "\(found)") }
            }
        }
    }

    /// The 30 m in which it goes back to its way end at a corner: behind it the right is another way.
    @Test func aPullEndsAtACorner() throws {
        let a = CLLocationCoordinate2D(latitude: 47, longitude: 8), turn = LiveGeo.offset(a, east: 800, north: 0)
        let t = try #require(RideTrack(LiveLine([a, turn, LiveGeo.offset(turn, east: 0, north: -400)]), .bus, nil))
        let found = try Self.asides(t) { p in (400 ... 790).contains(Self.east(p)) ? -8 ... -2 : nil }
        try #require(!found.isEmpty)
        #expect(found[120] < -3.4 && found[157] < -3.2 && found[162...].allSatisfy { $0 == 0 }, "\(found[150 ..< 170])")
    }

    /// Heights that are made anew move a bus over as softly as they lift it, the first ones too.
    @Test func aBusGoesOverToItsDeckSoftly() {
        let first = WayHeights([10, 10], under: [false, false], aside: [50, 50], version: 1, from: [4, 4], now: 100)
        #expect(first
            .aside(2, 100) == 0 && abs(first.aside(2, 100.25) - 1.5) < 0.01 && abs(first.aside(2, 100.5) - 3) < 0.01)
        let second = WayHeights([10, 10], under: [false, false], version: 2, after: first, now: 100.25)
        #expect(abs(second.aside(2, 100.25) - 1.5) < 0.04 && second.aside(2, 101) == 0 && second.hasAside)
        let p = EncodedPath("p"), ride = RideWay(behind: p, now: p, next: nil, mode: .bus, length: 100, back: 100)
        func flat(_ x: Int8) -> WayHeights {
            WayHeights(
                [Float](repeating: 5, count: 21),
                under: [Bool](repeating: false, count: 21),
                aside: [Int8](repeating: x, count: 21),
                version: 1
            )
        }
        let h = RideHeights(ride, now: flat(50), behind: flat(0))
        #expect(
            second.aside(2, 100.9) == 0 && !WayHeights(
                [10, 10],
                under: [false, false],
                version: 3,
                after: second,
                now: 101
            ).hasAside,
            "nothing to the side is copied on"
        )
        #expect(abs(WayHeights([10], under: [false], aside: [50], version: 1).aside(2, 0) - 3) < 0.01)
        #expect(h.hasAside(from: 30, to: 42) && h.hasAside(from: -12, to: 0) && !RideHeights(
            ride,
            now: flat(0),
            behind: flat(0)
        ).hasAside)
        #expect(abs(h.aside(-0.01, now: 0) - 1.5) < 0.01 && abs(h.aside(0.01, now: 0) - 1.5) < 0.01 && abs(h.aside(
            60,
            now: 0
        ) - 3) < 0.01 && h.aside(-60, now: 0) == 0)
    }

    /// A bus that stands where two ways meet on a bridge stays where it is when the heights of the other one come, whichever that is.
    @Test func whatComesLateMovesNoBusThatIsThere() {
        let p = EncodedPath("p"), ride = RideWay(behind: p, now: p, next: p, mode: .bus, length: 100, back: 100), n = 21
        func way(_ x: Double, from before: [Float] = []) -> WayHeights {
            before.isEmpty ? WayHeights(
                [Float](repeating: 5, count: n),
                under: [],
                aside: [Int8](repeating: WayHeights.small(x), count: n),
                version: 1
            )
                : WayHeights(
                    [Float](repeating: 5, count: n),
                    under: [],
                    aside: [Int8](repeating: WayHeights.small(x), count: n),
                    version: 2,
                    from: before,
                    now: 10
                )
        }
        let old = way(3), new = way(3, from: [Float](repeating: 5, count: n)), all = stride(
            from: 9.99,
            through: 10.6,
            by: 0.05
        )
        for t in all {
            let next = RideHeights(ride, now: old, next: new), now = RideHeights(ride, now: new, behind: old)
            for m in [80.0, 95, 99.9, 100.1, 105, 118] { #expect(
                abs(next.aside(m, now: t) - 3) < 0.03,
                "\(t) \(m) \(next.aside(m, now: t))"
            ) }
            for m in [-20, -5, -0.1, 0.1, 5, 18] { #expect(
                abs(now.aside(m, now: t) - 3) < 0.03,
                "\(t) \(m) \(now.aside(m, now: t))"
            ) }
        }
        // where it has none it goes back from one to the other, both sides of the joint as one
        let none = WayHeights(
            [Float](repeating: 5, count: n),
            under: [],
            version: 2,
            from: [Float](repeating: 5, count: n),
            now: 10
        ), h = RideHeights(ride, now: old, next: none)
        #expect(abs(h.aside(99.99, now: 10) - 3) < 0.03 && abs(h.aside(99.99, now: 10.5) - 1.5) < 0.03)
        for t in all { #expect(abs(h.aside(99.99, now: t) - h.aside(100.01, now: t)) < 0.03) }
        // made anew before it has come in (0.4 s may lie between the two, and the glide is 0.5): it goes on from where it is, whatever it says now, and both sides stay as one
        for (was, then, beside) in [(0.0, 3.0, 0.0), (3, 0, 0), (3, -3, 3), (0, 3, 3)] {
            func made(_ x: Double, _ version: Int, after o: WayHeights?, _ t: Double) -> WayHeights {
                let h = [Float](repeating: 5, count: n), a = [Int8](repeating: WayHeights.small(x), count: n)
                return o.map { WayHeights(h, under: [], aside: a, version: version, after: $0, now: t) } ?? WayHeights(
                    h,
                    under: [],
                    aside: a,
                    version: version,
                    from: h,
                    now: t
                )
            }
            let first = made(was, 2, after: nil, 10), again = made(then, 3, after: first, 10.43), other = way(beside)
            func all(_ w: WayHeights) -> [(RideHeights, [Double])] {
                [
                    (RideHeights(ride, now: w, behind: other), [-20, -0.01, 0.01, 5, 30, 49, 70]),
                    (RideHeights(ride, now: other, next: w), [60, 95, 99.99, 100.01, 120, 170])
                ]
            }
            for (a, b) in zip(all(first), all(again)) { for m in a.1 { #expect(
                abs(a.0.aside(m, now: 10.43) - b.0.aside(m, now: 10.43)) < 0.07,
                "\(was) \(then) \(beside) at \(m): \(a.0.aside(m, now: 10.43)) \(b.0.aside(m, now: 10.43))"
            ) } }
            for t in stride(from: 10.43, through: 11, by: 0.03) {
                #expect(abs(all(again)[0].0.aside(-0.01, now: t) - all(again)[0].0.aside(0.01, now: t)) < 0.04 &&
                    abs(all(again)[1].0.aside(
                        99.99,
                        now: t
                    ) - all(again)[1].0.aside(100.01, now: t)) < 0.04)
            }
            #expect(abs(all(again)[0].0.aside(0.01, now: 11) - (then + beside) / 2) < 0.04 && abs(all(again)[0].0.aside(
                70,
                now: 11
            ) - then) < 0.04)
        }
        // beyond an end of which nothing is known it holds as far as a bus is long, and no further
        let alone = RideHeights(RideWay(behind: nil, now: p, next: nil, mode: .bus, length: 100, back: 0), now: old)
        #expect(abs(alone.aside(115, now: 0) - 3) < 0.03 && alone.aside(165, now: 0) == 0 && alone
            .aside(-65, now: 0) == 0)
    }

    /// A tunnel in the survey (the line is Zürich Stadelhofen's track 3, the land made up): where the drawn land is hardly over the rails a train is not under the ground. Under a hill it is, as there in truth, and where the land is not known, or only roughly.
    @Test func aTunnelThatLiesOpenIsNone() throws {
        let tracks = try #require(Self.world?.tracks)
        let points = [
            (47.367422, 8.548043),
            (47.367269, 8.548197),
            (47.366986, 8.548529),
            (47.366708, 8.548926),
            (47.366501, 8.549288),
            (47.366388, 8.549519)
        ].map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
        let t = try #require(RideTrack(LiveLine(points), .rail, tracks))
        #expect(t.kinds.allSatisfy { $0.contains(.under) })
        func under(_ land: Double?, _ off: Double = 0.4) throws -> [Bool] {
            try #require(RideProfile.heights(
                t,
                RideGround(land: { _ in land.map { ($0, off) } }, rails: { _ in nil }, decks: { _, _, _, _ in }),
                in: 0 ..< t.places.count
            )).under
        }
        #expect(try under(409.6).allSatisfy { !$0 })
        #expect(try under(421).allSatisfy { $0 })
        #expect(try under(nil).allSatisfy { $0 } && under(409.6, 4).allSatisfy { $0 })
    }

    /// Neuchâtel's tracks, level for a kilometre. What is out of view keeps its first, rough land: 20 m off, that is no ramp into the station, where the land is fine, neither up (its trains hung in the air) nor down (they were pale, as if under the ground).
    @Test(arguments: [20.0, -20]) func roughLandFarOffMovesNoTrain(by wrong: Double) throws {
        let tracks = try #require(Self.world?.tracks)
        let points = [
            (46.996810, 6.935770),
            (46.997316, 6.937167),
            (46.997909, 6.938489),
            (46.998502, 6.939811),
            (46.999038, 6.941183),
            (46.999526, 6.942594),
            (47.000014, 6.944006),
            (47.000436, 6.945461)
        ].map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
        let t = try #require(RideTrack(LiveLine(points), .rail, tracks)), fine = t.places.count / 2
        #expect(t.sea.allSatisfy { abs($0 - 479.1) < 0.5 })
        let edge = t.places[fine].longitude
        let h = try #require(RideProfile.heights(
            t,
            RideGround(land: { $0.longitude < edge ? (479.2, 0.4) : (479.2 + wrong, 10) }, rails: { _ in
                nil
            }, decks: { _, _, _, _ in }),
            in: 0 ..< t.places.count
        )).heights
        #expect(h[..<fine].allSatisfy { abs($0 - 479.2) < 0.5 }, "\(h[..<fine].map { ($0 - 479.2).rounded() })")
        // (from there it goes to the rough land, as steeply as a train climbs: 420 m of 4 %)
        #expect(abs(Double(h.last!) - 479.2 - wrong) < 4)
        // (and where all of it is rough, it is on it everywhere)
        let all = try #require(RideProfile.heights(
            t,
            RideGround(land: { _ in (479.2 + wrong, 10) }, rails: { _ in nil }, decks: { _, _, _, _ in }),
            in: 0 ..< t.places.count
        )).heights
        #expect(all.allSatisfy { abs(Double($0) - 479.2 - wrong) < 0.5 })
    }

    /// Neuchâtel's tracks, all on rough land but for some places.
    private static func neuchâtel(_ land: @escaping @Sendable (Int) -> (sea: Double, off: Double)?) throws -> [Double] {
        let tracks = try #require(Self.world?.tracks)
        let points = [
            (46.996810, 6.935770),
            (46.997316, 6.937167),
            (46.997909, 6.938489),
            (46.998502, 6.939811),
            (46.999038, 6.941183),
            (46.999526, 6.942594),
            (47.000014, 6.944006),
            (47.000436, 6.945461)
        ].map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
        let t = try #require(RideTrack(LiveLine(points), .rail, tracks)), east = t.places.map(\.longitude)
        return try #require(RideProfile.heights(
            t,
            RideGround(
                land: { p in land(east.firstIndex(of: p.longitude)!) },
                rails: { _ in nil },
                decks: { _, _, _, _ in
                }
            ),
            in: 0 ..< t.places.count
        )).heights.map { Double($0) - 479.2 }
    }

    /// One place of rough land that is too far off to count, or not there, is no height that is sure: the line stays on the land round it, and does not go down to the survey there.
    @Test func aHoleInRoughLandPullsNothing() throws {
        for hole in [(sea: 519.2, off: 10.0), nil] {
            let h = try Self.neuchâtel { $0 == 80 ? hole : (499.2, 10) }
            #expect(h.allSatisfy { abs($0 - 20) < 1.5 }, "\(h.map { $0.rounded() })")
        }
        // (fine land far over the track is a cut: there it is the survey's height)
        let cut = try Self.neuchâtel { $0 == 80 ? (489.2, 0.4) : (499.2, 10) }
        #expect(abs(cut[80]) < 0.8, "\(cut[80])")
    }

    /// 30 m of better land in the middle of rough land keep their own height, and so does a short deck on a way without a survey.
    @Test func aShortSurePartKeepsItsHeight() throws {
        let h = try Self.neuchâtel { (80 ... 86).contains($0) ? (482.2, 2) : (499.2, 10) }
        #expect(h[80 ... 86].allSatisfy { abs($0 - 3) < 0.5 }, "\(h[80 ... 86])")
        let t = try Self.way(1000, .rail)
        let g = RideGround(
            land: { _ in (500, 10) },
            rails: { _ in nil },
            decks: { p, _, _, add in if (499 ... 531).contains(Self.east(p)) { add(501.2, 0) } }
        )
        let deck = try #require(RideProfile.heights(t, g, in: 0 ..< t.places.count)).heights
        #expect(deck[100 ... 106].allSatisfy { abs($0 - 501.2) < 0.3 }, "\(deck[100 ... 106])")
    }

    /// The same on every real ride's ways, steep ones too: with rough land on the second half, 20 m off, the first half's heights are what they are on fine land.
    @Test func roughLandMovesNoRealRide() throws {
        let w = try #require(Self.world)
        var seen: Set<Int> = [], looked = 0, worst = (0.0, "")
        for ride in w.fixture.rides {
            guard let mode = Kante_V1_Mode(rawValue: ride.mode), RideTrack.runsOnRails(mode) else { continue }
            // (every third: all of them take half a minute; the S8's before Bern has a cut just before the half)
            for i in ride.ways where i % 3 == 1 && seen.insert(i).inserted {
                guard let t = RideTrack(EncodedPath(w.fixture.ways[i].path), mode, w.tracks, w.tunnels),
                      t.places.count > 60 else { continue }
                let all = 0 ..< t.places.count, half = t.places.count / 2, stations = w.rails(t.places),
                    fine = Self.ground(
                        w,
                        stations
                    )
                var second: Set<SIMD2<Double>> = []
                for p in t.places[half...] { second.insert(SIMD2(p.latitude, p.longitude)) }
                var mixed = fine
                mixed.land = { [second] p in fine.land(p).map { second.contains(SIMD2(p.latitude, p.longitude)) ? (
                    $0.sea + 20,
                    10
                ) : $0 } }
                let a = try #require(RideProfile.heights(t, fine, in: all)).heights,
                    b = try #require(RideProfile.heights(
                        t,
                        mixed,
                        in: all
                    )).heights
                for k in 0 ..< max(0, half - 20) { let d = Double(abs(a[k] - b[k])); if d > worst.0 { worst = (
                    d,
                    "\(ride.name), way \(i), \(k * 5) m of \(half * 5)"
                ) } }
                looked += 1
            }
        }
        #expect(looked > 10)
        #expect(worst.0 < 0.5, "\(worst)")
    }

    /// Where two ways meet both are equally high, a short one at both its ends.
    @Test(arguments: [10.0, 30, 60, 100, 500]) func waysMeetAtOneHeight(length: Double) {
        func flat(_ h: Float, _ metres: Double,
                  _ v: Int) -> WayHeights
        {
            let n = Int(metres / 5) + 1; return WayHeights(
                [Float](repeating: h, count: n),
                under: [Bool](repeating: false, count: n),
                version: v
            )
        }
        let p = EncodedPath("p"), ride = RideWay(behind: p, now: p, next: p, mode: .rail, length: length, back: 300)
        let h = RideHeights(ride, now: flat(100, length, 1), behind: flat(102, 300, 2), next: flat(97, 200, 3))
        for end in [0, length] { #expect(abs(h.at(end - 0.001, now: 0).sea - h.at(end + 0.001, now: 0).sea) < 0.01) }
        #expect(abs(h.at(0, now: 0).sea - 101) < 0.01 && abs(h.at(length, now: 0).sea - 98.5) < 0.01)
        #expect(h.at(-200, now: 0).sea == 102 && h.at(length + 150, now: 0).sea == 97)
    }

    /// The heights of one part of a long way are asked by the metres of the whole of it.
    @Test func aPartKnowsWhereItBegins() {
        let part = WayHeights([10, 20, 30], under: [false, true, false], first: 200, version: 1)
        #expect(part.sea(1000, 0) == 10 && part.sea(1002.5, 0) == 15 && part.sea(1010, 0) == 30 && part
            .sea(0, 0) == 10 && part.sea(
                5000,
                0
            ) == 30)
        #expect(part.isUnder(1005) && !part.isUnder(1000) && !part.isUnder(5) && part.length == 1010)
        let on = WayHeights([0, 0, 0], under: [false, false, false], first: 201, version: 2, after: part, now: 7)
        #expect(on.sea(1005, 7) == 20 && on.sea(1010, 7) == 30 && on.sea(1005, 8) == 0)
    }

    /// Others come in within half a second, from where it was: the first ones of a way too.
    @Test func newHeightsGlideIn() {
        let first = WayHeights([10, 10], under: [false, false], version: 1, from: [4, 4], now: 100)
        #expect(first.sea(2, 100) == 4 && first.sea(2, 100.25) == 7 && first.sea(2, 100.5) == 10 && first
            .settles == 100.5)
        let second = WayHeights([20, 20], under: [false, false], version: 2, after: first, now: 100.25)
        #expect(second.sea(2, 100.25) == 7 && second.sea(2, 101) == 20)
        #expect(WayHeights([1, 1], under: [false, false], version: 3).settles == -.infinity)
    }

    /// The lines of the trains and their heights ask for the survey each for itself: it is read once and lies in memory once, and goes with the last who has it.
    @Test func theSurveyIsInMemoryOnce() async throws {
        actor Reads { var n = 0; func add() {
            n += 1
        } }
        let reads = Reads(), file = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/rails.bin")
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let shared = RailTracks.Shared { await reads.add(); for await _ in gate {}; return RailTracks(file) }
        // (all three run on the actor, in this order: what is asked for is read only once both wait for it. What a task gives is kept as long as the task)
        func both(_ s: isolated RailTracks.Shared) async -> (RailTracks?, RailTracks?) {
            let a = Task { await s.get() }, b = Task { await s.get() }, last = Task { _ = s; open.finish() }
            await last.value
            return await (a.value, b.value)
        }
        var (a, b) = await both(shared)
        #expect(try RailTracks.isOne(#require(a), #require(b)), "asked for at once")
        a = nil
        var c = await shared.get()
        #expect(try RailTracks.isOne(#require(b), #require(c)), "one still has it")
        // (a copy, as the net has one)
        var net = c.map(TrackNet.init)
        (b, c) = (nil, nil)
        #expect(await shared.get() != nil && net != nil)
        #expect(await reads.n == 1)
        net = nil
        #expect(await shared.get() != nil)
        #expect(await reads.n == 2, "nobody had it any more: nothing was kept")
        let none = RailTracks.Shared { await reads.add(); return nil }
        #expect(await none.get() == nil)
        #expect(await none.get() == nil)
        #expect(await reads.n == 4, "one that could not be read is tried again")
    }

    /// A file that is cut off or damaged anywhere is none, and no crash.
    @Test func aDamagedFileOfTracksIsNone() throws {
        let file = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/rails.bin")
        #expect(try #require(RailTracks(file)).count > 50_000)
        #expect(RailTracks(Data()) == nil && RailTracks(file.prefix(100_000)) == nil && RailTracks(file.dropLast(4)) ==
            nil)
        // 5,000 lines of a million points each: more than there are, and more than a number holds
        func word(_ n: Int) -> Data {
            withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) }
        }
        func number(_ n: Int) -> Data {
            var n = n * 2,
                d = Data(); while n > 127 { d.append(UInt8(n & 127 | 128)); n >>= 7 }; d
                .append(UInt8(n)); return d
        }
        let sizes = (0 ..< 5000).reduce(into: Data()) { d, _ in d.append(number(1_000_000)) }
        let raw = word(5000) + word(8_000_000) + word(sizes.count) + sizes
        let packed = try (raw as NSData).compressed(using: .zlib) as Data
        #expect(RailTracks(Data("SNRL".utf8) + word(1) + word(raw.count) + packed) == nil)
        // a thousand pieces from one corner of the country to the other
        func block(_ all: [Int]) -> Data {
            let d = all
                .reduce(into: Data()) { $0.append(number($1)) }; return word(d.count) + d
        }
        // (the differences from one to the next, back as well)
        func crossing(_ far: Int) throws -> Data {
            func way(_ first: Int) -> [Int] {
                [first] + (1 ..< 1000).map { $0 % 2 == 1 ? far : -far }
            }
            var x = Data(), y = Data()
            for v in way(6_000_000) { x.append(signed(v)) }
            for v in way(46_000_000) { y.append(signed(v)) }
            let raw = word(1) + word(1000) + block([1000]) + word(1) + Data([0]) + word(x.count) + x + word(y.count) +
                y + block([Int](
                    repeating: 0,
                    count: 1000
                ))
            return Data("SNRL".utf8) + word(1) + word(raw.count) +
                (try (raw as NSData).compressed(using: .zlib) as Data)
        }
        func signed(_ n: Int) -> Data {
            var n = n << 1 ^ n >> 63,
                d = Data(); while n > 127 { d.append(UInt8(n & 127 | 128)); n >>= 7 }; d
                .append(UInt8(n)); return d
        }
        let small = try #require(RailTracks(try crossing(1000)))
        #expect(try RailTracks(crossing(2_000_000)) == nil)
        // and places that are none
        var near: [RailTracks.Spot] = []
        for (c, room) in [(90.0, 9.0), (-90, 9), (.nan, 9), (.infinity, 9), (46, -1), (46, .nan), (
            46,
            .infinity
        )] as [(Double, Double)] {
            small.near(CLLocationCoordinate2D(latitude: c, longitude: 6), toward: SIMD2(1, 1), room: room, into: &near)
            small.near(
                CLLocationCoordinate2D(latitude: 46, longitude: c == 46 ? 6 : c * 4),
                toward: SIMD2(1, 1),
                room: room,
                into: &near
            )
            #expect(near.isEmpty)
        }
        small.near(
            CLLocationCoordinate2D(latitude: 46.0005, longitude: 6.0005),
            toward: SIMD2(1, 1),
            room: 9,
            into: &near
        )
        #expect(near.count == 1)
    }
}

/// The store of the ways that are ridden on, over a land of the test's own.
struct WorldRidesTests {
    init() throws {
        try RulesDoor.open()
    }

    private final class World: RideWorld {
        var ridesVersion = SIMD3(1, 0, 0), what = RideUnder(land: [TileKey(14, 0, 0)]), sea = 500.0
        /// How much it climbs to the east, metres a metre.
        var climb = 0.0
        var hasLand = true, squares: [MercatorRect] = []
        /// Seconds it takes to put the land together.
        var takes = 0.0
        func under(_ square: MercatorRect) -> (what: RideUnder, make: @Sendable () -> RideGround)? {
            squares.append(square)
            let sea = sea, climb = climb, takes = takes
            return hasLand ? (
                what,
                {
                    if takes > 0 { Thread.sleep(forTimeInterval: takes) }; return RideHeightsTests
                        .ground { sea + climb * $0 } }
            ) : nil
        }
    }
    private let world = World()

    private static func ride(_ n: Int, metres: Double = 1000, _ mode: Kante_V1_Mode = .bus) -> RideWay {
        let a = CLLocationCoordinate2D(latitude: 47 + Double(n) * 0.001, longitude: 8), points = stride(
            from: 0,
            through: metres,
            by: 100
        ).map { LiveGeo.offset(a, east: $0, north: 0) }
        return RideWay(
            behind: nil,
            now: EncodedPath(Polyline.encode(points, precision: Polyline.hopPrecision)),
            next: nil,
            mode: mode,
            length: LiveLine(points).lengthKm * 1000,
            back: 0
        )
    }
    /// (none goes, or is no longer wanted, because of other tests, which may keep the main thread for many minutes)
    private func rides(idle: Double = 1e6)
        -> WorldRides
    {
        WorldRides(idle: idle, fresh: .infinity) { WorldRides.Files() }
    }
    /// Counted by looks, not by the clock: other tests keep the main thread for many seconds at a time.
    private func until(_ looks: Int = 1500, _ what: () -> Bool) async -> Bool {
        for _ in 0 ..< looks { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return what()
    }

    /// Asked for once, a hundred ways are all made, one after the other, without a frame that asks again; and it is told, but not more than twenty times a second.
    @Test func allThatAreAskedForAreMade() async {
        let rides = rides(), all = (0 ..< 100).map { Self.ride($0) }
        var told: [ContinuousClock.Instant] = []
        rides.changed = { told.append(.now) }
        #expect(!rides.hasFiles)
        for r in all { #expect(rides.heights(of: r, near: 500, world) == nil) }
        while rides.isAtWork { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(rides.made == 100 && rides.count == 100, "\(rides.made), \(rides.count)")
        #expect(all.allSatisfy { rides.heights(of: $0, near: 500, world)?.at(500, now: .infinity).sea == 500 })
        #expect(
            !told.isEmpty && zip(told, told.dropFirst()).allSatisfy { $0.duration(to: $1) > .milliseconds(49) },
            "\(told.count)"
        )
    }

    /// Two vehicles far from each other on one long way: each stands on what is under it, and it comes to rest.
    @Test func twoOnOneLongWayComeToRest() async throws {
        let rides = rides(), r = Self.ride(0, metres: 6000)
        world.climb = 0.05
        #expect(await until {
            rides.heights(of: r, near: 500, world) != nil && rides.heights(of: r, near: 3000, world) != nil
        })
        for _ in 0 ..< 150 {
            for m in [500.0, 3000] {
                #expect(abs(try #require(rides.heights(of: r, near: m, world)).at(m, now: .infinity)
                        .sea - 500 - m * 0.05) < 0.5)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rides.made == 2 && rides.count == 2)
    }

    /// A bus through the Gotthard road tunnel is on its floor, not on the mountain: the land here is 900 m over it.
    @Test func aBusInALongTunnelIsNotOnTheMountain() async throws {
        let file = try #require(TunnelTests.whole?.file),
            p = try #require(file.passages.max { Self.long(file, $0) < Self.long(
                file,
                $1
            ) })
        let points = Self.points(file, p), line = LiveLine(points), rides = rides(), r = RideWay(
            behind: nil,
            now: EncodedPath(Polyline.encode(points, precision: Polyline.hopPrecision)),
            next: nil,
            mode: .bus,
            length: line.lengthKm * 1000,
            back: 0
        )
        world.sea = 2000
        #expect(await until { rides.heights(of: r, near: 8000, world) != nil })
        let h = try #require(rides.heights(of: r, near: 8000, world)).at(8000, now: .infinity).sea
        #expect(line.lengthKm > 16 && h > 1060 && h < 1200, "\(h) m, \(line.lengthKm) km long")
    }
    private static func points(_ f: TunnelFile,
                               _ p: TunnelFile.Passage) -> [CLLocationCoordinate2D]
    {
        f.places[p.places].map { CLLocationCoordinate2D(
            latitude: Double($0.y) / 4e6,
            longitude: Double($0.x) / 4e6
        ) }
    }
    private static func long(_ f: TunnelFile, _ p: TunnelFile.Passage) -> Double {
        LiveLine(points(f, p)).lengthKm
    }

    /// From one part to the next there is no step, neither where they meet nor while the next is not made yet.
    @Test func thePartsMeetWithoutAStep() async throws {
        let rides = rides(), r = Self.ride(0, metres: 5900)
        world.climb = 0.05
        #expect(await until { rides.heights(of: r, near: 0, world) != nil })
        var last: Double?
        for m in stride(from: 900.0, through: 5800, by: 10) {
            let h = try #require(rides.heights(of: r, near: m, world), "at \(m) m").at(m, now: CACurrentMediaTime()).sea
            if let last { #expect(abs(h - last) < 0.8, "at \(m) m") }
            last = h
            try await Task.sleep(for: .milliseconds(m.truncatingRemainder(dividingBy: 100) == 0 ? 30 : 2))
        }
        // (what is left at the end is no part of its own)
        #expect(await until { rides.made == 5 })
        #expect(await until { rides.heights(of: Self.ride(1, metres: 1900), near: 1850, world) != nil })
        #expect(
            rides.heights(of: Self.ride(1, metres: 1900), near: 100, world) != nil && rides.made == 6,
            "\(rides.made)"
        )
    }

    /// Other land under it makes it anew, softly; land elsewhere does not.
    @Test func otherLandMakesItAnewSoftly() async throws {
        let rides = rides(), r = Self.ride(0)
        #expect(await until { rides.heights(of: r, near: 500, world) != nil })
        let first = try #require(rides.heights(of: r, near: 500, world))
        world.ridesVersion.x = 2
        let looks = world.squares.count
        #expect(await until {
            rides.heights(of: r, near: 500, world)?.version != first.version || world.squares.count > looks
        })
        try await Task.sleep(for: .seconds(0.2))
        #expect(rides.heights(of: r, near: 500, world)?.version == first.version && rides.made == 1)
        (world.ridesVersion.x, world.what, world.sea) = (
            3,
            RideUnder(land: [TileKey(14, 0, 0), TileKey(15, 0, 0)]),
            510
        )
        #expect(await until { rides.heights(of: r, near: 500, world)?.version != first.version })
        let second = try #require(rides.heights(of: r, near: 500, world))
        #expect(second.at(500, now: second.settles - WayHeights.glide).sea == 500 && second.at(500, now: second.settles)
            .sea == 510)
    }

    /// Bridges, or a station's rails, that come after the land are seen.
    @Test func bridgesThatComeLateAreSeen() async throws {
        let rides = rides(), r = Self.ride(0)
        #expect(await until { rides.heights(of: r, near: 500, world) != nil })
        (world.ridesVersion.z, world.what.bridges, world.sea) = (1, 1, 540)
        #expect(await until { rides.heights(of: r, near: 500, world)?.at(500, now: .infinity).sea == 540 })
        (world.ridesVersion.y, world.what.rails, world.sea) = (1, [SIMD3(0.5, 0.3, 400)], 541)
        #expect(await until { rides.heights(of: r, near: 500, world)?.at(500, now: .infinity).sea == 541 })
        // (and those that come to the land otherwise, since a landmark stands beside them)
        (world.ridesVersion.z, world.what.bridges, world.sea) = (2, 2, 542)
        #expect(await until { rides.heights(of: r, near: 500, world)?.at(500, now: .infinity).sea == 542 })
        #expect(rides.made == 4)
    }

    /// When much land comes at once, not all ways are looked at in one go.
    @Test func fewAreLookedAtInOneGo() async throws {
        let rides = rides(), all = (0 ..< 60).map { Self.ride($0) }
        func ask() -> Bool {
            all.map { rides.heights(of: $0, near: 500, world) != nil }.allSatisfy { $0 }
        }
        #expect(await until { ask() })
        try await Task.sleep(for: .seconds(0.5))
        (world.squares, world.ridesVersion.x) = ([], 2)
        var most = 0, last = 0
        #expect(ask())
        #expect(await until {
            most = max(most, world.squares.count - last); last = world.squares.count; return last >= 60
        })
        #expect(world.squares.count == 60 && rides.made == 60 && most < 60)
    }

    /// What nobody asks for any more goes without a frame, and the files with it; and all of it when it is told to.
    @Test func whatNobodyAsksForGoes() async {
        let rides = rides(idle: 0.4), r = Self.ride(0)
        #expect(await until { rides.heights(of: r, near: 500, world) != nil })
        #expect(rides.count == 1 && rides.hasFiles)
        #expect(await until { rides.count == 0 && !rides.hasFiles })
        #expect(await until { rides.heights(of: r, near: 500, world) != nil })
        rides.clear()
        #expect(rides.count == 0 && !rides.hasFiles && rides.heights(of: r, near: 500, world) == nil)
    }

    /// Cleared while the files are read, or while heights are made: what comes afterwards is thrown away, nobody is told, and the next one that asks gets its own.
    @Test func whatComesAfterClearingIsThrownAway() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self),
            rides = WorldRides(idle: 0.4) { for await _ in gate { break }; return WorldRides.Files() }, r = Self.ride(0)
        var told = 0
        rides.changed = { told += 1 }
        #expect(rides.heights(of: r, near: 500, world) == nil)
        try await Task.sleep(for: .milliseconds(50))
        rides.clear()
        open.yield()
        try await Task.sleep(for: .seconds(0.3))
        #expect(!rides.hasFiles && rides.count == 0 && rides.made == 0 && told == 0)
        // and in the middle of making one
        let again = self.rides()
        again.changed = { told += 1 }
        world.takes = 0.3
        #expect(again.heights(of: r, near: 500, world) == nil)
        #expect(await until { again.made == 1 })
        again.clear()
        world.takes = 0
        try await Task.sleep(for: .seconds(0.7))
        #expect(!again.hasFiles && again.count == 0 && told == 0)
        #expect(await until { again.heights(of: r, near: 500, world) != nil })
        #expect(await until { told == 1 })
    }

    /// Who is not drawn until its heights are there stands on them at once; who was drawn before goes over to them softly. And nobody is waited for longer than some two seconds.
    @Test func whoWaitsForItsHeightsIsThereAtOnce() async throws {
        let rides = rides(), (waits, goes) = (Self.ride(0), Self.ride(1))
        #expect(rides.awaits(waits, near: 500, world) && rides.heights(of: goes, near: 500, world) == nil)
        #expect(await until { !rides.isAtWork })
        #expect(!rides.awaits(waits, near: 500, world))
        #expect(try #require(rides.heights(of: waits, near: 500, world)).settles == -.infinity)
        #expect(try #require(rides.heights(of: goes, near: 500, world)).settles > 0)
        // there is no land, so they never come
        world.hasLand = false
        let never = Self.ride(2), began = ContinuousClock.now
        #expect(rides.awaits(never, near: 500, world))
        #expect(await until { !rides.awaits(never, near: 500, world) })
        #expect(began.duration(to: .now) > .seconds(WorldRides.waits - 0.1))
        // a train without the survey has none
        world.hasLand = true
        let lost = Self.ride(3, .rail)
        #expect(rides.awaits(lost, near: 500, world))
        #expect(await until { !rides.isAtWork })
        #expect(!rides.awaits(lost, near: 500, world))
    }

    /// Without land there is nothing, until there is some; a cable car never has any, nor a train without the survey: it goes straight through its tunnels, not over the mountains.
    @Test func withoutLandThereIsNothing() async throws {
        let rides = rides(), r = Self.ride(0)
        world.hasLand = false
        #expect(rides.heights(of: r, near: 500, world) == nil)
        try await Task.sleep(for: .seconds(0.2))
        #expect(rides.heights(of: r, near: 500, world) == nil)
        world.hasLand = true
        #expect(await until { rides.heights(of: r, near: 500, world) != nil })
        #expect(rides.heights(of: Self.ride(1, .cableway), near: 500, world) == nil && rides.count == 1)
        let made = rides.made
        #expect(rides.heights(of: Self.ride(2, .rail), near: 500, world) == nil)
        #expect(await until { rides.made == made + 1 && rides.count == 1 })
        #expect(rides.heights(of: Self.ride(2, .rail), near: 500, world) == nil && rides.made == made + 1)
    }

    /// Metres and places that are none, and a vehicle far beyond both ends.
    @Test func nonsenseIsNoCrash() async throws {
        let rides = rides()
        var r = Self.ride(0)
        (r.behind, r.back, r.next) = (Self.ride(1).now, 1000, Self.ride(2).now)
        for m in [-Double.infinity, .nan, .infinity] { #expect(rides.heights(of: r, near: m, world) == nil) }
        for m in [-1e12, -50_000, 50_000, 1e12] { _ = rides.heights(of: r, near: m, world) }
        #expect(await until { rides.heights(of: r, near: 50_000, world) != nil })
        let h = try #require(rides.heights(of: r, near: 500, world))
        for m in [-Double.infinity, -1e300, .nan, 1e300, .infinity] { _ = h.at(m, now: 0) }
        #expect(h.at(500, now: .infinity).sea == 500)
    }
}
