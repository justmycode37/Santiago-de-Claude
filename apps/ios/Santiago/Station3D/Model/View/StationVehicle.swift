import Foundation

/// A train, tram or bus as the view draws it: where it stands, which part of it is yours, and what is said about it.
nonisolated struct StationVehicle: Sendable {
    typealias XY = Station3D.XY
    var role: StationTrain.Role
    var layout: TrainLayout
    /// The coaches to use, by their index in the layout.
    var targets: Set<Int> = []
    var sector: String?
    var door: TrainLayout.Door?
    /// The nearest door, not a coach of your class.
    var nearest = false
    /// "Tram 9".
    var title = ""
    /// Degrees from north, the way it leaves.
    var heading: Double?
    /// The timetable's sectors, where the coaches are not known.
    var sectors: [String] = []
    /// A train as they usually are: nothing is known of the real one.
    var ambient = false

    var knowsCoaches: Bool { layout.cars.contains { $0.coach != nil } }
    func doorway(_ plan: StationPlan) -> StationViewer.Door? {
        door.map { .init(board: role == .board, spot: $0.xy, inside: $0.inside, z: plan.z(layout.level)) }
    }

    func labels(_ plan: StationPlan) -> [StationLabel] {
        guard !ambient, !layout.cars.isEmpty else { return [] }
        let z = plan.z(layout.level), alight = role == .alight
        func add(
            _ style: StationLabel.Style,
            _ text: String,
            _ p: XY,
            _ priority: Int,
            up: Float,
            near: Float? = nil,
            after: String = ""
        ) -> StationLabel {
            StationLabel(
                style: style,
                text: text,
                after: after,
                at: plan.scene(p, z, lift: up),
                priority: priority,
                z: z,
                near: near
            )
        }
        func middle(_ c: TrainLayout.Car) -> XY {
            (c.a + c.b) / 2
        }
        let half = layout.cars[layout.cars.count / 2]
        if layout.kind != .train {
            let name = !title.isEmpty ? title : layout
                .kind == .tram ? String(localized: "Tram") : String(localized: "Bus")
            return [add(
                .vehicle,
                name,
                middle(half),
                alight ? 91 : 93,
                up: 4.6,
                after: alight ? String(localized: "you arrive · approximate") :
                    String(localized: "get on · approximate")
            )]
        }
        var out: [StationLabel] = []
        for car in layout.cars {
            guard let c = car.coach, ![.loco, .luggage, .other].contains(c.kind) else { continue }
            let on = targets.contains(car.idx)
            let name = c.kind == .restaurant ? String(localized: "Restaurant") : c
                .kind == .sleeper ? String(localized: "Sleeper") : c.classes == .both ? "1 | 2" : c.classes
                .map { "\($0.rawValue)" } ?? ""
            let note = c.closed ? String(localized: "closed") : c.declassed ? String(localized: "open to all") : ""
            if name.isEmpty && note.isEmpty { continue }
            out.append(add(
                .coach(yours: on, closed: c.closed),
                name,
                middle(car),
                on ? 96 : 34,
                up: 5.3,
                near: on ? nil : 190,
                after: note
            ))
        }
        let on = layout.cars.filter { targets.contains($0.idx) }
        if !on.isEmpty {
            let secs = sector.map { [$0] } ?? Set(on.flatMap { $0.coach?.sectors ?? [] }).sorted(),
                p = middle(on[(on.count - 1) / 2]) + layout.side * 3
            let where_ = secs.isEmpty ? "" :
                secs.count > 1 ? String(localized: "sectors \(secs[0])–\(secs[secs.count - 1])") :
                String(localized: "sector \(secs[0])")
            let what = alight ? String(localized: "You get off here") : nearest ? String(localized: "Nearest door") :
                String(localized: "Get on here")
            out.append(add(.board, what, p, 99, up: 1.4, after: where_))
        } else if !knowsCoaches, let a = sectors.first, let b = sectors.last {
            out.append(add(
                .vehicle,
                a == b ? String(localized: "Train stops in sector \(a)") :
                    String(localized: "Train stops in sectors \(a)–\(b)"),
                middle(half),
                92,
                up: 5.3
            ))
        }
        return out
    }

    /// The usual trains at the platforms of a way whose own trains are not known.
    static func ambient(_ plan: StationPlan, given: Set<StationTrain.Role>,
                        shown: [StationVehicle]) -> [StationVehicle]
    {
        guard let route = plan.route, !route.same, let a = route.points.first,
              let b = route.points.last else { return [] }
        var out: [StationVehicle] = []
        for (stop, role, p) in [(route.toStop, StationTrain.Role.board, b), (route.fromStop, .alight, a)] {
            guard let stop, stop.mode == "train", !stop.ref.isEmpty, !given.contains(role) else { continue }
            let key = StationRouter.platformKey(stop.ref)
            if (shown + out).contains(where: { StationRouter.platformKey($0.layout.ref) == key }) { continue }
            var secs: [String] = []
            for s in plan.model.sectors
                where StationRouter.platformKey(s.ref) == key && !secs.contains(s.name) { secs.append(s.name) }
            guard let l = TrainLayout.layout(
                plan.model,
                ref: stop.ref,
                coaches: nil,
                sectors: secs,
                approx: true,
                around: p.xy,
                maxLen: 4 * TrainLayout.coachM
            ), !l.cars.isEmpty else { continue }
            out.append(StationVehicle(role: role, layout: l, ambient: true))
        }
        return out
    }
}
