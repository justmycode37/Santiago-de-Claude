#if DEBUG
import SwiftUI

/// Explore for pictures (App/DebugScene.swift): `explore` with every add-on on, `explore:2027-07-15T09:00` at another time.
enum ExploreScenes {
    static let all: [String: DebugScene.Run] = [
        "explore": { app, at in show(app, at, Addon.allCases) },
        // as a new traveller has it
        "explore-first": { app, at in show(app, at, []) },
        // where nobody knows where one is (dev.sh always gives a position)
        "explore-nowhere": { app, at in isNowhere = true; show(app, at, Addon.allCases) },
        // explore-list:hikes (ski, mtb, trips, events), opened from the page as one does
        "explore-list": { app, list in
            show(app, "", Addon.allCases)
            try? await Task.sleep(for: .seconds(2))
            app.open(list == "events" ? .events : .explore(ExploreList(rawValue: list) ?? .hikes))
        },
    ]

    private(set) static var isNowhere = false

    private static func show(_ app: AppModel, _ at: String, _ on: [Addon]) {
        if let time = AppClock.parse(at) { AppClock.shared.start(at: time) }
        for a in Addon.allCases { if on.contains(a) { OutdoorScenes.addons?.install(a) } else { OutdoorScenes.addons?.remove(a) } }
        app.page = .explore
    }
}
#endif
