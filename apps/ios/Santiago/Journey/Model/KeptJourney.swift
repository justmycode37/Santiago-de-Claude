import Foundation

/// A journey as it was planned, as it is kept on the device with a reminder to leave: its live times can be asked for whatever is on the page,
/// also after the app was ended, and it can be shown again once the planner offers it no more, for a ride of it is cancelled.
nonisolated struct KeptJourney: Codable, Sendable, Hashable {
    /// The rides it makes (`Journey.ridesKey`).
    var rides: String
    /// When it was kept.
    var at: Date
    /// The engine's words, as the rules keep them (docs/shared-logic.md#a-journey-and-its-live-times).
    private var words: String
    /// With what was heard last of its rides: delays, other platforms, cancellations. Else it is kept by the plan alone.
    private(set) var isWithLive: Bool
    /// The ways of its walks that were asked for since (through a station, say).
    private var ways: [StepWay.Kept]?
    private var via: JourneyVia?
    private var extraMin: Int

    /// - Parameter withLive: with what was heard live, for the journey that is followed. (A reminder to leave knows that itself.)
    init?(_ t: JourneyTimeline, at: Date = AppClock.now, withLive: Bool = false, fromBoard: Bool = false) {
        // (a bookmark from the traveller's position starts at the boarding stop, without the way there)
        guard let words = TimelineWire.keep(.init(board: fromBoard, heard: withLive, journey: t.journey.words))
        else { return nil }
        (rides, self.at, self.words, isWithLive) = (t.journey.ridesKey, at, words, withLive)
        (via, extraMin) = (t.via, t.extraMin)
        // (one from where they stood is none to go on with; and without the way to the first ride the steps are counted from there)
        let first = fromBoard ? t.steps.firstIndex { $0.kind == .ride } ?? 0 : 0
        ways = t.ways.compactMap { way in
            guard way.told.walked == nil, way.told.step >= first else { return nil }
            var way = way
            way.told.step -= first
            return way.kept
        }
    }
    /// What stands where a stop on the way was set is known by now.
    mutating func nameVias(_ named: (JourneyEnd) -> JourneyEnd) {
        via = via?.renamed(named)
    }

    /// It as steps, by the plan and what was heard live, where that is kept.
    func timeline(to destination: String, expected: String? = nil) -> JourneyTimeline? {
        guard expected.map({ !$0.isEmpty && $0 == rides }) != false, let j = Journey(words: words) else { return nil }
        var t = JourneyTimeline(j, destination: destination, via: via, extraMin: extraMin)
        for way in ways ?? [] { if let way = StepWay(way) { t.add(way) } }
        t.lay()
        return t
    }
}

nonisolated extension KeptJourney {
    private enum CodingKeys: CodingKey { case rides, at, words, isWithLive, ways, via, extraMin }
    /// As it was kept until early 2027: the journey, how it was planned, and what was heard of it, each by itself.
    private struct Apart: Decodable {
        struct Heard: Decodable { var at: Date, trip: Data }
        var record: Data, held: Data, heard: [Heard]?

        var words: String? {
            guard let plan = try? Kante_V1_Journey(serializedBytes: record),
                  let held = try? Kante_V1_HeldJourney(serializedBytes: held) else { return nil }
            var out = plan
            out.held = held
            out.known.plan = plan
            out.known.heard = (heard ?? []).compactMap { h in
                guard let trip = try? Kante_V1_Trip(serializedBytes: h.trip) else { return nil }
                return .with { ($0.trip, $0.at) = (trip, h.at.timeIntervalSince1970) }
            }
            return out.words
        }
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rides = try c.decode(String.self, forKey: .rides)
        at = try c.decode(Date.self, forKey: .at)
        ways = try c.decodeIfPresent([StepWay.Kept].self, forKey: .ways)
        via = try c.decodeIfPresent(JourneyVia.self, forKey: .via)
        extraMin = try c.decode(Int.self, forKey: .extraMin)
        if let words = try c.decodeIfPresent(String.self, forKey: .words) {
            (self.words, isWithLive) = (words, try c.decode(Bool.self, forKey: .isWithLive))
        } else {
            let old = try Apart(from: decoder)
            (words, isWithLive) = (old.words ?? "", old.heard != nil)
        }
    }
}

/// The journey a reminder to leave is set for, as it is now: its own, whatever the page shows or the list has by now (`JourneyStore.keepAwaited`).
nonisolated struct AwaitedJourney: Sendable {
    /// The reminder's trip (`TripReminders.tripID`).
    var trip: String
    private(set) var timeline: JourneyTimeline
    /// Made from what was kept: until something is heard of it, the reminder knows more than this.
    private(set) var isRebuilt = false

    init(trip: String, _ timeline: JourneyTimeline, isRebuilt: Bool = false) {
        (
            self.trip,
            self.timeline,
            self.isRebuilt
        ) = (trip, timeline, isRebuilt)
    }

    /// Whether the reminder can go by it.
    var isKnown: Bool { !isRebuilt || timeline.hasHeard(ride: 0) || timeline.rides.contains { $0.trouble() != nil } }

    /// `t` makes the same rides: what is heard of the one is heard of the other.
    func hasRides(of t: JourneyTimeline) -> Bool {
        !t.rides.isEmpty && t.journey.ridesKey == timeline.journey.ridesKey
    }
    /// It is the same trip.
    func isSame(as t: JourneyTimeline) -> Bool {
        t.destination == timeline.destination && hasRides(of: t)
    }

    /// Its destination was a pin, and has its name by now.
    mutating func name(_ destination: String) {
        timeline.destination = destination
    }
    mutating func take(_ heard: TimelineWire.Shown, now: Double) {
        timeline.take(heard)
        timeline.lay(now: now)
    }
    /// The page has it by a new plan, or with newer walks or live times: that counts. Where it is the same plan, what was heard last of it stays. (A journey
    /// with other rides is not the reminder's.)
    mutating func take(from t: JourneyTimeline) {
        guard isSame(as: t) else { return }
        // (the page may show the very plan that was kept)
        let isSamePlan = t.journey.planned == timeline.journey.planned
        isRebuilt = isRebuilt && isSamePlan
        var new = t
        if isSamePlan, timeline.journey.heardAt > t.journey.heardAt {
            new.takeNews(of: timeline)
            new.lay()
        }
        timeline = new
    }
}
