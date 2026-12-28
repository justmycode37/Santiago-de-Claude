import Foundation

/// What one picture shows on one vehicle. `at`: seconds.
nonisolated struct DisplayReading: Sendable {
    var frameID: String
    var at: Double
    /// The text on its display.
    var seen: Sight.Display
    /// Two displays in one box: it says nothing about either.
    var ambiguous = false
}

/// What a vehicle's display names: a departure that is not yours, or several it fits equally.
nonisolated struct OtherDisplay: Hashable, Sendable {
    /// "9 → Wabern", or for several "9/19 → Wabern" (one destination) or "7 → A / 9 → B".
    var name: String
    /// The names of these displays (`Sight.Displays`).
    var displays: Set<String>
}

nonisolated struct VehicleDecision: Sendable {
    enum State: String, Sendable { case unknown, wrong, match }

    var state: State
    var reason: String
    /// What the display names: "mine", "out_of_service", "other:…"; nil: nothing.
    var key: String?
    /// The other service the display shows (state `.wrong`).
    var other: OtherDisplay?
    /// How many distinct pictures back this answer.
    var frames: Int?

    init(_ state: State, _ reason: String, key: String? = nil, other: OtherDisplay? = nil, frames: Int? = nil) {
        self.state = state; self.reason = reason; self.key = key; self.other = other; self.frames = frames
    }

    /// Two things pictures said agree: the same, or two other departures that can be one.
    func agrees(with b: VehicleDecision) -> Bool {
        guard let key, let other = b.key else { return false }
        if key == other { return true }
        guard let x = self.other, let y = b.other else { return false }
        return !x.displays.isDisjoint(with: y.displays)
    }
}

/// What vehicles' displays say, against the ride you want and what else leaves here: the shared rules for one picture (`Sight`), and the decision over the
/// last two seconds of pictures (`decide` in apps/web/src/arcore.ts).
nonisolated final class DisplayMatcher {
    private let sight = Sight()
    /// The ride's own display first, then the board's.
    private(set) var departures: [Sight.Departure] = []
    private var before: [String] = []
    /// For each of `departures` the name of its display.
    private(set) var displays: [String?] = []
    /// 0–1 for each: how likely it is in view now (its live time). Only ever orders the names of departures the text fits equally.
    private var ranks: [Double] = []
    /// What the pictures show against these departures: each is judged again while it stays in the 2 s window.
    private var shown: [String: Sight.Shown] = [:]

    static let rankedFrames = 3, consensusMin = 0.35, singleFrameMin = 0.6

    /// `board`: what leaves here, `ranks` how likely each is in view; `before`: the ride's stops before one gets off.
    func expect(_ ride: Sight.Departure, board: [Sight.Departure], ranks: [Double] = [], before: [String]) {
        let all = [ride] + board
        self.ranks = [0] + ranks
        guard all != departures || before != self.before else { return }
        (departures, self.before, shown) = (all, before, [:])
        let said: Sight.Displays? = sight.ask("departures", Sight.Departures(
            departures: all,
            wanted: 0,
            before: before
        ))
        displays = said?.displays ?? all.map { _ in nil }
    }

    /// What one picture shows on one vehicle; nil: no text.
    func read(_ texts: [SeenText], detection d: VehicleDetection, others: [TextBox], at: Double,
              frameID: String) -> DisplayReading?
    {
        let seen: Sight.Display? = sight.ask("display", Sight.Vehicle(
            texts: texts,
            vehicle: d.box,
            score: d.score,
            others: others
        ))
        guard let seen, !seen.texts.isEmpty else { return nil }
        return DisplayReading(frameID: frameID, at: at, seen: seen)
    }

    func compare(_ seen: Sight.Display) -> Sight.Shown? {
        departures.isEmpty ? nil : sight.ask("compare", seen)
    }

    func shows(_ r: DisplayReading) -> Sight.Shown? {
        if let hit = shown[r.frameID] { return hit }
        guard let s = compare(r.seen) else { return nil }
        if shown.count >= 64 { shown = [:] }
        shown[r.frameID] = s
        return s
    }

    /// What one picture says on its own, and how sure that is: the ride's display, clearly another one, or out of service.
    func says(_ r: DisplayReading) -> (claim: VehicleDecision, sure: Double)? {
        guard let s = shows(r) else { return nil }
        switch s.shows {
        case .outOfService: return (VehicleDecision(.wrong, "out_of_service", key: "out_of_service", frames: 1), s.sure)
        case .wanted: return (VehicleDecision(.match, "display_matches", key: "mine", frames: 1), s.sure)
        case .other:
            guard let other = other(s) else { return nil }
            let reason = s.endsBefore != nil ? "display_short_turn_before_alighting" : "display_matches_other_departure"
            let key = "other:" + other.displays.sorted().joined(separator: "+")
            return (VehicleDecision(.wrong, reason, key: key, other: other, frames: 1), s.sure)
        case .nothing, .unlisted, .unclear: return nil
        }
    }

    /// A display that nothing leaving here has: a line's number with a name beside it. It takes back what was remembered of a vehicle, but names nothing itself.
    /// Other text that fits nothing is nearly always an advert or badly read (on the filmed trams, twice or more in 24 of 146 passes of the right one).
    func isUnlisted(_ r: DisplayReading) -> Bool {
        guard shows(r)?.shows == .unlisted else { return false }
        let texts = r.seen.texts.filter { $0.score >= 0.7 }
        return texts.contains { $0.text.contains(#/^\s*[A-Za-z]{0,2}\s?[0-9]{1,3}[A-Za-z]?\s+\p{L}{3}/#) }
            || texts.filter(\.isLineNumber).contains { n in texts.contains { t in
                let h = max(t.box.h, n.box.h), gap = max(t.box.x - n.box.maxX, n.box.x - t.box.maxX)
                return t.text.contains(#/\p{L}{3}/#) && abs(t.box.midY - n.box.midY) <= h * 0.3 && gap >= 0 && gap <= h * 2
                    && (0.5 ... 1.8).contains(t.box.h / n.box.h)
            } }
    }

    /// One name for the displays it can be, the likeliest in view first; one destination when they all go there.
    private func other(_ s: Sight.Shown) -> OtherDisplay? {
        if s.departures.isEmpty {
            // (a stop of the ride itself, where no departure ends by the timetable)
            guard let i = s.endsBefore, before.indices.contains(i), let ride = departures.first else { return nil }
            return OtherDisplay(name: "\(ride.line) → \(before[i])", displays: ["\(ride.line)|\(before[i])"])
        }
        var kinds: [(departure: Sight.Departure, display: String, rank: Double)] = []
        for all in s.departures {
            let all = all.filter(departures.indices.contains)
            guard let first = all.first, let display = displays[first] else { return nil }
            kinds.append((departures[first], display, all.map { ranks.indices.contains($0) ? ranks[$0] : 0 }.max()!))
        }
        kinds = stableSorted(kinds) { $0.rank > $1.rank } // (equal ones stay by their line's number)
        var lines: [String] = []
        for k in kinds where !lines.contains(k.departure.line) { lines.append(k.departure.line) }
        let to = kinds[0].departure.destination
        let name = kinds.allSatisfy { $0.departure.destination == to } ? "\(lines.joined(separator: "/")) → \(to)"
            : kinds.map { "\($0.departure.line) → \($0.departure.destination)" }.joined(separator: " / ")
        return OtherDisplay(name: name, displays: Set(kinds.map(\.display)))
    }

    /// Nothing else leaves here (as far as is known): nothing could prove a misreading wrong.
    private var isAlone: Bool { Set(displays.compactMap(\.self)).count < 2 }

    // MARK: The decision over the last 2 s

    /// Is the vehicle whose readings these are the ride you want? now / lastSeen in seconds. Never stronger than
    /// `.match`: binding a vehicle to a trip is a separate check.
    func decide(_ readingsIn: [DisplayReading], lastSeen: Double, now: Double) -> VehicleDecision {
        guard let own = displays.first, own != nil else { return VehicleDecision(.unknown, "missing_journey_display") }
        guard now >= lastSeen && now - lastSeen < 0.8 else { return VehicleDecision(.unknown, "track_stale") }
        let inTime = readingsIn.filter { $0.at <= now && now - $0.at <= 2 }
        guard let latest = inTime.last,
              now - latest.at < 0.8 else { return VehicleDecision(.unknown, "display_stale") }
        // (one picture counts once)
        var frames = Set<String>()
        let readings = inTime.filter { frames.insert($0.frameID).inserted }
        let closed = readings.filter { shows($0)?.shows == .outOfService }.count
        if closed > 0 { return VehicleDecision(.wrong, "out_of_service", key: "out_of_service", frames: closed) }
        if readings.contains(where: \.ambiguous) { return VehicleDecision(.unknown, "ambiguous_display") }

        let said = readings.compactMap { r in says(r).map { (claim: $0.claim, sure: $0.sure, at: r.at) } }
        func answer(_ claim: VehicleDecision) -> VehicleDecision {
            var d = claim
            d.frames = said.filter { $0.claim.key == claim.key }.count
            // (nothing else leaves here to prove a misreading wrong: then three pictures over 0.8 s, the newest among them)
            guard claim.state == .match, isAlone else { return d }
            let mine = said.filter { $0.claim.key == claim.key }
            return mine.count >= 3 && latest.at - mine[0].at >= 0.8 && mine.last?.at == latest.at ? d
                : VehicleDecision(.unknown, "insufficient_temporal_evidence")
        }
        let top = Array(stableSorted(said) { $0.sure > $1.sure }.prefix(Self.rankedFrames))
        var votes: [(claim: VehicleDecision, count: Int, best: Double, least: Double)] = []
        for t in top {
            if let i = votes.firstIndex(where: { $0.claim.key == t.claim.key }) {
                votes[i].count += 1
                votes[i].least = t.sure
            } else { votes.append((t.claim, 1, t.sure, t.sure)) }
        }
        // (the surest come first, so of two with as many votes the first is the surer one)
        if let leader = stableSorted(votes, by: { $0.count > $1.count }).first {
            let split = VehicleDecision(.unknown, "display_matches_several_departures")
            if leader.count >= 2, leader.least >= Self.consensusMin {
                let rival = votes.filter { $0.claim.key != leader.claim.key }.map(\.best).max() ?? 0
                return rival >= leader.best * 0.8 ? split : answer(leader.claim)
            }
            if top[0].sure >= Self.singleFrameMin {
                let isDoubted = said.contains { $0.claim.key != top[0].claim.key && $0.sure >= top[0].sure * 0.5 }
                return isDoubted ? split : answer(top[0].claim)
            }
        }
        return VehicleDecision(.unknown, "display_unreadable")
    }
}
