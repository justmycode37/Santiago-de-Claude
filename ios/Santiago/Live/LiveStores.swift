import SwiftUI

/// Puts the live features' stores into the environment and keeps the vehicles in step with the camera, Settings and the app's
/// state. One line in SantiagoApp: `.liveStores(app)`.
struct LiveStores: ViewModifier {
    let app: AppModel
    @State private var vehicles: LiveVehiclesStore
    @State private var tracking: TrackingStore
    @State private var onboard: OnboardStore
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppModel) {
        self.app = app
        let clock = EngineClock()
        let vehicles = LiveVehiclesStore(app: app, clock: clock)
        _vehicles = State(initialValue: vehicles)
        _tracking = State(initialValue: TrackingStore(app: app, live: vehicles, clock: clock))
        _onboard = State(initialValue: OnboardStore(app: app))
    }

    /// What decides whether the vehicles are asked for again: where the map is, and whether Settings has them on.
    private struct Wanted: Equatable {
        var region: RegionKey?
        var on: Bool
    }

    private var wanted: Wanted {
        Wanted(region: app.map.region.map { RegionKey($0) }, on: app.settings.settings.liveVehicles)
    }

    func body(content: Content) -> some View {
        content
            .environment(vehicles)
            .environment(tracking)
            .environment(onboard)
            .onChange(of: wanted) { _, _ in vehicles.update() }
            // (.inactive is a call, a pulled-down centre or the app switcher: the vehicles go on; only the background stops them)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { vehicles.setActive(true) } else if phase == .background { vehicles.setActive(false) }
            }
            // (another time: the vehicles, the trip followed and the vehicle you are on were of the old one)
            .onChange(of: app.clockEra) { _, _ in
                tracking.stop()
                onboard.reset()
                vehicles.stop()
                vehicles.update()
            }
            .task { vehicles.update() }
    }
}

extension View {
    /// The live vehicles and live tracking stores (see `LiveStores`).
    func liveStores(_ app: AppModel) -> some View { modifier(LiveStores(app: app)) }
}
