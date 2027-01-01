import Foundation

/// What the station view says about the way and about where you are (station-view.ts `renderGuide`, `endName`, `renderYou`).
nonisolated enum StationSay {
    typealias Route = StationRouter.Route
    typealias Step = StationRouter.Step

    /// "Level −1, Underpass".
    static func level(_ id: Double, in levels: [Station3D.Level]) -> String {
        guard let name = levels.first(where: { $0.id == id })?.name,
              !name.isEmpty else { return String(localized: "Level \(levels.tag(id))") }
        return String(localized: "Level \(levels.tag(id)), \(StationRouter.placeName(name))")
    }

    static func changesOfFloor(_ r: Route, in levels: [Station3D.Level]) -> [Step] {
        guard let markers = StationRouter.markers(r.steps, in: levels) else { return [] }
        return r.steps.indices.compactMap { markers[$0].changes ? r.steps[$0] : nil }
    }
    /// "240 m · 4 min · 2 changes of floor".
    static func summary(_ r: Route, in levels: [Station3D.Level], layout: Bool) -> String {
        let n = changesOfFloor(r, in: levels).count, m = r.length, min = max(1, Int((Double(r.seconds) / 60).rounded()))
        if n == 1 { return String(localized: "\(m) m · \(min) min · 1 change of floor") }
        if n > 1 { return String(localized: "\(m) m · \(min) min · \(n) changes of floor") }
        return layout ? String(localized: "\(m) m · \(min) min · station walk") :
            String(localized: "\(m) m · \(min) min · all on one floor")
    }

    /// "Escalator up to 1".
    static func change(_ s: Step, in levels: [Station3D.Level]) -> String {
        let to = levels.tag(s.toLevel), up = s.dir != "down"
        switch s.kind {
        case .escalator: return up ? String(localized: "Escalator up to \(to)") :
            String(localized: "Escalator down to \(to)")
        case .stairs: return up ? String(localized: "Stairs up to \(to)") : String(localized: "Stairs down to \(to)")
        case .elevator: return up ? String(localized: "Lift up to \(to)") : String(localized: "Lift down to \(to)")
        default: return up ? String(localized: "Ramp up to \(to)") : String(localized: "Ramp down to \(to)")
        }
    }
    static func symbol(_ s: Step) -> String {
        switch s.kind {
        case .walk:
            switch s.turn {
            case .left: "arrow.turn.up.left"
            case .right: "arrow.turn.up.right"
            case .bearLeft: "arrow.up.left"
            case .bearRight: "arrow.up.right"
            case .around: "arrow.uturn.down"
            default: "figure.walk"
            }
        default: StationGlyph.symbol(s.kind, down: s.dir == "down")
        }
    }

    /// "Step 2 of 6 · level 0 → −1 · 25 m".
    static func step(_ i: Int, of r: Route, in levels: [Station3D.Level]) -> String {
        let s = r.steps[i], a = levels.tag(s.level), b = levels.tag(s.toLevel), changes = levels.changes(in: s),
            n = r.steps.count
        if s.len > 0 {
            return changes ? String(localized: "Step \(i + 1) of \(n) · level \(a) → \(b) · \(s.len) m") :
                String(localized: "Step \(i + 1) of \(n) · level \(a) · \(s.len) m")
        }
        return changes ? String(localized: "Step \(i + 1) of \(n) · level \(a) → \(b)") :
            String(localized: "Step \(i + 1) of \(n) · level \(a)")
    }

    /// What is wrong with the way, if anything.
    static func notice(_ r: Route) -> String? {
        if let n = r.notice, !n.isEmpty { return n }
        return r.incomplete ? String(localized: "The way there is closed: this route ends as near as it can get.") : nil
    }

    /// What the whole way is called. `picked`: the goal chosen under Find your way; `label`: the goal of the walk that was asked for.
    static func title(_ r: Route, station: String, layout: Bool, picked: String?, label: String?) -> String {
        if r.same { return String(localized: "You are already there.") }
        if layout { return String(localized: "Your walk through \(station)") }
        if let s = r.toStop, s.mode == "train", !s.ref.isEmpty {
            if let sectors = r.toSectors, !sectors.isEmpty {
                let range = sectors.count > 1 ? "\(sectors[0])–\(sectors[sectors.count - 1])" : sectors[0]
                return sectors.count > 1
                    ? String(localized: "The way to platform \(s.ref), sectors \(range)")
                    : String(localized: "The way to platform \(s.ref), sector \(range)")
            }
            return String(localized: "The way to platform \(s.ref)")
        }
        if let to = picked ?? label { return String(localized: "The way to \(to)") }
        switch r.toStop?.mode {
        case "tram": return String(localized: "The way to the tram stop")
        case "bus": return String(localized: "The way to the bus stop")
        case nil: return String(localized: "The way to the destination")
        default: return String(localized: "The way to the stop")
        }
    }

    // MARK: - You

    struct You: Hashable { var text: String; var sure: Bool }
    /// Where you are, and how sure that is; nil when it is not known.
    static func you(_ u: StationYou, in levels: [Station3D.Level]) -> You? {
        if let m = u.place.away {
            let far = m > 1500 ? "\((m / 100).rounded() / 10) km" : "\(Int((m / 50).rounded()) * 50) m"
            return You(text: String(localized: "You’re about \(far) from this station."), sure: false)
        }
        guard u.visible, let fix = u.fix else { return nil }
        let acc = Int(u.place.accuracy.rounded())
        guard let level = fix.level else {
            let top = (fix.levelProbs ?? [:]).sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(2)
                .filter { $0.value >= 0.05 }
            guard top.count > 1 else { return You(text: String(localized: "Floor unknown · ±\(acc) m"), sure: false) }
            return You(
                text: String(
                    localized: "Floor unsure: \(levels.tag(top[0].key)) \(percent(top[0].value)) or \(levels.tag(top[1].key)) \(percent(top[1].value)) · ±\(acc) m"
                ),
                sure: false
            )
        }
        if let p = fix.levelProb, p <= 0.6 { return You(
            text: String(localized: "Probably level \(levels.tag(level)) (\(percent(p))) · ±\(acc) m"),
            sure: false
        ) }
        return You(
            text: u.place.onWay ? String(localized: "You: level \(levels.tag(level)) · ±\(acc) m · on the way") :
                String(localized: "You: level \(levels.tag(level)) · ±\(acc) m"),
            sure: true
        )
    }
    private static func percent(_ p: Double) -> String {
        "\(Int((p * 100).rounded())) %"
    }
}
