import SwiftUI

@main
struct SantiagoApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app = AppModel()
    @State private var search = SearchStore()

    init() { OutsideActions.open = { AppRouter.shared.open(.go($0)) } }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(app.settings)
                .environment(app.location)
                .environment(search)
                .environment(app.journeys)
                .outdoorStores(app)
                .addonStores(app)
                .liveStores(app)
                .modifier(AppLanguageRoot(settings: app.settings))
                .preferredColorScheme(colorScheme)
                #if DEBUG
                .task { await DebugScene.run(app) }
                #endif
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
