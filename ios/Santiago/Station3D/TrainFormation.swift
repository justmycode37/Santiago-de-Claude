import Foundation

/// A coach (or locomotive) of a train as it stands at one stop: its place, the platform's sectors it is in, class and
/// the pictograms on it. From the Train Formation Service by way of the engine (`GetFormation`); see
/// `src/train-formation.ts` and docs/train-formation.md in the web app.
nonisolated struct TrainCoach: Hashable, Sendable, Identifiable {
    enum Kind: String, Sendable { case coach, loco, restaurant, sleeper, luggage, other }
    /// Which classes it has seats of.
    enum Classes: Int, Sendable { case first = 1, second = 2, both = 12 }

    /// The same vehicle at every stop: its European vehicle number, else "pos:<position>".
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

    /// The railway's code in the Train Formation Service from the timetable's operator name.
    static func evu(of operatorName: String?) -> String? {
        let s = operatorName ?? ""
        let rules: [(String, String)] = [
            (#"[ÖO]BB\b|sterreichische Bundesbahnen"#, "OeBB"),   // before SBB: "Bundesbahnen" is in both names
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
            (#"\bVDBB\b|Dolderbahn"#, "VDBB"),
        ]
        for (re, code) in rules where s.range(of: re, options: [.regularExpression, .caseInsensitive]) != nil { return code }
        return nil
    }

    /// "A-D" (or "D-A") → A, B, C, D; "AB" / "B,A" → A, B; "" → []. Sorted.
    static func sectorList(_ s: String?) -> [String] {
        let t = (s ?? "").uppercased().replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        if t.isEmpty || t == "N/A" { return [] }
        var out = Set<String>()
        for part in t.split(separator: ",") {
            let chars = Array(part)
            if chars.count == 3, chars[0].isLetter, chars[2].isLetter, chars[1] == "-" || chars[1] == "–",
               let a = chars[0].unicodeScalars.first?.value, let b = chars[2].unicodeScalars.first?.value {
                for c in min(a, b)...max(a, b) { if let u = Unicode.Scalar(c) { out.insert(String(Character(u))) } }
                continue
            }
            for ch in chars where ch.isASCII && ch.isLetter { out.insert(String(ch)) }
        }
        return out.sorted()
    }

    private static let locoPattern = #"^(Re|Ae|Ee|Am|Bm|Tm|Aem|Eem|Rem|Be|Ge|HGe|Gem)[\s_\d]"#

    static func kind(of v: Kante_V1_FormationVehicle) -> TrainCoach.Kind {
        let seats = v.seatsFirst + v.seatsSecond
        if v.restaurantPlaces > 0 && v.restaurantPlaces >= seats { return .restaurant }
        if v.beds > 0 { return .sleeper }
        if seats > 0 { return .coach }
        if (v.typeCode + " ").range(of: locoPattern, options: [.regularExpression, .caseInsensitive]) != nil { return .loco }
        return v.typeCode.hasPrefix("D") ? .luggage : .other
    }

    /// The coaches standing at stop `uic`, in the formation's order; nil when the formation does not have this stop.
    /// `toUic`: where you get off (a coach that does not stop there is marked); `arriving`: the coaches arriving count.
    static func coaches(_ formation: Kante_V1_Formation?, at uic: String, toUic: String? = nil, arriving: Bool = false) -> [TrainCoach]? {
        guard let formation else { return nil }
        let here: (String) -> Bool = { !$0.isEmpty && $0 == uic }
        let there: (String) -> Bool = { s in toUic != nil && !s.isEmpty && s == toUic }
        let goals = formation.stops.first { here($0.uic) }?.goals ?? []
        func goalOf(_ pos: Int) -> String? {
            guard goals.count >= 2 else { return nil }
            let g = goals.first { Int($0.fromPosition) <= pos && pos <= Int($0.toPosition) }
            return g.flatMap { $0.destination.isEmpty ? nil : $0.destination }
        }
        struct Cand { var v: Kante_V1_FormationVehicle; var sectors: String; var ends: Bool; var starts: Bool }
        var cands: [Cand] = []
        for v in formation.vehicles {
            guard let at = v.stops.first(where: { here($0.uic) }) else { continue }
            cands.append(Cand(v: v, sectors: at.sectors, ends: here(v.toUic), starts: here(v.fromUic)))
        }
        var leaving: [Cand]
        if arriving { leaving = cands.contains { !$0.starts } ? cands.filter { !$0.starts } : cands }
        else { leaving = cands.contains { !$0.ends } ? cands.filter { !$0.ends } : cands }
        // stable: the formation arriving (or leaving) first
        leaving = leaving.enumerated().sorted { a, b in
            let ka = arriving ? (a.element.ends ? 1 : 0) : (a.element.starts ? 1 : 0)
            let kb = arriving ? (b.element.ends ? 1 : 0) : (b.element.starts ? 1 : 0)
            return ka != kb ? ka > kb : a.offset < b.offset
        }.map(\.element)
        var seen = Set<String>()
        var out: [TrainCoach] = []
        for c in leaving {
            let v = c.v, pos = Int(v.position)
            let id = v.evn.isEmpty ? "pos:\(pos)" : v.evn
            guard seen.insert(id).inserted else { continue }
            let kind = kind(of: v)
            let c1 = v.seatsFirst > 0, c2 = v.seatsSecond > 0
            let status = v.status.isEmpty ? "Normal" : v.status
            let len = Double(v.lengthM)
            out.append(TrainCoach(
                id: id, pos: pos, number: v.hasNumber && v.number > 0 ? Int(v.number) : nil,
                sectors: sectorList(c.sectors),
                classes: c1 && c2 ? .both : c1 ? .first : c2 ? .second : nil,
                kind: kind,
                length: len > 8 && len < 40 ? len : kind == .loco ? 18.5 : 26.5,
                closed: v.closed || status.hasPrefix("Geschlossen"),
                declassed: status.contains("Deklassiert"),
                wheelchair: v.wheelchair || v.wheelchairSpaces > 0,
                bike: v.bike || v.bikePlatform || v.bikeHooks > 0,
                stroller: v.stroller, family: v.family, business: v.business, lowFloor: v.lowFloor,
                goesTo: goalOf(pos),
                reaches: toUic == nil ? nil : v.stops.contains { there($0.uic) }))
        }
        if out.isEmpty { return nil }
        // a formation that lists its coaches only where it starts and ends says nothing about where you get off
        if toUic != nil && !out.contains(where: { $0.reaches == true }) { for i in out.indices { out[i].reaches = nil } }
        return out.sorted { $0.pos < $1.pos }
    }

    /// The coaches to get on (indices): open, with seats, in the part of the train that stops where you get off, of
    /// your class, with a wheelchair space when you need one.
    static func coachesFor(_ coaches: [TrainCoach], travelClass: Int, wheelchair: Bool) -> (picks: [Int], missing: PickMissing?) {
        var pool = coaches.indices.filter { i in
            let c = coaches[i]
            return !c.closed && (c.kind == .coach || c.kind == .sleeper) && !c.sectors.isEmpty
        }
        let parts = Set(coaches.compactMap(\.goesTo))
        if pool.contains(where: { coaches[$0].reaches == true }) { pool = pool.filter { coaches[$0].reaches == true } }
        else if parts.count > 1 { return ([], .portion) }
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
}

/// Fetches formations from the engine, once per train and day (kept three minutes; a failure is asked again).
nonisolated final class TrainFormationService: @unchecked Sendable {
    static let shared = TrainFormationService()

    /// Why there are no coaches.
    enum Missing: String, Sendable { case nokey, noFormation = "none", failed, operatorUnknown = "operator", unplaced }

    struct Result: Sendable {
        var formation: Kante_V1_Formation?
        var missing: Missing?
    }

    private let kante: KanteClient
    private let lock = NSLock()
    private var cache: [String: (Date, Result)] = [:]

    init(kante: KanteClient = .shared) { self.kante = kante }

    /// The formation of train `number` of `operatorName` on `date` ("2026-11-24").
    func formation(operatorName: String, number: String, date: String) async -> Result {
        guard let evu = TrainFormation.evu(of: operatorName), !number.isEmpty else { return Result(missing: .operatorUnknown) }
        let num = Int(number).map(String.init) ?? number
        let id = "\(evu)|\(date)|\(num)"
        if let hit = lock.withLock({ cache[id] }), -hit.0.timeIntervalSinceNow < 180 { return hit.1 }
        var req = Kante_V1_FormationRequest()
        req.evu = evu; req.date = date; req.train = num
        let result: Result
        do {
            result = Result(formation: try await kante.formation(req))
        } catch let e as KanteError {
            switch e.code {
            case KanteError.failedPrecondition, 12: result = Result(missing: .nokey)   // 12: UNIMPLEMENTED
            case KanteError.notFound: result = Result(missing: .noFormation)
            default: result = Result(missing: e.reason == .off ? .nokey : .failed)
            }
        } catch {
            result = Result(missing: .failed)
        }
        if result.missing != .failed { lock.withLock { cache[id] = (Date(), result) } }
        return result
    }
}
