#if DEBUG
import SwiftUI

/// Settings, the add-ons, the tour, the events and the fares for pictures (App/DebugScene.swift).
extension DebugScene {
    /// The stores the scenes fill (AddonStores puts them here).
    static var stores: (addons: Addons, fares: FareStore, pace: WalkPace)?

    static let settingsScenes: [String: Run] = [
        // settings, settings:speed …
        "settings": { app, at in
            stores?.pace.closeNotice() // (the last scene's stays, as it should)
            let sections: [String: SettingsPlace] = ["saved": .saved, "access": .access, "speed": .speed, "transport": .transport, "display": .display, "about": .about]
            if at == "saved" { SearchScenes.fill() }
            app.openSettings(at: sections[at])
        },
        // settings-language, settings-language:ar (switches to it once the page is up, as a tap does)
        "settings-language": { app, code in
            stores?.pace.closeNotice()
            app.openSettings(at: .language)
            guard !code.isEmpty else { return }
            try? await Task.sleep(for: .seconds(1))
            app.settings.settings.language = code
        },
        "settings-privacy": { app, _ in app.openSettings(at: .privacy) },
        // settings-credits, settings-credits:YOLOX
        "settings-credits": { app, name in app.openSettings(at: name.isEmpty ? .credits : .acknowledgement(name)) },
        "settings-developer": { app, _ in app.settings.settings.devOptions = true; app.openSettings(at: .developer) },
        "settings-draw-walk": { app, _ in app.openSettings(at: .drawWalk) },
        "settings-haptics": { app, _ in app.openSettings(at: .haptics) },
        // each haptic after the other, to be read in the log (docs/design.md); haptics:off with the setting off
        "haptics": { app, how in
            app.settings.settings.haptics = how != "off"
            app.openSettings(at: .haptics)
            try? await Task.sleep(for: .seconds(2))
            for h in Haptic.all { Haptics.play(h); try? await Task.sleep(for: .seconds(h.length + 0.4)) } // (never within the one before)
        },
        // the app on another day: test-clock:2027-06-01T08:00
        "test-clock": { _, at in AppClock.shared.start(at: AppClock.parse(at) ?? AppClock.now.addingTimeInterval(86400)) },
        // addons (none yet), addons:events (all of them, the page at this one), addons:layers (the map's layers open)
        "addons": { app, at in
            for a in Addon.allCases { if at.isEmpty { stores?.addons.remove(a) } else { stores?.addons.install(a) } }
            if at == "layers" { AddonsScreen.opensMapLayers = true }
            app.openSettings(at: at.isEmpty ? .addons : .addon(at == "layers" ? .places : Addon(rawValue: at) ?? .station3D))
        },
        "tour": { app, _ in app.showOnboarding = true },
        "tour-demo": { app, _ in OnboardingScreen.firstPage = .demo; app.showOnboarding = true },
        "tour-speed": { app, _ in OnboardingScreen.firstPage = .speed; app.showOnboarding = true },
        "tour-access": { app, _ in OnboardingScreen.firstPage = .access; app.showOnboarding = true },
        "events": { app, _ in app.openSettings(at: .events) },
        "event": { app, id in app.open(.event(id.isEmpty ? "witikon-language-cafe" : id)) },
        "language-courses": { app, _ in stores?.addons.install(.events); app.open(.languageCourses) },
        // fares, fares:trips (four weeks of dummy trips), fares:history, fares:profile
        "fares": { app, which in
            stores?.fares.setDummy(false)
            if !which.isEmpty { app.settings.settings.fareTracking = true; stores?.fares.setDummy(true) }
            app.openSettings(at: .addon(.fares))
            app.fareDialog = which == "history" ? .history : which == "profile" ? .profile : .suggestions
        },
        "pace-notice": { app, _ in stores?.pace.showSample(current: app.settings.settings.walkKmh) },
    ]
}
#endif
