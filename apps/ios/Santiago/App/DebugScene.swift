#if DEBUG
    import CoreLocation
    import SwiftUI

    /// Takes the app to a screen as it starts, for `scripts/dev.sh shot <scene> out.png` (the variable SANTIAGO_SCENE:
    /// "name" or "name:argument"). Each feature adds its scenes with `DebugScene.register`, in a file of its own.
    enum DebugScene {
        typealias Run = (AppModel, String) async -> Void

        static var requested: (name: String, argument: String)? {
            guard let s = ProcessInfo.processInfo.environment["SANTIAGO_SCENE"], !s.isEmpty else { return nil }
            let parts = s.split(separator: ":", maxSplits: 1).map(String.init)
            return (parts[0], parts.count > 1 ? parts[1] : "")
        }

        /// The levels of a station are open beside the map as it comes there: `-- -santiago.levels YES`.
        static var showsLevels: Bool { UserDefaults.standard.bool(forKey: "santiago.levels") }

        /// The scenes by name. A feature's own are added in `all` below, one line each.
        static let scenes: [String: Run] = [
            "search-empty": { app, _ in app.searching = true },
            "first-start": { app, _ in app.askingLocation = true },
            "departures": { app, uic in
                app.open(.departures(AppPlace(
                    id: "stop:\(uic)",
                    name: "Bern",
                    coordinate: .init(latitude: 46.9488, longitude: 7.4391),
                    kind: .stop,
                    kanteID: Station.id(uic: uic.isEmpty ? "8507000" : uic)
                )))
            },
            // journeys:46.949,7.439>47.378,8.540
            "journeys": { app, trip in await plan(app, trip); app.open(.journeys) },
            "journey": { app, trip in
                await plan(app, trip)
                app.open(.journeys)
                for _ in 0 ..< 60 where app.journeys.selected == nil { try? await Task.sleep(for: .milliseconds(250)) }
                if let j = app.journeys.selected { app.open(.journeyDetail(j.id)); app.detent = .large }
            },
        ].merging(ExploreScenes.all) { a, _ in a }
            .merging(ShellScenes.all) { a, _ in a }
            .merging(MapScenes.all) { a, _ in a }
            .merging(JourneyScenes.all) { a, _ in a }
            .merging(LiveScenes.all) { a, _ in a }
            .merging(SearchScenes.all) { a, _ in a }
            .merging(NowScenes.all) { a, _ in a }
            .merging(ARScenes.all) { a, _ in a }
            .merging(WorldScenes.all) { a, _ in a }
            .merging(OutdoorScenes.all) { a, _ in a }
            .merging(OutsideScenes.all) { a, _ in a }
            .merging(StationScenes.all) { a, _ in a }
            .merging(EngineScenes.all) { a, _ in a }

        static let all: [String: Run] = scenes.merging(settingsScenes) { a, _ in a }

        static func run(_ app: AppModel) async {
            guard let requested else { return }
            noteWhetherCovered()
            // (at another time, when more runs than now: `-- -santiago.at 2026-12-28T17:30`)
            if let at = UserDefaults.standard.string(forKey: "santiago.at")
                .flatMap(AppClock.parse) { AppClock.shared.start(at: at) }
            // as --lang says, whatever an earlier picture chose; one that is not the app's own has to be chosen
            app.settings.settings.language = Locale.preferredLanguages.first.flatMap(AppLanguage.of)
                .flatMap { $0.isOwn ? nil : $0.code }
            try? await Task.sleep(for: .milliseconds(700)) // the pages are up
            guard let scene = all[requested.name] else { print("no scene \(requested.name)"); return }
            if ShellScenes.all[requested.name] == nil, ![
                "world-open",
                "world-open-moving",
                "world-behind",
                "world-quiet"
            ].contains(requested.name) { app.page = .map } // (those of the shell choose their page)
            await scene(app, requested.argument)
            // (the sheet at its lowest, whatever is in it: `-- -santiago.low YES`)
            guard UserDefaults.standard.bool(forKey: "santiago.low") else { return }
            try? await Task.sleep(for: .seconds(1.5))
            app.detent = .peek
        }

        /// Keeps the file "covered" in the app's tmp while a question of the system lies over it (the app is not active then), for
        /// `dev.sh shot` to say so.
        private static func noteWhetherCovered() {
            let file = URL.temporaryDirectory.appending(path: "covered")
            func note(_ covered: Bool) {
                if covered { try? Data().write(to: file) } else { try? FileManager.default.removeItem(at: file) }
            }
            note(UIApplication.shared.applicationState != .active)
            for (name, covered) in [
                (UIApplication.willResignActiveNotification, true),
                (UIApplication.didBecomeActiveNotification, false)
            ] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in note(covered) }
            }
        }

        /// "from>to": coordinates or a name the engine finds; nothing: Bern to Zürich HB.
        static func plan(_ app: AppModel, _ trip: String) async {
            let ends = (trip.isEmpty ? "Bern>Zürich HB" : trip).split(separator: ">").map(String.init)
            if let a = ends.first, ends.count > 1 { app.from = await place(a, app) }
            if let b = ends.last { app.to = await place(b, app) }
            // ("Thun>Zürich HB+30>Baden": by what stands between, staying so many minutes)
            var vias: [JourneyVia] = []
            for v in ends.dropFirst().dropLast() {
                let parts = v.split(separator: "+").map(String.init)
                if let p = await place(parts[0], app) { vias.append(JourneyVia(
                    place: JourneyEnd(p),
                    stayS: (parts.count > 1 ? Int(parts[1]) ?? 0 : 0) * 60
                )) }
            }
            if !vias.isEmpty { app.journeys.via = .chain(vias) }
        }

        static func place(_ s: String, _ app: AppModel) async -> AppPlace? {
            let n = s.split(separator: ",").compactMap { Double($0) }
            if n.count == 2 { return AppPlace(name: s, coordinate: .init(latitude: n[0], longitude: n[1]), kind: .pin) }
            var r = Kante_V1_SearchRequest()
            r.q = s
            r.limit = 1
            var found: Kante_V1_Place?
            for _ in 0 ..< 4
                where found ==
                nil
            { // (an engine that is busy is asked again: a picture of an empty form shows nothing)
                found = try? await app.kante.search(r).results.first
                if found == nil { try? await Task.sleep(for: .seconds(1)) }
            }
            guard let p = found else { return nil }
            var place = AppPlace(
                id: p.id,
                name: p.name,
                coordinate: p.pos.coordinate,
                kind: p.kind == .station ? .stop : .poi,
                kanteID: p.id
            )
            // (found by its name, as in the search: such a trip may be asked of the server)
            place.isPublicStation = p.id.hasPrefix("st:")
            return place
        }
    }
#endif
