import CoreLocation
import Foundation

// What the traveller has to do now and next (apps/web/src/app/live-line.ts `liveParts`): "Walk to Platform 7 · 120 m · S1 in 4 min",
// "Get off at Bern · Next stop", "Missed S1? It left at 12:04". The tracking screen, the Live Activity and the notifications
// all say this; no view decides what is said.

nonisolated struct Guidance: Sendable, Equatable {
    /// `trouble`: the journey no longer works as it is; `gps`: by the position; `estimated`: by the timetable.
    enum Kind: Sendable { case trouble, gps, estimated }
    enum Action: Sendable { case walk, wait, ride, alight, arrived, ended, offRoute, missed, cancelled, skipped, noTime
    }
    struct Move: Sendable, Hashable { var kind: QuayText.Kind; var from: String; var to: String }
    struct Change: Sendable, Equatable { var line: ShownLine; var place: String; var at: Double? }
    /// When the ride a trouble is about left, or was to leave.
    enum Departure: Sendable, Equatable { case left(Double), wasDue(Double), leaves(Double) }

    var kind: Kind
    var action: Action
    /// Where to: "Platform 7", "Bern".
    var place: String?
    /// How far it still is, m.
    var metres: Double?
    /// The other name of where it goes: the platform of a stop still far away.
    var second: String?
    var line: ShownLine?
    /// Where the line goes; `section`: only this part of the train goes there.
    var toward: String?
    var section = false
    /// When the ride leaves, and in words: "in 4 min", "leaving now".
    var leavesAt: Double?
    var leaves: String?
    var departure: Departure?
    var late = 0
    var moved: Move?
    /// "Head toward the front of the bus", "Continue straight".
    var cue: String?
    /// The first steps go clearly up or down (`WalkCues.hill`): that is what they look for then, where to comes after it.
    var hill: WalkCues.Hill?
    /// On board: the stops still to come, when it is there, the next of them, and the ride after a change.
    var stops: Int?
    var arrivesAt: Double?
    var nextStop: String?
    var change: Change?
    /// By the timetable, without a position.
    var timetable = false
    /// Whether to hurry; nil when there is time.
    var hurry: LiveText.RunOrWait?
    /// "Replan" is offered.
    var replan = false
    /// The stop to get off at is the next: said and felt once per ride (`key`).
    var alight = false
    /// They are to get off now, as the notice at their stop says (`TripReminders.isGetOff`).
    var isGetOff = false
    /// By position the stop to get off at is as near as `soonS`, whatever the planned times say (`TripFollower.isClose`).
    var isClose = false
    /// A position of this moment says how far it still is: then `isClose` alone counts. (A train that is late without anybody saying so is not there yet, whatever its times say.)
    var isMeasured = false
    /// The vehicle has still to leave the stop before theirs: whoever gets up now gets off there.
    var beforeLastDeparture = false
    /// By the last good fix it cannot be there before (`TripFollower.comesAt`): what counts in a tunnel for a train that is later than its times say.
    var comesAt: Double?
    /// What makes it the same thing to say, whatever its distance and times.
    var key: String
    /// The step it is about.
    var step: Int?

    static func alightKey(_ ride: Int) -> String {
        "alight|\(ride)"
    }
    init(kind: Kind, action: Action, key: String, step: Int? = nil) {
        (self.kind, self.action, self.key, self.step) = (
            kind,
            action,
            key,
            step
        )
    }

    // MARK: In words

    /// The first line: what to do, or what is wrong.
    var title: String {
        let place = place ?? "", line = line.map(LiveNews.name) ?? ""
        return switch action {
        case .walk: place
            .isEmpty ? String(localized: "Walk to your destination") : String(localized: "Walk to \(place)")
        case .wait: place
        case .ride, .alight: String(localized: "Get off at \(place)")
        case .arrived: String(localized: "You have arrived")
        case .ended: String(localized: "This journey has ended")
        case .offRoute: String(localized: "Off the route")
        case .missed: String(localized: "Missed \(line)?")
        case .cancelled: String(localized: "\(line) is cancelled")
        case .skipped: String(localized: "\(line) no longer stops at \(place)")
        case .noTime: String(localized: "Not enough time to change at \(place)")
        }
    }

    /// The first line on the sheet, where the way is seen beside it, and what then comes second.
    var headline: String { hill?.text ?? title }
    var onward: String? { hill == nil ? nil : place }

    /// Their stop is near enough to get up for: on a ride without a stop between, "Next stop" is true for the whole of it.
    func isSoonOff(now: Double) -> Bool {
        action == .alight && !beforeLastDeparture &&
            (isClose || (!isMeasured && arrivesAt.map { max(
                $0,
                comesAt ?? $0
            ) - now <= Self.soonS } ?? true))
    }
    /// Seconds before the arrival they are told: time to stand up and get to the door, and no stop too early. One moment for all: the buzz, the notification (`TripReminders`), and the
    /// Live Activity, which says "Next stop" from then on (`TripNow`). "Get off now" has its own, at the stop (`isGetOff`).
    static let soonS = 90.0

    var stopsText: String? {
        stops.flatMap { $0 == 1 ? String(localized: "Next stop") : $0 > 1 ? String(localized: "\($0) stops") : nil }
    }
    var towardText: String? {
        toward.map { section ? String(localized: "Board the section for \($0)") : String(localized: "to \($0)") }
    }
    var movedText: String? { moved.map { "\(Self.sign($0.kind, $0.from)) → \($0.to)" } }
    private var movedSpoken: String? {
        moved.map { String(localized: "\(Self.sign($0.kind, $0.to)), changed from \($0.from)") }
    }
    var departureText: String? {
        switch departure {
        case .left(let t): String(localized: "It left at \(Self.clock(t))")
        case .wasDue(let t): String(localized: "It was due at \(Self.clock(t))")
        case .leaves(let t): String(localized: "It leaves at \(Self.clock(t))")
        case nil: nil
        }
    }
    var changeText: String? {
        guard let c = change else { return nil }
        return c.at
            .map { String(localized: "Change to \(c.line.label) at \(c.place), \(Self.clock($0))") } ??
            String(localized: "Change to \(c.line.label) at \(c.place)")
    }

    /// Everything else, in order.
    var details: [String] {
        if kind == .trouble {
            return [
                metres.map { String(localized: "\(JourneyTimeline.distance($0)) away") },
                action == .noTime ? line?.label : nil,
                departureText
            ].compactMap { $0 }
        }
        return [
            metres.map(JourneyTimeline.distance),
            onward,
            second,
            line?.label,
            towardText,
            leaves,
            stopsText,
            arrivesAt.map(Self.clock),
            late >= 2 ? SwissTime.delay(late) : nil,
            movedText,
            timetable ? String(localized: "Timetable") : nil,
            cue,
            nextStop.map { String(localized: "Next stop \($0)") },
            changeText
        ].compactMap { $0 }
    }
    /// All of it, for VoiceOver.
    var spoken: String {
        let items = details.map { $0 == movedText ? movedSpoken ?? $0 : $0 }
        return SignedNumber.spoken(([headline] + items + [hurry?.text].compactMap { $0 }).joined(separator: " · "))
    }

    static func clock(_ t: Double) -> String {
        SwissTime.clock(t >= 0 ? UInt32(min(t, Double(UInt32.max))) : 0)
    }
    /// "Platform 7", "Bay B", "Pier 2".
    static func sign(_ kind: QuayText.Kind, _ label: String) -> String {
        switch kind {
        case .platform: String(localized: "Platform \(label)")
        case .pier: String(localized: "Pier \(label)")
        case .bay: String(localized: "Bay \(label)")
        }
    }
}

nonisolated extension TripFollower {
    /// The boarding points of a stop, for which end of the bus to leave by.
    typealias Edges = (_ stop: Kante_V1_StopCall) -> [PlatformEdge]

    /// A stop's name without the town where the ride stays in it: "Bern, Zytglogge" → "Zytglogge" (`rideStopLabel` of apps/web/src/geo.ts).
    static func stopLabel(_ name: String, from: String, to: String) -> String {
        guard let r = from.range(of: ", "), r.lowerBound > from.startIndex else { return name }
        let town = String(from[..<r.upperBound])
        return to.hasPrefix(town) && name.hasPrefix(town) ? String(name.dropFirst(town.count)) : name
    }

    static let hurryLeadS = 1200.0

    /// What to do now; nil where there is nothing to say.
    func guidance(now: Double, edges: Edges = { _ in [] }) -> Guidance? {
        // (who has arrived has, also where no fix comes any more)
        let t = hasPosition(now: now) || isOffUnseen || arrivedForGood ? track : nil
        if let trouble = trouble(t, now: now) { return trouble }
        if let t { return t.arrived ? arrived() : byPosition(t, now: now, edges: edges) }
        return byTimetable(now: now, edges: edges) ?? (now > trip.end + Self.endedS ? Guidance(
            kind: .estimated,
            action: .ended,
            key: "ended"
        ) : nil)
    }
    /// Over this long after its end (s).
    static let endedS = 120.0

    private func arrived() -> Guidance {
        Guidance(
            kind: .gps,
            action: .arrived,
            key: "arrived",
            step: trip.steps.count - 1
        )
    }

    // MARK: What is wrong

    private func trouble(_ t: TrackState?, now: Double) -> Guidance? {
        func off(_ action: Guidance.Action, _ key: String, step: Int? = nil, line: ShownLine? = nil) -> Guidance {
            var g = Guidance(kind: .trouble, action: action, key: key, step: step)
            (g.line, g.replan) = (line, true)
            return g
        }
        // (without a position what was known last still holds, and not the timetable: the notices go by the same)
        let isBlind = t == nil && now <= trip.end + Self.endedS
        if isBlind, leftEarly != nil { return off(.offRoute, "off") }
        if let t, t.off {
            var g = off(.offRoute, "off")
            // (off it early they may still be beside its line: how far that is says nothing)
            g.metres = leftEarly == nil ? t.d : nil
            return g
        }
        if let m = t?.missed ?? (isBlind ? keptMissed(now: now) : nil) {
            let n = trip.steps[m].ride!, r = trip.rides[n]
            var g = off(.missed, "missed|\(n)", step: m, line: r.line)
            let at = trip.steps[m].t0 ?? 0
            g.departure = isGone(n, now: now) ? .left(at) : .wasDue(at)
            return g
        }
        for (i, st) in trip.steps.enumerated() where st.kind == .ride && (t == nil || i >= t!.i) {
            let n = st.ride!, r = trip.rides[n]
            guard let what = trouble(ofRide: n),
                  now < st.t1 ?? 0 || (what == .to && t?.i == i) else { continue }
            var g = off(what == .cancelled ? .cancelled : .skipped, "\(what)|\(n)", step: i, line: r.line)
            if what != .cancelled { g.place = (what == .from ? r.from : r.to).stopName }
            return g
        }
        let walking = t
            .map {
                $0.arrived ? false : steps($0.i).kind != .ride && !steps($0.i).isFinal && steps($0.i).nextRide != nil
            } ??
            false
        // (standing at a via with its stay not over: the change after it is still to be made)
        let staying = walking && trip.via != nil && viaStayLeft(t!, now: now) > 0
        if let n = brokenChange(from: t.map { $0.i + (walking && !staying ? 1 : 0) } ?? 0, now: now) {
            let r = trip.rides[n], dep = r.from.live(arrival: false) ?? 0
            var g = off(.noTime, "time|\(n)", step: step(ofRide: n), line: r.line)
            g.place = r.from.stopName
            g.departure = dep > now ? .leaves(dep) : isGone(n, now: now) ? .left(dep) : .wasDue(dep)
            return g
        }
        return nil
    }
    private func steps(_ i: Int) -> JourneyStep {
        trip.steps[i]
    }

    private func viaStayLeft(_ t: TrackState, now: Double) -> Double {
        let g = surePlace(now: now)
        guard let ahead = trip.viaAhead(place: g.place, here: g.here, now: now), let a = trip.viaArrival(
            ahead.number,
            place: t.snap.place,
            now: now
        ), a.i <= t.i else { return 0 }
        return Double(ahead.stayS)
    }

    /// The first ride ahead that cannot be reached in time by the live times.
    private func brokenChange(from: Int, now: Double) -> Int? {
        for (i, st) in trip.steps.enumerated() where i >= from {
            if st.kind == .change {
                let a = trip.rides[st.from!], b = trip.rides[st.next!], stay = Double(trip.viaStay(at: i))
                guard let arr = a.to.live(arrival: true), let dep = b.from.live(arrival: false) else { continue }
                let there = stay > 0 ? trip.viaArrival(
                    trip.vias(at: st).last?.number,
                    place: track?.snap.place,
                    now: now
                ).flatMap { $0.i == i ? $0.t : nil } : nil
                if now < dep || now < arr || now < (there ?? arr) + stay, let s = trip.spare(
                    at: i,
                    place: track?.snap.place,
                    now: now
                ), s.level == .missed { return st.next }
            } else if st.kind == .walk, let s = trip.viaSpare(at: i, place: track?.snap.place, now: now),
                      s.level == .missed, let n = trip.viaOnward(i)
            {
                let there = st.via == .to ? trip.endAt(i, place: track?.snap.place, now: now) : i > 0 ? trip.endAt(
                    i - 1,
                    place: track?.snap.place,
                    now: now
                ) : nil
                if now < trip.rides[n].from.live(arrival: false) ?? 0 || now < (there ?? 0) + trip
                    .walkStay(st) { return n }
            }
        }
        return nil
    }

    // MARK: On the way

    private func leaves(_ n: Int, now: Double) -> String {
        let t = trip.rides[n].from.live(arrival: false) ?? now, m = Int(((t - now) / 60).rounded())
        if m < 0,
           !isGone(n, now: now) { return String(localized: "due \(Guidance.clock(t)) · no departure reported yet") }
        return m > 0 ? String(localized: "in \(m) min") : m == 0 ? String(localized: "leaving now") :
            String(localized: "left \(-m) min ago")
    }
    /// "Platform 7 A–D"; nil where only the stop is known.
    private func sign(_ n: Int) -> String? {
        let q = QuayInfo(trip.rides[n], arrival: false)
        return q.label.isEmpty ? nil : Guidance.sign(q.kind, q.sectors.isEmpty ? q.label : "\(q.label) \(q.sectors)")
    }
    private func boardingPlace(_ n: Int) -> String {
        sign(n) ?? trip.rides[n].from.stopName
    }

    /// Fills in the ride to board.
    private func board(_ g: inout Guidance, _ n: Int) {
        let r = trip.rides[n], split = TrainSplit(legs: r.legs), q = QuayInfo(r, arrival: false)
        (g.line, g.toward, g.section, g.leavesAt) = (
            r.line,
            split?.destination ?? r.headsign,
            split != nil,
            r.from.live(arrival: false)
        )
        g.late = r.from.lateMinutes(arrival: false)
        g.moved = q.planned.map { .init(kind: q.kind, from: $0, to: q.label) }
    }

    /// Waiting where the ride is boarded, or on the way there (`left` m).
    private func boarding(_ n: Int, step i: Int, left: Double?, waiting: Bool, now: Double) -> Guidance {
        let far = !waiting && left.map { $0 > 400 } ?? false, sign = sign(n),
            stop = trip.rides[n].from.stopName
        var g = Guidance(kind: .gps, action: waiting ? .wait : .walk, key: "\(waiting ? "wait" : "walk")|\(n)", step: i)
        g.place = far ? stop : sign ?? stop
        if !waiting { g.metres = left }
        if far { g.second = sign }
        board(&g, n)
        g.leaves = leaves(n, now: now)
        return g
    }

    /// On a walk they wait once they are where the ride is boarded; or near its end, unless the station has them somewhere else or there are still stairs.
    private func waits(_ t: TrackState, left: Double, now: Double) -> Bool {
        if isAtBoarding(t.i) { return true }
        // (who waits already is some steps further off before they are to walk again)
        let n = trip.steps[t.i].nextRide, place = n.flatMap { step(ofRide: $0) }.flatMap(boardingKey)
        let near = place != nil && place == waitsFor ? 50.0 : 30.0
        guard left < near, n == nil || boarding.other != n,
              !(isStationMatched(t.i, now: now) && stationMatch?.isElsewhere == true) else { return false }
        return trip.steps[t.i].changesLevel(from: t.kmIn - walkedKm(t.i)) != true
    }
    /// The ride they stand waiting for, by this place on their way.
    func ridesFrom(_ t: TrackState, now: Double) -> Int? {
        guard !t.off, !t.arrived, t.missed == nil else { return nil }
        let st = trip.steps[t.i]
        if st.kind == .ride { return waitsToBoard(t.i, kmIn: t.kmIn, now: now) ? st.ride : nil }
        guard !st.isFinal, let n = st.nextRide else { return nil }
        return waits(t, left: max(0, layout.lens[t.i] - t.kmIn) * 1000 + t.aside, now: now) ? n : nil
    }
    /// The first step whose boarding is still ahead of them.
    func firstUnboarded(now: Double) -> Int {
        guard let t = activeTrack(now: now), t.missed == nil else { return 0 }
        return t.i + (trip.steps[t.i].kind == .ride && !waitsToBoard(t.i, kmIn: t.kmIn, now: now) ? 1 : 0)
    }

    private func byPosition(_ t: TrackState, now: Double, edges: Edges) -> Guidance {
        let i = t.i, st = trip.steps[i], left = max(0, layout.lens[i] - t.kmIn) * 1000 + t.aside
        if st.kind == .ride {
            if waitsToBoard(i, kmIn: t.kmIn, now: now) { return boarding(
                st.ride!,
                step: i,
                left: nil,
                waiting: true,
                now: now
            ) }
            let km = ridingPlace(t, now: now).kmIn, r = trip.rides[st.ride!], kms = layout.steps[i].stops
            var g = onRide(
                i,
                ahead: r.stops.indices
                    .filter { kms.indices.contains($0) && kms[$0] > km + 0.03 && !r.stops[$0].skipped }
                    .map { r.stops[$0] },
                kind: .gps,
                now: now,
                edges: edges
            )
            // (a stop counts as reached 30 m before it: they are told once the vehicle has left it)
            if g.action == .alight {
                g.beforeLastDeparture = beforeLastDeparture(i, km: km, now: now)
                let close = isClose(i, km: km), isMeasured = isMeasured(t, now: now)
                // (by the clock alone it is where its times have it: not before the last good fix lets it be)
                (g.isClose, g.isMeasured) = (
                    close == true && (isMeasured || g.comesAt.map { $0 - now <= Guidance.soonS } != false),
                    close != nil && isMeasured
                )
            }
            return g
        }
        var cue: String?
        if !t.snap.guess, let way = st.parts, st.reroute == nil, st.lines.count == 1 {
            if t.kmIn < 0.012, i > 0, trip.steps[i - 1].kind == .ride, let t1 = trip.steps[i - 1].t1,
               abs(now - t1) < 45,
               let p = position, let end = trip.steps[i - 1].arrAt?.coordinate,
               LiveGeo.distM(p, end) < 15
            {
                cue = busEnd(i - 1, now: now, edges: edges)
                    .map {
                        $0 == .front ? String(localized: "Head toward the front of the bus") :
                            String(localized: "Head toward the back of the bus")
                    }
            } else if t.kmIn >= 0.012, t.kmIn <= 0.035, WalkCues.continuesStraight(
                way,
                metres: t.kmIn * 1000,
                fixes: recent,
                now: now * 1000
            ) { cue = String(localized: "Continue straight") }
        }
        // (inside a station: what they look for next is the stairs, the escalator or the lift, and where that goes)
        if let next = stationCue(t, now: now) { cue = next }
        // (below the street, and for a while nobody has seen how far along it they are: no metres are said then, and nobody is hurried)
        let isMatched = isStationMatched(i, now: now), isGuess = isBelow(t) && !isMatched
        // (nor are there metres by a fix that is rough or old)
        let metres = isGuess || !isMatched && !tellsMetres(now: now) ? nil : left
        guard !st.isFinal, let n = st.nextRide else {
            var g = Guidance(kind: .gps, action: .walk, key: "walk|end|\(i)", step: i)
            (g.place, g.metres, g.cue) = (st.toName, metres, cue)
            return g
        }
        let waiting = waits(t, left: left, now: now)
        var g = boarding(n, step: i, left: left, waiting: waiting, now: now)
        if !waiting {
            (g.cue, g.metres) = (cue, metres)
            if isGuess { return g }
            let stay = trip.via == nil ? 0 : viaStayLeft(t, now: now),
                s = (trip.rides[n].from.live(arrival: false) ?? now) - now - stay
            // (without a fix since they got off they are thought to be walking)
            let gone = isOffUnseen ? gotOff.map { max(0, now - $0.off.t) } ?? 0 : 0
            if s > -30, s <= Self.hurryLeadS {
                g.hurry = LiveText.runOrWait(leftS: s, walkS: max(0, walkS(i, left: left) - gone))
            }
            // (nor is who stands on the platform by all that a good fix says)
            if g.hurry?.level == .ok || boarding.fits == n { g.hurry = nil }
        }
        return g
    }

    /// The last fix is as good and as new as metres have to be that somebody goes by.
    private func tellsMetres(now: Double) -> Bool {
        (taken?.accuracy ?? .infinity) <= T.metresAcc && fixAge(now: now) <= T.metresMs
    }

    /// The next change of floor on a station's way, in the way's own words. The changes are gone through in their order: one lift may follow another at the same place.
    private func stationCue(_ t: TrackState, now: Double) -> String? {
        let st = trip.steps[t.i]
        guard st.isStations, st.lines.count == 1, let way = st.parts else { return nil }
        let line = way.coordinates, cum = LiveGeo.cumKm(line), km = t.kmIn - walkedKm(t.i),
            level = isStationMatched(t.i, now: now) ? stationMatch?.level : nil
        func index(_ p: CLLocationCoordinate2D?, from: Int) -> Int? {
            guard let p, from < line.count else { return nil }
            return line.indices[from...]
                .first { line[$0].latitude == p.latitude && line[$0].longitude == p.longitude }
        }
        var next: String?, cursor = 0
        for d in way.directions where d.connector != nil {
            guard let from = d.from, let to = d.to, from != to, let a = index(d.coordinates.first, from: cursor)
            else { continue }
            let b = min(line.count - 1, a + d.coordinates.count - 1)
            cursor = b
            // (a lift has no length: they are out of it a few steps on, or where the station has them on its other floor)
            let isBehind = cum[b] - cum[a] < 0.003 ? km > cum[b] + 0.003 || km > cum[a] - 0.003 && level == to
                : km > cum[b] - 0.002
            // (a part of the way that leads over the street has the engine's words, which are English)
            if isBehind { next = nil } else if next == nil { next = WalkWords.local(d.text) }
        }
        return next
    }

    /// Seconds for the metres of walk `i` that are left. (Through a station the stairs, escalators and lifts have their time.)
    private func walkS(_ i: Int, left: Double) -> Double {
        let st = trip.steps[i], m = layout.lens[i] * 1000
        if let r = st.reroute { return left * r.sPerM }
        return st.isStations && m > 1 ? left * st.footS / m : left / (options.walkKmh / 3.6)
    }

    /// The walk whose first steps they take, if it may be said that it goes uphill (`walkingGrade` of apps/web/src/app/tracking.ts). - Parameter g: what is said now: no other hint is
    func hillWalk(_ g: Guidance?, now: Double) -> (step: Int, way: WalkParts)? {
        guard let g, g.kind == .gps, g.action == .walk, g.cue == nil, g.place?.isEmpty == false,
              let t = activeTrack(now: now), !t.snap.guess else { return nil }
        let st = trip.steps[t.i]
        guard st.isFoot, st.reroute == nil, st.lines.count == 1, let way = st.parts, WalkCues.mayTellHill(
            way,
            at: recent.last,
            now: now * 1000,
            metres: t.kmIn * 1000
        ) else { return nil }
        return (t.i, way)
    }

    /// Somebody has just measured where they are, and well enough: not a guess, not by the clock in a tunnel.
    func isMeasured(_ t: TrackState,
                    now: Double) -> Bool
    {
        fixAge(now: now) <= T.rideStaleMs && (taken?.accuracy ?? .infinity) <= T.poorAcc && !t
            .snap.guess
    }

    /// By position their stop is not to be said yet: the vehicle has still to leave the one before it, or is measured to be further away than `soonS`.
    func isFar(_ t: TrackState, now: Double) -> Bool {
        let km = ridingPlace(t, now: now).kmIn
        return beforeLastDeparture(t.i, km: km, now: now) || (isMeasured(t, now: now) && isClose(t.i, km: km) == false)
    }

    /// A fix of this moment has it near.
    func isNear(_ t: TrackState, now: Double) -> Bool {
        let km = ridingPlace(t, now: now).kmIn
        return isMeasured(t, now: now) && isClose(t.i, km: km) == true && !beforeLastDeparture(t.i, km: km, now: now)
    }

    /// The vehicle of step `i` has still to leave the stop before theirs. (Where that is the one they got on at, it is on its way by now.) Who sits at the front of a long
    /// train is far past the stop's point while it stands: it has left once they are further than that, or are seen to have set off. Without a fix the clock says it.
    private func beforeLastDeparture(_ i: Int, km: Double, now: Double) -> Bool {
        let r = trip.rides[trip.steps[i].ride!], kms = layout.steps[i].stops, end = r.stops.count - 1
        guard let last = r.lastDepartureIndex, last > 0, kms.count == r.stops.count else { return false }
        // (stops close to each other: half way it has left in any case, or nothing would be said before theirs)
        let past = km - kms[last], stands = min(Self.standsPast(r.mode), (kms[end] - kms[last]) / 2)
        if past <= 0.015 { return true }
        if past > stands { return false }
        return fixAge(now: now) <= T.rideStaleMs ? !hasSetOff(i, from: kms[last]) : r.stops[last].live(arrival: false)
            .map { now < $0 } == true
    }
    /// How far past the point of a stop somebody on a vehicle that stands there can be, with what GPS is off between houses (km).
    private static func standsPast(_ m: Kante_V1_Mode) -> Double {
        switch m {
        case .rail: 0.2
        case .metro, .rack: 0.1
        default: 0.04
        }
    }
    /// They stood at the stop `from` km along step `i`, and have been on the move since: two fixes in a row say so, and the way made. (Rolling in is not setting off.)
    private func hasSetOff(_ i: Int, from: Double) -> Bool {
        let line = layout.steps[i].line, last = recent.suffix(2)
        guard last.count == 2, last.allSatisfy({ ($0.speed ?? 0) >= Self.setsOff }),
              let now = last.last.flatMap({ line.project($0.coordinate) })?.km,
              let stood = recent.last(where: { ($0.speed ?? .infinity) < 1 && $0.accuracy <= T.poorAcc })
                  .flatMap({ line.project($0.coordinate) })?.km else { return false }
        return stood > from - 0.05 && now - stood > 0.02
    }
    /// As fast as nobody walks through a carriage (m/s).
    private static let setsOff = 3.0

    /// The stop to get off at is as near as `soonS` by position: on a vehicle before the planned one, or ahead of its times, it comes sooner than they
    /// say. By the share of the way from the stop before that is left, of the time it takes (`isClose` in apps/web/src/app/live-line.ts). nil: its times do not say how long that is.
    private func isClose(_ i: Int, km: Double) -> Bool? {
        let r = trip.rides[trip.steps[i].ride!], kms = layout.steps[i].stops, end = r.stops.count - 1
        guard kms.count == r.stops.count, let last = r.lastDepartureIndex,
              let arr = r.to.live(arrival: true), let dep = r.stops[last].live(arrival: false) else { return nil }
        guard arr > dep, kms[end] > kms[last] else { return nil }
        return max(0, kms[end] - km) / (kms[end] - kms[last]) * (arr - dep) <= Guidance.soonS
    }

    /// When the vehicle of step `i` is at their stop at the earliest, by where a good fix has had it last: the way that was left takes the time it is planned to, less a tenth,
    /// for what a late one makes up. nil: no fix on that ride, or its times do not say.
    func comesAt(_ i: Int) -> Double? {
        guard let seen = lastSeen, seen.i == i, let n = trip.steps[i].ride else { return nil }
        let r = trip.rides[n], kms = layout.steps[i].stops, end = r.stops.count - 1
        guard end > 0, kms.count == r.stops.count,
              let next = kms.indices.dropFirst().first(where: { kms[$0] > seen.km }) else { return nil }
        guard let there = r.to.live(arrival: true), let arr = r.stops[next].live(arrival: true),
              let dep = r.stops[next - 1].live(arrival: false), arr >= dep, there >= arr,
              kms[next] > kms[next - 1] else { return nil }
        let share = min(1, (kms[next] - seen.km) / (kms[next] - kms[next - 1]))
        return seen.at + 0.9 * (share * (arr - dep) + there - arr)
    }

    /// `ahead`: the stops still to come, without those left out.
    private func onRide(_ i: Int, ahead: [Kante_V1_StopCall], kind: Guidance.Kind, now: Double,
                        edges: Edges) -> Guidance
    {
        let st = trip.steps[i], r = trip.rides[st.ride!], n = ahead.count, end = n <= 1, from = r.from.stopName,
            dest = r.to.stopName
        var g = Guidance(
            kind: kind,
            action: end ? .alight : .ride,
            key: end ? Guidance.alightKey(st.ride!) : "ride|\(st.ride!)",
            step: i
        )
        (g.place, g.line) = (Self.stopLabel(dest, from: from, to: dest), r.line)
        (g.stops, g.arrivesAt, g.late, g.timetable, g.alight) = (
            n,
            r.to.live(arrival: true),
            r.to.lateMinutes(arrival: true),
            kind == .estimated,
            end
        )
        g.comesAt = comesAt(i)
        if n > 1 { g.nextStop = Self.stopLabel(ahead[0].stopName, from: from, to: dest) }
        if end {
            g.cue = busEnd(i, now: now, edges: edges).map {
                $0 == .front ? String(localized: "When you get off, head toward the front of the bus") :
                    String(localized: "When you get off, head toward the back of the bus")
            }
            if trip.steps.indices.contains(i + 1), trip.steps[i + 1].kind == .change,
               let m = trip.steps[i + 1].nextRide
            {
                g.change = .init(
                    line: trip.rides[m].line,
                    place: boardingPlace(m),
                    at: trip.rides[m].from.live(arrival: false)
                )
            }
        }
        return g
    }

    /// Which end of the bus of step `i` the walk after it goes on from.
    private func busEnd(_ i: Int, now: Double, edges: Edges) -> WalkCues.BusEnd? {
        let r = trip.rides[trip.steps[i].ride!], leg = r.legs[r.legs.count - 1]
        guard trip.steps.indices.contains(i + 1), trip.steps[i + 1].isFoot, trip.steps[i + 1].reroute == nil,
              trip.steps[i + 1].lines.count == 1, let way = trip.steps[i + 1].parts,
              let live = r.live[r.legs.count - 1].fresh(now: Date(timeIntervalSince1970: now)),
              live.tripID == leg.tripID, live.serviceDate == leg.serviceDate else { return nil }
        return WalkCues.busExit(live, arrival: r.to, edges: edges(r.to), walk: way)
    }

    // MARK: Without a position

    private func byTimetable(now: Double, edges: Edges) -> Guidance? {
        if let i = trip.steps
            .firstIndex(where: { $0.kind == .ride && $0.t0.map { now >= $0 } == true && now <= $0.t1 ?? 0 })
        {
            let r = trip.rides[trip.steps[i].ride!]
            var g = onRide(
                i,
                ahead: r.stops.dropFirst()
                    .filter { !$0.skipped && ($0.live(arrival: true) ?? $0.live(arrival: false) ?? 0) > now },
                kind: .estimated,
                now: now,
                edges: edges
            )
            g.beforeLastDeparture = g.action == .alight && r.lastDepartureIndex
                .flatMap { r.stops[$0].live(arrival: false) }.map { now < $0 } == true
            return g
        }
        let next = trip.steps.firstIndex { $0.kind == .ride && ($0.t0 ?? 0) > now }
        let walk = trip.steps.firstIndex { $0.isFoot && ($0.t0 ?? .infinity) <= now && now < $0.t1 ?? 0 }
        if let walk, trip.steps[walk].via == .to || next == nil {
            var g = Guidance(kind: .estimated, action: .walk, key: "walk|end|\(walk)", step: walk)
            (g.place, g.timetable) = (trip.steps[walk].via == .to ? trip.steps[walk].toName : trip.destination, true)
            return g
        }
        guard let next else { return nil }
        let n = trip.steps[next].ride!
        var g = Guidance(
            kind: .estimated,
            action: walk == nil ? .wait : .walk,
            key: "\(walk == nil ? "wait" : "walk")|\(n)",
            step: walk ?? next
        )
        (g.place, g.second) = (trip.rides[n].from.stopName, sign(n))
        board(&g, n)
        (g.leaves, g.timetable) = (g.leavesAt.map(Guidance.clock), true)
        return g
    }
}

nonisolated extension JourneyRide {
    /// The last stop it leaves before theirs.
    var lastDepartureIndex: Int? { stops.indices.dropLast().last { !stops[$0].skipped } }
}
