import Foundation

/// The second notice of each ride: that they have to get off now, as the vehicle comes into their stop. The first one ("Next stop", `TripReminders.syncStops`) tells them to get ready.
/// By the true place of the vehicle where the phone has that, else by the time it is expected there: that one is booked ahead, and so it comes although the app sleeps or was ended.
nonisolated struct GetOffNow: Codable, Sendable, Equatable {
    struct Ride: Codable, Sendable, Equatable {
        /// When it is booked for; taken back; and when it came.
        var fire: Double, isOff = false, came: Double? = nil
        /// It came with the vehicle seen at the stop: that was it.
        var isRight: Bool? = nil
    }
    private(set) var rides: [String: Ride] = [:]

    static let prefix = "santiago.now."
    static func id(_ key: String) -> String {
        prefix + key
    }
    var ids: Set<String> { Set(rides.filter { !$0.value.isOff }.keys.map(Self.id)) }

    /// So long before the arrival (s): it is about to halt. One moved by less than this stays as it is booked, and one that was too early does not come again sooner than so.
    static let leadS = 8.0, moveS = 4.0, againS = 60.0
    /// So long after the arrival who has got off unheard is still told (s).
    static let lateS = 90.0

    /// What is known of a ride that they are to get off.
    struct Look: Sendable {
        var key: String, stop: String, line: String
        /// When the vehicle is expected at the stop.
        var arrives: Double
        /// It is wanted, and still ahead of them; they were on it, and have got off at its stop.
        var isAhead: Bool, wasOn: Bool
        /// By its place it is about to halt at their stop; by its place it is far from there still, or they are not in it yet.
        var isThere: Bool, isFar: Bool
    }

    /// Books, moves, and says it.
    mutating func sync(_ all: [Look], isAnew: Bool = false, now: Double) -> [NoticeOrder] {
        var out: [NoticeOrder] = []
        for l in all {
            let id = Self.id(l.key), had = rides[l.key]
            // (one booked has come by now, without a word to the app)
            if let had, had.came == nil, !had.isOff, had.fire <= now { rides[l.key]!.came = had.fire }
            let came = rides[l.key]?.came
            func say() {
                rides[l.key] = Ride(fire: now, came: now, isRight: l.isThere)
                out.append(.book(Self.notice(l, at: nil)))
            }
            guard l.isAhead else {
                guard let had = rides[l.key], !had.isOff, came == nil else { continue }
                // (they are off it before anybody has said so: rather late than never)
                if l.wasOn, now - l.arrives < Self.lateS { say(); continue }
                rides[l.key]!.isOff = true
                out.append(.cancel(id))
                continue
            }
            if l.isThere {
                if came == nil { say() } else { rides[l.key]!.isRight = true }
                continue
            }
            if let came {
                // (by the times alone, and the stop is far off still: it comes again)
                guard l.isFar, rides[l.key]!.isRight != true, now - came < 1800 else { continue }
            }
            let fire = max(l.arrives - Self.leadS, l.isFar ? now + 20 : now + 1, came.map { $0 + Self.againS } ?? 0)
            // (what should have come long ago and never did is of no use to somebody who starts to follow now)
            if had == nil, now - l.arrives > Self.lateS, !l.isFar { continue }
            // (the further ahead it is, the less a few seconds matter: they are put right on the way there)
            if let had, had.came == nil, !had.isOff, !isAnew,
               abs(had.fire - fire) < max(Self.moveS, (had.fire - now) / 20) { continue }
            rides[l.key] = Ride(fire: fire)
            out.append(.book(Self.notice(l, at: fire)))
        }
        let keys = Set(all.map(\.key))
        for (key, r) in rides where !keys.contains(key) {
            if !r.isOff, r.came == nil { out.append(.cancel(Self.id(key))) }
            rides[key] = nil
        }
        return out
    }
    /// One has come since then, now or a moment ago: where iOS shows none the app has to say so itself. (An app that was asleep for longer is too late.)
    func hasCome(since was: GetOffNow, now: Double) -> Bool {
        rides.contains { key, r in r.came.map { now - $0 < Self.moveS } == true && was.rides[key]?.came != r.came }
    }
    /// It has been said that they are to get off this ride now, and nothing has taken that back.
    func isSaid(_ key: String) -> Bool {
        rides[key].map { !$0.isOff && $0.came != nil } == true
    }
    mutating func stop() -> [NoticeOrder] {
        defer { rides = [:] }
        return ids.sorted().map { .cancel($0) }
    }

    private static func notice(_ l: Look, at: Double?) -> TripNotice {
        .init(
            id: id(l.key),
            kind: .stop,
            title: String(localized: "Get off now: \(l.stop)"),
            body: String(localized: "The \(l.line) is at your stop."),
            at: at
        )
    }
}

nonisolated extension TripFollower {
    /// The rides from the one they are on, as the notice at their stop needs them.
    /// - Parameter stands: which vehicle they are in, and the number of the stop at which it stands or has just stood, where that is known (`OwnTracker.stands`)
    func getOffs(wanted: Bool, stands: (id: String, seq: Int)? = nil, now: Double) -> [GetOffNow.Look] {
        let t = track, from = t.map { $0.off ? 0 : $0.i } ?? lastSeen?.i ?? 0
        return trip.steps.enumerated().compactMap { i, st in
            guard st.kind == .ride, let n = st.ride, let t1 = st.t1 else { return nil }
            let r = trip.rides[n], on = activeTrack(now: now).flatMap { $0.i == i ? $0 : nil }
            let isPast = t?.arrived == true || i < from
            let isAtStop = on.map { comesIn($0, now: now) || standsThere($0, now: now) } == true ||
                stands.map { s in s.seq == Int(r.to.seq) && !isPast && r.legs.last
                    .map { "\($0.tripID)|\($0.serviceDate)" == s.id } == true
                } == true
            return .init(
                key: TripReminders.stopKey(r),
                stop: r.to.stopName,
                line: LiveNews.name(r.line),
                arrives: max(t1, comesAt(i) ?? t1, on.flatMap { halts($0, now: now) } ?? t1),
                isAhead: wanted && !isPast && !hasLeftWithout(i) && trouble(ofRide: n) == nil,
                wasOn: wanted && isPast && riding.contains(n) && hasGotOffThere(i, now: now),
                isThere: isAtStop,
                isFar: !isAtStop && (on.map { isFar($0, now: now) } == true || isBehind(i, now: now))
            )
        }
    }
    /// They have got off at the stop of that ride, and not at one before it: the vehicle's own tracker says so, or where they are; without a fix, that it should be there by now.
    private func hasGotOffThere(_ i: Int, now: Double) -> Bool {
        if gotOff?.step == i { return true }
        guard fixAge(now: now) <= 30000, let taken, taken.accuracy <= T.poorAcc,
              let stop = trip.steps[i].arrAt?.coordinate
        else { return now >= (trip.steps[i].t1 ?? .infinity) - GetOffNow.leadS }
        return LiveGeo.distM(taken.coordinate, stop) < (ride(i).mode == .rail ? 300 : 150) + taken.accuracy
    }
    /// When it can halt at their stop, by a fix of this moment: one that waits at the lights before it is not there, whatever its times say. It goes on as fast as it does by its times between the last two stops, and has to get up to that first.
    private func halts(_ t: TrackState, now: Double) -> Double? {
        guard isMeasured(t, now: now) else { return nil }
        let left = max(0, layout.lens[t.i] - ridingPlace(t, now: now).kmIn) * 1000, v = max(0, taken?.speed ?? 0),
            usual = max(4, v, lastSpeed(t.i) ?? 0)
        return now + min(left / max(4, v), left / usual + pow(usual - v, 2) / (2 * 0.6 * usual))
    }
    /// How fast it goes from the stop before theirs to theirs, all in all (m/s).
    private func lastSpeed(_ i: Int) -> Double? {
        let r = ride(i), kms = layout.steps[i].stops, end = r.stops.count - 1
        guard kms.count == r.stops.count, let last = r.lastDepartureIndex, let arr = r.to.live(arrival: true),
              let dep = r.stops[last].live(arrival: false), arr > dep, kms[end] > kms[last] else { return nil }
        return min(60, (kms[end] - kms[last]) * 1000 / (arr - dep))
    }
    /// The vehicle's own tracker does not know: a train that stands within its own length of their stop from its time on, for some seconds, is there. (In its last coach they are far behind the stop's point.)
    private func standsThere(_ t: TrackState, now: Double) -> Bool {
        guard !isTracked, ride(t.i).mode == .rail, isMeasured(t, now: now), !isFar(t, now: now),
              let t1 = trip.steps[t.i].t1, now >= t1, let last = recent.last, last.time >= now * 1000 - 5000,
              (layout.lens[t.i] - ridingPlace(t, now: now).kmIn) * 1000 < 200 else { return false }
        // (good fixes in a row at the same place: one from the stop before, and nothing between, is no halt)
        var since = last
        for f in recent.reversed() {
            guard f.speed.map({ $0 < 0.5 }) == true, f.accuracy <= T.poorAcc, since.time - f.time <= 5000,
                  LiveGeo.distM(f.coordinate, last.coordinate) < 30 + f.accuracy else { break }
            since = f
        }
        return last.time - since.time >= 8000
    }
    /// By a fix of this moment the vehicle is about to halt at their stop: some ten seconds from there, braking as they do.
    private func comesIn(_ t: TrackState, now: Double) -> Bool {
        guard isMeasured(t, now: now), !isFar(t, now: now) else { return false }
        let left = (layout.lens[t.i] - ridingPlace(t, now: now).kmIn) * 1000
        return left < min(150, max(30, 6 * (taken?.speed ?? 0)))
    }
}
