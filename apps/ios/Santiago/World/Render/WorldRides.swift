import CoreLocation
import QuartzCore
import simd

/// What a part of a way lies on: the same, and its heights are the same.
nonisolated struct RideUnder: Equatable, Sendable {
    var land: [TileKey] = []
    /// The stations whose rails are drawn there: where, and their level.
    var rails: [SIMD3<Double>] = []
    /// `BridgePart.version`: a landmark told of later changes how the bridges beside it come to the land.
    var bridges = 0
}

/// What `WorldRides` asks of the world.
protocol RideWorld: AnyObject {
    /// Other numbers whenever land, rails or bridges came or went, wherever that was.
    var ridesVersion: SIMD3<Int> { get }
    /// What is drawn in a square, and how it is put together, away from the main thread; nil: there is no land at all.
    func under(_ square: MercatorRect) -> (what: RideUnder, make: @Sendable () -> RideGround)?
}

/// The heights of the ways that vehicles go on (`WayHeights`), made away from the main thread on the land, the bridges and the stations that are there: each kilometre of a way once, whoever goes
/// on it, and again in small, soft steps when what is under it has changed.
final class WorldRides {
    /// The survey of the tracks, and OpenStreetMap's tunnels.
    struct Files: Sendable { var tracks: RailTracks?, tunnels: RailTunnels?, deep: TunnelHeights? }
    /// A way's track, and the floor at its places that are in long tunnels of roads (`TunnelFloors.through`).
    private nonisolated struct Track: Sendable { var it: RideTrack, inside: [SIMD2<Double>: Double] = [:] }
    private struct Name: Hashable { var path: EncodedPath, mode: Kante_V1_Mode }
    private final class Way {
        var track: Track?, parts: [Int: Part] = [:]
        /// Its track is being looked for; there is none to be found.
        var isBusy = false, isBroken = false
    }
    /// A kilometre of it: two vehicles far from each other on one long way have one each.
    private final class Part {
        var heights: WayHeights?, square: MercatorRect?
        /// What it was made on, and as of when that is still so.
        var under: RideUnder?, version = SIMD3(repeating: -1)
        /// When it was last asked for, and when it was last looked at.
        var asked = 0.0, looked = -Double.infinity, isBusy = false
        /// Since when its heights are waited for, and whether nobody is drawn on it until they are there.
        var since: Double?, isAwaited = false
        func isDue(_ now: Double,
                   _ version: SIMD3<Int>) -> Bool
        {
            !isBusy && now - looked > WorldRides
                .again && (heights == nil || self.version != version)
        }
    }

    private var ways: [Name: Way] = [:], busy = 0, files: Files?, isReading = false
    private weak var world: (any RideWorld)?
    /// Another number once all was cleared: what was begun before that is thrown away when it comes.
    private var era = 0
    private var isStarting = false, isTelling = false, sweeper: Task<Void, Never>?
    /// How many times heights have been made.
    private(set) var made = 0
    /// Some are others now: what stands on them is laid out again, also on a map that stands still. Not more often than twenty times a second, however many there are.
    var changed: () -> Void = {}

    /// Its parts are made before all others.
    var first: RideWay?

    /// Metres of a part; how far to both sides of its middle it lies on what is drawn; and how far from there a vehicle, as long as it is, may stand on it.
    nonisolated static let size = 1000.0, reach = 1500.0, good = 1050.0
    /// Seconds between two looks at what is under a part.
    private static let again = 0.4
    /// How many are made at once, and how many are looked at in one go that turn out to lie on the same as before.
    private static let atOnce = 2, looks = 8
    /// Seconds until a part that nobody asks for goes; with the last of them go the files.
    private let idle: Double
    /// Seconds for which a part counts as wanted since it was asked for.
    private let fresh: Double
    private let read: @Sendable () async -> Files

    /// - Parameter read: gets the files, when the first ride is asked for
    init(
        idle: Double = 20,
        fresh: Double = 5,
        _ read: @escaping @Sendable () async -> Files = { Files(
            tracks: await RailTracks.load(),
            tunnels: await RailTunnels.load(),
            deep: await RailTunnels.loadHeights()
        ) }
    ) {
        (self.idle, self.fresh, self.read) = (idle, fresh, read)
    }

    /// How many parts it keeps.
    var count: Int { ways.values.reduce(0) { $0 + $1.parts.count } }
    var hasFiles: Bool { files != nil }
    /// Something is being made or told, or will be in a moment: tests wait for the end of it, not for a time.
    var isAtWork: Bool { isReading || isStarting || isTelling || busy > 0 }

    func heights(of ride: RideWay, near metres: Double, _ world: any RideWorld) -> RideHeights? {
        guard RideProfile.isOnGround(ride.mode), metres.isFinite, ride.length.isFinite,
              ride.back.isFinite else { return nil }
        let now = CACurrentMediaTime()
        self.world = world
        if files == nil, !isReading { open() }
        let on = part(ride.now, ride.mode, metres, of: ride.length, now, world)
        // (what lies beyond an end is made as soon as the vehicle may reach it)
        let behind = ride.behind.flatMap { metres < 500 ? part(
            $0,
            ride.mode,
            ride.back + metres,
            of: ride.back,
            now,
            world
        ) : nil }
        let next = ride.next.flatMap { metres > ride.length - 500 ? part(
            $0,
            ride.mode,
            metres - ride.length,
            of: .infinity,
            now,
            world
        ) : nil }
        return on.map { RideHeights(ride, now: $0, behind: behind, next: next) }
    }

    private func open() {
        isReading = true
        Task { [era] in
            let f = await read()
            guard era == self.era else { return }
            (files, isReading) = (f, false)
            start()
        }
    }

    /// How long one is not drawn at most because its heights are still being made, seconds.
    static let waits = 2.0
    /// Whether the heights there are on their way and may still be waited for: whoever comes into the picture in a tunnel would first be up on the land and then sink to its track. When they come it is there at once.
    func awaits(_ ride: RideWay, near metres: Double, _ world: any RideWorld) -> Bool {
        guard heights(of: ride, near: metres, world) == nil, let w = ways[Name(path: ride.now, mode: ride.mode)],
              !w.isBroken, let p = w.parts[Self.index(metres, of: ride.length)] else { return false }
        let now = CACurrentMediaTime(), since = p.since ?? now
        (p.since, p.isAwaited) = (since, now - since < Self.waits)
        return p.isAwaited
    }

    /// Which part of a way that long a metre of it is in. (What is left at the end, less than a kilometre, belongs to the last one.)
    private static func index(_ metres: Double, of length: Double) -> Int {
        min(Int(max(0, min(metres, length, 1e6)) / size), max(0, Int(min(length, 1e6) / size) - 1))
    }

    private static func middle(_ part: Int) -> Double {
        (Double(part) + 0.5) * size
    }

    private func part(
        _ path: EncodedPath,
        _ mode: Kante_V1_Mode,
        _ metres: Double,
        of length: Double,
        _ now: Double,
        _ world: any RideWorld
    ) -> WayHeights? {
        let name = Name(path: path, mode: mode), w = ways[name] ?? { let w = Way(); ways[name] = w; return w }()
        guard !w.isBroken else { return nil }
        let i = Self.index(metres, of: length), metres = max(0, min(metres, length, 1e6)),
            p = w.parts[i] ?? { let p = Part(); w.parts[i] = p; return p }()
        p.asked = now
        if !isStarting, busy < Self.atOnce, p.isDue(now, world.ridesVersion) { startSoon() }
        if sweeper == nil { sweep() }
        // (until it is made, the one it comes from, which goes on beyond its end)
        return p.heights ?? [i - 1, i + 1].lazy
            .compactMap { abs(metres - Self.middle($0)) < Self.good ? w.parts[$0]?.heights : nil }.first
    }

    /// Once all of this frame have asked: those without heights go first, not those that are drawn first.
    /// - Parameter wait: seconds, for what is left to another frame
    private func startSoon(after wait: Double = 0) {
        isStarting = true
        Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            isStarting = false
            start()
        }
    }

    /// Makes as many as may be made at once, and goes on when one is done: not only when a frame asks.
    private func start() {
        guard let files, let world, busy < Self.atOnce else { return }
        let now = CACurrentMediaTime(), version = world.ridesVersion
        var due: [(name: Name, way: Way, i: Int, part: Part)] = []
        for (name, w) in ways where !w.isBroken { for (i, p) in w.parts where now - p.asked < fresh && p.isDue(
            now,
            version
        ) { due.append((name, w, i, p)) } }
        let own = first.map { Set([$0.behind, $0.now, $0.next].compactMap(\.self)) } ?? []
        due
            .sort { a, b in
                own.contains(a.name.path) != own.contains(b.name.path) ? own.contains(a.name.path) :
                    (a.part.heights == nil) != (b.part.heights == nil) ? a.part.heights == nil : a.part.looked < b.part
                    .looked
            }
        var same = 0
        for d in due {
            guard busy < Self.atOnce else { return }
            guard same < Self.looks else { if !isStarting { startSoon(after: 0.016) }; return }
            if d.part.heights != nil, !isOther(d.part, world) { same += 1 } else if !d.way.isBusy { make(
                d.name,
                d.way,
                d.i,
                d.part,
                files,
                world
            ) }
        }
    }

    /// Whether what lies under the part itself is another than what it was made on: elsewhere it may change as it likes.
    private func isOther(_ p: Part, _ world: any RideWorld) -> Bool {
        p.looked = CACurrentMediaTime()
        guard let square = p.square, let under = world.under(square)?.what, under == p.under else { return true }
        p.version = world.ridesVersion
        return false
    }

    private func make(_ name: Name, _ w: Way, _ i: Int, _ p: Part, _ files: Files, _ world: any RideWorld) {
        (p.isBusy, w.isBusy) = (true, w.track == nil)
        busy += 1
        made += 1
        let version = made, known = w.track
        Task { [weak world, era] in
            defer { p.isBusy = false; p.looked = CACurrentMediaTime(); busy -= 1; start() }
            // (at first which track it is on: with that is known which land it needs)
            let found = if let known { known } else { await Self.track(name.path, name.mode, files) }
            if known == nil { w.isBusy = false }
            guard era == self.era else { return }
            guard let track = found else { (w.isBroken, w.parts) = (true, [:]); return }
            w.track = track
            let n = Int(Self.reach / WayHeights.step), at = Int(Self.middle(i) / WayHeights.step),
                part = (at - n ..< at + n + 1).clamped(to: 0 ..< track.it.places.count)
            guard let world, !part.isEmpty else { return }
            let square = p.square ?? Self.square(track.it.places[part])
            p.square = square
            guard let under = world.under(square) else { return }
            let isFirst = p.heights == nil, on = world.ridesVersion
            guard let h = await Self.heights(track, under.make, part, files, isFirst: isFirst),
                  era == self.era else { return }
            let now = CACurrentMediaTime()
            if let old = p.heights { p.heights = WayHeights(
                h.heights,
                under: h.under,
                aside: h.aside,
                first: part.lowerBound,
                version: version,
                after: old,
                now: now
            ) } else {
                // (whoever comes from the part beside it stood on that one's until now)
                var before = h.before, aside: [Int8]?
                for j in [i - 1, i + 1] {
                    guard let beside = w.parts[j]?.heights else { continue }
                    aside = aside ?? [Int8](repeating: 0, count: part.count)
                    for k in part where abs(Double(k) * WayHeights.step - Self.middle(j)) < Self.reach {
                        let metres = Double(k) * WayHeights.step
                        before[k - part.lowerBound] = Float(beside.sea(metres, now))
                        aside![k - part.lowerBound] = WayHeights.small(beside.aside(metres, now))
                    }
                }
                p.heights = WayHeights(
                    h.heights,
                    under: h.under,
                    aside: h.aside,
                    first: part.lowerBound,
                    version: version,
                    from: p.isAwaited ? [] : before,
                    aside: aside,
                    now: now
                )
            }
            (p.under, p.version) = (under.what, on)
            tell()
        }
    }

    private func tell() {
        guard !isTelling else { return }
        isTelling = true
        Task { [era] in
            try? await Task.sleep(for: .milliseconds(50))
            isTelling = false
            if era == self.era { changed() }
        }
    }

    /// nil also for a train without the survey: it keeps the heights it has by itself, straight through its tunnels, instead of going over the mountains.
    @concurrent private nonisolated static func track(_ path: EncodedPath, _ mode: Kante_V1_Mode,
                                                      _ files: Files) async -> Track?
    {
        guard files.tracks != nil || !RideTrack.runsOnRails(mode), let t = RideTrack(
            path,
            mode,
            files.tracks,
            files.tunnels
        ) else { return nil }
        return Track(
            it: t,
            inside: RideTrack.runsOnRails(mode) ? [:] : TunnelIndex.app?.floors.through(
                t.places,
                t.toward,
                step: WayHeights.step
            ) ?? [:]
        )
    }

    /// Those of the part alone.
    /// - Parameter isFirst: it was drawn by the places of its parts until now: those heights as well, to go on from
    @concurrent private nonisolated static func heights(
        _ track: Track,
        _ make: @Sendable () -> RideGround,
        _ part: Range<Int>,
        _ files: Files,
        isFirst: Bool
    ) async -> (heights: [Float], under: [Bool], aside: [Int8], before: [Float])? {
        var g = make()
        let t = track.it, inside = track.inside, decks = g.decks
        // (whoever goes through a long tunnel is on its floor, not on the hill)
        if !inside.isEmpty {
            g.decks = { p, toward, mode, add in
                if let sea = inside[SIMD2(p.latitude, p.longitude)] { add(sea, 0) }
                decks(p, toward, mode, add)
            }
        }
        guard let h = RideProfile.heights(t, g, in: part) else { return nil }
        var before: [Float] = []
        if isFirst {
            before = Array(h.heights[part])
            for (k, sea) in RideProfile.apart(t, g, in: part, files.tunnels, files.deep)
                .enumerated() { if let sea { before[k] = Float(sea) } }
        }
        return (Array(h.heights[part]), Array(h.under[part]), h.aside.isEmpty ? [] : Array(h.aside[part]), before)
    }

    /// What is drawn, for `RideProfile`.
    nonisolated static func ground(
        _ sheets: [LandSheet],
        _ stations: [StationRails],
        _ bridges: BridgeIndex?,
        floors: TunnelFloors? = TunnelIndex.app?.floors
    ) -> RideGround {
        let land = BridgeLand(sheets), there = land.isEmpty ? nil : land
        return RideGround(
            land: { p in there?.spot(p) },
            rails: { p in stations.lazy.compactMap { $0.height(at: p) }.first },
            decks: { p, toward, mode, add in
                // (the floor of a short tunnel or an underpass is as good as a deck)
                if !RideTrack.runsOnRails(mode) { floors?.each(at: p, toward: toward, on: .road, add) }
                if let bridges { decks(bridges, p, toward, mode, land: { there?.spot($0)?.sea }, add) }
            },
            road: { p, toward, sea in bridges?.road(at: p, toward: toward, height: sea) }
        )
    }
    /// The decks one of this kind may be on. A funicular keeps to the height they were measured at, also where a deck's end is drawn down to the land: it lies on its own bed, and its bridge may be a landmark (Zürich's Polybahn), whose ends stay where they are.
    nonisolated static func decks(
        _ bridges: BridgeIndex,
        _ p: CLLocationCoordinate2D,
        _ toward: SIMD2<Double>,
        _ mode: Kante_V1_Mode,
        land: (CLLocationCoordinate2D) -> Double?,
        _ add: (Double, Double) -> Void
    ) {
        let onRails = RideTrack.runsOnRails(mode)
        bridges.each(at: p, toward: toward, room: onRails ? 4 : 2.5) { s in
            guard s.along > 0.85,
                  (onRails ? BridgeFile.Ways.rails : .roads).has(bridges.file.pieces[s.piece].way) else { return }
            guard mode == .funicular else { return add(bridges.height(s, at: p, land), s.beside) }
            // (some metres beyond its end the deck is still near, but as steep as a funicular is no longer as high)
            if s.toLand > 0 { add(s.height, s.beside) }
        }
    }

    private static func square(_ p: ArraySlice<CLLocationCoordinate2D>) -> MercatorRect {
        var r = MercatorRect(west: 1, north: 1, east: 0, south: 0)
        for q in p { let x = LocalFrame.x(q.longitude), y = LocalFrame.y(q.latitude); r = MercatorRect(
            west: min(r.west, x),
            north: min(r.north, y),
            east: max(r.east, x),
            south: max(r.south, y)
        ) }
        // (some metres round it: a bridge's end lies beside the way)
        return MercatorRect(west: r.west - 1e-6, north: r.north - 1e-6, east: r.east + 1e-6, south: r.south + 1e-6)
    }

    /// What nobody asks for any more goes, also when no frame is drawn, as over the flat map.
    private func sweep() {
        sweeper = Task { [weak self, idle] in
            while true {
                try? await Task.sleep(for: .seconds(idle / 4))
                guard let self, !Task.isCancelled else { return }
                let now = CACurrentMediaTime()
                for w in ways.values where !w.isBroken { w.parts = w.parts.filter { now - $0.value.asked < idle } }
                // (one without heights is remembered as long as there are others)
                ways = ways.filter { $0.value.isBroken || !$0.value.parts.isEmpty }
                if ways.values.allSatisfy(\.isBroken) { clear(); return }
            }
        }
    }

    /// Nobody sees the world, or there is little memory: all of it is made again when it is asked for. (What is on its way is thrown away when it comes.)
    func clear() {
        era += 1
        sweeper?.cancel()
        (ways, files, isReading, sweeper) = ([:], nil, false, nil)
    }
}

extension WorldContext: RideWorld {
    /// Another number whenever other bridges and short tunnels are known.
    var carriers: Int { (decks == nil ? 0 : 1 + ridesVersion.z) * 2 + (tunnels?.index == nil ? 0 : 1) }
    var ridesVersion: SIMD3<Int> { SIMD3(
        (ground as? LandPart)?.store.version ?? 0,
        rails?.railsVersion ?? 0,
        (decks as? BridgePart)?.version ?? 0
    ) }
    func under(_ square: MercatorRect) -> (what: RideUnder, make: @Sendable () -> RideGround)? {
        guard let store = (ground as? LandPart)?.store else { return nil }
        let sheets = store.sheets(in: square),
            stations = ((rails as? StationPart)?.drawn ?? []).filter { $0.square.meets(square) },
            part = decks as? BridgePart, bridges = part?.index
        return (
            RideUnder(
                land: sheets.map(\.key),
                rails: stations.map { SIMD3($0.frame.x, $0.frame.y, $0.level) }.sorted { ($0.x, $0.y) < ($1.x, $1.y) },
                bridges: part?.version ?? 0
            ),
            { WorldRides.ground(sheets, stations, bridges) }
        )
    }
}
