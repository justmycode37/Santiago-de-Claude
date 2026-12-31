import Foundation
import simd

/// A name or sign in the station view: what it says, where it stands and how much it matters.
nonisolated struct StationLabel: Hashable, Sendable {
    enum Style: Hashable, Sendable {
        case level, platform(chosen: Bool), sector, place, entrance, shop, landmark, start, end, facility
        /// A change of floor further on, and the next one.
        case step, next
        case coach(yours: Bool, closed: Bool), vehicle, board
        /// Where a train stops whose coaches are not known.
        case stops
    }
    var style: Style
    var text: String
    /// Said more quietly before and after it: "In 25 m", "closed".
    var before = ""
    var after = ""
    var symbol: String?
    /// Where its foot is, in the scene.
    var at: SIMD3<Float>
    /// The height of its floor, in metres.
    var z: Double
    /// How much it matters and from how near, as the scene says of its own names.
    var priority = 0
    var near: Float = 0
    /// The closed room it is in, at eye height.
    var room: Int?
    /// The traveller's own: the vehicle to get on.
    var isYours = false

    /// What Rust calls it, and whether it is the traveller's own.
    var kind: (name: String, chosen: Bool) {
        switch style {
        case .level: ("level", false)
        case let .platform(chosen): ("platform", chosen)
        case .sector: ("sector", false)
        case .place: ("place", false)
        case .entrance: ("entrance", false)
        case .shop: ("shop", false)
        case .landmark: ("landmark", false)
        case .start: ("start", false)
        case .end: ("end", false)
        case .facility: ("facility", false)
        case .step: ("step", false)
        case .next: ("next", false)
        case let .coach(yours, _): ("coach", yours)
        case .vehicle: ("vehicle", isYours)
        case .stops: ("stops", false)
        case .board: ("board", false)
        }
    }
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
            var text = l.text, symbol: String?
            let style: StationLabel.Style
            switch l.kind {
            case "level":
                style = .level
                text = "\(signed(plan.level(l.level)?.number ?? l.level))  \(StationRouter.placeName(text))"
            case "platform":
                style = .platform(chosen: text == platform)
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
                                at: plan.scene(XY(l.x, l.y), l.z, lift: l.up), z: l.z, priority: l.priority,
                                near: l.near, room: l.room)
        }
        if let route = plan.route, let a = route.points.first, let b = route.points.last {
            let ends = [(StationLabel.Style.start, String(localized: "Starting point"), a),
                        (.end, endName(route.toStop), b)]
            for (style, text, p) in ends {
                out.append(StationLabel(style: style, text: text, at: plan.scene(p, lift: 3.2), z: plan.z(p.level)))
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
            func label(_ style: StationLabel.Style, _ text: String, _ up: Float) -> StationLabel {
                StationLabel(
                    style: style,
                    text: text,
                    symbol: StationGlyph.symbol(s.kind, down: s.dir == "down"),
                    at: plan.scene(p.xy, z, lift: up),
                    z: z
                )
            }
            guard i == next, let step else { return label(
                .step,
                "\(name(s.kind)) \(arrow(s, in: plan.levels)) \(signed(markers[i].toNumber))",
                3
            ) }
            var l = label(
                .next,
                "\(name(s.kind)) \(arrow(s, in: plan.levels))".trimmingCharacters(in: .whitespaces),
                3.4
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

    /// A label as Rust weighs it (viewer/labels.rs), which knows how many there are of which, what hides them and where
    /// there is room. In the scene's own coordinates.
    struct Item: Encodable, Sendable {
        let kind: String, chosen: Bool, at: SIMD3<Float>, floor: Float, priority: Int, near: Float, room: Int?
        var size: SIMD2<Float>?

        init(_ l: StationLabel, stretch: Float, size: SIMD2<Float>?) {
            (kind, chosen) = l.kind
            (at, floor, priority, near, room) = (l.at, Float(l.z) * stretch, l.priority, l.near, l.room)
            self.size = size
        }
    }
    /// What is shown now.
    struct View: Encodable {
        /// Somebody at eye height.
        struct Eye: Encodable {
            let at: SIMD3<Float>, floor: Float, station: UInt64?, route: StationViewer.Route, centre: Station3D.XY
        }
        /// From the scene to the clip space, by columns, and the size of the view.
        var matrix: [Float], size: SIMD2<Float>
        /// What is covered at the top and at the bottom; a label keeps so far from the sides.
        var inset = SIMD2<Float>.zero, margin: Float = 8
        var distance: Float = 0
        var eye: Eye?
        /// Nothing over it is drawn.
        var top: Float?
        var cut: [[Float]] = []
        /// Somebody on the next change of floor: its name goes with them.
        var rider: SIMD3<Float>?
        var route = false, step = false, playing = false
    }
    struct Placed: Decodable, Equatable {
        let index: Int, x: Float, y: Float
        /// By how much its foot moved from its place.
        let aside: Float, down: Float
        let rank: Float

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            index = try row.decode(Int.self)
            (x, y) = (try row.decode(Float.self), try row.decode(Float.self))
            (aside, down) = (try row.decode(Float.self), try row.decode(Float.self))
            rank = try row.decode(Float.self)
        }
    }
    struct Answer: Decodable {
        /// Labels whose size it takes first.
        var measure: [Int] = [], placed: [Placed] = []
    }
    /// `items`: the encoded list, which stays the same while the camera moves.
    static func place(_ items: Data, in view: View) -> Answer {
        guard let view = try? JSONEncoder().encode(view) else { return Answer() }
        return StationViewer.ask("labels", json: Data(#"{"view":"#.utf8) + view + Data(#","items":"#.utf8) + items +
            Data("}".utf8)) ?? Answer()
    }
}
