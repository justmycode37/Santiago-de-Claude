import CoreLocation
import SwiftUI

/// Lightweight CoreLocation wrapper updating `AppStore.userLocation` while the app is in use.
@MainActor
final class LocationCoordinator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let onUpdate: @MainActor (GeoPoint) -> Void

    init(onUpdate: @escaping @MainActor (GeoPoint) -> Void) {
        self.onUpdate = onUpdate
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 25
    }

    func requestIfNeeded() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
        default:
            break
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.manager.startUpdatingLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let point = GeoPoint(lat: last.coordinate.latitude, lon: last.coordinate.longitude)
        Task { @MainActor in
            self.onUpdate(point)
        }
    }
}

@main
struct SantiagoApp: App {
    @State private var store: AppStore
    @State private var locationCoordinator: LocationCoordinator?

    init() {
        let i18n = I18n.loadFromBundle(.main)
        let colors = LineColors.loadFromBundle(.main)
        _store = State(initialValue: AppStore(i18n: i18n, colors: colors))
    }

    private var preferredScheme: ColorScheme? {
        switch store.settings.theme {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .preferredColorScheme(preferredScheme)
                .task {
                    let coordinator = LocationCoordinator { point in
                        store.userLocation = point
                    }
                    locationCoordinator = coordinator
                    coordinator.requestIfNeeded()
                    await store.loadMeta()
                    store.startLivePolling()
                }
                .onOpenURL { url in
                    Task {
                        await store.handleIncomingURL(url)
                    }
                }
        }
    }
}
