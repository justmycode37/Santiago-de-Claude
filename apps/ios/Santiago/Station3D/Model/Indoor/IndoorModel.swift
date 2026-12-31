import Foundation

/// A station on a day, as a phone in it finds its way. The rules have its open ways, its floors and what its signs can name (engine/rust/crates/rules/src/indoor/survey.rs).
nonisolated final class IndoorModel: Sendable {
    let raw: Station3D.Model
    let day: String
    /// Its number at the rules; nil: they do not know it.
    let station: UInt64?

    init(_ m: Station3D.Model, day: String? = nil) {
        raw = m
        self.day = day ?? StationRouter.today()
        station = m.graph.edges.isEmpty ? nil : m.opened?.id
    }

    var hasFloors: Bool { !raw.levels.isEmpty }

    /// Metres outside the station's extent.
    func outside(_ p: Station3D.XY) -> Double {
        station.flatMap { StationWire.outside(.init(station: Int($0), x: p.x, y: p.y)) } ?? 0
    }
}
