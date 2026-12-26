import SwiftUI

/// What stands over the map at the top of the screen (index.html `#searchWrap`): the search bar or the trip's card, under it what is found, a
/// hint, or "Search this area"; under way the bar of the trip. With the home sheet the search bar is in that.
struct TopBar: View {
    /// `AppModel.isJourneyOnTop`, from where the menu has it too: both go and come back together.
    let isUnderSheet: Bool
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(\.accessibilityReduceMotion) private var still

    enum Shown { case nothing, form, trip, ride }
    /// Where each of them ends on the screen.
    @State private var ends: [Shown: CGFloat] = [:]
    private var shown: Shown {
        if app.askingLocation || app.isHomeOpen(search), !tracking.isTracking { return .nothing }
        if app.searching || app.editsVia { return .form }
        if app.isGuiding(tracking) { return app.detent == .full ? .trip : .nothing }
        // (the trip under way is a tap away from everywhere but where another one is planned)
        return tracking.isTracking && !app.showsPlanner ? .trip : .form
    }
    /// The vehicle the map goes along with has its card there, and the trip's, or its bar, makes way. A journey or the guide pulled all the way up
    /// lies over that card.
    private var ride: LiveVehiclesStore.FollowedRide? { app.searching || app.editsVia || isUnderSheet || app.isGuiding(tracking) && app.detent == .full ? nil : vehicles.ride }

    var body: some View {
        VStack(spacing: 8) {
            LocationCard()
            switch shown {
            case .nothing, .ride: EmptyView()
            case .form where ride != nil, .trip where ride != nil: EmptyView()
            case .form:
                TripForm()
                    .modifier(EndsAt(.form, $ends))
                    .padding(.trailing, app.searching || app.hasBar && !app.isTripOpen ? 0 : Fab.size + 12)
                    .opacity(isUnderSheet ? 0 : 1)
                    .animation(.easeOut(duration: 0.15), value: isUnderSheet)
                    .allowsHitTesting(!isUnderSheet)
                    .accessibilityHidden(isUnderSheet)
            case .trip: TripPill().modifier(EndsAt(.trip, $ends)).padding(.top, -2).transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if let ride {
                FollowCard(ride: ride)
                    .modifier(EndsAt(.ride, $ends))
                    .padding(.trailing, Fab.size + 12)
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
        // (the map goes along with a ride of a journey as long as that is there)
        .onChange(of: app.showsTrip || tracking.isTracking) { _, hasJourney in if !hasJourney, vehicles.ride != nil { vehicles.stopFollowing() } }
        .animation(WebCurve.spring.animation(0.2), value: app.searching)
        .animation(WebCurve.spring.animation(0.32), value: shown)
        // (the sheet stops below it)
        .onChange(of: ends[ride == nil ? shown : .ride] ?? 0, initial: true) { _, end in app.topBar = end }
        .modifier(TripAsks())
    }

    private struct EndsAt: ViewModifier {
        let shown: Shown
        @Binding var ends: [Shown: CGFloat]
        init(_ shown: Shown, _ ends: Binding<[Shown: CGFloat]>) { (self.shown, _ends) = (shown, ends) }
        func body(content: Content) -> some View { content.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { ends[shown] = $0 } }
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
    func isHomeOpen(_ search: SearchStore) -> Bool { inSheet == nil && panel == nil && mapCard?.isPinMenu != false && !showsCourses && !searching && search.list == nil && search.finding == nil && search.pickingOnMap == nil && !askingLocation }
    /// A single journey pulled all the way up lies over the trip's card (`sheet-over-search`) and the menu.
    var isJourneyOnTop: Bool { !searching && detent == .full && inSheet?.isJourney == true }
    /// The guide of the trip under way is what the sheet shows.
    func isGuiding(_ tracking: TrackingStore) -> Bool { if case .tracking = inSheet { tracking.isTracking } else { false } }
}
