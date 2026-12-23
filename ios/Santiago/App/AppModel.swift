import CoreLocation
import Observation
import SwiftUI

/// What opens on a page: in the sheet over the map, as a page of its own on Now and Explore. Each feature adds its own screens as cases
/// and the view for them in `SheetDestination` (App/SheetDestination.swift).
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
    /// The stations that can be looked at in 3D.
    case stations3D

    /// Only makes sense with the map under it: it opens on the Map page, whichever is on show.
    var needsMap: Bool {
        switch self {
        case .tracking, .vehicle, .line: return true
        case .outdoor(let r): return r != .hikes
        default: return false
        }
    }

    /// Of a trip that was planned.
    var isTrip: Bool {
        switch self {
        case .journeys, .journeyDetail, .tracking: return true
        default: return false
        }
    }
}

/// What opens from the trip's card.
enum TripSheet: Identifiable, Hashable {
    case end(TripEnd), time, options
    var id: Self { self }
}

/// The app's shared state: the pages and what is open on them, the map, the trip's two ends and the services every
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

    /// The page on show.
    var page = AppPage.now
    /// What is open on each page; the map's is in its sheet.
    var paths = PagePaths<SheetRoute>()
    /// What is open on the page on show.
    var path: [SheetRoute] {
        get { paths[page] }
        set { paths[page] = newValue }
    }
    /// What is open over the map, also while another page is on show.
    var mapPath: [SheetRoute] { paths[.map] }
    /// How far the sheet over the map is pulled up.
    var detent: PresentationDetent = .half
    /// Only the head of what is in the sheet shows.
    var isPeeking: Bool { page == .map && detent == .peek }
    /// How much of the screen the sheet covers from below, in points; the map keeps clear of it.
    var sheetHeight: CGFloat = 0
    /// How much of the screen the system keeps at its foot; none on an iPhone with a home button.
    var footInset: CGFloat = 34
    /// The keyboard is up over a page.
    var hasKeyboard = false
    /// How tall the strip over the tabs is (App/Shell/Strip.swift).
    var stripHeight: CGFloat = 54
    /// The lower edge of the trip's card, or of the bar under way, at the top of the screen (Map/MapTopBar.swift); 0 without one.
    var topCard: CGFloat = 0
    /// How high what to do now is while a journey is followed: the sheet's lowest height there leaves room for it.
    var nowHeight: CGFloat = 0
    /// What the trip's card opens, over the sheet: a place for one of its ends, the time or the options.
    var tripSheet: TripSheet?
    /// The side menu.
    let menu = MenuState()
    /// How the map looks and what is on it: the small sheet behind the layers button.
    var showMapLayers = false
    /// Events and places on the map, switched in that sheet; off at first, as on the web: a quiet map.
    var overlaysOn = UserDefaults.standard.bool(forKey: "santiago.overlaysOn") {
        didSet { UserDefaults.standard.set(overlaysOn, forKey: "santiago.overlaysOn") }
    }
    /// The search lies over the page.
    var searching = false
    /// The stops of the timetable by place (Map/StopStore.swift).
    let stops: StopDirectory? = StopStore()
    /// Full-screen pages over the map.
    var showSettings = false
    /// Where Settings opens; nil at its top.
    var settingsPlace: SettingsPlace?
    var showOnboarding = false
    /// Asks for the tour (from Settings): Settings go down first and the tour opens once they have gone, so that the two never overlap
    /// (App/Shell/Covers.swift).
    var wantsOnboarding = false
    var showAR = false
    /// The journey the AR camera guides through (set before `showAR`); nil opens it in Scan mode.
    var arContext: ARGuidanceContext?
    /// The station shown in 3D over everything (`open(.station3D…)` sets it).
    var station3D: Station3DRequest?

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
        location.location?.coordinate ?? map.center
    }

    /// The trip's start as a place: the chosen one, else the current position.
    var origin: AppPlace? {
        if let from { return from }
        if let c = location.location?.coordinate { return .currentLocation(c) }
        return nil
    }

    func open(_ route: SheetRoute) {
        // (a station in 3D is a page of its own over the map, not one of the sheet's)
        switch route {
        case .station3D(let id): return station3D = Station3DRequest(stationID: id, explore: true)
        case .station3DWalk(let request): return station3D = request
        default: break
        }
        let hadNone = mapPath.isEmpty
        page = paths.open(route, needsMap: route.needsMap, on: page)
        if page == .map { freeMap(ofList: false) }
        if page == .map, hadNone || detent == .peek { detent = .half }
        searching = false
    }

    /// A page is chosen: what was open on it is there again; chosen once more, its first screen.
    func show(_ to: AppPage) {
        if page == to {
            let had = paths.everywhere.contains(where: \.isTrip)
            popToRoot()
            // (its line would stay on the map, and the next search start from it)
            if had, journeys.followedID == nil, !paths.everywhere.contains(where: \.isTrip) { journeys.end() }
        }
        page = to
        searching = false
    }

    /// "Show on map": the trip that is open goes on over the map.
    func showOnMap() {
        freeMap(ofList: true)
        paths.moveToMap(from: page)
        page = .map
        detent = .half
    }

    /// Something else takes the map: a tap on it is no longer Home or Work, and with `ofList` the search's list goes from under it.
    func freeMap(ofList: Bool) { whenMapIsTaken?(ofList) }
    /// (the search's: SearchStore.attach)
    @ObservationIgnored var whenMapIsTaken: ((_ ofList: Bool) -> Void)?

    /// Journeys, or one of them, are open over the map: the trip's card is at its top.
    var showsTrip: Bool {
        switch mapPath.last {
        case .journeys, .journeyDetail: return true
        default: return false
        }
    }

    func popToRoot() { path.removeAll() }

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
        paths.clear()
        (from, to) = (nil, nil)
        journeys.clear()
        searching = false
        detent = .half
    }
    private(set) var clockEra = 0
}

extension AppModel {
    /// The journeys of a link or a saved trip: on the page that waits for them, else on the one on show.
    func showJourneys(_ routes: [SheetRoute]) {
        let at = path.contains(.journeys) ? page : AppPage.allCases.first { paths[$0].contains(.journeys) } ?? page
        paths[at] = routes
    }

    /// The guide of the trip that is under way.
    func showGuide(_ id: String) {
        if let i = mapPath.lastIndex(of: .tracking(id)) { paths[.map].removeSubrange((i + 1)...); page = .map } else { open(.tracking(id)) }
    }

    /// A trip from the start: both ends to choose.
    func newTrip() {
        journeys.end()
        open(.journeys)
    }
}
