import Foundation
import SwiftProtobuf

/// A journey as it was planned, as it is kept on the device with a reminder to leave: its live times can be asked for whatever is on the page,
/// also after the app was ended, and it can be shown again once the planner offers it no more, for a ride of it is cancelled.
nonisolated struct KeptJourney: Codable, Sendable, Equatable {
    /// The rides it makes (`Journey.ridesKey`).
    var rides: String
    /// When it was kept.
    var at: Date
    /// The engine's record, and the walks that are others than its own (through a station, say), by part.
    private var record: Data
    private var walks: [Int: Data]
    private var via: JourneyVia?
    private var extraMin: Int

    init?(_ t: JourneyTimeline, at: Date = AppClock.now) {
        guard let record = try? t.journey.api.serializedData() else { return nil }
        (rides, self.at, self.record, via, extraMin) = (t.journey.ridesKey, at, record, t.via, t.extraMin)
        walks = t.journey.engineWalks.keys.reduce(into: [:]) { out, p in out[p] = try? t.journey.parts[p].walk?.serializedData() }
    }

    /// It as steps, by the plan: what was heard live since is not kept.
    func timeline(to destination: String) -> JourneyTimeline? {
        guard let api = try? Kante_V1_Journey(serializedBytes: record) else { return nil }
        var t = JourneyTimeline(Journey(api), destination: destination, via: via, extraMin: extraMin)
        for i in t.steps.indices where t.steps[i].isFoot && t.steps[i].walks.count == 1 {
            guard let p = JourneyStations.part(ofStep: i, in: t), let kept = walks[p], let walk = try? Kante_V1_Walk(serializedBytes: kept) else { continue }
            t.rewalked(i, walk, speed: 1)
            t.setWalk(walk, part: p)
        }
        t.applyLiveTimes()
        return t
    }
}

/// The journey a reminder to leave is set for, as it is now: its own, whatever the page shows or the list has by now (`JourneyStore.keepAwaited`).
nonisolated struct AwaitedJourney: Sendable {
    /// The reminder's trip (`TripReminders.tripID`).
    var trip: String
    private(set) var timeline: JourneyTimeline
    /// Made from what was kept: until something is heard of it, the reminder knows more than this.
    private(set) var isRebuilt = false

    init(trip: String, _ timeline: JourneyTimeline, isRebuilt: Bool = false) { (self.trip, self.timeline, self.isRebuilt) = (trip, timeline, isRebuilt) }

    /// Whether the reminder can go by it.
    var isKnown: Bool { !isRebuilt || timeline.hasHeard(ride: 0) || timeline.rides.contains { $0.trouble() != nil } }

    /// `t` makes the same rides: what is heard of the one is heard of the other.
    func hasRides(of t: JourneyTimeline) -> Bool { !t.rides.isEmpty && t.journey.ridesKey == timeline.journey.ridesKey }
    /// It is the same trip.
    func isSame(as t: JourneyTimeline) -> Bool { t.destination == timeline.destination && hasRides(of: t) }

    mutating func take(_ answers: [JourneyTimeline.LiveAnswer], at: Date) { timeline.take(answers, at: at) }
    /// The page has it with newer walks or live times. (Not from a new plan alone, which knows less than was heard since.)
    mutating func take(from t: JourneyTimeline) {
        guard isSame(as: t), zip(t.rides, timeline.rides).allSatisfy({ a, b in zip(a.live, b.live).allSatisfy { $0.at >= $1.at } }) else { return }
        (timeline, isRebuilt) = (t, false)
    }
}
