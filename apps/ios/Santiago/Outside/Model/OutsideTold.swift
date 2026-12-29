import Foundation

// What the widgets are told of the app's journeys and of the Now page's answers.

nonisolated extension OutsideJourney {
    /// The widget can ask for a single public ride, never the saved endpoints or walks.
    init?(_ s: SavedJourney) {
        guard let t = s.timeline else { return nil }
        self.init(followed: t)
        id = s.id
        asOf = s.heard ?? asOf
    }

    /// The one that is followed, to the minute, so that it is not news with every second. nil: on foot all the way.
    /// - Parameter aboard: the rides they were seen on
    init?(followed t: JourneyTimeline, aboard: Set<Int> = []) {
        func minute(_ s: Double) -> Double {
            (s / 60).rounded(.down) * 60
        }
        func key(_ ride: JourneyRide) -> String? {
            guard ride.legs.count == 1, let leg = ride.legs.first, leg.from.aimedDep > 0 else { return nil }
            for id in [leg.from.quay.stationID, leg.to.quay.stationID] {
                guard id.hasPrefix("st:"), !id.contains("|"),
                      !id.contains(where: { $0.isWhitespace }) else { return nil }
            }
            return leg.key
        }
        let rides = t.rides.enumerated().map { n, r in
            let q = QuayInfo(r, arrival: false)
            return Ride(
                label: r.line.label,
                category: r.line.category,
                number: r.line.number,
                operator: r.line.operator,
                toward: r.headsign,
                from: r.from.stopName,
                to: r.to.stopName,
                dep: minute(r.from.live(arrival: false) ?? t.start),
                arr: minute(r.to.live(arrival: true) ?? t.end),
                late: max(0, r.from.lateMinutes(arrival: false)),
                lateArr: max(0, r.to.lateMinutes(arrival: true)),
                platform: q.label.isEmpty ? nil : q.label,
                planned: q.label.isEmpty ? nil : q.planned,
                kind: OutsideDeparture.Kind(rawValue: q.kind.rawValue) ?? .platform,
                trouble: r.trouble(aboard: aboard.contains(n)),
                skipsBoth: r.skippedStop(aboard: false) == .from && r.skippedStop(aboard: true) == .to ? true : nil,
                isLive: r.live.contains { $0.trip?.isLive == true } ? true : nil,
                isAboard: aboard.contains(n) ? true : nil,
                ask: key(r),
                isMissed: !aboard.contains(n) && t.journey.saidChange(to: n)?.level == .missed ? true : nil
            )
        }
        guard let first = rides.first, let last = rides.last else { return nil }
        // (when it was heard last: in steps, for the same reason)
        let heard = t.rides.flatMap(\.live).filter { $0.trip != nil }.map(\.at.timeIntervalSince1970).max()
            .map { ($0 / Self.heardStepS).rounded(.down) * Self.heardStepS }
        self.init(
            id: Self.followed,
            rides: rides,
            before: t.steps.first?.kind == .walk ? max(0, first.dep - minute(t.start)) : 0,
            after: max(0, minute(t.end) - last.arr),
            destination: JourneyEnd.shown(t.destination),
            day: SwissTime.day(Date(timeIntervalSince1970: t.start)),
            asOf: heard
        )
    }
}

nonisolated extension JourneyTimeline {
    /// When its live times were heard last, to the second: of the rides still to come, or not heard of since they should be over, the one that was heard longest ago. nil: never yet.
    func heard(now: Double) -> Double? {
        // (of a ride that goes on as another trip only the one under way is asked for)
        let all = rides.compactMap { r in
            r.live.filter { $0.trip != nil && $0.at != .distantPast }.map(\.at.timeIntervalSince1970).max()
                .map { (there: r.to.live(arrival: true) ?? 0, at: $0) }
        }
        return all.filter { $0.there > min(now, $0.at) }.map(\.at).min() ?? all.map(\.at).max()
    }
}

nonisolated extension OutsideWay {
    /// nil for one that says no stop's name (an answer kept by an earlier version).
    init?(_ o: NowOption) {
        guard let line = o.line else {
            self.init(leave: o.leave, arrive: o.arrive, guess: o.guess, unchecked: o.unchecked)
            return
        }
        guard let stop = o.stop, let dep = o.dep else { return nil }
        self.init(
            leave: o.leave,
            arrive: o.arrive,
            ride: Ride(
                dep: dep,
                category: line.category,
                number: line.number,
                operator: line.operator,
                toward: line.to,
                stop: stop,
                late: o.late
            ),
            guess: o.guess,
            unchecked: o.unchecked
        )
    }
}
