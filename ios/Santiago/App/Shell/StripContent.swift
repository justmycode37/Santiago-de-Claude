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
        /// The next step in a few words: "Get off at Olten in 4 min".
        var title: String
        /// The grey line: "2 stops · 14:32".
        var detail = ""
        /// All of it, for VoiceOver; empty: the two lines.
        var spoken = ""
        /// Something is wrong: off the route, a ride missed or cancelled.
        var isAlert = false
        /// They are there: it can be closed without a question.
        var isOver = false
    }
}
