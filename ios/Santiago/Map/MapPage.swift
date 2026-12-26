import CoreLocation
import SwiftUI

/// The Map page: the map to all four edges, 3D included; what stands over it is the shell's (App/Shell) and `MapTopBar`. Each feature
/// draws its own layer (Map/Layers/): the journey, the live vehicles, places and events, search pins (docs/map.md).
struct MapPage: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var live
    @Environment(TrackingStore.self) private var tracking
    @Environment(PlacesStore.self) private var places
    @Environment(EventsStore.self) private var events
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.layoutDirection) private var direction
    @State private var screen = Screen()
    @State private var layerAttachTask: Task<Void, Never>?

    private nonisolated struct Screen: Equatable, Sendable { var height: CGFloat = 0, top: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0 }

    var body: some View {
        let _ = StartBench.mark("map_page_body_first")
        MapCanvas(map: app.map, isBehind: app.isBehind(.map))
            .ignoresSafeArea()
            .background { MapTraveller() }
            .overlay {
                VStack(spacing: 0) {
                    EdgeBlur(edge: .top, span: EdgeReach.top(safe: screen.top), isPhoto: app.map.style == .satellite)
                    Spacer(minLength: 0)
                    EdgeBlur(edge: .bottom, span: EdgeReach.foot(tabs: ShellSize.tabs, gap: ShellSize.gap, strip: app.stripHeight), isPhoto: app.map.style == .satellite)
                        .opacity(app.sheetIsUp(search) ? 0 : 1) // (the sheet has the foot of the screen)
                }
                .ignoresSafeArea()
            }
            .onGeometryChange(for: Screen.self) {
                Screen(height: $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom, top: $0.safeAreaInsets.top,
                       leading: $0.safeAreaInsets.leading, trailing: $0.safeAreaInsets.trailing)
            } action: { screen = $0 }
            .onChange(of: insets, initial: true) { _, now in if let now { app.map.insets = now } }
            .onChange(of: app.sheetHeight, initial: true) { _, now in app.map.covered = now }
            .onChange(of: isCovered, initial: true) { _, now in app.map.isCovered = now }
            .onChange(of: away, initial: true) { _, now in app.map.away = now }
            .onChange(of: app.map.in3D) { _, on in if MapModel.has3D { app.settings.settings.map3d = on } }
            .onChange(of: app.settings.settings.twoFingerTurn, initial: true) { _, on in app.map.turns = on }
            // (not on the way: a trip goes through one tunnel after the other)
            .onChange(of: app.map.picturesMissed) { if !tracking.isTracking { app.journeys.say(String(localized: "The satellite view could not be loaded."), nil) } }
            .onAppear(perform: addLayers)
            .onChange(of: app.page == .map) { _, on in if on { finishLayersNow() } }
    }

    /// What the sheet, or the strip and the tabs, and the top of the screen cover, with room above for the map's credit. Pulled all the way up the
    /// sheet hides the map: it stays as it was.
    private var insets: UIEdgeInsets? {
        guard screen.height > 0 else { return nil }
        let foot = app.sheetIsUp(search) ? min(app.sheetHeight, screen.height * 0.52) : ShellSize.tabs + ShellSize.gap + app.stripHeight
        // (under the trip's card the round buttons stand beside the way, not over its end)
        let buttons = app.showsTrip ? MapButtons.size + 16 : 0, isMirrored = direction == .rightToLeft
        return UIEdgeInsets(top: max(screen.top, app.topCard > 0 ? app.topCard + 8 : 0), left: screen.leading + (isMirrored ? buttons : 0),
                            bottom: foot + 16, right: screen.trailing + (isMirrored ? 0 : buttons))
    }

    /// (while the sheet is pulled down again, the map behind it moves)
    private var isCovered: Bool {
        app.page != .map || app.searching || app.menu.isOpen || app.showAR || app.station3D != nil || outdoors.openMap != nil || app.showSettings || app.showOnboarding || (app.detent == .large && app.sheetIsUp(search) && app.sheetHeight >= screen.height - screen.top - 24)
    }

    /// (not under a sheet: over its upper edge a strip of the map is seen)
    private var away: MapModel.Away { app.showAR || app.station3D != nil || outdoors.openMap != nil ? .under : app.page != .map ? .page : .no }

    private func addLayers() {
        guard app.map.layers.isEmpty else { return }
        if !app.map.prepareInSlices {
            attachFirstBatch()
            attachSecondBatch()
            loadStopsAndTunnels()
            return
        }
        // Slice layer attachment across run-loop turns so mounting MapPage never stacks on top of MapCanvasView.init.
        layerAttachTask?.cancel()
        layerAttachTask = Task {
            let calm = app.map.isAway
            if calm { try? await Task.sleep(for: .milliseconds(32)) } else { await Task.yield() }
            guard !Task.isCancelled else { return }
            attachFirstBatch()
            if app.map.isAway { try? await Task.sleep(for: .milliseconds(24)) } else { await Task.yield() }
            guard !Task.isCancelled else { return }
            attachSecondBatch()
            loadStopsAndTunnels()
            layerAttachTask = nil
        }
    }

    private func finishLayersNow() {
        guard layerAttachTask != nil else { return }
        layerAttachTask?.cancel()
        layerAttachTask = nil
        attachFirstBatch()
        attachSecondBatch()
        loadStopsAndTunnels()
    }

    private func attachFirstBatch() {
        guard !app.map.layers.contains(where: { $0 is JourneyMapLayer }) else { return }
        StartBench.span("map_add_layers") {
            search.attach(app)
            search.use(places)
            search.openLine = { [live, app] line in
                live.show(line: line)
                app.open(.line)
            }
            if let stops = app.stops as? StopStore { app.map.add(StopsMapLayer(app: app, store: stops)) }
            outdoors.addLayers(app)
            app.map.add(JourneyMapLayer(app: app, tracking: tracking))
        }
    }

    private func attachSecondBatch() {
        guard !app.map.layers.contains(where: { $0 is SearchPinsLayer }) else { return }
        StartBench.span("map_add_layers") {
            app.map.add(PlacesMapLayer(app: app, places: places, events: events))
            app.map.add(VehicleLayer(source: live))
            app.map.add(SearchPinsLayer(store: search, map: app.map))
        }
    }

    private func loadStopsAndTunnels() {
        Task { [live, stops = app.stops as? StopStore] in
            async let index = stops?.load()
            async let tunnels = StartBench.spanAsync("rail_tunnels_load") { await RailTunnels.load() }
            await live.know(index, tunnels)
        }
    }
}

/// Hands on to the map where the traveller is and faces. It listens: the compass and the GPS speak many times a second, and no view is made
/// again for them.
private struct MapTraveller: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase

    /// (in the background nobody sees it)
    private var isSeen: Bool { UIApplication.shared.applicationState != .background }

    private func hand(_ fix: CLLocation?) {
        if let fix { app.map.located(fix.coordinate, accuracy: fix.horizontalAccuracy, speed: fix.speed >= 0 ? fix.speed : nil) }
    }

    var body: some View {
        Color.clear
            .task { for await fix in Observations({ [location = app.location] in location.location }) where isSeen { hand(fix) } }
            .task { for await heading in Observations({ [location = app.location] in location.heading }) where isSeen { app.map.facing = heading } }
            .onChange(of: phase) { _, now in if now == .active { hand(app.location.location) } }
            .onChange(of: app.location.isAuthorized, initial: true) { _, may in
                app.map.showsUser = may
                if !may, app.location.location == nil { app.map.forgetPlace(); NearbyKept.forget() }
            }
    }
}

/// The map view in SwiftUI.
struct MapCanvas: UIViewRepresentable {
    let map: MapModel
    /// Another page is on show.
    var isBehind = false

    func makeUIView(context: Context) -> MapCanvasView { map.hostView().view }
    func updateUIView(_ view: MapCanvasView, context: Context) { view.isBehind = isBehind }
}
