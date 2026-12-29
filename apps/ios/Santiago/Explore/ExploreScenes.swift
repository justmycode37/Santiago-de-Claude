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
            // in another language, from right to left too: explore-in:ar
            "explore-in": { app, code in app.settings.settings.language = code; show(
                app,
                "2026-12-28T09:00",
                Addon.allCases
            ) },
            // the grey rows, as long as one looks: the engine never answers
            "explore-waiting": { app, at in isWaiting = true; show(app, at, Addon.allCases) },
            // explore-open:0, the first of today's opened, once it is known how long the way is
            "explore-open": { app, i in opens = Int(i) ?? 0; show(app, "2026-12-28T09:00", Addon.allCases) },
            // explore-scrolled:180, so many points down; explore-scrolled:0,150: the cover between two photos
            "explore-scrolled": { app, by in
                show(app, "2026-12-28T09:00", Addon.allCases)
                try? await Task.sleep(for: .seconds(12))
                let by = by.split(separator: ",").compactMap { Double($0) }
                ExploreMeter.scroll(down: by.first ?? 180, across: by.count > 1 ? by[1] : 0)
            },
            // how fast it moves and what it costs, written over it
            "explore-meter": { app, _ in
                app.page = .now
                try? await Task.sleep(for: .seconds(8))
                let before = ExploreMeter.memory
                show(app, "2026-12-28T08:00", Addon.allCases)
                try? await Task.sleep(for: .seconds(12))
                await ExploreMeter().run(before: before) { app.page = .map }
            },
            // explore-list:hikes (ski, mtb, trips, events), opened from the page as one does
            "explore-list": { app, list in
                show(app, "", Addon.allCases)
                try? await Task.sleep(for: .seconds(2))
                app.open(list == "events" ? .events : .explore(ExploreList(rawValue: list) ?? .hikes))
            },
        ]

        private(set) static var isNowhere = false, isWaiting = false
        static var opens: Int?

        /// In the scene "timetable-stand-in" (for SantiagoUITests) every list on Explore has these rows, and nothing is suggested over the tiles.
        static let standIn: [ExploreRow]? = DebugScene.requested?.name == "timetable-stand-in" ? (1 ... 40)
            .map { ExploreRow(
                id: "\($0)",
                title: "Place \($0)",
                line: ""
            ) } : nil

        private static func show(_ app: AppModel, _ at: String, _ on: [Addon]) {
            if let time = AppClock.parse(at) { AppClock.shared.start(at: time) }
            for a in Addon
                .allCases
            {
                if on.contains(a) { OutdoorScenes.addons?.install(a) } else { OutdoorScenes.addons?.remove(a) }
            }
            app.page = .explore
        }
    }
#endif
