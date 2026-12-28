import CoreLocation
import Foundation

/// What of the map is kept on the phone for where there is no network: little enough to be fair to swisstopo's service, which is for
/// everybody (docs/map.md, "Offline").
nonisolated enum MapKept {
    /// Lines the map is wanted along, and between which zooms.
    struct Part: Equatable {
        var lines: [[CLLocationCoordinate2D]]
        var from: Double
        var to: Double

        static func == (a: Part, b: Part) -> Bool {
            a.from == b.from && a.to == b.to && a.lines.map { $0.map(\.latitude) } == b.lines
                .map { $0.map(\.latitude) } && a.lines.map { $0.map(\.longitude) } == b.lines
                .map { $0.map(\.longitude) }
        }
    }

    /// The deepest zoom swisstopo has tiles of its own for: nearer ones are drawn from those.
    static let deepest = 14.0
    /// How far round a place, in metres.
    static let round = 2500.0, stop = 700.0

    /// Round where the traveller is: all zooms.
    static func place(_ c: CLLocationCoordinate2D) -> Part {
        Part(lines: grid(c, round), from: 5, to: deepest)
    }

    /// A journey: where one walks, boards and gets off from near, and the way between from further out.
    static func journey(
        rides: [[CLLocationCoordinate2D]],
        walks: [[CLLocationCoordinate2D]],
        stops: [CLLocationCoordinate2D]
    ) -> [Part] {
        let near = walks.filter { $0.count > 1 } + stops.flatMap { grid($0, stop) },
            far = (rides + walks).filter { $0.count > 1 }
        return [Part(lines: far, from: 6, to: 12), Part(lines: near, from: 13, to: deepest)]
            .filter { !$0.lines.isEmpty }
    }

    /// Three lines across a square, near enough to each other to touch every tile in it.
    private static func grid(_ c: CLLocationCoordinate2D, _ reach: Double) -> [[CLLocationCoordinate2D]] {
        let rows = Int((2 * reach / 1500).rounded(.up))
        return (0 ... rows).map { n in
            let north = -reach + 2 * reach * Double(n) / Double(rows)
            return [LiveGeo.offset(c, east: -reach, north: north), LiveGeo.offset(c, east: reach, north: north)]
        }
    }

    /// Whether the map round the traveller is worth keeping: not on a ride, which would fetch one place after the other all along the line
    /// (the journey's own part covers its way), nor at each stop of it.
    struct Stay {
        /// Metres a second: faster is a ride.
        static let fast = 5.0
        /// After a ride: so many seconds within so many metres.
        static let seconds = 120.0, near = 500.0

        private var last: (at: CLLocationCoordinate2D, time: Double)?
        /// Where and when the traveller has been slow since; nil: there was no ride yet.
        private var since: (at: CLLocationCoordinate2D, time: Double)?

        /// - Parameter speed: metres a second; nil: the phone does not say, the way from the last place does
        mutating func isWorthIt(_ c: CLLocationCoordinate2D, speed: Double?, at now: Double) -> Bool {
            let gone = last.map { (LiveGeo.distM($0.at, c), now - $0.time) }
            last = (c, now)
            if speed ?? gone.map({ $0.1 > 0 ? $0.0 / $0.1 : 0 }) ?? 0 > Self.fast { since = (c, now); return false }
            guard let s = since else { return true }
            if LiveGeo.distM(s.at, c) > Self.near { since = (c, now); return false }
            guard now - s.time >= Self.seconds else { return false }
            since = nil // (the ride is over)
            return true
        }
    }

    /// The place's own name: another one a few kilometres on.
    static func key(_ c: CLLocationCoordinate2D)
        -> String
    {
        "place|\(Int((c.latitude * 40).rounded()))|\(Int((c.longitude * 30).rounded()))"
    }
    /// Whether what is kept under this name is the map round a place, not that of a journey.
    static func isPlace(_ name: String) -> Bool {
        name.hasPrefix("place|")
    }
}
