import CoreLocation
import Observation
import SwiftUI

/// What opens over the map, in the sheet or as a page (`sheet`). Each feature adds its own screens as cases and the view for them in
/// `SheetDestination` (App/SheetDestination.swift).
enum SheetRoute: Hashable {
    case place(AppPlace)
    case journeys
    case journeyDetail(String)
    case tracking(String)
    case departures(AppPlace)
    /// The community events that teach a language (the search's "Language courses").
    case languageCourses
    case event(String)
    case station3D(String)
    /// The 3D view of a station with a walk (and the train) from a journey.
    case station3DWalk(Station3DRequest)
    /// A live vehicle's card (`tripID|serviceDate`).
    case vehicle(String)
    /// The vehicles of the line searched for (`LiveVehiclesStore.line`).
    case line
    /// The ski, bike and hiking add-ons' screens.
    case outdoor(OutdoorRoute)
    /// The stations that can be looked at in 3D.
    case stations3D
    /// One of the places the add-on "Places on the map" shows.
    case mapPlace(AppPlace)
    /// What a long press on the map offers for that spot.
    case pinMenu(AppPlace)

    /// Where it opens.
    enum Spot {
        /// The sheet over the map, with the heights the web has for it.
        case sheet(SheetKind)
        /// A card that stands there on the map, over whatever else is open (App/Shell/MapCards.swift).
        case card(CLLocationCoordinate2D)
        /// Only something on the map; no sheet.
        case map
        /// A card at the foot of the map; the sheet it came from waits under it (Design/MapPanel.swift).
        case panel
        /// The whole screen.
        case page
    }
    var spot: Spot {
        switch self {
        case .journeys, .tracking: .sheet(.journey(isOne: false))
        case .journeyDetail: .sheet(.journey(isOne: true))
        case .place, .vehicle, .line: .sheet(.place)
        case .departures(let place), .mapPlace(let place), .pinMenu(let place): .card(place.coordinate)
        case .outdoor(let route): route.spot
        case .languageCourses: .map
        case .event, .stations3D, .station3D, .station3DWalk: .page
        }
    }
    var sheet: SheetKind? { if case .sheet(let kind) = spot { kind } else { nil } }
    var mapCard: CLLocationCoordinate2D? { if case .card(let place) = spot { place } else { nil } }
    var isPanel: Bool { if case .panel = spot { true } else { false } }
    var isPage: Bool { if case .page = spot { true } else { false } }
    var isPinMenu: Bool { if case .pinMenu = self { true } else { false } }

    /// The planner's: its journeys, or one of them.
    nonisolated var isTrip: Bool {
        switch self {
        case .journeys, .journeyDetail: return true
        default: return false
        }
    }
    /// The guide of the trip under way.
    nonisolated var isGuide: Bool { if case .tracking = self { true } else { false } }
    nonisolated var isJourney: Bool { if case .journeyDetail = self { true } else { false } }
}

/// What opens from the trip's card: its time; from its bar the one that is tapped there.
enum TripSheet: Hashable { case time, departure, arrival }

/// The app's shared state: what is open over the map, the map, the trip's two ends and the services every
/// feature uses. Feature state (search results, journeys, live vehicles …) lives in each feature's own store,
/// which is put into the environment in SantiagoApp.
@Observable
final class AppModel {
    let settings: SettingsStore
    let location: LocationService
    let kante: KanteClient

    /// The journeys planned from `origin` to `to` (Journey/JourneyStore.swift).
    @ObservationIgnored private(set) lazy var journeys = JourneyStore(app: self, stations: stations)
    @ObservationIgnored private let stations: StationWalks

    /// The map: what it shows and how to move it (docs/map.md).
    let map = MapModel()

    /// What is open over the map, the last on top: screens of its sheet, and pages over it. With nothing open the home sheet is there.
    /// There is one trip at a time.
    var path: [SheetRoute] = [] {
        didSet {
            if path.count > oldValue.count { Haptics.answer(.open) }
            if path.last == .journeys, oldValue.contains(where: \.isJourney) { journeys.listIsWanted() }
            if endsTrip, isTripOpen { endsTrip = false }
        }
    }
    /// How far the sheet is pulled up, and the home sheet: that one stays as it was left.
    var detent = SheetDetent.mid
    var homeDetent = SheetDetent.mid
    /// How much of the screen the sheet covers from below where it rests, in points; the map keeps clear of it.
    var sheetHeight: CGFloat = 0
    /// A finger has the sheet so high that it would cover the round buttons.
    var isSheetHigh = false
    /// The screen, and what the system keeps free at its top and at its foot.
    var screen = Screen()
    nonisolated struct Screen: Hashable, Sendable { var size = CGSize.zero, top: CGFloat = 0, foot: CGFloat = 0 }
    /// Where what stands at the top of the screen ends (App/Shell/TopBar.swift); 0 with the home sheet, whose field is in it.
    var topBar: CGFloat = 0
    /// What the trip's card opens over everything: the time.
    var tripSheet: TripSheet? { didSet { if tripSheet != nil, oldValue == nil { Haptics.answer(.open) } } }
    /// The round menu's buttons are out, and those for how the map looks.
    var menu = FanMenu.closed { didSet { if menu != .closed, menu != oldValue { Haptics.answer(.open) } } }
    /// Events and places on the map, switched in the menu; off at first, as on the web: a quiet map.
    var overlaysOn = UserDefaults.standard.bool(forKey: "santiago.overlaysOn") {
        didSet { UserDefaults.standard.set(overlaysOn, forKey: "santiago.overlaysOn") }
    }
    /// Something is typed in at the top of the screen (`SearchStore.field` says into what).
    var searching = false { didSet { if searching, !oldValue { Haptics.answer(.open) } } }
    /// The stops of the timetable by place (Map/StopStore.swift).
    let stops: StopDirectory? = StopStore()
    /// Full-screen pages over the map.
    var showSettings = false { didSet { if showSettings, !oldValue { Haptics.answer(.open) } } }
    /// How much of Settings a finger on the bottom bar has drawn in, 0 … 1; nil: none has.
    var settingsPeek: CGFloat?
    /// The bar at the foot of the map is there in place of the round menu.
    var hasBar: Bool { settings.settings.alternativeSettings }
    /// Where Settings opens; nil at its top.
    var settingsPlace: SettingsPlace?
    /// "Fare suggestions" lies over everything (Addons/Fares/FareDialog.swift), with this part of it unfolded.
    var fareDialog: FareDialog.Part? { didSet { if fareDialog != nil, oldValue == nil { Haptics.answer(.open) } } }
    var showOnboarding = false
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

    init(settings: SettingsStore = SettingsStore(), location: LocationService = LocationService(), kante: KanteClient = .shared, stations: StationWalks = .shared) {
        self.settings = settings
        self.stations = stations
        self.location = location
        self.kante = kante
        map.startAgain()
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

    /// - Parameter overCard: the card on the map waits under it, and is there again after it; else it makes way
    func open(_ route: SheetRoute, overCard: Bool = false) {
        Haptics.answer(.open) // (also where it takes the place of what was open)
        // (a station in 3D is a page of its own over the map, not one of the sheet's)
        switch route {
        case .station3D(let id): return station3D = Station3DRequest(stationID: id, explore: true)
        case .station3DWalk(let request): return station3D = request
        default: break
        }
        // (a page lies over everything: what opens in the sheet or on the map is seen only without it)
        if !route.isPage {
            if inSheet == nil || detent == .low, route.sheet != nil { detent = .mid }
            path.removeAll { $0.isPage || ($0.mapCard != nil && !overCard) }
            showSettings = false
            freeMap(ofList: false)
        }
        // (the planner is there once, in front of the place its new trip was asked from: a journey of the trip before is not gone back to)
        if path.last != route { path = (route == .journeys ? path.filter { !$0.isTrip } : path) + [route] }
        searching = false
        menu = .closed
    }

    /// The pages open over the map, one on the other: the end of the path.
    var pages: [SheetRoute] {
        get { Array(path.reversed().prefix(while: \.isPage).reversed()) }
        set { path = path.dropLast(pages.count) + newValue }
    }
    var hasPage: Bool { !pages.isEmpty }
    /// What is open in the sheet, seen or under a page.
    var inSheet: SheetRoute? { path.last { $0.sheet != nil } }
    /// What the sheet shows, also while it slides away (`SheetHost`).
    var shown: SheetRoute?
    /// What is open, and what the sheet still shows of what is not: only what is gone from here can be emptied unseen.
    var stillOpen: [SheetRoute] { path + (shown.map { path.contains($0) ? [] : [$0] } ?? []) }
    /// The card at the foot of the map, over the sheet.
    var panel: SheetRoute? { path.last { $0.sheet != nil || $0.isPanel }.flatMap { $0.isPanel ? $0 : nil } }

    /// The card that stands on the map. (One that waits under what was opened from it is not there.)
    var mapCard: SheetRoute? { path.last { !$0.isPage }.flatMap { $0.mapCard == nil || searching ? nil : $0 } }
    func closeMapCard() { if let card = mapCard { path.removeAll { $0 == card } } }

    /// The search's "Language courses" are what the map shows.
    var showsCourses: Bool { path.contains(.languageCourses) }

    /// Something else takes the map: a tap on it is no longer Home or Work, and with `ofList` the search's list goes from under it.
    func freeMap(ofList: Bool) { whenMapIsTaken?(ofList) }
    /// (the search's: SearchStore.attach)
    @ObservationIgnored var whenMapIsTaken: ((_ ofList: Bool) -> Void)?

    /// Journeys, or one of them, are open: the trip's fields are at the top.
    var showsTrip: Bool { path.last { $0.mapCard == nil }?.isTrip == true }

    /// The planner is in front, with another trip than the one under way: its fields are at the top, whatever goes on behind it.
    var showsPlanner: Bool {
        switch path.last(where: { $0.mapCard == nil }) {
        case .journeys: true
        case .journeyDetail(let id): journeys.journey(id: id).map { journeys.isFollowed($0) } != true
        default: false
        }
    }

    /// The trip is over, with all that is open; the ski day its journey was looked up for is there again.
    func closeTrip() {
        freeMap(ofList: false)
        path = underTrip
        endsTrip = true
    }
    /// The trip was closed, not only left for something else: it ends as soon as nothing shows it any more (`journeyLinks`).
    var endsTrip = false
    /// From one of the trip's journeys to all of them: at half height, with the whole line on the map above (`showOptions` of src/app/sheet-content.ts).
    func backToJourneys() {
        guard case .journeyDetail = path.last else { return }
        detent = .mid
        path.removeLast()
    }
    /// What waits under a trip (the web keeps the sheet of its Ski day so).
    var underTrip: [SheetRoute] { Array(path.prefix(while: \.isSkiDay)) }

    /// The trip may move the map: its list or one of its journeys is on top of the sheet. What is opened over them (the guide, a vehicle, a place)
    /// has the map to itself, however they change below it.
    var tripHasMap: Bool { path.last?.isTrip == true }

    /// (a trip that was open is over with it, unless it is being followed: `journeyLinks`)
    func popToRoot() { path.removeAll() }

    /// What had made way for a tap on the map lies over it again, under what was opened since.
    func putBack(_ routes: [SheetRoute]) { path = routes.filter { !path.contains($0) } + path }

    /// Closes the top one of what is open, as the web's Back does (docs/back.md): says whether there was anything.
    @discardableResult
    func back() -> Bool {
        if fareDialog != nil { fareDialog = nil } else if showSettings { showSettings = false } else if menu != .closed { menu = menu == .views ? .open : .closed }
        else if searching { leaveSearch() }
        else if path.last?.sheet != nil, detent == .full { detent = .mid }
        else if path.last == .journeys { closeTrip() }
        else if case .journeyDetail = path.last { backToJourneys() }
        else if !path.isEmpty { path.removeLast() }
        else if homeDetent != .low { homeDetent = .low } else { return false }
        return true
    }
    /// (the search's: SearchStore.attach)
    @ObservationIgnored var leaveSearch: () -> Void = {}

    /// The trip over the map has made way for a tap on it that sets one of its places: it comes back (`SearchStore.pickOnMap`).
    @ObservationIgnored var tripWaits = false
    /// The stop on the way of the trip under way is being changed: the trip's card is at the top until then (`via-edit`).
    var editsVia = false
    @ObservationIgnored weak var tracking: TrackingStore?

    /// Takes away all that lies over the map and its sheet, for whatever opens the app from outside: a link, a notification, the Live
    /// Activity, a file. A new page over everything is closed here too. Says whether there was anything.
    @discardableResult
    func uncover() -> Bool {
        let hadPage = closeSearchPage()
        let isCovered = hadPage || showSettings || showAR || showOnboarding || station3D != nil || pisteMap != nil || tripSheet != nil || fareDialog != nil
        (showSettings, showAR, station3D, pisteMap, tripSheet, fareDialog) = (false, false, nil, nil, nil, nil)
        menu = .closed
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
        menu = .closed
        showSettings = true
    }

    /// The first screen is there: what opens the app from outside can be carried out (Outside/AppRouter.swift).
    private(set) var isUp = false

    /// The first start's card about the location is up (Onboarding/LocationCard.swift).
    var askingLocation = false

    /// The app is on the screen. The very first time it asks for the location with a card of its own.
    func started() {
        isUp = true
        if location.isAuthorized {
            location.start()
        } else if location.authorization == .notDetermined, !UserDefaults.standard.bool(forKey: "santiago.onboarded") {
            askingLocation = true
        }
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
        path = []
        journeys.end()
        searching = false
    }
    private(set) var clockEra = 0
}

extension AppModel {
    /// The guide of the trip that is under way.
    func showGuide(_ id: String) {
        if let i = path.lastIndex(of: .tracking(id)) { Haptics.answer(.open); path.removeSubrange((i + 1)...) } else { open(.tracking(id)) }
    }
}

extension AppModel {
    /// The trip on show is the one under way: it goes on by other stops as soon as they are changed.
    private var underWay: TrackingStore? {
        guard let tracking, tracking.isTracking, path.last(where: { $0.isTrip || $0.isGuide })?.isGuide == true else { return nil }
        return tracking
    }
    var isTripUnderWay: Bool { underWay != nil }
    /// The card at the top has the fields of a trip: of the planner's, or of the one under way.
    var hasTripFields: Bool { isTripOpen || tripWaits || isTripUnderWay }
    /// The two ends of the trip on show; nil for its start: where they are.
    var shownFrom: AppPlace? {
        guard let own = underWay?.own else { return from }
        return own.startsHere ? nil : own.from?.place
    }
    var shownTo: AppPlace? { underWay?.own?.to.place ?? to }
    /// The ends or the time of the trip under way are changed: that is another trip. It is planned in front of the guide, which goes on.
    func planFromGuide() {
        guard let own = underWay?.own else { return }
        journeys.takeUp(own)
        open(.journeys)
    }
    /// Another time was picked for the trip on show.
    func planTrip(at query: JourneyTimeQuery) {
        tripSheet = nil
        planFromGuide()
        journeys.query = query
        planTripAgain()
    }
    /// The stops on the way of the trip on show.
    var vias: [JourneyVia] { underWay?.vias ?? journeys.vias }
    func change(vias: [JourneyVia]) {
        editsVia = false
        if let underWay { return underWay.changeVias(vias) }
        journeys.vias = vias
        planTripAgain()
    }
    /// One more, or another in the place of the one there is.
    func put(via place: JourneyEnd, isMore: Bool) {
        if let underWay, isMore { return underWay.addVia(place) }
        var all = vias
        all.put(place, isMore: isMore)
        change(vias: all)
    }

    /// The trip's card changed what is asked for: the journeys again, from their list.
    func planTripAgain() {
        showJourneyList()
        journeys.plan()
    }

    /// From a journey back to the list it is of.
    func showJourneyList() {
        closeMapCard()
        guard path.last?.isJourney == true else { return }
        let rest = path.filter { !$0.isJourney }
        path = rest.last == .journeys ? rest : rest + [.journeys]
    }
}
