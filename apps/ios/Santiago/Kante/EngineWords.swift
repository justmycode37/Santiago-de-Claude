import Foundation

nonisolated extension EngineStand {
    /// Said while a trip waits for it, and why there is none; nil where there is nothing to say.
    var text: String? {
        switch self {
        case .ready, .away: nil
        case .opening: String(localized: "Getting the timetable ready…")
        case .loading(let part):
            if let part {
                String(localized: "Loading the timetable: \(part.formatted(.percent.precision(.fractionLength(0))))")
            } else { String(localized: "Loading the timetable…") }
        case .offline: String(localized: "The timetable could not be loaded: the server does not answer.")
        case .heldBack:
            String(
                localized: "Low Data Mode is on. For departures near you and trips from your location or to a saved place, the app needs to load the timetable once."
            )
        case .noStorage:
            String(
                localized: "There is too little free space on this iPhone for the timetable. Free up some space, then try again."
            )
        case .closed: String(localized: "The timetable had to close. Restart your iPhone, then try again.")
        case .leftAlone:
            String(
                localized: "Santiago quit unexpectedly several times, so it no longer opens the timetable by itself. Restart your iPhone, then try again."
            )
        case .outdated:
            String(localized: "This version of Santiago cannot read the new timetable. Please update the app.")
        case .waysComing: String(localized: "The ways without stairs are still loading.")
        case .waysHeldBack:
            String(localized: "Low Data Mode is on. To avoid stairs, the app needs to load once where they are.")
        case .waysFailed: String(localized: "The ways without stairs could not be loaded.")
        case .nothingThere, .unfit:
            String(
                localized: "Departures near you and trips from your location or to a saved place are not available on this iPhone right now."
            )
        }
    }

    /// What does without it on Now, where `text` does not say that itself; nil also where it comes by itself.
    var lacks: String? {
        switch self {
        case .offline, .noStorage, .closed, .leftAlone, .outdated:
            String(
                localized: "Without the timetable, the app cannot show departures near you or plan from your location."
            )
        case .ready, .away, .opening, .loading, .heldBack, .nothingThere, .unfit, .waysComing, .waysHeldBack,
             .waysFailed: nil
        }
    }

    /// What is still possible.
    var stillWorks: String? {
        switch self {
        case .ready, .away, .opening, .loading, .waysComing: nil
        default: String(localized: "Trips between two stops that you pick in the search still work.")
        }
    }

    /// The button beside it; nil where nothing can be done here.
    var button: String? {
        switch self {
        // (the timetable, and where the stairs are)
        case .heldBack: String(localized: "Load 18 MB")
        case .waysHeldBack: String(localized: "Load 4 MB")
        case .offline, .noStorage, .closed, .leftAlone, .nothingThere, .waysFailed: String(localized: "Try again")
        case .ready, .away, .opening, .loading, .waysComing, .outdated, .unfit: nil
        }
    }
}
