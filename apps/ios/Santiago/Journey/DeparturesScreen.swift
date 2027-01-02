import CoreLocation
import Observation
import SwiftUI

/// A stop's departures, asked of the engine every 30 seconds while the screen is open (`openPlatform` of apps/web/src/app/platforms.ts).
@Observable
final class DeparturesModel {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    private(set) var board: [BoardDeparture] = []
    private(set) var phase: Phase = .loading
    private(set) var stop: PlatformStop?
    /// Set where the last answer did not come, or nobody has asked for a while: the board is from then.
    private(set) var staleSince: Date?
    /// The last answer had no live data.
    private(set) var isTimetable = false
    /// The last answer kept prior live times while the upstream feed paused.
    private(set) var isPaused = false
    /// Why there is no board: the engine on this device is not ready.
    private(set) var stand: EngineStand?
    /// It in words, under the board.
    var staleNote: String? { staleSince.map { Self.staleNote(since: $0, isOnline: isOnline) } }
    static func staleNote(since t: Date, isOnline: Bool) -> String {
        let at = SwissTime.clock(t.kanteSeconds)
        return isOnline ? String(localized: "Departures as of \(at)") :
            String(localized: "No connection · departures as of \(at)")
    }
    /// The platform the board is of: its boarding points by their place in `stop.edges` (none where the map does not know it), and its key.
    private(set) var edge: DepartureList.Edge?
    /// The place's own platform counts once, as the board opens: from then on it is what the traveller picks.
    private var isPlaced = false
    @ObservationIgnored private var request = NowRetry("board")
    private var askedAt = AppClock.now
    private var stationID: String?
    private let kante: KanteClient, watch = ConnectionWatch()
    private let boards: DepartureBoardLoader
    /// The boards of the last minute, for a stop opened again; Now asks here too.
    static let shared = DepartureBoardLoader { try await KanteClient.shared.departures($0) }

    init(kante: KanteClient = .shared) {
        self.kante = kante
        boards = kante === KanteClient.shared ? Self.shared : DepartureBoardLoader { try await kante.departures($0) }
    }

    var isOnline: Bool { watch.isOnline }

    /// Shows the platform `ref`, nil: the whole stop. Where several points have that name: the one nearest `near`, else all of them.
    func choose(_ ref: String?, near: CLLocationCoordinate2D? = nil) {
        edge = ref.map { DepartureList.Edge(
            $0,
            of: stop?.edges ?? [],
            near: near
        ) }
    }

    private var boardStop: BoardStop? { stop.map { s in BoardStop(edges: s.edges.map { .init(
        key: $0.key,
        coordinate: $0.coordinate
    ) }) } }

    /// The engine's id of the stop: the place's own, else the nearest station of that name.
    private func resolve(_ place: AppPlace) async throws -> String? {
        if let id = place.kanteID, id.hasPrefix("st:") { return id }
        if let id = Station.id(uic: place.id) { return id }
        var r = Kante_V1_SearchRequest()
        r.q = place.name
        r.near = Kante_V1_Coord(place.coordinate)
        r.limit = 5
        return try await kante.search(r).results.first { $0.kind == .station }?.id
    }

    /// A turn begins (`BoardTurn`). After a while in which nobody looked, the board says from when it is until there is an answer.
    func open(_ place: AppPlace, stops: StopStore?) async {
        if phase == .loaded, staleSince == nil,
           DepartureBoard.refresh(age: AppClock.now.timeIntervalSince(askedAt)).stale { staleSince = askedAt }
        let known = stop != nil
        if stop == nil, let pack = await stops?.load() { stop = pack.stop(of: place) }
        if !isPlaced { choose(place.info?["platform"], near: place.coordinate) } else if !known, stop != nil,
                                                                                         let edge { choose(edge.key) }
        isPlaced = true
    }

    func load(_ place: AppPlace) async {
        guard !Task.isCancelled, let ticket = request.begin(at: NowRetry.clock(), force: true) else { return }
        let edges = edge?.points ?? []
        defer { request.finish(ticket, at: NowRetry.clock(), cancelled: true) }
        do {
            if stationID == nil {
                let id = try await resolve(place)
                guard !Task.isCancelled, request.owns(ticket) else { return }
                stationID = id
            }
            guard let stationID else {
                if request.finish(ticket, at: NowRetry.clock())?.replace == true {
                    board = []; phase = .loaded; staleSince = nil
                }
                return
            }
            if board.isEmpty, let recent = await boards.recentSnapshot(stationID, at: boardStop, edges: edges) {
                guard !Task.isCancelled, request.owns(ticket) else { return }
                (board, askedAt, phase) = (recent.rows, recent.at, .loaded)
            }
            let fresh = try await boards.load(stationID, at: boardStop, edges: edges)
            let isLive = await boards.info(stationID)?.realtime ?? true
            guard !Task.isCancelled, request.finish(ticket, at: NowRetry.clock())?.replace == true else { return }
            (board, askedAt, staleSince, phase) = (fresh, AppClock.now, nil, .loaded)
            let paused = !isLive && fresh.contains(where: \.api.live)
            (isPaused, isTimetable, stand) = (paused, !isLive && !fresh.isEmpty && !paused, nil)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  let answer = request.finish(ticket, at: NowRetry.clock(), error: error, kept: phase == .loaded),
                  answer.accepted else { return }
            stand = (error as? KanteError)?.stand
            if answer.stale { staleSince = askedAt }
            else if !isOnline {
                phase = .failed(String(localized: "No connection. Departures load once you’re back online."))
            } else {
                phase = .failed((error as? KanteError)?
                    .reason == .refused ? String(localized: "Departures could not be loaded.") :
                    String(localized: "Departures unavailable right now."))
            }
        }
    }

    func again() {
        if case .failed = phase { phase = .loading }
    }

    #if DEBUG
        /// A board that is not asked for (previews and scenes).
        init(
            stop: PlatformStop?,
            board: [BoardDeparture],
            phase: Phase = .loaded,
            askedAt: Date = AppClock.now,
            staleSince: Date? = nil,
            kante: KanteClient = .shared
        ) {
            self.kante = kante
            boards = kante === KanteClient.shared ? Self
                .shared : DepartureBoardLoader { try await kante.departures($0) }
            (self.stop, self.board, self.phase, self.askedAt, self.staleSince) = (
                stop,
                board,
                phase,
                askedAt,
                staleSince
            )
        }
    #endif
}

/// The departure board of a stop, or of one of its platforms: time, line, where to, how late, and from which platform.
struct DeparturesScreen: View {
    let stop: AppPlace

    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scene
    @Environment(\.page) private var page
    @Environment(\.route) private var route
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model: DeparturesModel
    @State private var limit = DepartureBoard.few
    @State private var near: [PlatformStop] = []
    @State private var round = 0
    private let isLive: Bool

    init(stop: AppPlace, model: DeparturesModel? = nil) {
        self.stop = stop
        isLive = model == nil
        _model = State(initialValue: model ?? DeparturesModel())
    }

    private var mode: PlatformStop.Mode? { model.stop?.mode }
    private var name: String { model.stop?.name ?? stop.name }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head
                platforms
                Ticking(every: 5) { list(now: $0) }
                if let note = model.staleNote { QuietLine(
                    text: Text(line: note),
                    symbol: model.isOnline ? "exclamationmark.triangle" : "wifi.slash"
                ).padding(.vertical, 10) } else if model.isPaused, model.phase == .loaded {
                    QuietLine(text: Text("Live updates paused"), symbol: "clock").padding(.vertical, 10)
                } else if model.isTimetable, model.phase == .loaded {
                    QuietLine(text: Text("By the timetable, no live data"), symbol: "clock").padding(.vertical, 10)
                }
                if model.edge == nil { alsoNear }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .sceneScroll()
        .softEdges()
        .navigationTitle(Text("Departures"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", systemImage: "xmark") {
                    app.path.removeAll { if case .departures = $0 { return true } else { return false } }
                }
            }
        }
        .refreshable {
            await model.load(stop)
            Haptics.refreshed(model.staleNote == nil && model.phase == .loaded)
        }
        .boardTurns(turn) {
            await model.open(stop, stops: app.stops as? StopStore)
            showOnMap()
        } ask: { await model.load(stop) }
        .task(id: stop.id) { await findNear() }
    }

    private var turn: BoardTurn {
        BoardTurn(
            stop: stop.id,
            // (asked at once when the engine that is waited for has opened)
            round: round + app.engine.opened,
            isOnline: model.isOnline,
            isLookedAt: isLive && app.isLookedAt(page, route, search),
            isInBackground: scene == .background
        )
    }

    /// The stop is brought into view where the map shows something else.
    private func showOnMap() {
        let at = stop.coordinate
        guard app.page == .map else { return }
        if app.map.zoom < 15 || !app.map.isInSight(at) { app.map.show(at, zoom: 17) }
    }

    // MARK: Head

    private var head: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                mark
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            // (very large text: below each other, so that their words are read in full)
            let actions = typeSize
                .isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            actions {
                CardAction("Directions", symbol: AppSymbol.directions, prominent: true) {
                    if app.isElsewhere { app.beginAnew() }
                    app.to = model.stop?.place() ?? stop
                    app.open(.journeys)
                }
                StationCardAction(
                    stationID: model.stop.map { String($0.uic) } ?? stop.kanteID ?? stop.id,
                    name: name,
                    platform: ref ?? "",
                    coordinate: point?.coordinate ?? stop.coordinate
                )
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private var ref: String? { model.edge.map { e in point?.ref ?? e.key } }
    /// The platform's point on the map, the first of several.
    private var point: PlatformEdge? { model.edge?.points.first.flatMap { model.stop?.edges[$0] } }

    private var mark: some View {
        Group {
            if let ref, !ref.isEmpty { Text(verbatim: ref).font(.headline).minimumScaleFactor(0.5).lineLimit(1) }
            else { Image(systemName: mode?.symbol ?? "tram.fill").font(.system(size: 20, weight: .semibold)) }
        }
        .foregroundStyle(Palette.onAccent)
        .padding(4)
        .frame(width: 42, height: 42)
        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }

    private var word: String { mode?.noun ?? QuayText.Kind.platform.word }
    /// "Platform 7 · Level −1", "Station", "Stop".
    private var subtitle: String {
        guard let ref,
              !ref.isEmpty
        else { return mode == .train || mode == .cable ? String(localized: "Station") : String(localized: "Stop")
        }
        return "\(word) \(ref)" +
            (point?.level.map { $0 == 0 ? "" : " · \(String(localized: "Level \(QuayText.level(Float($0)))"))" } ?? "")
    }

    @ViewBuilder private var platforms: some View {
        let all = DepartureBoard.choices(model.board)
        if all.count > 1 || model.edge != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("All") { pick(nil) }.buttonStyle(.chip(on: model.edge == nil))
                        .accessibilityAddTraits(model.edge == nil ? .isSelected : [])
                    ForEach(all, id: \.self) { p in
                        let on = model.edge?.key == p
                        Button { pick(on ? nil : p) } label: { Text(verbatim: p).monospacedDigit() }
                            .buttonStyle(.chip(on: on))
                            .accessibilityLabel(Text(verbatim: "\(word) \(p)"))
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 20)
            }
            .knowsItsDrag()
            .padding(.horizontal, -20)
            .padding(.bottom, 8)
        }
    }

    private func pick(_ p: String?) {
        if model.edge?.key != p { Haptics.play(.select) }
        model.choose(p)
        limit = DepartureBoard.few
        if let at = point?.coordinate { app.map.show(at, zoom: max(17, app.map.zoom)) }
        round += 1
    }

    // MARK: The board

    @ViewBuilder private func list(now: Date) -> some View {
        switch model.phase {
        case .loading:
            HStack(spacing: 10) { ProgressView(); Text("Loading departures…").foregroundStyle(.secondary) }
                .font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 28)
                .accessibilityElement(children: .combine)
        case .failed(let why):
            if model.isOnline, model.stand != nil, app.engine.stand != .ready {
                EngineNote(stand: app.engine.stand)
            } else {
                SheetNote(verbatim: why, symbol: model.isOnline ? "exclamationmark.triangle" : "wifi.slash") {
                    Button("Try again") { model.again(); round += 1 }.buttonStyle(.chip())
                }
            }
        case .loaded:
            let board = DepartureList(model.board, edge: model.edge, now: now, limit: limit)
            VStack(alignment: .leading, spacing: 0) {
                if let note = board.note {
                    if board.rows.isEmpty { SheetNote(verbatim: note, symbol: "clock.badge.xmark") }
                    else { Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8) }
                }
                ForEach(board.rows) { row in
                    if row.id != board.rows.first?.id { Divider() }
                    if let vehicle = row.vehicle {
                        Button { app.open(.vehicle(vehicle)) } label: { DepartureRow(row: row) }.buttonStyle(.row)
                            .accessibilityHint("Follows it on the map")
                    } else { DepartureRow(row: row) }
                }
                if board.hasMore {
                    Divider()
                    Button { withAnimation(.snappy) { limit += DepartureBoard.few } } label: {
                        Label("Later departures", systemImage: "chevron.down").labelStyle(TightLabel(spacing: 6))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.accentInk).frame(
                                maxWidth: .infinity,
                                minHeight: 44,
                                alignment: .leading
                            ).contentShape(Rectangle())
                    }
                    .buttonStyle(.words)
                }
            }
        }
    }

    // MARK: Also near

    @ViewBuilder private var alsoNear: some View {
        if !near.isEmpty {
            SheetHeading("Also near")
            ForEach(near) { s in
                Button { app.open(.departures(stop.isNearest ? s.place().asNearest() : s.place())) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: s.mode.symbol).foregroundStyle(Palette.accentInk).rowSymbol()
                        Text(verbatim: s.name).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.row)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }
        }
    }

    private func findNear() async {
        guard let pack = await (app.stops as? StopStore)?.load() else { return }
        let own = pack.stop(of: stop)
        near = pack.stops(near: stop.coordinate, within: 1000)
            .filter { $0.stop.uic != own?.uic && $0.stop.name != stop.name }.prefix(3).map(\.stop)
    }
}

private extension PlatformPack {
    /// The stop a place is, by the engine's id or its own ("stop:8507000").
    func stop(of place: AppPlace) -> PlatformStop? {
        place.kanteID.flatMap(stop(id:)) ?? stop(id: place.id)
    }
}

/// "12:04 +3  S7  Zürich HB   Platform 7".
private struct DepartureRow: View {
    let row: DepartureList.Row
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .body) private var timeWidth = 52.0

    var body: some View {
        let d = row.departure, big = size.isAccessibilitySize
        let layout = big ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(
            alignment: .firstTextBaseline,
            spacing: 10
        ))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: SwissTime.clock(d.api.dep)).font(.body.weight(.semibold).monospacedDigit())
                    .strikethrough(d.cancelled)
                    .contentTransition(.numericText()).frame(minWidth: big ? nil : timeWidth, alignment: .leading)
                LineBadge(d.line, compact: false)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: d.towards).fixedSize(horizontal: false, vertical: true)
                if d.cancelled { Text("Cancelled").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.alert) }
                else if d.lateMinutes > 0 || d.headwayMin != nil {
                    HStack(spacing: 8) {
                        DelayText(minutes: d.lateMinutes)
                        if let h = d.headwayMin { Text("every \(h) min").foregroundStyle(.secondary) }
                    }
                    .font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let p = row.platform { chip(p) }
        }
        .padding(.vertical, 11)
        .opacity(d.cancelled ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private func chip(_ p: String) -> some View {
        HStack(spacing: 4) {
            if row.insteadOf != nil { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small) }
            Text(verbatim: p).monospacedDigit()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(row.insteadOf == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.alert))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            row.insteadOf == nil ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(Palette.alert.opacity(0.12)),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private var spoken: String {
        let d = row.departure
        return [
            SwissTime.clock(d.api.dep),
            "\(d.line.mode.word) \(d.line.label)",
            d.towards,
            d.cancelled ? String(localized: "Cancelled") : d.lateMinutes > 0 ? SheetTime
                .spoken(late: d.lateMinutes) : nil,
            d.cancelled ? nil : d.headwayMin.map { String(localized: "every \($0) min") },
            row.platform.map { "\(d.noun) \($0)" + (row.insteadOf.map { ", \(String(localized: "not \($0)"))" } ?? "") }
        ].compactMap { $0 }.joined(separator: ", ")
    }
}
