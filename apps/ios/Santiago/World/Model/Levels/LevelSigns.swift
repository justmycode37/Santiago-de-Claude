import CoreLocation
import Foundation
import simd

/// What there is to read on a level: its platforms' numbers and sectors, what its passages are called, its shops and its ways out, as the station's model has them.
nonisolated struct LevelSign: Sendable, Equatable {
    typealias XY = SIMD2<Double>
    /// `island`: two platforms with one floor between their tracks, as they are written on site ("41/42"). `up`: a flight from under the street that comes out there.
    enum Kind: Sendable { case platform, island, sector, passage, shop, exit, up, toilets, lockers, info, meeting,
                               tickets
    }
    var floor: Int, kind: Kind, text: String
    var place: CLLocationCoordinate2D
    /// Of a platform: the number of its stop (UIC).
    var stop: String?

    static func == (a: Self,
                    b: Self) -> Bool
    {
        a.floor == b.floor && a.kind == b.kind && a.text == b.text && a.place.latitude == b.place
            .latitude && a.place.longitude == b.place.longitude
    }

    /// Metres from the top of a flight to the place or the way out it is called after, and between two signs with the same words.
    private static let beside = 45.0, apart = 90.0

    /// - Parameter floor: which of the levels one can look at a level of the model belongs to; nil: none
    static func all(_ m: Station3D.Model, _ s: Station3D.Solid, floor: (Double) -> Int?) -> [LevelSign] {
        var out: [LevelSign] = [], said: [String: [XY]] = [:]
        func add(_ level: Double, _ kind: Kind, _ text: String, _ p: XY, stop: String? = nil) {
            guard let f = floor(level) else { return }
            // (a passage of three pieces has its name three times: once is enough)
            // (and a sector is the same on both sides of an island)
            if [.passage, .up, .exit, .sector].contains(kind) {
                let id = "\(f) \(kind == .sector) \(text)"
                if said[id]?
                    .contains(where: { simd_distance($0, p) < (kind == .sector ? 15 : apart) }) == true { return }
                said[id, default: []].append(p)
            }
            out.append(LevelSign(floor: f, kind: kind, text: text, place: m.toCoordinate(p), stop: stop))
        }
        func level(at z: Double) -> Station3D
            .Level?
        {
            s.levels.min { abs($0.z - z) < abs($1.z - z) }.flatMap { abs($0.z - z) < 1 ? $0 : nil }
        }
        func words(_ name: String) -> String {
            StationRouter
                .placeName(String(name.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces))
        }

        let trains = m.stops.filter { $0.mode == "train" && !$0.ref.isEmpty },
            exits = m.entrances.filter { !$0.name.isEmpty }.map { (
                level: $0.level,
                name: words($0.name),
                at: $0.xy
            ) }
        let islands = islands(trains, s.slabs), stands = LevelSignPlaces(
            trains.indices.map { n in (
                trains[n].level,
                trains[n].xy,
                islands.first { $0.0 == n || $0.1 == n }.map { $0.0 == n ? $0.1 : $0.0 }
            ) },
            s
        )
        for (n, p) in trains.enumerated() { add(p.level, .platform, p.ref, stands.edges[n], stop: p.uic) }
        for i in islands { add(
            trains[i.0].level,
            .island,
            "\(trains[i.0].ref)/\(trains[i.1].ref)",
            stands.middles[i.0],
            stop: trains[i.0].uic
        ) }
        for c in m.sectors
            where !c.name.isEmpty
        { if let p = c.xy, let t = trains.first(where: { $0.ref == c.ref }) { add(
            t.level,
            .sector,
            c.name,
            p
        ) } }
        for e in exits { add(e.level, .exit, e.name, e.at) }
        let places = s.labels.filter { $0.kind == "place" && !$0.text.isEmpty }.compactMap { l in level(at: l.z).map { (
            level: $0.id,
            name: words(l.text),
            at: XY(l.x, l.y)
        ) } }
        for l in places where !exits.contains(where: { $0.level == l.level && $0.name == l.name }) { add(
            l.level,
            .passage,
            l.name,
            l.at
        ) }
        // (where one comes out: the nearest way out or square at the top of the flight, the best flight for each)
        var ups: [String: (away: Double, level: Double, name: String, at: XY)] = [:]
        for c in s.connectors where c.kind != "elevator" {
            guard let lo = c.pts.min(by: { $0.z < $1.z }), let hi = c.pts.max(by: { $0.z < $1.z }),
                  let from = level(at: lo.z), from.id < 0, level(at: hi.z)?.id == 0 else { continue }
            let top = XY(hi.x, hi.y)
            for e in exits + places where e.level == 0 {
                let away = simd_distance(e.at, top)
                if away < beside,
                   away < ups["\(from.id) \(e.name)"]?.away ?? .infinity
                { ups["\(from.id) \(e.name)"] = (
                    away,
                    from.id,
                    e.name,
                    XY(lo.x, lo.y)
                ) }
            }
        }
        for u in ups.sorted(by: { $0.key < $1.key }).map(\.value) { add(u.level, .up, u.name, u.at) }
        // (a shop that stands empty has no name one looks for)
        for r in s.rooms
            where !r.name.isEmpty && !["vacant", "toilets", "bahnhof"].contains(r.name.lowercased()) && r.ring
            .count > 2
        { add(
            r.level,
            .shop,
            r.name,
            r.ring.reduce(.zero, +) / Double(r.ring.count)
        ) }
        for p in m.pois {
            let kind: Kind? = switch p
                .kind
            {
            case "toilets": .toilets; case "lockers": .lockers; case "info": .info; case "meeting-point": .meeting; case "tickets": .tickets; default: nil
            }
            if let kind { add(p.level, kind, p.name, p.xy) }
        }
        return out
    }

    /// Platforms one after the other whose people stand on the same floor: by the ways to them, in a plan (it has none) by the floor itself.
    /// - Returns: the two of each, by their places in `trains`
    private static func islands(_ trains: [Station3D.Stop], _ slabs: [Station3D.Solid.Slab]) -> [(Int, Int)] {
        trains.indices.compactMap { i in
            let a = trains[i]
            guard let n = Int(a.ref) else { return nil }
            let next = String(n + 1)
            guard let k = trains.firstIndex(where: { $0.ref == next && $0.level == a.level && $0.uic == a.uic })
            else { return nil }
            let b = trains[k]
            if a.nodes.isEmpty, b.nodes.isEmpty { return slabs.contains { $0.level == a.level && isOn($0, a.xy) && isOn(
                $0,
                b.xy
            ) } ? (i, k) : nil }
            let own = Set(a.nodes), others = Set(b.nodes), both = own.intersection(others).count
            return both > 0 && both * 2 >= min(own.count, others.count) ? (i, k) : nil
        }
    }
    /// On it, or at its edge, where a platform's own place is.
    static func isOn(_ s: Station3D.Solid.Slab, _ p: XY) -> Bool {
        guard let r = s.rings.first, r.count > 2 else { return false }
        var isIn = false
        for i in r.indices {
            let a = r[i], b = r[(i + 1) % r.count], d = b - a, t = simd_length_squared(d) > 0 ? min(
                1,
                max(0, simd_dot(p - a, d) / simd_length_squared(d))
            ) : 0
            if simd_distance(a + d * t, p) < 2 { return true }
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x) { isIn.toggle() }
        }
        return isIn
    }
}

/// What a level is called in a list: by its platforms, which is what one looks for; else as the station calls it.
nonisolated enum LevelWords {
    /// "3–18", "1–13, 49–50": numbers far apart are two groups.
    static func range(_ refs: some Sequence<String>) -> String {
        let n = Set(refs.compactMap { Int($0.prefix { $0.isNumber }) }).sorted()
        guard var from = n.first else { return "" }
        var to = from, out: [String] = []
        func close() {
            out.append(from == to ? "\(from)" : "\(from)–\(to)")
        }
        for k in n.dropFirst() { if k - to > 9 { close(); from = k }; to = k }
        close()
        return out.joined(separator: ", ")
    }
    /// The numbers of the platforms trains stop at.
    static func platforms(_ level: Double,
                          _ m: Station3D
                              .Model)
        -> Set<String>
    {
        Set(m.stops.filter { $0.mode == "train" && $0.level == level && !$0.ref.isEmpty }.map(\.ref))
    }

    static func name(_ l: Station3D.Level, _ m: Station3D.Model) -> String {
        let p = platforms(l.id, m)
        if p.count == 1, let one = p.first { return String(localized: "Platform \(one)") }
        if !p.isEmpty { return String(localized: "Platforms \(range(p))") }
        return l.name.isEmpty ? String(localized: "Level \(StationLabels.signed(l.number))") : StationRouter
            .placeName(l.name)
    }
}
