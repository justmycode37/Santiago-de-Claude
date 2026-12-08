import Foundation

// What the tracking says about where you are on the trip (src/app/live-line.ts `liveParts`): "120 m to Platform 7 · S1 in 4 min",
// "S1 Next stop: Bern · get off", "Off the route · 80 m away", "Missed S1? It left at 12:04". Pure: the screen only draws it.

nonisolated struct TripStatus: Equatable, Sendable {
    /// `off`: something is wrong (off the route, a ride missed or cancelled); `gps`: from your position; `estimated`: from the
    /// live timetable.
    enum Kind: Sendable { case off, gps, estimated }

    var kind: Kind
    /// The text before the line badge, then the badge of the ride at `rideStep` (its index in the plan), then the text after it.
    var lead = ""
    var rideStep: Int?
    var text = ""
    /// Minutes late to show beside it (0: none), and a platform it has changed to: ("5" ← planned "7").
    var late = 0
    var platformChange: (planned: String, now: String)?
    /// Offer "Replan".
    var replan = false
    /// Your stop is the next one, or here: the line stands out.
    var alight = false
    /// The second half: whether to hurry.
    var hurry: LiveText.RunOrWait?
    /// The step and place behind it (for the screen to say more of).
    var stepIndex: Int?

    static func == (a: TripStatus, b: TripStatus) -> Bool {
        a.kind == b.kind && a.lead == b.lead && a.rideStep == b.rideStep && a.text == b.text && a.late == b.late
            && a.platformChange?.planned == b.platformChange?.planned && a.platformChange?.now == b.platformChange?.now
            && a.replan == b.replan && a.alight == b.alight && a.hurry == b.hurry && a.stepIndex == b.stepIndex
    }
}

nonisolated enum TripStatusBuilder {
    /// "Platform 7", "Bay B", "Pier 2" for a ride at a stop.
    static func boardName(_ r: TripStep) -> String {
        guard let from = r.stops.first else { return "" }
        let raw = from.platform == "–" ? "" : from.platform
        let num = platformNumber(raw)
        let noun = (r.shown?.mode ?? r.mode) == .train || r.mode == .cable ? "Platform" : r.mode == .boat ? "Pier" : "Bay"
        return num.isEmpty ? from.name : "\(noun) \(num)"
    }

    /// "7A-D" → "7"; "H" → "H".
    static func platformNumber(_ p: String) -> String {
        let digits = p.prefix { $0.isNumber }
        return digits.isEmpty ? p : String(digits)
    }

    /// "12 m", "1.2 km" (never under 10 m).
    static func distance(_ m: Double) -> String {
        m >= 1000 ? String(format: "%.1f km", m / 1000) : "\(max(10, Int((m / 10).rounded()) * 10)) m"
    }

    /// "in 4 min", "leaving now", "left 2 min ago", or "due 12:04 · no departure reported yet" where it has not been measured gone.
    static func leaves(_ t: Double, now: Double, measuredGone: Bool? = nil) -> String {
        let m = Int(((t - now) / 60).rounded())
        if m < 0, let gone = measuredGone, !gone { return "due \(SwissTime.clock(UInt32(max(0, t)))) · no departure reported yet" }
        return m > 0 ? "in \(m) min" : m == 0 ? "leaving now" : "left \(-m) min ago"
    }

    /// A change ahead that live times make impossible: the next ride leaves before you can walk there.
    static func brokenChange(_ plan: TripPlan, from: Int, now: Double, extraChangeS: Double) -> TripStep? {
        plan.steps.first { st in
            guard st.kind == .change, st.index >= from, let prev = plan.previousRide(before: st.index), let next = plan.nextRide(after: st.index),
                  let arr = prev.arrives, let dep = next.departs else { return false }
            let live = prev.stops.last?.live == true || next.stops.first?.live == true
            return live && (now < dep || now < arr) && dep - arr - st.walkS - extraChangeS < 0
        }
    }

    /// How you are doing, for the header of the tracking: nil where there is nothing to say (the trip is far ahead).
    static func status(plan: TripPlan, track: TrackState?, now: Double, rideGone: (Int) -> Bool, cancelled: (Int) -> Bool,
                       walkKmh: Double, reroutePace: Double? = nil, extraChangeS: Double = 0, place: TripPlace? = nil) -> TripStatus? {
        let steps = plan.steps
        if let t = track, t.off { return TripStatus(kind: .off, text: "Off the route · \(distance(t.d)) away", replan: true) }
        if let t = track, let m = t.missed, steps.indices.contains(m) {
            let r = steps[m], gone = rideGone(m)
            return TripStatus(kind: .off, lead: "Missed ", rideStep: m, text: gone ? "? It left at \(SwissTime.clock(UInt32(max(0, r.t0 ?? 0))))"
                              : "? It was due at \(SwissTime.clock(UInt32(max(0, r.t0 ?? 0))))", replan: true)
        }
        if let c = steps.first(where: { st in
            guard st.isRide, cancelled(st.index), (track == nil || st.index >= track!.i), let t1 = st.t1 else { return false }
            return now < t1
        }) {
            return TripStatus(kind: .off, rideStep: c.index, text: " is cancelled", replan: true)
        }
        // GPS on a walk or change: run or wait decides it, not the timetable's walking time
        let walking = track.map { !$0.arrived && !steps[$0.i].isRide && !steps[$0.i].isFinal } ?? false
        if let b = brokenChange(plan, from: track.map { $0.i + (walking ? 1 : 0) } ?? 0, now: now, extraChangeS: extraChangeS),
           let next = plan.nextRide(after: b.index), let dep = next.departs {
            let gone = dep <= now && rideGone(next.index)
            return TripStatus(kind: .off, lead: "Not enough time to change at \(next.stops.first?.name ?? "") · ", rideStep: next.index,
                              text: " \(gone ? "left" : dep <= now ? "was due" : "leaves") \(SwissTime.clock(UInt32(max(0, dep))))", replan: true)
        }
        if let t = track {
            let st = steps[t.i], left = max(0, plan.lens[t.i] - t.kmIn) * 1000 // from where you are
            if t.arrived { return TripStatus(kind: .gps, text: "You have arrived") }
            if st.isRide {
                // waiting for it: also past its time while it is not measured gone (late without the live data saying so)
                if t.kmIn < 0.05, now < (st.t0 ?? 0) || !rideGone(st.index) {
                    return TripStatus(kind: .gps, lead: "At \(boardName(st)) · ", rideStep: st.index, text: " \(leaves(st.t0 ?? now, now: now, measuredGone: rideGone(st.index)))",
                                      late: max(0, st.stops.first?.delayDepMin ?? 0), platformChange: platformChange(st))
                }
                return onRide(st, kmIn: place?.kmIn ?? t.kmIn, kind: .gps)
            }
            let r = plan.nextRide(after: t.i)
            if st.isFinal || r == nil {
                return TripStatus(kind: .gps, text: "\(distance(left)) to \(plan.destinationName.isEmpty ? "your destination" : plan.destinationName)", stepIndex: t.i)
            }
            let board = boardName(r!)
            let lead = left < 30 ? "At \(board) · " : "\(distance(left)) to \(board) · "
            var s = TripStatus(kind: .gps, lead: lead, rideStep: r!.index, text: " \(leaves(r!.t0 ?? now, now: now, measuredGone: rideGone(r!.index)))",
                               late: max(0, r!.stops.first?.delayDepMin ?? 0), platformChange: platformChange(r!), stepIndex: t.i)
            if left >= 30, let t0 = r!.t0, t0 - now > -30, t0 - now <= 20 * 60 {
                let paceS = reroutePace.map { left * $0 } ?? left / (walkKmh / 3.6)
                s.hurry = LiveText.runOrWait(leftS: t0 - now, walkS: paceS)
            }
            return s
        }
        // no GPS: from the live timetable
        if let ride = steps.first(where: { $0.isRide && ($0.t0 ?? .infinity) <= now && now <= ($0.t1 ?? -.infinity) }) {
            return onRide(ride, now: now)
        }
        if let r = steps.first(where: { $0.isRide && ($0.t0 ?? -.infinity) > now }), let t0 = r.t0, t0 - now < 3600 {
            return TripStatus(kind: .estimated, lead: "", rideStep: r.index, text: " leaves \(boardName(r)) \(leaves(t0, now: now))", late: max(0, r.stops.first?.delayDepMin ?? 0),
                              platformChange: platformChange(r))
        }
        return nil
    }

    static func platformChange(_ r: TripStep) -> (planned: String, now: String)? {
        guard let f = r.stops.first, let p = f.plannedPlatform else { return nil }
        return (p, f.platform)
    }

    /// On a ride: where to get off, how many stops it is, and when; once it is the next stop (or here) that is all it says. By
    /// where you are along it (`kmIn`), else by the stops' times (`now`).
    static func onRide(_ st: TripStep, kmIn: Double? = nil, now: Double? = nil, kind: TripStatus.Kind? = nil) -> TripStatus {
        let n = kmIn.map { k in st.stops.filter { $0.km > k + 0.03 }.count }
            ?? st.stops.dropFirst().filter { ($0.expectedArr ?? $0.expectedDep ?? 0) > (now ?? 0) }.count
        let to = st.stops.last?.name ?? "", at = SwissTime.clock(UInt32(max(0, st.stops.last?.expectedArr ?? 0)))
        let k: TripStatus.Kind = kind ?? .estimated
        if n == 1 { return TripStatus(kind: k, rideStep: st.index, text: " Next stop: \(to) · get off", alight: true, stepIndex: st.index) }
        if n < 1 { return TripStatus(kind: k, rideStep: st.index, text: " Get off at \(to)", alight: true, stepIndex: st.index) }
        return TripStatus(kind: k, rideStep: st.index, text: " Get off at \(to) · \(n) stops · \(at)", late: max(0, st.stops.last?.delayArrMin ?? 0), stepIndex: st.index)
    }
}
