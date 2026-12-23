import SwiftUI

/// What the strip over the tabs shows. It knows nothing of following a trip itself: `Live/TripStrip.swift` makes the second.
enum StripContent: Equatable {
    /// "Where to?"
    case search
    /// The trip that is under way.
    case trip(Trip)

    struct Trip: Equatable {
        /// The journey, for the guide a tap opens.
        var id: String
        /// The line that comes next, else a symbol ("figure.walk").
        var line: ShownLine?
        var symbol = "figure.walk"
        /// The next step in a few words: "Platform 7 · leave now".
        var title: String
        /// The grey line: "to Zürich HB, 3 min on foot".
        var detail = ""
        /// Something is wrong: off the route, a ride missed or cancelled.
        var isAlert = false
    }
}
