#if DEBUG
import SwiftUI

/// Settings, the add-ons, the tour, the events and the fares for pictures (App/DebugScene.swift).
extension DebugScene {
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
        "settings-transport": { app, _ in app.openSettings(at: .transport) },
        "settings-developer": { app, _ in app.settings.settings.devOptions = true; app.openSettings(at: .developer) },
        // the app on another day: test-clock:2027-06-01T08:00
        "test-clock": { _, at in AppClock.shared.start(at: AppClock.parse(at) ?? AppClock.now.addingTimeInterval(86400)) },
        "addons": { app, _ in app.openSettings(at: .addons) },
        "addon-detail": { app, id in app.openSettings(at: .addon(Addon(rawValue: id) ?? .events)) },
        "tour": { app, _ in app.wantsOnboarding = true },
        "tour-demo": { app, _ in OnboardingScreen.firstPage = .demo; app.wantsOnboarding = true },
        "tour-speed": { app, _ in OnboardingScreen.firstPage = .speed; app.wantsOnboarding = true },
        "tour-access": { app, _ in OnboardingScreen.firstPage = .access; app.wantsOnboarding = true },
        "events": { app, _ in app.open(.events); app.detent = .large },
        "event": { app, id in app.open(.event(id.isEmpty ? "witikon-language-cafe" : id)); app.detent = .large },
        "fares": { app, _ in app.openSettings(at: .fares) },
    ]
}
#endif
