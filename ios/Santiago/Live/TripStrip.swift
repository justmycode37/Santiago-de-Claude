import SwiftUI

extension TrackingStore {
    /// The strip over the tabs: the trip while one is followed.
    var strip: StripContent {
        guard let id = journeyID, let plan else { return .search }
        let ride = (status?.rideStep).flatMap { plan.steps.indices.contains($0) ? plan.steps[$0] : nil } ?? plan.steps.first(where: \.isRide)
        guard let status else {
            let title = plan.firstTime.map { String(localized: "Starts at \(SwissTime.clock(UInt32(max(0, $0))))") } ?? String(localized: "Waiting for the trip")
            return .trip(.init(id: id, line: ride?.shown, title: title, detail: String(localized: "to \(plan.destinationName)")))
        }
        let title = [status.lead, status.text].filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        return .trip(.init(id: id, line: ride?.shown, title: title, detail: String(localized: "to \(plan.destinationName)"), isAlert: status.kind == .off))
    }
}
