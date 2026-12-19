import Foundation

/// What the traveller is told once, with a buzz (or, with the app in the background, a notification): you must get off, a ride is
/// missed, you are off the route, you have arrived. Pure; the store delivers it and remembers the `key`s it has delivered.
nonisolated struct TrackAlert: Equatable, Sendable {
    enum Kind: Sendable { case success, warning }

    var key: String
    var kind: Kind
    var title: String
    var body: String

    /// The alert for now, if there is one. Getting off follows the status line (`alight`: your stop is the next one, or here), so the
    /// two never disagree.
    static func next(track t: TrackState?, status: TripStatus?, plan: TripPlan) -> TrackAlert? {
        if let t {
            if t.arrived { return TrackAlert(key: "arrived", kind: .success, title: "You have arrived", body: plan.destinationName) }
            if t.off { return TrackAlert(key: "off\(t.offAt ?? 0)", kind: .warning, title: "Off the route", body: status?.text ?? "Open Santiago to replan.") }
            if let m = t.missed, plan.steps.indices.contains(m) {
                let line = plan.steps[m].shown?.label ?? "Your ride"
                return TrackAlert(key: "missed\(m)", kind: .warning, title: "Missed \(line)?", body: "Open Santiago to replan.")
            }
        }
        if let s = status, s.alight, let r = s.rideStep, plan.steps.indices.contains(r), let to = plan.steps[r].stops.last {
            let line = plan.steps[r].shown?.label ?? ""
            return TrackAlert(key: "alight\(r)", kind: .success, title: "Get off at \(to.name)", body: line.isEmpty ? "Your stop is next." : "\(line) · your stop is next.")
        }
        return nil
    }
}
