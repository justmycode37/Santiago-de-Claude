import CoreSpotlight
import SwiftUI
import WidgetKit

extension View {
    /// Opens what comes from outside, and tells the outside what it needs of the app (docs/outside.md).
    func outsideRoot() -> some View {
        modifier(OutsideRoot())
    }
}

private struct OutsideRoot: ViewModifier {
    private let router = AppRouter.shared

    func body(content: Content) -> some View {
        content
            // (a GPX file is Outdoors' own: OutdoorStores)
            .onOpenURL { if let link = AppLink($0) { router.open(link) } }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) {
                if let link = $0.webpageURL.flatMap(AppLink.init) { router.open(link) }
            }
            // (views of their own, so that the map and the sheet are not drawn again for what they read)
            .background { OutsideGate(router: router).accessibilityHidden(true) }
            .background { OutsideTeller().accessibilityHidden(true) }
            .background { HistoryOff().accessibilityHidden(true) }
    }
}

/// Lets what waits go once the app is ready for it, and fetches a place that was shared while the app was closed.
private struct OutsideGate: View {
    let router: AppRouter
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.scenePhase) private var scene

    private struct Step: Equatable { var number: Int?; var isReady: Bool }
    private struct Pages: Equatable { var on: [String: Bool]; var path: [SheetRoute] }

    var body: some View {
        Color.clear
            .onChange(of: Step(number: router.waiting?.number, isReady: router.isReady(app, search)),
                      initial: true)
            { _, step in
                if step.isReady { router.go(app, search, addons, outdoors) }
            }
            // (read only while a link waits for its add-on)
            .onChange(of: router.forAddon == nil ? nil : Pages(on: addons.on, path: app.path)) { _, _ in
                router.addonsChanged(
                    app,
                    addons
                )
            }
            .onChange(of: scene, initial: true) { _, phase in
                // (a link that is on its way is newer than a place that waits)
                guard phase == .active, router.waiting == nil,
                      let s = OutsideStore.shared.takeWaiting(now: .now) else { return }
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
    @Environment(\.scenePhase) private var scene

    /// (the day of a journey is written in the app's language)
    private struct Journeys: Equatable { var saved: [SavedJourney]; var language: String }

    private struct News: Equatable { var state: OutsideState; var icons: [IconShortcut] }

    private var news: News? {
        guard isAttached else { return nil }
        let state = OutsideState(
            words: .own,
            share: .own,
            places: search.saved.list.map { OutsidePlace($0) },
            isRightToLeft: AppText.language.isRightToLeft
        )
        return News(
            state: state,
            icons: IconShortcut.list(
                places: state.places,
                recent: RecentShortcut.list(history: search.history, saved: search.saved),
                words: state.words
            )
        )
    }

    var body: some View {
        Color.clear
            .onAppear {
                search.attach(app) // (whether searches are remembered is known from then on)
                isAttached = true
            }
            .task(id: scene == .active && app.engine.stand == .ready) {
                guard scene == .active, app.engine.stand == .ready else { return }
                await refreshWidgets()
            }
            .task(id: news) {
                guard let news else { return }
                UIApplication.shared.shortcutItems = news.icons.map(QuickActions.item)
                // (a language that is just being fetched comes in pieces)
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                tell(news.state)
                await index(news.state.places)
            }
            .onChange(
                of: Journeys(saved: app.journeys.saved.list(now: AppClock.now), language: AppText.language.code),
                initial: true
            ) { _, j in OutsideJourneys.shared.tell(saved: j.saved) }
            .onChange(of: app.path.last) { _, route in
                guard let stop = route.flatMap(OutsideStop.init(opened:)),
                      OutsideStore.shared.lastStop != stop else { return }
                let isRemembered = search.history.isOn()
                Task {
                    if !isRemembered { guard await OutsideMemory.isNeeded() else { return } }
                    OutsideStore.shared.remember(stop)
                    WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.departures)
                }
            }
            .onChange(of: app.settings.settings.searchHistory, initial: true) { _, isOn in
                if !isOn { Task { if await !OutsideMemory.isNeeded() { OutsideMemory.clear() } } }
            }
    }

    /// The extension cannot host the timetable. It renders snapshots updated here
    /// while the app is active, and keeps their original timestamps between visits.
    private func refreshWidgets() async {
        let store = OutsideStore.shared, client = app.kante
        while !Task.isCancelled, store.isOpen {
            let widgets = (try? await WidgetCenter.shared.currentConfigurations()) ?? []
            if widgets.contains(where: { $0.kind == OutsideKind.departures }) {
                var changed = false
                for stop in store.widgetStops {
                    guard let old = store.board(of: stop.uic) else { continue }
                    let now = Date.now.addingTimeInterval(store.clockError)
                    if let at = old.at, now.timeIntervalSince(at) < 60 { continue }
                    let answer = await OutsideBoard.load(stop, client: client)
                    guard !Task.isCancelled, store.board(of: stop.uic) == old else { continue }
                    store.keep(old.after(answer, now: now), of: stop.uic)
                    changed = true
                }
                if changed { WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.departures) }
            }
            if widgets.contains(where: { $0.kind == OutsideKind.nextTrip }) {
                let now = Date.now.timeIntervalSince1970 + store.clockError
                let heard = store.heard
                let updated = await OutsideTrip.ask(store, now: now) { key in
                    do { return try await client.cachedTrip(.with { $0.id = key }) }
                    catch let e as KanteError where e.code == KanteError.notFound { return nil }
                }
                if heard != updated { WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.nextTrip) }
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func tell(_ state: OutsideState) {
        let old = OutsideStore.shared.told
        guard OutsideStore.shared.tell(state) else { return }
        // (Home is somewhere else now: when to leave for where it was says nothing)
        let isSame = { (id: String) in
            old?.places.first { $0.id == id }?.detail == state.places.first { $0.id == id }?.detail
        }
        if old != nil { OutsideStore.shared.tell(ways: OutsideStore.shared.ways.filter { isSame($0.key) }) }
        if old?.words != state.words || old?.isRightToLeft != state.isRightToLeft {
            WidgetCenter.shared.reloadAllTimelines()
            ControlCenter.shared.reloadAllControls()
        } else { WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.places) }
        if old?.places != state.places { SantiagoShortcuts.updateAppShortcutParameters() }
    }

    /// Spotlight's list of the saved places, readable only while the iPhone is unlocked. What failed is tried again at the next start.
    private func index(_ places: [OutsidePlace]) async {
        let store = OutsideStore.shared, before = store.indexed
        guard before != places else { return }
        do {
            // (the first builds had them in the open index)
            if before == nil { try await CSSearchableIndex.default().deleteAppEntities(ofType: SavedPlaceEntity.self) }
            let index = CSSearchableIndex(name: "places", protectionClass: .complete)
            try await index.deleteAppEntities(ofType: SavedPlaceEntity.self)
            if !places.isEmpty { try await index.indexAppEntities(places.map(SavedPlaceEntity.init)) }
            store.index(places)
        } catch {}
    }
}

/// The stop opened last and the boards the widgets have tell where you were, as the search history does.
enum OutsideMemory {
    /// A departures widget is placed: without a stop of its own it shows the one opened last. (Which has one iOS does not tell the app.)
    static func isNeeded() async -> Bool {
        (try? await WidgetCenter.shared.currentConfigurations())?
            .contains { $0.kind == OutsideKind.departures } ?? false
    }

    static func clear() {
        OutsideStore.shared.forgetStops()
        WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.departures)
    }
}

extension OutsidePlace {
    init(_ s: SavedPlace) {
        let role: Role = s.role == .home ? .home : s.role == .work ? .work : .star
        self.init(
            id: role == .star ? s.id : role.rawValue,
            role: role,
            title: role == .star ? s.label : AppText.string(s.role.name),
            detail: s.detail,
            symbol: s.searchIcon.symbol
        )
    }
}

extension OutsideStop {
    /// The stop of a board; nil for one without a Swiss number, which a widget could not ask for.
    init?(_ place: AppPlace) {
        guard let n = PlatformPack.uic(place.kanteID ?? place.id), Self.isNumber(String(n)) else { return nil }
        self.init(uic: String(n), name: place.name)
        if stations.isEmpty { return nil }
    }
    /// The one whose board was opened. Only an explicit selection is eligible for a widget snapshot.
    init?(opened route: SheetRoute) {
        guard case .departures(let place) = route, !place.isNearest else { return nil }
        self.init(place)
    }
}
