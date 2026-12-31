import CoreLocation
import MapKit
import Observation
import SwiftUI

/// The live vehicles on the map (apps/web/src/app/live-vehicles.ts): from zoom 14 when Settings has them on, local snapshots
/// every 15 s when available; while a journey is tracked, only the vehicles of its rides
/// at any zoom. Which of them are on the map, and how each glides between two answers, is the shared fleet's (`VehicleLayout`).
@Observable
final class LiveVehiclesStore {
    /// The vehicles of the last answers, for the map (`VehicleLayer`).
    private(set) var vehicles: [MapVehicle] = []
    /// Where each is shown now: moved on by the map on every frame, and here once a second for the card and the camera.
    let layout = VehicleLayout()
    /// The one the phone is in: drawn where the phone is.
    let own: OwnVehicle
    /// The vehicle whose card is open (`tripID|serviceDate`).
    var selectedKey: String?
    /// The one tapped on the map: followed as near as the map is.
    private(set) var tappedKey: String?
    /// The vehicle the camera follows.
    private(set) var followedKey: String? { didSet { if followedKey != oldValue { update() } } }
    /// The line whose vehicles alone are shown, at any zoom, within the part of the map it was found in.
    private(set) var line: LineSearch.Group?
    /// The trip of the vehicle whose card is open, or that is followed.
    private(set) var trip: Trip?

    /// What `GetTrip` says of a vehicle, asked again every 30 s.
    struct Trip {
        let key: String
        var trip: Kante_V1_Trip?
        /// On the engine's clock.
        var at = 0.0
        var failure: VehicleStatus.Failure?
        fileprivate let opened = ContinuousClock.now
    }
    /// The vehicle you are on while a trip is followed: ringed like the followed one, without moving the camera.
    var mineKey: String?
    /// How many vehicles are known (for the card's "not on the map").
    var knownCount: Int { vehicles.count }

    // MARK: Tuning

    /// From this zoom in vehicles are shown.
    static let minZoom = VehicleLook.minZoom
    /// How often the camera that follows one is moved on, and whether the answers still come is looked at.
    static let tickSeconds = 1.0

    // MARK: Internals

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let kante: KanteClient
    /// The vehicles as the engine last said them, for the card.
    @ObservationIgnored private var answers: [String: Kante_V1_Vehicle] = [:]
    /// engine time − this device's clock (s), as the last answer says it; the engine's clock never goes back.
    @ObservationIgnored private let clock: EngineClock
    @ObservationIgnored private var watched: Set<String>?
    @ObservationIgnored private var watchedView: LiveBox?
    /// The vehicle of the ride under way, by itself: on the map whether an answer has it or not.
    @ObservationIgnored private var planned: (plan: OwnPlan, vehicle: MapVehicle)?
    @ObservationIgnored private var planning: Task<Void, Never>?
    /// The one they are in, as it was last heard of.
    @ObservationIgnored private var mine: MapVehicle?
    @ObservationIgnored private var box: LiveBox.Cover?
    @ObservationIgnored private var localBox = true
    @ObservationIgnored private var transport = FeedWire.Mode.stop
    @ObservationIgnored private var mode = ""
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var camTask: Task<Void, Never>?
    /// What the camera does for the one followed: goes along with it, glides after where its times have it, stands where it starts or ended.
    private enum Cam { case none, along, glides, stands(CLLocationCoordinate2D) }
    @ObservationIgnored private var cam = Cam.none
    @ObservationIgnored private var approach = VehicleApproach()
    @ObservationIgnored private var tripTask: Task<Void, Never>?
    @ObservationIgnored private var active = true
    @ObservationIgnored private let makes = VehicleMakes()
    @ObservationIgnored private let ways: TrackWays
    @ObservationIgnored private let roads = MapRoads()
    @ObservationIgnored private var sectorsAt: [String: PlatformPack.Detail.Sector] = [:]

    /// - Parameter kante: nil: the engine the app asks
    init(app: AppModel, kante: KanteClient? = nil, clock: EngineClock = EngineClock(), ways: TrackWays = .app) {
        (self.clock, self.ways) = (clock, ways)
        self.app = app
        self.kante = kante ?? app.kante
        own = OwnVehicle(map: app.map, clock: clock, layout: layout)
        own.goes = { [weak location = app.location] in location?.want($0 ? [.vehicle] : [], for: "own") }
        app.location.listen("own") { [own] in own.take($0) }
        layout.waysWait = { [roads] in MainActor.assumeIsolated { roads.lay() } }
    }

    // MARK: What is wanted

    /// Whether the map shows them now: Settings has them on and the map is seen and close enough, or a journey's rides are watched.
    private var wanted: Bool {
        // (those of a followed trip, too, are for the map alone. Awake behind another page it is only making its picture: nothing begins for that, and what is
        // under way goes on until it sleeps, for a short look at another page)
        guard active, !app.map.isAsleep, !app.map.isAway || box != nil else { return false }
        return watched != nil || line != nil || followedKey != nil || showsAll
    }
    /// Settings has them on, and the map is close enough for all of them: also while a journey is followed.
    private var showsAll: Bool {
        app.settings.settings.liveVehicles && app.map.viewport != nil && app.map.region != nil && app.map.zoom >= Self
            .minZoom
    }
    /// Only these are on the map: those of the journey that is followed, seen from further off than all of them are shown.
    private var only: Set<String>? { line == nil && !showsAll ? watched : nil }

    /// Called whenever the map has moved, Settings changed or the app came back: polling is kept, moved to the
    /// new box, or stopped.
    func update() {
        // (the card is on the map's page: nobody reads it while the map sleeps)
        if app.map.isAsleep { tripTask?.cancel(); tripTask = nil } else if !app.map.isAway, tripTask == nil,
                                                                           let trip { ask(trip.key) }
        guard wanted else {
            isReady = false
            if box != nil || !vehicles.isEmpty { stop() }
            return
        }
        getReady()
        let trips = only, view: LiveBox
        if let b = line?.box { view = LiveBox(south: b.south, west: b.west, north: b.north, east: b.east) }
        else if let trips, !trips.isEmpty, let v = watchedView { view = v } else if let r = app.map.region {
            view = LiveBox(LiveRegion(
                latitude: r.center.latitude,
                longitude: r.center.longitude,
                latitudeDelta: r.span.latitudeDelta,
                longitudeDelta: r.span.longitudeDelta
            ))
        } else { return }
        let mode = line.map { "line:\($0.id)" } ?? trips
            .map { "trips:" + $0.sorted().joined(separator: ",") } ??
            (app.settings.settings.liveVehicles ? "map" : "one:\(followedKey ?? "")")
        // Only a public map may request additional data files. A followed ride may still have a box from an earlier fix.
        let localBox = line != nil || watched != nil || followedKey != nil || !app.publicPlaceMap
        let isGoing = mode == "map" && own.isGoing
        let selection = feed(for: localBox)
        let next = view.cover(had: mode == self.mode ? box : nil, goes: isGoing)
        // (still covered: polling goes on as it is)
        if !selection.cancel, mode == self.mode, localBox == self.localBox, let box, next == box { return }
        // (from the journey's vehicles to all and back what both have stays where it is)
        let isJourney = watched != nil && line == nil && !self.mode.isEmpty && !self.mode.hasPrefix("line:")
        if mode == self.mode || isJourney { cancelFetching() } else { stop() }
        self.mode = mode
        if isJourney, let trips { leaveOut(but: trips) }
        self.localBox = localBox
        box = next
        guard let next else { return }
        generation += 1
        let id = generation
        beginFeed(selection.mode, next.box, id)
        startTicking()
    }

    /// The survey of the tracks takes longer to read than the ways of the first trains to lay: read once each time the map begins to show them, but not in the way of its first frame.
    private func getReady() {
        guard !isReady, app.map.hasDrawn, app.settings.settings.liveVehicles else { return }
        isReady = true
        Task(priority: .utility) { [ways] in await ways.getReady() }
    }
    @ObservationIgnored private var isReady = false

    /// The app goes to the background (no point in moving vehicles nobody sees) or comes back.
    func setActive(_ on: Bool) {
        guard on != active else { return on ? update() : () }
        active = on
        if on {
            update()
            if followedKey != nil {
                approach.isUnseen = true
                moveCamera()
            }
        } else {
            isReady = false
            stop()
            Task { [ways] in await ways.leave() }
            // (a followed journey keeps the app running: nothing here is of use to it)
            tripTask?.cancel()
            camTask?.cancel()
            (tripTask, camTask) = (nil, nil)
        }
    }
    /// Something is asked for or moved again and again.
    var isBusy: Bool { [pollTask, tickTask, tripTask, camTask].contains { $0 != nil } }

    /// Only the vehicles of these trips (`tripID|serviceDate`), at any zoom, in or around `view`; nil: the map's again.
    func watch(trips: Set<String>?, view: LiveBox? = nil) {
        guard watched != trips || watchedView != view else { return }
        watched = trips
        watchedView = view
        if line != nil { return }
        if trips == nil, !showsAll || !active { mode = ""; stop() }
        update()
    }
    /// The others go from the map at once, not with the next answer.
    private func leaveOut(but trips: Set<String>) {
        let left = vehicles.filter { trips.contains($0.id) || $0.id == followedKey || $0.id == lasting?.id }
        guard left.count < vehicles.count else { return }
        answers = answers.filter { trips.contains($0.key) || $0.key == followedKey }
        vehicles = left
    }

    /// The ride under way, whose vehicle is always on the map while the trip is watched, and is taken for the one they are in before any other; nil: none is.
    func plan(_ p: OwnPlan?) {
        planning?.cancel()
        planning = nil
        guard let p else {
            guard planned != nil else { return }
            let id = planned!.vehicle.id
            planned = nil
            own.plan(nil)
            if answers[id] == nil { vehicles.removeAll { $0.id == id } }
            return
        }
        planning = Task { [weak self, ways] in
            let hops = OwnPlan.alone(await ways.lay(OwnPlan.linked(p.hops)))
            guard let self, !Task.isCancelled, let first = hops.first else { return }
            var laid = p
            laid.hops = hops
            let make = makes.of(
                mode: p.line.mode,
                category: p.line.category,
                operator: p.line.operator,
                name: p.line.name,
                near: first.from,
                trip: p.id
            )
            planned = (
                laid,
                MapVehicle(
                    id: p.id,
                    hop: first,
                    make: make,
                    line: ShownLine(p.line, to: p.headsign),
                    headsign: p.headsign,
                    live: p.isLive
                )
            )
            own.plan(.init(
                id: p.id,
                hops: hops,
                length: make.length,
                isLive: p.isLive,
                follows: p.follows,
                isSure: p.isSure,
                from: p.from,
                to: p.to
            ))
            vehicles = withLasting(vehicles)
        }
    }
    /// The one that is on the map whether an answer has it or not: that of the ride under way, else the one they are in.
    private var lasting: MapVehicle? {
        guard active, line == nil else { return nil }
        if watched != nil, let planned { return planned.vehicle }
        return box != nil && mode == "map" && mine?.id == own.id ? mine : nil
    }
    private var held: Set<String> {
        var all = Set([lasting?.id].compactMap(\.self))
        #if DEBUG
            all.formUnion(crowded)
        #endif
        return all
    }
    /// With that one, where the answers do not have it.
    private func withLasting(_ all: [MapVehicle]) -> [MapVehicle] {
        guard var v = lasting, answers[v.id] == nil else { return all }
        var out = all.filter { $0.id != v.id }
        let hops = planned.flatMap { $0.vehicle.id == v.id ? $0.plan.hops : nil } ?? []
        guard let hop = OwnPlan.hop(hops, at: engineNow()) ?? own.tracker.ride
            .flatMap({ $0.id == v.id ? $0.way.hop(at: $0.middle)?.hop : nil }) else { return out }
        v.hop = hop
        out.append(v)
        return out
    }

    /// Shows a line's vehicles alone ("Tram 6" in the search); nil: the map's again.
    func show(line group: LineSearch.Group?) {
        guard line?.id != group?.id else { return }
        line = group
        lineAnswered = false
        stop()
        update()
    }
    /// Those of the line shown: as they were found until its first answer, then as last heard (none after a while without the map: those found may be long gone).
    var lineVehicles: [Kante_V1_Vehicle] { lineAnswered ? vehicles.compactMap { answers[$0.id] } : line?.vehicles ?? []
    }
    private var lineAnswered = false

    /// Counts how often it was all begun anew: an answer from before is nothing to go by.
    @ObservationIgnored private var starts = 0
    private func cancelFetching() {
        transport = .stop
        pollTask?.cancel()
        pollTask = nil
    }

    func stop() {
        cancelFetching()
        starts += 1
        tickTask?.cancel()
        tickTask = nil
        generation += 1
        box = nil
        mode = ""
        clear()
    }

    private func feed(for local: Bool) -> FeedWire.Selection {
        let publicView = !local && line == nil && watched == nil && followedKey == nil && app.publicPlaceMap
        return FeedWire.select(publicView: publicView, current: transport)
    }

    private func beginFeed(_ next: FeedWire.Mode, _ box: LiveBox, _ id: Int) {
        guard id == generation, next != .stop else { return }
        transport = next
        pollTask = Task { [weak self] in
            var failures: UInt32 = 0
            while !Task.isCancelled {
                guard let self, id == generation else { return }
                let selection = feed(for: localBox)
                guard selection.mode != .stop else { cancelFetching(); return }
                transport = selection.mode
                var request = Kante_V1_VehiclesRequest()
                request.bbox = box.proto
                let answer = if selection.mode == .cached { try? await kante.cachedVehicles(request) }
                else { try? await kante.vehicles(request) }
                guard id == generation, !Task.isCancelled else { return }
                if feed(for: localBox).cancel { continue }
                let pause = FeedWire.polled(
                    failures: failures,
                    ok: answer != nil,
                    empty: answer?.vehicles.isEmpty == true
                )
                failures = pause.failures
                if let answer { await apply(answer, id) }
                try? await Task.sleep(for: .milliseconds(pause.waitMs))
            }
        }
    }

    // MARK: Answers

    private func apply(_ answer: Kante_V1_VehiclesResponse, _ id: Int) async {
        let now = AppClock.now
        let t = answer.t > 0 ? Double(answer.t) : now.timeIntervalSince1970
        clock.note(engine: t, device: now.timeIntervalSince1970)
        var list = answer.vehicles.filter { v in
            if v.tripKey == followedKey { return true }
            if let line { return v.hasLine && LineSearch.key(v.line) == line.id }
            return only?
                .contains(v.tripKey) ?? (app.settings.settings.liveVehicles || watched?.contains(v.tripKey) == true)
        }
        // As many as a phone draws smoothly, the nearest the view's middle first, and who stays though this answer has them not.
        let places = list.map { v in (v.hasPoint && !v.point.isZero ? v.point : v.from).coordinate }
        layout.held = held
        guard let kept = layout.answer(
            scope: "\(mode)#\(starts)#\(AppClock.shared.era)", time: answer.t > 0 ? t : nil,
            clock: CACurrentMediaTime(),
            at: app.map.region?.center ?? places.first ?? .init(),
            rows: zip(list, places).map { .init(id: $0.tripKey, at: $1, isKept: isKept($0.tripKey)) }
        ) else { return }
        list = kept.show.map { list[$0] }
        // From further off the map has only the journey's; but who is not in its train may be in another one.
        others = watched != nil && own.isLooking ? near(answer, t, besides: Set(list.map(\.tripKey))) : []
        // (of the journey under way "Get off" and the Live Activity go by the times as they were told: one truth for all of them)
        let hops = list.map { v in
            var hop = VehicleHop(v, t: t)
            let isRidden = v.tripKey == mineKey || v.tripKey == own.id || watched?.contains(v.tripKey) == true
            if !isRidden { hop.likely = .init(v) }
            return hop
        }
        guard hops.contains(where: { TrackNet.lays($0.mode) }) else { return show(list, hops, kept.keep) }
        // What runs on rails is on the drawn ones, and a train goes over the points to its platform, from the first moment it is seen. The others do not wait for that when the map has none yet.
        if vehicles.isEmpty, case let others = zip(list, hops).filter({ !TrackNet.lays($1.mode) }),
           !others.isEmpty
        { show(
            others.map(\.0),
            others.map(\.1),
            []
        ) }
        // (the one they are in and those of their journey first: they do not wait for the tracks of all that go by)
        let first = zip(list, hops).filter { isKept($0.0.tripKey) }
        if !first.isEmpty, first.count < list.count {
            let laid = await ways.lay(first.map(\.1))
            guard id == generation, !Task.isCancelled else { return }
            renew(made(first.map(\.0), laid))
        }
        let laid = await ways.lay(hops)
        guard id == generation, !Task.isCancelled else { return }
        MapCost.time("v answer") { show(list, laid, kept.keep) }
    }

    /// Never left out, however many there are: the one followed or open, the one they are in and those of their journey.
    private func isKept(_ trip: String) -> Bool {
        trip == followedKey || trip == selectedKey || trip == own.id || trip == mineKey || watched?
            .contains(trip) == true
    }

    /// Those of an answer near the phone that the map does not have.
    @ObservationIgnored private var others: [OwnTracker.Near] = []
    private func near(_ answer: Kante_V1_VehiclesResponse, _ t: Double, besides: Set<String>) -> [OwnTracker.Near] {
        guard let here = app.location.location?.coordinate else { return [] }
        let lat = 0.04, lon = lat / max(0.2, cos(here.latitude * .pi / 180))
        return answer.vehicles.compactMap { v in
            let (a, b) = (v.from.coordinate, v.to.coordinate)
            guard !besides.contains(v.tripKey), min(a.latitude, b.latitude) - lat < here.latitude, max(
                a.latitude,
                b.latitude
            ) + lat > here.latitude, min(a.longitude, b.longitude) - lon < here.longitude, max(
                a.longitude,
                b.longitude
            ) + lon > here.longitude else { return nil }
            let make = makes.of(
                mode: v.line.mode,
                category: v.line.category,
                operator: v.line.operator,
                name: v.line.name,
                near: a,
                trip: v.tripKey
            )
            var hop = VehicleHop(v, t: t)
            hop.likely = .init(v)
            return .init(
                id: v.tripKey,
                hop: hop,
                length: make.length,
                isLive: v.liveInfo.state != .stale && v.liveInfo.state != .timetable
            )
        }
    }

    /// What the map has of some vehicles, and what is known of the one they are in, before the rest of the answer is ready.
    private func renew(_ some: [MapVehicle]) {
        let new = Dictionary(some.map { ($0.id, $0) }) { a, _ in a }, had = Set(vehicles.map(\.id))
        vehicles = vehicles.map { new[$0.id] ?? $0 } + some.filter { !had.contains($0.id) }
        own.know(some)
        if let v = new[own.id ?? ""] { mine = v }
        tick()
    }

    private func made(_ list: [Kante_V1_Vehicle], _ hops: [VehicleHop]) -> [MapVehicle] {
        zip(list, hops).map { v, hop in
            MapVehicle(
                id: v.tripKey,
                hop: hop,
                make: makes.of(
                    mode: v.line.mode,
                    category: v.line.category,
                    operator: v.line.operator,
                    name: v.line.name,
                    near: (v.hasPoint && !v.point.isZero ? v.point : v.from).coordinate,
                    trip: v.tripKey
                ),
                line: ShownLine(v.line, to: v.headsign),
                headsign: v.headsign,
                live: v.liveInfo.state != .stale && v.liveInfo.state != .timetable,
                extra: v.extra
            )
        }
    }

    private func show(_ list: [Kante_V1_Vehicle], _ hops: [VehicleHop], _ kept: Set<String>) {
        if line != nil, !lineAnswered { lineAnswered = true }
        for v in list { answers[v.tripKey] = v }
        let new = Set(list.map(\.tripKey))
        vehicles = made(list, hops) + vehicles.filter { kept.contains($0.id) && !new.contains($0.id) }
        #if DEBUG
            if let n = Self.crowd {
                vehicles = Self.crowd(of: n, vehicles, but: watched ?? [])
                crowded = Set(vehicles.map(\.id))
            }
        #endif
        let keys = Set(vehicles.map(\.id))
        answers = answers.filter { keys.contains($0.key) }
        // (who is in the vehicle of their journey is not looked for in the others beside it)
        own.know(
            watched.map { w in own.isLooking ? vehicles : vehicles.filter { w.contains($0.id) } } ?? vehicles,
            others: others
        )
        if let v = vehicles.first(where: { $0.id == own.id }) { mine = v }
        vehicles = withLasting(vehicles)
        tick()
    }

    #if DEBUG
        /// So many are known, whatever the time of day, to measure what they cost (`WorldScenes`): the last ones are left out, or all go again some seconds behind themselves.
        static var crowd: Int?
        @ObservationIgnored private var crowded = Set<String>()
        private static func crowd(of n: Int, _ all: [MapVehicle], but own: Set<String>) -> [MapVehicle] {
            // (nobody sits in one of ten that are all theirs)
            let mine = all.filter { own.contains($0.id) },
                real = all.filter { !$0.id.contains("~") && !own.contains($0.id) }
            guard !real.isEmpty else { return mine }
            return mine + (0 ..< max(0, n - mine.count)).map { i in
                var v = real[i % real.count]
                let k = i / real.count
                guard k > 0 else { return v }
                v.id += "~\(k)"
                v.hop.dep += Double(25 * k)
                v.hop.arr += Double(25 * k)
                v.hop.t = v.hop.t.map { $0 + Double(25 * k) }
                return v
            }
        }
    #endif

    private func clear() {
        answers = [:]
        let left = withLasting([])
        layout.keep(Set(left.map(\.id)))
        if !vehicles.isEmpty || !left.isEmpty { vehicles = left }
    }

    // MARK: Moving

    private func startTicking() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tickSeconds))
                guard let self, !Task.isCancelled else { return }
                tick()
            }
        }
    }

    /// The engine's clock now (unix s), never going back.
    func engineNow() -> Double {
        clock.now(device: AppClock.now.timeIntervalSince1970)
    }

    private static let nowhere = LiveBox(south: 0, west: 0, north: 0, east: 0)
    private func tick() {
        // (it goes on from hop to hop without them)
        if let id = lasting?.id, answers[id] == nil, case let all = withLasting(vehicles),
           all.count != vehicles.count || all.last?.hop.nextSeq != vehicles.last?.hop.nextSeq || all.last?.hop
               .standing != vehicles.last?.hop.standing { vehicles = all }
        layout.held = held
        // (the map does the rest)
        layout.step(
            vehicles,
            at: engineNow(),
            clock: CACurrentMediaTime(),
            focus: followedKey ?? selectedKey,
            view: Self.nowhere
        )
        if !layout.lost.isEmpty {
            vehicles.removeAll { layout.lost.contains($0.id) }
            answers = answers.filter { !layout.lost.contains($0.key) }
        }
    }

    // MARK: A vehicle

    /// The vehicle as the engine last said it, for its card.
    func vehicle(_ key: String) -> Kante_V1_Vehicle? {
        answers[key]
    }

    /// Where the one followed is drawn in the frame to come: the camera is there.
    private func followed() -> CLLocationCoordinate2D? {
        guard let key = followedKey, let v = vehicles.first(where: { $0.id == key }) else { return nil }
        layout.step(one: v, at: engineNow(), clock: CACurrentMediaTime())
        return layout.middle(of: v)
    }

    /// Where they are in the vehicle they are in, as it is drawn in the frame to come: the camera of their trip is there. nil: none, or the map does not have it.
    func carried() -> CLLocationCoordinate2D? {
        guard let id = own.id, let v = vehicles.first(where: { $0.id == id }) else { return nil }
        layout.step(one: v, at: engineNow(), clock: CACurrentMediaTime())
        return layout.isGoing(id) || own.isComing ? own.place() : layout.middle(
            of: v,
            ahead: app.map.carried?.metres ?? 0
        )
    }

    /// Where it is shown now.
    func coordinate(of key: String) -> CLLocationCoordinate2D? {
        layout.mark(key)?.coordinate
    }

    /// Its card opens: its trip is asked for now and every 30 s, until `close(_:)`.
    func open(_ key: String) {
        selectedKey = key
        guard trip?.key != key else { return }
        trip = Trip(key: key)
        ask(key)
    }
    private func ask(_ key: String) {
        tripTask?.cancel()
        tripTask = nil
        guard active else { return }
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init), kante = kante
        guard parts.count == 2 else { return }
        tripTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    // (what is known of it live is not replaced by the timetable)
                    let r = Kante_V1_TripRequest.with { $0.id = parts[0]; $0.date = parts[1] },
                        isKnown = self?.trip?.trip != nil
                    let t = try await isKnown ? kante.liveTrip(r) : kante.trip(r)
                    guard let self, !Task.isCancelled, trip?.key == key else { return }
                    (trip!.trip, trip!.at, trip!.failure) = (t, engineNow(), nil)
                } catch {
                    guard let self, !Task.isCancelled, trip?.key == key else { return }
                    let why = (error as? KanteError)?.reason
                    trip!.failure = why == .refused ? .refused : why == .off ? .off : .down
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
    func close(_ key: String) {
        if tappedKey == key { tappedKey = nil }
        guard selectedKey == key else { return }
        selectedKey = nil
        if followedKey == key { stopFollowing() }
        tripTask?.cancel()
        (tripTask, trip) = (nil, nil)
    }

    /// What its card says of it now, and where it is by its times where the live map does not have it. `board`: the stop it is looked at from.
    func status(of key: String, board: UInt32?) -> VehicleStatus
        .Said
    {
        status(of: key, board: board, isNew: isNew(key))
    }
    private func status(of key: String, board: UInt32?, isNew: Bool) -> VehicleStatus.Said {
        let t = trip?.key == key ? trip : nil, v = coordinate(of: key) == nil ? nil : answers[key]
        let known = VehicleStatus.Known(
            vehicle: v,
            age: layout.mark(key)?.stale == true ? 1 : 0,
            trip: t?.trip,
            tripAt: t?.at ?? 0,
            failure: t?.failure,
            board: board,
            isNew: isNew
        )
        return VehicleStatus.said(known, now: engineNow())
    }
    private func isNew(_ key: String) -> Bool {
        trip
            .map { $0.key != key || ContinuousClock.now - $0.opened < .seconds(1.5) } ?? true
    }

    /// Follows a vehicle with the camera, in the middle of what the sheet leaves free, until `stopFollowing()` or the traveller moves or turns the
    /// map; a pinch or a tilt keeps it.
    func follow(_ key: String) {
        app.map.takeCamera(self, losesTo: [.pan, .rotate]) { [weak self] in self?.endFollowing() }
        followedKey = key
        cam = .none
        approach = VehicleApproach(
            zoom: tappedKey == key ? nil : max(app.map.chosenZoom, Self.nearZoom),
            moves: app.map.moves
        )
        moveCamera()
    }
    private func moveCamera() {
        camTask?.cancel()
        camTask = nil
        guard active else { return }
        camTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let map = self?.app.map else { return }
                if !map.isSeen {
                    self?.approach.isUnseen = true
                    await map.comesInSight()
                    continue
                }
                self?.followCamera()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stopFollowing() {
        endFollowing()
        app.map.releaseCamera(self)
    }
    private func endFollowing() {
        camTask?.cancel()
        (camTask, followedKey, cam) = (nil, nil, .none)
    }

    /// Looks now and then at what is known of where it is; the camera itself goes with it in every frame (`MapModel.goAlong`).
    private func followCamera() {
        guard active, let key = followedKey else { return }
        let now = CACurrentMediaTime()
        approach.moved(app.map.moves, at: now)
        if vehicles.contains(where: { $0.id == key }) {
            // (the host puts what it goes along with where it belongs by itself)
            if case .along = cam { approach.isUnseen = false; return }
            if approach.isUnseen {
                if let p = followed() { app.map.setCamera(center: p, zoom: approach.zoom, duration: 0, by: self) }
                approach.isUnseen = false
            } else if approach.isOnItsWay(at: now) { return }
            cam = .along
            app.map.goAlong(zoom: approach.zoom, by: self) { [weak self] in
                guard let self, case .along = cam else { return nil }
                return followed()
            }
        } else if let p = status(of: key, board: nil, isNew: false).place {
            cam = .glides
            guard let move = approach.next(at: now) else { return }
            app.map.setCamera(
                center: p,
                zoom: approach.zoom,
                duration: move == .atOnce ? 0 : 1,
                curve: move == .even ? .linear : .smooth,
                by: self
            )
        } else if let trip, let t = trip.trip, let at = VehicleStatus.stand(
            t,
            age: engineNow() - trip.at,
            isNew: isNew(key)
        ) {
            if case .stands(let was) = cam, was.isSame(as: at) { return }
            cam = .stands(at)
            app.map.setCamera(center: at, zoom: Self.nearZoom, duration: approach.isUnseen ? 0 : 0.9, by: self)
            approach.isUnseen = false
        } else {
            // Nobody knows where it is now (no network, or the last answers are from before the phone was put away): the map stays where it is.
            if case .stands = cam { return }
            cam = .none
            approach.lose()
        }
    }
    /// How near the map goes to one that was chosen in a list.
    private static let nearZoom = 16.0
}

extension LiveVehiclesStore: VehicleSource {
    var focusedVehicle: String? { followedKey ?? mineKey }
    var stepsOthersBack: Bool { followedKey != nil }
    var openVehicle: String? { selectedKey }
    var showsAtAnyZoom: Bool { only != nil || line != nil || followedKey != nil }

    /// The map's own knowledge, once it is read: where the trams halt, and the tunnels.
    func know(_ stops: PlatformPack?, _ tunnels: RailTunnels?) {
        if let marks = stops?.detail.tramMarks {
            layout.bodies.stopMark = { p, line in
                guard let m = marks["\(Int((p.longitude * 1e5).rounded())),\(Int((p.latitude * 1e5).rounded()))"]?[
                    line
                ],
                    m.count == 2 else { return nil }
                return CLLocationCoordinate2D(latitude: Double(m[1]) / 1e5, longitude: Double(m[0]) / 1e5)
            }
        }
        sectorsAt = stops?.detail.sectors ?? [:]
        if let tunnels { layout.tunnels = tunnels }
    }

    func sectors(at p: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] {
        (sectorsAt["\(Int((p.longitude * 1e5).rounded())),\(Int((p.latitude * 1e5).rounded()))"]?.points ?? []).map {
            ($0.letter, CLLocationCoordinate2D(latitude: Double($0.y) / 1e5, longitude: Double($0.x) / 1e5))
        }
    }

    func isSeen(_ view: LiveBox, _ camera: MapCameraFrame, clock: Double) {
        roads.look(view, at: camera.center, zoom: camera.zoom, isTilted: camera.pitch > 3, clock: clock)
    }

    func vehicleTapped(_ id: String) {
        (selectedKey, tappedKey) = (id, id)
        if case .vehicle? = app.mapPath.last { app.paths[.map].removeLast() }
        app.open(.vehicle(id))
    }
}
