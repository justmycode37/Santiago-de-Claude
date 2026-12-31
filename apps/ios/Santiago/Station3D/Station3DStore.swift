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
    private(set) var scene: StationScene?
    private(set) var route: Route?
    /// The step or floor shown, and what moves.
    private(set) var state = StationScene.State()
    private(set) var showsAll = false
    private(set) var showsBuildings = false
    private(set) var sources = ""
    /// What the station announces for the day of the way (works, closed tracks).
    private(set) var announcements: [String] = []
    /// The journey has a walk through this layout, found or not.
    private(set) var hasJourneyWalk = false

    // you
    private(set) var user = StationYou()
    var following: Bool { state.following }

    // the trains
    private(set) var rides: [StationRide] = []
    private(set) var travelClass = UserDefaults.standard.integer(forKey: classKey) == 1 ? 1 : 2
    private static let classKey = "santiago.station3d.class"
    @ObservationIgnored private let loader: Station3DLoader
    @ObservationIgnored private let planner: CoachPlanner
    @ObservationIgnored private var asked = 0
    private struct Doors: Equatable { var from: StationRouter.StopRef?; var to: StationRouter.StopRef? }
    @ObservationIgnored private var aimed: Doors?

    // Find your way
    private(set) var choices: StationChoices?
    private(set) var picked: StationChoices.Goal?
    private(set) var pickNote: String?
    /// "Other way" was asked for.
    private(set) var exploring = false
    private var chosenStart: String?

    /// The way that was asked for, until it is shown.
    @ObservationIgnored private var next: Route?
    @ObservationIgnored private var isDark = false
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

    func open(isDark: Bool, textScale: Double) async {
        phase = .loading
        self.isDark = isDark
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
            let scene = StationScene(key: key, isDark: self.isDark, textScale: textScale, platform: platform,
                                     loader: loader)
            scene.onChange = { [weak self] in self?.changed($0) }
            // (it reads its own files meanwhile)
            (self.model, self.scene) = (model, scene)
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

            go(first)
            if first == nil, let end = request.to ?? request.from,
               let level = level(of: end, in: model) { scene.act(.floor(model.levels.floor(of: level))) }
            if model.layout == nil {
                choices = await Self.choices(model, day: request.day)
                announcements = await Self.announcements(model, day: request.day)
            }
            // (closed meanwhile: the trains' tasks would come after `close`, and nobody would end them)
            try Task.checkCancellation()
            // (it is drawn as soon as its view is on the screen)
            while !isShown { try await Task.sleep(for: .milliseconds(30)) }
            guard state.failed == nil else { phase = Self.unreadable; return }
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

    func set(dark: Bool) {
        isDark = dark
        scene?.show(dark: dark)
    }

    func close() {
        asked += 1
        work.forEach { $0.cancel() }
        work = []
        // (its view goes with the screen)
        scene?.onChange = { _ in }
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

    /// Another way is to be shown. Only once it is do the steps and the indoor position go by it.
    private func go(_ r: Route?, stays: Bool = false) {
        next = r
        scene?.show(r, stays: stays)
    }
    /// The way that was asked for last is there, or why it is not.
    private var isShown: Bool { state.failed != nil || state.ready && state.way == scene?.asked }

    private func changed(_ s: StationScene.State) {
        let isNew = s.way != state.way && s.way == scene?.asked
        if isNew { route = next }
        if let i = s.step, i == (route?.steps.count ?? 0) - 1, state.step != i { lastStepAt = CACurrentMediaTime() }
        state = s
        user.place = s.you
        if s.failed != nil, phase == .ready { phase = Self.unreadable }
        guard isNew else { return }
        if phase == .ready { showTrains() }
        if let session { Task { await session.start(of: route) } }
    }

    func act(_ what: StationScene.Deed) {
        scene?.act(what)
    }
    func play() {
        act(state.playing ? .pause : .play)
    }
    func toggleFirstPerson() {
        let on = !state.firstPerson
        act(.eye(on))
        if on { act(.play) }
    }
    func toggleAll() {
        showsAll.toggle()
        scene?.set(all: showsAll)
    }
    func toggleBuildings() {
        showsBuildings.toggle()
        scene?.set(buildings: showsBuildings)
    }
    func show(floor id: Double) {
        act(state.floor == id ? .whole : .floor(id))
    }
    func follow() {
        let on = !following
        act(.follow(on))
        if on { act(.locate) }
    }
    /// Done, on the last step: false when it had only just come up under the finger. On a way you picked, back to the choice.
    func finish() -> Bool {
        guard CACurrentMediaTime() - lastStepAt >= 0.5 else { return false }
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
        go(r)
    }
    func otherWay() {
        (picked, pickNote, exploring) = (nil, nil, true)
        go(nil)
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
        guard let model else { return }
        rides = StationRide.rides(of: request)
        guard !rides.isEmpty else { return }
        for i in rides.indices { rides[i].place(in: model) }
        showTrains()
        overviewAgain()
        for r in rides where r.train.isTrain {
            work.append(Task {
                guard var shown = await loading[r.id]?.value, !Task.isCancelled else { return }
                // (it could not be had while the station was being read: once more, with the question about the coach)
                if shown.retry { shown = await TrainFormationStore.shared.load(r.train) }
                guard !Task.isCancelled else { return }
                update(r.id) { $0.shown = shown }
                await drawTrains()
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
            update(role) { ($0.plan, $0.planned) = (p, true) }
            await drawTrains()
        })
    }
    private func drawTrains() async {
        guard let model else { return }
        for i in rides.indices { rides[i].place(in: model) }
        showTrains()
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
        go(r, stays: true)
    }
    private func showTrains() {
        guard let model else { return }
        let all = rides.compactMap(\.vehicle)
        scene?.show(all + StationVehicle.usual(model, route, shown: all))
    }
    private func overviewAgain() {
        if !state.moved, route != nil, isWhole, !isBusy, !following,
           rides.contains(where: { $0.layout?.cars.isEmpty == false }) { act(.whole) }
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

    private func show(_ fix: StationYou.Fix) {
        user.fix = fix
        scene?.show(fix)
    }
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
                    show(.init(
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
               let fix = await s.news(now: ProcessInfo.processInfo.systemUptime) { show(fix) }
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
