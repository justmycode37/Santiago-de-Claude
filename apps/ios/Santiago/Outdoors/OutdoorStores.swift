import SwiftUI

/// The three outdoor add-ons' stores.
@Observable
final class Outdoors {
    let ski: SportStore
    let bike: SportStore
    let hikes = HikeStore()
    let skiTrip: SportTripPlanner
    let bikeTrip: SportTripPlanner
    /// "Ski route" and "Bike route" on a place's card.
    private let skiPlaces: SportPlaceActions, bikePlaces: SportPlaceActions
    @ObservationIgnored private let app: AppModel

    /// - Parameter files: what the ski and bike areas are read from
    init(app: AppModel, files: SiteFiles = .live) {
        self.app = app
        /// Your position, when it is not older than a quarter of an hour.
        func you() -> SportPoint? {
            app.location.location
                .flatMap { $0.timestamp.timeIntervalSinceNow > -900 ? SportPoint($0.coordinate) : nil }
        }
        ski = SportStore(.ski, files: files, you: you)
        bike = SportStore(.mtb, files: files, you: you)
        func trip(_ store: SportStore) -> SportTripPlanner {
            SportTripPlanner(store: store, plan: SportTripPlanner.engine(app), onDetour: app.journeys.timesOnDetour) {
                app.journeys.take($0)
            }
        }
        skiTrip = trip(ski)
        bikeTrip = trip(bike)
        skiPlaces = SportPlaceActions(app: app, store: ski)
        bikePlaces = SportPlaceActions(app: app, store: bike)
        hikes.walkKmh = { app.settings.settings.walkKmh }
        hikes.recentFixes = { app.location.recentFixes.compactMap(LiveFix.init) }
    }

    /// What the ski and bike add-ons want the position for: your dot on the right run, and the day that is measured. (Roughly known it says
    /// nothing of either.)
    func locationNeeds(isPrecise: Bool) -> Set<LocationNeed> {
        guard isPrecise else { return [] }
        return [ski, bike].reduce(into: hikes.isAround && !app.map.isAway ? [.measure] : []) { needs, s in
            if s.showsYou, !app.map.isAway || openMap != nil { needs.insert(.measure) }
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
            let height = l.verticalAccuracy > 0 && l.verticalAccuracy <= 30 ? l.altitude : nil,
                age = -l.timestamp.timeIntervalSinceNow
            for s in [ski, bike] { s.position(
                fix,
                height: height,
                ageS: age,
                simulated: l.sourceInformation?.isSimulatedBySoftware == true
            ) }
            hikes.position(fix)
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
    func show(_ map: OpenMap) {
        openMap = map
    }

    func store(_ sport: Sport) -> SportStore {
        sport == .ski ? ski : bike
    }
    var sports: [(store: SportStore, trip: SportTripPlanner, places: SportPlaceActions, addon: Addon)] { [
        (ski, skiTrip, skiPlaces, .ski),
        (bike, bikeTrip, bikePlaces, .mtb)
    ] }

    /// The piste map open over everything.
    var openMap: OpenMap? { get { app.pisteMap } set { app.pisteMap = newValue } }
    /// Asked for in a sheet that has to go first (the map's layers).
    @ObservationIgnored var nextMap: OpenMap?
    func openNextMap() {
        guard let next = nextMap else { return }
        (openMap, nextMap) = (next, nil)
    }
    struct OpenMap: Identifiable {
        var area: SportAreaInfo
        var map: PisteMap
        var id: URL { map.url }
    }

    /// Around a trail or an area on the map: clear of the map's buttons.
    static let mapPadding: CGFloat = 64

    // MARK: Ski day

    /// That of an area, for as long as its page is open anywhere (also under a journey that was opened from it). It starts where the trip does,
    /// else where you are; also while a journey is followed, whose start lies behind you.
    func skiDay(_ id: String) -> SkiDayStore? {
        if let day, day.areaID == id { return day }
        guard let lifts = ski.lifts else { return nil }
        let start = app.journeys.followedID == nil ? app.from
            .flatMap { $0.kind == .currentLocation ? nil : JourneyEnd($0) } : nil
        let new = SkiDayStore(id, from: start, lifts: lifts, services: .live(app, ski))
        day?.close()
        day = new
        return new
    }
    func closeSkiDay() {
        day?.close()
        day = nil
    }
    @ObservationIgnored private var day: SkiDayStore?

    /// The add-ons' layers, under the journey (MapPage).
    func addLayers(_ app: AppModel) {
        app.map.add(HikeMapLayer(app: app, store: hikes))
        app.map.add(SportMapLayer(app: app, store: ski))
        app.map.add(SportMapLayer(app: app, store: bike, ski: ski))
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

    init(app: AppModel, files: SiteFiles = .live) {
        self.app = app
        _outdoors = State(initialValue: Outdoors(app: app, files: files))
    }

    private struct Trip: Equatable {
        var answers: Int
        var trip: Int
        var detour: TripDetour?
        var isOwn: Bool
        var on: [Bool]
    }

    private var on: [Bool] { [addons.isEnabled(.ski), addons.isEnabled(.mtb), addons.isEnabled(.hiking)] }
    private var trip: Trip { Trip(
        answers: app.journeys.answers,
        trip: app.journeys.tripNumber,
        detour: app.journeys.detour,
        isOwn: app.journeys.isOwnTrip,
        on: on
    ) }

    /// What the way shown means for the journey it is part of.
    private struct Way: Equatable { var side: TripSide?, seconds: Double? }
    private func way(_ s: SportStore) -> Way {
        Way(side: s.way?.trip, seconds: s.way?.route?.seconds)
    }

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
            .onChange(of: outdoors.locationNeeds(isPrecise: app.location.isPrecise), initial: true) { _, needs in
                app.location.want(
                    needs,
                    for: "outdoors"
                )
            }
            .onChange(of: app.location.isAuthorized && app.location.isPrecise, initial: true) { _, may in
                outdoors.hikes.know(may)
            }
            .onChange(of: app.journeys.isOnline) { _, isOnline in
                if isOnline { for s in [outdoors.ski, outdoors.bike] { Task { await s.readAgain() } } }
            }
            .onChange(of: outdoors.ski.recorder.isOn) { _, _ in outdoors.ski.wake() }
            .onChange(of: outdoors.bike.recorder.isOn) { _, _ in outdoors.bike.wake() }
            .onChange(of: scenePhase) { _, phase in
                for s in [outdoors.ski, outdoors.bike] {
                    // (.inactive too: swiped away from there, the app may not hear of the background)
                    if phase == .active { s.wake() } else { s.recorder.save() }
                }
                // (a hike under way: its times were those from before the phone was locked. Once the position service knows that the app is in front.)
                if phase == .active, outdoors.hikes.underway != nil {
                    outdoors.hikes.look(at: AppClock.now)
                    Task { app.location.renew() }
                }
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
            .onChange(of: app.paths) { old, new in follow(old.everywhere, new.everywhere) }
            .onChange(of: outdoors.ski.isShown) { _, _ in showWay(outdoors.ski) }
            .onChange(of: outdoors.bike.isShown) { _, _ in showWay(outdoors.bike) }
            .onChange(of: outdoors.hikes.fit) { _, _ in showHike() }
            .onOpenURL { if $0.isFileURL { receive($0) } }
    }

    /// A GPX file from another app.
    private func receive(_ url: URL) {
        let isOn = addons.isEnabled(.hiking)
        Task {
            // (its page, or the add-ons, are in the sheet under them; what went wrong is said in an alert)
            await app.uncovered()
            if !isOn { app.open(.addons) }
            await outdoors.hikes.receive(url, isOn: isOn)
        }
    }

    // MARK: The sheet and the map in step

    /// A way or a hike goes from the map with its screen.
    private func follow(_ old: [SheetRoute], _ new: [SheetRoute]) {
        func left(_ route: OutdoorRoute) -> Bool {
            old.contains(.outdoor(route)) && !new.contains(.outdoor(route))
        }
        for s in outdoors.sports.map(\.store) where left(.way(s.sport)) && s.isShown {
            if s.way?.trip == nil { s.close() } else { s.isShown = false }
        }
        if !new.contains(where: \.isSkiDay) { outdoors.closeSkiDay() }
        let hikes = outdoors.hikes, isList = new.contains(.outdoor(.hikes))
        if !isList { hikes.closeList() }
        if let shown = hikes.shown, !new.contains(.outdoor(.hike(shown.id))) { hikes.close() } else if hikes.isLoading,
                                                                                                       !new
                                                                                                           .contains(
                                                                                                               where: \.isHike
                                                                                                           )
        {
            hikes.close()
        }
        if isList, !hikes.isListOpen { hikes.openList() }
    }

    /// The part of a journey that was tapped, or a way that is over.
    private func showWay(_ s: SportStore) {
        let route = SheetRoute.outdoor(.way(s.sport))
        if s.isShown {
            if !app.mapPath.contains(route) { app.open(route) }
        } else {
            app.paths.removeAll { $0 == route }
        }
    }

    /// A GPX file was opened: its page, over the list.
    private func showHike() {
        guard let hike = outdoors.hikes.shown, !app.mapPath.contains(.outdoor(.hike(hike.id))) else { return }
        app.freeMap(ofList: true)
        app.page = .map
        app.path = [.outdoor(.hikes), .outdoor(.hike(hike.id))]
        app.searching = false
        if app.detent == .peek { app.detent = .half }
    }

    private func switchAddons() {
        for s in outdoors.sports {
            let isOn = addons.isEnabled(s.addon)
            s.store.setOn(isOn)
            if isOn { tripAddons.add(s.trip); placeAddons.add(s.places) }
            else { tripAddons.remove(s.trip); placeAddons.remove(s.places) }
        }
        if addons.isEnabled(.hiking) {
            Task { await outdoors.hikes.readWaiting() }
        } else {
            outdoors.hikes.closeList()
            outdoors.hikes.close()
        }
        app.paths.removeAll { if case .outdoor(let r) = $0 { return !isOn(r) } else { return false } }
        updateTrip()
    }

    private func isOn(_ r: OutdoorRoute) -> Bool {
        switch r {
        case .area(let s, _), .lift(let s, _, _), .place(let s, _, _),
             .way(let s): return addons.isEnabled(s == .ski ? .ski : .mtb)
        case .skiDay: return addons.isEnabled(.ski)
        case .hikes, .hike: return addons.isEnabled(.hiking)
        }
    }

    private func updateTrip() {
        let j = app.journeys
        var planned: SportTripPlanner.Trip?
        if j.phase == .loaded, j.isOwnTrip, let from = j.plannedFrom, let to = j.plannedTo,
           let best = j.bestID.flatMap(j.journey(id:))
        {
            planned = .init(
                from: from,
                to: to,
                query: j.query,
                plans: SportPlans(journeys: j.journeys, walk: j.walkOnly, best: best),
                vias: (j.via?.all ?? []).map { SportVia($0) }
            )
        }
        for s in outdoors.sports { s.trip.update(
            planned,
            detour: j.detour,
            otherIsOn: addons.isEnabled(s.addon == .ski ? .mtb : .ski)
        ) }
    }

    private func showRegion() {
        guard let b = app.map.visibleBounds else { return }
        let box = SportBox(b.west, b.south, b.east, b.north), zoom = app.map.zoom
        for s in outdoors.sports { s.store.show(box, zoom: zoom) }
        // (the size only tells swisstopo how fine to look)
        let perDegree = 512 * pow(2, zoom) / 360
        func points(_ v: Double) -> Int {
            Int(min(2000, max(100, v * perDegree)))
        }
        outdoors.hikes.show(
            box,
            zoom: zoom,
            width: points(b.east - b.west),
            height: points((b.north - b.south) / cos((b.north + b.south) / 2 * .pi / 180))
        )
    }
}

extension View {
    /// The ski, bike and hiking add-ons' stores (see `OutdoorStores`).
    func outdoorStores(_ app: AppModel, files: SiteFiles = .live) -> some View {
        modifier(OutdoorStores(
            app: app,
            files: files
        ))
    }
}

extension SportTripPlanner {
    /// Plans with the engine and the traveller's settings, as the journeys on screen are (`JourneyTrip`).
    static func engine(_ app: AppModel) -> Plan {
        let engine = JourneyEngine(app.kante)
        return { from, to, query, vias in
            let settings = app.settings.settings
            let trip = JourneyTrip(
                from: JourneyEnd(from),
                to: JourneyEnd(to),
                query: JourneyTimeQuery(date: query.date),
                via: .chain(vias.map { JourneyVia(place: JourneyEnd($0.place), stayS: Int(max(0, $0.stayS))) }),
                options: settings.planOptions,
                lessOutside: settings.lessOutside,
                preferences: settings.routePreferences
            )
            guard let r = try? await trip.plan(engine).result else { return nil }
            return SportPlans(journeys: r.list, walk: r.walk, best: r.best)
        }
    }
}

extension SkiDayStore.Services {
    static func live(_ app: AppModel, _ ski: SportStore) -> Self {
        let engine = JourneyEngine(app.kante)
        func here() -> JourneyEnd? {
            let l = app.location
            return (l.isSimulated ? l.location : SkiDay.start(at: l.location, isPrecise: l.isPrecise)).map { JourneyEnd(
                title: JourneyEnd.yourLocation,
                at: $0.coordinate
            ) }
        }
        return Self(
            area: { id in await ski.ready(); return await ski.load(id) },
            stops: { _ in
                guard let pack = await PlatformStore.shared.pack() else { return { _ in nil } }
                return { p in
                    let near = pack.stops(near: p.coordinate, within: SkiDay.stopM).filter { $0.stop.mode != .cable }
                    return SkiDay.Stop(
                        metres: near.first?.distance ?? .infinity,
                        hasTrain: near.contains { $0.stop.mode == .train }
                    )
                }
            },
            here: here,
            awaitHere: {
                guard app.location.isAuthorized, !app.location.isCurrent else { return }
                app.location.renew()
                _ = await StartPosition.wait { app.location.isCurrent }
            },
            plan: { from, to, query in
                let s = app.settings.settings
                return try await JourneyTrip(
                    from: from,
                    to: to,
                    query: query,
                    options: s.planOptions,
                    lessOutside: s.lessOutside,
                    preferences: s.routePreferences
                ).plan(engine).result
            },
            home: { from, to, day in
                let s = app.settings.settings
                return try await JourneyPlanner(plan: engine.plan)
                    .lastConnection(
                        from: from.coordinate,
                        to: to.coordinate,
                        toKanteID: to.kanteID,
                        date: day,
                        options: s.planOptions,
                        preferences: s.routePreferences
                    )
            },
            maxWalkMin: { app.settings.settings.effective.maxWalkMin },
            trouble: { app.journeys.reason($0) }
        )
    }
}

nonisolated extension JourneyEnd {
    init(_ p: SportTripPlace) {
        self.init(title: p.title, at: p.point.coordinate, kanteID: p.id)
    }
}

nonisolated extension SportVia {
    init(_ v: JourneyVia) {
        self.init(
            place: SportTripPlace(title: v.place.title, point: SportPoint(v.place.coordinate), id: v.place.kanteID),
            stayS: Double(v.stayS)
        )
    }
}
