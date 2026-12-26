import CoreLocation
import SwiftUI

/// The map to all four edges, 3D included, always there; what stands over it is the shell's (App/Shell). Each feature
/// draws its own layer (Map/Layers/): the journey, the live vehicles, places and events, search pins (docs/map.md).
struct MapPage: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var live
    @Environment(TrackingStore.self) private var tracking
    @Environment(PlacesStore.self) private var places
    @Environment(EventsStore.self) private var events
    @Environment(Outdoors.self) private var outdoors
    @State private var sides = EdgeInsets()

    var body: some View {
        MapCanvas(map: app.map, isBehind: app.hasPage || app.showSettings)
            .overlay { if app.map.awaitsPictures { SatelliteSweep() } }
            .ignoresSafeArea()
            .background { MapTraveller() }
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { sides = $0 }
            .onChange(of: room, initial: true) { was, now in
                app.map.keepsMiddle = was.isHome && now.isHome
                if let insets = now.insets { app.map.insets = insets }
            }
            .onChange(of: app.searching ? 0 : max(app.sheetHeight, app.hasBar ? MapBar.space + app.screen.foot : 0), initial: true) { was, now in cover(now, moves: was != now) }
            .onChange(of: isCovered, initial: true) { _, now in app.map.isCovered = now }
            .onChange(of: isAway, initial: true) { _, now in app.map.isAway = now }
            .onChange(of: app.locationNeeds, initial: true) { _, needs in app.location.want(needs, for: "app") }
            .onChange(of: app.settings.settings.twoFingerTurn, initial: true) { _, on in app.map.turns = on }
            .onChange(of: app.settings.settings.buildings3d, initial: true) { _, on in app.map.hasHouses = on }
            // (not on the way: a trip goes through one tunnel after the other)
            .onChange(of: app.map.picturesMissed) { if !tracking.isTracking { app.journeys.say(String(localized: "The satellite view could not be loaded."), nil) } }
            .onAppear(perform: addLayers)
    }

    /// What the camera keeps clear of, as the web's (`fit` in home.ts, `mapPadding` in pill.ts): with the home sheet what that covers, else also room
    /// round what is shown. Pulled up over more than three fifths another sheet hides the map: it stays as it was.
    private var room: Room {
        let screen = app.screen, height = screen.size.height, isHome = app.isHomeOpen(search)
        guard height > 0 else { return Room(insets: nil, isHome: isHome) }
        // (the search takes the home sheet away, and its padding with it)
        let isBare = app.searching && app.inSheet == nil && app.panel == nil && search.list == nil
        guard !isHome, !isBare else {
            return Room(insets: UIEdgeInsets(top: 0, left: sides.leading, bottom: isBare ? 0 : app.sheetHeight, right: sides.trailing), isHome: true)
        }
        let foot = min(app.sheetHeight, height * 0.6), top = max(56, app.topBar) + 40
        return Room(insets: UIEdgeInsets(top: top, left: sides.leading, bottom: max(40, min(foot + 64, height - top - 76)), right: sides.trailing), isHome: false)
    }
    private struct Room: Equatable { var insets: UIEdgeInsets?, isHome: Bool }

    /// What the map writes at its foot goes along with the sheet.
    private func cover(_ height: CGFloat, moves: Bool) {
        guard moves else { return app.map.covered = height }
        let slide = UIViewPropertyAnimator(duration: WebCurve.sheetSlide.duration ?? 0.32, timingParameters: WebCurve.sheetSlide.timing())
        slide.addAnimations { app.map.covered = height }
        slide.startAnimation()
    }

    /// (while the sheet is pulled down again, the map behind it moves)
    private var isCovered: Bool { app.isCovered(search) || app.sheetHeight >= app.screen.size.height - app.screen.top - 80 }

    /// (not under a sheet: over its upper edge a strip of the map is seen)
    private var isAway: Bool { app.showAR || app.station3D != nil || outdoors.openMap != nil }

    private func addLayers() {
        guard app.map.layers.isEmpty else { return }
        app.map.page = { [app, search] in [app.path, search.list == nil, app.searching] as [AnyHashable] }
        search.attach(app)
        search.use(places)
        search.openLine = { [live, app] line in
            live.show(line: line)
            app.open(.line)
        }
        if let stops = app.stops as? StopStore { app.map.add(StopsMapLayer(app: app, store: stops)) }
        outdoors.addLayers(app)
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
            .task { for await facing in Observations({ [location = app.location] in location.heading.map { MapModel.Facing(degrees: $0, spread: location.headingSpread) } }) where isSeen { app.map.facing = facing } }
            .onChange(of: phase) { _, now in if now == .active { hand(app.location.location) } }
            .onChange(of: app.location.isAuthorized, initial: true) { _, may in
                app.map.showsUser = may
                if !may, app.location.location == nil { app.map.forgetPlace() }
            }
    }
}

/// The map view in SwiftUI.
struct MapCanvas: UIViewRepresentable {
    let map: MapModel
    /// A page lies over it.
    var isBehind = false

    func makeUIView(context: Context) -> MapCanvasView { map.hostView().view }
    func updateUIView(_ view: MapCanvasView, context: Context) { view.isBehind = isBehind }
}
