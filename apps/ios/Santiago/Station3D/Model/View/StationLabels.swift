import Foundation
import simd

/// A name or sign in the station view: what it says, where it stands and how much it matters.
nonisolated struct StationLabel: Hashable, Sendable {
    enum Style: Hashable, Sendable {
        case level, platform(chosen: Bool), sector, place, entrance, shop, landmark, start, end, facility
        /// A change of floor further on, and the next one.
        case step, next
        case coach(yours: Bool, closed: Bool), vehicle, board
    }
    var style: Style
    var text: String
    /// Said more quietly before and after it: "In 25 m", "closed".
    var before = ""
    var after = ""
    var symbol: String?
    /// Where its foot is, in the scene.
    var at: SIMD3<Float>
    var priority: Int
    /// The height of its floor, in metres.
    var z: Double
    /// Only from this near (metres).
    var near: Float?
    /// The closed room it is in, at eye height.
    var room: Int?
}

/// What the labels of the view are, and which of them there is room for (station3d-solid.ts `makeLabels`, `placeLabels`).
nonisolated enum StationLabels {
    typealias XY = Station3D.XY
    typealias Step = StationRouter.Step

    static func name(_ k: StationRouter.StepKind) -> String {
        switch k {
        case .escalator: String(localized: "Escalator")
        case .stairs: String(localized: "Stairs")
        case .elevator: String(localized: "Lift")
        case .ramp: String(localized: "Ramp")
        case .walk: String(localized: "Walk")
        case .arrive: String(localized: "Arrive")
        }
    }
    /// "1", "−1", "0.5": as the journey's steps write it (`QuayText.level`), so without a plus.
    static func signed(_ l: Double, isRightToLeft: Bool = AppText.language.isRightToLeft) -> String {
        let r = (l * 10).rounded() / 10
        return SignedNumber.kept(
            (r < 0 ? "−" : "") + (abs(r) == abs(r).rounded() ? String(Int(abs(r))) : String(abs(r))),
            isRightToLeft: isRightToLeft
        )
    }
    static func levelName(_ l: Double, _ levels: [Station3D.Level]) -> String {
        guard let lv = levels.first(where: { $0.id == l }) ?? levels
            .first(where: { $0.id == l.rounded(.toNearestOrAwayFromZero) }) else { return signed(l) }
        return signed(lv.number) + (lv.name.isEmpty ? "" : " " + StationRouter.placeName(lv.name))
    }
    static func arrow(_ s: Step, in levels: [Station3D.Level]) -> String {
        s.dir == "up" ? "↑" : s.dir == "down" ? "↓" : !levels.changes(in: s) ? "" : s.toLevel > s.level ? "↑" : "↓"
    }
    static func changesFloor(_ s: Step,
                             in levels: [Station3D.Level]) -> Bool
    {
        StationRouter.markers([s], in: levels)?[0].changes ?? false
    }
    /// The change of floor to announce: the step itself, or the next one.
    static func manoeuvre(_ route: StationRouter.Route, step: Int, in levels: [Station3D.Level]) -> Int? {
        guard route.steps.indices.contains(step) else { return nil }
        return StationRouter.markers(route.steps, in: levels)?[step].next
    }
    static func facility(_ kind: String) -> (String, String) {
        switch kind {
        case "tickets": (String(localized: "Tickets"), "ticket")
        case "toilets": (String(localized: "Toilets"), "toilet")
        case "info": (String(localized: "Information"), "info.circle")
        case "meeting-point": (String(localized: "Meeting point"), "person.2")
        case "lockers": (String(localized: "Lockers"), "lock")
        default: (kind.prefix(1).uppercased() + kind.dropFirst().replacingOccurrences(of: "-", with: " "), "mappin")
        }
    }
    /// "Platform 7", "Tram Bahnhof 3".
    static func endName(_ s: Station3D.Stop?) -> String {
        guard let s else { return String(localized: "Destination") }
        if s.mode == "train", !s.ref.isEmpty { return String(localized: "Platform \(s.ref)") }
        let name = s.name.replacingOccurrences(of: #"^[^,]*,\s*"#, with: "", options: .regularExpression),
            ref = s.ref.isEmpty ? "" : " " + s.ref
        return (s.mode == "tram" ? String(localized: "Tram \(name)") : String(localized: "Bus \(name)")) + ref
    }

    /// What stands in the station whatever step is shown.
    static func fixed(_ plan: StationPlan, platform: String?) -> [StationLabel] {
        var out: [StationLabel] = plan.world.labels.map { l in
            var text = l.text, priority = l.priority, symbol: String?
            let style: StationLabel.Style
            switch l.kind {
            case "level":
                style = .level
                text = "\(signed(plan.level(l.level)?.number ?? l.level))  \(StationRouter.placeName(text))"
            case "platform":
                style = .platform(chosen: text == platform)
                if text == platform { priority = 95 }
            case "place":
                style = .place
                text = StationRouter.placeName(text)
            case "entrance": style = .entrance
            case "sector": style = .sector
            case "landmark": style = .landmark
            case "facility":
                style = .facility
                let (name, sign) = facility(text)
                (text, symbol) = (name, sign)
            default: style = .shop
            }
            return StationLabel(style: style, text: text, symbol: symbol,
                                at: plan.scene(XY(l.x, l.y), l.z, lift: l.up), priority: priority, z: l.z,
                                near: l.near > 0 ? l.near : nil, room: l.room)
        }
        if let route = plan.route, let a = route.points.first, let b = route.points.last {
            let ends = [(StationLabel.Style.start, String(localized: "Starting point"), a),
                        (.end, endName(route.toStop), b)]
            for (style, text, p) in ends {
                out.append(StationLabel(style: style, text: text, at: plan.scene(p, lift: 3.2), priority: 100,
                                        z: plan.z(p.level)))
            }
        }
        return out
    }

    /// The changes of floor on the way, the next one with how far it is.
    static func steps(_ plan: StationPlan, step: Int?, along: Double?) -> [StationLabel] {
        guard let route = plan.route, !route.same else { return [] }
        guard let markers = StationRouter.markers(route.steps, in: plan.levels) else { return [] }
        let next = step.flatMap { markers[$0].next }
        return route.steps.enumerated().compactMap { i, s in
            guard i == next || markers[i].changes else { return nil }
            let p = route.points[s.from], z = plan.z(p.level)
            func label(_ style: StationLabel.Style, _ text: String, _ up: Float, _ priority: Int) -> StationLabel {
                StationLabel(
                    style: style,
                    text: text,
                    symbol: StationGlyph.symbol(s.kind, down: s.dir == "down"),
                    at: plan.scene(p.xy, z, lift: up),
                    priority: priority,
                    z: z
                )
            }
            guard i == next, let step else { return label(
                .step,
                "\(name(s.kind)) \(arrow(s, in: plan.levels)) \(plan.levels.tag(s.toLevel))",
                3,
                80
            ) }
            var l = label(
                .next,
                "\(name(s.kind)) \(arrow(s, in: plan.levels))".trimmingCharacters(in: .whitespaces),
                3.4,
                99
            )
            let ahead = i > step ? max(0, route.dists[s.from] - (along ?? route.dists[route.steps[step].from])) : 0
            if let metres = StationRouter.beacon(ahead) {
                l.before = String(localized: "In \(metres) m")
            }
            if markers[i].changes { l.after = levelName(s.toLevel, plan.levels) }
            return l
        }
    }

    // MARK: - Room for them

    struct Seen: Sendable { var x: Float, y: Float, width: Float, height: Float }
    /// How many labels, and how important they must be, for what is shown.
    static func limits(hasRoute: Bool, focused: Bool, stepping: Bool) -> (most: Int, least: Int) {
        !hasRoute ? (12, 0) : focused ? (4, 80) : stepping ? (6, 56) : (8, 41)
    }
    /// Which labels are shown, the most important first: none over another. What is said now stays in any
    /// case, and moves up over what is there already; so does a vehicle's name.
    /// `seen`: where a label's foot is in the view, nil when it is out of it or hidden.
    static func place(_ labels: [StationLabel], most: Int, least: Int, _ seen: (Int) -> Seen?) -> [Int: Seen] {
        struct Request: Encodable { let most: Int, least: Int, items: [[Float]] }
        var items: [[Float]] = [], measured: [Int: Seen] = [:]
        for (i, label) in labels.enumerated() where label.priority >= least {
            guard let s = seen(i) else { continue }
            measured[i] = s
            items.append([
                Float(i),
                Float(label.priority),
                s.x,
                s.y,
                s.width,
                s.height,
                label.style == .vehicle ? 1 : 0
            ])
        }
        let placed: [[Float]] = StationViewer.ask("labels", Request(most: most, least: least, items: items)) ?? []
        var out: [Int: Seen] = [:]
        for row in placed {
            let i = Int(row[0])
            if var item = measured[i] { item.x = row[1]; item.y = row[2]; out[i] = item }
        }
        return out
    }
}
