import SwiftUI

@main
struct SantiagoApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app: AppModel
    private let live: LiveServices
    @State private var search = SearchStore()

    init() {
        // (read beside the main thread; whoever needs one of them before waits for it)
        Task.detached(priority: .userInitiated) { _ = LineColors.bundled }
        Task.detached(priority: .userInitiated) { _ = Shelter.bundled }
        let app = AppModel()
        _app = State(initialValue: app)
        // (made here and not by a view: iOS may start the app in the background, for a button of the Live Activity)
        live = LiveServices(app: app)
        OutsideActions.open = { AppRouter.shared.open(.go($0)) }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                #if DEBUG
                .frame(maxWidth: Self.width)
                #endif
                .environment(app)
                .environment(app.settings)
                .environment(app.location)
                .environment(app.journeys)
                .outdoorStores(app)
                .environment(search) // (after the add-ons: they ask it for Home)
                .addonStores(app)
                .liveStores(live)
                .modifier(AppLanguageRoot(settings: app.settings))
                .onChange(of: app.settings.settings.haptics, initial: true) { Haptics.isOn = $1 }
                .background { WindowLook(appearance: app.settings.settings.appearance) }
                #if DEBUG
                .task { await DebugScene.run(app) }
                #endif
        }
    }

    #if DEBUG
    /// `-santiago.width 375`: as wide as the smallest iPhone, for a picture.
    private static let width = UserDefaults.standard.object(forKey: "santiago.width") == nil ? CGFloat.infinity : UserDefaults.standard.double(forKey: "santiago.width")
    #endif
}
