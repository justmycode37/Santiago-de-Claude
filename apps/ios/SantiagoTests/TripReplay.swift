// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// Where someone is when they enter a station.
struct StationStart { var level: Double, at: Station3D.XY }

/// A phone that feels its way through a station. (No closures: the one that took the start went to a wrong address, as Xcode 26.6 compiles it.)
protocol FeelsStation {
    /// - Parameter start: where they begin, the first time it is asked
    func reading(_ start: StationStart?, _ t: Double) async -> StationProgress.Reading?
    func climbs(_ at: Station3D.XY, _ t: Double) async
}

/// A whole trip gone through second by second, with all the pure parts together as the app puts them together: the GPS filter and the trip (`TripFollower`), the vehicle they are in (`OwnTracker`),
/// the ways of a station (`StationProgress`), what is said (`Guidance`, `TripNow`), the notices (`TripReminders`, `TripFeel`) and the camera (`FollowGlide`).
///
/// It does what `TrackingStore.fix`, `tick`, `update`, `correct`, `planVehicle` and `lookInside`, `OwnVehicle` and `FollowCamera.step` do: whoever changes the order there changes it here as well.
/// What comes of it is a line for each second (`Moment`), and `TripJudge` finds the faults in them.
struct TripReplay {
    /// What comes to the app.
    enum Event {
        case fix(LiveFix, RideLog.Asked = .init())
        case near([OwnTracker.Near])
        /// The steps in all, and the height; `isRaw`: as the phone counts them the whole time, else as the app was told them in a recording.
        case steps(Int, up: Double?, isRaw: Bool)
        /// What the engine says of a trip from now on.
        case live(Kante_V1_Trip)
        /// The station's ways had them, in a recording.
        case walks
        case front(Bool)
        case start(Plan)
        /// "Find another way": the same traveller on another journey.
        case replan(Plan)
        case stop
    }
    /// A journey as it is followed.
    struct Plan {
        var legs: [Kante_V1_Leg], to: String, pin: CLLocationCoordinate2D?
        /// Metres of the vehicle, by its trip.
        var lengths: [String: Double] = [:]
    }
    struct Notice {
        var t: Double, id: String, title: String, isNow: Bool, isSeen: Bool
    }
    /// What there is to read and to see at a second.
    struct Moment {
        var t: Double, title = "", detail = "", card = "", action: Guidance.Action? = nil, isEstimated = false
        var metres: Double?, hurry: String?, step: Int?, leavesAt: Double?
        /// The vehicle of the ride that is spoken of.
        var ride: String?
        /// By the station's own ways and the phone's motion, and not by a fix.
        var isInStation = false
        var dot: CLLocationCoordinate2D?, fix: CLLocationCoordinate2D?, accuracy = Double.infinity,
            fixAge = Double.infinity
        var vehicle: String?, isOver = false
        /// The camera's furthest way within a quarter of a second since the last moment (m).
        var camera = 0.0
        var off: Double? { dot.flatMap { d in fix.map { LiveGeo.distM(d, $0) } } }
    }

    static let nearEnd = 12.0
    private static let looksS = 5.0, frame = 0.25

    /// The stations' models, by their key.
    var models: [String: Station3D.Model] = [:]
    /// What the phone's motion says in a station, until then; nil: it says nothing.
    var walker: (any FeelsStation)?
    /// The engine's way from where they are, off the one they had.
    var answer: (WalkAsk) -> Traveller.Answer = { .walk(TripReplay.straight($0.request)) }

    private(set) var moments: [Moment] = [], notices: [Notice] = []

    private var m: Traveller?, plan: Plan?, tracker = OwnTracker(), reminders = TripReminders(),
                feel = TripFeel(), map = RideLog.Stands(), wasShown: [String: (seq: Int, share: Double)] = [:]
    private var known: [String: Kante_V1_Trip] = [:], booked: [String: (n: TripNotice, at: Double)] = [:]
    private var correctedAt = -Double.infinity, plannedBy: String?,
                hops: [VehicleHop] = []
    private var polledAt = -Double.infinity, arrivedAt: Double?, isOver = false, isHidden = false
    private var fix: LiveFix?, fixes: [LiveFix] = [], glide: FollowGlide?, noted: (
        fixAt: Double?,
        at: CLLocationCoordinate2D,
        t: Double
    )?,
        was: CLLocationCoordinate2D?, leap = 0.0, steps: Int?
    private var progress = StationProgress(), walkingAt: Int?, inside: (at: CLLocationCoordinate2D, t: Double)?,
                began = false

    init() {}

    /// The engine's streets: straight there.
    nonisolated static func straight(_ r: Kante_V1_WalkRequest) -> Kante_V1_Walk {
        let a = r.from.pos.coordinate, b = r.to.pos.coordinate, half = LiveGeo.xy(b, from: a)
        let line = [a, LiveGeo.offset(a, east: half.x / 2, north: half.y / 2), b]
        var w = Town.walk(.direct, line, dep: Double(r.time), seconds: (LiveGeo.lengthKm(line) * 1000 / 1.25).rounded())
            .walk
        (w.from.pos, w.to.pos) = (r.from.pos, r.to.pos)
        return w
    }

    // MARK: Going through it

    mutating func run(_ events: [(t: Double, what: Event)], from: Double, to: Double) async {
        var k = 0, t = from, n = 0
        while t <= to {
            while k < events.count, events[k].t <= t { await take(events[k].what, at: events[k].t); k += 1 }
            if n % 4 == 0 { await tick(t) }
            if n % 4 == 0 || n % 4 == 2 || n % 12 == 5 { await lookInside(t) }
            look(t)
            if n % 4 == 0 { note(t) }
            n += 1
            t = from + Double(n) * Self.frame
        }
    }

    private mutating func take(_ e: Event, at t: Double) async {
        switch e {
        case .fix(let f, let asked):
            fix = f
            fixes = fixes.filter { $0.time > f.time - 60000 } + [f]
            map.take(asked)
            for s in asked.shown { wasShown[s.id] = (s.seq, s.share) }
            let near = hops, id = plannedBy, was = wasShown, map = map
            wasShown = [:]
            let dot = asked.dot ?? ReplayApp.place(tracker, t) ?? place(t)
            ReplayApp.take(&tracker, f, stands: map.told, shown: { v in
                // (where the map had it by its times, which are drawn)
                was[v] ?? (v == id ? near.last { $0.dep <= t }.map { (
                    $0.nextSeq,
                    min(1, (t - $0.dep) / max(1, $0.arr - $0.dep))
                ) } : nil)
            }, dot: dot)
            guard m != nil, !isOver else { return }
            m!.now = t
            ReplayApp.rides(&m!.f, tracker, now: t)
            if let ask = m!.f.note(f, now: t) { ask.answered(by: answer, &m!); feel.rerouted() }
            update(t)
        case .near(let all): tracker.know(all, at: t)
        case .steps(let n, let up, let isRaw):
            let wasIn = tracker.ride != nil
            if isRaw {
                guard ReplayApp.wantsSteps(tracker, at: t) else { steps = nil; return }
                if steps == nil { steps = n }
            }
            ReplayApp.step(&tracker, isRaw ? n - steps! : n, up: up, at: t)
            // (`OwnVehicle.walkedOff`)
            guard wasIn, tracker.ride == nil, m != nil, !isOver else { return }
            m!.now = t
            ReplayApp.rides(&m!.f, tracker, now: t)
            update(t)
        case .live(let trip): known["\(trip.tripID)|\(trip.serviceDate)"] = trip
        case .walks:
            // (the station's model said so from the phone's motion, which is not in a recording: only where the trip has them on foot now as well)
            if let i = m?.f.track?.i, m?.f.trip.steps[i].isFoot == true { _ = tracker.walks(at: t, isProven: true) }
        case .front(let on):
            isHidden = !on
            guard let f = m?.f else { return }
            if on { _ = reminders.shown() } else { reminders.hidden(f, now: t) }
        case .start(let p): await follow(p, on: false, t)
        case .replan(let p): await follow(p, on: true, t)
        case .stop:
            m = nil
            book(reminders.stop(), t)
            planVehicle(isOver: true, t)
        }
    }

    private mutating func follow(_ p: Plan, on: Bool, _ t: Double) async {
        var new = Traveller(p.legs, to: p.to, pin: p.pin)
        if on,
           let old = m { new.f = old.f.on(new.f.trip); feel.goOn(from: old.f.trip, to: new.f.trip) }
        else { feel = TripFeel() }
        new.now = t
        (plan, m, isOver, arrivedAt, polledAt) = (p, new, false, nil, -.infinity)
        (walkingAt, inside, began) = (nil, nil, false)
        // (the ways through the stations, as the page of the journey has worked them out)
        let models = models, walks = StationWalks(load: { key in
            guard let m = models[key] else { throw CocoaError(.fileNoSuchFile) }
            return m
        }), prefs: (String?) -> StationRouter.Prefs = { .init(walkKmh: 4.7, day: $0) }
        for i in new.f.trip.steps.indices where !models.isEmpty && new.f.trip.steps[i].isFoot {
            guard let ask = m!.f.stationAsk(i, prefs: prefs),
                  let way = await StationWay.find(ask, stations: walks, street: { TripReplay.straight($0) })
            else { continue }
            var watch = m!.watch
            m!.f.took([(i, ask, way)], prefs: prefs, watch: &watch, now: t)
            m!.watch = watch
        }
        // (`TrackingStore.start`: where they are is known already)
        for f in fixes where t - f.time / 1000 < 60 { _ = m!.f.note(f, now: t) }
        (glide, noted) = (nil, nil)
        await tick(t)
    }

    private mutating func tick(_ t: Double) async {
        guard m != nil, !isOver else { return ring(t) }
        m!.now = t
        ReplayApp.rides(&m!.f, tracker, now: t)
        if let ask = m!.f.follow(now: t) { ask.answered(by: answer, &m!); feel.rerouted() }
        if t - polledAt >= JourneyTimeline.pollS {
            polledAt = t
            for (n, r) in m!.f.trip.rides.enumerated() {
                guard let l = r.legs.first, let trip = known["\(l.tripID)|\(l.serviceDate)"] else { continue }
                if m!.hear(trip, ride: n) { m!.refineWalks() }
            }
            correctTimes(t, all: true)
        }
        update(t)
    }

    // MARK: TrackingStore.update

    private mutating func correctTimes(_ t: Double, all: Bool = false) {
        let id = tracker.ride?.id
        guard id != nil || m!.f.trip.hasOwnTimes, all || t - correctedAt >= Self.looksS else { return }
        if id != nil { _ = tracker.show(at: t) }
        let times = id == nil ? [] : tracker.times(at: t, steady: true), isSeen = tracker.ride?.isSeen(t) == true
        if !all {
            correctedAt = t
            guard m!.f.trip.isNews(times, of: id) else { return }
        }
        m!.f.correct(isSeen: isSeen, now: t) { $0 == id ? times : [] }
    }

    private mutating func update(_ t: Double) {
        guard m != nil, !isOver else { return }
        correctTimes(t)
        ReplayApp.join(&m!.f, tracker, now: t)
        let f = m!.f
        arrivedAt = f.track?.arrived == true && f.arrivedForGood ? arrivedAt ?? t : nil
        if f.isOver(arrivedAt: arrivedAt, askedAt: polledAt, now: t) {
            isOver = true
            book(reminders.stop(), t)
            return planVehicle(isOver: true, t)
        }
        let g = f.guidance(now: t)
        book(reminders.syncStops(f, wanted: true, now: t), t)
        book(ReplayApp.offs(&reminders, f, tracker, now: t), t)
        let felt = feel.look(g, buzz: true, isSeen: !isHidden, now: t)
        if felt.isAlight, let g { book(reminders.alight(f, g, isFelt: !isHidden, now: t), t) }
        book(reminders.changed(f, isHidden: isHidden, wanted: true, now: t), t)
        ring(t)
        planVehicle(isOver: !f.isLive(now: t) || f.track?.arrived == true, t)
    }

    private mutating func planVehicle(isOver: Bool, _ t: Double) {
        guard !isOver, let f = m?.f, let (n, k) = f.ownRide(tracker.ride?.id, now: t) else {
            if plannedBy != nil { (plannedBy, hops) = (nil, []); tracker.plan(nil) }
            return
        }
        let r = f.trip.rides[n], trip = r.live[k].told
        guard let p = OwnPlan(r, leg: k, trip: trip) else { return }
        let isSame = plannedBy == p.id && zip(hops, p.hops).allSatisfy { $0.dep == $1.dep && $0.arr == $1.arr } && hops
            .count == p
            .hops.count && tracker.plan?.isSure == p.isSure
        guard !isSame else { return }
        (plannedBy, hops) = (p.id, p.hops)
        tracker.plan(ReplayApp.plan(p, length: plan?.lengths[p.id] ?? 36))
    }

    // MARK: The notices

    private mutating func book(_ orders: [NoticeOrder], _ t: Double) {
        for o in orders {
            switch o {
            case .book(let n): booked[n.id] = (n, n.at ?? t)
            case .cancel(let id): booked[id] = nil
            }
        }
        ring(t)
    }
    private mutating func ring(_ t: Double) {
        for (id, b) in booked.sorted(by: { $0.value.at < $1.value.at }) where b.at <= t {
            booked[id] = nil
            guard b.n.kind == .stop else { continue }
            let isBanner = ReplayApp.isBanner(reminders, id)
            if !isHidden, reminders.isHeardOnScreen(id), let g = m?.f.guidance(now: t),
               g.action == .alight
            { feel.heard(
                g,
                now: t
            ) }
            notices.append(.init(
                t: b.at,
                id: id,
                title: b.n.title,
                isNow: ReplayApp.isNow(id),
                isSeen: isHidden || isBanner
            ))
        }
    }

    // MARK: The dot and the camera

    /// Where the dot is without a vehicle: on the station's ways, else where the last fix has them.
    private func place(_ t: Double) -> CLLocationCoordinate2D? {
        inside.flatMap { t - $0.t < TripFollower.stationHoldS ? $0.at : nil } ?? fix?.coordinate
    }

    private mutating func look(_ t: Double) {
        let own = tracker.show(at: t) == nil ? nil : ReplayApp.place(tracker, t)
        guard let f = m?.f, !isOver else { (glide, was) = (nil, nil); return }
        var here = f.here(now: t)
        if let own { here = here ?? .init(position: own); (here!.position, here!.onRide, here!.isOld) = (
            own,
            true,
            false
        ) }
        if let here {
            if glide == nil {
                glide = FollowGlide(
                    here.position,
                    .init(heading: here.bearing ?? 0, zoom: 17, pitch: 45),
                    onRide: here.onRide,
                    at: t
                )
                noted = (here.fixAt, here.position, t)
            } else {
                let isNew = noted?.fixAt != here.fixAt
                if isNew || noted?.at.isSame(as: here.position) != true || t - (noted?.t ?? 0) > 6 {
                    if glide!.note(
                        here.position,
                        speed: isNew || FixGlide.stands(here.speed) ? here.speed : nil,
                        accuracy: here.accuracy,
                        at: t
                    ) { noted = (here.fixAt, here.position, t) }
                }
            }
        }
        guard let at = glide?.shot(at: t, with: own).center else { return }
        if let was { leap = max(leap, LiveGeo.distM(was, at)) }
        was = at
    }

    // MARK: Inside a station (TrackingStore.lookInside)

    private mutating func lookInside(_ t: Double) async {
        guard !models.isEmpty, !isHidden, !isOver, let f = m?.f else { return }
        let step = f.track.flatMap { !$0.arrived && $0.missed == nil && f.trip.steps[$0.i].isFoot ? $0.i : nil }
        if step != walkingAt { (walkingAt, inside, progress, began) = (step, nil, StationProgress(), false) }
        guard let i = step, let ends = JourneyStations(f.trip, destination: f.destination).ends(ofWalk: i),
              let model = models[ends.key], !tracker.isUnderWay(at: t), let at = f.activeTrack(now: t), at.i == i,
              let fix = f.stationFix(now: t) else { return }
        let st = f.trip.steps[i], inM = (at.kmIn - f.walkedKm(i) - st.stationFromKm) * 1000
        guard let parts = st.parts, st.walks.count <= 1, inM > -Self.nearEnd,
              st.isStations || ends.to.ref != nil else { return }
        let cum = LiveGeo.cumKm(parts.coordinates), n = LiveGeo.segAt(cum, max(0, at.kmIn - f.walkedKm(i))),
            level = (parts.levels.indices.contains(n) ? parts.levels[n] : nil) ?? 0
        var to = ends.to
        if let exit = st.stationExit {
            let c = exit.from.pos.coordinate,
                exitM = (cum.last ?? 0) * 1000 - LiveGeo.lengthKm(Polyline.decode(exit.geometry)) * 1000
            to = .coordinate(latitude: c.latitude, longitude: c.longitude, level: 0)
            guard inM + st.stationFromKm * 1000 < exitM - Self.nearEnd else { inside = nil; return }
        }
        let floor = model.level(numbered: level, at: model.toLocal(fix.coordinate))
        let reading = await walker?.reading(began ? nil : .init(level: floor, at: model.toLocal(fix.coordinate)), t)
        began = true
        let news = progress.look(
            .init(fix: fix, reading: reading, level: floor, from: ends.from, to: to,
                  prefs: .init(walkKmh: 4.7, day: st.t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) }),
                  isShown: st.isStations && st.reroute == nil, isStations: st.isStations,
                  leavesStreet: !st.isStations || st.stationExit != nil, now: t),
            in: model
        )
        if let p = progress.stairs { await walker?.climbs(p, t) }
        guard news != nil else { return }
        guard tracker.walks(at: t, steps: reading.flatMap { $0.counts ? $0.steps : nil }) else { inside = nil; return }
        if progress.floor != nil, let p = progress.last?.point.xy { inside = (model.toCoordinate(p), t) }
        switch news {
        case .on(let metres):
            guard ReplayApp.isTold(metres, of: progress) else { return }
            ReplayApp.along(&m!.f, metres, step: i, now: t, progress, in: model)
            update(t)
        case .way(let way):
            guard ReplayApp.way(&m!.f, way, step: i, now: t, progress, in: model) else { return }
            m!.watch.took(i, in: m!.f.trip)
            update(t)
        case nil: break
        }
    }

    // MARK: What there is to read

    private mutating func note(_ t: Double) {
        defer { leap = 0 }
        var x = Moment(t: t)
        (x.isOver, x.camera, x.vehicle) = (isOver || m == nil, leap, tracker.ride?.id)
        (x.dot, x.fix) = (ReplayApp.place(tracker, t) ?? place(t), fix?.coordinate)
        if let fix { (x.accuracy, x.fixAge) = (fix.accuracy, t - fix.time / 1000) }
        if !x.isOver, let f = m?.f, let g = f.guidance(now: t) {
            let now = TripNow(f, ReplayApp.card(g, f, reminders, now: t), now: t)
            (x.title, x.action, x.isEstimated, x.metres, x.hurry) = (
                g.title,
                g.action,
                g.kind == .estimated,
                g.metres,
                g.hurry?.text
            )
            (x.step, x.leavesAt) = (g.step, g.leavesAt)
            let n = g.step
                .flatMap { f.trip.steps.indices.contains($0) ? f.trip.steps[$0].ride ?? f.trip.steps[$0].nextRide : nil
                }
            x.ride = n.flatMap { f.trip.rides[$0].legs.first }.map { "\($0.tripID)|\($0.serviceDate)" }
            x.detail = g.details.joined(separator: " · ")
            x.card = [now.verb, now.place, now.sign].compactMap(\.self).joined(separator: " ")
            x.isInStation = f.track.map { f.isStationMatched($0.i, now: t) } == true
        }
        moments.append(x)
    }
}

private extension WalkAsk {
    func answered(by answer: (WalkAsk) -> Traveller.Answer, _ m: inout Traveller) {
        m.give(self, answer(self))
    }
}

extension TripReplay {
    /// The timeline: a line where something to read, the vehicle or a notice is another one, and every `every` seconds.
    func timeline(from: Double, every: Double = 10) -> [String] {
        var out: [String] = [], last: Moment?, told = -Double.infinity, n = 0
        let rung = notices.sorted { $0.t < $1.t }
        func m(_ x: Double?) -> String {
            x.map { $0.isFinite ? "\(Int($0.rounded()))" : "-" } ?? "-"
        }
        for x in moments {
            while n < rung.count, rung[n].t <= x.t {
                out
                    .append(
                        "\(m(rung[n].t - from)) s | NOTICE \(rung[n].title)\(rung[n].isSeen ? "" : " (felt only, not shown)")"
                    )
                n += 1
            }
            let isNew = last
                .map {
                    $0.title != x.title || $0.vehicle != x.vehicle || ($0.hurry == nil) != (x.hurry == nil) || $0
                        .isOver != x.isOver
                } ?? true
            defer { last = x }
            guard isNew || x.camera > 30 || x.t - told >= every else { continue }
            told = x.t
            out
                .append(
                    "\(m(x.t - from)) s | \(x.isOver ? "(not followed)" : x.title) | \(x.detail) | \(x.hurry ?? "-") | card: \(x.card) | dot \(m(x.off)) m off a fix of \(m(x.accuracy)) m, \(m(x.fixAge)) s old | in \(x.vehicle ?? "none") | camera \(m(x.camera)) m"
                )
        }
        return out
    }
}
