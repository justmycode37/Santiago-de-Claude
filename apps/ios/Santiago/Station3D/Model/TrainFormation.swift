import Foundation

/// A coach (or locomotive) of a train as it stands at one stop: its place, the platform's sectors it is in, class and
/// the pictograms on it. From the Train Formation Service by way of the engine (`GetFormation`), else from
/// transport.opendata.ch; see `apps/web/src/train-formation.ts` and docs/train-formation.md in the web app.
nonisolated struct TrainCoach: Hashable, Sendable, Identifiable {
    enum Kind: String, Sendable { case coach, loco, restaurant, sleeper, luggage, other }
    /// Which classes it has seats of.
    enum Classes: Int, Sendable { case first = 1, second = 2, both = 12 }

    /// The same vehicle at every stop: its European vehicle number, the coach's number, else "pos:<position>".
    var id: String
    /// Its place in the train (1 = the first in the formation's order; locomotives count).
    var pos: Int
    /// The number on the coach (seat reservations).
    var number: Int?
    /// The platform's sectors it stands in at this stop.
    var sectors: [String]
    var classes: Classes?
    var kind: Kind
    /// Metres.
    var length: Double
    var closed = false
    /// Its class limits are lifted today (a 1st class coach anyone may use).
    var declassed = false
    var wheelchair = false
    var bike = false
    var stroller = false
    var family = false
    var business = false
    var lowFloor = false
    /// Where this part of the train goes, when it is split on the way.
    var goesTo: String?
    /// It stops where you get off; nil: not known.
    var reaches: Bool?

    var hasSeats: Bool { kind == .coach || kind == .sleeper }
}

nonisolated enum TrainFormation {
    /// Why no coach is recommended: the train splits and the data does not say which part goes on; no coach of your
    /// class; none with a wheelchair space.
    enum PickMissing: String, Sendable { case portion, travelClass = "class", wheelchair }

    private static func matches(_ s: String, _ re: String, caseInsensitive: Bool = true) -> Bool {
        s.range(of: re, options: caseInsensitive ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
    }

    /// The railway's code in the Train Formation Service from the timetable's operator name.
    static func evu(of operatorName: String?) -> String? {
        let s = operatorName ?? ""
        // OeBB (Oensingen-Balsthal) and ÖBB (Austria, not in the service) before SBB: "Bundesbahnen" is in both names
        if matches(s, #"Oensingen|\bOeBB\b"#, caseInsensitive: false) { return "OeBB" }
        if matches(s, #"[ÖO]BB\b|sterreichische Bundesbahnen"#) { return nil }
        let rules: [(String, String)] = [
            (#"\bSBB\b|Schweizerische Bundesbahnen|\bCFF\b|\bFFS\b"#, "SBBP"),
            (#"\bBLS\b"#, "BLSP"),
            (#"S[üu]dostbahn|\bSOB\b"#, "SOB"),
            (#"thurbo"#, "THURBO"),
            (#"Rh[äa]tische|\bRhB\b"#, "RhB"),
            (#"Zentralbahn|\bzb\b"#, "ZB"),
            (#"\bTPF\b|fribourgeois"#, "TPF"),
            (#"\bTRN\b|transN"#, "TRN"),
            (#"\bMBC\b|Morges-Bi[èe]re"#, "MBC"),
            (#"\bSZU\b|Sihltal"#, "SZU"),
            (#"\bVDBB\b|Dampfbahn Bern"#, "VDBB"),
        ]
        return rules.first { matches(s, $0.0) }?.1
    }

    /// "A-D" (or "D-A") → A, B, C, D; "AB" / "B,A" → A, B; "" → []. Sorted.
    static func sectorList(_ s: String?) -> [String] {
        let t = (s ?? "").uppercased().filter { !$0.isWhitespace }
        if t.isEmpty || t == "N/A" { return [] }
        func code(_ c: Character) -> UInt8? {
            c.asciiValue.flatMap { (65 ... 90).contains($0) ? $0 : nil }
        }
        var out = Set<String>()
        for part in t.split(separator: ",") {
            let chars = Array(part)
            if chars.count == 3, chars[1] == "-" || chars[1] == "–", let a = code(chars[0]), let b = code(chars[2]) {
                for c in min(a, b) ... max(a, b) { out.insert(String(UnicodeScalar(c))) }
            } else {
                for ch in chars where code(ch) != nil { out.insert(String(ch)) }
            }
        }
        return out.sorted()
    }

    /// The short codes of the service ("1", "2", "FA", "LK" …).
    private static let short: [String: (TrainCoach.Kind, TrainCoach.Classes?)] = [
        "1": (.coach, .first), "2": (.coach, .second), "12": (.coach, .both), "FA": (.coach, .second), "K": (
            .other,
            nil
        ), "CC": (.sleeper, .second),
        "WL": (.sleeper, nil), "WR": (.restaurant, nil), "W1": (.restaurant, .first), "W2": (.restaurant, .second),
        "LK": (
            .loco,
            nil
        ), "D": (.luggage, nil),
    ]

    private static func kindAndClasses(_ v: Kante_V1_FormationVehicle) -> (TrainCoach.Kind, TrainCoach.Classes?) {
        if !v.shortKind.isEmpty { return short[v.shortKind] ?? (.other, nil) }
        // (wider than the counts: their sum may be more than one of them holds)
        let seats = UInt64(v.seatsFirst) + UInt64(v.seatsSecond), kind: TrainCoach.Kind
        if v.restaurantPlaces > 0 && UInt64(v.restaurantPlaces) >= seats { kind = .restaurant }
        else if v.beds > 0 { kind = .sleeper }
        else if seats > 0 { kind = .coach }
        else if matches(v.typeCode + " ", #"^(Re|Ae|Ee|Am|Bm|Tm|Aem|Eem|Rem|Be|Ge|HGe|Gem)[\s_\d]"#) { kind = .loco }
        else { kind = v.typeCode.hasPrefix("D") ? .luggage : .other }
        return (kind, classes(first: v.seatsFirst > 0, second: v.seatsSecond > 0))
    }

    static func classes(first: Bool, second: Bool) -> TrainCoach
        .Classes?
    {
        first && second ? .both : first ? .first : second ? .second : nil
    }

    private static func finish(_ list: [TrainCoach], toUic: String?) -> [TrainCoach]? {
        if list.isEmpty { return nil }
        var out = list
        // a formation that lists its coaches only where it starts and ends says nothing about where you get off
        if toUic != nil && !out
            .contains(where: { $0.reaches == true }) { for i in out.indices { out[i].reaches = nil } }
        return out.enumerated().sorted { ($0.element.pos, $0.offset) < ($1.element.pos, $1.offset) }.map(\.element)
    }

    /// The coaches standing at stop `uic`, in the formation's order; nil when the formation does not have this stop.
    /// `toUic`: where you get off (a coach that does not stop there is marked); `arriving`: the coaches arriving count.
    static func coaches(_ formation: Kante_V1_Formation?, at uic: String, toUic: String? = nil,
                        arriving: Bool = false) -> [TrainCoach]?
    {
        guard let formation else { return nil }
        func here(_ s: String) -> Bool {
            !s.isEmpty && s == uic
        }
        let goals = formation.stops.first { here($0.uic) }?.goals ?? []
        var order: [String: Int] = [:]
        for (i, s) in formation.stops.enumerated() { order[s.uic] = i }
        // a vehicle is in the train between the stops it is said to run from and to
        func within(_ v: Kante_V1_FormationVehicle, _ u: String) -> Bool {
            guard let i = order[u] else { return true }
            if let a = order[v.fromUic], a > i { return false }
            if let b = order[v.toUic], i > b { return false }
            return true
        }
        struct Cand { var v: Kante_V1_FormationVehicle; var sectors: String; var ends: Bool; var starts: Bool }
        let cands = formation.vehicles.compactMap { v -> Cand? in
            guard let at = v.stops.first(where: { here($0.uic) }), within(v, uic) else { return nil }
            return Cand(v: v, sectors: at.sectors, ends: here(v.toUic), starts: here(v.fromUic))
        }
        // a railcar's coaches may all carry the number of the whole unit: those are told apart by type and turn
        func part(_ v: Kante_V1_FormationVehicle) -> String {
            "\(v.evn)|\(v.fromUic)|\(v.toUic)"
        }
        var places: [String: Set<UInt32>] = [:]
        for v in formation.vehicles where !v.evn.isEmpty { places[part(v), default: []].insert(v.position) }
        let units = Set(places.filter { $0.value.count > 1 }.map { String($0.key.split(
            separator: "|",
            omittingEmptySubsequences: false
        )[0]) })
        func identity(_ v: Kante_V1_FormationVehicle) -> String {
            if v.evn.isEmpty { return !v.shortKind.isEmpty && v.number > 0 ? "no:\(v.number)" : "" }
            guard units.contains(v.evn) else { return v.evn }
            let same = formation.vehicles.filter { part($0) == part(v) && $0.typeCode == v.typeCode }.map(\.position)
                .sorted()
            let n = same.firstIndex(of: v.position) ?? 0
            return "\(v.evn)/\(v.typeCode)\(n > 0 ? "#\(n)" : "")"
        }
        func turnsHere(_ c: Cand) -> Bool {
            arriving ? c.starts : c.ends
        }
        func first(_ c: Cand) -> Bool {
            arriving ? c.ends : c.starts
        }
        let staying = cands.contains { !turnsHere($0) } ? cands.filter { !turnsHere($0) } : cands
        var seen = Set<String>()
        var out: [TrainCoach] = []
        for c in staying.filter(first) + staying.filter({ !first($0) }) {
            let v = c.v, pos = Int(v.position), evn = identity(v)
            guard seen.insert(evn.isEmpty ? "pos|\(pos)" : "evn|\(evn)").inserted else { continue }
            let (kind, classes) = kindAndClasses(v), len = Double(v.lengthM)
            let goal = goals.count > 1 ? goals.first { Int($0.fromPosition) <= pos && pos <= Int($0.toPosition) } : nil
            out.append(TrainCoach(
                id: evn.isEmpty ? "pos:\(pos)" : evn, pos: pos, number: v.number > 0 ? Int(v.number) : nil,
                sectors: sectorList(c.sectors), classes: classes, kind: kind,
                length: len > 8 && len < 40 ? len : kind == .loco ? 18.5 : 26.5,
                closed: v.closed || v.status.hasPrefix("Geschlossen"),
                declassed: v.status.contains("Deklassiert"),
                wheelchair: v.wheelchair || v.wheelchairSpaces > 0,
                bike: v.bike || v.bikePlatform || v.bikeHooks > 0,
                stroller: v.stroller, family: v.family, business: v.business, lowFloor: v.lowFloor,
                goesTo: goal.flatMap { $0.destination.isEmpty ? nil : $0.destination },
                reaches: toUic.map { u in v.stops.contains { !$0.uic.isEmpty && $0.uic == u } && within(v, u) }
            ))
        }
        return finish(out, toUic: toUic)
    }

    // MARK: - transport.opendata.ch's formation by trip

    struct TripStop: Decodable, Sendable {
        struct Station: Decodable, Sendable { var id: LooseString? }
        struct Coach: Decodable, Sendable {
            var position: Int?
            var sector: String?
            var number: LooseString?
            var type: String?
            var classes: [Int]?
            var offers: [String]?
            var closed: Bool?
        }
        struct Destination: Decodable,
            Sendable { var id: LooseString?; var name: String?; var fromPosition: Int?; var toPosition: Int? }
        var station: Station?
        var coaches: [Coach]?
        var destinations: [Destination]?
    }
    struct TripAnswer: Decodable, Sendable { var status: String?; var availableFrom: String?; var stops: [TripStop]? }

    static func coaches(trip stops: [TripStop]?, at uic: String, toUic: String? = nil) -> [TrainCoach]? {
        func at(_ u: String) -> TripStop? {
            stops?.first { $0.station != nil && $0.station?.id?.value == u }
        }
        guard let here = at(uic), let list = here.coaches, !list.isEmpty else { return nil }
        func identity(_ c: TripStop.Coach, _ u: String) -> String {
            if let n = c.number?.value, !n.isEmpty { return "no:\(n)" }
            return "pos:\(c.position.map(String.init) ?? "")@\(u)"
        }
        let goals = here.destinations ?? []
        let there = toUic
            .flatMap { u in at(u)?.coaches.map { cs in Set(cs.filter { $0.type != "parked" }.map { identity(
                $0,
                u
            ) }) } }
        let kinds: [String: TrainCoach.Kind] = [
            "coach": .coach,
            "family": .coach,
            "restaurant": .restaurant,
            "couchette": .sleeper,
            "sleeper": .sleeper,
            "baggage": .luggage,
            "locomotive": .loco
        ]
        return finish(list.enumerated().map { idx, c in
            let pos = c.position.flatMap { $0 == 0 ? nil : $0 } ?? idx + 1, offers = Set(c.offers ?? []),
                cls = Set(c.classes ?? []), type = c.type ?? ""
            let kind = !cls.isEmpty || !(type == "coach" || type == "family") ? kinds[type] ?? .other : .other
            let goal = goals.count > 1 ? goals
                .first { ($0.fromPosition ?? 0) <= pos && pos <= ($0.toPosition ?? 0) } : nil
            let id = identity(c, uic), number = c.number.flatMap { Int($0.value) }
            let reaches: Bool?
            if let toUic, let g = goal?.id?.value, g == toUic { reaches = true }
            else if let toUic,
                    let there
            {
                reaches = there.contains(identity(c, toUic)) ? true : id
                    .hasPrefix("pos:") ? (goals.count > 1 ? nil : true) : false
            } else { reaches = nil }
            return TrainCoach(
                id: id,
                pos: pos,
                number: number.flatMap { $0 > 0 ? $0 : nil },
                sectors: sectorList(c.sector),
                classes: classes(first: cls.contains(1), second: cls.contains(2)),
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
        }, toUic: toUic)
    }

    // MARK: - Choosing

    /// The coaches to get on (indices): open, with seats, in the part of the train that stops where you get off, of
    /// your class, with a wheelchair space when you need one.
    static func coachesFor(_ coaches: [TrainCoach], travelClass: Int,
                           wheelchair: Bool) -> (picks: [Int], missing: PickMissing?)
    {
        var pool = coaches.indices
            .filter { !coaches[$0].closed && coaches[$0].hasSeats && !coaches[$0].sectors.isEmpty }
        if pool.contains(where: { coaches[$0].reaches == true }) { pool = pool.filter { coaches[$0].reaches == true } }
        else if coaches.contains(where: { $0.reaches == false }) || Set(coaches.compactMap(\.goesTo))
            .count > 1
        { return (
            [],
            .portion
        ) }
        pool = pool.filter { i in
            let c = coaches[i]
            return c.classes == .both || c.classes?.rawValue == travelClass || (travelClass == 2 && c.declassed)
        }
        if pool.isEmpty { return ([], .travelClass) }
        if wheelchair {
            pool = pool.filter { coaches[$0].wheelchair }
            if pool.isEmpty { return ([], .wheelchair) }
        }
        return (pool, nil)
    }

    /// The sectors that only the part of the train you need stands in (a sector can hold the end of one part and the
    /// start of the next: nobody is sent there).
    static func sectionSectors(_ coaches: [TrainCoach]) -> [String] {
        if coaches.contains(where: { $0.sectors.isEmpty }) { return [] }
        let other = Set(coaches.filter { $0.reaches != true }.flatMap(\.sectors))
        return Set(coaches.filter { $0.reaches == true && !$0.closed && $0.hasSeats }.flatMap(\.sectors))
            .subtracting(other).sorted()
    }
}
