import Foundation

/// Find your way: where in a station you can start, and where you can go (station-view.ts `wayPicker`). What is closed on the
/// day is left out.
nonisolated struct StationChoices: Sendable {
    typealias Endpoint = StationRouter.Endpoint
    typealias XY = Station3D.XY

    struct Start: Identifiable, Hashable, Sendable {
        /// "you", "e:<name>", "p:<uic>:<ref>".
        var id: String
        var name: String
        var endpoint: Endpoint
        var at: XY
        /// As it is said within a sentence: "platform 7".
        var said: String
    }
    struct Goal: Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        var said: String
        var spoken: String
        /// Its places; the way goes to the nearest one.
        var places: [Place]
        func endpoint(from p: XY) -> Endpoint {
            places.min { hypot($0.at.x - p.x, $0.at.y - p.y) < hypot(
                $1.at.x - p.x,
                $1.at.y - p.y
            ) }!.endpoint
        }
    }
    struct Place: Hashable, Sendable { var at: XY; var endpoint: Endpoint }
    struct Group: Identifiable, Hashable, Sendable {
        enum Kind: String, Sendable { case platforms, stops, facilities, exits }
        var kind: Kind
        var goals: [Goal]
        var id: String { kind.rawValue }
        var title: String {
            switch kind {
            case .platforms: String(localized: "Platforms")
            case .stops: String(localized: "Trams and buses")
            case .facilities: String(localized: "In the station")
            case .exits: String(localized: "Ways out")
            }
        }
    }

    var starts: [Start] = []
    private var groups: [Group] = []

    init(_ m: Station3D.Model, day: String?) {
        let closed = m.opened?.closures(on: day) ?? .init()
        func open<T>(_ all: [T], but closed: Set<Int>) -> [T] {
            all.indices.filter { !closed.contains($0) }.map { all[$0] }
        }
        let stops = open(m.stops, but: closed.stops)
        func byText(_ a: String, _ b: String) -> Bool {
            a.localizedStandardCompare(b) == .orderedAscending
        }
        func unique<T>(_ items: [T], _ key: (T) -> String) -> [T] {
            // (the last of a name counts, where the first one stood)
            var at: [String: Int] = [:], out: [T] = []
            for x in items { if let i = at[key(x)] { out[i] = x } else { at[key(x)] = out.count; out.append(x) } }
            return out
        }
        let exits = unique(open(m.entrances, but: closed.entrances).filter { !$0.name.isEmpty }) { $0.name }
        let platforms = unique(stops.filter { $0.mode == "train" && !$0.ref.isEmpty }) { $0.ref }
            .sorted { byText(
                $0.ref,
                $1.ref
            ) }
        starts = exits.map { Start(
            id: "e:\($0.name)",
            name: $0.name,
            endpoint: .entrance($0.name),
            at: $0.xy,
            said: $0.name
        ) }
            + platforms.map { s in
                Start(
                    id: Self.id(s),
                    name: String(localized: "Platform \(s.ref)"),
                    endpoint: .stop(.init(uic: s.uic, ref: s.ref)),
                    at: s.xy,
                    said: String(localized: "platform \(s.ref)")
                )
            }
        groups.append(Group(kind: .platforms, goals: platforms.map { s in
            Goal(
                id: Self.id(s),
                title: s.ref,
                said: String(localized: "platform \(s.ref)"),
                spoken: String(localized: "Platform \(s.ref)"),
                places: [Place(at: s.xy, endpoint: .stop(.init(uic: s.uic, ref: s.ref)))]
            )
        }))

        var poles: [String: [Station3D.Stop]] = [:], order: [String] = []
        for s in stops where s.mode != "train" {
            let k = "\(s.mode)|\(s.ref)|\(s.name)"
            if poles[k] == nil { order.append(k) }
            poles[k, default: []].append(s)
        }
        let words = order.map { (key: $0, stop: poles[$0]![0], word: Self.word(poles[$0]![0])) }.sorted { byText(
            $0.word,
            $1.word
        ) || (!byText($1.word, $0.word) && byText($0.stop.name, $1.stop.name)) }
        groups.append(Group(kind: .stops, goals: words.map { w in
            let short = w.stop.name.replacingOccurrences(of: #"^[^,]+,\s*"#, with: "", options: .regularExpression),
                alone = words.filter { $0.word == w.word }.count == 1 && !w.stop.ref.isEmpty
            return Goal(
                id: "s:\(w.key)",
                title: alone || short.isEmpty ? w.word : "\(w.word) · \(short)",
                said: Self.stopNoun(w.stop.mode),
                spoken: "\(w.word), \(w.stop.name)",
                places: poles[w.key]!.map { s in Place(
                    at: s.at ?? s.xy,
                    endpoint: s.at.map { .position($0, level: s.level) } ?? .stop(.init(uic: s.uic, ref: s.ref))
                ) }
            )
        }))

        var kinds: [String] = []
        for p in m.pois where !kinds.contains(p.kind) { kinds.append(p.kind) }
        groups.append(Group(kind: .facilities, goals: kinds.compactMap { k in
            guard let (name, said) = Self.facility(k) else { return nil }
            return Goal(id: "i:\(k)", title: name, said: said, spoken: String(localized: "The nearest: \(name)"),
                        places: m.pois.filter { $0.kind == k }.map { Place(
                            at: $0.xy,
                            endpoint: .position($0.xy, level: $0.level)
                        ) })
        }))
        groups.append(Group(kind: .exits, goals: exits.map { e in
            Goal(
                id: "e:\(e.name)",
                title: e.name,
                said: e.name,
                spoken: String(localized: "Way out: \(e.name)"),
                places: [Place(at: e.xy, endpoint: .entrance(e.name))]
            )
        }))
    }

    /// Where you can go from a start.
    func goals(from start: String?) -> [Group] {
        groups.map { g in Group(kind: g.kind, goals: g.goals.filter { $0.id != start }) }.filter { !$0.goals.isEmpty }
    }

    /// Where you are as a start, once your position is known.
    static func you(_ u: StationFollower.State) -> Start? {
        guard u.visible, u.away == nil, let xy = u.xy else { return nil }
        let level = u.level ?? u.levelProbs.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        return Start(
            id: "you",
            name: String(localized: "Where you are"),
            endpoint: .position(xy, level: level),
            at: xy,
            said: String(localized: "where you are")
        )
    }

    private static func id(_ s: Station3D.Stop) -> String {
        "p:\(s.uic):\(s.ref)"
    }
    /// "Tram A".
    private static func word(_ s: Station3D.Stop) -> String {
        let w = switch s.mode {
        case "tram": String(localized: "Tram")
        case "bus": String(localized: "Bus")
        case "metro": String(localized: "Metro")
        case "funicular": String(localized: "Funicular")
        case "ship": String(localized: "Boat")
        case "cablecar": String(localized: "Cable car")
        default: String(localized: "Stop")
        }
        return s.ref.isEmpty ? w : "\(w) \(s.ref)"
    }
    private static func stopNoun(_ mode: String) -> String {
        switch mode {
        case "tram": String(localized: "the tram stop")
        case "bus": String(localized: "the bus stop")
        case "metro": String(localized: "the metro stop")
        case "funicular": String(localized: "the funicular stop")
        case "ship": String(localized: "the boat stop")
        case "cablecar": String(localized: "the cable car stop")
        default: String(localized: "the stop")
        }
    }
    private static func facility(_ kind: String) -> (String, String)? {
        switch kind {
        case "tickets": (String(localized: "Tickets"), String(localized: "the ticket machines"))
        case "toilets": (String(localized: "Toilets"), String(localized: "the toilets"))
        case "info": (String(localized: "Information"), String(localized: "the information desk"))
        case "meeting-point": (String(localized: "Meeting point"), String(localized: "the meeting point"))
        case "lockers": (String(localized: "Lockers"), String(localized: "the lockers"))
        default: nil
        }
    }
}
