import SwiftUI

@main
struct SantiagoApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    /// The stores. No other property here may read what is kept on the device: it may still be locked (`WhenUnlocked`).
    private let start: WhenUnlocked<AppParts>
    private let before: BeforeUnlock?

    init() {
        // (read beside the main thread; whoever needs them before waits for it)
        Task.detached(priority: .userInitiated) { _ = LineColors.bundled }
        // (the group's too: what the widgets have must not be written over either)
        start = WhenUnlocked(
            AllUnlocked([FirstUnlock.own] + [OutsideStore.shared.lock].compactMap(\.self)),
            isUnlocked: {
                let app = UIApplication.shared
                return !app.isProtectedDataAvailable ? false : app.applicationState == .active ? true : nil
            },
            make: { AppParts() }
        )
        before = start.value == nil ? BeforeUnlock(start) : nil
        if WatchLink.isShipped { WatchLink.shared.start() } // (iOS may have started the app for a message of the watch)
        OutsideActions.open = { AppRouter.shared.open(.go($0)) }
    }

    var body: some Scene {
        WindowGroup { StartView(start: start) { content($0.app, $0.live, $0.search, $0.lastWay, $0.now) } }
    }

    private func content(
        _ app: AppModel,
        _ live: LiveServices,
        _ search: SearchStore,
        _ lastWay: LastWayStore,
        _ now: NowHome
    ) -> some View {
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
            .environment(now)
            .addonStores(app)
            .liveStores(live)
            .lastWay(lastWay, app)
            .modifier(EngineInFront(app: app, search: search))
            .modifier(AppLanguageRoot(settings: app.settings))
            .onChange(of: app.settings.settings.haptics, initial: true) { Haptics.isOn = $1 }
            .background { WindowLook(appearance: app.settings.settings.appearance) }
        #if DEBUG
            .task { await DebugScene.run(app) }
        #endif
    }

    #if DEBUG
        /// `-santiago.width 375`: as wide as the smallest iPhone, for a picture.
        private static let width = UserDefaults.standard.object(forKey: "santiago.width") == nil ? CGFloat
            .infinity : UserDefaults.standard.double(forKey: "santiago.width")
    #endif
}

/// The app, or what stands in for it. (A view of its own: what it reads draws only this anew, not the whole scene.)
private struct StartView<Content: View>: View {
    let start: WhenUnlocked<AppParts>
    let content: (AppParts) -> Content

    var body: some View {
        if let parts = start.value { content(parts) } else { BeforeUnlockScreen(start: start) }
    }
}
