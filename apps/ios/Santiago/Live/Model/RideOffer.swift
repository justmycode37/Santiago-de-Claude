import Foundation

/// What the offer says: "Looks like you’re on the 12 to Bern" (docs/journeys.md "Another vehicle than planned").
nonisolated struct RideOfferText: Sendable, Equatable {
    var line: ShownLine
    var title: String
    var body: String
    var accept: String

    /// - Parameters:
    ///   - line: as the journey from on board says it
    ///   - on: the vehicle
    init(_ o: FollowWire.Offer, _ line: ShownLine?, _ on: Kante_V1_Trip) {
        let line = line ?? ShownLine(on.line, to: on.headsign), at = Guidance.clock(o.arrival / 1000)
        let when = o.later >= 1 ? String(localized: "Arrive \(at) (\(o.later) min later)") : o.later <= -1 ?
            String(localized: "Arrive \(at) (\(-o.later) min earlier)") : String(localized: "Arrive \(at)")
        self.line = line
        title = switch o.kind {
        case .taken, .times: Self.title(line, o.which)
        case .still: String(localized: "Still on the \(line.label)?")
        case .vehicle where on.headsign.isEmpty: String(localized: "Looks like you’re on the \(line.label)")
        case .vehicle: String(localized: "Looks like you’re on the \(line.label) to \(on.headsign)")
        }
        body = switch o.kind {
        case .taken, .vehicle: String(localized: "Update the route? \(when)")
        case .still: String(localized: "Update the route from here? \(when)")
        case .times: String(localized: "Update the times? \(when)")
        }
        accept = o.kind == .times ? String(localized: "Update times") : String(localized: "Update route")
    }
    static func title(_ line: ShownLine, _ which: FollowWire.Which) -> String {
        switch which {
        case .later: String(localized: "Looks like you’re on a later \(line.label)")
        case .earlier: String(localized: "Looks like you’re on an earlier \(line.label)")
        case .another: String(localized: "Looks like you’re on another \(line.label)")
        }
    }
    static let done = String(localized: "Route updated"),
               failed = String(localized: "Couldn’t update the route. Try again.")
    static func tooLate(_ line: String)
        -> String
    {
        String(localized: "\(line) no longer gets you there in time: route not changed")
    }
}
