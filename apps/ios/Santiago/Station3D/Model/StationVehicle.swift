import Foundation

/// A train, tram or bus as the engine draws it in a station: where it stands, which part of it is yours, and what is said about it.
nonisolated struct StationVehicle: Sendable, Encodable {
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
    var usual = false

    /// The usual trains at the platforms of a way whose own trains are not known.
    static func usual(
        _ model: Station3D.Model, _ route: StationRouter.Route?, shown: [StationVehicle]
    ) -> [StationVehicle] {
        guard let route, !route.same, let a = route.points.first, let b = route.points.last else { return [] }
        var ends: [TrainLayout.End] = []
        if let s = route.toStop { ends.append(.init(role: .board, mode: s.mode, ref: s.ref, at: b.xy)) }
        if let s = route.fromStop { ends.append(.init(role: .alight, mode: s.mode, ref: s.ref, at: a.xy)) }
        let trains = shown.map(\.layout).filter { $0.kind == .train }.map(\.ref)
        return TrainLayout.usual(model, ends: ends, shown: trains)
            .map { StationVehicle(role: $0.role ?? .board, layout: $0, usual: true) }
    }
}
