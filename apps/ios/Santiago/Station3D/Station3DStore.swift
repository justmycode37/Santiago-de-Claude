import CoreLocation
import SwiftUI

/// One opening of the 3D station view: the station and its way, the trains at its ends, "Find your way", and where you are
/// (station-view.ts). `Station3DScreen` shows it.
@Observable
final class Station3DStore {
    typealias Route = StationRouter.Route
    typealias Endpoint = StationRouter.Endpoint
    enum Phase: Equatable { case loading, failed(String, canRetry: Bool), ready }

    let request: Station3DRequest
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let kante: KanteClient

    private(set) var phase = Phase.loading
    private(set) var title: String
    private(set) var model: Station3D.Model?
    private(set) var controller: StationSceneController?
    private(set) var route: Route?
    /// The step or floor shown, and what moves.
    private(set) var state = StationSceneController.State()
    private(set) var showsAll = false
    private(set) var showsBuildings = false
    private(set) var sources = ""
    /// What the station announces for the day of the way (works, closed tracks).
    private(set) var announcements: [String] = []
    /// The journey has a walk through this layout, found or not.
    private(set) var hasJourneyWalk = false

    // you
    private(set) var user = StationFollower.State()
    private(set) var following = false

    // the trains
    private(set) var rides: [StationRide] = []
    private(set) var travelClass = UserDefaults.standard.integer(forKey: classKey) == 1 ? 1 : 2
    private static let classKey = "santiago.station3d.class"
    @ObservationIgnored private let loader: Station3DLoader
    @ObservationIgnored private let planner: CoachPlanner
    @ObservationIgnored private var asked = 0
    private struct Doors: Equatable { var from: StationRouter.StopRef?; var to: StationRouter.StopRef? }
    @ObservationIgnored private var aimed: Doors?
    /// Where the walk that was asked for reaches the platform: the nearest door is looked for from there, whatever way is shown meanwhile. nil: it is
    /// looked for once a door is, as the walk goes on along the platform to the train (`Station3DRequest.platformEnd`).
    @ObservationIgnored private var platformEnd: Station3D.XY?
    @ObservationIgnored private var platformEnds = PlatformEnds()

    // Find your way
    private(set) var choices: StationChoices?
    private(set) var picked: StationChoices.Goal?
    private(set) var pickNote: String?
    /// "Other way" was asked for.
    private(set) var exploring = false
    private var chosenStart: String?

    @ObservationIgnored private var look = StationLook(dark: false)
    @ObservationIgnored private var session: IndoorSession?
    @ObservationIgnored private var lastStepAt = 0.0
    @ObservationIgnored private var work: [Task<Void, Never>] = []

    init(
        _ request: Station3DRequest,
        settings: SettingsStore,
        kante: KanteClient = .shared,
        loader: Station3DLoader = .shared
    ) {
        self.request = request; self.settings = settings; self.kante = kante; self.loader = loader
        planner = CoachPlanner { try? await loader.model($0) }
        // (made again with every look at the screen, on the main actor: the lists are not read for it, `open` does that)
        title = request.title ?? Station3DCatalog.ready
            .flatMap { Station3DCatalog.entry(for: request.stationID, in: $0)?.name } ?? String(localized: "Station")
    }

    var isLayout: Bool { model?.layout != nil }
    var isBusy: Bool { state.playing || state.firstPerson }
    var isWhole: Bool { state.step == nil && state.floor == nil }
    private var prefs: StationRouter.Prefs { settings.settings.stationPrefs(day: request.day) }

    // MARK: - Opening

    func open(look: StationLook, still: Bool, textScale: CGFloat) async {
        phase = .loading
        self.look = look
        let (found, name) = await Self.find(request.stationID)
        if request.title == nil, let name { title = name }
        guard let key = found else {
            phase = .failed(String(localized: "There is no 3D view of this station."), canRetry: false)
            return
        }
        let trains = loadTrains()
        do {
            let (model, solid) = try await loader.station(key)
            title = request.title ?? model.name
            var sources: [String] = []
            for a in model.attribution + solid.attribution where !sources.contains(a) { sources.append(a) }
            self.sources = sources.joined(separator: " · ")

            let platform = model.layout == nil ? nil : request.to?.ref
            let first: Route?
            if model.layout != nil {
                let walk = await journeyWalk(),
                    z = platform.flatMap { p in solid.labels.first { $0.kind == "platform" && $0.text == p }?.z }
                hasJourneyWalk = walk != nil
                first = await Self.walk(
                    walk,
                    in: model,
                    level: z.flatMap { z in model.levels.first { $0.z == z }?.id } ?? 0
                )
            } else if let from = request.from, let to = request.to {
                first = await Self.way(model, from.endpoint(in: model), to.endpoint(in: model), prefs)
            } else { first = nil }
            try Task.checkCancellation()

            let c = StationSceneController(model: model, solid: solid, look: self.look)
            (c.still, c.labelScale, c.platform) = (still, textScale, platform)
            c.onChange = { [weak self] in self?.changed($0) }
            c.onRoute = { [weak self] in self?.shown($0) }
            c.onUser = { [weak self] u, on in self?.user = u; self?.following = on }
            c.onFailure = { [weak self] in self?.phase = Self.unreadable }
            await c.setRoute(first)
            try Task.checkCancellation()
            if first == nil, let end = request.to ?? request.from,
               let level = level(of: end, in: model) { c.show(floor: model.levels.floor(of: level)) }
            (self.model, controller, route, state) = (model, c, first, c.state)
            platformEnds = PlatformEnds()
            platformEnd = request.to?.isSpot == true && model.layout == nil ? nil : first?.points.last?.xy
            // (light turned to dark meanwhile)
            await c.setLook(self.look)
            if model.layout == nil {
                choices = await Self.choices(model, day: request.day)
                announcements = await Self.announcements(model, day: request.day)
            }
            // (closed meanwhile: the trains' tasks would come after `close`, and nobody would end them)
            try Task.checkCancellation()
            guard c.failure == nil else { phase = Self.unreadable; return }
            phase = .ready
            startTrains(trains)
        } catch is CancellationError {} catch Station3DLoader.LoadError.unknownStation {
            phase = .failed(String(localized: "There is no 3D view of this station."), canRetry: false)
        } catch {
            phase = Self.unreadable
        }
    }
    private static var unreadable: Phase {
        .failed(
            String(localized: "This station’s 3D model could not be loaded. Check your connection, then try again."),
            canRetry: true
        )
    }

    func setLook(_ l: StationLook) async {
        look = l
        await controller?.setLook(l)
    }

    func close() {
        asked += 1
        work.forEach { $0.cancel() }
        work = []
        controller?.halt()
        IndoorNavigator.shared.closed(by: self)
    }

    @concurrent private static func find(_ station: String) async -> (key: String?, name: String?) {
        (Station3DCatalog.viewKey(for: station), Station3DCatalog.entry(for: station)?.name)
    }
    private func level(of end: Station3DPoint, in m: Station3D.Model) -> Double? {
        if let l = end.level { return l }
        if let n = end.number, let c = end.coordinate { return m.level(numbered: n, at: m.toLocal(c)) }
        guard let ref = end.ref else { return nil }
        let uic = end.uic.flatMap(Station3DCatalog.uic(of:)) ?? end.uic
        return m.stops.first { $0.uic == uic && (ref.isEmpty || $0.ref == ref) }?.level
    }

    @concurrent private static func way(_ m: Station3D.Model, _ a: Endpoint, _ b: Endpoint,
                                        _ p: StationRouter.Prefs) async -> Route?
    {
        StationRouter.route(m, from: a, to: b, prefs: p)
    }
    @concurrent private static func walk(_ w: StationJourneyWalk?, in m: Station3D.Model,
                                         level: Double) async -> Route?
    {
        w?.route(
            in: m,
            fallbackLevel: level
        )
    }
    @concurrent private static func platformEnd(
        of r: Station3DRequest,
        in m: Station3D.Model,
        _ p: StationRouter.Prefs
    ) async -> Station3D.XY? {
        r.platformEnd(in: m, prefs: p)
    }
    @concurrent private static func announcements(_ m: Station3D.Model, day: String?) async -> [String] {
        m.opened?.closures(on: day ?? StationRouter.today()).notices.map(\.text) ?? []
    }
    @concurrent private static func choices(_ m: Station3D.Model,
                                            day: String?) async -> StationChoices
    {
        StationChoices(
            m,
            day: day
        )
    }

    /// The journey's walk through a layout; else the engine's from here to the platform.
    private func journeyWalk() async -> StationJourneyWalk? {
        if let w = request.walk { return w }
        guard let a = request.walkFrom?.coordinate, let b = request.to?.coordinate else { return nil }
        var r = Kante_V1_WalkRequest()
        (r.from.pos, r.to.pos, r.options) = (Kante_V1_Coord(a), Kante_V1_Coord(b), settings.settings.planOptions)
        guard let w = try? await kante.planWalk(r), let p = WalkParts(w), !p.approximate, !p.noPath else { return nil }
        return JourneyStations.walk(p, boarding: true)
    }

    // MARK: - The steps

    private func changed(_ s: StationSceneController.State) {
        guard let c = controller else { return }
        if let i = s.step, i == (c.route?.steps.count ?? 0) - 1, state.step != i { lastStepAt = c.now }
        if state != s { state = s }
    }

    /// Another way is in its place: only now do the steps and the indoor position go by it.
    private func shown(_ r: Route?) {
        route = r
        if let session { Task { await session.start(of: route) } }
    }

    func play() {
        if state.playing { controller?.pause() } else { controller?.startPlaying() }
    }
    func toggleFirstPerson() async {
        guard let c = controller else { return }
        let on = !c.wish.firstPerson
        await c.setFirstPerson(on, playing: on)
    }
    func toggleAll() async {
        showsAll.toggle()
        await controller?.setShowsAll(showsAll)
    }
    /// (a plan without a model always has them)
    var hasBuildings: Bool { !isLayout && controller?.solid.shell.contains { $0.kind == "building" } ?? false }
    func toggleBuildings() async {
        showsBuildings.toggle()
        await controller?.setBuildings(showsBuildings)
    }
    func show(floor id: Double) {
        controller?.showFloor(state.floor == id ? nil : id)
    }
    func follow() {
        let on = !following
        controller?.setFollowing(on)
        if on { controller?.locate() }
    }
    /// Done, on the last step: false when it had only just come up under the finger. On a way you picked, back to the choice.
    func finish() -> Bool {
        guard let c = controller, c.now - lastStepAt >= 0.5 else { return false }
        if picked != nil { otherWay(); return false }
        return true
    }

    // MARK: - Find your way

    /// The traveller chooses: nothing is asked for that has its own two ends, or they want another way.
    var picks: Bool {
        route == nil && request
            .explore && !isLayout && (exploring || request.from == nil || request.to == nil) && !starts.isEmpty
    }
    var canPickOther: Bool { picked != nil || (request.explore && !isLayout && !exploring) }
    var starts: [StationChoices.Start] { [StationChoices.you(user)].compactMap { $0 } + (choices?.starts ?? []) }
    var start: StationChoices.Start? {
        let all = starts
        return all.first { $0.id == chosenStart } ?? all.first
    }
    func choose(start id: String) {
        chosenStart = id; pickNote = nil
    }

    func go(to goal: StationChoices.Goal) async {
        guard let model, let start else { return }
        let r = await Self.way(model, start.endpoint, goal.endpoint(from: start.at), prefs)
        guard let r else {
            pickNote = String(localized: "No way found from \(start.said) to \(goal.said).")
            return
        }
        (picked, pickNote) = (goal, nil)
        await controller?.setRoute(r)
    }
    func otherWay() {
        (picked, pickNote, exploring) = (nil, nil, true)
        work.append(Task { await controller?.setRoute(nil) })
    }

    // MARK: - The trains

    private var plan: CoachPlanner.Settings { .init(travelClass: travelClass, prefs: prefs) }

    /// Asks for the trains' coaches while the station is still being read and built. (Closed meanwhile, the answers are kept
    /// for a while: `TrainFormationStore`.)
    private func loadTrains() -> [StationTrain.Role: Task<TrainShown, Never>] {
        var all: [StationTrain.Role: Task<TrainShown, Never>] = [:]
        for t in StationRide.rides(of: request).map(\.train)
            where t.isTrain { all[t.role] = Task { await TrainFormationStore.shared.load(t) } }
        return all
    }
    private func startTrains(_ loading: [StationTrain.Role: Task<TrainShown, Never>]) {
        guard let model, let controller else { return }
        rides = StationRide.rides(of: request)
        guard !rides.isEmpty else { return }
        for i in rides.indices { rides[i].place(in: model) }
        controller.setVehicles(rides.map { ($0.id, $0.vehicle) })
        overviewAgain()
        for r in rides where r.train.isTrain {
            work.append(Task {
                guard var shown = await loading[r.id]?.value, !Task.isCancelled else { return }
                // (it could not be had while the station was being read: once more, with the question about the coach)
                if shown.retry { shown = await TrainFormationStore.shared.load(r.train) }
                guard !Task.isCancelled else { return }
                update(r.id) { $0.shown = shown }
                await door(of: r.id)
            })
            choose(coachOf: r.id)
        }
    }
    private func update(_ role: StationTrain.Role, _ change: (inout StationRide) -> Void) {
        guard let i = rides.firstIndex(where: { $0.id == role }) else { return }
        change(&rides[i])
    }
    private func ride(_ role: StationTrain.Role) -> StationRide? {
        rides.first { $0.id == role }
    }

    private func choose(coachOf role: StationTrain.Role) {
        guard let r = ride(role) else { return }
        let ask = asked, settings = plan
        work.append(Task {
            let p = await planner.plan(r.train, settings)
            guard ask == asked, !Task.isCancelled else { return }
            update(role) { ($0.plan, $0.planned, $0.nearestWhy) = (p, true, nil) }
            await door(of: role)
        })
    }
    /// The nearest door, where no coach of your class was found; then all is drawn again.
    private func door(of role: StationTrain.Role) async {
        if let r = ride(role), r.wantsNearestDoor, let shown = r.shown {
            let ask = asked
            var end = platformEnd
            if end == nil, let model { end = await platformEnds.end(prefs) { [request, prefs] in await Self.platformEnd(
                of: request,
                in: model,
                prefs
            ) } }
            let p = await planner.nearestDoor(
                r.train,
                plan,
                sectors: shown.sectors,
                around: end,
                coaches: shown.coaches,
                missing: r.plan?.missing
            )
            guard ask == asked, !Task.isCancelled else { return }
            if let p { update(role) { ($0.nearestWhy, $0.plan) = (r.plan?.missing, p) } }
        }
        await drawTrains()
    }
    private func drawTrains() async {
        guard let model, let controller else { return }
        for i in rides.indices { rides[i].place(in: model) }
        controller.setVehicles(rides.map { ($0.id, $0.vehicle) })
        let doors = Doors(from: ride(.alight)?.doorStop, to: ride(.board)?.doorStop)
        // (no coach of your class any more: back to the platform)
        guard doors != aimed ?? Doors(), picked == nil, !exploring, !isLayout, let from = request.from,
              let to = request.to else { return overviewAgain() }
        aimed = doors
        func end(_ p: Station3DPoint, _ d: StationRouter.StopRef?) -> Endpoint {
            d.map { .stop($0, fallback: p.coordinate.map(model.toLocal), level: p.level, number: p.number) } ?? p
                .endpoint(in: model)
        }
        guard let r = await Self.way(model, end(from, doors.from), end(to, doors.to), prefs), doors == aimed,
              picked == nil, !exploring else { return overviewAgain() }
        if isWhole && !isBusy && !following { await controller.setRoute(r, fly: false) }
        else { await controller.reaim(r) }
    }
    private func overviewAgain() {
        if let controller, !controller.moved, route != nil, isWhole, !isBusy, !following,
           rides.contains(where: { $0.layout?.cars.isEmpty == false }) { controller.whole() }
    }

    func choose(travelClass k: Int) {
        guard k != travelClass else { return }
        travelClass = k
        UserDefaults.standard.set(k, forKey: Self.classKey)
        asked += 1
        for r in rides where r.train.isTrain {
            update(r.id) { $0.planned = false }
            choose(coachOf: r.id)
        }
    }
    /// Draws this one of two that use the same track.
    func bringOut(_ role: StationTrain.Role) {
        for i in rides.indices { rides[i].hidden = rides[i].id != role }
        work.append(Task { await drawTrains() })
    }
    func say(_ r: StationRide) -> StationRideSay {
        StationRideSay(
            r,
            travelClass: travelClass,
            wheelchair: prefs.wheelchair,
            shared: rides.count > 1 && rides.contains(where: \.hidden),
            details: settings.settings.devOptions
        )
    }

    // MARK: - You

    /// Follows where you are, for as long as the view is open.
    func trackUser(_ location: LocationService) async {
        guard !Task.isCancelled, let model else { return }
        if isLayout {
            // (a layout has no floors to tell apart: the position as it comes, on the journey's way)
            while !Task.isCancelled {
                if route != nil, !IndoorNavigator.shared.isResting, let l = location.location,
                   l.horizontalAccuracy >= 0,
                   -l.timestamp.timeIntervalSinceNow < 60
                {
                    controller?.setUser(.init(
                        xy: model.toLocal(l.coordinate),
                        accuracy: l.horizontalAccuracy,
                        heading: l.course >= 0 ? l.course : nil
                    ))
                }
                try? await Task.sleep(for: .seconds(1))
            }
            return
        }
        guard let s = await IndoorNavigator.shared.opened(model, day: request.day, by: self) else { return }
        session = s
        await s.start(of: route)
        while !Task.isCancelled {
            if !IndoorNavigator.shared.isResting,
               let fix = await s.news(now: ProcessInfo.processInfo.systemUptime) { controller?.setUser(fix) }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

#if DEBUG
    extension Station3DStore {
        /// Every word a coach can have under it, in place of the trains' own coaches: for the scene `station-walk:large,words`.
        func showWords() {
            guard let model else { return }
            work.forEach { $0.cancel() }
            for i in rides.indices where rides[i].train.isTrain {
                let coaches = (0 ..< 6).map { n in
                    var c = TrainCoach(
                        id: "\(n)",
                        pos: n + 1,
                        number: n + 1,
                        sectors: [["A", "A", "B", "B", "C", "C"][n]],
                        classes: n < 3 ? .first : .second,
                        kind: .coach,
                        length: 26.5
                    )
                    (c.business, c.declassed, c.closed, c.bike) = (n == 0, n == 1 || n == 2, n == 3, n == 5)
                    return c
                }
                rides[i].shown = TrainShown(train: rides[i].train, coaches: coaches, sectors: ["A", "B", "C"])
                rides[i].planned = true
                rides[i].place(in: model)
            }
        }
    }
#endif

extension Settings {
    /// The settings as the walks through a station use them, for the day closures count for.
    func stationPrefs(day: String?) -> StationRouter.Prefs {
        let e = effective
        return .init(
            stepFree: e.stepFree,
            fewerStairs: e.fewerStairs,
            noEscalators: e.noEscalators,
            wheelchair: e.wheelchair,
            walkKmh: e.walkKmh,
            day: day
        )
    }
}
