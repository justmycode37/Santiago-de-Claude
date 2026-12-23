import MapKit
import Observation
import SwiftUI

/// What the bottom sheet shows. Each feature adds its own screens as cases and the view for them in
/// `SheetDestination` (App/SheetDestination.swift).
enum SheetRoute: Hashable {
    case place(AppPlace)
    case journeys
    case journeyDetail(String)
    case tracking(String)
    case departures(AppPlace)
    case events
    /// The community events that teach a language (the search's "Language courses").
    case languageCourses
    case event(String)
    case station3D(String)
    /// The 3D view of a station with a walk (and the train) from a journey.
    case station3DWalk(Station3DRequest)
    case addons
    /// A live vehicle's card (`tripID|serviceDate`).
    case vehicle(String)
}

/// The app's shared state: the sheet's navigation, the map's camera, the trip's two ends and the services every
/// feature uses. Feature state (search results, journeys, live vehicles …) lives in each feature's own store,
/// which is put into the environment in SantiagoApp.
@Observable
final class AppModel {
    let settings: SettingsStore
    let location: LocationService
    let kante: KanteClient

    /// The journeys planned from `origin` to `to` (Journey/JourneyStore.swift).
    @ObservationIgnored private(set) lazy var journeys = JourneyStore(app: self)

    /// The sheet's navigation stack (Apple Maps style: the map stays, the sheet changes).
    var path: [SheetRoute] = []
    /// How far the sheet is pulled up.
    var detent: PresentationDetent = .half
    /// How much of the screen the sheet covers from below, in points; the map keeps clear of it.
    var sheetHeight: CGFloat = 0
    /// Search has the sheet: the field is being typed in, or its list is open.
    var searching = false
    /// The stops of the timetable by place (Map/), once they are loaded.
    var stops: StopDirectory?
    /// Full-screen pages over the map.
    var showSettings = false
    /// Where Settings opens; nil at its top.
    var settingsPlace: SettingsPlace?
    var showOnboarding = false
    /// Asks for the tour (from Settings): the bottom sheet goes down first and the tour opens once it has gone, so the two
    /// presentations never overlap.
    var wantsOnboarding = false
    var showAR = false
    /// The journey the AR camera guides through (set before `showAR`); nil opens it in Scan mode.
    var arContext: ARGuidanceContext?

    /// The map's camera.
    var camera: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4474), // Bern
        span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06)))
    /// What the map shows right now (updated as the traveller pans), for searches "near here".
    var visibleRegion: MKCoordinateRegion?

    /// The trip's two ends; nil `from` = my location.
    var from: AppPlace?
    var to: AppPlace?

    init(settings: SettingsStore = SettingsStore(), location: LocationService = LocationService(), kante: KanteClient = .shared) {
        self.settings = settings
        self.location = location
        self.kante = kante
    }

    /// Where searches and plans count as "here": the traveller's position, else the map's centre.
    var here: CLLocationCoordinate2D {
        location.location?.coordinate ?? visibleRegion?.center ?? CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4474)
    }

    /// The trip's start as a place: the chosen one, else the current position.
    var origin: AppPlace? {
        if let from { return from }
        if let c = location.location?.coordinate { return .currentLocation(c) }
        return nil
    }

    func open(_ route: SheetRoute) {
        path.append(route)
        if detent == .peek { detent = .half }
        searching = false
    }

    func popToRoot() { path.removeAll() }

    func openSettings(at place: SettingsPlace? = nil) {
        settingsPlace = place
        showSettings = true
    }

    /// Move the map to a place.
    func focus(_ c: CLLocationCoordinate2D, span: Double = 0.01) {
        withAnimation {
            camera = .region(MKCoordinateRegion(center: c, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)))
        }
    }

    /// The first start's card about the location is up (Onboarding/LocationCard.swift).
    var askingLocation = false

    /// The app is on the screen. The very first time it asks for the location with a card of its own.
    func started() {
        if location.isAuthorized {
            location.start()
        } else if location.authorization == .notDetermined, !UserDefaults.standard.bool(forKey: "santiago.onboarded") {
            askingLocation = true
        }
    }

    func answeredLocation() {
        UserDefaults.standard.set(true, forKey: "santiago.onboarded")
        askingLocation = false
    }

    /// The app goes on at another time (Settings › Testing tools): everything shown is of the old one.
    func clockChanged() {
        guard AppClock.shared.era != clockEra else { return } // (the phone's clock was only corrected)
        clockEra = AppClock.shared.era
        showSettings = false
        path.removeAll()
        searching = false
        detent = .half
    }
    private(set) var clockEra = 0
}
