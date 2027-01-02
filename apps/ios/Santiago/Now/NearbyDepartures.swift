import CoreLocation
import Observation
import SwiftUI

/// A stop near a point: what the Now page lists (its id is the engine's or its number).
nonisolated struct NearbyStop: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var coordinate: CLLocationCoordinate2D
    /// Metres from the point to its nearest edge.
    var distance: Double

    static func == (a: NearbyStop, b: NearbyStop) -> Bool {
        a.id == b.id
    }
    /// The distance as it is shown, to ten metres.
    var shownDistance: Double { (distance / 10).rounded() * 10 }
    func looksLike(_ s: NearbyStop) -> Bool {
        id == s.id && name == s.name && shownDistance == s.shownDistance
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var place: AppPlace {
        AppPlace(
            id: "stop:\(id)",
            name: name,
            coordinate: coordinate,
            kind: .stop,
            kanteID: id.hasPrefix("st:") ? id : Station.id(uic: id),
            symbol: "tram.fill"
        )
    }
    /// Its departures, opened from where it is listed as near: asked for as the list itself is.
    @MainActor var board: SheetRoute { .departures(place.asNearest()) }
}

/// Knows where the stops are (Map/ brings the timetable's stops with their edges).
protocol StopDirectory: AnyObject {
    /// - Parameter metres: none further than this
    func nearestStops(to c: CLLocationCoordinate2D, count: Int, within metres: Double) async -> [NearbyStop]
}

extension StopDirectory {
    func nearestStops(to c: CLLocationCoordinate2D, count: Int) async -> [NearbyStop] {
        await nearestStops(
            to: c,
            count: count,
            within: NearbyDepartures.nearM
        )
    }
}

/// The departures of the three stops nearest to you (apps/web/src/app/home.ts): the next vehicle of each line and direction, four a stop, asked
/// again every 30 s while on show, in Low Power Mode every minute. The page is drawn again only for an answer that says something else.
@Observable
final class NearbyDepartures {
    struct Stop: Identifiable {
        var stop: NearbyStop
        /// The last tries that had no answer.
        var retry = NowRetry()
        /// It is said that there are none.
        var failed: Bool { retry.isSaid() }
        var id: String { stop.id }
    }

    /// `loading` also while nobody knows where you are.
    enum Phase: Equatable { case loading, shown, noStops }

    private(set) var stops: [Stop] = []
    private(set) var phase: Phase = .loading
    /// The stops are those of a rough place: how far they are nobody knows.
    private(set) var isRough = false
    /// The stops are those of the last time (`NearbyKept`): where you are now is not known, or not looked up yet.
    private(set) var isShowingKept = false

    @ObservationIgnored private let ask: @Sendable (NearbyStop) async throws -> (
        departures: [BoardDeparture],
        raw: Kante_V1_DeparturesResponse?
    )
    /// Tells who asks for them of the boards of the last time.
    @ObservationIgnored private let learn: @Sendable ([Kante_V1_DeparturesResponse]) async -> Void
    /// Those, until somebody asks.
    @ObservationIgnored private var restoredBoards: [Kante_V1_DeparturesResponse] = []
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let secs: () -> Double
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var anchor: CLLocationCoordinate2D?
    /// How wide the place is that they were asked for, in metres; nil: exact.
    @ObservationIgnored private var circle: Double?
    /// The last board of each stop. (Not observed: a new one that says the same only makes it younger.)
    @ObservationIgnored private var kept: [String: NearbyBoard] = [:]
    @ObservationIgnored private var deletions: Int
    /// Whether they may be kept for the next start.
    @ObservationIgnored var mayKeep: () -> Bool = { false }
    /// What the last questions brought, not kept yet (`keep`).
    @ObservationIgnored private var unkept: Unkept?
    @ObservationIgnored private var keptAt: ContinuousClock.Instant?
    /// (written away from the main thread)
    @ObservationIgnored private(set) var saving: Task<Void, Never>?
    private nonisolated struct Unkept: Sendable { let answers: [
        (stop: NearbyStop, answer: Kante_V1_DeparturesResponse)
    ],
        at: Date, isRough: Bool, generation: Int
    }
    /// Counts the boards that say something else.
    private var changes = 0
    @ObservationIgnored private var requestFlow = NowRetry("nearby")

    /// How far from an exact place stops are near it, in metres (the web's NEAREST_M).
    static let nearM = 1000.0
    /// So far from the middle of a rough place stops are looked for, however wide it is: that middle can be on a lake.
    private static let farthestM = 5000.0
    /// Seconds between two questions.
    static var every: Double { ProcessInfo.processInfo.isLowPowerModeEnabled ? NearbyBoard.savingS : NearbyBoard.everyS
    }
    /// Back on the page it asks at once, but for an answer that has only just come.
    static let justS = NowRetry("nearby").view(0, back: true)?.interval ?? NearbyBoard.everyS
    /// While the page stays on show they are kept no more often than this, in seconds: some 20 KB each time.
    static let keepS = 300.0

    /// - Parameters:
    ///   - ask: the departures of a stop, which are not kept
    ///   - boards: where they are asked for else, and those are
    init(
        now: @escaping () -> Date = { AppClock.now },
        secs: @escaping () -> Double = NowRetry.clock,
        defaults: UserDefaults = .standard,
        boards: DepartureBoardLoader? = nil,
        ask: (@Sendable (NearbyStop) async throws -> [BoardDeparture])? = nil
    ) {
        (self.now, self.secs) = (now, secs)
        self.defaults = defaults
        deletions = NearbyKept.deletions(of: defaults)
        if let ask {
            self.ask = { (try await ask($0), nil) }
            learn = { _ in }
        } else {
            // (as a stop's own board: one the engine does not know has no departures, and is not asked for again; kept with those of the
            // stops that are opened, so that one of these is there at once then)
            var other: DepartureBoardLoader.Ask?
            // (this asks again by itself, and does not wait for the timetable to come)
            if boards == nil { other = { r in try await KanteClient.shared.departuresNow(r) } }
            let asks = other, loader = boards ?? DeparturesModel.shared
            self.ask = { stop in
                let station = stop.place.kanteID ?? stop.id, departures = try await loader.load(station, by: asks)
                return (departures, await loader.answer(station))
            }
            learn = { await loader.learn($0) }
        }
    }

    /// The stops and departures of the last time, for the app's first picture: with the time they are of and never as live (`NearbyBoard.isKept`), and not where you
    /// are known to be far from there. The first good place asks anew.
    func showKept(here: LatLon? = nil) {
        guard !AppClock.shared.isSimulated, stops.isEmpty else { return }
        let at = now()
        guard let snap = NearbyKept.current(defaults, now: at.timeIntervalSince1970) else { return }
        if let here, Self.isElsewhere(here, than: snap.entries.map { LatLon(lat: $0.lat, lon: $0.lon) }) { return }
        let savedDate = Date(timeIntervalSince1970: snap.at)
        var restored: [Stop] = []
        for entry in snap.entries {
            guard let response = try? Kante_V1_DeparturesResponse(serializedBytes: entry.board) else { continue }
            restoredBoards.append(response)
            let paused = !response.realtime && response.departures.contains(where: \.live)
            let board = NearbyBoard(
                departures: DepartureBoard.board(response),
                at: savedDate,
                isKept: true,
                isTimetable: !response.realtime && !paused,
                isPaused: paused
            )
            if case .departures(let services, _) = NearbyBoard.shown(board, failed: false, every: Self.every, now: at),
               !services.isEmpty
            {
                let ns = NearbyStop(
                    id: entry.id,
                    name: entry.name,
                    coordinate: CLLocationCoordinate2D(latitude: entry.lat, longitude: entry.lon),
                    distance: 0
                )
                restored.append(Stop(stop: ns))
                kept[ns.id] = board
            }
        }
        guard !restored.isEmpty else { return }
        isRough = snap.isRough
        isShowingKept = true
        stops = restored
        phase = .shown
    }

    /// Whether the heading may say "From here": those of the last time only are once you are known to be there.
    func showsHereHeading(hasFix: Bool) -> Bool {
        !isShowingKept || hasFix
    }
    var showsDistance: Bool { !isRough && !isShowingKept }

    /// How many times what is kept was deleted (observed).
    var timesDeleted: Int { NearbyKept.deletions(of: defaults) }

    /// What was kept is deleted, or of another place: it goes from the page, too.
    func dropKept() {
        if deletions != timesDeleted { (deletions, unkept, restoredBoards) = (timesDeleted, nil, []) }
        let hadKept = isShowingKept || kept.values.contains(where: \.isKept)
        guard hadKept else { return }
        kept = kept.filter { !$0.value.isKept }
        if isShowingKept || (!isStarted && kept.isEmpty) {
            stops = []
            phase = .loading
            isShowingKept = false
        }
        changes += 1
    }

    /// The place is known by now, or cannot be: those of the last time go if they are of another one.
    func validateKept(place: HereLook.Place, goodFix: CLLocation?) {
        guard isShowingKept else { return }
        if place == .missing { dropKept(); return }
        let there = stops.map { LatLon($0.stop.coordinate) }
        if let fix = goodFix, Self.isElsewhere(LatLon(fix.coordinate), than: there) { dropKept(); return }
        if case .rough(let at, let within) = place, Self.isElsewhere(at, than: there, within: within) { dropKept() }
    }
    /// None of the stops is near.
    private static func isElsewhere(_ here: LatLon, than stops: [LatLon],
                                    within: Double = 0) -> Bool
    {
        stops.allSatisfy { $0.metres(to: here) > max(
            within,
            nearM
        ) }
    }

    /// Something is shown, or was looked for.
    var isStarted: Bool { anchor != nil }

    /// How old the answers may be as the page comes back or the connection changes, in seconds. A stop without one is asked at once.
    var backAfter: Double {
        requestFlow.view(secs(), back: true, missing: stops.contains(where: \.retry.isFailing))?.interval ?? Self.justS
    }

    /// The engine on this device has opened: the stops without an answer are looked for again, and it is no more said that they have none.
    func engineOpened() {
        guard !requestFlow.pending, stops.contains(where: \.retry.isFailing) else { return }
        requestFlow.forget(at: secs())
        for i in stops.indices where stops[i].retry.isFailing { stops[i].retry = NowRetry() }
    }

    /// "Try again" at a stop without departures: it is shown as looked for until the answer is there.
    func again(_ s: Stop, near c: CLLocationCoordinate2D? = nil, directory: StopDirectory?) async {
        guard directory != nil, c != nil || isStarted else { return }
        if let i = stops.firstIndex(where: { $0.id == s.id }) { stops[i].retry = NowRetry() }
        await refresh(near: c, directory: directory, force: true)
    }

    /// While the page is on show: renewed again and again, where the traveller is by then. Not known, it is looked for as `HereLook` says.
    func run(
        _ finder: HereFinder,
        _ location: LocationService,
        directory: () -> StopDirectory?,
        rest: ((Double) async -> Void)? = nil
    ) async {
        let rest = rest ?? { await location.rest($0) }
        finder.update(location)
        // (a moment for the new fix: the last one may be from another town)
        for _ in 0 ..< Int(StartPosition.waitS)
            where location.isAuthorized && finder.place == .looking && !Task.isCancelled
        {
            await rest(HereLook.lookS)
            finder.update(location)
        }
        var after = backAfter
        while !Task.isCancelled {
            await refresh(finder, location, directory: directory(), after: after)
            // (live data may come at any moment: it is looked for sooner, all on this device)
            after = requestFlow.view(secs(), saving: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                     timetable: stops.contains { kept[$0.id]?.isTimetable == true })?.interval ?? Self
                .every
            await rest(isStarted ? NowRetry.pause(stops.map(\.retry), at: secs(), most: left(of: after)) : HereLook
                .pauseS(finder.place))
            await askMissing()
        }
        keep() // (the page was left, or the app)
    }

    /// What is left of so many seconds since the last answers (a good place may have ended the rest just before).
    private func left(of seconds: Double) -> Double {
        max(1, requestFlow.view(secs(), interval: seconds)?.wait ?? seconds)
    }

    /// For the stops near the traveller, or those in the circle they are in. (Where the place is lost on the way, in a tunnel, those of before stay:
    /// they are nearer than such a circle says. But not where they lie outside of it: that is another town.)
    func refresh(
        _ finder: HereFinder,
        _ location: LocationService,
        directory: StopDirectory?,
        after: Double = NearbyBoard.everyS,
        force: Bool = false
    ) async {
        finder.update(location)
        validateKept(place: finder.place, goodFix: location.goodFix)
        if case .rough(let at, let within) = finder.place,
           isRough || !location.isPrecise || anchor.map({ LatLon($0).metres(to: at) > within }) ?? true
        {
            await refresh(near: at.coordinate, within: within, directory: directory, after: after, force: force)
        } else { await refresh(near: location.goodFix?.coordinate, directory: directory, after: after, force: force) }
    }

    /// The last board read of a stop; nil while none has come.
    func board(_ s: Stop) -> NearbyBoard? {
        _ = changes
        return kept[s.id]
    }

    /// Renews what is shown for the stops near `c`: when it moved, when it is older than `after` seconds, or when asked to. nil, not known
    /// where that is just now: those of before. `within`: only the stops so near, in metres, as `c` is no more than the middle of a rough place.
    func refresh(
        near place: CLLocationCoordinate2D?,
        within: Double? = nil,
        directory: StopDirectory?,
        after: Double = NearbyBoard.everyS,
        force: Bool = false
    ) async {
        if deletions != timesDeleted { dropKept() }
        // (what was asked for before they were deleted is not kept either, whenever its answer comes)
        let generation = NearbyKept.generation(of: defaults)
        guard let directory, let c = place ?? anchor else { return }
        let within = place == nil ? circle : within
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let distance = anchor.map { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }
        guard let start = requestFlow.nearby(at: secs(), distance: distance,
                                             precisionChanged: (within == nil) != (circle == nil),
                                             force: force || after <= 0, interval: after),
            start.accepted else { return }
        let request = start.state.ticket
        let was = (anchor, circle)
        (anchor, circle) = (c, within)
        if stops.isEmpty, phase != .loading, start.moved { phase = .loading }
        let near = await directory.nearestStops(
            to: c,
            count: 3,
            within: within.map { min($0, Self.farthestM) } ?? Self.nearM
        )
        guard requestFlow.owns(request) else { return }
        guard !Task.isCancelled else { // (left while it was looked up: anew when the page is back)
            requestFlow.finish(request, at: secs(), cancelled: true)
            (anchor, circle) = was
            return
        }
        if isRough != (within != nil) { isRough = within != nil }
        isShowingKept = false
        guard !near.isEmpty else {
            requestFlow.finish(request, at: secs())
            stops = []; phase = .noStops; return
        }
        if !near.elementsEqual(stops, by: { $0.looksLike($1.stop) }) {
            stops = near.map { s in Stop(stop: s, retry: stops.first { $0.id == s.id }?.retry ?? NowRetry()) }
        }
        if phase != .shown { phase = .shown }
        // (only these are kept, as of the first of them: a stop without an answer now would be said to be as new as the others)
        let (answers, since) = await askFor(near, request)
        if let result = requestFlow.finish(request, at: secs(), cancelled: Task.isCancelled,
                                           allowStore: generation == NearbyKept.generation(of: defaults)),
            result.accepted
        {
            if let since, result.store {
                unkept = Unkept(
                    answers: stops.compactMap { s in answers[s.id].map { (stop: s.stop, answer: $0) } },
                    at: since,
                    isRough: within != nil,
                    generation: generation
                )
                if !Task.isCancelled { keep(atOnce: false) }
            }
        }
        if kept.count > 20 { kept = kept.filter { k, _ in stops.contains { $0.id == k } } }
    }

    /// The stops that had no answer just now, those alone (`NowRetry`). (Not kept for the next start: with the next questions they are.)
    func askMissing() async {
        let due = stops.filter { $0.retry.isDue(secs()) }.map(\.stop)
        if !due.isEmpty, !Task.isCancelled, !requestFlow.pending { _ = await askFor(due, requestFlow.ticket) }
    }

    /// The boards of these stops, side by side. `request`: a newer one makes them worthless.
    private func askFor(_ near: [NearbyStop],
                        _ request: UInt32) async -> (answers: [String: Kante_V1_DeparturesResponse], since: Date?)
    {
        var answers: [String: Kante_V1_DeparturesResponse] = [:], since: Date?
        if !restoredBoards.isEmpty {
            let boards = restoredBoards
            restoredBoards = []
            await learn(boards)
        }
        await withTaskGroup(of: NowAnswer<(departures: [BoardDeparture], raw: Kante_V1_DeparturesResponse?)>
            .self)
        { group in
            for s in near { group.addTask { [ask] in
                do { return NowAnswer(id: s.id, result: .success(try await ask(s))) } catch { return NowAnswer(
                    id: s.id,
                    result: .failure(error)
                ) }
            } }
            for await a in group {
                let id = a.id
                // (cancelled is not failed: the page was left)
                guard requestFlow.ticket == request, !Task.isCancelled,
                      let i = stops.firstIndex(where: { $0.id == id }) else { continue }
                switch a.result {
                case .success(let answer):
                    let paused = answer.raw.map { !$0.realtime && $0.departures.contains(where: \.live) } ?? false
                    let new = NearbyBoard(
                        departures: answer.departures,
                        at: now(),
                        isTimetable: answer.raw.map { !$0.realtime && !$0.departures.isEmpty && !paused } ?? false,
                        isPaused: paused
                    ), old = kept[id]
                    kept[id] = new
                    if let raw = answer.raw { (answers[id], since) = (raw, since ?? new.at) }
                    // (one that was shown with its age is live again)
                    if old
                        .map({
                            !$0.looksLike(new, now: new.at) || $0.isTimetable != new.isTimetable || $0.isPaused != new
                                .isPaused || $0.isOld(
                                    new.at,
                                    every: Self.every
                                ) }) ??
                        true { changes += 1 }
                    if stops[i].retry.isFailing { stops[i].retry = NowRetry() }
                case .failure(let error): stops[i].retry.miss(error, at: secs())
                }
            }
        }
        return (answers, since)
    }

    /// Keeps what the last questions brought for the next start, unless it was deleted since they were asked: as the page is left, and now and then while it is on show
    /// (the app can be ended at any time).
    func keep(atOnce: Bool = true) {
        guard let new = unkept,
              atOnce || keptAt.map({ $0.duration(to: .now) >= .seconds(Self.keepS) }) ?? true else { return }
        unkept = nil
        guard mayKeep(), !AppClock.shared.isSimulated else { return }
        keptAt = .now
        nonisolated(unsafe) let defaults = defaults
        saving = Task.detached(priority: .utility) { [before = saving] in
            await before?.value
            let t = new.at.timeIntervalSince1970
            let entries: [NearbyKept.Entry] = new.answers.compactMap { stop, answer in
                guard let data = NearbyKept.pack(answer, now: t) else { return nil }
                return NearbyKept.Entry(
                    id: stop.id,
                    name: stop.name,
                    lat: stop.coordinate.latitude,
                    lon: stop.coordinate.longitude,
                    board: data
                )
            }
            await NearbyKept(isRough: new.isRough, at: t, entries: entries).writeIfCurrent(
                generation: new.generation,
                defaults
            )
        }
    }
}

/// A heading of the home sheet and the search: large, bold and tight, with something to do at its end.
struct LargeHeading<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, @ViewBuilder trailing: @escaping () -> Trailing) {
        (self.title, self.trailing) = (
            title,
            trailing
        )
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).tracking(-0.4).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing().font(.body).foregroundStyle(Palette.accentInk)
        }
        .padding(.top, 16)
        .padding(.bottom, 4)
    }
}

extension LargeHeading where Trailing == EmptyView {
    init(_ title: LocalizedStringKey) {
        self.init(title) { EmptyView() }
    }
}

/// "From here" on Now.
struct NearbyDeparturesView: View {
    @Environment(AppModel.self) private var app
    let model: NearbyDepartures
    let finder: HereFinder
    let isOnShow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LargeHeading(model.showsHereHeading(hasFix: app.location.hasGoodFix) ? "From here" : "Departures")
            if model.isRough { RoughPlaceLine() }
            switch model.phase {
            case .loading where finder.place == .missing:
                QuietRow(
                    symbol: "location.slash",
                    title: Text("No location found"),
                    detail: Text("Search for a stop or a place instead.")
                ) { app.searching = true }
            case .loading: NearbySkeleton()
            case .noStops:
                Text("No stops near you").foregroundStyle(.secondary).padding(.vertical, 12)
            case .shown:
                MinuteView(
                    isOn: isOnShow,
                    goes: model.stops.flatMap { model.board($0)?.goes(after: AppClock.now) ?? [] }
                ) { now in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.stops) { s in
                            NearbyStopSection(
                                entry: s,
                                board: model.board(s),
                                now: now,
                                isOnline: app.journeys.isOnline,
                                showsDistance: model.showsDistance
                            ) {
                                Task { await model.again(s, directory: app.stops) }
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: app.engine.opened) { model.engineOpened() }
        .onChange(of: model.timesDeleted) { _, _ in model.dropKept() }
        .onChange(of: finder.place) { _, place in model.validateKept(place: place, goodFix: app.location.goodFix) }
        .onChange(of: app.location.hasGoodFix) { _, _ in model.validateKept(
            place: finder.place,
            goodFix: app.location.goodFix
        ) }
        // (it looks where you are by itself: a task for each new place would ask many times a minute in a moving train. The connection
        // lost or back: at once, so that the note is right and the departures are live again)
        .task(id: [isOnShow ? 1 : 0, app.journeys.isOnline ? 1 : 0, app.engine.opened]) {
            if isOnShow { await model.run(finder, app.location, directory: { app.stops }) }
        }
    }
}

/// Under "From here" while the stops are those of a rough place. Where "Precise Location" is off, a tap asks for it until the app is left (for good
/// it is switched on in Settings, where the row above the cards goes).
private struct RoughPlaceLine: View {
    @Environment(AppModel.self) private var app

    private var line: some View { QuietLine(text: Text("Your location is only approximate"), symbol: "location") }

    var body: some View {
        if app.location.isPrecise { line.padding(.vertical, 4) } else {
            Button { app.location.askForPrecise(to: .plan) } label: {
                HStack(spacing: 6) {
                    line
                    Image(systemName: "chevron.forward").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Use exact location")
        }
    }
}

private struct NearbyStopSection: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    let entry: NearbyDepartures.Stop
    let board: NearbyBoard?
    let now: Date
    let isOnline: Bool
    let showsDistance: Bool
    let again: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: openBoard) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.stop.name).font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if showsDistance { Text(verbatim: Distance.shown(entry.stop.shownDistance)).font(.subheadline) }
                    Image(systemName: "chevron.forward").font(.footnote.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
            }
            .buttonStyle(.row)
            switch NearbyBoard.shown(
                board,
                failed: entry.retry.isSaid(isOnline: isOnline),
                every: NearbyDepartures.every,
                now: now
            ) {
            case .loading: NearbySkeleton(rows: 2)
            case .unavailable:
                switch NearbyBoard.gap(app.engine.stand, isOnline: isOnline) {
                // (the page says above that the timetable is on its way, or why there is none; it is asked again as that opens)
                case .coming: NearbySkeleton(rows: 2)
                case .saidAbove: EmptyView()
                case .tryAgain:
                    FlowRows(spacing: 14) {
                        note(Text("Departures unavailable"))
                        Button("Try again", action: again).font(.subheadline.weight(.medium))
                            .foregroundStyle(Palette.accentInk).buttonStyle(PressFade())
                            .padding(.vertical, 8).contentShape(Rectangle().inset(by: -6))
                    }
                case .noConnection: note(Text("No connection")) // (asked again by itself once it is back)
                }
            case .none: note(Text("No departures in the next hours."))
            case .departures(let services, let asOf):
                ForEach(services) { d in
                    ThinLine()
                    NearbyDepartureRow(departure: d, now: now, stale: asOf != nil || board?.isPaused == true) {
                        if d.cancelled || d.api.tripID.isEmpty { openBoard() }
                        else { search.openVehicle("\(d.api.tripID)|\(d.api.serviceDate)") }
                    }
                }
                if asOf == nil, board?.isPaused == true { note(Text("Live updates paused")) }
                else if asOf == nil, board?.isTimetable == true { note(Text("By the timetable, no live data")) }
                if let asOf { note(Text(line: DeparturesModel.staleNote(since: asOf, isOnline: isOnline))) }
            }
        }
        .padding(.bottom, 14)
    }

    private func openBoard() {
        app.open(entry.stop.board)
    }

    private func note(_ text: Text) -> some View {
        text.font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
    }
}

/// Between departures: hair-thin.
struct ThinLine: View {
    var body: some View { Rectangle().fill(.separator).frame(height: 0.5).accessibilityHidden(true) }
}

/// A line's badge large, as the home sheet leads its rows with: the vehicle's outline and the number, in the line's colour.
struct LargeLineBadge: View {
    let line: ShownLine

    var body: some View {
        let color = LineColors.color(for: line)
        HStack(spacing: 5) {
            Image(systemName: line.mode.symbol.replacingOccurrences(of: ".fill", with: ""))
                .font(.footnote.weight(.semibold))
            Text(verbatim: line.label.isEmpty ? "?" : line.label).font(.title3.bold()).fixedSize()
        }
        .lineLimit(1)
        .foregroundStyle(color.badgeForeground)
        .padding(.horizontal, 9)
        .frame(minWidth: 76, minHeight: 38)
        .background(color.badgeBackground, in: .rect(cornerRadius: 10, style: .continuous))
        .modifier(BadgeEdge(color: color, radius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(line.mode.word) \(line.label)"))
    }
}

/// Line, where it goes and from which bay, and how soon.
struct NearbyDepartureRow: View {
    let departure: BoardDeparture
    let now: Date
    var stale = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // (very large text: the minutes stand beside the badge, where it goes below them)
        let isLarge = typeSize.isAccessibilitySize
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    LargeLineBadge(line: departure.line)
                    if !isLarge { direction }
                    Spacer(minLength: 4)
                    HStack(spacing: 7) {
                        if departure.api.live, !departure.cancelled, !stale {
                            Circle().fill(Palette.live).frame(width: 7, height: 7).accessibilityLabel("Live")
                        }
                        time
                    }
                }
                if isLarge { direction }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 64)
        }
        .buttonStyle(.row)
        .accessibilityElement(children: .combine)
        .accessibilityInputLabels([departure.towards])
    }

    private var direction: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: departure.towards).font(.body.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? 4 : 3).multilineTextAlignment(.leading)
            if let p = departure.platform {
                if let planned = departure.plannedPlatform {
                    Text(line: "\(departure.noun) \(planned) → \(p)").font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.alert)
                        .accessibilityLabel(
                            Text(verbatim: "\(departure.noun) \(p), \(String(localized: "not \(planned)"))")
                        )
                } else {
                    Text(verbatim: "\(departure.noun) \(p)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var time: some View {
        let minutes = NowOption
            .minutes(departure.date.timeIntervalSince1970,
                     now: now.timeIntervalSince1970) // (rounded down, as on the cards)
        Group {
            if departure.cancelled {
                Text("Cancelled").font(.body.weight(.semibold)).foregroundStyle(Palette.alert)
            } else if let minutes {
                if minutes == 0 { Text("Now") }
                else { Text(verbatim: SwissTime.minutes(minutes)).contentTransition(.numericText(countsDown: true))
                }
            } else {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(verbatim: SwissTime.clock(departure.date))
                    if let day = NowOption.otherDay(
                        departure.date.timeIntervalSince1970,
                        now: now.timeIntervalSince1970
                    ) { Text(verbatim: day).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }
        .font(.title3.bold().monospacedDigit())
        .lineLimit(1)
        .fixedSize()
        .animation(.snappy, value: minutes)
    }
}

/// Rows of grey while the boards come.
private struct NearbySkeleton: View {
    var rows = 3

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0 ..< rows, id: \.self) { _ in
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 10).frame(width: 76, height: 38)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().frame(width: 150, height: 12)
                        Capsule().frame(width: 60, height: 10)
                    }
                    Spacer()
                    Capsule().frame(width: 50, height: 14)
                }
                .foregroundStyle(.fill.tertiary)
                .frame(minHeight: 64)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading departures…")
    }
}
