import CoreLocation
import Foundation

/// A vehicle as the map draws it. `Live/` makes them of the engine's answers; `hop` says where it is at any moment.
nonisolated struct MapVehicle: Identifiable, Sendable {
    /// `tripID|serviceDate`
    var id: String
    var hop: VehicleHop
    var make: VehicleMake
    var line: ShownLine
    var headsign: String
    /// Followed by live data; one known from the timetable only, or not heard of for long, is drawn faded.
    var live = true
    /// Not in the timetable: its badge has a dashed line inside.
    var extra = false
    /// How many answers have come without it.
    var missed = 0

    /// The vehicles of a new answer, and those it left out: an answer sometimes misses one, so it goes only after `misses`.
    static func merge(_ old: [MapVehicle], _ new: [MapVehicle], misses: Int = 2) -> [MapVehicle] {
        let keys = Set(new.map(\.id))
        return new + old.filter { !keys.contains($0.id) && $0.missed < misses }.map { var v = $0; v.missed += 1; return v }
    }
}

/// Where the vehicles are shown, frame by frame (src/live.ts `VehicleLayout`): each moves on along its way, lies along it
/// part by part, and keeps behind the one ahead on the same track or lane (the times two are placed by are not as exact as
/// their length is long).
nonisolated final class VehicleLayout {
    struct Placed {
        var vehicle: MapVehicle
        var shown: VehicleMotion.Shown
        /// Each part's rear and front; nil where the way it lies on is not known: a dot.
        var cars: [(CLLocationCoordinate2D, CLLocationCoordinate2D)]?
        /// Which parts are in a tunnel.
        var tunnel: [Bool] = []
        /// Metres a second.
        var speed: Double
    }

    enum Seen { case yes, near, no }

    let bodies: VehicleBodies
    /// nil until they are read.
    var tunnels: RailTunnels?
    private(set) var shown: [String: VehicleMotion.Shown] = [:]

    private struct Held { var back: Double; var speed: Double; var inset: Double }
    private struct Item {
        var v: MapVehicle, s: VehicleMotion.Shown, len: Double, inset: Double, body: [CLLocationCoordinate2D]?
        var dir: (x: Double, y: Double), c: CLLocationCoordinate2D, near: Bool
    }
    private struct Pair { var rear: String, front: String, raw: Double, need: Double }

    private var held: [String: Held] = [:]
    /// Of two on one track, the one in front.
    private var order: [String: String] = [:]
    private var steppedAt: Double?, placedAt: Double?
    private var stepped: [String: Double] = [:]
    private var frame = 0

    private static let laneM = 1.5, sameWay = 0.9, roomM = 2.0, moveUp = 6.0, glideUpS = 3.0, lookM = 60.0, brake = 1.2, accel = 1.2

    init(bodies: VehicleBodies = VehicleBodies()) { self.bodies = bodies }

    func keep(_ keys: Set<String>) {
        shown = shown.filter { keys.contains($0.key) }
        stepped = stepped.filter { keys.contains($0.key) }
        held = held.filter { keys.contains($0.key) }
        order = order.filter { pair, _ in pair.split(separator: "\n").allSatisfy { keys.contains(String($0)) } }
    }

    /// Moves the vehicles on to `tNow` (the engine's clock, s); `clock`: this device's, s. Those far out of view, for which
    /// `near` is false, take turns. `led`: the one the camera goes along with, which moves with the camera only (`step(one:)`).
    func step(_ list: [MapVehicle], at tNow: Double, clock: Double, led: String? = nil, near: ((CLLocationCoordinate2D) -> Bool)? = nil) {
        frame += 1
        for (i, v) in list.enumerated() {
            let s = shown[v.id]
            if s != nil, v.id == led { continue }
            if let s, let near, (i + frame) % 8 != 0, !near(s.coordinate) { continue }
            shown[v.id] = VehicleMotion.show(s, answer: v.hop, at: tNow, dt: clock - (stepped[v.id] ?? clock), paths: bodies.paths)
            stepped[v.id] = clock
        }
    }

    /// Moves one on by itself, for the camera that goes along with it: in the frame that is about to be drawn it is where the camera is.
    func step(one v: MapVehicle, at tNow: Double, clock: Double) {
        shown[v.id] = VehicleMotion.show(shown[v.id], answer: v.hop, at: tNow, dt: clock - (stepped[v.id] ?? clock), paths: bodies.paths)
        stepped[v.id] = clock
    }

    /// The middle of a vehicle as it is drawn: before the platform's end, or behind the one ahead, not where its times alone would have it.
    func middle(of id: String, clock: Double) -> CLLocationCoordinate2D? {
        guard let s = shown[id] else { return nil }
        guard let h = held[id], let placedAt, clock - placedAt < 1, h.inset + h.back > 0.01 else { return s.coordinate }
        return bodies.body(s.hop, share: s.f, length: 0, before: s.before, back: h.inset + h.back)?.first ?? s.coordinate
    }

    /// Where each of the vehicles lies now. `seen` gets a vehicle's place and how far it reaches from it (m).
    func place(_ list: [MapVehicle], clock: Double, seen: (CLLocationCoordinate2D, Double) -> Seen) -> [Placed] {
        let dt = placedAt.map { min(1, max(0, clock - $0)) } ?? 0
        placedAt = clock
        var items: [Item] = []
        items.reserveCapacity(list.count)
        for v in list {
            guard let s = shown[v.id] else { continue }
            let len = v.make.length, d = seen(s.coordinate, len / 2 + 10)
            if d == .no { continue }
            let body = bodies.body(s.hop, share: s.f, length: len, before: s.before)
            var dir = (x: 0.0, y: 0.0)
            if let p = body?.first, let q = body?.last, body!.count > 1 {
                let to = LiveGeo.xy(q, from: p), l = hypot(to.x, to.y)
                if l > 0 { dir = (to.x / l, to.y / l) }
            }
            let inset = bodies.inset(s.hop, share: s.f, length: len)
            let c = inset > 0 ? bodies.body(s.hop, share: s.f, length: 0, before: s.before, back: inset)?.first ?? s.coordinate : s.coordinate
            items.append(Item(v: v, s: s, len: len, inset: inset, body: body, dir: dir, c: c, near: d == .near))
        }
        let (pairs, room) = pairs(items)
        // one that comes into view behind another starts behind it
        var fresh: [String: Double] = [:]
        for P in items where held[P.v.id] == nil { fresh[P.v.id] = 0 }
        if !fresh.isEmpty {
            for _ in 0..<4 { for p in pairs { if let was = fresh[p.rear] { fresh[p.rear] = max(was, p.need - p.raw + (fresh[p.front] ?? back(p.front))) } } }
        }
        let was = held
        held = [:]
        return items.compactMap { P in
            let id = P.v.id
            var back = fresh[id] ?? 0, u = P.s.speed
            if let h = was[id] {
                let (r, ahead) = room[id] ?? (.infinity, 0)
                let gone = max(0, u * dt + h.inset - P.inset), v = dt > 0 ? gone / dt : u
                let free = !r.isFinite ? Double.infinity : r < 0 ? 0 : ahead + (2 * Self.brake * 0.8 * max(0, r - 0.5)).squareRoot()
                u = max(0, h.speed + min(max(min(v + min(Self.moveUp, h.back / Self.glideUpS), free) - h.speed, -Self.brake * 2 * dt), Self.accel * dt))
                let left = h.back + gone - u * dt
                back = max(0, left)
                if left <= 0 { u = v }
            }
            held[id] = Held(back: back, speed: u, inset: P.inset)
            if P.near { return nil }
            return lay(P.v, P.s, on: back > 0.01 ? bodies.body(P.s.hop, share: P.s.f, length: P.len, before: P.s.before, back: back) : P.body, speed: u)
        }
    }

    /// One of them where it has gone since, as far behind the one ahead as it was.
    func again(_ p: Placed) -> Placed {
        guard let s = shown[p.vehicle.id] else { return p }
        return lay(p.vehicle, s, on: bodies.body(s.hop, share: s.f, length: p.vehicle.make.length, before: s.before, back: back(p.vehicle.id)), speed: p.speed)
    }

    /// Its parts along the way it covers.
    private func lay(_ v: MapVehicle, _ s: VehicleMotion.Shown, on body: [CLLocationCoordinate2D]?, speed: Double) -> Placed {
        guard let body, body.count > 1 else { return Placed(vehicle: v, shown: s, cars: nil, speed: speed) }
        let cum = LiveGeo.cumKm(body), total = cum[cum.count - 1], scale = total > 0 ? total / v.make.length : 0.001
        var cars: [(CLLocationCoordinate2D, CLLocationCoordinate2D)] = [], at = 0.0
        for part in v.make.parts {
            cars.append((LiveGeo.pointAt(body, cum, km: at * scale), LiveGeo.pointAt(body, cum, km: (at + part) * scale)))
            at += part + v.make.gap
        }
        let under = v.make.rail ? tunnels.map { t in cars.map { t.isUnder($0.0, $0.1, v.hop.mode) } } : nil
        return Placed(vehicle: v, shown: s, cars: cars, tunnel: under ?? [], speed: speed)
    }

    // MARK: Behind one another

    private func back(_ id: String) -> Double { held[id]?.back ?? 0 }

    /// Which vehicles follow which on one track or lane, and the room each has to the one ahead (m, and that one's speed).
    private func pairs(_ items: [Item]) -> ([Pair], [String: (Double, Double)]) {
        var pairs: [Pair] = [], room: [String: (Double, Double)] = [:]
        guard let last = items.last else { return ([], [:]) }
        let kx = LiveGeo.kx(at: last.c.latitude), ky = LiveGeo.mPerDeg
        let cell = min(400, max(50, items.reduce(0) { max($0, $1.len) } + Self.roomM + Self.lookM))
        struct Cell: Hashable { var x: Int, y: Int }
        var cells: [Cell: [Int]] = [:]
        for (n, P) in items.enumerated() where (P.dir.x != 0 || P.dir.y != 0) && (P.v.make.rail || P.v.make.road) {
            cells[Cell(x: Int((P.c.longitude * kx / cell).rounded(.down)), y: Int((P.c.latitude * ky / cell).rounded(.down))), default: []].append(n)
        }
        func record(_ A: Item, _ B: Item, _ diff: Double, _ need: Double) {
            let a = A.v.id, b = B.v.id, key = a < b ? "\(a)\n\(b)" : "\(b)\n\(a)", drawn = diff - back(b) + back(a)
            var front = order[key]
            if front == nil || (front == a && diff > 2 && drawn > 2) || (front == b && diff < -2 && drawn < -2) {
                let ta = A.s.hop.standing ? A.s.hop.dep : A.s.hop.arr, tb = B.s.hop.standing ? B.s.hop.dep : B.s.hop.arr
                front = abs(diff) > 0.5 ? (diff > 0 ? b : a) : ta != tb ? (ta < tb ? a : b) : min(a, b)
                order[key] = front
            }
            let raw = front == b ? diff : -diff, f = front == b ? b : a, r = front == b ? a : b
            pairs.append(Pair(rear: r, front: f, raw: raw, need: need))
            let gap = raw + back(r) - back(f) - need
            if gap < room[r]?.0 ?? .infinity { room[r] = (gap, held[f]?.speed ?? 0) }
        }
        for (key, here) in cells {
            for dx in -1...1 { for dy in -1...1 {
                guard let there = cells[Cell(x: key.x + dx, y: key.y + dy)] else { continue }
                for a in here { for b in there where b > a {
                    let A = items[a], B = items[b]
                    let need = (A.len + B.len) / 2 + Self.roomM, most = need + Self.lookM + back(A.v.id) + back(B.v.id)
                    let dot = A.dir.x * B.dir.x + A.dir.y * B.dir.y
                    if dot > 0, let at = throughStop(A, B), abs(at.0 - at.1) < most {
                        record(A, B, at.1 - at.0, need)
                    } else if dot >= Self.sameWay {
                        let x = (B.c.longitude - A.c.longitude) * kx, y = (B.c.latitude - A.c.latitude) * ky, along = x * A.dir.x + y * A.dir.y
                        if abs(-x * A.dir.y + y * A.dir.x) <= Self.laneM, abs(along) <= most { record(A, B, along, need) }
                    }
                } }
            } }
        }
        return (pairs, room)
    }

    /// Where two vehicles that pass the same stop are, measured from it (m, along each one's way).
    private func throughStop(_ A: Item, _ B: Item) -> (Double, Double)? {
        func same(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool { a.latitude == b.latitude && a.longitude == b.longitude }
        func along(_ P: Item, _ stop: CLLocationCoordinate2D) -> Double? {
            let h = P.s.hop
            if h.standing { return same(h.from, stop) ? -P.inset : nil }
            if same(h.to, stop) { return -(1 - P.s.f) * VehicleMotion.wayLenM(h, paths: bodies.paths) - P.inset }
            return same(h.from, stop) ? P.s.f * VehicleMotion.wayLenM(h, paths: bodies.paths) - P.inset : nil
        }
        for stop in [A.s.hop.to, B.s.hop.to, A.s.hop.from, B.s.hop.from] {
            if let a = along(A, stop), let b = along(B, stop) { return (a, b) }
        }
        return nil
    }
}

/// How the vehicles look at a zoom (src/app/live-vehicles.ts).
nonisolated enum VehicleLook {
    static let minZoom = 14.0
    /// How strongly they are drawn while the map is zoomed out past `minZoom`, 0…1.
    static func strength(_ zoom: Double) -> Double { min(1, max(0, (zoom - (minZoom - 0.25)) * 4)) }
    /// From here on they are drawn true to size; before, as a badge.
    static let bodyZoom = 15.0
    /// From here on they say where they go.
    static let signZoom = 17.0
    /// Faded when the live data has not come for `dimAfter` seconds, gone after `dropAfter`.
    static let dimAfter = 45.0, dropAfter = 120.0

    /// The size of a dot before `bodyZoom`, of its full one.
    static func dotScale(_ zoom: Double) -> Double { min(1, max(0.6, 1 - 0.3 * (bodyZoom - zoom))) }

    /// Points across: true to size, but never too thin to see.
    static func width(_ make: VehicleMake, zoom: Double, pointsPerMetre: Double) -> Double {
        max(make.width * pointsPerMetre, 5 + min(max((zoom - bodyZoom) * 1.5, 0), 3))
    }

    /// Whether they are drawn again `since` seconds after the last time: when the fastest moves less than a point, a few
    /// times a second are enough.
    static func due(since: Double, pointsPerSecond: Double, tilted: Bool, free: Bool) -> Bool {
        let p = tilted ? pointsPerSecond * 2 : pointsPerSecond
        return free || since >= (p <= 4 ? 0.25 : p <= 20 && !tilted ? 0.05 : 0) - 0.004
    }

    /// `f` ≤ 1 darkens, above 1 lightens.
    static func shade(_ hex: UInt32, _ f: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((hex >> shift) & 255)
            return UInt32(min(255, max(0, (f <= 1 ? x * f : x + (255 - x) * (f - 1)).rounded()))) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}
