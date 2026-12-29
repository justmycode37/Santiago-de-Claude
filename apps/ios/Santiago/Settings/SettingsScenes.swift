#if DEBUG
    import SwiftUI

    /// Settings, the add-ons, the tour, the events and the fares for pictures (App/DebugScene.swift).
    extension DebugScene {
        /// The stores the scenes fill (AddonStores puts them here).
        static var stores: (fares: FareStore, pace: WalkPace)?

        static let settingsScenes: [String: Run] = [
            // settings, settings:speed …
            "settings": { app, at in
                let sections: [String: SettingsPlace] = [
                    "access": .access,
                    "speed": .speed,
                    "display": .display,
                    "about": .about
                ]
                app.openSettings(at: sections[at])
            },
            // settings-language, settings-language:ar (switches to it once the page is up, as a tap does)
            "settings-language": { app, code in
                app.openSettings(at: .language)
                guard !code.isEmpty else { return }
                try? await Task.sleep(for: .seconds(1))
                app.settings.settings.language = code
            },
            "settings-privacy": { app, _ in app.openSettings(at: .privacy) },
            // ride-recording; ride-recording:on: one runs, and the map is there with its chip
            "ride-recording": { app, how in
                guard how != "on" else { return RideRecorder.shared.start() }
                app.openSettings(at: .rideRecording)
            },
            // settings-credits, settings-credits:YOLOX
            "settings-credits": { app, name in app.openSettings(at: name.isEmpty ? .credits : .acknowledgement(name)) },
            "settings-transport": { app, _ in app.openSettings(at: .transport) },
            "settings-developer": { app, _ in
                app.settings.settings.devOptions = true; app.openSettings(at: .developer)
            },
            // each haptic after the other, to be read in the log (docs/design.md); haptics:off with the setting off
            "haptics": { app, how in
                app.settings.settings.haptics = how != "off"
                app.openSettings(at: .developer)
                try? await Task.sleep(for: .seconds(2))
                for h in Haptic
                    .all
                {
                    Haptics.play(h); try? await Task
                        .sleep(for: .seconds(h.length + 0.4))
                } // (never within the one before)
            },
            // the app on another day: test-clock:2027-06-01T08:00
            "test-clock": { _, at in
                AppClock.shared.start(at: AppClock.parse(at) ?? AppClock.now.addingTimeInterval(86400))
            },
            "addons": { app, _ in app.openSettings(at: .addons) },
            "addon-detail": { app, id in app.openSettings(at: .addon(Addon(rawValue: id) ?? .events)) },
            "tour": { app, _ in app.wantsOnboarding = true },
            // tour-page:places; tour-page:hello/3.5, tour-page:walk/4: that second of the film there; tour-page:ride/3/done, tour-page:search/done: what the page does by itself is done; tour-page:places/home/Kramgasse 49: the search for home, with that typed
            "tour-page": { app, text in
                let parts = text.split(separator: "/").map(String.init)
                TourScreen.firstPage = parts.first.flatMap(TourPage.init) ?? .hello
                (TourScreen.moment, TourScreen.isDone) = (
                    parts.count > 1 ? Double(parts[1]) : nil,
                    parts.last == "done"
                )
                if parts.count > 1,
                   let role = SavedRole(rawValue: parts[1])
                { (TourPlaces.picks, JourneyScenes.sheet) = (
                    role,
                    .pick(.to, parts.count > 2 ? parts[2] : "")
                ) }
                app.wantsOnboarding = true
            },
            // all of it, one page after the other, as a hand would go through it: for a recording
            "tour-play": { app, _ in TourScreen.plays = true; app.wantsOnboarding = true },
            // the same, with what the frames took and the memory of each page, beside the map's own (picture after 110 s); tour-meter:first without the map before it, as on the very first start (after 75 s); tour-meter:search only "Say where to.", come to twice (after 25 s)
            "tour-meter": { app, how in
                await TourMeter.run(app, isFirst: how == "first", isSearchOnly: how == "search")
            },
            "events": { app, _ in app.open(.events); app.detent = .large },
            "event": { app, id in app.open(.event(id.isEmpty ? "witikon-language-cafe" : id)); app.detent = .large },
            "language-courses": { app, _ in app.open(.languageCourses); app.detent = .large },
            // fares, fares:trips (four weeks of dummy trips), fares:history, fares:profile
            "fares": { app, which in
                stores?.fares.setDummy(false)
                if !which.isEmpty { app.settings.settings.fareTracking = true; stores?.fares.setDummy(true) }
                app.openSettings(at: which == "history" ? .tripHistory : which == "profile" ? .travelProfile : .fares)
            },
            "pace-notice": { app, _ in stores?.pace.showSample(current: app.settings.settings.walkKmh) },
        ]
    }
#endif
