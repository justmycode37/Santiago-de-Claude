import CoreLocation
import Foundation

// A journey as it is told to others, and kept for when there is no signal (apps/web/src/app/journey-actions.ts).

nonisolated extension JourneyTimeline {
    private func clock(_ t: Double?) -> String {
        t.map { SwissTime.clock(UInt32(max(0, $0))) } ?? "--:--"
    }

    /// "14:05 – 15:10 · IC 8 → Tram 6".
    var headline: String { headline(from: start, to: end) }
    private func headline(from: Double?, to: Double?) -> String {
        let lines = rides.map(\.line.label).joined(separator: " → ")
        return "\(clock(from)) – \(clock(to)) · \(lines.isEmpty ? String(localized: "On foot") : lines)"
    }
    /// The headline and a line a ride.
    var description: String { description(from: start, to: end) }
    private func description(from: Double?, to: Double?) -> String {
        ([headline(from: from, to: to)] + rides.map { r in
            "\(clock(r.from.live(arrival: false))) \(r.from.stopName) → \(clock(r.to.live(arrival: true))) \(r.to.stopName) · \(r.line.label)"
        }).joined(separator: "\n")
    }

    /// One from on board is looked for from the stop passed last: early enough to walk to its platform (`ABOARD_LEAD_S`).
    private static let aboardLeadS = 300
    /// The stop passed last, where a journey from on board starts: wherever the trip was planned from, it is found again from there only.
    var boarded: JourneyEnd? {
        rides.first.flatMap { $0.legs[0].onboard && $0.from.quay.hasPos ? JourneyEnd($0.from) : nil }
    }
    /// The journey on show, to be found again.
    func shown(from: JourneyEnd, to: JourneyEnd, arriveBy: Bool) -> SharedJourney {
        let lead = rides.first?.legs[0].onboard == true ? Self.aboardLeadS : 0
        return SharedJourney(
            from: boarded ?? from,
            to: to,
            arriveBy: arriveBy,
            at: arriveBy ? Int(journey.arr) : Int(journey.dep) - lead,
            rides: journey.ridesKey,
            via: via
        )
    }

    private var firstRide: Int? { steps.firstIndex { $0.kind == .ride } }
    private var lastRide: Int? { steps.lastIndex { $0.kind == .ride } }
    /// The first via is before the first ride.
    private var isViaFirst: Bool { viaVisits.first?.spot.map { $0.i < firstRide ?? 0 } == true }
    private func stop(_ c: Kante_V1_StopCall?, viaThere: Bool) -> JourneyEnd? {
        guard let c, c.quay.hasPos, !c.stopName.isEmpty, !viaThere,
              via?.all.contains(where: { $0.place.kanteID == c.quay.stationID }) != true else { return nil }
        return JourneyEnd(c)
    }

    /// It for a link: not from where the sender is but from the stop it boards at (and to the stop, likewise). A via on that walk, or at that stop, is
    /// where it begins: the rides are the same. A link says when it leaves only of one on foot, and of the others by their rides.
    func forAll(_ s: SharedJourney) -> SharedJourney {
        let first = rides.first?.from, last = rides.last?.to
        var vias = s.via?.all ?? []
        func placed(_ c: Kante_V1_StopCall?) -> JourneyEnd? {
            c.flatMap { $0.quay.hasPos && !$0.stopName.isEmpty ? JourneyEnd($0) : nil }
        }
        var board = placed(first), alight = placed(last)
        if s.from.isSenders, let first, let v = vias.first,
           v.place.kanteID == first.quay.stationID || isViaFirst
        {
            board = v.place
            vias.removeFirst()
        }
        if s.to.isSenders, let last, let v = vias.last,
           v.place.kanteID == last.quay.stationID || visit(1).map({ $0.i > lastRide ?? 0 }) == true
        {
            alight = v.place
            vias.removeLast()
        }
        var out = s.namedForAll(board: board, alight: alight)
        out.via = .chain(vias)
        let off = s.from.isSenders && board != nil, on = s.to.isSenders && alight != nil
        (out.arriveBy, out.at) = (
            false,
            (off ? first?.planned(arrival: false) : nil).map { Int($0) - 60 } ?? Int(journey.dep)
        )
        out.description = description(
            from: off ? first?.live(arrival: false) : start,
            to: on ? last?.live(arrival: true) : end
        )
        return out
    }

    /// What is saved: from the stop it boards at where it starts where the traveller is.
    func toKeep(_ s: SharedJourney) -> SavedJourneyDraft {
        let board = stop(
            rides.first?.from,
            viaThere: isViaFirst
        )
        let call = rides.first?.from
        let draft = BookmarkRequest(
            startTitle: s.from.title,
            at: s.at,
            arriveBy: s.arriveBy,
            dep: Int(start),
            arr: Int(end),
            board: board.flatMap { stop in
                call?.live(arrival: false).map {
                    BookmarkRequest.Stop(
                        dep: Int($0),
                        planned: call?.planned(arrival: false).map { Int($0) },
                        lat: stop.latitude, lon: stop.longitude, title: stop.title
                    )
                }
            }
        )
        var out = s
        guard let keep: BookmarkDecision = Rules.ask(.savedTrips, ["draft": draft]) else {
            out.rides = ""
            return SavedJourneyDraft(journey: out, dep: 0, arr: 0)
        }
        if keep.station, let board { out.from = board }
        out.at = keep.at
        out.description = description(from: Double(keep.dep), to: end)
        return SavedJourneyDraft(journey: out, dep: keep.dep, arr: keep.arr, timeline: self, fromBoard: keep.station)
    }
}

private nonisolated struct BookmarkRequest: Encodable {
    struct Stop: Encodable {
        var dep: Int, planned: Int?, lat: Double, lon: Double, title: String
    }
    var startTitle: String, at: Int, arriveBy: Bool, dep: Int, arr: Int, board: Stop?
}

private nonisolated struct BookmarkDecision: Decodable {
    var at: Int, dep: Int, arr: Int, station: Bool
}

/// What goes to the system's sheet.
nonisolated struct ShareItems: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let link: URL?
    var items: [Any] { [text] + [link].compactMap(\.self) }
}

nonisolated struct SavedJourneyDraft: Sendable {
    var journey: SharedJourney, dep: Int, arr: Int
    var timeline: JourneyTimeline?
    var fromBoard = false

    /// Only encode the local copy when saving, never when checking the bookmark.
    var plan: KeptJourney? {
        timeline.flatMap { KeptJourney($0, withLive: true, fromBoard: fromBoard) }
    }
}

nonisolated extension SharedJourney {
    /// "Leaves 14:05 · Today" (its first ride), "Arrives by 15:00 · Tomorrow".
    func when(now: Date = AppClock.now) -> String {
        let dep = rideKeys.first?.split(separator: "|").dropFirst().first.flatMap { Int($0) }
        let at = arriveBy ? at : dep ?? at
        let clock = SwissTime.clock(UInt32(clamping: at)), day = SwissTime.dayLabel(
            Date(timeIntervalSince1970: Double(at)),
            now: now
        )
        return "\(arriveBy ? String(localized: "Arrives by \(clock)") : String(localized: "Leaves \(clock)")) · \(day)"
    }
    /// What goes with the link: "Bern to Zürich HB", and the same with its description.
    var shareTitle: String { String(localized: "\(JourneyEnd.shown(from.title)) to \(JourneyEnd.shown(to.title))") }
    func shareText(now: Date = AppClock.now) -> String {
        "\(shareTitle): \(description ?? when(now: now))"
    }

    enum Message {
        static var gone: String {
            String(localized: "That journey isn’t offered any more. These are the journeys for the same trip.")
        }
        static var unreadable: String { String(localized: "This shared journey could not be read.") }
        static var noMeeting: String { String(localized: "You can’t catch their trains from here") }
        static var older: String {
            String(localized: "This older link doesn’t say which trains. These leave around its time.")
        }
        /// What is no longer as it was in the journey that was shared or saved; nil: it is as it was.
        static func changed(_ changes: [Kante_V1_WantedChange]) -> String? {
            // (a station that is no more has no name to say)
            let told = changes.filter { !$0.stop.isEmpty }
            if told.isEmpty { return changes.isEmpty ? nil : gone }
            return told.map { c in
                let was = SwissTime.clock(c.dep)
                if !c.hasDepNow { return String(localized: "The \(was) from \(c.stop) no longer runs.") }
                return c.hasLineNow
                    ? String(localized: "The \(was) from \(c.stop) is now line \(c.lineNow)")
                    : String(localized: "Now leaves \(c.stop) at \(SwissTime.clock(c.depNow)) instead of \(was)")
            }.joined(separator: "\n")
        }
    }
}

/// The journey as it was when the app went away, for reading it without a signal.
nonisolated struct JourneyCopy: Codable, Hashable, Sendable {
    struct Ride: Codable, Hashable, Sendable { var dep, line, from, fromAt, arr, to, toAt: String }
    static let key = "santiago.journey-copy.v1"
    var to: String
    var at: Date
    var end: Date
    var rides: [Ride]

    init?(_ t: JourneyTimeline, now: Date = AppClock.now) {
        func platform(_ r: JourneyRide, _ arrival: Bool) -> String {
            let c = arrival ? r.to : r.from, p = c.quay.label + (c.quay.hasSectors ? c.quay.sectors : "")
            return p.isEmpty ? "" : "\(QuayText.noun(for: r.line)) \(p)"
        }
        func clock(_ t: Double?) -> String {
            t.map { SwissTime.clock(UInt32($0)) } ?? "--:--"
        }
        rides = t.rides.map { r in
            let label = r.line.label, mode = r.line.mode.rawValue
            return Ride(
                dep: clock(r.from.live(arrival: false)),
                line: label.first?
                    .isNumber == true ? "\(mode.prefix(1).uppercased())\(mode.dropFirst()) \(label)" : label,
                from: r.from.stopName,
                fromAt: platform(r, false),
                arr: clock(r.to.live(arrival: true)),
                to: r.to.stopName,
                toAt: platform(r, true)
            )
        }
        if rides.isEmpty { return nil }
        (to, at, end) = (t.destination, now, Date(timeIntervalSince1970: t.end))
    }

    /// What was kept, where it still helps: for the same destination, at most 12 hours old and until half an hour after its end.
    init?(data: Data?, to: String, now: Date = AppClock.now) {
        guard let data, var c = try? JSONDecoder().decode(JourneyCopy.self, from: data), c.to == to,
              now.timeIntervalSince(c.at) <= 12 * 3600,
              now.timeIntervalSince(c.end) <= 1800 else { return nil }
        c.rides = c.rides.prefix(12)
            .filter { [$0.dep, $0.line, $0.from, $0.fromAt, $0.arr, $0.to, $0.toAt].allSatisfy { $0.count <= 200 } }
        if c.rides.isEmpty { return nil }
        self = c
    }
    var data: Data? { try? JSONEncoder().encode(self) }
    var title: String { String(localized: "Your journey as it was at \(SwissTime.clock(at.kanteSeconds))") }
}

nonisolated extension JourneyEnd {
    /// The stop of a call; its station where it has one.
    init(_ c: Kante_V1_StopCall) {
        self.init(
            title: c.stopName,
            at: c.quay.pos.coordinate,
            kanteID: c.quay.stationID.hasPrefix("st:") ? c.quay.stationID : nil
        )
    }
}
