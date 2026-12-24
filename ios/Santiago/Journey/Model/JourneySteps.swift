import CoreLocation
import Foundation

// The journey as steps (src/app/journey-steps.ts): walks, changes, rides and the arrival, each with its times as the
// live data has them. Times are Unix seconds. Steps name a ride by its number among the journey's rides.

/// Where the traveller is on the trip: the step, and how many km into its line.
nonisolated struct StepPlace: Sendable, Equatable { var i: Int; var kmIn: Double }

nonisolated struct JourneyStep: Sendable {
    enum Kind: Sendable { case walk, change, ride, arrive }
    enum ViaWalk: Sendable { case to, from }
    /// A via it is at, by its number among the trip's: a walk to or from it, a stop of the ride, or the change there.
    struct AtVia: Sendable { var n: Int; var stop: Int?; var walk: ViaWalk? }
    struct Got: Sendable { var at: Double; var coordinate: CLLocationCoordinate2D }
    struct Reroute: Sendable { var eta: Double; var sPerM: Double }

    var kind: Kind
    var t0: Double?
    var t1: Double?
    /// The ride it is, or (a change, a walk) the one before it and the one it leads to.
    var ride: Int?
    var from: Int?
    var next: Int?
    /// The rides before and after it on the trip, none across a via's stay.
    var prevRide: Int?
    var nextRide: Int?
    fileprivate(set) var vias: [AtVia] = []

    // A walk or a change:
    var via: ViaWalk?
    /// Whole minutes as planned.
    var minutes = 0
    /// The walk's own time in seconds, and whether it is only estimated (a straight line).
    var walkS: Double?
    var estimated = false
    var toName = ""
    var isFinal = false
    var lines: [[CLLocationCoordinate2D]] = []
    /// The routed way, where there is one; `routed`: it is the engine's, not a line drawn for want of one.
    var parts: WalkParts?
    var routed = false
    /// Its way is the 3D station's own (StationWay.swift), and what is to be said about that: closed stairs, none without steps.
    var isStations = false
    var notice: String?
    /// The engine's walks it is made of, and the wait before the first.
    var walks: [Kante_V1_Walk] = []
    var waitS = 0.0
    /// Where a change gets off and on; where a walk's ride is boarded or left; where a walk ends.
    var off: CLLocationCoordinate2D?
    var on: CLLocationCoordinate2D?
    var end: CLLocationCoordinate2D?
    /// Walked from where the traveller is now (off the planned way).
    var reroute: Reroute?
    /// When and where the traveller was seen at its end; the last time seen on the way.
    var got: Got?
    var seen: Double?
    fileprivate var liveShift = 0.0

    // A ride:
    var path: [CLLocationCoordinate2D] = []
    /// The place of each stop in `path`.
    var stopAt: [Int] = []
    /// The path is the vehicle's way, not straight from stop to stop.
    var hasWay = false
    var depAt: PlatformPoint?
    var arrAt: PlatformPoint?

    // The arrival:
    var time: Double?

    var isFoot: Bool { kind == .walk || kind == .change }
    var footS: Double { walkS ?? Double(minutes * 60) }
    var footEnd: CLLocationCoordinate2D? { lines.last?.last }

    init(kind: Kind) { self.kind = kind }
}

/// The time to spare before a departure, and how it is said.
nonisolated struct Spare: Sendable, Equatable {
    var seconds: Double
    var level: ChangeSpare.Level
    /// Less than the extra change time of Settings (minutes).
    var short: Bool
    var extraMin: Int
    var estimated: Bool
    var text: String
    var easy: Bool { level == .ok && !short && !estimated }

    /// - Parameter isPlanned: nothing is heard of the trains of the change (`JourneyRide.isPlannedChange`)
    init(_ s: Double, estimated: Bool, extraMin: Int, isPlanned: Bool = false) {
        seconds = s
        level = .init(s, isPlanned: isPlanned)
        self.extraMin = extraMin
        short = extraMin > 0 && s < Double(extraMin * 60)
        self.estimated = estimated
        text = s < 0 && isPlanned ? String(localized: "Tight connection")
            : !estimated ? String(localized: "\(SwissTime.exactDuration(Int(s.rounded()))) to spare")
            : s < 60 ? String(localized: "Less than a minute to spare") : String(localized: "About \(SwissTime.shortDuration(Int(s / 60) * 60)) to spare")
    }
}

/// A journey laid out as steps, kept up to date with the live times.
nonisolated struct JourneyTimeline: Sendable {
    private(set) var journey: Journey
    private(set) var rides: [JourneyRide]
    var steps: [JourneyStep] = []
    /// What it goes through, in order.
    let vias: [JourneyVia]
    /// The extra change time of Settings, minutes.
    var extraMin: Int
    var destination: String
    /// The rides seen rolling with the traveller on board, though still beside the platform (set while a trip is followed).
    var rolling: Set<Int> = []

    init(_ journey: Journey, destination: String, vias: [JourneyVia] = [], extraMin: Int = 0) {
        self.journey = journey
        self.rides = journey.rides
        self.destination = destination
        // (left out this time: the trip does not go through it)
        self.vias = journey.viaLeftOut ? [] : vias
        self.extraMin = extraMin
        build()
        applyLiveTimes()
    }

    /// When to set out, or without a walk when the first ride leaves, as things are now.
    var start: Double { (steps.first?.kind == .walk ? steps[0].t0 : rides.first?.from.live(arrival: false)) ?? Double(journey.dep) }
    var end: Double { steps.last?.time ?? Double(journey.timetabledArrival) }

    // MARK: Building

    private struct Pending {
        var minutes = 0, start: Double?, walks: [Kante_V1_Walk] = [], lines: [[CLLocationCoordinate2D]] = [], from = false, waitS = 0.0
    }

    private func rideStep(_ n: Int) -> JourneyStep {
        var st = JourneyStep(kind: .ride)
        st.ride = n
        place(&st, rides[n])
        return st
    }

    private func place(_ st: inout JourneyStep, _ r: JourneyRide) {
        let stops = r.stops.map(\.quay.pos.coordinate)
        st.depAt = r.platform(at: 0)
        st.arrAt = r.platform(at: r.stops.count - 1)
        if let way = r.way() {
            st.path = [stops[0]] + way.path + [stops[stops.count - 1]]
            st.stopAt = way.stopAt.map { $0 + 1 }
            st.hasWay = true
        } else { (st.path, st.stopAt, st.hasWay) = (stops, Array(stops.indices), false) }
    }

    private static func sameStation(_ p: Kante_V1_WalkPoint, _ c: Kante_V1_StopCall) -> Bool { p.hasQuay && p.quay.stationID == c.quay.stationID }

    private mutating func build() {
        let rideSteps = rides.indices.map(rideStep), t0 = Double(journey.dep)
        var pending = Pending(), last: Int?, atVia = false, n = -1
        steps = []

        func walkStep(_ w: Pending, t0: Double) -> JourneyStep {
            var st = JourneyStep(kind: .walk)
            (st.minutes, st.lines, st.walks, st.waitS, st.t0, st.t1) = (w.minutes, w.lines, w.walks, w.waitS, t0, t0 + Double(w.minutes * 60))
            st.via = w.from ? .from : nil
            st.end = w.lines.last?.last
            Self.setWalk(&st)
            if let leg = w.walks.last { st.t1 = t0 + Double(leg.durationS) }
            return st
        }
        func toVia() {
            var st = walkStep(pending, t0: pending.start ?? last.map { rides[$0].to.planned(arrival: true) ?? t0 } ?? t0)
            st.via = .to
            st.toName = pending.walks.last?.to.name ?? String(localized: "Via")
            st.from = last
            st.off = last.map { rideSteps[$0].arrAt!.coordinate }
            steps.append(st)
            pending = Pending()
            atVia = true
        }

        for (i, part) in journey.parts.enumerated() {
            if case .walk(let w) = part {
                if w.kind == .fromVia {
                    if !pending.walks.isEmpty { toVia() }
                    pending.from = true
                }
                if pending.walks.isEmpty { pending.waitS = Double(journey.waits[i] ?? 0) }
                pending.minutes += Int((Double(Journey.shownSeconds(w)) / 60).rounded())
                pending.start = pending.start ?? Double(w.dep)
                pending.walks.append(w)
                let a = last.flatMap { Self.sameStation(w.from, rides[$0].to) ? rideSteps[$0].arrAt!.coordinate : nil }
                let b = rides.indices.contains(n + 1) && Self.sameStation(w.to, rides[n + 1].from) ? rideSteps[n + 1].depAt!.coordinate : nil
                pending.lines.append([a ?? w.from.pos.coordinate, b ?? w.to.pos.coordinate])
                if w.kind == .toVia { toVia() }
                continue
            }
            n += 1
            let w = pending, here = rideSteps[n], ride = rides[n]
            pending = Pending()
            if last == nil || atVia || w.from {
                if w.minutes > 0 || w.from {
                    var st = walkStep(w, t0: w.start ?? t0)
                    (st.toName, st.next, st.on) = (ride.from.stopName, n, here.depAt!.coordinate)
                    steps.append(st)
                }
            } else if let p = last {
                let prev = rideSteps[p], off = prev.arrAt!, on = here.depAt!, there = rides[p].to.planned(arrival: true)
                var st = JourneyStep(kind: .change)
                (st.from, st.next, st.off, st.on, st.minutes, st.walks) = (p, n, off.coordinate, on.coordinate, w.minutes, w.walks)
                st.t0 = there
                st.t1 = w.minutes > 0 ? there.map { $0 + Double(w.minutes * 60) } : ride.from.planned(arrival: false)
                let differs = OutsideModel.distanceM(off.coordinate, on.coordinate) > 15 || off.level != on.level
                st.lines = !w.lines.isEmpty ? w.lines : differs ? [[off.coordinate, on.coordinate]] : []
                Self.setWalk(&st)
                steps.append(st)
            }
            steps.append(here)
            (last, atVia) = (n, false)
        }
        let w = pending
        if w.minutes > 0 || last == nil || w.walks.last?.hasDoor == true || w.from || w.waitS > 0 {
            var st = walkStep(w, t0: w.start ?? last.flatMap { rides[$0].to.planned(arrival: true) } ?? t0)
            (st.toName, st.isFinal) = (destination, true)
            if !w.from { (st.from, st.off) = (last, last.map { rideSteps[$0].arrAt!.coordinate }) }
            steps.append(st)
        }
        var arrive = JourneyStep(kind: .arrive)
        (arrive.toName, arrive.time, arrive.from, arrive.end) = (destination, Double(journey.timetabledArrival), last, last.map { rideSteps[$0].arrAt!.coordinate })
        steps.append(arrive)
        for i in steps.indices {
            steps[i].prevRide = steps[i].via == .from ? nil : steps[..<i].last { $0.kind == .ride }?.ride
            steps[i].nextRide = steps[i].via == .to ? nil : steps[(i + 1)...].first { $0.kind == .ride }?.ride
        }
        placeVias()
    }

    /// Finds the vias, one after the other: a place by the walks to and from it, a station by them or where the journey stops there.
    private mutating func placeVias() {
        var from = 0, past = -1
        func isWalk(_ i: Int, _ n: Int) -> Bool {
            guard steps.indices.contains(i), let walk = steps[i].via else { return false }
            guard vias.count > 1 else { return true }
            guard let p = walk == .to ? steps[i].walks.last?.to : steps[i].walks.first?.from, p.hasPos else { return false }
            let away = vias.map { OutsideModel.distanceM(p.pos.coordinate, $0.place.coordinate) }
            return away[n] <= away.min()!
        }
        func stopOf(_ n: Int) -> (i: Int, k: Int?)? {
            guard let station = vias[n].place.station else { return nil }
            var ridden: (i: Int, k: Int?)?
            for i in from..<steps.count {
                if isChange(steps[i], at: station, evenSkipped: true) { return (i, nil) }
                guard let ride = steps[i].ride, case let stops = rides[ride].stops,
                      let k = stops.indices.first(where: { (i > from || $0 > past) && Self.isAt(stops[$0], station, evenSkipped: true) }) else { continue }
                let isLast = k == stops.count - 1
                if vias[n].stayS > 0, k > 0, !isLast { ridden = ridden ?? (i, k) } // (with a stay to come)
                else if !isLast || steps[i + 1].kind != .change { return (i, k) } // (else the change after it has it)
            }
            return vias.count == 1 ? ridden : nil
        }
        for n in vias.indices {
            let walk = steps.indices.first { $0 >= from && isWalk($0, n) }, stop = stopOf(n)
            // (a stop before the walks: they are those of a later visit)
            if let w = walk, vias.count == 1 || !(stop.map { $0.i < w - 1 } ?? false) {
                let isTo = steps[w].via == .to, goesOn = isTo && steps.indices.contains(w + 1) && steps[w + 1].via == .from && isWalk(w + 1, n)
                steps[w].vias.append(.init(n: n, walk: steps[w].via))
                if isTo { steps[w].toName = vias[n].place.title }
                if goesOn { steps[w + 1].vias.append(.init(n: n, walk: .from)) }
                (from, past) = (w + (goesOn ? 2 : 1), -1)
            } else if let stop {
                steps[stop.i].vias.append(.init(n: n, stop: stop.k))
                (from, past) = (stop.i, stop.k ?? -1)
            }
        }
    }

    /// The walk's time and way, as the engine has them for its last leg.
    private static func setWalk(_ st: inout JourneyStep) {
        guard let leg = st.walks.last else { return }
        st.walkS = Double(leg.durationS)
        let parts = WalkParts(leg)
        st.routed = !leg.approximate && parts != nil
        if st.routed, let parts { (st.lines, st.parts) = ([parts.coordinates], parts) }
        else if leg.approximate, st.lines.count == 1, var parts { parts.coordinates = st.lines[0]; st.parts = parts }
    }

    // MARK: Live times

    /// Writes a ride's trip into it (leg `n` of ride `ride`), asked for at `at`; `requay` and `applyLiveTimes` follow.
    mutating func apply(_ trip: Kante_V1_Trip, ride: Int, leg n: Int, at: Date) {
        guard rides.indices.contains(ride), rides[ride].live.indices.contains(n) else { return }
        rides[ride].live[n] = RideLive(trip: trip, at: at)
        rides[ride].apply(trip, leg: n)
        sync(ride)
    }
    mutating func noteFailure(ride: Int, leg n: Int) {
        guard rides.indices.contains(ride), rides[ride].live.indices.contains(n) else { return }
        rides[ride].live[n].fails += 1
        sync(ride)
    }
    /// A walk of the plan is another one (a station's own way, `takeStationWay`).
    mutating func setWalk(_ w: Kante_V1_Walk, part p: Int) { journey.setWalk(w, part: p) }
    private mutating func sync(_ n: Int) { let r = rides[n]; journey.updateRide(n) { $0 = r } }

    /// The steps' times by the rides' live ones.
    mutating func applyLiveTimes(at place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) {
        var end: Double?, there: Double?
        func minute(_ t: Double) -> Double { (t / 60).rounded() * 60 }
        for i in steps.indices {
            var st = steps[i]
            // when a walk that starts at a ride's end can start (after the stay there, where that is a via too)
            func off(_ n: Int) -> Double? {
                let isAfter = i > 0 && steps[i - 1].kind == .ride && steps[i - 1].ride == n
                let t = (isAfter ? there : nil) ?? rides[n].to.live(arrival: true)
                let wait = st.waitS == 0 && isAfter && st.via == .to ? Double(viaStay(at: i - 1, stop: rides[n].stops.count - 1)) : st.waitS
                return t.map { $0 + wait }
            }
            switch st.kind {
            case .ride:
                st.t0 = rides[st.ride!].from.live(arrival: false)
                st.t1 = rides[st.ride!].to.live(arrival: true)
                end = st.t1
            case .change:
                st.t0 = rides[st.from!].to.live(arrival: true)
                st.t1 = st.reroute?.eta ?? (st.minutes > 0 ? st.t0.map { $0 + Double(st.minutes * 60) } : rides[st.next!].from.live(arrival: false))
            case .walk:
                if let r = st.reroute {
                    if st.isFinal || st.via == .to, let n = st.from { st.t0 = off(n) }
                    st.t1 = r.eta
                } else if st.via == .from, let there {
                    let free = there + walkStay(st)
                    if st.isFinal { (st.t0, st.t1) = (free, minute(free + st.footS)) } else {
                        let t1 = max(st.walks.last.map { Double($0.arr) } ?? st.t1 ?? 0, free + st.footS)
                        (st.t0, st.t1) = (t1 - st.footS, t1)
                    }
                } else if st.isFinal || st.via == .to, let n = st.from {
                    st.t0 = off(n)
                    st.t1 = st.t0.map { st.isFinal ? minute($0 + st.footS) : $0 + st.footS }
                } else if !st.isFinal, st.via == nil, let n = st.next, let t0 = st.t0, let t1 = st.t1 {
                    // moves with its ride's departure since the plan (a delay known then was planned for); never later for a cancelled ride
                    let ride = rides[n], leg = ride.legs[0]
                    let moved = ride.from.hasDep && leg.from.hasDep ? Double(ride.from.dep) - Double(leg.from.dep) : 0
                    let shift = leg.cancelled || ride.live[0].trip?.cancelled == true ? min(0, moved) : moved, by = shift - st.liveShift
                    (st.t0, st.t1, st.liveShift) = (t0 + by, t1 + by, shift)
                }
                if st.isFinal { end = st.t1 }
            case .arrive:
                if let end { st.time = end }
            }
            steps[i] = st
            there = endAt(i, place: place, now: now)
        }
    }

    /// When a step is over: when the traveller was seen at its end; not before now while they are still on it.
    func endAt(_ i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Double? {
        let st = steps[i]
        if let got = gotAt(st) { return got }
        guard let t1 = st.t1 else { return nil }
        let still = st.got != nil || (place.map { $0.i <= i } ?? false) ? now : st.seen
        return still.map { max(t1, $0) } ?? t1
    }
    /// When the traveller was seen at the step's end (the end it has now).
    func gotAt(_ st: JourneyStep) -> Double? {
        guard let g = st.got else { return nil }
        if st.kind == .ride { return g.at }
        return st.footEnd.map { OutsideModel.distanceM(g.coordinate, $0) < 1 } == true ? g.at : nil
    }

    // MARK: Changes

    /// The seconds a change leaves for the walk between its rides (less the vias' stays and the extra change time).
    func changeRoomS(_ i: Int) -> Double? {
        let st = steps[i]
        guard st.kind == .change, let dep = rides[st.next!].from.live(arrival: false), let arr = rides[st.from!].to.live(arrival: true) else { return nil }
        return max(0, dep - arr - Double(viaStay(at: i)) - Double(extraMin * 60))
    }

    /// The time to spare at a change, by the live times.
    func spare(at i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Spare? {
        let st = steps[i]
        guard st.kind == .change, let dep = rides[st.next!].from.live(arrival: false), let live = rides[st.from!].to.live(arrival: true) else { return nil }
        let stay = Double(viaStay(at: i))
        let before = stay > 0 ? steps[..<i].lastIndex { $0.kind == .ride && $0.ride == st.prevRide } : nil
        let arr = before.flatMap { endAt($0, place: place, now: now) } ?? live
        // (the stay, or that at the last via, is after the walk where that is the stop you change to)
        let after = stay > 0 && viasOfChange(i).last.map { !isViaOnGettingOff(st, $0) } == true, end = after ? endAt(i, place: place, now: now) : nil
        let there = end.map { walkedTo(i, arr: arr, end: min($0, st.got?.at ?? .infinity)) }
        let s: Double
        if st.reroute == nil, !after || (end == st.t1 && there == end) { s = dep - arr - stay - st.footS }
        else if after, let there, let end { s = dep - max(there + stay - stayBefore(i), end) }
        else if let r = st.reroute { s = dep - r.eta - max(0, arr + stay - now) } else { return nil }
        return Spare(s, estimated: st.estimated, extraMin: extraMin, isPlanned: rides[st.from!].isPlannedChange(to: rides[st.next!]))
    }

    // MARK: The vias

    /// Where a via is: a walk to or from it, the change at its station, or a stop of a ride (`stop`: its place among the ride's stops).
    struct ViaSpot: Equatable, Sendable { var i: Int; var stop: Int?; var walk: JourneyStep.ViaWalk? }

    private static func isAt(_ c: Kante_V1_StopCall, _ station: String, evenSkipped: Bool = false) -> Bool { c.quay.stationID == station && (evenSkipped || !c.skipped) }
    private func isChange(_ st: JourneyStep, at station: String, evenSkipped: Bool = false) -> Bool {
        st.kind == .change && (Self.isAt(rides[st.from!].to, station, evenSkipped: evenSkipped) || Self.isAt(rides[st.next!].from, station, evenSkipped: evenSkipped)
            || st.walks.contains { $0.to.hasQuay && $0.to.quay.stationID == station })
    }
    /// The stay of via `n` is where you get off, before the walk of the change.
    func isViaOnGettingOff(_ st: JourneyStep, _ n: Int) -> Bool { rides[st.from!].to.quay.stationID == vias[n].place.kanteID || st.minutes == 0 }

    /// The vias change `i` is at.
    private func viasOfChange(_ i: Int) -> [Int] { steps[i].kind == .change ? steps[i].vias.map(\.n).filter { viaSpot($0) != nil } : [] }
    /// The seconds the stays take of a change (0 at any without a via).
    func viaStay(at i: Int) -> Int { viasOfChange(i).reduce(0) { $0 + vias[$1].stayS } }
    /// The part of it where you get off, before the walk to another via.
    private func stayBefore(_ i: Int) -> Double { Double(viasOfChange(i).filter { isViaOnGettingOff(steps[i], $0) }.reduce(0) { $0 + vias[$1].stayS }) }
    /// At the via that change `i` walks to: `end`, but not before the stay where you got off (at `arr`) and the walk.
    private func walkedTo(_ i: Int, arr: Double, end: Double) -> Double {
        let before = stayBefore(i)
        return before > 0 && steps[i].got == nil ? max(end, arr + before + steps[i].footS) : end
    }
    /// The stays at stop `k` of the ride of step `i`.
    private func viaStay(at i: Int, stop k: Int) -> Int { steps[i].vias.reduce(0) { $0 + (viaSpot($1.n)?.stop == k ? vias[$1.n].stayS : 0) } }
    /// The stay a walk leads to or on from.
    func walkStay(_ st: JourneyStep) -> Double { Double(st.vias.first.map { vias[$0.n].stayS } ?? 0) }

    /// Where via `n` is; nil where the live times no longer go through it.
    func viaSpot(_ n: Int) -> ViaSpot? {
        guard let i = steps.firstIndex(where: { $0.vias.contains { $0.n == n } }), let at = steps[i].vias.first(where: { $0.n == n }) else { return nil }
        if let walk = at.walk { return ViaSpot(i: i, walk: walk) }
        guard let station = vias[n].place.station else { return nil }
        guard let k = at.stop else { return isChange(steps[i], at: station) ? ViaSpot(i: i) : nil }
        // (the live data may have put stops in before it)
        let stops = rides[steps[i].ride!].stops
        return stops.indices.first { $0 >= k && Self.isAt(stops[$0], station) }.map { ViaSpot(i: i, stop: $0) }
    }

    /// Where the own row of via `n` goes: after or before step `i`; `seated`: the ride goes through it, and you stay on.
    func viaMark(_ n: Int) -> (i: Int, seated: Bool, after: Bool)? {
        guard let v = viaSpot(n) else { return nil }
        let ride = steps[v.i].ride.map { rides[$0] }, seated = ride != nil && v.stop! > 0 && v.stop! < ride!.stops.count - 1
        return (v.i, seated, seated || v.walk == .to || (ride != nil && v.stop != 0))
    }

    /// When the traveller gets to via `n`, and the step that brings them there (`ends`: with its end).
    func viaArrival(_ n: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> (i: Int, t: Double, ends: Bool)? {
        guard let v = viaSpot(n) else { return nil }
        let st = steps[v.i], stay = Double(vias[n].stayS), prev = v.i > 0 ? v.i - 1 : nil
        func end(_ i: Int) -> Double? { steps[i].got?.at ?? endAt(i, place: place, now: now) }
        func out(_ i: Int, _ t: Double?, _ ends: Bool = true) -> (i: Int, t: Double, ends: Bool)? { t.map { (i, $0, ends) } }
        switch (v.walk, st.kind) {
        case (.to, _): return out(v.i, end(v.i))
        case (.from, _): return prev.map { out($0, end($0)) } ?? out(v.i, st.t0.map { $0 - stay }, false)
        case (nil, .change):
            let off = prev.flatMap(end) ?? st.t0
            return isViaOnGettingOff(st, n) ? out(v.i, off, false) : out(v.i, end(v.i).map { on in off.map { walkedTo(v.i, arr: $0, end: on) } ?? on })
        case (nil, .ride):
            if v.stop == rides[st.ride!].stops.count - 1 { return out(v.i, end(v.i)) }
            if v.stop != 0 { return nil }
            if let prev, steps[prev].kind == .walk { return out(prev, end(prev)) }
            return v.i == 0 ? out(v.i, st.t0.map { $0 - stay }, false) : nil
        default: return nil
        }
    }

    /// The ride caught after a via, from its walk `i`.
    func viaOnward(_ i: Int) -> Int? {
        let st = steps[i]
        guard st.kind == .walk else { return nil }
        if st.via == .from { return st.nextRide }
        return st.via == .to && steps.indices.contains(i + 1) && steps[i + 1].kind == .ride ? steps[i + 1].ride : nil
    }

    /// The time to spare for the ride after a via's stay (and after that at another one, where the ride is boarded).
    func viaSpare(at i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Spare? {
        guard let r = viaOnward(i), let dep = rides[r].from.live(arrival: false) else { return nil }
        let st = steps[i], stay = walkStay(st), ride = steps.firstIndex { $0.ride == r && $0.kind == .ride }
        guard let ref = st.via == .to ? endAt(i, place: place, now: now) : i > 0 ? endAt(i - 1, place: place, now: now) : nil else { return nil }
        let at = st.via == .to ? ref + stay : st.reroute.map { $0.eta + max(0, ref + stay - now) } ?? ref + stay + st.footS
        return Spare(dep - at - Double(ride.map { viaStay(at: $0, stop: 0) } ?? 0), estimated: st.estimated, extraMin: extraMin)
    }

    // MARK: A moved platform

    /// Puts the steps to where the rides now stop: a ride whose platform moved has new ends, and the walk to or from it
    /// is a straight line until it is routed again. Returns the walks to route again; nil when nothing moved.
    mutating func requay() -> [Int]? {
        var rewalk: [Int: (CLLocationCoordinate2D, CLLocationCoordinate2D)] = [:], moved = false
        func floorOnly(_ i: Int) {
            guard steps.indices.contains(i), steps[i].kind == .change, steps[i].lines.isEmpty, rewalk[i] == nil, let a = steps[i].off, let b = steps[i].on else { return }
            rewalk[i] = (a, b)
        }
        for i in steps.indices where steps[i].kind == .ride {
            let n = steps[i].ride!, r = rides[n], wasDep = steps[i].depAt!, wasArr = steps[i].arrAt!, old = steps[i].path, stops = steps[i].stopAt.count
            let d = r.platform(at: 0), a = r.platform(at: r.stops.count - 1)
            let sameD = d.coordinate.isSame(as: wasDep.coordinate), sameA = a.coordinate.isSame(as: wasArr.coordinate)
            place(&steps[i], r)
            if stops != steps[i].stopAt.count || old.count != steps[i].path.count || zip(old, steps[i].path).contains(where: { !$0.isSame(as: $1) }) { moved = true }
            if sameD, sameA, d.isSameEdge(as: wasDep), a.isSameEdge(as: wasArr) { continue }
            moved = true
            if sameD, !d.isSameEdge(as: wasDep) { floorOnly(i - 1) }
            if sameA, !a.isSameEdge(as: wasArr) { floorOnly(i + 1) }
            if !sameD, i > 0, steps[i - 1].isFoot {
                let from = steps[i - 1].kind == .change && steps[i - 1].reroute == nil ? steps[i - 1].off : steps[i - 1].lines.first?.first
                steps[i - 1].on = d.coordinate
                if let from { rewalk[i - 1] = (rewalk[i - 1]?.0 ?? from, d.coordinate) }
            }
            if !sameA {
                let last = steps.count - 1
                if steps[last].from == n { steps[last].end = a.coordinate }
                if i + 1 < steps.count, steps[i + 1].isFoot {
                    let to = steps[i + 1].kind == .change ? steps[i + 1].on : steps[i + 1].end ?? steps[i + 1].footEnd
                    steps[i + 1].off = a.coordinate
                    if let to, steps[i + 1].reroute == nil { rewalk[i + 1] = (a.coordinate, rewalk[i + 1]?.1 ?? to) }
                }
            }
        }
        for (i, (a, b)) in rewalk {
            let before = i > 0 ? steps[i - 1].arrAt?.level ?? 0 : 0, after = i + 1 < steps.count ? steps[i + 1].depAt?.level ?? 0 : 0
            let none = a.isSame(as: b) && before == after
            steps[i].lines = none ? [] : [[a, b]]
            steps[i].parts = nil
            (steps[i].routed, steps[i].isStations, steps[i].notice) = (false, false, nil)
            if none { (steps[i].walkS, steps[i].estimated, steps[i].minutes) = (0, false, 0) }
        }
        return moved ? rewalk.keys.filter { !steps[$0].lines.isEmpty }.sorted() : nil
    }

    /// A way is a third longer than its straight line.
    private static let straightFactor = 1.35

    /// A walk routed again (`leg`), or where there is no way its straight line, timed at `speed` m/s.
    mutating func rewalked(_ i: Int, _ leg: Kante_V1_Walk?, speed: Double) {
        guard steps.indices.contains(i), steps[i].isFoot, let line = steps[i].lines.first, let a = line.first, let b = steps[i].lines.last?.last else { return }
        (steps[i].isStations, steps[i].notice) = (false, nil)
        if let leg, let parts = WalkParts(leg) {
            (steps[i].lines, steps[i].parts, steps[i].routed, steps[i].estimated) = ([parts.coordinates], parts, !leg.approximate, leg.approximate)
            steps[i].walkS = Double(leg.durationS)
            steps[i].minutes = Int((Double(Journey.shownSeconds(leg)) / 60).rounded())
        } else {
            (steps[i].parts, steps[i].routed, steps[i].estimated) = (nil, false, true)
            let metres = OutsideModel.distanceM(a, b) * Self.straightFactor, s = metres / max(0.1, speed)
            (steps[i].walkS, steps[i].minutes) = (s, Int(((metres >= 10 ? max(30, s) : s) / 60).rounded()))
        }
        // (you still have to be there when you had to: a longer walk starts earlier)
        if steps[i].kind == .walk, !steps[i].isFinal, let t1 = steps[i].t1 { steps[i].t0 = t1 - steps[i].footS }
    }
}

nonisolated extension Kante_V1_StopCall {
    /// The time as timetabled (else expected), and as it is now.
    func planned(arrival: Bool) -> Double? { (arrival ? timetabledArr ?? expectedArr : timetabledDep ?? expectedDep).map(Double.init) }
    func live(arrival: Bool) -> Double? { (arrival ? expectedArr : expectedDep).map(Double.init) }
    /// Whether the live data has a time for it beside the timetable's.
    func hasForecast(arrival: Bool) -> Bool { live && (arrival ? hasArr && hasAimedArr : hasDep && hasAimedDep) }
}
