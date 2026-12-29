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
        !StationPlan.isWalk(s.kind) && levels.changes(in: s)
    }
    /// The change of floor to announce: the step itself, or the next one.
    static func manoeuvre(_ route: StationRouter.Route, step: Int, in levels: [Station3D.Level]) -> Int? {
        guard route.steps.indices.contains(step) else { return nil }
        if !StationPlan.isWalk(route.steps[step].kind) { return step }
        return route.steps.indices.dropFirst(step + 1).first { changesFloor(route.steps[$0], in: levels) }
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
        var out: [StationLabel] = []
        let solid = plan.solid, used = Set((plan.route?.points ?? []).map { plan.levels.floor(of: $0.level) })
        func add(
            _ style: StationLabel.Style,
            _ text: String,
            _ p: XY,
            _ z: Double,
            _ priority: Int,
            up: Float = 2.4,
            near: Float? = nil,
            symbol: String? = nil
        ) {
            guard !text.isEmpty else { return }
            out.append(StationLabel(
                style: style,
                text: text,
                symbol: symbol,
                at: plan.scene(p, z, lift: up),
                priority: priority,
                z: z,
                near: near,
                room: plan.firstPerson ? plan.room(at: p, plan.level(ofHeight: z)) : nil
            ))
        }
        if !plan.firstPerson {
            for lv in plan.levels where plan.onLevel(lv.id) {
                guard let ring = plan.shownSlabs(at: lv.id).max(by: { $0.rings[0].count < $1.rings[0].count })?.rings[
                    0
                ],
                    let c = ring.min(by: { $0.x - $0.y < $1.x - $1.y }) else { continue }
                add(.level, "\(signed(lv.number))  \(StationRouter.placeName(lv.name))", c, lv.z, 60, up: 0.6)
            }
        }
        for l in solid.labels {
            let p = XY(l.x, l.y), lv = plan.level(ofHeight: l.z)
            guard plan.keeps(lv, p) else { continue }
            switch l.kind {
            case "platform": add(
                    .platform(chosen: l.text == platform),
                    l.text,
                    p,
                    l.z,
                    l.text == platform ? 95 : used.contains(lv) ? 70 : 45
                )
            case "place": add(.place, StationRouter.placeName(l.text), p, l.z, 55)
            case "entrance": add(.entrance, l.text, p, l.z, 50)
            case "sector": add(.sector, l.text, p, l.z, 25, near: 140)
            default: break
            }
        }
        for p in solid.pins where !p.name.isEmpty && plan.keeps(p.level, XY(p.x, p.y)) { add(
            .shop,
            p.name,
            XY(p.x, p.y),
            p.z,
            15,
            up: 2.9,
            near: 110
        ) }
        var named = Set<String>()
        for sh in solid.shell
            where sh.kind == "building" && !sh.name.isEmpty && plan.isAround(sh.ring) && named.insert(sh.name)
            .inserted
        {
            add(.landmark, sh.name, sh.ring.reduce(.zero, +) / Double(sh.ring.count), sh.base, 20, up: 1.5, near: 220)
        }
        if let route = plan.route, let a = route.points.first, let b = route.points.last {
            add(.start, String(localized: "Starting point"), a.xy, plan.z(a.level), 100, up: 3.2)
            add(.end, endName(route.toStop), b.xy, plan.z(b.level), 100, up: 3.2)
            for q in plan.model.pois
                where used.contains(plan.levels.floor(of: q.level)) && plan.distanceToWay(q.xy) <= 35
            {
                let (name, symbol) = facility(q.kind)
                add(.facility, name, q.xy, plan.z(q.level), 40, up: 2.2, near: 160, symbol: symbol)
            }
        }
        return out
    }

    /// The changes of floor on the way, the next one with how far it is.
    static func steps(_ plan: StationPlan, step: Int?, along: Double?) -> [StationLabel] {
        guard let route = plan.route, !route.same else { return [] }
        let next = step.flatMap { manoeuvre(route, step: $0, in: plan.levels) }
        return route.steps.enumerated().compactMap { i, s in
            guard i == next || changesFloor(s, in: plan.levels) else { return nil }
            let p = route.points[s.from], z = plan.z(p.level), room = plan.firstPerson ? plan.room(
                at: p.xy,
                plan.level(ofHeight: z)
            ) : nil
            func label(_ style: StationLabel.Style, _ text: String, _ up: Float, _ priority: Int) -> StationLabel {
                StationLabel(
                    style: style,
                    text: text,
                    symbol: StationGlyph.symbol(s.kind, down: s.dir == "down"),
                    at: plan.scene(p.xy, z, lift: up),
                    priority: priority,
                    z: z,
                    room: room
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
            if ahead >
                4
            {
                l
                    .before =
                    String(
                        localized: "In \(ahead < 100 ? max(5, Int((ahead / 5).rounded()) * 5) : Int((ahead / 10).rounded()) * 10) m"
                    )
            }
            if plan.levels.changes(in: s) { l.after = levelName(s.toLevel, plan.levels) }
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
        var out: [Int: Seen] = [:], boxes: [SIMD4<Float>] = []
        for i in labels.indices.sorted(by: { (labels[$0].priority, $1) > (labels[$1].priority, $0) })
            where labels[i].priority >= least
        {
            let must = labels[i].priority >= 99
            if boxes.count >= most && !must { continue }
            guard var s = seen(i) else { continue }
            func box()
                -> SIMD4<Float>
            {
                SIMD4(s.x - s.width / 2 - 4, s.y - s.height - 3, s.x + s.width / 2 + 4, s.y + 3)
            }
            var b = box()
            func under() -> SIMD4<Float>? {
                boxes.first { b.x < $0.z && b.z > $0.x && b.y < $0.w && b.w > $0.y }
            }
            // (the name of your tram or train belongs beside its stop's, too)
            if must || labels[i]
                .style == .vehicle { for _ in 0 ..< 4 { if let o = under() { s.y = o.y - 3.5; b = box() } } }
            if !must && under() != nil { continue }
            boxes.append(b)
            out[i] = s
        }
        return out
    }
}
