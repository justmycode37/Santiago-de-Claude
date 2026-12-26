import SwiftUI

/// The sheet over the map: the home sheet while nothing else is open, else what is on top of `AppModel.path`, or the list of places
/// (`SearchStore.list`). Only one is there at a time; one that is closed slides away before it is gone.
struct SheetHost: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(JourneyStore.self) private var journeys
    @State private var nearby = NearbyDepartures()
    /// What is in the sheet, also while it goes.
    @State private var shown: Shown?
    @State private var list: PlaceList?
    /// How much of the screen the sheet covers.
    @State private var cover: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Shown: Equatable {
        /// nil: the list of places.
        var route: SheetRoute?
        var kind: SheetKind { route?.sheet ?? .place }
        /// Another family is another sheet, which comes up anew; within one only what is in it changes.
        var isTrip: Bool { if case .journey = kind { true } else { false } }
        /// What there is more of further up.
        var more: LocalizedStringKey { if isTrip { "Show more of the journey" } else if case .place = route { "Show more of the place" } else { "Show more of the list" } }
    }

    /// (it stays while a field at the top is typed in, under what is found: what was looked for goes with the first letter, `SearchStore.type`)
    private var wanted: Shown? {
        guard search.pickingOnMap == nil else { return nil }
        guard let route = app.inSheet else { return search.list == nil ? nil : Shown() }
        // (a trip without a destination has its card alone)
        return route == .journeys && app.to == nil && !journeys.isReadingLink ? nil : Shown(route: route)
    }
    private var isHome: Bool { app.isHomeOpen(search) && shown?.isTrip != true }

    var body: some View {
        @Bindable var app = app
        let panel = app.panel, isFree = wanted == nil && !isHome && panel == nil
        ZStack {
            if isHome {
                BottomSheet(kind: .home, space: space, detent: $app.homeDetent, more: "Show nearby departures", isOnTop: app.isLookedAt(nil, search),
                            onCover: { if isHome { covers($0) } }, onHigh: { app.isSheetHigh = $0 }, onPulled: app.map.sheetPulled) {
                    HomeSheet(nearby: nearby)
                }
                .transition(.identity)
            }
            if let shown {
                BottomSheet(kind: shown.kind, space: space, detent: $app.detent, isLeaving: wanted == nil, more: shown.more, isOnTop: app.isLookedAt(shown.route, search),
                            onCover: { if wanted != nil { covers($0) } }, onHigh: { app.isSheetHigh = $0 }, onGone: gone, onPulled: app.map.sheetPulled) { screens(shown) }
                    .id(shown.isTrip)
                    .transition(.identity)
                    // (it waits under what stands at the foot of the map)
                    .opacity(panel == nil ? 1 : 0)
                    .allowsHitTesting(panel == nil)
                    .accessibilityHidden(panel != nil)
            }
            ZStack(alignment: .bottom) {
                Color.clear.allowsHitTesting(false)
                if let panel { SheetDestination(route: panel).id(panel).transition(still ? .identity : .move(edge: .bottom)) }
            }
            .animation(WebCurve.spring.animation(0.3), value: panel)
        }
        .ignoresSafeArea()
        .onChange(of: wanted, initial: true) { _, now in
            if let now { shown = now }
        }
        // (a card on the map, or nothing at all: all of the map is free)
        .onChange(of: isFree, initial: true) { _, isFree in if isFree { app.sheetHeight = 0 } }
        .onChange(of: shown) { _, now in app.shown = now?.route }
        .onChange(of: panel == nil) { _, isGone in if isGone, !isFree { app.sheetHeight = cover } }
        .onChange(of: search.list, initial: true) { _, now in if let now { list = now } }
    }

    private func covers(_ height: CGFloat) {
        cover = height
        if app.panel == nil { app.sheetHeight = height }
    }

    private var space: SheetSpace {
        SheetSpace(screen: app.screen.size, safeTop: app.screen.top, safeBottom: app.screen.foot, topBar: app.topBar, topBarStart: app.screen.top + 12,
                   menu: app.hasBar ? 0 : app.screen.top + 12 + Fab.size, bar: app.hasBar ? MapBar.space : 0)
    }

    /// The list of places stays as it was under what is opened from it.
    private func screens(_ shown: Shown) -> some View {
        ZStack(alignment: .top) {
            if let list, shown.route == nil || search.list != nil {
                PlaceListView(list: list)
                    .sheetIsBehind(shown.route != nil)
                    .opacity(shown.route == nil ? 1 : 0)
                    .allowsHitTesting(shown.route == nil)
                    .accessibilityHidden(shown.route != nil)
            }
            if let route = shown.route { SheetDestination(route: route).id(route) }
        }
    }

    private func gone() {
        guard wanted == nil else { return }
        shown = nil
        list = search.list
    }
}

/// The pages over the map (Events, the stations in 3D): the first comes up over everything, what it opens is pushed on it.
struct PageHost: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let first = app.pages.first
        ZStack {
            if let first {
                NavigationStack(path: Binding { Array(app.pages.dropFirst()) } set: { app.pages = [first] + $0 }) {
                    SheetDestination(route: first)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { PageClose(label: "Close") { app.pages = [] } }.sharedBackgroundVisibility(.hidden) }
                        .navigationDestination(for: SheetRoute.self) { SheetDestination(route: $0) }
                        .swipesBack()
                }
                .background(Palette.spBg.ignoresSafeArea())
                .accessibilityAction(.escape) { app.back() }
                .transition(still ? .opacity : .move(edge: .bottom))
            }
            if app.showSettings || app.settingsPeek != nil {
                // (with the bottom bar it comes in from the side, over that much of the screen as the finger has gone)
                let peek = app.settingsPeek
                SettingsScreen()
                    .safeAreaPadding(.bottom, app.hasBar ? MapBar.space : 0)
                    .background(Palette.spBg.ignoresSafeArea())
                    .shadow(color: .black.opacity(app.hasBar ? 0.08 : 0), radius: 12, x: -6)
                    .offset(x: peek.map { (1 - $0) * app.screen.size.width } ?? 0)
                    .opacity(peek.map { min(1, $0 * 8) } ?? 1)
                    .allowsHitTesting(peek == nil)
                    .accessibilityHidden(peek != nil)
                    .accessibilityAction(.escape) { app.showSettings = false }
                    .transition(still ? .opacity : .move(edge: app.hasBar ? .trailing : .bottom))
                    .zIndex(1)
            }
            if let part = app.fareDialog { FareDialog(part).zIndex(2).transition(.identity) }
        }
        .animation(WebCurve.spring.animation(0.32), value: first == nil)
        .animation(WebCurve.spring.animation(app.hasBar ? 0.25 : 0.32), value: app.showSettings)
    }
}
