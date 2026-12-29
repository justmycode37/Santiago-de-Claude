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
    /// The lists of Explore.
    case explore(ExploreList)
    /// Something it suggests, with its photo.
    case suggestion(Suggestion)
    /// The stations that can be looked at in 3D.
    case stations3D

    /// Only makes sense with the map under it: it opens on the Map page, whichever is on show.
    var needsMap: Bool {
        switch self {
        case .tracking, .vehicle, .line: return true
        case .outdoor(let r): return r != .hikes && !isSkiDay
        default: return false
        }
    }

    /// The trip's: its journeys, or one of them.
    nonisolated var isTrip: Bool {
        switch self {
        case .journeys, .journeyDetail: return true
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
    /// Whether the engine in the app can answer.
    let engine: EngineStanding

    /// The journeys planned from `origin` to `to` (Journey/JourneyStore.swift).
    @ObservationIgnored private(set) lazy var journeys = JourneyStore(app: self, stations: stations)
    @ObservationIgnored private let stations: StationWalks

    /// The map: what it shows and how to move it (docs/map.md).
    let map = MapModel()

    /// The page on show.
    var page = AppPage.now
    /// What is open on each page; the map's is in its sheet. There is one trip at a time: opened on a page, it leaves the others.
    var paths = PagePaths<SheetRoute>() {
        didSet {
            var one = paths
            one.keepOne(since: oldValue, \.isTrip)
            if one != paths { paths = one }
            if paths[page].count > oldValue[page].count { Haptics.answer(.open) }
            if !mapPath.contains(where: \.isTrip) { tripCameFrom = nil }
        }
    }
    /// The page the trip over the map was opened on ("Show on the map").
    @ObservationIgnored private(set) var tripCameFrom: AppPage?
    /// What is open on the page on show.
    var path: [SheetRoute] {
        get { paths[page] }
        set { paths[page] = newValue }
    }
    /// What is open over the map, also while another page is on show.
    var mapPath: [SheetRoute] { paths[.map] }
    /// How far the sheet over the map is pulled up.
    var detent: PresentationDetent = .half
    /// How much of the screen the sheet covers from below, in points; the map keeps clear of it.
    var sheetHeight: CGFloat = 0
    /// So much of that the system adds to the height it is asked for, to keep it free at the foot: 34 points over a home indicator, none at the very lowest.
    var sheetFoot: CGFloat = 0
    /// How high the screen is.
    var screenHeight: CGFloat = 0
    /// How wide it is.
    var screenWidth: CGFloat = 0
    /// How much of the screen the system keeps at its foot; none on an iPhone with a home button.
    var footInset: CGFloat = 34
    /// The keyboard is up over a page.
    var hasKeyboard = false
    /// Where a photo of Explore lies under the clock.
    var photoTop = PhotoTop()
    /// How tall the strip over the tabs is (App/Shell/Strip.swift).
    var stripHeight: CGFloat = 54
    /// The lower edge of the trip's card, or of the bar under way, at the top of the screen (Map/MapTopBar.swift); 0 without one.
    var topCard: CGFloat = 0
    /// How high what to do now is while a journey is followed: the sheet's lowest height there leaves room for it.
    var nowHeight: CGFloat = 0
    /// What the trip's card opens, over the sheet: a place for one of its ends, the time or the options.
    var tripSheet: TripSheet? { didSet { if tripSheet != nil, oldValue == nil { Haptics.answer(.open) } } }
    /// The side menu.
    let menu = MenuState()
    /// How the map looks and what is on it: the small sheet behind the layers button.
    var showMapLayers = false { didSet { if showMapLayers, !oldValue { Haptics.answer(.open) } } }
    /// Events and places on the map, switched in that sheet; off at first, as on the web: a quiet map.
    var overlaysOn = UserDefaults.standard.bool(forKey: "santiago.overlaysOn") {
        didSet { UserDefaults.standard.set(overlaysOn, forKey: "santiago.overlaysOn") }
    }
    /// The search lies over the page.
    var searching = false { didSet { if searching, !oldValue { Haptics.answer(.open) } } }
    /// The stops of the timetable by place (Map/StopStore.swift).
    let stops: StopDirectory? = StopStore()
    /// Full-screen pages over the map.
    var showSettings = false { didSet { if showSettings, !oldValue { Haptics.answer(.open) } } }
    /// Where Settings opens; nil at its top.
    var settingsPlace: SettingsPlace?
    var showOnboarding = false
    /// Asks for the tour (from Settings): Settings go down first and the tour opens once they have gone, so that the two never overlap
    /// (App/Shell/Covers.swift).
    var wantsOnboarding = false
    /// The tour is up or about to come: the map sleeps (`MapPage`), and there is nothing of the app's own over the page.
    var isTouring: Bool { showOnboarding || wantsOnboarding }
    /// The tour's last button: the search is open once it has gone.
    @ObservationIgnored var searchesAfterTour = false
    /// What was open over the map as the tour was asked for.
    @ObservationIgnored private var beforeTour: (map: [SheetRoute], tripFrom: AppPage?)?
    var showAR = false { didSet { if showAR, !oldValue { Haptics.answer(.open) } } }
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

    init(
        settings: SettingsStore = SettingsStore(),
        location: LocationService = LocationService(),
        kante: KanteClient = .shared,
        stations: StationWalks = .shared
    ) {
        self.settings = settings
        self.stations = stations
        self.location = location
        self.kante = kante
        engine = EngineStanding(kante.sides?.local)
        let is3D = map.startAgain(settings.settings.map3d) // (before the map is made)
        if is3D != settings.settings.map3d { settings.settings.map3d = is3D }
        // (until there is a `MapPage` to say so)
        map.away = page == .map ? .no : .page
        map.isCovered = page != .map
        map.goesOnUnseen = { [weak location] in location?.goesOnUnseen == true }
        if !location
            .isAuthorized
        {
            map.forgetPlace(); NowKept.forget(); NearbyKept
                .forget()
        } // ("Allow Once" ran out, or it was taken away, while the app was closed)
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

    /// What `origin` goes by; nil where there is none. For a view: it stays as it is while the traveller moves.
    var originID: String? { from?.id ?? (location.isKnown ? AppPlace.hereID : nil) }

    /// The trip starts where the traveller is, and that is known only roughly: the way to the first stop may be another one.
    var isStartRough: Bool { from == nil && location.isKnown && location.isRough }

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
        Haptics.answer(.open) // (also where it takes the place of what was open)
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
        if page == to { popToRoot() }
        page = to
        searching = false
    }

    /// "Show on map": the trip that is open goes on over the map.
    func showOnMap() {
        let before = page
        freeMap(ofList: true)
        paths.moveToMap(from: before)
        if before != .map, mapPath.contains(where: \.isTrip) { tripCameFrom = before }
        page = .map
        detent = .half
    }

    /// Something else takes the map: a tap on it is no longer Home or Work, and with `ofList` the search's list goes from under it.
    func freeMap(ofList: Bool) {
        whenMapIsTaken?(ofList)
    }
    /// (the search's: SearchStore.attach)
    @ObservationIgnored var whenMapIsTaken: ((_ ofList: Bool) -> Void)?

    /// Journeys, or one of them, are open over the map: the trip's card is at its top.
    var showsTrip: Bool {
        mapPath.last?.isTrip == true
    }

    /// The trip over the map is closed: one that came from a page goes on there, any other is over.
    func closeTrip() {
        guard let back = tripCameFrom else {
            journeys.close()
            return paths[.map] = []
        }
        var now = paths
        now.moveFromMap(to: back) { !$0.needsMap }
        paths = now
        page = back
    }

    /// The trip may move the map: its list or one of its journeys is on top of the map's sheet. What is opened over them (the guide, a vehicle, a
    /// board, a place) has the map to itself, however they change below it.
    var tripHasMap: Bool { page == .map && showsTrip }

    /// (a trip that was open there is over with it, unless it is being followed: `journeyLinks`)
    func popToRoot() {
        path.removeAll()
    }

    /// What had made way for a tap on the map lies over it again, under what was opened since; its trip still goes back to its page.
    func putBack(_ routes: [SheetRoute], tripFrom page: AppPage?) {
        paths[.map] = routes.filter { !mapPath.contains($0) } + mapPath
        if tripCameFrom == nil, mapPath.contains(where: \.isTrip) { tripCameFrom = page }
    }

    /// The trip over the map has made way for a tap on it that sets one of its places: it comes back (`SearchStore.pickOnMap`).
    @ObservationIgnored var tripWaits = false

    /// A place was chosen as the start of a trip, and the search asks for where to.
    var asksWhereTo: Bool { searching && from != nil && to == nil }

    /// Takes away all that lies over the map and the sheet, for whatever opens the app from outside: a link, a notification, the Live
    /// Activity, a file. A new page over everything is closed here too. Says whether there was anything.
    @discardableResult
    func uncover() -> Bool {
        let hadPage = closeSearchPage()
        let isCovered = hadPage || showSettings || showAR || showOnboarding || showMapLayers || station3D != nil ||
            pisteMap != nil || tripSheet != nil
        (showSettings, showAR, showMapLayers, station3D, pisteMap, tripSheet) = (false, false, false, nil, nil, nil)
        menu.close()
        if showOnboarding { endTour() }
        return isCovered
    }

    /// The same, and waits until it has gone: iOS presents the next screen, an alert or the keyboard only then.
    func uncovered() async {
        if uncover() { try? await Task.sleep(for: .milliseconds(600)) }
    }

    /// The tour comes over the page that is there. A sheet over the map has to go first: it would present the tour, and go with it. (Asked twice where one was up.)
    func makeRoomForTour() {
        if beforeTour == nil { beforeTour = (mapPath, tripCameFrom) }
        freeMap(ofList: true)
        if !mapPath.isEmpty { paths[.map] = [] }
        // (a trip that was open there comes back: it is not over, `JourneyLinks`)
        tripWaits = beforeTour?.map.contains(where: \.isTrip) == true
        searching = false
    }

    /// The tour is over, or left: the app is where it was. Who has not answered yet is asked for the position by the card.
    func endTour() {
        wantsOnboarding = false
        showOnboarding = false
        if let was = beforeTour {
            if !was.map.isEmpty { putBack(was.map, tripFrom: was.tripFrom) }
            tripWaits = false
        }
        beforeTour = nil
        if location.authorization == .notDetermined { askingLocation = true }
    }

    /// Nothing of the tour is on the screen any more.
    func tourHasGone() {
        if searchesAfterTour, !askingLocation { searching = true }
        searchesAfterTour = false
    }

    func openSettings(at place: SettingsPlace? = nil) {
        settingsPlace = place
        showSettings = true
    }

    /// The first screen is there: what opens the app from outside can be carried out (Outside/AppRouter.swift).
    private(set) var isUp = false

    /// The first start's card about the location is up (Onboarding/LocationCard.swift).
    var askingLocation = false

    private static let tourKey = "santiago.tour.came"

    /// The app is on the screen. The very first time it takes them on the tour, which asks for the location at its end; a card of its own does where something
    /// else is wanted first.
    /// - Parameter isOpenedFor: a link, a widget or a shortcut opened it
    func started(isOpenedFor something: Bool = false) {
        isUp = true
        if location.isAuthorized {
            location.start()
        } else if !Self.isTest, TourPlan.comesByItself(
            isUsed: UserDefaults.standard.bool(forKey: "santiago.onboarded") || UserDefaults.standard
                .bool(forKey: Self.tourKey),
            asksLocation: location.authorization == .notDetermined,
            isOpenedFor: something
        ) {
            UserDefaults.standard.set(true, forKey: Self.tourKey)
            wantsOnboarding = true
        } else if location.authorization == .notDetermined, !UserDefaults.standard.bool(forKey: "santiago.onboarded") {
            askingLocation = true
        }
    }

    /// A scene for a picture, or the tests' own app: the tour comes only if they ask for it.
    private static var isTest: Bool {
        #if DEBUG
            DebugScene.requested != nil || NSClassFromString("XCTestCase") != nil
        #else
            false
        #endif
    }

    func answeredLocation() {
        Addons.keepNone() // (before the next line: with it the device counts as used)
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
    /// The journeys of a link or a saved trip: on the page that waits for them, else on the one on show. What they were opened from (Ski day)
    /// stays under them.
    func showJourneys(_ routes: [SheetRoute]) {
        let at = path.contains(.journeys) ? page : AppPage.allCases.first { paths[$0].contains(.journeys) } ?? page
        let under = paths[at].prefix { $0 != .journeys }
        paths[at] = (under.last?.isSkiDay == true ? Array(under) : []) + routes
    }

    /// The guide of the trip that is under way.
    func showGuide(_ id: String) {
        if let i = mapPath
            .lastIndex(of: .tracking(id))
        { Haptics.answer(.open); paths[.map].removeSubrange((i + 1)...); page = .map
        } else { open(.tracking(id)) }
    }

    /// A trip from the start: both ends to choose.
    func newTrip() {
        journeys.end()
        open(.journeys)
    }
}
