import CoreLocation
import Foundation
import Observation
import SwiftUI

/// The state of one 3D station view: the station's model and companion, the walk and the step at hand, the floor in
/// focus, the play-through and the train at the platform.
@Observable
final class Station3DViewModel {
    let key: String
    let name: String
    private(set) var model: Station3D.Model?
    private(set) var solid: Station3D.Solid?
    private(set) var loadError: String?

    // The walk
    var from: Station3DPoint?
    var to: Station3DPoint?
    private(set) var route: StationRouter.Route?
    private(set) var routeError: String?
    private(set) var routing = false
    /// The step at hand; nil: the whole way.
    var step: Int?
    private(set) var timeline: Station3DTimeline?

    // The view
    /// The floor everything above which is lifted away; nil: all floors.
    var focusLevel: Double?
    /// Floors stretched ×2.2 upwards so they read; off: true heights.
    var stretched = true
    var exaggeration: Double { stretched && !firstPerson ? 2.2 : 1 }
    /// Bumped to ask the scene to frame what is at hand again.
    private(set) var cameraTick = 0

    // The play-through
    private(set) var playing = false
    /// Seconds of real walking time along the route.
    private(set) var playTime: Double = 0
    var firstPerson = false
    private var playTask: Task<Void, Never>?
    /// About six times walking pace.
    static let playSpeed = 6.0

    // The train
    let train: Station3DTrain?
    var travelClass: Int {
        didSet { UserDefaults.standard.set(travelClass, forKey: "santiago.station3d.class"); planTrain() }
    }
    private(set) var coaches: [TrainCoach]?
    private(set) var trainMissing: TrainFormationService.Missing?
    private(set) var plan: CoachPlan.Result?
    private(set) var trainLayout: TrainLayout?
    /// The train stands there as a typical one (no formation, no timetable sectors).
    private(set) var typicalTrain = false
    private(set) var crowd: TrainCrowd.Forecast?
    private var formation: Kante_V1_Formation?
    private var otherModel: Station3D.Model?
    /// The coach door the walk is aimed at now (nil: the platform as asked for).
    private var aimedDoor: TrainLayout.Door?
    /// The train's formation is still being asked for: no plan without it yet.
    private var formationPending = false
    /// Bumped by every new route / train plan: an answer for an older one is dropped.
    private var routeGeneration = 0
    private var trainGeneration = 0

    var prefs = StationRouter.Prefs()

    init(request: Station3DRequest) {
        let key = Station3DCatalog.modelKey(for: request.stationID) ?? request.stationID
        self.key = key
        name = Station3DCatalog.entries.first { $0.key == key }?.name ?? request.stationID
        from = request.from
        to = request.to
        train = request.train
        let saved = UserDefaults.standard.integer(forKey: "santiago.station3d.class")
        travelClass = saved == 1 ? 1 : 2
    }

    // MARK: Loading

    func load(settings: Settings) async {
        prefs = StationRouter.Prefs(stepFree: settings.stepFree, fewerStairs: settings.fewerStairs, noEscalators: settings.noEscalators,
                                    wheelchair: settings.wheelchair, walkKmh: settings.walkKmh)
        guard Station3DCatalog.entries.contains(where: { $0.key == key }) else {
            loadError = Station3DLoader.LoadError.unknownStation(name).localizedDescription
            return
        }
        do {
            async let m = Station3DLoader.shared.model(key)
            async let s = Station3DLoader.shared.solid(key)
            let (model, solid) = try await (m, s)
            self.model = model
            self.solid = solid
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        formationPending = train != nil
        if from != nil || to != nil { await computeRoute() }
        if train != nil { await loadTrain() }
    }

    // MARK: The walk

    /// The platforms and ways in of the station, for picking the walk's ends.
    var choices: [(label: String, point: Station3DPoint)] {
        guard let model else { return [] }
        var out: [(String, Station3DPoint)] = model.platformRefs.map { ("Platform \($0)", .platform(uic: nil, ref: $0)) }
        var seen = Set<String>()
        for e in model.entrances where !e.name.isEmpty && seen.insert(e.name).inserted { out.append((e.name, .entrance(e.name))) }
        return out
    }

    func label(of p: Station3DPoint?) -> String {
        switch p {
        case .none: return "Choose"
        case .platform(_, let ref, let sector)?: return "Platform \(ref)" + (sector.map { " · \($0)" } ?? "")
        case .entrance(let n)?: return n
        case .coordinate?: return "Your position"
        }
    }

    func setEnds(from: Station3DPoint?, to: Station3DPoint?) {
        self.from = from
        self.to = to
        Task { await computeRoute() }
    }

    func computeRoute() async {
        stop()
        routeGeneration += 1
        let generation = routeGeneration
        aimedDoor = nil
        guard let model, let from, let to else {
            route = nil; timeline = nil; step = nil
            return
        }
        routing = true
        routeError = nil
        let a = from.endpoint(in: model), b = to.endpoint(in: model), prefs = prefs
        let r = await Task.detached(priority: .userInitiated) { StationRouter.route(model, from: a, to: b, prefs: prefs) }.value
        guard generation == routeGeneration else { return }   // the ends changed meanwhile
        routing = false
        route = r
        timeline = r.map(Station3DTimeline.init)
        step = nil
        playTime = 0
        routeError = r == nil ? "No way between these two in the model." : nil
        cameraTick += 1
        planTrain()
    }

    var currentStep: StationRouter.Step? {
        guard let route, let step, route.steps.indices.contains(step) else { return nil }
        return route.steps[step]
    }

    func go(toStep i: Int?) {
        pause()
        guard let route else { return }
        if let i { step = max(0, min(i, route.steps.count - 1)) } else { step = nil }
        playTime = timeline?.time(ofStep: step ?? 0) ?? 0
        cameraTick += 1
    }

    func next() { go(toStep: min((step ?? -1) + 1, (route?.steps.count ?? 1) - 1)) }
    func previous() { go(toStep: step.map { max(0, $0 - 1) } ?? 0) }
    func wholeWay() { firstPerson = false; go(toStep: nil) }
    func reframe() { cameraTick += 1 }

    /// The floor in view: the one chosen, else (in a step or the play-through) the highest one of the step at hand.
    var effectiveFocus: Double? {
        if let focusLevel { return focusLevel }
        if let st = currentStep, st.kind != .arrive || playing { return max(st.level, st.toLevel).rounded(.up) }
        return nil
    }

    // MARK: The play-through

    func togglePlay(reduceMotion: Bool) {
        if playing { pause() } else { play(reduceMotion: reduceMotion) }
    }

    func play(reduceMotion: Bool) {
        guard let timeline, timeline.total > 0 else { return }
        if playTime >= timeline.total - 0.01 { playTime = 0 }
        playing = true
        playTask?.cancel()
        playTask = Task { [weak self] in
            if reduceMotion {
                // step by step, every 3.5 s
                while let self, self.playing, !Task.isCancelled {
                    let n = (self.step ?? -1) + 1
                    guard let r = self.route, n < r.steps.count else { self.playing = false; break }
                    self.step = n
                    self.playTime = timeline.time(ofStep: n)
                    self.cameraTick += 1
                    try? await Task.sleep(for: .seconds(3.5))
                }
                return
            }
            var last = Date()
            while let self, self.playing, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                let now = Date()
                self.playTime = min(timeline.total, self.playTime + now.timeIntervalSince(last) * Station3DViewModel.playSpeed)
                last = now
                let s = timeline.step(at: self.playTime)
                if s != self.step { self.step = s }
                if self.playTime >= timeline.total {
                    self.playing = false
                    if let r = self.route { self.step = r.steps.count - 1 }
                }
            }
        }
    }

    func pause() {
        playing = false
        playTask?.cancel()
        playTask = nil
    }

    func stop() {
        pause()
        firstPerson = false
    }

    // MARK: The train

    private func loadTrain() async {
        guard let train else { return }
        let ride = train.ride
        async let formation = TrainFormationService.shared.formation(operatorName: ride.operatorName, number: ride.number, date: ride.date)
        async let crowd: TrainCrowd.Forecast? = {
            guard let dep = train.departure else { return nil }
            return await TrainCrowd.forecast(uic: ride.board.uic, number: ride.number, departure: dep)
        }()
        let f = await formation
        self.formation = f.formation
        trainMissing = f.missing
        self.crowd = await crowd
        // the other end's model, when it is modelled too (the coach is chosen for both ends)
        let otherEnd = train.role == .board ? ride.alight : ride.board
        if let k = otherEnd.modelKey ?? Station3DCatalog.modelKey(for: otherEnd.uic), k != key {
            otherModel = try? await Station3DLoader.shared.model(k)
        }
        formationPending = false
        planTrain()
    }

    /// Lays out the train and chooses the coach (off the main actor: it routes to every door).
    func planTrain() {
        guard let model else { return }
        trainGeneration += 1
        let generation = trainGeneration
        // while the formation is being asked for, nothing is planned (a guess would only be overwritten)
        if train != nil && formationPending { return }
        let routeEnd = route?.points.last.map { Station3D.XY($0.x, $0.y) }
        guard let train else {
            planTypicalTrain(model, routeEnd, generation)
            return
        }
        let end = train.end
        let shownAtBoard = train.role == .board
        let coaches = TrainFormation.coaches(formation, at: end.uic, toUic: shownAtBoard ? train.ride.alight.uic : nil, arriving: !shownAtBoard)
        let placed = coaches?.contains { !$0.sectors.isEmpty } == true ? coaches : nil
        if coaches != nil && placed == nil { trainMissing = .unplaced }
        self.coaches = placed ?? coaches
        // the walks at both ends of the ride: here the route's own other end
        var ride = train.ride
        let here = from.map { $0.endpoint(in: model) }, there = to.map { $0.endpoint(in: model) }
        if shownAtBoard { ride.board.walk = here; ride.board.modelKey = key } else { ride.alight.walk = there; ride.alight.modelKey = key }
        let boardModel = shownAtBoard ? model : otherModel, alightModel = shownAtBoard ? otherModel : model
        let formation = self.formation, cls = travelClass, prefs = self.prefs
        let around = routeEnd
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (CoachPlan.Result?, TrainLayout?, Bool) in
                if let placed {
                    var plan = CoachPlan.plan(ride, formation: formation, boardModel: boardModel, alightModel: alightModel, travelClass: cls, prefs: prefs)
                    if (plan == nil || plan?.coachID == nil), shownAtBoard {
                        plan = CoachPlan.nearestDoor(ride, model: model, coaches: placed, missing: plan?.missing, around: around, prefs: prefs) ?? plan
                    }
                    let layout = TrainLayout.layout(model, ref: end.ref, coaches: placed) ?? TrainLayout.layout(model, ref: end.ref, coaches: placed, approx: true)
                    return (plan, layout, false)
                }
                // no formation: the train over the timetable's sectors, else a typical one round where the way arrives
                let sectors = TrainFormation.sectorList(end.sectors)
                let plan = shownAtBoard ? CoachPlan.nearestDoor(ride, model: model, coaches: nil, missing: nil, around: around, prefs: prefs) : nil
                if !sectors.isEmpty, let l = TrainLayout.layout(model, ref: end.ref, coaches: nil, sectors: sectors) { return (plan, l, false) }
                let all = Array(Set(model.sectors.filter { StationRouter.platformKey($0.ref) == StationRouter.platformKey(end.ref) }.map(\.name))).sorted()
                let l = TrainLayout.layout(model, ref: end.ref, coaches: nil, sectors: all, around: around, maxLen: 4 * TrainLayout.coachM)
                    ?? TrainLayout.layout(model, ref: end.ref, coaches: nil, approx: true)
                return (plan, l, true)
            }.value
            guard generation == self.trainGeneration else { return }   // a newer plan is under way
            self.plan = result.0
            self.trainLayout = result.1
            self.typicalTrain = result.2 && result.0 == nil
            let door = shownAtBoard ? result.0?.board?.door : result.0?.alight?.door
            await self.aim(at: door, role: train.role, model: model, generation: generation)
        }
    }

    /// Aims the walk at the chosen coach's door, from the ends as asked for: the way to it where you board, the way
    /// from it where you get off; back to the whole platform when no coach suits. Only when the door changes.
    private func aim(at door: TrainLayout.Door?, role: Station3DTrain.Role, model: Station3D.Model, generation: Int) async {
        guard door != aimedDoor, let from, let to else { return }
        let routeGen = routeGeneration
        guard let ends = Station3DTrain.aimedEnds(from: from, to: to, role: role, door: door, model: model) else { return }
        let prefs = self.prefs
        let r = await Task.detached { StationRouter.route(model, from: ends.0, to: ends.1, prefs: prefs) }.value
        guard generation == trainGeneration, routeGen == routeGeneration, let r, !r.incomplete else { return }
        aimedDoor = door
        reaim(r)
    }

    /// A walk without a train: a typical one stands at the platform the way ends at.
    private func planTypicalTrain(_ model: Station3D.Model, _ end: Station3D.XY?, _ generation: Int) {
        guard let stop = route?.toStop, stop.isTrain, let end else { trainLayout = nil; return }
        let ref = stop.ref
        Task {
            let l = await Task.detached { () -> TrainLayout? in
                let all = Array(Set(model.sectors.filter { StationRouter.platformKey($0.ref) == StationRouter.platformKey(ref) }.map(\.name))).sorted()
                return TrainLayout.layout(model, ref: ref, coaches: nil, sectors: all, around: end, maxLen: 4 * TrainLayout.coachM)
                    ?? TrainLayout.layout(model, ref: ref, coaches: nil, approx: true)
            }.value
            guard generation == self.trainGeneration else { return }
            self.trainLayout = l
            self.typicalTrain = true
        }
    }

    /// A walk aimed anew (at a coach's door) without throwing you back to the start: the step nearest where you were.
    private func reaim(_ r: StationRouter.Route) {
        let oldStep = step
        let wasAt = timeline?.position(at: playTime)
        route = r
        timeline = Station3DTimeline(r)
        if let wasAt, oldStep != nil, let tl = timeline {
            var best = 0, bd = Double.infinity
            for (i, st) in r.steps.enumerated() {
                let p = r.points[min(st.from, r.points.count - 1)]
                let d = hypot(p.x - wasAt.x, p.y - wasAt.y) + 10 * abs(p.level - wasAt.level)
                if d < bd { bd = d; best = i }
            }
            step = best
            playTime = tl.time(ofStep: best)
        }
    }

    /// Where you are in the model (the device's position, `setUser` in the web view): on the way when within 25 m of it
    /// with an accuracy of 40 m or better (the way says which floor), else at street level; nil far from the station.
    func userPoint(_ location: CLLocation?) -> (point: Station3D.XYL, accuracy: Double)? {
        guard let model, let location, location.horizontalAccuracy >= 0 else { return nil }
        let xy = model.toLocal(location.coordinate)
        guard xy.length < 700 else { return nil }
        if let route, location.horizontalAccuracy <= 40, let near = route.nearest(to: xy), near.dist <= 25 {
            return (near.point, location.horizontalAccuracy)
        }
        return (Station3D.XYL(xy.x, xy.y, 0), location.horizontalAccuracy)
    }

    /// The chosen coach's index in the layout (to draw it in the way's yellow).
    var chosenCar: Int? {
        guard let plan else { return nil }
        return train?.role == .alight ? plan.alight?.idx : plan.board?.idx
    }
    var chosenDoor: TrainLayout.Door? {
        guard let plan else { return nil }
        return train?.role == .alight ? plan.alight?.door : plan.board?.door
    }
}
