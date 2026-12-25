#if DEBUG
import SwiftUI

/// Settings, the add-ons, the tour, the events and the fares for pictures (App/DebugScene.swift).
extension DebugScene {
    /// The stores the scenes fill (AddonStores puts them here).
    static var stores: (fares: FareStore, pace: WalkPace)?

    static let settingsScenes: [String: Run] = [
        // settings, settings:speed …
        "settings": { app, at in
            let sections: [String: SettingsPlace] = ["access": .access, "speed": .speed, "display": .display, "about": .about]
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
        // settings-credits, settings-credits:YOLOX
        "settings-credits": { app, name in app.openSettings(at: name.isEmpty ? .credits : .acknowledgement(name)) },
        "settings-transport": { app, _ in app.openSettings(at: .transport) },
        "settings-developer": { app, _ in app.settings.settings.devOptions = true; app.openSettings(at: .developer) },
        // each haptic after the other, to be read in the log (docs/design.md); haptics:off with the setting off
        "haptics": { app, how in
            app.settings.settings.haptics = how != "off"
            app.openSettings(at: .developer)
            try? await Task.sleep(for: .seconds(2))
            for h in Haptic.all { Haptics.play(h); try? await Task.sleep(for: .seconds(h.length + 0.4)) } // (never within the one before)
        },
        // the app on another day: test-clock:2027-06-01T08:00
        "test-clock": { _, at in AppClock.shared.start(at: AppClock.parse(at) ?? AppClock.now.addingTimeInterval(86400)) },
        "addons": { app, _ in app.openSettings(at: .addons) },
        "addon-detail": { app, id in app.openSettings(at: .addon(Addon(rawValue: id) ?? .events)) },
        "tour": { app, _ in app.wantsOnboarding = true },
        // tour-page:hello, or with a camera tour-page:hello/46.9483,7.4368,16.6,58,62; tour-page:guide/<second of its journey>
        "tour-page": { app, text in
            let parts = text.split(separator: "/").map(String.init), n = (parts.count > 1 ? parts[1] : "").split(separator: ",").compactMap { Double($0) }
            let page = TourPage.allCases.first { "\($0)" == parts.first } ?? .hello
            if n.count == 5 { TourStage.station = .init(center: .init(latitude: n[0], longitude: n[1]), zoom: n[2], pitch: n[3], heading: n[4]) }
            if page == .guide, let t = n.first { TourScreen.moment = t }
            TourScreen.firstPage = page
            if page == .guide { app.settings.settings.liveVehicles = false }
            if page == .search {
                await DebugScene.plan(app, "Bern>Zermatt")
                app.journeys.plan()
                for _ in 0..<60 where app.journeys.journeys.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            }
            app.wantsOnboarding = true
        },
        "tour-demo": { app, _ in OnboardingScreen.firstPage = .demo; app.wantsOnboarding = true },
        "tour-speed": { app, _ in OnboardingScreen.firstPage = .speed; app.wantsOnboarding = true },
        "tour-access": { app, _ in OnboardingScreen.firstPage = .access; app.wantsOnboarding = true },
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
