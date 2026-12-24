import CoreLocation
import QuartzCore
import simd

/// The heights of the ways that vehicles go on (`WayHeights`), made away from the main thread on the land, the bridges and the stations that are there: each way once, whoever goes on it, and again
/// in small, soft steps when what is under it has changed.
final class WorldRides {
    private struct Name: Hashable { var path: EncodedPath, mode: Kante_V1_Mode }
    private final class Way {
        var track: RideTrack?, heights: WayHeights?
        /// The metre it was made round, and on what.
        var middle = 0.0, land: [TileKey] = [], version = -1, rails = -1
        /// Where it is wanted, when it was last asked for, and when it was last looked at.
        var wanted = 0.0, asked = 0.0, looked = -Double.infinity
        var isBusy = false, isBroken = false
    }

    private var ways: [Name: Way] = [:], busy = 0, made = 0, swept = 0.0
    /// The survey of the tracks, and OpenStreetMap's tunnels; nothing is made before they are read.
    private var tracks: RailTracks?, tunnels: RailTunnels?, isRead = false

    /// Metres of a way that are made at once, to both sides of the vehicle, and how far it goes on before the next.
    private nonisolated static let reach = 1500.0, goes = 700.0
    /// Seconds between two looks at what is under a way; and until one that nobody asks for goes.
    private static let again = 0.4, idle = 20.0
    private static let atOnce = 2

    /// - Parameter read: gets both files
    init(_ read: @escaping @Sendable () async -> (RailTracks?, RailTunnels?) = { (await RailTracks.load(), await RailTunnels.load()) }) {
        Task { [weak self] in
            let (a, b) = await read()
            guard let self else { return }
            (tracks, tunnels, isRead) = (a, b, true)
        }
    }

    func heights(of ride: RideWay, near metres: Double, _ world: WorldContext) -> RideHeights? {
        let now = CACurrentMediaTime()
        sweep(now)
        guard let on = way(ride.now, ride.mode, min(max(0, metres), ride.length), now, world) else { return nil }
        // (what lies beyond an end is made as soon as the vehicle may reach it)
        let behind = ride.behind.flatMap { metres < 500 ? way($0, ride.mode, min(ride.back, ride.back + metres), now, world) : nil }
        let next = ride.next.flatMap { metres > ride.length - 500 ? way($0, ride.mode, max(0, metres - ride.length), now, world) : nil }
        return RideHeights(ride, now: on, behind: behind, next: next)
    }

    private func way(_ path: EncodedPath, _ mode: Kante_V1_Mode, _ metres: Double, _ now: Double, _ world: WorldContext) -> WayHeights? {
        let name = Name(path: path, mode: mode), w = ways[name] ?? { let w = Way(); ways[name] = w; return w }()
        (w.asked, w.wanted) = (now, metres)
        if isRead, !w.isBusy, !w.isBroken, busy < Self.atOnce, now - w.looked > Self.again { look(name, w, now, world) }
        return w.heights
    }

    /// Whether it lies on something else by now, and if so, it is made anew.
    private func look(_ name: Name, _ w: Way, _ now: Double, _ world: WorldContext) {
        guard let store = (world.ground as? LandPart)?.store else { return }
        let rails = world.rails?.railsVersion ?? 0, isFar = abs(w.wanted - w.middle) > Self.goes
        guard w.heights == nil || isFar || w.version != store.version || w.rails != rails else { return }
        w.looked = now
        let stations = (world.rails as? StationPart)?.drawn ?? [], bridges = (world.decks as? BridgePart)?.index, tracks = tracks, tunnels = tunnels, wanted = w.wanted, old = w.heights, track = w.track
        // (the land of a square round it: what may lie under it)
        var sheets: [LandSheet] = [], keys: [TileKey] = []
        if let track {
            let i = Int(wanted / WayHeights.step), n = Int(Self.reach / WayHeights.step), part = track.places[max(0, min(i - n, track.places.count - 1))...min(track.places.count - 1, i + n)]
            sheets = store.sheets(in: Self.square(part))
            keys = sheets.map(\.key)
            let isSame = keys == w.land && w.rails == rails && !isFar && w.heights != nil
            (w.version, w.rails) = (store.version, rails)
            if isSame { return }
        }
        w.isBusy = true
        busy += 1
        made += 1
        let version = made
        Task { [sheets, keys] in
            defer { w.isBusy = false; busy -= 1 }
            // (at first only which track it is on: with that is known which land it needs)
            guard let track else {
                w.track = await Self.track(name.path, name.mode, tracks, tunnels)
                w.isBroken = w.track == nil
                w.looked = -.infinity
                return
            }
            guard let found = await Self.make(track, wanted, sheets, stations, bridges) else { return }
            let now = CACurrentMediaTime()
            w.heights = WayHeights(found.heights, under: found.under, version: version, after: old, now: now)
            (w.middle, w.land) = (wanted, keys)
            // (a map that stands still has to be drawn for it)
            world.feed.arrived()
        }
    }

    @concurrent private nonisolated static func track(_ path: EncodedPath, _ mode: Kante_V1_Mode, _ tracks: RailTracks?, _ tunnels: RailTunnels?) async -> RideTrack? { RideTrack(path, mode, tracks, tunnels) }

    @concurrent private nonisolated static func make(_ t: RideTrack, _ metres: Double, _ sheets: [LandSheet], _ stations: [StationRails], _ bridges: BridgeIndex?) async -> (heights: [Float], under: [Bool])? {
        let i = Int(metres / WayHeights.step), n = Int(reach / WayHeights.step)
        return RideProfile.heights(t, ground(sheets, stations, bridges), in: i - n..<i + n + 1)
    }

    /// What is drawn, for `RideProfile`.
    nonisolated static func ground(_ sheets: [LandSheet], _ stations: [StationRails], _ bridges: BridgeIndex?) -> RideGround {
        let land = BridgeLand(sheets), there = land.isEmpty ? nil : land
        return RideGround(land: { p in there?.spot(p) }, rails: { p in stations.lazy.compactMap { $0.height(at: p) }.first }, decks: { p, toward, onRails, add in
            guard let bridges else { return }
            bridges.each(at: p, toward: toward, room: onRails ? 4 : 2.5) { s in
                guard s.along > 0.85, (onRails ? BridgeFile.Ways.rails : .roads).has(bridges.file.pieces[s.piece].way) else { return }
                add(bridges.height(s, at: p) { there?.spot($0)?.sea }, s.beside)
            }
        })
    }

    private static func square(_ p: ArraySlice<CLLocationCoordinate2D>) -> MercatorRect {
        var r = MercatorRect(west: 1, north: 1, east: 0, south: 0)
        for q in p { let x = LocalFrame.x(q.longitude), y = LocalFrame.y(q.latitude); r = MercatorRect(west: min(r.west, x), north: min(r.north, y), east: max(r.east, x), south: max(r.south, y)) }
        // (some metres round it: a bridge's end lies beside the way)
        return MercatorRect(west: r.west - 1e-6, north: r.north - 1e-6, east: r.east + 1e-6, south: r.south + 1e-6)
    }

    private func sweep(_ now: Double) {
        guard now - swept > 5 else { return }
        swept = now
        ways = ways.filter { $0.value.isBusy || now - $0.value.asked < Self.idle }
    }

    /// Nobody sees the world, or there is little memory: all of it is made again when it is asked for.
    func clear() { ways = ways.filter { $0.value.isBusy } }
}
