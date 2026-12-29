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

nonisolated enum DepartureBoard {
    /// The engine's answer as a board, soonest first.
    static func board(_ res: Kante_V1_DeparturesResponse, stop: BoardStop? = nil) -> [BoardDeparture] {
        let edges = stop.map { self.edges(of: res.quays, at: $0) } ?? [:]
        let quays = Dictionary(res.quays.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let operators = LineOperators(res.departures.map(\.line))
        return res.departures
            .sorted { $0.dep < $1.dep }
            .map { d in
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
                    plannedPlatform: d.hasPlannedLabel && !d.plannedLabel.isEmpty && QuayText
                        .key(d.plannedLabel) != QuayText.key(quay?.label ?? "") ? d.plannedLabel : nil,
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
    static let few = 6, limit: UInt32 = 200, recentS = 60.0, oneDotM = 9.0, apartM = 25.0

    /// Which boarding points of the map each of the engine's quays is: by its letter or number, two of one name by where
    /// they are, one without a name by the point it is at (`edgesOfQuays`).
    static func edges(of quays: [Kante_V1_Quay], at stop: BoardStop) -> [String: [Int]] {
        var out: [String: [Int]] = [:], named: [String: [Kante_V1_Quay]] = [:], loose: [Kante_V1_Quay] = []
        let all = stop.edges
        func d(_ i: Int, _ q: Kante_V1_Quay) -> Double {
            GuidanceMath.distance(all[i].coordinate, q.pos.coordinate)
        }
        for q in quays {
            let key = q.precision == .station ? "" : QuayText.key(q.label)
            if q.precision == .station { out[q.id] = [] }
            else if !key.isEmpty, all.contains(where: { $0.key == key }) { named[key, default: []].append(q) }
            else { loose.append(q) }
        }
        for q in loose {
            let near = q.precision == .edge ? all.indices.filter { all[$0].key.isEmpty }.map { ($0, d($0, q)) }
                .sorted { $0.1 < $1.1 } : []
            out[q.id] = near.filter { $0.1 <= oneDotM && $0.1 <= near[0].1 + 1.5 }.map(\.0)
        }
        for (key, qs) in named {
            let same = all.indices.filter { all[$0].key == key }
            func home(_ q: Kante_V1_Quay) -> Int {
                same.min { d($0, q) < d($1, q) }!
            }
            let apart = same.count > 1 && qs.allSatisfy { $0.precision == .edge && d(home($0), $0) <= apartM }
            guard apart else { for q in qs { out[q.id] = same }; continue }
            let served = same.filter { i in qs.contains { home($0) == i } }
            for q in qs {
                out[q.id] = same.filter { i in
                    (served.contains(i) ? i : served.min { GuidanceMath.distance(
                        all[$0].coordinate,
                        all[i].coordinate
                    ) < GuidanceMath.distance(all[$1].coordinate, all[i].coordinate) }!) == home(q)
                }
            }
        }
        return out
    }

    /// The next departure of each service still to come, at most four (`nearbyServices`).
    static func services(_ board: [BoardDeparture], now: Date) -> [BoardDeparture] {
        var seen = Set<[String]>(), out: [BoardDeparture] = []
        for d in board where d.date >= now && out.count < 4 {
            if seen.insert([
                d.line.category,
                d.line.number,
                d.headsign.isEmpty ? d.api.towards : d.headsign,
                "\(d.cancelled)"
            ]).inserted { out.append(d) }
        }
        return out
    }
}

/// When a board that is open asks: another turn begins with each change, and asks at once. A stop left open on a page that is not looked at
/// asks for nothing, nor does it in the background; back in front its turn is a new one.
nonisolated struct BoardTurn: Equatable {
    var stop: String, round = 0
    var isOnline = true, isLookedAt = true, isInBackground = false
    var asks: Bool { isLookedAt && !isInBackground }

    /// Asks at once and every half minute until the turn is over: its task is cancelled then. Not at all where nobody looks.
    func run(
        every seconds: Double = 30,
        pause: (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        _ ask: () async -> Void
    ) async {
        guard asks else { return }
        while !Task.isCancelled {
            await ask()
            try? await pause(seconds)
        }
    }
}

/// What live data last said is cancelled, by trip, day and stop: the timetable alone knows nothing of that, and would have it run again.
nonisolated struct KnownCancellations: Sendable {
    /// Each with the time it was to leave.
    private var known: [String: UInt32] = [:]
    /// There has been live data since the app was opened.
    private var isHeard = false
    /// Kept so long after it was to leave, in seconds.
    static let afterS = 60.0

    /// Marks in an answer what is known to be cancelled. One with live data takes back what runs after all.
    mutating func mark(_ r: inout Kante_V1_DeparturesResponse, now: Date) {
        let t = now.timeIntervalSince1970
        known = known.filter { Double($0.value) + Self.afterS >= t }
        if r.realtime { isHeard = true }
        mark(&r.departures, isLive: r.realtime)
        for i in r.topUps.indices { mark(&r.topUps[i].departures, isLive: r.realtime) }
    }
    private mutating func mark(_ list: inout [Kante_V1_Departure], isLive: Bool) {
        for i in list.indices where !list[i].tripID.isEmpty {
            let id = Self.id(list[i])
            if list[i].cancelled { known[id] = list[i].dep }
            else if isLive { known[id] = nil }
            else if known[id] != nil { list[i].cancelled = true }
        }
    }
    /// What was kept from the last time the app was open, unless live data has said since how it is.
    mutating func learn(_ r: Kante_V1_DeparturesResponse) {
        guard !isHeard else { return }
        for d in r.departures where d.cancelled && !d.tripID.isEmpty { known[Self.id(d)] = d.dep }
    }
    private static func id(_ d: Kante_V1_Departure) -> String {
        "\(d.tripID)|\(d.serviceDate)|\(d.seq)"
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
        let t = now()
        func fresh(_ at: Date) -> Bool {
            abs(t.timeIntervalSince(at)) < DepartureBoard
                .recentS
        } // (the clock can be set back)
        let known: [BoardDeparture]
        if let b = boards[key(station, edges)], fresh(b.at) { known = b.board } else if let s = stops[station],
                                                                                        fresh(s.at)
        {
            known = DepartureBoard.board(
                s.data,
                stop: stop
            )
        } else { return nil }
        let left = known.filter { $0.date >= t }
        return left.isEmpty ? nil : left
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
        if case .some(.none) = stationOf[station] { return [] }
        var data: Kante_V1_DeparturesResponse?
        for id in (stationOf[station] ?? nil).map({ [$0] }) ?? [
            station,
            station.replacingOccurrences(of: "Parent", with: "")
        ] {
            var r = Kante_V1_DeparturesRequest()
            r.station = id
            r.limit = DepartureBoard.limit
            if !edges.isEmpty { r.topUp = UInt32(DepartureBoard.few) }
            do {
                data = try await (other ?? ask)(r)
                stationOf[station] = .some(id)
                break
            } catch { if !Self.isNoStation(error) { throw error } }
        }
        guard var data else { stationOf[station] = .some(nil); return [] }
        cancelled.mark(&data, now: now())
        if stops.count >= 50 { stops = [:]; boards = [:] }
        stops[station] = (now(), data)
        if !edges.isEmpty, let stop,
           DepartureBoard.board(data, stop: stop).filter({ !$0.cancelled && $0.edges.contains(where: edges.contains) })
               .count < DepartureBoard.few
        {
            add(to: &data, stop: stop, edges: edges)
        }
        let board = DepartureBoard.board(data, stop: stop)
        boards[key(station, edges)] = (now(), board)
        return board
    }

    /// The engine's own answer that the last `load` had for it: one without any departures where it does not know the station.
    func answer(_ station: String) -> Kante_V1_DeparturesResponse? {
        if case .some(.none) = stationOf[station] { return .init() }
        return stops[station]?.data
    }

    /// The next departures of the boarding points, where the whole stop's answer has too few of them.
    private func add(to data: inout Kante_V1_DeparturesResponse, stop: BoardStop, edges: [Int]) {
        let own = Set(
            DepartureBoard.edges(of: data.quays, at: stop).filter { $0.value.contains(where: edges.contains) }.keys
        )
        let until = now().timeIntervalSince1970 + 86400
        for more in data.topUps where own.contains(more.quayID) {
            data.departures += more.departures.filter { Double($0.dep) <= until }
        }
    }
}
