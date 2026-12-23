import CoreLocation
import Foundation
import Observation

/// The stops of the timetable for the map and for "nearby" lists (`app.stops`): read once, off the main actor, when the
/// app starts.
@Observable
final class StopStore: StopDirectory {
    /// nil until the stops are read.
    private(set) var index: StopIndex?
    @ObservationIgnored private var loading: Task<StopIndex?, Never>?

    @discardableResult
    func load() async -> StopIndex? {
        if let index { return index }
        let task = loading ?? Task.detached(priority: .userInitiated) {
            guard let pack = await PlatformStore.shared.pack() else { return nil }
            return StopIndex(pack)
        }
        loading = task
        let read = await task.value
        loading = nil // (where it failed, the next call tries again)
        if index == nil { index = read }
        return index
    }

    /// The nearest stops within a kilometre (the web's NEAREST_M), by their nearest edge.
    func nearestStops(to c: CLLocationCoordinate2D, count: Int) async -> [NearbyStop] {
        guard let pack = await load()?.pack else { return [] }
        return pack.stops(near: c, within: 1000).prefix(count).map { near in
            let e = near.stop.edges[near.edge]
            return NearbyStop(id: String(near.stop.uic), name: near.stop.name, coordinate: e.coordinate, distance: near.distance)
        }
    }
}

extension PlatformStop {
    /// The middle of its edges.
    nonisolated var middle: CLLocationCoordinate2D {
        let n = Double(max(edges.count, 1))
        return CLLocationCoordinate2D(latitude: edges.reduce(0) { $0 + $1.latitude } / n, longitude: edges.reduce(0) { $0 + $1.longitude } / n)
    }

    /// As a place for the sheet; with an edge, its board opens at that platform (`AppPlace.info["platform"]`).
    func place(edge: PlatformEdge? = nil) -> AppPlace {
        let c = edge?.coordinate ?? middle
        let platform = edge.flatMap { $0.ref.isEmpty ? nil : ["platform": $0.ref] }
        return AppPlace(id: "stop:\(uic)", name: name, coordinate: c, kind: .stop, kanteID: Station.id(uic: String(uic)), symbol: mode.symbol, info: platform)
    }
}

extension PlatformStop.Mode {
    nonisolated var symbol: String {
        switch self {
        case .train: return LineMode.train.symbol
        case .tram: return LineMode.tram.symbol
        case .bus: return LineMode.bus.symbol
        case .boat: return LineMode.boat.symbol
        case .cable: return LineMode.cable.symbol
        }
    }

    /// What its edges are called: trains and cable cars have platforms, boats piers, the rest bays.
    nonisolated var noun: String {
        switch self {
        case .train, .cable: return String(localized: "Platform")
        case .boat: return String(localized: "Pier")
        case .tram, .bus: return String(localized: "Bay")
        }
    }
}
