import SwiftUI

/// What stands over the map at the top of the screen (index.html `#searchWrap`): the search bar or the trip's card, under it what is found, a
/// hint, or "Search this area"; under way the bar of the trip. With the home sheet the search bar is in that.
struct TopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(\.accessibilityReduceMotion) private var still

    enum Shown { case nothing, form, trip }
    private var shown: Shown {
        if app.askingLocation || app.isHomeOpen(search), !tracking.isTracking { return .nothing }
        if app.searching || app.editsVia { return .form }
        if app.isGuiding(tracking) { return app.detent == .full ? .trip : .nothing }
        // (the trip under way is a tap away from everywhere)
        return tracking.isTracking ? .trip : .form
    }
    /// The vehicle the map goes along with has its card there, and the trip's makes way.
    private var ride: LiveVehiclesStore.FollowedRide? { app.searching || app.editsVia ? nil : vehicles.ride }
    /// A single journey pulled all the way up lies over the card (`sheet-over-search`).
    private var isUnderSheet: Bool { if case .journeyDetail = app.inSheet { app.detent == .full && !app.searching } else { false } }

    var body: some View {
        VStack(spacing: 8) {
            LocationCard()
            switch shown {
            case .nothing: EmptyView()
            case .form where ride != nil: EmptyView()
            case .form:
                TripForm()
                    .modifier(EndsAt())
                    .padding(.trailing, app.searching || app.hasBar && !app.isTripOpen ? 0 : Fab.size + 12)
                    .opacity(isUnderSheet ? 0 : 1)
                    .animation(.easeOut(duration: 0.15), value: isUnderSheet)
                    .allowsHitTesting(!isUnderSheet)
                    .accessibilityHidden(isUnderSheet)
            case .trip: TripPill().modifier(EndsAt(isLast: ride == nil)).padding(.top, -2).transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if let ride {
                FollowCard(ride: ride)
                    .modifier(EndsAt())
                    .padding(.trailing, Fab.size + 12)
                    .onDisappear { if shown == .nothing { app.topBar = 0 } }
                    .transition(.opacity)
            }
            if app.searching {
                // (above the tick on the keyboard)
                SearchContent().padding(.bottom, 34).transition(.opacity)
            } else {
                Group {
                    if let pick = search.pickingOnMap { MapPickHint(pick: pick) }
                    SearchAreaButton()
                }
                .padding(.trailing, Fab.size + 12)
                TripQuestions()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // (a tap elsewhere: the stop stays as it is)
        .background { if app.editsVia { Color.clear.contentShape(Rectangle()).onTapGesture { app.editsVia = false }.accessibilityHidden(true) } }
        .onChange(of: app.inSheet) { _, _ in app.editsVia = false }
        .animation(WebCurve.spring.animation(0.2), value: app.searching)
        .animation(WebCurve.spring.animation(0.32), value: shown)
        .onChange(of: shown, initial: true) { _, now in if now == .nothing { app.topBar = 0 } }
        .modifier(TripAsks())
    }

    /// Says where what is at the top ends: the sheet stops below it.
    private struct EndsAt: ViewModifier {
        var isLast = true
        @Environment(AppModel.self) private var app
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGFloat?.self) { [isLast] in isLast ? $0.frame(in: .global).maxY : nil } action: { if let end = $0 { app.topBar = end } }
        }
    }
}

/// What the trip's card asks for by itself: a start to get on a friend's trip from, and the journeys again once Settings are changed.
private struct TripAsks: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search
    /// The settings when Settings was opened.
    @State private var before: JourneyStore.PlanSettings?

    func body(content: Content) -> some View {
        content
            // (asked again once the network is back or the engine answers, while it has not said)
            .task(id: "\(store.isOnline)|\(store.answers)") { await store.askFeatures() }
            .onChange(of: store.join?.needsStart == true, initial: true) { was, asks in
                if asks { if store.asksForStart() { search.begin(.from) } } else if was, app.searching, search.field == .from { search.leaveSearch() }
            }
            .onChange(of: app.showSettings) { _, shown in
                if shown { before = app.isTripOpen ? store.planSettings : nil } else if let was = before {
                    before = nil
                    if was != store.planSettings, app.to != nil { app.planTripAgain() }
                }
            }
    }
}

extension AppModel {
    /// The home sheet is up: nothing else is in the sheet or stands on the map, and nothing is typed or picked.
    func isHomeOpen(_ search: SearchStore) -> Bool { inSheet == nil && panel == nil && mapCard?.isPinMenu != false && !showsCourses && !searching && search.list == nil && search.pickingOnMap == nil && !askingLocation }
    /// The guide of the trip under way is what the sheet shows.
    func isGuiding(_ tracking: TrackingStore) -> Bool { if case .tracking = inSheet { tracking.isTracking } else { false } }
}
