import CoreLocation
import QuartzCore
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
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.colorScheme) private var colorScheme
    @State private var screen = Screen()
    @State private var mapMounted = PerfFlags.useOld
    @State private var frameTrigger: PostFrameTrigger?

    nonisolated struct Screen: Equatable, Sendable { var height: CGFloat = 0, top: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0 }

    var body: some View {
        Group {
            if mapMounted {
                MapCanvas(map: app.map)
            } else {
                Color(uiColor: MapStyle(dark: colorScheme == .dark, satellite: app.map.style == .satellite).ground)
            }
        }
        .ignoresSafeArea()
        .onGeometryChange(for: Screen.self) {
            Screen(height: $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom, top: $0.safeAreaInsets.top,
                   leading: $0.safeAreaInsets.leading, trailing: $0.safeAreaInsets.trailing)
        } action: { screen = $0 }
        .background { MapBindings(screen: screen) }
        .onAppear {
            attachSearch()
            if mapMounted {
                addMapLayers()
            } else {
                MapStyle.warm(MapStyle(dark: colorScheme == .dark, satellite: app.map.style == .satellite))
                // Wait for the first rendered display frame before instantiating MLNMapView and map layers.
                let trigger = PostFrameTrigger {
                    addMapLayers()
                    mapMounted = true
                    frameTrigger = nil
                }
                frameTrigger = trigger
                trigger.start()
            }
        }
    }

    private func attachSearch() {
        search.attach(app)
        search.use(places)
        search.openLine = { [live, app] line in
            live.show(line: line)
            app.open(.line)
        }
    }

    private func addMapLayers() {
        guard app.map.layers.isEmpty else { return }
        if let stops = app.stops as? StopStore { app.map.add(StopsMapLayer(app: app, store: stops)) }
        outdoors.addLayers(app)
        app.map.add(JourneyMapLayer(app: app, tracking: tracking))
        app.map.add(PlacesMapLayer(app: app, places: places, events: events))
        app.map.add(VehicleLayer(source: live))
        app.map.add(SearchPinsLayer(store: search, map: app.map))
        if PerfFlags.useOld {
            Task { [live, stops = app.stops as? StopStore] in
                async let index = stops?.load()
                async let tunnels = RailTunnels.load()
                await live.know(index, tunnels)
            }
        }
    }
}

/// Fires once on the second CADisplayLink tick (strictly after the first UI frame has committed).
private final class PostFrameTrigger: NSObject {
    private var link: CADisplayLink?
    private var ticks = 0
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    func start() {
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }
    @objc private func tick() {
        ticks += 1
        guard ticks >= 2 else { return }
        link?.invalidate()
        link = nil
        run()
    }
}

/// Keeps `MapModel` in sync with location, heading, sheet height and settings without re-evaluating `MapScreen` on every fix.
private struct MapBindings: View {
    let screen: MapScreen.Screen
    @Environment(AppModel.self) private var app

    var body: some View {
        Color.clear
            .onChange(of: insets, initial: true) { _, now in if let now { app.map.insets = now } }
            .onChange(of: app.sheetHeight, initial: true) { _, now in app.map.covered = now }
            .onChange(of: isCovered, initial: true) { _, now in app.map.isCovered = now }
            .onChange(of: app.location.location, initial: true) { _, fix in if let fix { app.map.located(fix.coordinate, accuracy: fix.horizontalAccuracy, speed: fix.speed >= 0 ? fix.speed : nil) } }
            .onChange(of: app.location.heading) { _, heading in app.map.facing = heading }
            .onChange(of: app.location.isAuthorized, initial: true) { _, may in app.map.showsUser = may }
            .onChange(of: app.settings.settings.map3d, initial: true) { _, on in app.map.in3D = on && MapModel.has3D }
            .onChange(of: app.map.in3D) { _, on in if MapModel.has3D { app.settings.settings.map3d = on } }
            .onChange(of: app.settings.settings.twoFingerTurn, initial: true) { _, on in app.map.turns = on }
    }

    /// What the sheet and the top of the screen cover, with room above the sheet for the map's credit. Pulled all the way up the
    /// sheet hides the map: it stays as it was.
    private var insets: UIEdgeInsets? {
        guard screen.height > 0 else { return nil }
        return UIEdgeInsets(top: max(screen.top, app.topCard > 0 ? app.topCard + 8 : 0), left: screen.leading, bottom: min(app.sheetHeight, screen.height * 0.52) + 16, right: screen.trailing)
    }

    /// (while the sheet is pulled down again, the map behind it moves)
    private var isCovered: Bool {
        app.showAR || app.showSettings || app.showOnboarding || (app.detent == .large && app.sheetHeight >= screen.height - screen.top - 24)
    }
}

/// The map view in SwiftUI.
struct MapCanvas: UIViewRepresentable {
    let map: MapModel

    func makeUIView(context: Context) -> MapCanvasView { map.hostView().view }
    func updateUIView(_ view: MapCanvasView, context: Context) {}
}
