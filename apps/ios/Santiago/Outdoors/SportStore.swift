import CoreLocation
import Foundation
import Observation

/// A ski or bike add-on at work: the areas in view for the map, the way asked for, your pace, and for skis the lifts' states and
/// the piste maps (apps/web/src/extensions/sport-area.ts). One for each add-on; it does nothing until the add-on is on.
@Observable
final class SportStore {
    let sport: Sport
    private(set) var isOn = false
    /// Every area of the country.
    private(set) var areas: [SportAreaInfo] = []
    private(set) var loaded: [String: SportArea] = [:]
    /// The areas the map draws.
    private(set) var inView: [SportArea] = []
    /// "Zermatt: runs and lifts are on the map.", once in each area you come to; the screen clears it.
    var welcome: String?
    /// The way asked for, or the add-on's part of a journey.
    private(set) var way: Way?
    /// The way's card is asked for: a way of its own always is, a journey's part once it is tapped.
    var isShown = false
    /// A start picked before there is a destination; the screen says `startPicked`.
    private(set) var picked: SportStart?
    /// The piste map of where you are.
    private(set) var pisteMap: (area: String, map: PisteMap)?

    /// Whether your speed is measured here and now, also with the phone locked.
    private(set) var watching = SportWatch.Level.off
    /// It has ended by itself: nothing was measured for long.
    private(set) var hasEnded = false
    /// `watching` has changed. (In the background SwiftUI may say nothing of it.)
    @ObservationIgnored var onWatching: (() -> Void)?
    /// The map draws the area you are in: your dot is to be on the right run.
    private(set) var showsYou = false

    let recorder: SportRecorder
    /// Skis only.
    let lifts: LiftStates?

    /// Further out than this the map shows no runs and trails.
    static let minZoom = 9.5

    private var maps: [String: [PisteMap]] = [:]
    /// They could not be read (without a network, say).
    @ObservationIgnored private var lacksMaps = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var loading: [String: Task<SportArea?, Never>] = [:]
    /// Areas asked for because you are there: once, and again when the app is started anew.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var tried: Set<String> = []
    @ObservationIgnored private var welcomed: Set<String> = []
    /// The last fix, and when you were there. (Kept in memory the app may be opened a day later, elsewhere.)
    @ObservationIgnored private var here: (point: SportPoint, at: Date)?
    /// The last fix that was looked at (its time in ms).
    @ObservationIgnored private(set) var seen: (time: Double, point: SportPoint)?
    @ObservationIgnored private var watch: SportWatch
    private let patience: SportWatch.Patience
    /// When it ends by itself, and what waits for that.
    @ObservationIgnored private var ends: ContinuousClock.Instant?
    @ObservationIgnored private var waitsUntil: ContinuousClock.Instant?
    @ObservationIgnored private var ending: Task<Void, Never>?
    @ObservationIgnored private var view: (box: SportBox, zoom: Double)?
    @ObservationIgnored private var viewNumber = 0
    @ObservationIgnored private var planNumber = 0
    private let files: SiteFiles
    private let now: () -> Date
    /// Where you are, or were not long ago.
    private let you: () -> SportPoint?

    init(
        _ sport: Sport,
        recorder: SportRecorder? = nil,
        lifts: LiftStates? = nil,
        files: SiteFiles = .live,
        patience: SportWatch.Patience = .init(),
        now: @escaping () -> Date = { AppClock.now },
        you: @escaping () -> SportPoint?
    ) {
        self.sport = sport
        self.recorder = recorder ?? SportRecorder(sport)
        self.lifts = sport == .ski ? lifts ?? LiftStates() : nil
        self.files = files
        self.patience = patience
        watch = SportWatch(patience: patience)
        self.now = now
        self.you = you
    }

    // MARK: On and off

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if on { start() } else { stop() }
    }

    private func start() {
        starting = Task { [weak self, files, sport] in
            async let list = Self.read(files, "\(sport.rawValue)/areas.json") { try SportParsing.areas($0) }
            async let maps = Self.maps(files, sport)
            let (areas, pictures) = await (list, maps)
            guard let self, !Task.isCancelled else { return }
            self.areas = areas ?? []
            (self.maps, lacksMaps) = (pictures ?? [:], pictures == nil)
            // (while little is asked for, the next fix can be long in coming)
            if let p = place { arrive(around(p)) }
            look()
            await showView()
        }
    }

    private func stop() {
        starting?.cancel()
        loading.values.forEach { $0.cancel() }
        recorder.save()
        recorder.reset()
        lifts?.forget()
        (starting, loading, areas, loaded, inView, maps, lacksMaps) = (nil, [:], [], [:], [], [:], false)
        (asked, tried, welcomed) = ([], [], [])
        (welcome, way, picked, pisteMap, isShown) = (nil, nil, nil, nil, false)
        (here, seen, watch, showsYou) = (nil, nil, SportWatch(patience: patience), false)
        settle()
        viewNumber += 1
        planNumber += 1
    }

    /// The list of areas is there. Where it could not be read, it is asked for again.
    func ready() async {
        guard isOn else { return }
        await starting?.value
        if areas.isEmpty, isOn {
            start()
            await starting?.value
        }
    }

    /// The network is back, or the app in front again: what could not be read is asked for once more, the areas in view too.
    func readAgain() async {
        await ready()
        guard isOn else { return }
        if lacksMaps, let pictures = await Self.maps(files, sport), isOn { (maps, lacksMaps) = (pictures, false) }
        asked.formIntersection(loaded.keys)
        if let p = place { arrive(around(p)) }
        await showView()
    }

    /// The lift companies' piste maps; bikes have none.
    private static func maps(_ files: SiteFiles, _ sport: Sport) async -> [String: [PisteMap]]? {
        sport == .ski ? await read(files, "ski/maps.json") { try PisteMap.parse($0) } : [:]
    }

    @concurrent
    private static func read<T: Sendable>(_ files: SiteFiles, _ path: String,
                                          _ parse: @Sendable (Data) throws -> T) async -> T?
    {
        guard let data = await files.load(path) else { return nil }
        return try? parse(data)
    }

    // MARK: Areas

    /// The areas a place is in, or within `margin` of, the nearest first.
    func areas(at p: SportPoint, margin: Double = SportGeo.margin) -> [SportAreaInfo] {
        SportAreas.at(
            areas,
            loaded: loaded,
            p,
            margin: margin
        )
    }

    func load(_ id: String) async -> SportArea? {
        if let area = loaded[id] { return area }
        if let task = loading[id] { return await task.value }
        let task = Task { [weak self, files, sport] () -> SportArea? in
            let area = await Self.read(files, "\(sport.rawValue)/\(id).json") { try SportParsing.area(
                $0,
                id: id,
                sport: sport
            ) }
            guard let self, !Task.isCancelled, isOn else { return nil }
            loading[id] = nil
            if let area { loaded[id] = area }
            return area
        }
        loading[id] = task
        return await task.value
    }

    /// Those of them that could be loaded.
    func load(_ list: [SportAreaInfo]) async -> [SportArea] {
        let tasks = list.map { a in Task { await load(a.id) } }
        var out: [SportArea] = []
        for t in tasks { if let a = await t.value { out.append(a) } }
        return out
    }

    /// The map settled.
    func show(_ box: SportBox, zoom: Double) {
        view = (box, zoom)
        look()
        if isOn { Task { await showView() } }
    }

    private func showView() async {
        viewNumber += 1
        let number = viewNumber
        guard let view, view.zoom >= Self.minZoom else { return }
        let have = await load(areas.filter { $0.box.intersects(view.box) })
        guard number == viewNumber, isOn else { return }
        if !inView.elementsEqual(have, by: ===) { inView = have }
        if let lifts { for a in have { Task { await lifts.status(of: a) } } }
    }

    /// The lift company's piste maps of an area.
    func pisteMaps(_ area: String) -> [PisteMap] {
        maps[area] ?? []
    }

    // MARK: Where you are

    var position: SportPoint? { you() }
    var isPositionKnown: Bool { you() != nil }
    /// Where you are, also while only this store has heard of it.
    private var place: SportPoint? {
        you() ?? here.flatMap { abs(now().timeIntervalSince($0.at)) <= SportWatch.oldS ? $0.point : nil }
    }
    private func around(_ p: SportPoint, within m: Double = SportGeo.reachM) -> SportAround {
        SportAround(areas, loaded: loaded, p, margin: max(SportGeo.reachM, m) / SportGeo.mPerDeg, sport)
    }

    /// Every fix, as it comes.
    /// - Parameters:
    ///   - height: metres above the sea, where the phone knows it well
    ///   - ageS: how old it is. An old one is where you were: with it the time would run from then.
    func position(_ fix: LiveFix, height: Double? = nil, ageS: Double = 0, simulated: Bool) {
        guard isOn, ageS <= SportWatch.oldS else { return }
        let p = SportPoint(fix.coordinate)
        here = (p, now() - ageS)
        let measures = recorder.isOn && !isStoppedToday
        guard isNews(fix, p, isMeasured: measures && watch.level != .rest) else { return }
        seen = (fix.time, p)
        // (one pass over the area's lines, a few thousand pieces, for all that is asked of them)
        let around = around(p, within: measures ? watch.reachM(accuracy: fix.accuracy) ?? 0 : 0)
        arrive(around)
        let snap = around.at(margin: sport.snapM / SportGeo.mPerDeg),
            area = ask(snap) ? snap.first.flatMap { loaded[$0.id] } : nil
        look(
            fix,
            around,
            height: height,
            measured: measures && recorder.record(
                fix,
                in: area,
                sight: area.flatMap { around.sight(of: $0.id) },
                simulated: simulated
            )
        )
        // A way without a start waits for you to be known, or to come to its area.
        if let way, way.from == nil, !way.isLoading, now() >= again, way.areas.contains(where: { $0.box.contains(
            p,
            margin: SportGeo.margin
        ) }) { plan() }
    }

    /// Whether a fix is worth looking at: each while your speed is measured, else (in a hut, or for the map only) once you moved or a
    /// while has passed. Rough ones say nothing of your speed.
    private func isNews(_ fix: LiveFix, _ p: SportPoint, isMeasured: Bool) -> Bool {
        guard let seen, !isMeasured || fix.accuracy > SportWatch.vagueM,
              (0 ..< SportWatch.restS * 1000).contains(fix.time - seen.time) else { return true }
        return SportGeo.distM(seen.point, p) > SportWatch.restM
    }

    /// The app is opened, or the recorder switched on or off.
    func wake() {
        wake(isAsked: false)
    }

    private func wake(isAsked: Bool) {
        guard isOn else { return }
        watch.begin()
        // (without a network an area's file, or the list of them, could not be loaded: now perhaps it can)
        asked.formIntersection(loaded.keys)
        if areas.isEmpty || lacksMaps { Task { await readAgain() } }
        if let p = place { _ = ask(areas(at: p)) }
        look(isAsked: isAsked)
    }

    /// Whether you are on board while a journey is followed. The app's root sets it.
    @ObservationIgnored var isAboard: () -> Bool = { false }
    /// The saved Home. The app's root sets it.
    @ObservationIgnored var home: () -> SportPoint? = { nil }
    /// Nothing begins at night, when you sleep beside a run, nor on a train that passes one. (What goes on goes on: some ski and sledge at night.)
    private var mayBegin: Bool { !(hour >= 23 || hour < 6) && !isAboard() }
    private var hour: Int { SwissTime.calendar.component(.hour, from: now()) }

    /// Stopped by hand: not measured again today, however often the app is opened.
    var isStoppedToday: Bool { recorder.isOn && recorder.stoppedOn.map { $0 == SwissTime.date(now()) } == true }

    func stopMeasuring() {
        recorder.stoppedOn = SwissTime.date(now())
        recorder.reset()
        look()
    }

    func measureAgain() {
        recorder.stoppedOn = nil
        wake(isAsked: true)
    }

    /// Whether you are where something is to be measured, or shown closely.
    /// `isAsked`: "Measure again" was tapped, at night too.
    private func look(
        _ fix: LiveFix? = nil,
        _ around: SportAround? = nil,
        height: Double? = nil,
        measured: Bool = false,
        isAsked: Bool = false
    ) {
        guard isOn else { return }
        let p = fix.map { SportPoint($0.coordinate) } ?? place
        if recorder.isOn, !isStoppedToday {
            // (without a fix, how accurate the place is is not known: it may begin there, but only a fix can say that you left)
            let near = p.flatMap { p in watch.reachM(accuracy: fix?.accuracy ?? 0).map { m in (around ?? self.around(
                p,
                within: m
            )).isNear(within: m) } }
            let isHome = p
                .flatMap { p in home().map { SportGeo.distM($0, p) <= SportWatch.homeM + (fix?.accuracy ?? 0) } } ==
                true
            watch.step(
                isNear: near,
                fix: fix,
                height: height,
                isInside: p.map { p in areas.contains { $0.box.contains(p) } } == true,
                isHome: isHome,
                measured: measured,
                mayBegin: isAsked || watch.level != .off || mayBegin
            )
        } else {
            watch = SportWatch(patience: patience)
        }
        settle()
        let shows = p
            .map { p in
                view.map { $0.zoom >= Self.minZoom && $0.box.contains(p) } == true && areas.contains { $0.box.contains(
                    p,
                    margin: SportGeo.margin
                ) }
            } == true
        if showsYou != shows { showsYou = shows }
    }

    /// What the watch says now holds, and its time runs, also while no fix comes.
    private func settle() {
        ends = watch.leftS.map { .now + .seconds($0) }
        // (put off, it is noticed as the wait is over; sooner than that, it waits anew)
        if ends.map({ $0 + .seconds(1) < waitsUntil ?? $0 }) ?? true {
            ending?.cancel()
            ending = nil
        }
        if ends != nil, ending == nil {
            waitsUntil = ends
            ending = Task { [weak self] in
                while let at = self?.ends, at > .now {
                    self?.waitsUntil = at
                    try? await Task.sleep(until: at, clock: .continuous)
                    if Task.isCancelled { return }
                }
                guard let self, !Task.isCancelled, ends != nil else { return }
                watch.end()
                settle()
            }
        }
        if hasEnded != watch.isTired { hasEnded = watch.isTired }
        guard watching != watch.level else { return }
        // (in the background the app may be stopped once no fix comes any more)
        if watch.level == .off { recorder.save() }
        watching = watch.level
        onWatching?()
    }

    private func arrive(_ around: SportAround) {
        let near = around.at(margin: SportGeo.margin)
        _ = ask(near)
        greet(around)
        let picked = PisteMap.pick(maps, areas: near.map(\.id), at: around.point)
        if picked?.area != pisteMap?.area || picked?.map != pisteMap?.map { pisteMap = picked }
    }

    /// Loads the areas you are at, once each; whether all have been.
    private func ask(_ list: [SportAreaInfo]) -> Bool {
        for a in list where loaded[a.id] == nil && asked.insert(a.id).inserted {
            Task { [weak self] in
                _ = await self?.load(a.id)
                guard let self, isOn else { return }
                tried.insert(a.id)
                if let p = place { arrive(around(p)) }
                look()
            }
        }
        return list.allSatisfy { loaded[$0.id] != nil || tried.contains($0.id) }
    }

    private func greet(_ around: SportAround) {
        let at = around.at(margin: 0)
        guard let a = at.first, ask(at), welcomed.insert(a.id).inserted else { return }
        welcome = sport.welcome(a.shortName)
    }

    // MARK: A way

    /// Where a way goes: a place, a lift, or a spot held on the map.
    struct End: Hashable, Sendable {
        var title: String
        var point: SportPoint
        /// The area it was tapped in.
        var area: String?
    }

    struct Way {
        var to: End
        /// The start picked; nil: your position.
        var start: SportStart?
        /// Before (`start`) or after (`end`) a journey, as `SportTripPlanner` has it.
        var trip: TripSide?
        /// Where it starts; nil: nowhere yet.
        fileprivate(set) var from: SportStart?
        /// The quickest at each difficulty, the easiest first.
        fileprivate(set) var options: [SportRoute] = []
        fileprivate(set) var chosen = 0
        /// The area it is in ("Zermatt").
        fileprivate(set) var area = ""
        /// Why there is no way; nil while there is one.
        fileprivate(set) var message: String?
        fileprivate(set) var isLoading = true
        /// Counts the ways the map should fit.
        fileprivate(set) var fit = 0
        /// The areas its end is in.
        fileprivate var areas: [SportAreaInfo] = []

        var route: SportRoute? { options.indices.contains(chosen) ? options[chosen] : nil }
    }

    /// The quickest way to a place, from the start picked, else from where you are.
    func go(to end: End) {
        way = Way(to: end, start: way?.trip == nil ? way?.start ?? picked : nil, fit: (way?.fit ?? 0) + 1)
        picked = nil
        isShown = true
        plan()
    }

    /// A start of your own, for the way shown or the next one asked for.
    func start(at place: String, _ p: SportPoint) {
        let start = SportStart.place(place, p)
        if way != nil, way?.trip == nil {
            way?.start = start
            way?.fit += 1
            plan()
        } else {
            close()
            picked = start
        }
    }

    /// The part of a journey, before or after it.
    func show(_ side: TripSide, to end: End, from start: SportStart?) {
        (picked, isShown) = (nil, false)
        way = Way(to: end, start: start, trip: side)
        plan()
    }

    func close() {
        planNumber += 1
        (way, picked, isShown) = (nil, nil, false)
    }

    func choose(_ option: Int) {
        if way?.options.indices.contains(option) == true { way?.chosen = option }
    }

    /// Your pace; the way shown is worked out again with it.
    var pace: SportPace {
        get { recorder.pace }
        set {
            recorder.pace = newValue
            replan()
        }
    }

    func deleteHistory() {
        recorder.delete()
        replan()
    }

    func setLiftStates(_ on: Bool) {
        lifts?.isOn = on
        if on { Task { await showView() } }
        replan()
    }

    func replan() {
        if way != nil { plan() }
    }

    /// How ways are found now: with your pace, and the waits known.
    var routing: SportRouting {
        var waits: [String: [Double]] = [:]
        if let lifts, lifts.isOn { for a in loaded.values { waits[a.id] = lifts.waits(a) } }
        return SportRouting(sport: sport, pace: pace, waits: waits)
    }

    private func plan() {
        guard let asked = way else { return }
        planNumber += 1
        let number = planNumber
        way?.isLoading = true
        Task {
            await ready()
            var near = areas(at: asked.to.point)
            let tapped = asked.to.area.flatMap { id in areas.first { $0.id == id } }
            if let tapped { near = [tapped] + near.filter { $0.id != tapped.id } }
            let have = await load(near)
            guard number == planNumber else { return }
            way?.areas = near
            // Without its files, a way is not looked for again at every fix.
            again = have.count < near.count ? now() + Self.retryS : .distantPast
            if near.isEmpty { return fail(areas.isEmpty ? sport.areaNotLoaded : sport.notInAnArea) }
            // (once its trails are known, the nearest area may be another; the one tapped stays first)
            let order = areas(at: asked.to.point).map(\.id)
            let ranked = have.sorted { a, b in
                func rank(_ x: SportArea) -> Int {
                    x.id == tapped?.id ? -1 : order.firstIndex(of: x.id) ?? order.count
                }
                return rank(a) < rank(b)
            }
            let lost = near.filter { a in !have.contains { $0.id == a.id } }, position = you()
            if let lifts, let begin = asked.start?.point ?? position {
                await lifts.ready(ranked.filter { $0.box.contains(begin, margin: SportGeo.margin) })
                guard number == planNumber else { return }
            }
            let pick = await Self.pick(
                ranked,
                lost: lost,
                start: asked.start,
                you: position,
                to: asked.to.point,
                down: asked.trip == .start,
                routing
            )
            guard number == planNumber, var w = way else { return }
            guard let pick else { return fail(sport.areaNotLoaded) }
            let before = w.fit == shownFit ? w.route?.hardest : nil
            w.from = pick.from
            w.options = pick.options
            w.area = pick.area.shortName
            w.chosen = pick.options.firstIndex { $0.hardest == before } ?? max(0, pick.options.count - 1)
            w.message = pick.options.isEmpty ? message(w, located: position != nil) : nil
            w.isLoading = false
            shownFit = w.fit
            way = w
        }
    }
    static let retryS = 60.0
    @ObservationIgnored private var again = Date.distantPast
    /// The fit of the way last found: one worked out again for the same ends keeps its difficulty.
    @ObservationIgnored private var shownFit = -1

    private func message(_ w: Way, located: Bool) -> String {
        guard let from = w.from
        else { return w.trip != nil ? sport.noStart : sport.howToStart(area: located ? w.area : nil) }
        return w.trip != nil ? sport.noWayOnTrip(from: from.title, liftStates: lifts?.isOn == true) : sport.noWay(
            from: from.title,
            picked: w.start != nil
        )
    }

    private func fail(_ text: String) {
        way?.options = []
        way?.from = nil
        way?.message = text
        way?.isLoading = false
    }

    @concurrent
    private static func pick(
        _ near: [SportArea],
        lost: [SportAreaInfo],
        start: SportStart?,
        you: SportPoint?,
        to: SportPoint,
        down: Bool,
        _ routing: SportRouting
    ) async -> SportAreas.Pick? {
        SportAreas.pick(near: near, lost: lost, start: start, you: you, margin: SportGeo.margin) { routing.options(
            $0,
            from: $1,
            to: to,
            down: down
        ) }
    }

    /// "Lifts are usually closed now.", under a way on skis asked for now.
    var closedNote: String? {
        sport == .ski && way?.trip == nil && way?.route != nil && !SportTrip
            .areLiftHours(now()) ? String(localized: "Lifts are usually closed now.") : nil
    }

    // MARK: On the map

    /// Whether a way can start where you are, or at the start picked, for a place in these areas: else "Go there" plans a journey.
    func canStart(for end: End, tripStart: SportPoint?) -> Bool {
        begins(areas(for: end), tripStart).on
    }

    private func areas(for end: End) -> [SportAreaInfo] {
        let near = areas(at: end.point)
        guard let tapped = areas.first(where: { $0.id == end.area }), !near.contains(tapped) else { return near }
        return [tapped] + near
    }

    private func begins(_ list: [SportAreaInfo], _ tripStart: SportPoint?) -> (on: Bool, outside: Bool) {
        let start = way?.trip == nil ? (way?.start ?? picked)?.point : nil, you = you()
        struct Start: Encodable {
            let bounds: [[Double]]
            let start, trip, you: [Double]?
            let margin: Double
        }
        struct Choice: Decodable { let on, outside: Bool }
        let request = Start(bounds: list.map(\.box.trailBounds), start: start?.trailPoint, trip: tripStart?.trailPoint,
                            you: you?.trailPoint, margin: SportGeo.margin)
        let choice: Choice = Rules.ask(.trails, ["start": request])!
        return (choice.on, choice.outside)
    }

    /// The area a spot held on the map can start or end a way in: on its slopes, or near its trails. nil: the usual actions.
    /// `outside`: you are elsewhere, so the spot is a place to travel to.
    func press(_ p: SportPoint, tripStart: SportPoint?) -> (area: String, outside: Bool)? {
        let list = areas(at: p)
        let area: String?
        if sport == .ski {
            area = list.first.flatMap { loaded[$0.id] }.flatMap { $0.isOnWays(p, .ski) ? $0.id : nil }
        } else {
            let near = list.compactMap { a in loaded[a.id]?.trailDistance(p).map { (id: a.id, d: $0) } }
            area = near.min { $0.d < $1.d }?.id
        }
        return area.map { ($0, begins(list, tripStart).outside) }
    }
}
