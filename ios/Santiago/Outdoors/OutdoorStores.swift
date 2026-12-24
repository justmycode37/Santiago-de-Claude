import SwiftUI

/// The three outdoor add-ons' stores.
@Observable
final class Outdoors {
    let ski: SportStore
    let bike: SportStore
    let hikes = HikeStore()
    let skiDay: SkiDayStore
    let skiTrip: SportTripPlanner
    let bikeTrip: SportTripPlanner
    /// "Ski route" and "Bike route" on a place's card.
    private let skiPlaces: SportPlaceActions, bikePlaces: SportPlaceActions
    @ObservationIgnored private let app: AppModel

    init(app: AppModel) {
        self.app = app
        /// Your position, when it is not older than a quarter of an hour.
        func you() -> SportPoint? { app.location.location.flatMap { $0.timestamp.timeIntervalSinceNow > -900 ? SportPoint($0.coordinate) : nil } }
        ski = SportStore(.ski, you: you)
        bike = SportStore(.mtb, you: you)
        func trip(_ store: SportStore) -> SportTripPlanner {
            SportTripPlanner(store: store, plan: SportTripPlanner.engine(app), onDetour: app.journeys.timesOnDetour) { app.journeys.take($0) }
        }
        skiTrip = trip(ski)
        bikeTrip = trip(bike)
        let plans = SportTripPlanner.journeys(app)
        skiDay = SkiDayStore(store: ski, lifts: ski.lifts ?? LiftStates(), you: you, locate: {
            if app.location.isAuthorized { _ = await StartPosition.wait { app.location.isCurrent } }
        }, stops: {
            guard let pack = await (app.stops as? StopStore)?.load()?.pack else { return { _ in nil } }
            return { SkiDay.stop(near: $0, in: pack) }
        }, journeys: { try await plans($0, $1, $2, []) }, lastHome: { try await app.journeys.lastConnection(from: $0.point.coordinate, to: JourneyEnd($1), on: $2) },
        maxWalkMin: { app.settings.settings.maxWalkMin }, isOnline: { app.journeys.isOnline })
        skiPlaces = SportPlaceActions(app: app, store: ski)
        bikePlaces = SportPlaceActions(app: app, store: bike)
        hikes.walkKmh = { app.settings.settings.walkKmh }
    }

    /// What the add-ons want the position for: your dot on the right run, how far along a hike you are, and the day that is measured. (Roughly
    /// known it says nothing of them.)
    func locationNeeds(isPrecise: Bool) -> Set<LocationNeed> {
        guard isPrecise else { return [] }
        return [ski, bike].reduce(into: []) { needs, s in
            if s.showsYou || hikes.isNear, !app.map.isAway || openMap != nil { needs.insert(.measure) }
            switch s.watching {
            case .measure: needs.insert(.record)
            case .rest: needs.insert(.recordAtRest)
            case .off: break
            }
        }
    }

    /// Every fix, not only the latest: the speed is measured from them, also with the phone locked, when SwiftUI says nothing.
    func listen(_ location: LocationService) {
        location.listen("outdoors") { [weak self, weak location] l in
            guard let self, let location, let fix = LiveFix(l) else { return }
            let height = l.verticalAccuracy > 0 && l.verticalAccuracy <= 30 ? l.altitude : nil, age = -l.timestamp.timeIntervalSinceNow
            for s in [ski, bike] { s.position(fix, height: height, ageS: age, simulated: l.sourceInformation?.isSimulatedBySoftware == true) }
            hikes.position(fix)
            skiDay.located()
            location.want(locationNeeds(isPrecise: location.isPrecise), for: "outdoors")
        }
        // (it also ends by its time, when no fix comes)
        for s in [ski, bike] {
            s.onWatching = { [weak self, weak location] in
                guard let self, let location else { return }
                location.want(locationNeeds(isPrecise: location.isPrecise), for: "outdoors")
            }
        }
    }

    /// Shows a piste map over everything (`AppModel.uncover` closes it).
    func show(_ map: OpenMap) { openMap = map }

    func store(_ sport: Sport) -> SportStore { sport == .ski ? ski : bike }
    var sports: [(store: SportStore, trip: SportTripPlanner, places: SportPlaceActions, addon: Addon)] { [(ski, skiTrip, skiPlaces, .ski), (bike, bikeTrip, bikePlaces, .mtb)] }

    /// The piste map open over everything.
    var openMap: OpenMap? { get { app.pisteMap } set { app.pisteMap = newValue } }
    struct OpenMap: Identifiable {
        var area: SportAreaInfo
        var map: PisteMap
        var id: URL { map.url }
    }

    /// Around a trail or an area on the map: clear of the map's buttons.
    static let mapPadding: CGFloat = 64

    /// The add-ons' layers, under the journey (MapPage).
    func addLayers(_ app: AppModel) {
        app.map.add(HikeMapLayer(app: app, store: hikes))
        for s in [ski, bike] { app.map.add(SportMapLayer(app: app, store: s)) }
        for s in [ski, bike] { app.map.add(SportWayLayer(app: app, store: s)) }
    }
}

/// Puts the outdoor stores into the environment and tells them where you are, what the map shows, which add-ons are on and what
/// journeys were planned. One line in SantiagoApp: `.outdoorStores(app)`, inside `.addonStores(app)`.
struct OutdoorStores: ViewModifier {
    let app: AppModel
    @State private var outdoors: Outdoors
    @State private var tripAddons = TripAddons()
    @State private var placeAddons = PlaceAddons()
    @Environment(Addons.self) private var addons
    @Environment(TrackingStore.self) private var tracking: TrackingStore?
    @Environment(SearchStore.self) private var search: SearchStore?
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppModel) {
        self.app = app
        _outdoors = State(initialValue: Outdoors(app: app))
    }

    private struct Trip: Equatable {
        var answers: Int
        var trip: Int
        var detour: TripDetour?
        var isOwn: Bool
        var on: [Bool]
    }

    private var on: [Bool] { [addons.isEnabled(.ski), addons.isEnabled(.mtb), addons.isEnabled(.hiking)] }
    private var trip: Trip { Trip(answers: app.journeys.answers, trip: app.journeys.tripNumber, detour: app.journeys.detour, isOwn: app.journeys.isOwnTrip, on: on) }

    /// What the way shown means for the journey it is part of.
    private struct Way: Equatable { var side: TripSide?, seconds: Double? }
    private func way(_ s: SportStore) -> Way { Way(side: s.way?.trip, seconds: s.way?.route?.seconds) }

    /// Where you are, and the speed measured there. (A view of its own: one long chain takes the compiler too long.)
    private func located(_ content: Content) -> some View {
        content
            .onAppear {
                for s in [outdoors.ski, outdoors.bike] {
                    s.isAboard = { [weak tracking] in tracking?.isAboard == true }
                    s.home = { [weak search] in search?.saved.get(.home).map { SportPoint($0.p.lon, $0.p.lat) } }
                }
                outdoors.listen(app.location)
                if let url = AppRouter.shared.file {
                    AppRouter.shared.file = nil
                    receive(url)
                }
            }
            .onChange(of: outdoors.locationNeeds(isPrecise: app.location.isPrecise), initial: true) { _, needs in app.location.want(needs, for: "outdoors") }
            .onChange(of: outdoors.ski.recorder.isOn) { _, _ in outdoors.ski.wake() }
            .onChange(of: outdoors.bike.recorder.isOn) { _, _ in outdoors.bike.wake() }
            .onChange(of: scenePhase) { _, phase in
                for s in [outdoors.ski, outdoors.bike] {
                    // (.inactive too: swiped away from there, the app may not hear of the background)
                    if phase == .active { s.wake() } else { s.recorder.save() }
                }
                if phase == .active { outdoors.skiDay.returned() }
            }
    }

    func body(content: Content) -> some View {
        located(content)
            .environment(outdoors)
            .environment(tripAddons)
            .environment(placeAddons)
            .onChange(of: on, initial: true) { _, _ in switchAddons() }
            .onChange(of: trip) { _, _ in updateTrip() }
            .onChange(of: way(outdoors.ski)) { _, _ in outdoors.skiTrip.follow() }
            .onChange(of: way(outdoors.bike)) { _, _ in outdoors.bikeTrip.follow() }
            .onChange(of: app.map.visibleBounds, initial: true) { _, _ in showRegion() }
            .onChange(of: app.path) { old, new in follow(old, new) }
            .onChange(of: app.to?.id) { _, _ in follow(app.path, app.path) }
            .onChange(of: outdoors.ski.isShown) { _, _ in showWay(outdoors.ski) }
            .onChange(of: outdoors.bike.isShown) { _, _ in showWay(outdoors.bike) }
            .onChange(of: outdoors.hikes.fit) { _, _ in showHike() }
            .onOpenURL { if $0.isFileURL { receive($0) } }
    }

    /// A GPX file from another app.
    private func receive(_ url: URL) {
        let isOn = addons.isEnabled(.hiking)
        Task {
            // (its page is in the sheet under them; what went wrong is said over it)
            await app.uncovered()
            if !isOn { app.openSettings(at: .addons) }
            await outdoors.hikes.receive(url, isOn: isOn)
        }
    }

    // MARK: The sheet and the map in step

    /// A way or a hike goes from the map with its screen.
    private func follow(_ old: [SheetRoute], _ new: [SheetRoute]) {
        func left(_ route: OutdoorRoute) -> Bool { old.contains(.outdoor(route)) && !new.contains(.outdoor(route)) }
        for s in outdoors.sports.map(\.store) where left(.way(s.sport)) && s.isShown {
            if s.way?.trip == nil { s.close() } else { s.isShown = false }
        }
        let hikes = outdoors.hikes, isList = new.contains(.outdoor(.hikes))
        if !isList { hikes.closeList() }
        // (the trail stays under the way to its start)
        let isWanted = hikes.shown.map { new.contains(.outdoor(.hike($0.id))) || app.showsJourney && app.to?.id == hikes.start(of: $0).id }
        if isWanted == false || hikes.isLoading && !isList { hikes.close() }
        if isList, !hikes.isListOpen { hikes.openList() }
        if let area = outdoors.skiDay.area, !new.contains(.outdoor(.skiDay(area.id))) { outdoors.skiDay.close() }
    }

    /// The part of a journey that was tapped, or a way that is over.
    private func showWay(_ s: SportStore) {
        let route = SheetRoute.outdoor(.way(s.sport))
        if s.isShown {
            if !app.path.contains(route) { app.open(route) }
        } else {
            app.path.removeAll { $0 == route }
        }
    }

    /// A hike is there, from the list or a GPX file: its card, over the list.
    private func showHike() {
        guard let hike = outdoors.hikes.shown, !app.path.contains(.outdoor(.hike(hike.id))) else { return }
        app.freeMap(ofList: true)
        app.path = [.outdoor(.hikes), .outdoor(.hike(hike.id))]
        app.searching = false
        if app.detent == .low { app.detent = .mid }
    }

    private func switchAddons() {
        for s in outdoors.sports {
            let isOn = addons.isEnabled(s.addon)
            s.store.setOn(isOn)
            if isOn { tripAddons.add(s.trip); placeAddons.add(s.places) } else { tripAddons.remove(s.trip); placeAddons.remove(s.places) }
        }
        if addons.isEnabled(.hiking) {
            Task { await outdoors.hikes.readWaiting() }
        } else {
            outdoors.hikes.closeList()
            outdoors.hikes.close()
        }
        app.path.removeAll { if case .outdoor(let r) = $0 { return !isOn(r) } else { return false } }
        updateTrip()
    }

    private func isOn(_ r: OutdoorRoute) -> Bool {
        switch r {
        case .area(let s, _), .lift(let s, _, _, _), .place(let s, _, _, _), .way(let s): return addons.isEnabled(s == .ski ? .ski : .mtb)
        case .hikes, .hike: return addons.isEnabled(.hiking)
        case .skiDay: return addons.isEnabled(.ski)
        }
    }

    private func updateTrip() {
        let j = app.journeys
        var planned: SportTripPlanner.Trip?
        if j.phase == .loaded, j.isOwnTrip, let from = j.plannedFrom, let to = j.plannedTo, let best = j.bestID.flatMap(j.journey(id:)) {
            planned = .init(from: from, to: to, query: j.query, plans: SportPlans(journeys: j.journeys, walk: j.walkOnly, best: best), vias: j.vias.map { SportVia($0) })
        }
        for s in outdoors.sports { s.trip.update(planned, detour: j.detour, otherIsOn: addons.isEnabled(s.addon == .ski ? .mtb : .ski)) }
    }

    private func showRegion() {
        guard let b = app.map.visibleBounds else { return }
        let box = SportBox(b.west, b.south, b.east, b.north), zoom = app.map.zoom
        for s in outdoors.sports { s.store.show(box, zoom: zoom) }
        // (the size only tells swisstopo how fine to look)
        let perDegree = 512 * pow(2, zoom) / 360
        func points(_ v: Double) -> Int { Int(min(2000, max(100, v * perDegree))) }
        outdoors.hikes.show(box, zoom: zoom, width: points(b.east - b.west), height: points((b.north - b.south) / cos((b.north + b.south) / 2 * .pi / 180)))
    }
}

extension View {
    /// The ski, bike and hiking add-ons' stores (see `OutdoorStores`).
    func outdoorStores(_ app: AppModel) -> some View { modifier(OutdoorStores(app: app)) }
}

extension SportTripPlanner {
    static func engine(_ app: AppModel) -> Plan {
        let plan = journeys(app)
        return { from, to, query, vias in (try? await plan(from, to, JourneyTimeQuery(date: query.date), vias)) ?? nil }
    }

    /// Plans with the engine and the traveller's settings, as the journeys on screen are (`JourneyTrip`); nil: it finds none.
    static func journeys(_ app: AppModel) -> (_ from: SportTripPlace, _ to: SportTripPlace, _ q: JourneyTimeQuery, _ vias: [SportVia]) async throws -> SportPlans? {
        let engine = JourneyEngine(app.kante)
        return { from, to, query, vias in
            let settings = app.settings.settings
            let trip = JourneyTrip(from: JourneyEnd(from), to: JourneyEnd(to), query: query,
                                   vias: vias.map { JourneyVia(place: JourneyEnd($0.place), stayS: Int(max(0, $0.stayS))) },
                                   options: settings.planOptions, lessOutside: settings.lessOutside)
            return try await trip.plan(engine, shelter: .bundled).result.map { SportPlans(journeys: $0.list, walk: $0.walk, best: $0.best) }
        }
    }
}
