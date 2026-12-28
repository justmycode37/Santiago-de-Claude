import Foundation

// What the widgets are told of the app's journeys and of the Now page's answers.

nonisolated extension OutsideJourney {
    /// As it was saved: its live times the widget asks for itself. nil: it has no ride.
    init?(_ s: SavedJourney) {
        let written = SavedWritten(s), asks = s.j.rideKeys, isWhole = asks.count == written.rides.count
        let rides = written.rides.enumerated().map { i, r in
            Ride(
                label: r.label,
                from: r.from,
                to: r.to,
                dep: r.dep,
                arr: r.arr,
                ask: isWhole ? asks[i] : nil
            )
        }
        if rides.isEmpty { return nil }
        self.init(
            id: s.id,
            rides: rides,
            before: written.before,
            after: written.after,
            destination: JourneyEnd.shown(s.j.to.title),
            day: SwissTime.day(Date(timeIntervalSince1970: Double(s.dep)))
        )
    }

    /// The one that is followed, to the minute, so that it is not news with every second. nil: on foot all the way.
    init?(followed t: JourneyTimeline) {
        func minute(_ s: Double) -> Double {
            (s / 60).rounded(.down) * 60
        }
        let rides = t.rides.map { r in
            let q = QuayInfo(r, arrival: false), leg = r.legs.count == 1 ? r.legs[0] : nil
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
                trouble: r.trouble().flatMap { Ride.Trouble(rawValue: $0.rawValue) },
                ask: leg?.key
            )
        }
        guard let first = rides.first, let last = rides.last else { return nil }
        // (when it was heard last: in steps, for the same reason)
        let heard = t.rides.flatMap(\.live).filter { $0.trip != nil }.map(\.at.timeIntervalSince1970).max()
            .map { ($0 / 600).rounded(.down) * 600 }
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

nonisolated extension OutsideWay {
    /// nil for one that says no stop's name (an answer kept by an earlier version).
    init?(_ o: NowOption) {
        guard let line = o.line else { self.init(leave: o.leave, arrive: o.arrive); return }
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
            )
        )
    }
}
