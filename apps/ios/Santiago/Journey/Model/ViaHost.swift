import CoreLocation
import Foundation

// Where a journey changes, starts or ends at a via anyway, the via is said on that stop's own row, never in one beside it
// (apps/web/src/app/via-host.ts does the same).

nonisolated extension JourneyEnd {
    /// What the timetable and the maps call a town's main station, beside the town's name: "Zürich HB", "Zürich, Bahnhofquai/HB",
    /// "Bern, Bahnhof", "Basel SBB", "Genève, gare Cornavin".
    private static let stationWords: Set<String> = [
        "bahnhof",
        "hauptbahnhof",
        "hb",
        "hbf",
        "bhf",
        "bf",
        "bahnhofplatz",
        "bahnhofquai",
        "station",
        "gare",
        "stazione",
        "staziun",
        "sbb",
        "cff",
        "ffs",
        "sbbcffffs",
        "cornavin",
        "main",
        "centrale",
        "de",
        "la",
        "du",
        "di"
    ]
    /// The most a station's own stops are apart: its platforms, the forecourt, the trams beside it.
    private static let stationM = 300.0

    /// The words of a stop's name without those for "station", in any order.
    private static func core(_ title: String) -> Set<String> {
        // ("Zürich, Sihlquai/HB": the side of the station the stop is on)
        Set(Folding.anyWords(title.replacing(#/[^\s,/]+/(?=HB\b)/#, with: ""))).subtracting(stationWords)
    }
    private static func isStation(_ title: String) -> Bool {
        !Set(Folding.anyWords(title))
            .isDisjoint(with: stationWords.subtracting([
                "de",
                "la",
                "du",
                "di",
                "main"
            ]))
    }

    /// The same stop, or another of the same station: "Bern" and "Bern, Bahnhof", but not "Bern, Bärenplatz".
    func isSameStation(as o: JourneyEnd) -> Bool {
        if isSame(as: o) { return true }
        // (a town or a café beside the tracks is no stop of the station)
        guard station != nil || Self.isStation(title), o.station != nil || Self.isStation(o.title),
              OutsideModel.distanceM(
                  coordinate,
                  o.coordinate
              ) < Self.stationM else { return false }
        return Self.core(title) == Self.core(o.title)
    }
}

nonisolated extension [JourneyEnd] {
    /// Without a stop that comes right after itself.
    var withoutRepeats: [JourneyEnd] { reduce(into: []) { out, e in
        if out.last?.isSameStation(as: e) != true { out.append(e) }
    } }
}

nonisolated extension JourneyTimeline {
    /// The row that is the via's: the start, the destination, or where ride `n` is boarded or left.
    enum ViaHost: Hashable, Sendable { case start, end, board(Int), alight(Int) }

    /// Whose row says the via of number `n`; nil where it has one of its own (reached on foot) or the ride goes through it.
    func viaHost(_ n: Int, origin: String? = nil) -> ViaHost? {
        guard let via = via?.numbered(n), let spot = spot(n) else { return nil }
        let st = steps[spot.i]
        var stops: [(host: ViaHost, call: Kante_V1_StopCall)] = []
        func off(_ ride: Int?) {
            if let ride { stops.append((.alight(ride), rides[ride].to)) }
        }
        func on(_ ride: Int?) {
            if let ride { stops.append((.board(ride), rides[ride].from)) }
        }
        switch st.kind {
        case .change: off(st.from); on(st.next)
        case .ride:
            if spot.stop == 0 { on(st.ride) } else if spot.stop == rides[st.ride!].stops.count - 1 { off(st.ride) }
        default:
            // the walks to it and on from it: the rides right before and after them
            var a = spot.i, b = spot.i
            if spot.walk == .to, steps.indices.contains(b + 1), steps[b + 1].via == .from { b += 1 }
            if spot.walk == .from, a > 0, steps[a - 1].via == .to { a -= 1 }
            if a > 0 { off(steps[a - 1].ride) }
            if steps.indices.contains(b + 1) { on(steps[b + 1].ride) }
        }
        if let id = via.place.station, let s = stops.first(where: { $0.call.quay.stationID == id }) { return s.host }
        if let s = stops
            .first(where: { $0.call.quay.hasPos && JourneyEnd($0.call).isSameStation(as: via.place) }) { return s.host }
        // (the ends are known by their names only)
        guard spot.walk != nil else { return nil }
        let name = Folding.fold(via.place.title)
        if spot.i == 0, let origin, Folding.fold(origin) == name { return .start }
        return steps[spot.i...].allSatisfy({ $0.kind != .ride }) && steps[spot.i...]
            .contains(where: \.isFinal) && Folding.fold(destination) == name ? .end : nil
    }

    /// "Via", "Via · Stay 30 min": what the row of a stop says that is a via too.
    func viaMark(_ host: ViaHost, origin: String? = nil) -> String? {
        let here = (via?.all ?? []).filter { viaHost($0.number, origin: origin) == host }
        guard !here.isEmpty else { return nil }
        let stay = here.reduce(0) { $0 + $1.stayS }
        return stay > 0 ? "\(String(localized: "Via")) · \(JourneyVia.stayText(stay, chip: true))" :
            String(localized: "Via")
    }
}
