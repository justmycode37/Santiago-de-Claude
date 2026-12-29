import SwiftUI

extension TrackingStore {
    /// The strip over the tabs: the trip while one is followed. Its words are the guide's (`Guidance`).
    var strip: StripContent {
        guard let id = journeyID, let trip else { return .search }
        guard let g = guidance else {
            return .trip(.init(
                id: id,
                line: trip.rides.first?.line,
                title: String(localized: "Starts at \(Guidance.clock(trip.start))"),
                detail: String(localized: "to \(trip.destination)")
            ))
        }
        let words = g.strip(now: now, destination: trip.destination)
        return .trip(.init(
            id: id,
            line: g.line,
            symbol: g.symbol(isSoonOff: g.isSoonOff(now: now)),
            title: words.title,
            detail: words.detail,
            spoken: g.spoken,
            isAlert: g.isAlarm,
            isOver: isArrived
        ))
    }
}
