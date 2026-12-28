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
    func shown(from: JourneyEnd, to: JourneyEnd, arriveBy: Bool, options: Kante_V1_PlanOptions?) -> SharedJourney {
        let core = journey.coreKey, lead = rides.first?.legs[0].onboard == true ? Self.aboardLeadS : 0
        return SharedJourney(
            from: boarded ?? from,
            to: to,
            arriveBy: arriveBy,
            at: arriveBy ? Int(journey.arr) : Int(journey.dep) - lead,
            rides: journey.ridesKey,
            options: options,
            core: core.isEmpty ? nil : core,
            via: via
        )
    }

    private var firstRide: Int? { steps.firstIndex { $0.kind == .ride } }
    private var lastRide: Int? { steps.lastIndex { $0.kind == .ride } }
    private func stop(_ c: Kante_V1_StopCall?, viaThere: Bool) -> JourneyEnd? {
        guard let c, c.quay.hasPos, !c.stopName.isEmpty, !viaThere,
              via?.all.contains(where: { $0.place.kanteID == c.quay.stationID }) != true else { return nil }
        return JourneyEnd(c)
    }

    /// It for a link: not from where the sender is but from the stop it boards at, a minute before (and to the stop,
    /// likewise), unless a via is on that walk.
    func forAll(_ s: SharedJourney) -> SharedJourney {
        let first = rides.first?.from, last = rides.last?.to
        let board = stop(first, viaThere: viaSpot.map { $0.i < firstRide ?? 0 } ?? false), alight = stop(
            last,
            viaThere: spot(1).map { $0.i > lastRide ?? 0 } ?? false
        )
        var out = s.namedForAll(board: board, alight: alight)
        let off = s.from.isSenders && board != nil, on = s.to.isSenders && alight != nil
        if !s.arriveBy, off, let t = first?.planned(arrival: false) { out.at = Int(t) - 60 }
        if s.arriveBy, on, let t = last?.planned(arrival: true) { out.at = Int(t) + 60 }
        out.description = description(
            from: off ? first?.live(arrival: false) : start,
            to: on ? last?.live(arrival: true) : end
        )
        return out
    }

    /// What is saved: from the stop it boards at where it starts where the traveller is; with the options only where
    /// they are the sender's.
    func toKeep(_ s: SharedJourney, bySender: Bool) -> SavedJourneyDraft {
        let board = s.from.isSenders ? stop(
            rides.first?.from,
            viaThere: viaSpot.map { $0.i < firstRide ?? 0 } ?? false
        ) : nil
        var out = s
        out.options = bySender ? s.options : nil
        out.description = description
        if let board {
            out.from = board
            if !s.arriveBy, let t = rides.first?.from.planned(arrival: false) { out.at = Int(t) - 60 }
            out.description = description(from: rides.first?.from.live(arrival: false), to: end)
        }
        return SavedJourneyDraft(
            journey: out,
            dep: Int(board == nil ? start : rides[0].from.live(arrival: false) ?? start),
            arr: Int(end)
        )
    }
}

nonisolated struct SavedJourneyDraft: Sendable { var journey: SharedJourney; var dep: Int; var arr: Int }

nonisolated extension SharedJourney {
    /// "Leaves 14:05 · Today", "Arrives by 15:00 · Tomorrow".
    func when(now: Date = AppClock.now) -> String {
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

    /// The link: kept by the engine and short, else the one that holds the journey itself. `save` keeps a record and
    /// gives its id; refused with the options, it is asked again without. Several vias go in the link itself (`fitsRecord`).
    func shareLink(save: @Sendable (Kante_V1_SharedJourney) async throws -> Kante_V1_SaveShareResponse,
                   engine: URL) async -> (url: URL, short: Bool)?
    {
        guard fitsRecord else { return link().map { ($0, false) } }
        do {
            let kept: Kante_V1_SaveShareResponse
            do { kept = try await save(record) } catch let e as KanteError
                where e.reason == .refused && options != nil
            {
                var bare = record
                bare.clearOptions()
                kept = try await save(bare)
            }
            if Self.isID(kept.id) { return (engine.appendingPathComponent("s").appendingPathComponent(kept.id), true) }
        } catch {}
        return link().map { ($0, false) }
    }

    enum Message {
        static var gone: String {
            String(localized: "That journey isn’t offered any more. These are the journeys for the same trip.")
        }
        static var notOffered: String { String(localized: "The shared connection is no longer offered.") }
        static var unreadable: String { String(localized: "This shared journey could not be read.") }
        static var notKept: String { String(localized: "This shared journey is not kept any more.") }
        static var off: String {
            String(localized: "The journey planner is switched off, so the shared journey cannot be opened.")
        }
        static var offline: String {
            String(
                localized: "The shared journey could not be loaded. Check your internet connection and open the link again."
            )
        }
        static var noMeeting: String { String(localized: "You can’t catch their trains from here") }
        static var failed: String { String(localized: "Couldn't share the journey") }

        /// Why a link's record did not come.
        static func loading(_ e: Error) -> String {
            switch (e as? KanteError)?.reason {
            case .refused: return notKept
            case .off: return off
            default: return offline
            }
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
