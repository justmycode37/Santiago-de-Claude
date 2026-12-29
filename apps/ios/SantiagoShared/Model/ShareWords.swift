import Foundation

/// The texts of the share sheet. Like `OutsideWords`, written by the app in its own language.
nonisolated struct ShareWords: Codable, Hashable, Sendable {
    var trip, cancel, done, waits, search, none, abroad, unavailable, reading: String

    static var own: ShareWords {
        ShareWords(
            trip: String(localized: "Plan the trip there"),
            cancel: String(localized: "Cancel"),
            done: String(localized: "Done"),
            waits: String(localized: "Now open Santiago. It plans the trip there if you do so within 15 minutes."),
            search: String(localized: "Santiago searches for this place, and you pick the right one."),
            none: String(localized: "No place found in what was shared."),
            abroad: String(localized: "This place is not in Switzerland."),
            unavailable: String(localized: "This build of Santiago cannot take places from other apps."),
            reading: String(localized: "Reading the place…")
        )
    }
}
