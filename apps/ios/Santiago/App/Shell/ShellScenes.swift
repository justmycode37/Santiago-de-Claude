#if DEBUG
    import SwiftUI

    /// The pages, the side menu and the strip for `scripts/dev.sh shot` (App/DebugScene.swift). The other features' scenes open over the map.
    enum ShellScenes {
        static let all: [String: DebugScene.Run] = [
            "now": { app, _ in await now(app) },
            // the first day: nothing saved
            "now-first": { app, _ in SearchScenes.empty(); app.page = .now },
            "map": { app, _ in app.page = .map },
            "explore": { app, _ in app.page = .explore },
            // timetable:Bern>Thun
            "timetable": { app, trip in app.page = .now; await DebugScene.plan(app, trip); app.open(.journeys) },
            "timetable-start": { app, _ in SearchScenes.fill(); app.page = .now; app.open(.journeys) },
            "timetable-journey": { app, trip in
                app.page = .now
                await DebugScene.plan(app, trip)
                app.open(.journeys)
                for _ in 0 ..< 60 where app.journeys.selected == nil { try? await Task.sleep(for: .milliseconds(250)) }
                if let j = app.journeys.selected { app.open(.journeyDetail(j.id)) }
            },
            // side-menu:0.5, half way with the finger; side-menu-map, side-menu-explore: over another page
            "side-menu": { app, at in await now(app); menu(app, at) },
            "side-menu-map": { app, at in
                app.page = .map; SearchScenes.fill(); try? await Task.sleep(for: .seconds(3)); menu(
                    app,
                    at
                )
            },
            "side-menu-explore": { app, at in app.page = .explore; SearchScenes.fill(); menu(app, at) },
            // search-from:explore/Bern
            "search-from": { app, at in
                let parts = at.split(separator: "/").map(String.init)
                SearchScenes.fill()
                app.page = parts.first == "map" ? .map : parts.first == "explore" ? .explore : .now
                app.searching = true
                if parts.count > 1 { SearchScenes.store?.setQuery(parts[1]) }
            },
            // a trip under way, seen from Now, or strip-trip:explore, strip-trip:map; strip-trip:walk, :change, :alight, :missed
            "strip-trip": { app, at in
                // (following goes on for ever: the page is chosen meanwhile)
                Task {
                    try? await Task.sleep(for: .seconds(12))
                    app.paths[.map] = []
                    app.page = at == "map" ? .map : at == "explore" ? .explore : .now
                }
                await LiveScenes
                    .all[["walk", "change", "alight", "missed"].contains(at) ? "tracking-\(at)" : "tracking-ride"]?(
                        app,
                        ""
                    )
            },
            // the frames while the menu goes in and out, 10 s; menu-meter:map over the map
            "menu-meter": { app, at in
                if at == "map" { app.page = .map } else { await now(app) }
                try? await Task.sleep(for: .seconds(4))
                await MenuMeter(app.menu).run(at.isEmpty ? "now" : at)
            },
            "map-layers": { app, _ in app.page = .map; app.showMapLayers = true },
            "stations": { app, _ in app.page = .now; app.open(.stations3D) },
            // what the journeys and the search say at once: over Now, or notices:map over the map's sheet
            "notices": { app, at in
                SearchScenes.fill()
                app.page = at == "map" ? .map : .now
                if at == "map" { SearchScenes.store?.dropPin(at: .init(latitude: 46.9512, longitude: 7.4386)) }
                guard let store = SearchScenes.store else { return }
                // (removed for good by every picture: after two there was none left to remove)
                if store.saved.favs.isEmpty { SearchScenes.star(store) }
                guard let place = store.saved.favs.first else { return }
                for _ in 0 ..< 8 { // (each goes by itself: both are said again, for a picture at any moment)
                    app.journeys.say(SavedJourneyLog.Message.over, nil)
                    store.removeSaved(place)
                    try? await Task.sleep(for: .seconds(5))
                }
            },
            // the keyboard over an opened page
            "stations-typing": { app, _ in
                app.page = .now
                app.open(.stations3D)
                try? await Task.sleep(for: .seconds(2))
                field(in: UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)?
                    .becomeFirstResponder()
            },
            // what the trip asks, on Now, or question-on:stations on an opened page
            "question-on": { app, at in
                Task {
                    try? await Task.sleep(for: .seconds(14))
                    app.page = .now
                    if at == "stations" { app.open(.stations3D) }
                }
                await LiveScenes.all["tracking-resume"]?(app, "")
            },
        ]

        private static func field(in view: UIView?) -> UITextField? {
            guard let view else { return nil }
            return view as? UITextField ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        private static func now(_ app: AppModel) async {
            SearchScenes.fill()
            app.page = .now
        }
        private static func menu(_ app: AppModel, _ at: String) {
            if let p = Double(at) { app.menu.hold(at: p) } else { app.menu.open() }
        }
    }
#endif
