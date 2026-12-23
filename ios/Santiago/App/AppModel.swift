import CoreLocation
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
    /// The vehicles of the line searched for (`LiveVehiclesStore.line`).
    case line
    /// The ski, bike and hiking add-ons' screens.
    case outdoor(OutdoorRoute)
}

/// What opens from the trip's card.
enum TripSheet: Identifiable, Hashable {
    case end(TripEnd), time, options
    var id: Self { self }
}

/// The app's shared state: the sheet's navigation, the map, the trip's two ends and the services every
/// feature uses. Feature state (search results, journeys, live vehicles …) lives in each feature's own store,
/// which is put into the environment in SantiagoApp.
@Observable
final class AppModel {
    let settings: SettingsStore
    let location: LocationService
    let kante: KanteClient

    /// The journeys planned from `origin` to `to` (Journey/JourneyStore.swift).
    @ObservationIgnored private(set) lazy var journeys = JourneyStore(app: self)

    /// The map: what it shows and how to move it (docs/map.md).
    let map = MapModel()

    /// The sheet's navigation stack (Apple Maps style: the map stays, the sheet changes).
    var path: [SheetRoute] = []
    /// How far the sheet is pulled up.
    var detent: PresentationDetent = .half
    /// How much of the screen the sheet covers from below, in points; the map keeps clear of it.
    var sheetHeight: CGFloat = 0
    /// The lower edge of the trip's card, or of the bar under way, at the top of the screen (App/TopBar.swift); 0 without one.
    var topCard: CGFloat = 0
    /// How high what to do now is while a journey is followed: the sheet's lowest height there leaves room for it.
    var nowHeight: CGFloat = 0
    /// What the trip's card opens, over the sheet: a place for one of its ends, the time or the options.
    var tripSheet: TripSheet?
    /// The ••• button is fanned out.
    var menuOpen = false
    /// Events and places on the map, switched in the ••• menu; off at first, as on the web: a quiet map.
    var overlaysOn = UserDefaults.standard.bool(forKey: "santiago.overlaysOn") {
        didSet { UserDefaults.standard.set(overlaysOn, forKey: "santiago.overlaysOn") }
    }
    /// Search has the sheet: the field is being typed in, or its list is open.
    var searching = false
    /// The stops of the timetable by place (Map/StopStore.swift).
    let stops: StopDirectory? = StopStore()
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
    /// The station shown in 3D over everything (`open(.station3D…)` sets it).
    var station3D: Station3DRequest?
    /// The piste map open over everything.
    var pisteMap: Outdoors.OpenMap?
    /// Closes a page the search has open over the sheet, and says whether there was one (SearchStore).
    @ObservationIgnored var closeSearchPage: () -> Bool = { false }

    /// The trip's two ends; nil `from` = my location.
    var from: AppPlace?
    var to: AppPlace?

    init(settings: SettingsStore = SettingsStore(), location: LocationService = LocationService(), kante: KanteClient = .shared) {
        self.settings = settings
        self.location = location
        self.kante = kante
        if !location.isAuthorized { map.forgetPlace() } // ("Allow Once" ran out, or it was taken away, while the app was closed)
    }

    /// Where searches and plans count as "here": the traveller's position, else the map's centre.
    var here: CLLocationCoordinate2D {
        location.location?.coordinate ?? map.center
    }

    /// The trip's start as a place: the chosen one, else the current position.
    var origin: AppPlace? {
        if let from { return from }
        if let c = location.location?.coordinate { return .currentLocation(c) }
        return nil
    }

    /// The trip starts where the traveller is, and that is known only roughly: the way to the first stop may be another one.
    var isStartRough: Bool { from == nil && location.location != nil && location.isRough }

    /// What wants to know where the traveller is, by what is on the screen.
    var locationNeeds: Set<LocationNeed> {
        var needs: Set<LocationNeed> = []
        if map.follow != .none { needs.insert(.map) }
        if !path.isEmpty || to != nil || searching { needs.insert(.way) }
        if showAR || station3D != nil { needs.insert(.camera) }
        if !map.isCovered { needs.insert(.compass) }
        if settings.settings.autoSpeed { needs.insert(.measure) }
        return needs
    }

    func open(_ route: SheetRoute) {
        // (a station in 3D is a page of its own over the map, not one of the sheet's)
        switch route {
        case .station3D(let id): return station3D = Station3DRequest(stationID: id, explore: true)
        case .station3DWalk(let request): return station3D = request
        default: break
        }
        path.append(route)
        if detent == .peek { detent = .half }
        searching = false
    }

    /// Journeys, or one of them, are open: the trip's card is over the map.
    var showsTrip: Bool {
        switch path.last {
        case .journeys, .journeyDetail: return true
        default: return false
        }
    }

    func popToRoot() { path.removeAll() }

    /// Takes away all that lies over the map and the sheet, for whatever opens the app from outside: a link, a notification, the Live
    /// Activity, a file. A new page over everything is closed here too. Says whether there was anything.
    @discardableResult
    func uncover() -> Bool {
        let hadPage = closeSearchPage()
        let isCovered = hadPage || showSettings || showAR || showOnboarding || station3D != nil || pisteMap != nil || tripSheet != nil
        (showSettings, showAR, station3D, pisteMap, tripSheet, menuOpen) = (false, false, nil, nil, nil, false)
        if showOnboarding {
            showOnboarding = false
            if location.authorization == .notDetermined { askingLocation = true }
        }
        return isCovered
    }

    /// The same, and waits until it has gone: iOS presents the next screen, an alert or the keyboard only then.
    func uncovered() async { if uncover() { try? await Task.sleep(for: .milliseconds(600)) } }

    func openSettings(at place: SettingsPlace? = nil) {
        settingsPlace = place
        showSettings = true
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
        (from, to) = (nil, nil)
        journeys.clear()
        searching = false
        detent = .half
    }
    private(set) var clockEra = 0
}
