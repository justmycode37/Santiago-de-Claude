import CoreSpotlight
import SwiftUI
import WidgetKit

extension View {
    /// Opens what comes from outside, and tells the outside what it needs of the app (docs/outside.md).
    func outsideRoot() -> some View { modifier(OutsideRoot()) }
}

private struct OutsideRoot: ViewModifier {
    private let router = AppRouter.shared

    func body(content: Content) -> some View {
        content
            // (a GPX file is Outdoors' own: OutdoorStores)
            .onOpenURL { if let link = AppLink($0) { router.open(link) } }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { if let link = $0.webpageURL.flatMap(AppLink.init) { router.open(link) } }
            // (views of their own, so that the map and the sheet are not drawn again for what they read)
            .background { OutsideGate(router: router).accessibilityHidden(true) }
            .background { OutsideTeller().accessibilityHidden(true) }
    }
}

/// Lets what waits go once the app is ready for it, and fetches a place that was shared while the app was closed.
private struct OutsideGate: View {
    let router: AppRouter
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scene

    private struct Step: Equatable { var number: Int?; var isReady: Bool }

    var body: some View {
        Color.clear
            .onChange(of: Step(number: router.waiting?.number, isReady: router.isReady(app, search)), initial: true) { _, step in
                if step.isReady { router.go(app, search) }
            }
            .onChange(of: scene, initial: true) { _, phase in
                guard phase == .active, let s = OutsideStore.shared.takeWaiting(now: .now) else { return }
                router.open(.share(.init(title: s.title, text: s.text, url: s.url)))
            }
    }
}

/// Keeps the widgets, the controls, the icon's shortcuts, Siri and Spotlight in step with the saved places, the latest searches, the
/// language and the stop opened last.
private struct OutsideTeller: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @State private var isAttached = false

    private struct News: Equatable { var state: OutsideState; var icons: [IconShortcut] }

    private var news: News? {
        guard isAttached else { return nil }
        let state = OutsideState(words: .own, share: .own, engine: app.kante.baseURL?.absoluteString ?? "", places: search.saved.list.map { OutsidePlace($0) })
        return News(state: state, icons: IconShortcut.list(places: state.places, recent: RecentShortcut.list(history: search.history, saved: search.saved), words: state.words))
    }

    var body: some View {
        Color.clear
            .onAppear {
                search.attach(app) // (whether searches are remembered is known from then on)
                isAttached = true
            }
            .task(id: news) {
                guard let news else { return }
                UIApplication.shared.shortcutItems = news.icons.map(QuickActions.item)
                // (a language that is just being fetched comes in pieces)
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { await tell(news.state) }
            }
            .onChange(of: app.path.last) { _, route in
                guard case .departures(let place) = route, let stop = OutsideStop(place), OutsideStore.shared.lastStop != stop else { return }
                OutsideStore.shared.remember(stop)
                WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.departures)
            }
    }

    private func tell(_ state: OutsideState) async {
        let old = OutsideStore.shared.told
        guard OutsideStore.shared.tell(state) else { return }
        if old?.words != state.words || old?.engine != state.engine {
            WidgetCenter.shared.reloadAllTimelines()
            ControlCenter.shared.reloadAllControls()
        } else { WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.places) }
        guard old?.places != state.places else { return }
        SantiagoShortcuts.updateAppShortcutParameters()
        let index = CSSearchableIndex.default()
        try? await index.deleteAppEntities(ofType: SavedPlaceEntity.self)
        try? await index.indexAppEntities(state.places.map(SavedPlaceEntity.init))
    }
}

extension OutsidePlace {
    init(_ s: SavedPlace) {
        let role: Role = s.role == .home ? .home : s.role == .work ? .work : .star
        self.init(id: s.id, role: role, title: role == .star ? s.label : AppText.string(s.role.name), detail: s.detail, symbol: s.searchIcon.symbol)
    }
}

extension OutsideStop {
    /// The stop of a board; nil for one without a Swiss number, which a widget could not ask for.
    init?(_ place: AppPlace) {
        guard let n = PlatformPack.uic(place.kanteID ?? place.id), Self.isNumber(String(n)) else { return nil }
        self.init(uic: String(n), name: place.name)
        if stations.isEmpty { return nil }
    }
}
