import CoreLocation
import Foundation

/// The order in which VoiceOver goes through what moves on the map. Sorted by distance each time, two vehicles that pass each other
/// would change places under the finger, and a swipe lead back or past one: each keeps its place until the map itself is moved.
nonisolated struct SpokenOrder {
    /// What the map shows, at rest.
    struct View {
        var center: CLLocationCoordinate2D
        var zoom: Double
        var heading: Double
        var pitch: Double
        var metresPerPoint: Double
        /// What the map glides along with; nil: it is where somebody moved it.
        var follows: String?

        /// Somebody has moved the map since. Gliding along with something is not that, but another zoom is.
        func isMoved(from was: View) -> Bool {
            guard follows == was.follows else { return true }
            if follows != nil { return abs(zoom - was.zoom) >= 0.5 }
            return abs(zoom - was.zoom) > 0.05 || LiveGeo
                .turn(heading, was.heading) > 1 || abs(pitch - was.pitch) > 1 || LiveGeo.distM(
                    center,
                    was.center
                ) > 8 * metresPerPoint
        }
    }

    private var ids: [String] = []
    private var sortedFor: View?

    /// The map has come to rest: when it was moved, the next list is sorted anew.
    mutating func rests(at view: View) {
        if let sortedFor, !view.isMoved(from: sortedFor) { return }
        sortedFor = view
        ids = []
    }

    /// Those there now with how far each is from the middle: whoever was there before keeps the place, new ones come after them, the
    /// nearest first.
    mutating func take(_ far: [String: Double]) -> [String] {
        ids.removeAll { far[$0] == nil }
        let there = Set(ids)
        ids += far.filter { !there.contains($0.key) }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map(\.key)
        return ids
    }
}
