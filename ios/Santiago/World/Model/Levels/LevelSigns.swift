import CoreLocation
import Foundation
import simd

/// What there is to read on a level: its platforms' numbers, its shops and its ways out, as the station's model has them.
nonisolated struct LevelSign: Sendable, Equatable {
    typealias XY = SIMD2<Double>
    enum Kind: Sendable { case platform, shop, exit, toilets, lockers, info, meeting, tickets }
    var floor: Int, kind: Kind, text: String
    var place: CLLocationCoordinate2D

    static func == (a: Self, b: Self) -> Bool { a.floor == b.floor && a.kind == b.kind && a.text == b.text && a.place.latitude == b.place.latitude && a.place.longitude == b.place.longitude }

    /// - Parameter floor: which of the levels one can look at a level of the model belongs to; nil: none
    static func all(_ m: Station3D.Model, _ s: Station3D.Solid, floor: (Double) -> Int?) -> [LevelSign] {
        var out: [LevelSign] = []
        func add(_ level: Double, _ kind: Kind, _ text: String, _ p: XY) { if let f = floor(level) { out.append(LevelSign(floor: f, kind: kind, text: text, place: m.toCoordinate(p))) } }
        for p in m.stops where p.mode == "train" && !p.ref.isEmpty { add(p.level, .platform, p.ref, p.xy) }
        // (a shop that stands empty has no name one looks for)
        for r in s.rooms where !r.name.isEmpty && r.name.lowercased() != "vacant" && r.ring.count > 2 { add(r.level, .shop, r.name, r.ring.reduce(.zero, +) / Double(r.ring.count)) }
        for e in m.entrances where !e.name.isEmpty { add(e.level, .exit, e.name, e.xy) }
        for p in m.pois {
            let kind: Kind? = switch p.kind { case "toilets": .toilets; case "lockers": .lockers; case "info": .info; case "meeting-point": .meeting; case "tickets": .tickets; default: nil }
            if let kind { add(p.level, kind, p.name, p.xy) }
        }
        return out
    }
}

/// What a level is called in a list: by its platforms, which is what one looks for; else as the station calls it.
nonisolated enum LevelWords {
    /// "3–18", "1–13, 49–50": numbers far apart are two groups.
    static func range(_ refs: some Sequence<String>) -> String {
        let n = Set(refs.compactMap { Int($0.prefix { $0.isNumber }) }).sorted()
        guard var from = n.first else { return "" }
        var to = from, out: [String] = []
        func close() { out.append(from == to ? "\(from)" : "\(from)–\(to)") }
        for k in n.dropFirst() { if k - to > 9 { close(); from = k }; to = k }
        close()
        return out.joined(separator: ", ")
    }
    /// The numbers of the platforms trains stop at.
    static func platforms(_ level: Double, _ m: Station3D.Model) -> Set<String> { Set(m.stops.filter { $0.mode == "train" && $0.level == level && !$0.ref.isEmpty }.map(\.ref)) }

    static func name(_ l: Station3D.Level, _ m: Station3D.Model) -> String {
        let p = platforms(l.id, m)
        if p.count == 1, let one = p.first { return String(localized: "Platform \(one)") }
        if !p.isEmpty { return String(localized: "Platforms \(range(p))") }
        return l.name.isEmpty ? String(localized: "Level \(StationLabels.signed(l.id))") : StationRouter.placeName(l.name)
    }
}
