import SwiftUI

@main
struct SantiagoApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    /// The stores. No other property here may read what is kept on the device: it may still be locked (`WhenUnlocked`).
    private let start: WhenUnlocked<AppParts>
    private let before: BeforeUnlock?

    init() {
        start = WhenUnlocked(FirstUnlock.own) { AppParts() }
        before = start.value == nil ? BeforeUnlock(start) : nil
        OutsideActions.open = { AppRouter.shared.open(.go($0)) }
    }

    var body: some Scene {
        WindowGroup {
            if let parts = start.value { content(parts.app, parts.live, parts.search) } else { BeforeUnlockScreen(start: start) }
        }
    }

    private func content(_ app: AppModel, _ live: LiveServices, _ search: SearchStore) -> some View {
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

    #if DEBUG
    /// `-santiago.width 375`: as wide as the smallest iPhone, for a picture.
    private static let width = UserDefaults.standard.object(forKey: "santiago.width") == nil ? CGFloat.infinity : UserDefaults.standard.double(forKey: "santiago.width")
    #endif
}
