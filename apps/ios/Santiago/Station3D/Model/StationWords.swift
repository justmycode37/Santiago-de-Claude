import Foundation

/// What the engine writes in a station, in the app's language, by its English words (`station.words`). "{}" is a name or a number.
nonisolated enum StationWords {
    static var all: [String: String] {
        let gap = "{}"
        return [
            "Starting point": String(localized: "Starting point"),
            "Destination": String(localized: "Destination"),
            "Platform {}": String(localized: "Platform \(gap)"),
            "Tram {}": String(localized: "Tram \(gap)"),
            "Bus {}": String(localized: "Bus \(gap)"),
            "Tram": String(localized: "Tram"),
            "Bus": String(localized: "Bus"),
            "Escalator": String(localized: "Escalator"),
            "Stairs": String(localized: "Stairs"),
            "Lift": String(localized: "Lift"),
            "Ramp": String(localized: "Ramp"),
            "Walk": String(localized: "Walk"),
            "Arrive": String(localized: "Arrive"),
            // (its text takes a number, whose digits are the language's)
            "In {} m": String(localized: "In \(5) m").map { $0.isNumber ? gap : String($0) }.joined(),
            "Tickets": String(localized: "Tickets"),
            "Toilets": String(localized: "Toilets"),
            "Information": String(localized: "Information"),
            "Meeting point": String(localized: "Meeting point"),
            "Lockers": String(localized: "Lockers"),
            "you arrive · approximate": String(localized: "you arrive · approximate"),
            "get on · approximate": String(localized: "get on · approximate"),
            "Restaurant": String(localized: "Restaurant"),
            "Sleeper": String(localized: "Sleeper"),
            "closed": String(localized: "closed"),
            "open to all": String(localized: "open to all"),
            "sector {}": String(localized: "sector \(gap)"),
            "sectors {}–{}": String(localized: "sectors \(gap)–\(gap)"),
            "You get off here": String(localized: "You get off here"),
            "Nearest door": String(localized: "Nearest door"),
            "Get on here": String(localized: "Get on here"),
            "Train stops in sector {}": String(localized: "Train stops in sector \(gap)"),
            "Train stops in sectors {}–{}": String(localized: "Train stops in sectors \(gap)–\(gap)"),
        ]
    }
}
