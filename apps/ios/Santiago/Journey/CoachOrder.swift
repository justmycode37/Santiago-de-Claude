import Foundation
import Observation

// The coaches of a train where it is boarded and how full it will be (apps/web/src/train-formation.ts, `boardingStrip` of
// apps/web/src/app/sheet-content.ts): the engine's formation, else transport.opendata.ch's of the trip.

/// Which train, and where it is boarded and left.
nonisolated struct CoachQuery: Hashable, Sendable {
    var operatorName: String, number: String, trip: String, date: String
    var uic: String, toUic: String
    /// "IC8" and the platform it leaves from: how a train without a number is told on the station's board.
    var line: String, platform: String
    /// The timetable's departure.
    var departure: Date?
    /// The part of a train that divides on the way.
    var section: String?
    /// The engine's own forecast, where it has one.
    var crowd: TrainCrowd?

    init?(_ ride: JourneyRide) {
        guard let leg = ride.legs.first, ride.mode == .rail else { return nil }
        (operatorName, number, trip, date) = (
            leg.line.operator,
            leg.hasNumber ? leg.number : "",
            leg.tripID,
            leg.serviceDate
        )
        (uic, toUic) = (ride.from.uic, ride.to.uic)
        (line, platform) = (leg.line.name, ride.from.quay.label)
        departure = (ride.from.timetabledDep ?? ride.from.expectedDep).map { Date(kante: $0) }
        section = TrainSplit(legs: ride.legs)?.destination
        if ride.from.hasOccupancy {
            let f = TrainCrowd(
                first: Crowding.level(ride.from.occupancy.first),
                second: Crowding.level(ride.from.occupancy.second)
            )
            if f.first != nil || f.second != nil { crowd = f }
        }
    }
}

nonisolated struct CoachOrder: Sendable {
    enum Missing: Sendable { case noKey, none, failed, operatorUnknown, pending }
    /// The coaches as they stand; `placed`: the platform's sectors are known.
    var coaches: [TrainCoach]?
    var placed = false
    var missing: Missing?
    var availableFrom: Date?
    var crowd: TrainCrowd?
    var crowdFailed = false
    /// "Section · Sectors A, B": where the part of the train to board stands.
    var section: (name: String, sectors: [String])?

    /// Something may be there when it is asked again soon.
    func retries(now: Date) -> Bool {
        crowdFailed ||
            (coaches == nil &&
                (missing == .failed ||
                    (missing == .pending && !(availableFrom.map { $0.timeIntervalSince(now) > 60 } ?? false))))
    }
    /// Neither coaches nor a forecast, and none to come.
    func isNothing(now: Date) -> Bool {
        coaches == nil && crowd == nil && !retries(now: now) &&
            (missing == .operatorUnknown || missing == CoachOrder.Missing.none || missing == .noKey)
    }

    /// What stands over the coaches, or for them.
    func caption(now: Date, retrying: Bool) -> String {
        if coaches !=
            nil
        {
            return placed ? String(localized: "Platform sector · Coach class") :
                String(localized: "Coach order · Sectors unknown")
        }
        if missing == .pending {
            let text = String(localized: "Coach order is published about 3 hours before the train starts")
            return availableFrom
                .flatMap {
                    $0 > now ? "\(text) (\(String(localized: "from \(SwissTime.clock($0.kanteSeconds))")))" : nil
                } ?? text
        }
        if missing ==
            .failed
        {
            return retrying ? String(localized: "Loading coach order…") :
                String(localized: "Coach order couldn’t be loaded")
        }
        return String(localized: "No coach order is published for this train")
    }
    static var nothing: String { String(localized: "No coach order or crowding forecast is published for this train") }

    init() {}

    init(_ found: Found, for q: CoachQuery) {
        guard var all = found.coaches(for: q) else {
            missing = found.hasAnswer ? CoachOrder.Missing.none : found.missing ?? CoachOrder.Missing.none
            availableFrom = found.availableFrom
            return
        }
        // (a formation may end at the split: reaching that station alone never tells the part)
        if let section = q.section {
            let goal = TrainSplit.destinationKey(section)
            for i in all
                .indices
            {
                all[i].reaches = all[i].reaches != false && all[i].goesTo.map(TrainSplit.destinationKey) == goal
            }
        }
        coaches = all
        placed = all.contains { !$0.sectors.isEmpty }
        if let section = q.section, placed {
            let sectors = Self.sectors(ofSection: all)
            if !sectors.isEmpty { self.section = (section, sectors) }
        }
    }

    /// The sectors only coaches of your part stand in: one may straddle two coupled trains.
    static func sectors(ofSection coaches: [TrainCoach]) -> [String] {
        if coaches.contains(where: \.sectors.isEmpty) { return [] }
        let other = Set(coaches.filter { $0.reaches != true }.flatMap(\.sectors))
        return Set(coaches.filter { $0.reaches == true && !$0.closed && $0.hasSeats }.flatMap(\.sectors))
            .subtracting(other).sorted()
    }

    /// The published time where it can be: never later than about 3 hours before departure (a day too late is read 6 hours earlier).
    static func published(_ at: Date?, departure: Date?) -> Date? {
        guard let at else { return nil }
        guard let departure else { return at }
        let latest = departure.addingTimeInterval(-3 * 3600 + 600), earlier = at.addingTimeInterval(-6 * 3600)
        return at <= latest ? at : earlier <= latest ? earlier : nil
    }

    /// What the two services said.
    struct Found: Sendable {
        var formation: Kante_V1_Formation?
        var trip: [TripFormation.Stop]?
        var missing: Missing?
        var availableFrom: Date?
        var hasAnswer: Bool { formation != nil || trip != nil }

        func coaches(for q: CoachQuery) -> [TrainCoach]? {
            trip.map { TripFormation.coaches($0, at: q.uic, toUic: q.toUic) } ?? TrainFormation.coaches(
                formation,
                at: q.uic,
                toUic: q.toUic
            )
        }
    }
}

/// transport.opendata.ch's formation of a trip.
nonisolated struct TripFormation: Decodable, Sendable {
    struct Stop: Decodable, Sendable {
        struct Station: Decodable, Sendable { var id: LooseString? }
        struct Coach: Decodable, Sendable {
            var position: Int?, sector: String?, number: LooseString?, type: String?, classes: [Int]?, offers: [
                String
            ]?,
                closed: Bool?
            func id(at uic: String) -> String {
                number
                    .flatMap { $0.value.isEmpty ? nil : "no:\($0.value)" } ?? "pos:\(position ?? 0)@\(uic)"
            }
        }
        struct Destination: Decodable,
            Sendable { var id: LooseString?, name: String?, fromPosition: Int?, toPosition: Int? }
        var station: Station?, coaches: [Coach]?, destinations: [Destination]?
    }
    var status: String?
    var availableFrom: String?
    var stops: [Stop]?

    private static let kinds: [String: TrainCoach.Kind] = [
        "coach": .coach,
        "family": .coach,
        "restaurant": .restaurant,
        "couchette": .sleeper,
        "sleeper": .sleeper,
        "baggage": .luggage,
        "locomotive": .loco
    ]

    /// The coaches at stop `uic`; which of them stop at `toUic` by their numbers there, or by the part's destination.
    static func coaches(_ stops: [Stop], at uic: String, toUic: String) -> [TrainCoach]? {
        func at(_ u: String) -> Stop? {
            stops.first { $0.station?.id?.value == u }
        }
        guard let here = at(uic), let list = here.coaches, !list.isEmpty else { return nil }
        let goals = here.destinations ?? [],
            there = at(toUic)?.coaches.map { Set($0.filter { $0.type != "parked" }.map { $0.id(at: toUic) }) }
        var out = list.enumerated().map { n, c -> TrainCoach in
            let pos = c.position.flatMap { $0 == 0 ? nil : $0 } ?? n + 1, offers = Set(c.offers ?? []),
                classes = Set(c.classes ?? []), type = c.type ?? ""
            // (a coach with seats but no class is none to send anyone to)
            let kind = !classes.isEmpty || (type != "coach" && type != "family") ? kinds[type] ?? .other : .other
            let goal = goals.count > 1 ? goals
                .first { ($0.fromPosition ?? 0) <= pos && pos <= ($0.toPosition ?? 0) } : nil, id = c.id(at: uic)
            let reaches: Bool? = goal?.id?.value == toUic ? true : there
                .map {
                    $0.contains(c.id(at: toUic)) ? true : id.hasPrefix("pos:") ? (goals.count > 1 ? nil : true) : false
                } ??
                nil
            return TrainCoach(
                id: id,
                pos: pos,
                number: c.number.flatMap { Int($0.value) }.flatMap { $0 > 0 ? $0 : nil },
                sectors: TrainFormation.sectorList(c.sector),
                classes: classes.isSuperset(of: [1, 2]) ? .both : classes.contains(1) ? .first : classes
                    .contains(2) ? .second : nil,
                kind: kind,
                length: kind == .loco ? 18.5 : 26.5,
                closed: c.closed == true || type == "parked",
                wheelchair: offers.contains("wheelchair"),
                bike: offers.contains("bicycle") || offers.contains("bicycleReservation"),
                stroller: offers.contains("stroller"),
                family: type == "family" || offers.contains("family"),
                business: offers.contains("business"),
                lowFloor: offers.contains("lowFloor"),
                goesTo: goal?.name,
                reaches: reaches
            )
        }
        if !out.contains(where: { $0.reaches == true }) { for i in out.indices { out[i].reaches = nil } }
        return out.sorted { $0.pos < $1.pos }
    }
}

/// Asks for a train's coaches and crowding while its strip is open: again after 2, 6, 15 and 40 seconds where that may help, and once
/// the coach order is due.
@Observable
final class CoachOrderModel {
    private(set) var order: CoachOrder?
    private(set) var retrying = false
    static let retryS = [2.0, 6, 15, 40], keptS = 180.0

    private static var kept: [CoachQuery: (order: CoachOrder, until: Date)] = [:]

    func run(_ q: CoachQuery, engineHasCrowd: Bool) async {
        if let hit = Self.kept[q], hit.until > AppClock.now { order = hit.order; retrying = false; return }
        order = nil
        var tries = 0
        while !Task.isCancelled {
            let got = await Self.load(q, engineHasCrowd: engineHasCrowd), now = AppClock.now
            if Task.isCancelled { return }
            retrying = got.retries(now: now) && tries < Self.retryS.count
            order = got
            if retrying {
                try? await Task.sleep(for: .seconds(Self.retryS[tries]))
                tries += 1
            } else {
                if !got.retries(now: now), got.missing != .pending {
                    if Self.kept.count > 40 { Self.kept = [:] }
                    Self.kept[q] = (got, now.addingTimeInterval(Self.keptS))
                }
                // (published later: asked for then, if the strip is still open)
                guard got.missing == .pending, let from = got.availableFrom,
                      case let wait = from.timeIntervalSince(now) + 20, wait > 0, wait < 3 * 3600 else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    @concurrent private nonisolated static func load(_ q: CoachQuery, engineHasCrowd: Bool) async -> CoachOrder {
        async let found = formation(q)
        async let crowd = crowding(q, engineHasCrowd: engineHasCrowd)
        var out = await CoachOrder(found, for: q)
        (out.crowd, out.crowdFailed) = await crowd
        return out
    }

    private nonisolated static func crowding(_ q: CoachQuery, engineHasCrowd: Bool) async -> (TrainCrowd?, Bool) {
        if engineHasCrowd, let crowd = q.crowd { return (crowd, false) }
        guard let dep = q.departure, !q.uic.isEmpty else { return (nil, false) }
        do { return (
            try await TrainFormationStore.shared
                .crowd(uic: q.uic, number: q.number, line: q.line, platform: q.platform, departure: dep),
            false
        ) } catch { return (nil, true) }
    }

    private nonisolated static func formation(_ q: CoachQuery) async -> CoachOrder.Found {
        let r = await TrainFormationStore.shared.formation(operatorName: q.operatorName, number: q.number, day: q.date)
        var own = CoachOrder.Found(formation: r.formation)
        switch r.missing {
        case .nokey: own.missing = .noKey
        case .failed: own.missing = .failed
        case .operatorUnknown: own.missing = .operatorUnknown
        case .noFormation, .unplaced, .pending: own.missing = CoachOrder.Missing.none
        case nil: break
        }
        if q.trip.isEmpty || r.formation?.vehicles
            .contains(where: { $0.stops.contains { $0.uic == q.uic } }) == true { return own }
        let alt = await trip(q)
        if alt.trip != nil { return alt }
        if own.formation != nil { return own }
        return CoachOrder.Found(
            missing: merged(own: own.missing, other: alt.missing),
            availableFrom: CoachOrder.published(alt.availableFrom, departure: q.departure)
        )
    }

    /// Why there are none, where neither service has them. `other` nil: it does not know the trip.
    nonisolated static func merged(own: CoachOrder.Missing?, other: CoachOrder.Missing?) -> CoachOrder.Missing {
        switch other {
        case .pending: return .pending
        case CoachOrder.Missing.none?: return CoachOrder.Missing.none
        case nil: return own == .failed ? .failed : CoachOrder.Missing.none
        case .failed: return own == .operatorUnknown ? .operatorUnknown : .failed
        default: return own == .failed ? .failed : own == CoachOrder.Missing.none ? CoachOrder.Missing
            .none : .operatorUnknown
        }
    }

    private nonisolated static func trip(_ q: CoachQuery) async -> CoachOrder.Found {
        var c = URLComponents(string: "https://transport.opendata.ch/v1/formation")!
        c.queryItems = [URLQueryItem(name: "id", value: q.trip), URLQueryItem(name: "date", value: q.date)]
        guard let url = c.url, let (data, response) = try? await SearchHTTP.session.data(
            for: URLRequest(url: url, timeoutInterval: 8),
            upTo: TrainFormationStore.maxBytes
        ) else { return .init(missing: .failed) }
        return read(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The service's answer; `missing` nil: it does not know the trip.
    nonisolated static func read(_ data: Data, status: Int) -> CoachOrder.Found {
        guard status == 200, let a = try? JSONDecoder().decode(TripFormation.self, from: data) else {
            return .init(missing: status == 404 ? CoachOrder.Missing.none : .failed)
        }
        switch a.status {
        case "available": return a.stops
            .flatMap { $0.isEmpty ? nil : CoachOrder.Found(trip: $0) } ?? .init(missing: CoachOrder.Missing.none)
        case "pending": return .init(missing: .pending, availableFrom: a.availableFrom.flatMap(date))
        case "unsupported": return .init(missing: .operatorUnknown)
        case "unknown": return .init(missing: nil)
        case "none": return .init(missing: CoachOrder.Missing.none)
        default: return .init(missing: .failed)
        }
    }

    private nonisolated static func date(_ iso: String) -> Date? {
        (try? Date(iso, strategy: .iso8601)) ?? (try? Date(
            iso,
            strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        ))
    }
}
