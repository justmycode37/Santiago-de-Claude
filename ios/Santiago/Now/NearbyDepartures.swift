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

    static func == (a: NearbyStop, b: NearbyStop) -> Bool { a.id == b.id }
    /// The distance as it is shown, to ten metres.
    var shownDistance: Double { (distance / 10).rounded() * 10 }
    func looksLike(_ s: NearbyStop) -> Bool { id == s.id && name == s.name && shownDistance == s.shownDistance }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var place: AppPlace {
        AppPlace(id: "stop:\(id)", name: name, coordinate: coordinate, kind: .stop, kanteID: id.hasPrefix("st:") ? id : Station.id(uic: id), symbol: "tram.fill")
    }
}

/// Knows where the stops are (Map/ brings the timetable's stops with their edges).
protocol StopDirectory: AnyObject {
    /// - Parameter metres: none further than this
    func nearestStops(to c: CLLocationCoordinate2D, count: Int, within metres: Double) async -> [NearbyStop]
}

extension StopDirectory {
    func nearestStops(to c: CLLocationCoordinate2D, count: Int) async -> [NearbyStop] { await nearestStops(to: c, count: count, within: NearbyDepartures.nearM) }
}

/// The departures of the three stops nearest to you (src/app/home.ts): the next vehicle of each line and direction, four a stop, asked
/// again every 30 s while on show, in Low Power Mode every minute. The page is drawn again only for an answer that says something else.
@Observable
final class NearbyDepartures {
    struct Stop: Identifiable {
        var stop: NearbyStop
        /// The last try had no answer.
        var failed = false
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

    @ObservationIgnored private let ask: @Sendable (NearbyStop) async throws -> (departures: [BoardDeparture], raw: Kante_V1_DeparturesResponse?)
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var anchor: CLLocationCoordinate2D?
    @ObservationIgnored private var keptOrigin: LatLon?
    /// How wide the place is that they were asked for, in metres; nil: exact.
    @ObservationIgnored private var circle: Double?
    @ObservationIgnored private var refreshed: ContinuousClock.Instant? // (not the app's clock, which can jump)
    /// The last board of each stop. (Not observed: a new one that says the same only makes it younger.)
    @ObservationIgnored private var kept: [String: NearbyBoard] = [:]
    @ObservationIgnored private var deletions = NearbyKept.deletions
    /// Whether they may be kept for the next start.
    @ObservationIgnored var mayKeep: () -> Bool = { false }
    /// (written away from the main thread)
    @ObservationIgnored private(set) var saving: Task<Void, Never>?
    /// Counts the boards that say something else.
    private var changes = 0
    @ObservationIgnored private var version = 0

    /// How far from an exact place stops are near it, in metres (the web's NEAREST_M).
    static let nearM = 1000.0
    /// So far from the middle of a rough place stops are looked for, however wide it is: that middle can be on a lake.
    private static let farthestM = 5000.0
    /// Moving by less than this keeps the stops.
    private static let moved = 65.0
    /// Seconds between two questions.
    static var every: Double { ProcessInfo.processInfo.isLowPowerModeEnabled ? NearbyBoard.savingS : NearbyBoard.everyS }
    /// Back on the page it asks at once, but for an answer that has only just come.
    static let justS = 5.0

    /// - Parameters:
    ///   - ask: the departures of a stop, which are not kept
    ///   - answer: the engine's answer for one, which is
    init(now: @escaping () -> Date = { AppClock.now }, defaults: UserDefaults = .standard, ask: (@Sendable (NearbyStop) async throws -> [BoardDeparture])? = nil,
         answer: (@Sendable (NearbyStop) async throws -> Kante_V1_DeparturesResponse)? = nil) {
        self.now = now
        self.defaults = defaults
        if let ask {
            self.ask = { (try await ask($0), nil) }
        } else {
            let answer = answer ?? { try await Self.answer($0, .shared) }
            self.ask = { stop in
                let raw = try await answer(stop)
                return (DepartureBoard.board(raw), raw)
            }
        }
    }

    /// The stops and departures of the last time, for the app's first picture: with the time they are of and never as live (`NearbyBoard.isKept`), and not where you
    /// are known to be far from there. The first good place asks anew.
    func showKept(here: LatLon? = nil) {
        guard !AppClock.shared.isSimulated, stops.isEmpty else { return }
        let at = now()
        guard let snap = NearbyKept.read(defaults), snap.isValid(at: at.timeIntervalSince1970) else { return }
        let origin = LatLon(lat: snap.lat, lon: snap.lon)
        if let here, here.metres(to: origin) > NowShown.farM { return }
        let savedDate = Date(timeIntervalSince1970: snap.at)
        var restored: [Stop] = []
        for entry in snap.entries {
            guard let response = try? Kante_V1_DeparturesResponse(serializedBytes: entry.board) else { continue }
            let board = NearbyBoard(departures: DepartureBoard.board(response), at: savedDate, isKept: true)
            if case .departures(let services, _) = NearbyBoard.shown(board, failed: false, every: Self.every, now: at), !services.isEmpty {
                let ns = NearbyStop(id: entry.id, name: entry.name, coordinate: CLLocationCoordinate2D(latitude: entry.lat, longitude: entry.lon), distance: 0)
                restored.append(Stop(stop: ns))
                kept[ns.id] = board
            }
        }
        guard !restored.isEmpty else { return }
        isRough = snap.isRough
        isShowingKept = true
        keptOrigin = origin
        stops = restored
        phase = .shown
    }

    /// Whether the heading may say "From here": those of the last time only are once you are known to be there.
    func showsHereHeading(hasFix: Bool) -> Bool { !isShowingKept || hasFix }
    var showsDistance: Bool { !isRough && !isShowingKept }

    /// What was kept is deleted, or of another place: it goes from the page, too.
    func dropKept() {
        deletions = NearbyKept.deletions
        let hadKept = isShowingKept || kept.values.contains(where: \.isKept)
        guard hadKept else { return }
        kept = kept.filter { !$0.value.isKept }
        if isShowingKept || (!isStarted && kept.isEmpty) {
            stops = []
            phase = .loading
            isShowingKept = false
            keptOrigin = nil
        }
        changes += 1
    }

    /// The place is known by now, or cannot be: those of the last time go if they are of another one.
    func validateKept(place: HereLook.Place, goodFix: CLLocation?) {
        guard isShowingKept else { return }
        if place == .missing { dropKept(); return }
        if let fix = goodFix, let origin = keptOrigin, LatLon(fix.coordinate).metres(to: origin) > NowShown.farM {
            dropKept(); return
        }
        if case .rough(let at, let within) = place, let origin = keptOrigin, at.metres(to: origin) > max(within, NowShown.farM) {
            dropKept(); return
        }
    }

    /// Something is shown, or was looked for.
    var isStarted: Bool { anchor != nil }

    /// How old the answers may be as the page comes back or the connection changes, in seconds. A stop without one is asked at once.
    var backAfter: Double { stops.contains(where: \.failed) ? 0 : Self.justS }

    /// "Try again" at a stop without departures: it is shown as looked for until the answer is there.
    func again(_ s: Stop, near c: CLLocationCoordinate2D? = nil, directory: StopDirectory?) async {
        guard directory != nil, c != nil || isStarted else { return }
        if let i = stops.firstIndex(where: { $0.id == s.id }) { stops[i].failed = false }
        await refresh(near: c, directory: directory, force: true)
    }

    /// While the page is on show: renewed again and again, where the traveller is by then. Not known, it is looked for as `HereLook` says.
    func run(_ finder: HereFinder, _ location: LocationService, directory: () -> StopDirectory?, rest: ((Double) async -> Void)? = nil) async {
        let rest = rest ?? { await location.rest($0) }
        finder.update(location)
        // (a moment for the new fix: the last one may be from another town)
        for _ in 0..<Int(StartPosition.waitS) where location.isAuthorized && finder.place == .looking && !Task.isCancelled {
            await rest(HereLook.lookS)
            finder.update(location)
        }
        var after = backAfter
        while !Task.isCancelled {
            await refresh(finder, location, directory: directory(), after: after)
            after = Self.every
            await rest(isStarted ? left(of: after) : HereLook.pauseS(finder.place))
        }
    }

    /// What is left of so many seconds since the last answers (a good place may have ended the rest just before).
    private func left(of seconds: Double) -> Double { refreshed.map { min(seconds, max(1, seconds - $0.duration(to: .now) / .seconds(1))) } ?? seconds }

    /// For the stops near the traveller, or those in the circle they are in. (Where the place is lost on the way, in a tunnel, those of before stay:
    /// they are nearer than such a circle says. But not where they lie outside of it: that is another town.)
    func refresh(_ finder: HereFinder, _ location: LocationService, directory: StopDirectory?, after: Double = NearbyBoard.everyS, force: Bool = false) async {
        finder.update(location)
        validateKept(place: finder.place, goodFix: location.goodFix)
        if case .rough(let at, let within) = finder.place,
           isRough || !location.isPrecise || anchor.map({ LatLon($0).metres(to: at) > within }) ?? true {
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
    func refresh(near place: CLLocationCoordinate2D?, within: Double? = nil, directory: StopDirectory?, after: Double = NearbyBoard.everyS, force: Bool = false) async {
        if deletions != NearbyKept.deletions { dropKept() }
        // (what was asked for before they were deleted is not kept either, whenever its answer comes)
        let generation = NearbyKept.currentGeneration
        guard let directory, let c = place ?? anchor else { return }
        let within = place == nil ? circle : within
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let hasMoved = anchor.map { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) > Self.moved } ?? true || (within == nil) != (circle == nil)
        if !hasMoved, !force, let refreshed, refreshed.duration(to: .now) < .seconds(after) { return }
        version += 1
        let request = version
        let was = (anchor, circle)
        (anchor, circle) = (c, within)
        if stops.isEmpty, phase != .loading, hasMoved { phase = .loading }
        let near = await directory.nearestStops(to: c, count: 3, within: within.map { min($0, Self.farthestM) } ?? Self.nearM)
        guard request == version else { return }
        guard !Task.isCancelled else { // (left while it was looked up: anew when the page is back)
            ((anchor, circle), refreshed) = (was, nil)
            return
        }
        if isRough != (within != nil) { isRough = within != nil }
        isShowingKept = false
        keptOrigin = nil
        guard !near.isEmpty else { stops = []; phase = .noStops; refreshed = .now; return }
        if !near.elementsEqual(stops, by: { $0.looksLike($1.stop) }) {
            stops = near.map { s in Stop(stop: s, failed: stops.first { $0.id == s.id }?.failed ?? false) }
        }
        if phase != .shown { phase = .shown }
        // (only these are kept, as of the first of them: a stop without an answer now would be said to be as new as the others)
        var answers: [String: Kante_V1_DeparturesResponse] = [:], since: Date?
        await withTaskGroup(of: (String, (departures: [BoardDeparture], raw: Kante_V1_DeparturesResponse?)?).self) { group in
            for s in near { group.addTask { [ask] in (s.id, try? await ask(s)) } }
            for await (id, answer) in group {
                // (cancelled is not failed: the page was left)
                guard request == version, !Task.isCancelled, let i = stops.firstIndex(where: { $0.id == id }) else { continue }
                if let answer {
                    let new = NearbyBoard(departures: answer.departures, at: now()), old = kept[id]
                    kept[id] = new
                    if let raw = answer.raw { (answers[id], since) = (raw, since ?? new.at) }
                    // (one that was shown with its age is live again)
                    if old.map({ !$0.looksLike(new, now: new.at) || $0.isOld(new.at, every: Self.every) }) ?? true { changes += 1 }
                }
                if stops[i].failed != (answer == nil) { stops[i].failed = answer == nil }
            }
        }
        if request == version {
            refreshed = Task.isCancelled ? nil : .now
            if let since, !Task.isCancelled, mayKeep(), !AppClock.shared.isSimulated { save(answers, at: since, near: c, isRough: within != nil, generation: generation) }
        }
        if kept.count > 20 { kept = kept.filter { k, _ in stops.contains { $0.id == k } } }
    }

    /// For the next start, unless they were deleted since `generation`.
    private func save(_ answers: [String: Kante_V1_DeparturesResponse], at: Date, near c: CLLocationCoordinate2D, isRough: Bool, generation: Int) {
        let t = at.timeIntervalSince1970
        let items: [(NearbyStop, Kante_V1_DeparturesResponse)] = stops.compactMap { s in answers[s.id].map { (s.stop, $0) } }
        nonisolated(unsafe) let defaults = defaults
        saving = Task.detached(priority: .utility) {
            let entries: [NearbyKept.Entry] = items.compactMap { stop, raw in
                guard let data = NearbyKept.pack(raw, now: t) else { return nil }
                return NearbyKept.Entry(id: stop.id, name: stop.name, lat: stop.coordinate.latitude, lon: stop.coordinate.longitude, board: data)
            }
            guard !entries.isEmpty else { return }
            // (where you were: to about 10 m, as the map keeps it)
            func rounded(_ v: Double) -> Double { (v * 1e4).rounded() / 1e4 }
            _ = NearbyKept(lat: rounded(c.latitude), lon: rounded(c.longitude), isRough: isRough, at: t, entries: entries).writeIfCurrent(generation: generation, defaults)
        }
    }

    private nonisolated static func answer(_ s: NearbyStop, _ kante: KanteClient) async throws -> Kante_V1_DeparturesResponse {
        var r = Kante_V1_DeparturesRequest()
        r.station = s.place.kanteID ?? s.id
        r.limit = 200
        return try await kante.departures(r)
    }
}

/// A heading of the home sheet and the search: large, bold and tight, with something to do at its end.
struct LargeHeading<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, @ViewBuilder trailing: @escaping () -> Trailing) { (self.title, self.trailing) = (title, trailing) }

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
    init(_ title: LocalizedStringKey) { self.init(title) { EmptyView() } }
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
                QuietRow(symbol: "location.slash", title: Text("No location found"), detail: Text("Search for a stop or a place instead.")) { app.searching = true }
            case .loading: NearbySkeleton()
            case .noStops:
                Text("No stops near you").foregroundStyle(.secondary).padding(.vertical, 12)
            case .shown:
                MinuteView(isOn: isOnShow, goes: model.stops.flatMap { model.board($0)?.goes(after: AppClock.now) ?? [] }) { now in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.stops) { s in
                            NearbyStopSection(entry: s, board: model.board(s), now: now, isOnline: app.journeys.isOnline, showsDistance: model.showsDistance) {
                                Task { await model.again(s, directory: app.stops) }
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: NearbyKept.deletions) { _, _ in model.dropKept() }
        .onChange(of: finder.place) { _, place in model.validateKept(place: place, goodFix: app.location.goodFix) }
        .onChange(of: app.location.hasGoodFix) { _, _ in model.validateKept(place: finder.place, goodFix: app.location.goodFix) }
        // (it looks where you are by itself: a task for each new place would ask many times a minute in a moving train. The connection
        // lost or back: at once, so that the note is right and the departures are live again)
        .task(id: [isOnShow, app.journeys.isOnline]) {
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
                    Image(systemName: "chevron.forward").font(.caption.weight(.medium)).foregroundStyle(.tertiary).accessibilityHidden(true)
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
            switch NearbyBoard.shown(board, failed: entry.failed, every: NearbyDepartures.every, now: now) {
            case .loading: NearbySkeleton(rows: 2)
            case .unavailable:
                if isOnline {
                    FlowRows(spacing: 14) {
                        note(Text("Departures unavailable"))
                        Button("Try again", action: again).font(.subheadline.weight(.medium)).foregroundStyle(Palette.accentInk).buttonStyle(PressFade())
                            .padding(.vertical, 8).contentShape(Rectangle().inset(by: -6))
                    }
                } else {
                    note(Text("No connection")) // (asked again by itself once it is back)
                }
            case .none: note(Text("No departures in the next hours."))
            case .departures(let services, let asOf):
                ForEach(services) { d in
                    ThinLine()
                    NearbyDepartureRow(departure: d, now: now, stale: asOf != nil) {
                        if d.cancelled || d.api.tripID.isEmpty { openBoard() } else { search.openVehicle("\(d.api.tripID)|\(d.api.serviceDate)") }
                    }
                }
                if let asOf { note(Text(line: DeparturesModel.staleNote(since: asOf, isOnline: isOnline))) }
            }
        }
        .padding(.bottom, 14)
    }

    private func openBoard() { app.open(.departures(entry.stop.place)) }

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
        let color = LineColors.color(for: line), shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 5) {
            Image(systemName: line.mode.symbol.replacingOccurrences(of: ".fill", with: "")).font(.footnote.weight(.semibold))
            Text(verbatim: line.label.isEmpty ? "?" : line.label).font(.title3.bold()).fixedSize()
        }
        .lineLimit(1)
        .foregroundStyle(color.badgeForeground)
        .padding(.horizontal, 9)
        .frame(minWidth: 76, minHeight: 38)
        .background(color.badgeBackground, in: shape)
        .overlay { if let edge = color.outline { shape.strokeBorder(edge, lineWidth: 1) } }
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
            Text(verbatim: departure.towards).font(.body.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 4 : 2).multilineTextAlignment(.leading)
            if let p = departure.platform {
                if let planned = departure.plannedPlatform {
                    Text(line: "\(departure.noun) \(planned) → \(p)").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.alert)
                        .accessibilityLabel(Text(verbatim: "\(departure.noun) \(p), \(String(localized: "not \(planned)"))"))
                } else {
                    Text(verbatim: "\(departure.noun) \(p)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var time: some View {
        let minutes = NowOption.minutes(departure.date.timeIntervalSince1970, now: now.timeIntervalSince1970) // (rounded down, as on the cards)
        Group {
            if departure.cancelled {
                Text("Cancelled").font(.body.weight(.semibold)).foregroundStyle(Palette.alert)
            } else if let minutes {
                if minutes == 0 { Text("Now") } else { Text(verbatim: SwissTime.minutes(minutes)).contentTransition(.numericText(countsDown: true)) }
            } else {
                Text(verbatim: SwissTime.clock(departure.date))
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
            ForEach(0..<rows, id: \.self) { _ in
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
