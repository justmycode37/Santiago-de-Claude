import Foundation

/// The few words the widgets, the controls and the answers show. The app writes them in its own language, which may be another one than
/// the phone's and one that only the app has (Settings › Language); before it has, `own` gives them in the phone's.
nonisolated struct OutsideWords: Codable, Hashable, Sendable {
    var departures, cancelled, noDepartures, failed, unknown, noStop, ranOut, offline: String
    var platform, bay, pier, train, tram, bus, boat, cable: String
    var home, work, set, search, tripHome, near, nothingSaved, plans, refresh, gone: String
    /// With "%@" where the value goes.
    var asOf, offlineAsOf, late, instead, to: String

    /// In the language of whoever asks: the app's own `String(localized:)` in the app (Design/LocalizedControls.swift), the phone's in an extension.
    static var own: OutsideWords {
        let x = "%@"
        return OutsideWords(
            departures: String(localized: "Departures"), cancelled: String(localized: "Cancelled"), noDepartures: String(localized: "No departures in the next hours."),
            failed: String(localized: "Departures could not be loaded."), unknown: String(localized: "Santiago has no departures for this stop."),
            noStop: String(localized: "Open the departures of a stop in Santiago. They then show here."), ranOut: String(localized: "Tap for new departures."),
            offline: String(localized: "No connection"),
            platform: String(localized: "Platform"), bay: String(localized: "Bay"), pier: String(localized: "Pier"),
            train: String(localized: "Train"), tram: String(localized: "Tram"), bus: String(localized: "Bus"), boat: String(localized: "Boat"), cable: String(localized: "Cableway"),
            home: String(localized: "Home"), work: String(localized: "Work"), set: String(localized: "Set"), search: String(localized: "Search"),
            tripHome: String(localized: "Trip home"), near: String(localized: "Departures near you"),
            nothingSaved: String(localized: "Star a place in Santiago. It then shows here."), plans: String(localized: "Plans the way there"),
            refresh: String(localized: "New departures"), gone: String(localized: "No longer saved"),
            asOf: String(localized: "As of \(x)"), offlineAsOf: String(localized: "No connection · as of \(x)"),
            late: String(localized: "\(x) min late"), instead: String(localized: "not \(x)"), to: String(localized: "to \(x)"))
    }

    static func fill(_ pattern: String, _ value: String) -> String { pattern.replacingOccurrences(of: "%@", with: value) }

    func noun(_ kind: OutsideDeparture.Kind) -> String { kind == .platform ? platform : kind == .bay ? bay : pier }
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
