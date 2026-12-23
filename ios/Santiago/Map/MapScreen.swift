import MapKit
import SwiftUI

/// The map under everything. Each feature draws its own layer (Map/Layers/): the journey, the live vehicles, places and
/// events, search pins (docs/map.md).
struct MapScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var live
    @Environment(TrackingStore.self) private var tracking
    @Environment(PlacesStore.self) private var places
    @Environment(EventsStore.self) private var events
    @State private var screen = Screen()
    /// How much of the map the followed journey's card covers from above.
    @State private var cardHeight: CGFloat = 0

    private nonisolated struct Screen: Equatable, Sendable { var height: CGFloat = 0, top: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0 }

    var body: some View {
        MapCanvas(map: app.map)
            .ignoresSafeArea()
            .onGeometryChange(for: Screen.self) {
                Screen(height: $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom, top: $0.safeAreaInsets.top,
                       leading: $0.safeAreaInsets.leading, trailing: $0.safeAreaInsets.trailing)
            } action: { screen = $0 }
            .overlay(alignment: .top) {
                VStack(alignment: .trailing, spacing: 10) {
                    if tracking.isTracking {
                        TrackingOverlay()
                            .frame(maxWidth: .infinity)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    MapControls()
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .animation(.snappy(duration: 0.35), value: tracking.isTracking)
            }
            .onChange(of: insets, initial: true) { _, now in if let now { app.map.insets = now } }
            .onChange(of: isCovered, initial: true) { _, now in app.map.isCovered = now }
            .onChange(of: app.location.location, initial: true) { _, fix in if let fix { app.map.located(fix.coordinate) } }
            .onChange(of: app.location.heading) { _, heading in app.map.facing = heading }
            .onChange(of: app.location.isAuthorized, initial: true) { _, may in app.map.showsUser = may }
            .onChange(of: app.settings.settings.buildings3d, initial: true) { _, on in app.map.buildings = on }
            .onChange(of: app.settings.settings.twoFingerTurn, initial: true) { _, on in app.map.turns = on }
            .onAppear(perform: addLayers)
    }

    /// What the sheet and the top of the screen cover. Pulled all the way up the sheet hides the map: it stays as it was.
    private var insets: UIEdgeInsets? {
        guard screen.height > 0 else { return nil }
        return UIEdgeInsets(top: screen.top + (tracking.isTracking ? cardHeight + 8 : 0), left: screen.leading, bottom: min(app.sheetHeight, screen.height * 0.5) + 4, right: screen.trailing)
    }

    /// (while the sheet is pulled down again, the map behind it moves)
    private var isCovered: Bool {
        app.showAR || app.showSettings || app.showOnboarding || (app.detent == .large && app.sheetHeight >= screen.height - screen.top - 24)
    }

    private func addLayers() {
        guard app.map.layers.isEmpty else { return }
        search.attach(app)
        search.use(places)
        search.openLine = { [live, app] line in
            live.show(line: line)
            app.open(.line)
        }
        if let stops = app.stops as? StopStore { app.map.add(StopsMapLayer(app: app, store: stops)) }
        app.map.add(JourneyMapLayer(app: app, tracking: tracking))
        app.map.add(PlacesMapLayer(app: app, places: places, events: events))
        app.map.add(VehicleLayer(source: live))
        app.map.add(SearchPinsLayer(store: search, map: app.map))
        Task { [live, stops = app.stops as? StopStore] in
            async let index = stops?.load()
            async let tunnels = RailTunnels.load()
            await live.know(index, tunnels)
        }
    }
}

/// The map view in SwiftUI.
struct MapCanvas: UIViewRepresentable {
    let map: MapModel

    func makeUIView(context: Context) -> MapCanvasView { map.hostView().view }
    func updateUIView(_ view: MapCanvasView, context: Context) {}
}
