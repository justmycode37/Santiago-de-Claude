#if DEBUG
import SwiftUI

/// The home sheet, the menu and what opens from them, for `scripts/dev.sh shot` (App/DebugScene.swift).
enum ShellScenes {
    static let all: [String: DebugScene.Run] = [
        "home": { app, _ in home(app, .mid) },
        "home-low": { app, _ in home(app, .low) },
        "home-full": { app, _ in home(app, .full) },
        // the first day: nothing saved
        "home-first": { app, _ in SearchScenes.empty(); app.homeDetent = .mid },
        "menu": { app, _ in home(app, .mid); app.menu = .open },
        "views": { app, _ in home(app, .mid); app.menu = .views },
        // "Experimental alternative settings": bar, bar:layers
        "bar": { app, at in
            app.settings.settings.alternativeSettings = true
            home(app, .mid)
            if at == "layers" { app.menu = .open }
        },
        "search-empty": { app, _ in SearchScenes.fill(); SearchScenes.store?.begin() },
        // the trip's card with nothing in it, and with one field typed in: trip-card:from
        "trip-card": { app, field in
            SearchScenes.fill()
            app.open(.journeys)
            if field == "from" { SearchScenes.store?.begin(.from) }
        },
        // a trip under way, seen from the home sheet
        "under-way": { app, _ in
            Task {
                try? await Task.sleep(for: .seconds(12)) // (following goes on for ever)
                app.path = []
            }
            await LiveScenes.all["tracking-ride"]?(app, "")
        },
        "stations": { app, _ in app.open(.stations3D) },
        // the keyboard over an opened page
        "stations-typing": { app, _ in
            app.open(.stations3D)
            try? await Task.sleep(for: .seconds(2))
            field(in: UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)?.becomeFirstResponder()
        },
        // what the journeys and the search say at once, over the home sheet
        "notices": { app, _ in
            home(app, .mid)
            guard let store = SearchScenes.store, let place = store.saved.favs.first else { return }
            for _ in 0..<8 { // (each goes by itself: both are said again, for a picture at any moment)
                app.journeys.say(SavedJourneyLog.Message.over, nil)
                store.removeSaved(place)
                try? await Task.sleep(for: .seconds(5))
            }
        },
        // what a trip that was left off asks, over the home sheet
        "question-on": { app, _ in await LiveScenes.all["tracking-resume"]?(app, "") },
    ]

    private static func home(_ app: AppModel, _ detent: SheetDetent) {
        SearchScenes.fill()
        app.homeDetent = detent
    }

    private static func field(in view: UIView?) -> UITextField? {
        guard let view else { return nil }
        return view as? UITextField ?? view.subviews.lazy.compactMap { field(in: $0) }.first
    }
}
#endif
