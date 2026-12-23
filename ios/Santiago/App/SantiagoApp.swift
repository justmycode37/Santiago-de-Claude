import SwiftUI

@main
struct SantiagoApp: App {
    @State private var app = AppModel()
    @State private var search = SearchStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                #if DEBUG
                .frame(maxWidth: Self.width)
                #endif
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
                .onChange(of: app.settings.settings.haptics, initial: true) { Haptics.isOn = $1 }
                #if DEBUG
                .task { await DebugScene.run(app) }
                #endif
        }
    }

    #if DEBUG
    /// `-santiago.width 375`: as wide as the smallest iPhone, for a picture.
    private static let width = UserDefaults.standard.object(forKey: "santiago.width") == nil ? CGFloat.infinity : UserDefaults.standard.double(forKey: "santiago.width")
    #endif

    private var colorScheme: ColorScheme? {
        switch app.settings.settings.appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
