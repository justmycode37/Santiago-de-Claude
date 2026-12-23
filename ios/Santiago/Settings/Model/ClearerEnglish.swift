import Foundation

/// What the translator is asked instead of a text of the app that it takes for something else: it sees each text on its own, so
/// "Bay" became the sea's, "Coaches" the trainers of a team, "Board 18:02" a panel, "Leaves 14:05" those of a tree, "Leave in 5 min"
/// to leave something behind, and "Close" was "near" in Spanish. Only what is asked changes; the app's English stays as it is. Tried in Arabic, Spanish, Turkish, Chinese and Russian (docs/settings.md).
nonisolated enum ClearerEnglish {
    static func of(_ masked: String) -> String {
        if let clearer = texts[masked] { return clearer }
        return words.reduce(masked) { $0.replacing($1.0, with: $1.1) }
    }

    /// Words with one meaning in all the app's texts, in this order (the second line: the text said already whose platform it is).
    private static let words: [(Regex<Substring>, String)] = [
        (#/\bplatform(?=s?\b)/#, "train platform"),
        (#/\btrain train platform/#, "train platform"), (#/\btram train platform/#, "tram platform"), (#/\brailway train platform/#, "railway platform"),
        (#/\bPlatform(?=s?\b)/#, "Train platform"),
        (#/\bBay\b/#, "Bus platform"), (#/\bbay\b/#, "bus platform"),
        (#/\bCoaches(?= (?:of|and|&))/#, "Carriages"), (#/\bcoaches\b/#, "train carriages"),
    ]

    /// Whole texts, with what is filled in as `{1}`.
    static let texts: [String: String] = [
        // getting on, on board, off
        "Board {1}": "Ride departs at {1}",
        "Board the section for {1}": "Get on the part of the train to {1}",
        "Board the section for {1}. Train splits at {2}.": "Get on the part of the train to {1}. The train splits at {2}.",
        "Boarding with staff help": "Getting on the train with help from staff",
        "Step-free boarding": "Getting on the train without steps",
        "Where to board": "Where to get on the train",
        "Already on": "Already on board",
        "Planning from on board…": "Planning from your bus or train…",
        "Not served": "The vehicle does not stop here",
        "Leave": "Departure",
        "Leave in": "Departure in",
        "Leave in {1}": "Departure within {1}",
        "Leave at": "Departure time",
        "Leave at {1}": "Departure time: {1}",
        "Leave {1}": "Departure time {1}",
        "Leave now": "Depart now",
        "Leaves {1}": "Departure at {1}",
        "Leaves in {1}": "Departure within {1}",
        "there {1}": "arrival {1}",
        "Left {1} ago": "The ride departed {1} ago",
        "Runs about every {1}; times are approximate": "Comes about every {1}; times are approximate",
        // following a trip or a vehicle
        "Following": "Live tracking",
        "Following starts half an hour before the trip.": "Live tracking starts half an hour before the trip.",
        "Stop following": "Stop live tracking",
        "End following": "End live tracking",
        "Follow": "Follow this vehicle",
        "Track live": "Live tracking",
        // the train
        "Coach order couldn’t be loaded": "The train’s carriages couldn’t be shown",
        "Coach order is published about {1} hours before the train starts": "The positions of the train carriages are published about {1} hours before the train starts",
        "Coach order · Sectors unknown": "Positions of the train carriages · Sectors unknown",
        "Loading coach order…": "Loading the positions of the train carriages…",
        "No coach order is published for this train": "The positions of the carriages are not published for this train",
        "No coach order or crowding forecast is published for this train": "Neither the positions of the carriages nor how full they will be is published for this train",
        "the train’s coaches and how full they are": "the train’s carriages and how full they are",
        "Platform & coaches": "Train platform & train carriages",
        "Platform sector · Coach class": "Train platform sector · Carriage class",
        "Crowding {1}": "How full: {1}",
        // a walk
        "Bear left": "Keep left",
        "Bear right": "Keep right",
        "Cross {1}": "Cross the street {1}",
        "Go up": "Go up to a higher level",
        "Go down": "Go down to a lower level",
        "{1} steps up": "{1} stairs up",
        "{1} steps down": "{1} stairs down",
        "{1} step up": "{1} stair up",
        "{1} step down": "{1} stair down",
        "Take the escalator": "Take the moving stairs",
        "Take the escalator up": "Take the moving stairs up",
        "Take the escalator down": "Take the moving stairs down",
        "lift": "elevator",
        "Walk {1} under the arcades": "Walk {1} through the arcades",
        "the walk is estimated": "estimated walking time",
        "Less outside": "Less time outdoors",
        // time
        "{1} to spare": "{1} of time left",
        "Stay {1}": "Stay for {1}",
        "No stay": "No waiting time",
        "Timetable": "Train timetable",
        // buttons, and what VoiceOver says of a row that opens
        "Close": "Close this page",
        "Collapsed": "Section closed",
        "Expanded": "Section open",
        // a ski area
        "Red run": "Red ski slope",
        "Blue run": "Blue ski slope",
        "Black run": "Black ski slope",
    ]
}
