import SwiftUI

@main
struct SantiagoApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(app.settings)
                .environment(app.location)
                .addonStores(app)
                .tint(Palette.accent)
                .preferredColorScheme(colorScheme)
        }
    }

    private var colorScheme: ColorScheme? {
        switch app.settings.settings.appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
