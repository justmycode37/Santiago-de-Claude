import Foundation

/// Where a formation comes from: the engine (`KanteClient`), or a stand-in in tests.
nonisolated protocol TrainEngine: Sendable {
    /// No engine is configured.
    var isOff: Bool { get }
    func formation(evu: String, day: String, train: String) async throws -> Kante_V1_Formation
}

nonisolated extension KanteClient: TrainEngine {
    var isOff: Bool { baseURL == nil }
    func formation(evu: String, day: String, train: String) async throws -> Kante_V1_Formation {
        var req = Kante_V1_FormationRequest()
        req.evu = evu; req.date = day; req.train = train
        return try await formation(req)
    }
}

/// Answers kept for a while: the same question asked twice is one request; an answer not worth keeping is asked again.
/// With every new answer those whose time is over go, and of more than `limit` the ones not asked for the longest.
actor AnswerCache<Value: Sendable> {
    /// `until`: nil while it is waited for.
    private struct Item { let id: UUID; let task: Task<Value, Never>; var until: Date?; var used: Int }
    private var items: [String: Item] = [:]
    private var uses = 0
    private let limit: Int
    private let now: @Sendable () -> Date
    init(limit: Int = 64, now: @escaping @Sendable () -> Date = { Date() }) {
        self.limit = max(1, limit); self.now = now
    }

    /// How many answers there are, with those waited for.
    var count: Int { items.count }

    /// `keep`: how many seconds the answer holds (0: not at all, infinity: as long as the app runs).
    func value(
        _ id: String,
        fresh: Bool = false,
        keep: @escaping @Sendable (Value) -> TimeInterval,
        make: @escaping @Sendable () async -> Value
    ) async -> Value {
        uses += 1
        if !fresh, let hit = items[id], hit.until.map({ $0 > now() }) ?? true {
            items[id]?.used = uses
            return await hit.task.value
        }
        let mine = UUID(), task = Task { await make() }
        items[id] = Item(id: mine, task: task, until: nil, used: uses)
        let v = await task.value
        if items[id]?.id == mine {
            let s = keep(v)
            // (it counts as used now, not when it was asked for: it may have taken long)
            uses += 1
            items[id]?.used = uses
            if s <= 0 { items[id] = nil }
            else { items[id]?.until = s.isFinite ? now().addingTimeInterval(s) : .distantFuture }
            tidy()
        }
        return v
    }

    private func tidy() {
        let t = now()
        items = items.filter { $0.value.until.map { $0 > t } ?? true }
        let answered = items.filter { $0.value.until != nil }
        guard answered.count > limit else { return }
        for old in answered.sorted(by: { $0.value.used < $1.value.used })
            .prefix(answered.count - limit) { items[old.key] = nil }
    }

    /// Lets go of every answer; what is waited for stays.
    func letGo() {
        items = items.filter { $0.value.until == nil }
    }
}

/// What is known of a train at a platform.
nonisolated struct TrainShown: Sendable {
    /// Why there are no coaches: the engine has no key for the service; no formation of this train; it could not be
    /// asked; the railway is not in the service; the coaches have no sectors here; it is published later.
    enum Missing: String,
        Sendable { case nokey, noFormation = "none", failed, operatorUnknown = "operator", unplaced, pending }
    var train: StationTrain
    var coaches: [TrainCoach]?
    /// The coaches in order, where the formation has no sectors at this stop.
    var unplaced: [TrainCoach]?
    var sectors: [String]
    var crowd: TrainCrowd?
    var missing: Missing?
    var availableFrom: Date?
    /// Worth asking again soon.
    var retry = false
}

/// Fetches formations and the occupancy forecast, once per train and day.
nonisolated final class TrainFormationStore: Sendable {
    static let shared = TrainFormationStore()

    struct Got: Sendable {
        var formation: Kante_V1_Formation?
        var trip: [TrainFormation.TripStop]?
        var missing: TrainShown.Missing?
        var availableFrom: Date?
        /// transport.opendata.ch does not know the trip.
        var unknownTrip = false
    }

    private let engine: any TrainEngine
    /// The body and status of a GET request.
    private let get: @Sendable (URL) async throws -> (Data, Int)
    private let now: @Sendable () -> Date
    private let engineFormations: AnswerCache<Got>
    private let tripFormations: AnswerCache<Got>
    private let crowds: AnswerCache<Result<TrainCrowd?, CancellationError>>

    init(engine: any TrainEngine = KanteClient.shared, now: @escaping @Sendable () -> Date = { Date() },
         get: @escaping @Sendable (URL) async throws -> (Data, Int) = TrainFormationStore.fetch)
    {
        self.engine = engine; self.get = get; self.now = now
        engineFormations = .init(now: now); tripFormations = .init(now: now); crowds = .init(now: now)
    }

    /// Lets go of what is known of the trains: it is asked for again.
    func letGo() async {
        await engineFormations.letGo()
        await tripFormations.letGo()
        await crowds.letGo()
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()
    /// Bytes of an answer of transport.opendata.ch, far above a board of 40 trains with all their stops.
    static let maxBytes = 16 << 20
    static let fetch: @Sendable (URL) async throws -> (Data, Int) = { url in
        let (data, response) = try await session.data(
            for: URLRequest(url: url, timeoutInterval: session.configuration.timeoutIntervalForRequest),
            upTo: maxBytes
        )
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func url(_ path: String, _ query: [(String, String)]) -> URL? {
        guard var c = URLComponents(string: "https://transport.opendata.ch/v1/\(path)") else { return nil }
        c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        // (a "+" in a value would be read as a space)
        let q = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c.percentEncodedQuery = q
        return c.url
    }

    @Sendable private static func keep(_ g: Got) -> TimeInterval {
        g.missing == .failed ? 0 : g
            .missing == .pending ? 5 : 180
    }

    /// "2026-12-11T16:08:00+0100" (or "+01:00", "Z").
    static func parse(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ssZZZZZ", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ"] {
            f.dateFormat = format
            if let d = f.date(from: iso) { return d }
        }
        return nil
    }

    /// When a formation said to come at `at` is worth waiting for: a time after the train has all but left is the
    /// feed's six hours too late.
    static func publishedFrom(_ at: Date?, departure: Double?) -> Date? {
        guard let at else { return nil }
        let latest = departure.map { $0 - 3 * 3600 + 600 } ?? .infinity, t = at.timeIntervalSince1970
        return t <= latest ? at : t - 6 * 3600 <= latest ? at.addingTimeInterval(-6 * 3600) : nil
    }

    private func fromEngine(_ evu: String, _ day: String, _ number: String) async -> Got {
        if engine.isOff { return Got(missing: .nokey) }
        do { return Got(formation: try await engine.formation(evu: evu, day: day, train: number)) }
        catch let e as KanteError {
            switch e.code {
            case KanteError.failedPrecondition, 12: return Got(missing: .nokey) // 12: UNIMPLEMENTED
            case KanteError.notFound: return Got(missing: .noFormation)
            default: return Got(missing: e.reason == .off ? .nokey : .failed)
            }
        } catch { return Got(missing: .failed) }
    }

    private func fromTrip(_ trip: String, _ day: String) async -> Got {
        guard let url = Self.url("formation", [("id", trip), ("date", day)]),
              let (data, status) = try? await get(url) else { return Got(missing: .failed) }
        guard status == 200, let a = try? JSONDecoder().decode(TrainFormation.TripAnswer.self, from: data) else {
            return Got(missing: status == 404 ? .noFormation : .failed)
        }
        if a.status == "available", let stops = a.stops, !stops.isEmpty { return Got(trip: stops) }
        switch a.status {
        case "pending": return Got(missing: .pending, availableFrom: Self.parse(a.availableFrom))
        case "unsupported": return Got(missing: .operatorUnknown)
        case "unknown": return Got(missing: .noFormation, unknownTrip: true)
        case "none", "available": return Got(missing: .noFormation)
        default: return Got(missing: .failed)
        }
    }

    /// The formation of a train: the engine's when it has this stop, else by trip.
    func formation(of t: StationTrain, fresh: Bool = false) async -> Got {
        let evu = TrainFormation.evu(of: t.operatorName), number = Int(t.number).map(String.init) ?? t.number,
            day = t.tripDay ?? t.day
        let trip = t.trip.flatMap { $0.isEmpty ? nil : $0 }
        var got = Got(missing: .operatorUnknown)
        if let evu, !number.isEmpty, number != "0" {
            got = await engineFormations
                .value("\(evu)|\(day)|\(number)", fresh: fresh, keep: Self.keep) { [self] in await fromEngine(
                    evu,
                    day,
                    number
                ) }
        } else if trip == nil { return got }
        guard let trip,
              !(got.formation?.vehicles.contains { $0.stops.contains { $0.uic == t.uic } } ?? false) else { return got }
        let alt = await tripFormations
            .value("\(trip)|\(day)", fresh: fresh, keep: Self.keep) { [self] in await fromTrip(
                trip,
                day
            ) }
        if alt.trip != nil { return alt }
        if got.formation != nil { return got }
        let missing: TrainShown.Missing
        switch alt.missing {
        case .pending: return Got(
                missing: .pending,
                availableFrom: Self.publishedFrom(alt.availableFrom, departure: t.departure)
            )
        case .noFormation: missing = alt.unknownTrip && got.missing == .failed ? .failed : .noFormation
        case .failed: missing = [.noFormation, .failed, .nokey].contains(got.missing) ? .failed : got.missing ?? .failed
        default: missing = got.missing == .failed || got.missing == .noFormation ? got.missing! : .operatorUnknown
        }
        return Got(missing: missing)
    }

    /// The coaches a formation has at the end of the ride the train is shown at.
    static func coaches(_ f: Got,
                        at t: StationTrain) -> (
        coaches: [TrainCoach]?,
        unplaced: [TrainCoach]?,
        missing: TrainShown.Missing?
    ) {
        let toUic = t.role == .board && !t.alight.uic.isEmpty ? t.alight.uic : nil
        guard var list = f.trip != nil ? TrainFormation.coaches(trip: f.trip, at: t.uic, toUic: toUic)
            : TrainFormation.coaches(f.formation, at: t.uic, toUic: toUic, arriving: t.role == .alight)
        else {
            return (nil, nil, f.formation != nil || f.trip != nil ? .noFormation : f.missing ?? .noFormation)
        }
        // a formation may end where the train divides: that it gets there does not say which part goes on
        if t.role == .board, let section = t.section {
            let goal = TrainSplit.destinationKey(section)
            for i in list
                .indices
            {
                list[i].reaches = list[i].reaches != false && list[i].goesTo
                    .map { TrainSplit.destinationKey($0) == goal } ?? false
            }
        }
        return list.contains { !$0.sectors.isEmpty } ? (list, nil, nil) : (nil, list, .unplaced)
    }

    // MARK: - Occupancy

    private struct Board: Decodable {
        struct Entry: Decodable {
            struct Stop: Decodable {
                struct Prognosis: Decodable { var capacity1st: LooseString?; var capacity2nd: LooseString? }
                var departure: String?
                var platform: String?
                var prognosis: Prognosis?
            }
            var name: String?
            var number: String?
            var category: String?
            var stop: Stop?
            var capacity1st: LooseString?
            var capacity2nd: LooseString?
        }
        var stationboard: [Entry]
    }

    /// "2026-12-11 13:07" in Swiss time.
    private static func swissDateTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = SwissTime.zone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    private static func level(_ s: LooseString?) -> Int? {
        s.flatMap { Int($0.value) }
            .flatMap { (1 ... 3).contains($0) ? $0 : nil }
    }
    private static func digits(_ s: String?) -> String {
        String((s ?? "").prefix { $0.isASCII && $0.isNumber })
    }

    /// The forecast for a train from the station board where it leaves; throws when the board could not be read.
    private func crowd(of t: StationTrain) async throws -> TrainCrowd? {
        guard t.isTrain, let dep = t.departure, !t.board.uic.isEmpty else { return nil }
        if let o = t.occupancy { return o }
        let sameLine = t.role == .board || t.through
        let at = Date(timeIntervalSince1970: dep - 60)
        guard let url = Self.url(
            "stationboard",
            [("id", t.board.uic), ("datetime", Self.swissDateTime(at)), ("limit", "40"), ("transportations[]", "train")]
        )
        else { return nil }
        let (data, status) = try await get(url)
        guard status == 200,
              let board = try? JSONDecoder().decode(Board.self, from: data) else { throw CancellationError() }
        let number = sameLine ? Int(t.number) ?? 0 : 0, platform = Self.digits(t.board.ref)
        func near(_ e: Board.Entry,
                  _ s: Double) -> Bool
        {
            Self.parse(e.stop?.departure)
                .map { abs($0.timeIntervalSince1970 - dep) < s } ?? false
        }
        var hit = number > 0 ? board.stationboard.first { Int($0.name ?? "") == number && near($0, 180) } : nil
        let line = t.line.filter { !$0.isWhitespace } // ("IC 8" is "IC8" on the board)
        if number <= 0 && sameLine && !line.isEmpty {
            hit = board.stationboard.first {
                near($0, 60) && "\($0.category ?? "")\($0.number ?? "")" == line && !Self.digits($0.stop?.platform)
                    .isEmpty && Self.digits($0.stop?.platform) == platform
            }
        }
        guard let hit else { return nil }
        let c = TrainCrowd(
            first: Self.level(hit.stop?.prognosis?.capacity1st ?? hit.capacity1st),
            second: Self.level(hit.stop?.prognosis?.capacity2nd ?? hit.capacity2nd),
            fromBoard: true
        )
        return c.first == nil && c.second == nil ? nil : c
    }

    // MARK: - Without a ride to show (the coaches under a departure or a journey's step)

    private static func train(_ number: String, at uic: String = "") -> StationTrain {
        var t = StationTrain(
            id: "",
            mode: .train,
            role: .board,
            board: .init(uic: uic, ref: ""),
            alight: .init(uic: "", ref: "")
        )
        t.number = number
        return t
    }
    /// The engine's formation of a train on an operating day.
    func formation(operatorName: String, number: String, day: String) async -> Got {
        var t = Self.train(number)
        (t.operatorName, t.day) = (operatorName, day)
        return await formation(of: t)
    }
    /// How full a train will be from `uic` on: the one with this number, else (it is not always known) the one of this line that
    /// leaves the platform in that minute. Throws where the station board could not be read.
    func crowd(uic: String, number: String, line: String, platform: String,
               departure: Date) async throws -> TrainCrowd?
    {
        var t = Self.train(number, at: uic)
        (t.line, t.board.ref, t.departure) = (line, platform, departure.timeIntervalSince1970)
        return try await crowd(of: t)
    }

    /// Everything there is to show of a train.
    func load(_ t: StationTrain, fresh: Bool = false) async -> TrainShown {
        async let gotten = t.isTrain ? formation(of: t, fresh: fresh) : Got(missing: .operatorUnknown)
        // (a train without a number is told by its platform)
        let crowdID = "\(t.board.uic)|\(Self.digits(t.board.ref))|\(t.departure ?? 0)|\(t.role == .board || t.through ? t.number : "")|\(t.line)|\(t.occupancy?.first ?? 0)\(t.occupancy?.second ?? 0)"
        let crowd = await crowds.value(crowdID, keep: { if case .success = $0 { 180 } else { 0 } }) { [self] in
            do { return .success(try await self.crowd(of: t)) } catch { return .failure(CancellationError()) }
        }
        let f = await gotten, at = Self.coaches(f, at: t)
        let own = Set((at.coaches ?? []).flatMap(\.sectors)).sorted()
        let due = at.missing == .pending && !(f.availableFrom.map { $0 > now().addingTimeInterval(60) } ?? false)
        var out = TrainShown(
            train: t,
            coaches: at.coaches,
            unplaced: at.unplaced,
            sectors: own.isEmpty ? TrainFormation.sectorList(t.sectors) : own,
            missing: at.missing,
            availableFrom: f.availableFrom
        )
        out.retry = at.coaches == nil && at.unplaced == nil && (at.missing == .failed || due)
        switch crowd {
        case .success(let c): out.crowd = c
        case .failure: out.retry = true
        }
        return out
    }
}
