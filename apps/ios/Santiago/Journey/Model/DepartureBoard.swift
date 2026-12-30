import CoreLocation
import Foundation

/// A stop's departure board (apps/web/src/engine-departures.ts): the engine's departures, soonest first, each with its line as
/// the badges read it, the platform it leaves from and how late it is.
nonisolated struct BoardDeparture: Identifiable, Sendable {
    var id: String
    var api: Kante_V1_Departure
    /// Its line as the badges read it: "S7" → category S, number 7; a train without a line number by its train number.
    var line: ShownLine
    /// The platform or bay it leaves from ("7", "H"); nil at a stop that has none.
    var platform: String?
    /// The platform the timetable planned, where it leaves from another one.
    var plannedPlatform: String?
    var kind: QuayText.Kind
    /// The word for it: Platform, Bay, Pier.
    var noun: String { kind.word }
    /// The boarding points of the stop it leaves from, by their place in `BoardStop.edges` (empty where it is not known).
    var edges: [Int] = []

    /// When it is expected to leave.
    var date: Date { Date(kante: api.dep) }
    var cancelled: Bool { api.cancelled }
    /// Difference of the displayed minutes, 0 without live data or when early.
    var lateMinutes: Int {
        api.live && api.hasAimedDep ? max(0, OutsideClock.delay(api.dep, api.aimedDep)) : 0
    }
    var headsign: String { api.headsign }
    var changedPlatform: Bool { plannedPlatform != nil }
    /// Runs every so many minutes rather than to a timetable.
    var headwayMin: Int? { api.hasHeadwayS && api.headwayS > 0 ? Int((Double(api.headwayS) / 60).rounded()) : nil }
}

/// Who runs the lines of one stop. A ride added on the day comes without its operator, and a tram's may come as a bus,
/// so it takes the operator of the stop's other rides of that line: of the same mode, else of the other one on the road.
/// Where those have several operators it stays without.
nonisolated struct LineOperators {
    private var known: [String: Set<String>] = [:]

    init(_ lines: [Kante_V1_Line]) {
        for l in lines
            where !l.operator.isEmpty && !l.name
            .isEmpty { known[Self.key(l.name, l.mode), default: []].insert(l.operator) }
    }

    func of(_ line: Kante_V1_Line) -> String {
        guard line.operator.isEmpty else { return line.operator }
        let modes: [Kante_V1_Mode] = line.mode == .bus ? [.bus, .tram] : line
            .mode == .tram ? [.tram, .bus] : [line.mode]
        let operators = modes.lazy.compactMap { known[Self.key(line.name, $0)] }.first ?? []
        return operators.count == 1 ? operators.first! : ""
    }

    private static func key(_ name: String,
                            _ mode: Kante_V1_Mode) -> String
    {
        "\(mode.rawValue)|\(LineColors.refOf(name))"
    }
}

private nonisolated struct BoardCall: Encodable {
    let id: String?, dep: UInt32, cancelled: Bool, quay: String, topUp: String?

    init(_ d: Kante_V1_Departure, topUp: String? = nil) {
        id = d.tripID.isEmpty ? nil : "\(d.tripID)|\(d.serviceDate)|\(d.seq)"
        dep = d.dep
        cancelled = d.cancelled
        quay = d.quayID
        self.topUp = topUp
    }
}

nonisolated enum DepartureBoard {
    /// The engine's answer as a board, soonest first.
    static func board(_ res: Kante_V1_DeparturesResponse, stop: BoardStop? = nil,
                      points: [Int] = [], now: Date? = nil) -> [BoardDeparture]
    {
        struct Order: Encodable { let rows: [BoardCall], selected: [String], now: Double? }
        let edges = stop.map { self.edges(of: res.quays, at: $0) } ?? [:]
        let quays = Dictionary(res.quays.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let selected = edges.compactMap { $0.value.contains(where: points.contains) ? $0.key : nil }
        var departures = res.departures, rows = res.departures.map { BoardCall($0) }
        if !selected.isEmpty {
            for group in res.topUps {
                departures += group.departures
                rows += group.departures.map { BoardCall($0, topUp: group.quayID) }
            }
        }
        let order = Order(rows: rows, selected: selected, now: now?.timeIntervalSince1970)
        let indices: [Int] = Rules.ask(.board, ["order": order]) ?? Array(res.departures.indices)
        let operators = LineOperators(indices.map { departures[$0].line })
        return indices.map { index in
            let d = departures[index]
            // (a category the badges would take for another mode becomes a plain one of the right mode)
            let own = d.line.category, cat = LineColors.shownCategory(d.line.mode, own.uppercased()),
                name = d.line.name
            // "S7" → S + 7 and "IC1" → IC + 1; a train without a line number goes by its train number ("IC 1345").
            // Bus and tram lines keep their name ("101", "M80").
            let road = d.line.mode == .bus || d.line.mode == .tram
            let rest = !road && !cat.isEmpty && cat == own.uppercased() && name.uppercased()
                .hasPrefix(cat.uppercased())
                ? String(name.dropFirst(cat.count)).trimmingCharacters(in: .whitespaces) : name
            let number = !rest.isEmpty ? rest : (road ? "" : (d.hasNumber ? d.number : ""))
            let line = ShownLine(category: cat, number: number, operator: operators.of(d.line), to: d.headsign)
            let quay = quays[d.quayID]
            var platform: String?
            if let q = quay, !q.label.isEmpty,
               q.precision != .station { platform = q.label + (q.hasSectors ? q.sectors : "") }
            let kind: QuayText.Kind
            switch d.line.mode {
            case .boat: kind = .pier
            case .bus, .tram, .metro, .onDemand: kind = .bay
            default: kind = .platform
            }
            return BoardDeparture(
                id: "\(d.tripID)|\(d.serviceDate)|\(d.seq)",
                api: d,
                line: line,
                platform: platform,
                plannedPlatform: d.hasPlannedLabel && Station.changed(from: d.plannedLabel, to: quay?.label ?? "")
                    ? d.plannedLabel : nil,
                kind: kind,
                edges: edges[d.quayID] ?? []
            )
        }
    }

    /// The platforms the board has, in order of first departure.
    static func platforms(_ board: [BoardDeparture]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for d in board { if let p = d.platform, seen.insert(p).inserted { out.append(p) } }
        return out
    }

    /// "now", "3 min", "1 h 05 min": how long until it leaves, by `now`.
    static func countdown(_ date: Date, now: Date) -> String {
        let s = Int(date.timeIntervalSince(now).rounded(.down))
        if s < 45 && s > -60 { return String(localized: "now") }
        if s < 0 { return String(localized: "left") }
        return SwissTime.shortDuration(max(60, s))
    }
}

/// A stop's boarding points as the map has them: each with its letter or number (`QuayText.key`), "" without one.
nonisolated struct BoardStop: Sendable {
    struct Edge: Sendable { var key: String; var coordinate: CLLocationCoordinate2D }
    var edges: [Edge]
}

nonisolated extension DepartureBoard {
    struct Refresh: Decodable, Sendable {
        let asks: Bool, recent: Bool, stale: Bool, everyMs: Double, few: Int, limit: UInt32
    }

    static func refresh(hidden: Bool = false, background: Bool = false, age: Double? = nil) -> Refresh {
        struct Query: Encodable { let hidden: Bool, background: Bool, ageMs: Double? }
        let query = Query(hidden: hidden, background: background, ageMs: age.map { $0 * 1000 })
        return Rules.ask(.board, ["refresh": query]) ??
            Refresh(asks: false, recent: false, stale: true, everyMs: 30000, few: 6, limit: 200)
    }

    static var few: Int { refresh().few }

    static func edges(of quays: [Kante_V1_Quay], at stop: BoardStop) -> [String: [Int]] {
        struct Point: Encodable { let key: String, at: [Double] }
        struct Quay: Encodable { let id: String, key: String, at: [Double], exact: Bool, station: Bool }
        struct Query: Encodable { let points: [Point], quays: [Quay] }
        let points = stop.edges.map { Point(key: $0.key, at: [$0.coordinate.latitude, $0.coordinate.longitude]) }
        let places = quays.map { q in
            let c = q.pos.coordinate
            return Quay(id: q.id, key: QuayText.key(q.label), at: [c.latitude, c.longitude],
                        exact: q.precision == .edge && q.hasPos, station: q.precision == .station)
        }
        return Rules.ask(.board, ["edges": Query(points: points, quays: places)]) ?? [:]
    }

    static func services(_ board: [BoardDeparture], now: Date) -> [BoardDeparture] {
        struct Service: Encodable {
            let dep: UInt32, category: String, number: String, headsign: String, towards: String, cancelled: Bool
        }
        struct Query: Encodable { let rows: [Service], now: Double }
        struct Choice: Decodable { let index: Int }
        let rows = board.map { d in
            Service(dep: d.api.dep, category: d.line.category, number: d.line.number, headsign: d.headsign,
                    towards: d.api.towards, cancelled: d.cancelled)
        }
        let query = Query(rows: rows, now: now.timeIntervalSince1970)
        let choices: [Choice] = Rules.ask(.board, ["services": query]) ?? []
        return choices.map { board[$0.index] }
    }
}

/// When a board that is open asks: another turn begins with each change, and asks at once. A stop left open on a page that is not looked at
/// asks for nothing, nor does it in the background; back in front its turn is a new one.
nonisolated struct BoardTurn: Equatable {
    var stop: String, round = 0
    var isOnline = true, isLookedAt = true, isInBackground = false
    var asks: Bool { DepartureBoard.refresh(hidden: !isLookedAt, background: isInBackground).asks }

    /// Asks at once and every half minute until the turn is over: its task is cancelled then. Not at all where nobody looks.
    func run(
        every seconds: Double = DepartureBoard.refresh().everyMs / 1000,
        pause: (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        _ ask: () async -> Void
    ) async {
        guard asks else { return }
        var schedule = NowRetry("board")
        while !Task.isCancelled, let ticket = schedule.begin(at: NowRetry.clock(), force: true, online: isOnline) {
            await ask()
            guard !Task.isCancelled,
                  let wait = schedule.finish(ticket, at: NowRetry.clock(), interval: seconds)?.wait else { return }
            do { try await pause(wait) } catch { return }
        }
    }
}

/// What live data last said is cancelled, by trip, day and stop: the timetable alone knows nothing of that, and would have it run again.
nonisolated struct KnownCancellations: Sendable {
    private struct Memory: Codable, Sendable { let known: [String: UInt32], heard: Bool }
    private struct Query: Encodable { let rows: [BoardCall], state: Memory?, now: Double?, live: Bool }
    private struct Answer: Decodable { let state: Memory, marked: [Int] }
    private var state: Memory?

    private mutating func update(_ rows: [Kante_V1_Departure], now: Date?, live: Bool) -> [Int] {
        let query = Query(rows: rows.map { BoardCall($0) }, state: state, now: now?.timeIntervalSince1970, live: live)
        guard let answer: Answer = Rules.ask(.board, ["mark": query]) else { return [] }
        state = answer.state
        return answer.marked
    }

    mutating func mark(_ r: inout Kante_V1_DeparturesResponse, now: Date) {
        let rows = r.departures + r.topUps.flatMap(\.departures)
        let marked = Set(update(rows, now: now, live: r.realtime))
        guard !marked.isEmpty else { return }
        for i in r.departures.indices where marked.contains(i) { r.departures[i].cancelled = true }
        var offset = r.departures.count
        for i in r.topUps.indices {
            for j in r.topUps[i].departures.indices where marked.contains(offset + j) {
                r.topUps[i].departures[j].cancelled = true
            }
            offset += r.topUps[i].departures.count
        }
    }

    mutating func learn(_ r: Kante_V1_DeparturesResponse) {
        _ = update(r.departures, now: nil, live: false)
    }
}

/// Loads a stop's board and keeps it a minute (apps/web/src/engine-departures.ts). The call is handed in, so the tests answer it.
actor DepartureBoardLoader {
    typealias Ask = @Sendable (Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse
    private let ask: Ask
    private let now: @Sendable () -> Date
    /// The id the engine knows a station by; nil: it has no such station.
    private var stationOf: [String: String?] = [:]
    private var stops: [String: (at: Date, data: Kante_V1_DeparturesResponse)] = [:]
    private var boards: [String: (at: Date, board: [BoardDeparture])] = [:]
    private var cancelled = KnownCancellations()

    init(
        now: @escaping @Sendable () -> Date = { AppClock.now },
        ask: @escaping @Sendable (Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse
    ) {
        (self.now, self.ask) = (now, ask)
    }

    /// An answer that was asked for elsewhere, with what is known to be cancelled.
    func marked(_ answer: Kante_V1_DeparturesResponse) -> Kante_V1_DeparturesResponse {
        var r = answer
        cancelled.mark(&r, now: now())
        return r
    }
    /// The boards that were kept from the last time the app was open.
    func learn(_ kept: [Kante_V1_DeparturesResponse]) {
        kept.forEach { cancelled.learn($0) }
    }

    /// What is known of the board from the last minute, without the departures that have left; nil when nothing is.
    func recent(_ station: String, at stop: BoardStop? = nil, edges: [Int] = []) -> [BoardDeparture]? {
        recentSnapshot(station, at: stop, edges: edges)?.rows
    }

    func recentSnapshot(_ station: String, at stop: BoardStop?, edges: [Int]) -> (rows: [BoardDeparture], at: Date)? {
        let t = now()
        func fresh(_ at: Date) -> Bool {
            DepartureBoard.refresh(age: t.timeIntervalSince(at)).recent
        }
        let known: [BoardDeparture], at: Date
        if let b = boards[key(station, edges)], fresh(b.at) { (known, at) = (b.board, b.at) } else if let s = stops[station],
                                                                                        fresh(s.at)
        {
            at = s.at
            known = DepartureBoard.board(
                s.data,
                stop: stop
            )
        } else { return nil }
        let left = DepartureList(known, edge: nil, now: t, limit: known.count).rows.map(\.departure)
        return left.isEmpty ? nil : (left, at)
    }
    /// The station's own name and whether it has live data, as its last answer said.
    func info(_ station: String) -> (name: String?, realtime: Bool)? {
        stops[station].map { (
            $0.data.hasStation ? $0.data.station.name : nil,
            $0.data.realtime
        ) }
    }
    private func key(_ station: String,
                     _ edges: [Int]) -> String
    {
        "\(station)|\(edges.map(String.init).joined(separator: ","))"
    }

    /// The engine has no such station (any other refusal, a time it does not cover say, is not about the stop).
    private static func isNoStation(_ e: Error) -> Bool {
        guard let e = e as? KanteError, e.reason == .refused else { return false }
        return e.code == 5 || e.message?.contains("unknown station") == true
    }

    /// The board of a station ("st:Parentch:1:sloid:7000"), empty where the engine does not know it. `edges`: boarding
    /// points of `stop`, for which at least a few departures are asked for. `other`: asks another way than usual.
    func load(_ station: String, at stop: BoardStop? = nil, edges: [Int] = [],
              by other: Ask? = nil) async throws -> [BoardDeparture]
    {
        try Task.checkCancellation()
        if case .some(.none) = stationOf[station] { return [] }
        var data: Kante_V1_DeparturesResponse?
        for id in (stationOf[station] ?? nil).map({ [$0] }) ?? Station.candidates(station) {
            var r = Kante_V1_DeparturesRequest()
            r.station = id
            r.limit = DepartureBoard.refresh().limit
            if !edges.isEmpty { r.topUp = UInt32(DepartureBoard.few) }
            do {
                data = try await (other ?? ask)(r)
                try Task.checkCancellation()
                stationOf[station] = .some(id)
                break
            } catch {
                try Task.checkCancellation()
                if !Self.isNoStation(error) { throw error }
            }
        }
        guard var data else { stationOf[station] = .some(nil); return [] }
        cancelled.mark(&data, now: now())
        if stops.count >= 50 { stops = [:]; boards = [:] }
        stops[station] = (now(), data)
        let board = DepartureBoard.board(data, stop: stop, points: edges, now: now())
        boards[key(station, edges)] = (now(), board)
        return board
    }

    /// The engine's own answer that the last `load` had for it: one without any departures where it does not know the station.
    func answer(_ station: String) -> Kante_V1_DeparturesResponse? {
        if case .some(.none) = stationOf[station] { return .init() }
        return stops[station]?.data
    }
}
