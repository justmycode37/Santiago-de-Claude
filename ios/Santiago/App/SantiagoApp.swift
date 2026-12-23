import SwiftUI

@main
struct SantiagoApp: App {
    @State private var app: AppModel
    private let live: LiveServices
    @State private var search = SearchStore()

    init() {
        #if DEBUG
        PerfMeter.appInitStart()
        #endif
        let app = AppModel()
        _app = State(initialValue: app)
        // (made here and not by a view: iOS may start the app in the background, for a button of the Live Activity)
        live = LiveServices(app: app)
        if !PerfFlags.useOld {
            let kante = app.kante
            Task.detached(priority: .utility) { _ = await kante.ready() }
        }
        #if DEBUG
        PerfMeter.appInitEnd()
        #endif
    }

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
                .liveStores(live)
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
