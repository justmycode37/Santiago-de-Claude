import Foundation

/// The few words the widgets, the controls and the answers show. The app writes them in its own language, which may be another one than
/// the phone's and one that only the app has (Settings › Language); before it has, `own` gives them in the phone's.
nonisolated struct OutsideWords: Codable, Hashable, Sendable {
    var departures, cancelled, noDepartures, failed, unknown, noStop, ranOut, offline: String
    var platform, bay, pier, train, tram, bus, boat, cable: String
    var home, work, set, search, tripHome, near, nothingSaved, plans, refresh, gone: String
    /// With "%@" where the value goes.
    var asOf, offlineAsOf, late, instead, to: String
    /// Of a journey, as the Live Activity has them.
    var walk, getOn, getOff, change, then, minutes, leaveIn, leaveAt, leavesIn, leavesAt, arrival, tomorrow,
        noJourney: String
    /// With "%@" where the value goes, a second value at "%2".
    var leaves, isOff, skips, noTime: String
    /// Of a walk. (nil: written by an earlier version.)
    var walkEstimated, stairsUnchecked: String?
    /// Of a journey, where its names are hidden. (nil: as above.)
    var journeyOff: String?

    /// In the language of whoever asks: the app's own `String(localized:)` in the app (Design/LocalizedControls.swift), the phone's in an extension.
    static var own: OutsideWords {
        let x = "%@", y = "%2"
        return OutsideWords(
            departures: String(localized: "Departures"), cancelled: String(localized: "Cancelled"),
            noDepartures: String(localized: "No departures in the next hours."),
            failed: String(localized: "Departures could not be loaded."),
            unknown: String(localized: "Santiago has no departures for this stop."),
            noStop: String(localized: "Open the departures of a stop in Santiago. They then show here."),
            ranOut: String(localized: "Tap for new departures."),
            offline: String(localized: "No connection"),
            platform: String(localized: "Platform"), bay: String(localized: "Bay"), pier: String(localized: "Pier"),
            train: String(localized: "Train"), tram: String(localized: "Tram"), bus: String(localized: "Bus"),
            boat: String(localized: "Boat"), cable: String(localized: "Cableway"),
            home: String(localized: "Home"), work: String(localized: "Work"), set: String(localized: "Set"),
            search: String(localized: "Search"),
            tripHome: String(localized: "Trip home"), near: String(localized: "Departures near you"),
            nothingSaved: String(localized: "Star a place in Santiago. It then shows here."),
            plans: String(localized: "Plans the way there"),
            refresh: String(localized: "New departures"), gone: String(localized: "No longer saved"),
            asOf: String(localized: "As of \(x)"), offlineAsOf: String(localized: "No connection · as of \(x)"),
            late: String(localized: "\(x) min late"), instead: String(localized: "not \(x)"),
            to: String(localized: "to \(x)"),
            walk: String(localized: "Walk"), getOn: String(localized: "Get on"), getOff: String(localized: "Get off"),
            change: String(localized: "Transfer"), then: String(localized: "Then"),
            minutes: String(localized: "min"), leaveIn: String(localized: "Leave in"),
            leaveAt: String(localized: "Leave at"), leavesIn: String(localized: "Leaves in"),
            leavesAt: String(localized: "Leaves at"),
            arrival: String(localized: "Arrival"), tomorrow: String(localized: "Tomorrow"),
            noJourney: String(localized: "Save a journey in Santiago. It then shows here."),
            leaves: String(localized: "Leaves \(x)"), isOff: String(localized: "\(x) is cancelled"),
            skips: String(localized: "\(x) no longer stops at \(y)"),
            noTime: String(localized: "Not enough time to change at \(x)"),
            walkEstimated: String(localized: "walk estimated"),
            stairsUnchecked: String(localized: "This walk was not checked for stairs"),
            journeyOff: String(localized: "This journey no longer works")
        )
    }

    /// (each value once, so that a name with a "%" in it stays as it is)
    static func fill(_ pattern: String, _ value: String, _ second: String? = nil) -> String {
        let parts = pattern.components(separatedBy: "%2")
        return parts.map { $0.replacingOccurrences(of: "%@", with: value) }.joined(separator: second ?? "%2")
    }

    func noun(_ kind: OutsideDeparture.Kind) -> String {
        kind == .platform ? platform : kind == .bay ? bay : pier
    }
    func mode(_ m: LineMode) -> String {
        switch m {
        case .train: train
        case .tram: tram
        case .bus: bus
        case .boat: boat
        case .cable: cable
        }
    }
}
