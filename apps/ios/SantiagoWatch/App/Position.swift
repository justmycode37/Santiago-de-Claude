import CoreLocation
import Observation

/// Where the watch is, asked for only while a page needs it.
@Observable final class Position {
    enum State: Equatable { case unknown, asking, refused, at(CLLocationCoordinate2D, metres: Double)
        static func == (a: State, b: State) -> Bool {
            switch (a, b) {
            case (.unknown, .unknown), (.asking, .asking), (.refused, .refused): true
            case (.at(let p, let m), .at(let q, let n)): p.latitude == q.latitude && p.longitude == q.longitude && m == n
            default: false
            }
        }
    }
    private(set) var state = State.unknown

    /// A page that needs it is on show (it asks for the permission the first time), or no longer.
    func want(_ isWanted: Bool) {}
}
