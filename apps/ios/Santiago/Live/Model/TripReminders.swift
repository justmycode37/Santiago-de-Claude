import Foundation

// Rust decides when to book, move or withdraw departure notices. The host keeps journey data,
// supplies localized content and schedules notifications with iOS through ReminderCenter.

/// A local notification.
nonisolated struct TripNotice: Sendable, Equatable {
    /// `off`: the trip a time to leave is set for cannot be made. `home`: the last way home is near (`LastWayReminder`).
    enum Kind: String, Sendable { case leave, off, stop, change, missed, home }
    var id: String
    var kind: Kind
    var title: String
    var body: String
    /// Unix seconds, in the app's clock; nil: now.
    var at: Double?
}

nonisolated enum NoticeOrder: Sendable, Equatable { case book(TripNotice), cancel(String) }

nonisolated extension LiveWire.Memory: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.key == b.key && a.late == b.late && a.platform == b.platform && a.cancelled == b.cancelled && a.skip == b.skip
            && a.alert?.kind == b.alert?.kind && a.alert?.was == b.alert?.was
    }
}

nonisolated struct TripReminders: Sendable, Equatable {
    private struct Limits: Decodable, Sendable { let lead, snooze, move: Double }
    private static let limits: Limits = Rules.ask(.reminders, ["limits": [String: Int]()])!
    static var leaveLead: Double { limits.lead }
    static var snoozeS: Double { limits.snooze }
    static var moveS: Double { limits.move }
    static let againS = 300.0
    static let leaveID = "santiago.leave", offID = "santiago.off", snoozedID = "santiago.leave.snoozed",
               changeID = "santiago.change",
               missedID = "santiago.missed"

    struct Leave: Codable, Sendable, Equatable {
        var trip: String
        var at: Double
        var body: String
        /// The journey to be found again: the app may have been ended by the time the reminder comes.
        var journey: SharedJourney?
        /// Set because the journey is followed already, long before it starts; not by the traveller.
        var isAuto: Bool?
        /// "5 more minutes": `at` is when it comes again, whatever the live times do.
        var isSnoozed: Bool?
        /// A ride of it does not run, or leaves out their stop. It was said at once, and nothing is booked until it runs again.
        var trouble: RideTrouble?
        /// Which ride that is.
        var troubled: Int?
        /// When the first ride leaves: until then the trip can be made after all.
        var departs: Double?
        /// The journey as it was when this was set, for its live times: apart from the list and from what is open, which are on another trip soon.
        var kept: KeptJourney?

        /// What the rules need to know of it.
        struct Snapshot: Encodable {
            let at: Double
            let departs: Double?
            let same, auto, snoozed, off: Bool
        }
        func snapshot(same: Bool = false) -> Snapshot {
            .init(at: at, departs: departs, same: same, auto: isAuto == true,
                  snoozed: isSnoozed == true, off: trouble != nil)
        }
        struct Timing: Decodable {
            let comes, fire, ends: Double
            let moving, waiting, retain: Bool
        }
        func timing(now: Double) -> Timing {
            struct Query: Encodable { let leave: Snapshot; let now: Double }
            return Rules.ask(.reminders, ["timing": Query(leave: snapshot(), now: now)])!
        }
        var comes: Double { timing(now: 0).comes }
        var ends: Double { timing(now: 0).ends }
        /// It is for this trip.
        func isOf(_ t: JourneyTimeline) -> Bool {
            TripReminders.isTrip(trip, journey, t)
        }
        var destination: String { journey.map { JourneyEnd.shown($0.to.title) } ?? String(trip.prefix { $0 != "|" }) }
    }
    /// `isOff`: taken back, booked again should the ride want one again. `isSaid`: the app has buzzed on screen, the alarm is silent there.
    struct Stop: Codable, Sendable, Equatable {
        var at: Double
        var fire: Double
        var isOff = false
        var isSaid: Bool?
        /// When the vehicle leaves the stop before theirs: it does not come earlier.
        var departure: Double?
        var basis: Basis?
        /// When it came by the times alone, and the next fix had the stop far off still: it is told again once it is near, and by the times not sooner than `againS` after.
        var early: Double?
        /// It came with the stop near by a fix of then: that was it.
        var isRight: Bool?
        /// What the time is, where the app hears of no other once it is out of sight; nil: it is followed.
        enum Basis: String, Codable, Sendable { case planned, lastKnown }

    }
    private struct StopLook: Encodable {
        var key: String, at: Double, want: Bool, basis: Stop.Basis?, departure: Double
        var far: Bool, near: Bool, comesAt: Double?
    }
    private struct StopRequest: Encodable {
        var state: [String: Stop], looks: [StopLook], now: Double, isAnew: Bool
    }
    private struct StopReply: Decodable {
        struct Order: Decodable { var key: String, book: Bool }
        var state: [String: Stop], orders: [Order]
    }

    private(set) var leave: Leave?
    /// "5 more minutes" of a trip while a reminder for another one is set: it comes beside that one, and goes with its own trip.
    private(set) var snoozed: Leave?
    private(set) var stops: [String: Stop] = [:]
    /// Those at their stop itself that are booked, or have come (`getOff`).
    private(set) var offs: Set<String> = []
    private var toldOff: String?
    /// The rides as they were known last and what is said of them, for the shared rule.
    private var seen: [LiveWire.Memory]?
    private var missed: String?

    init(leave: Leave? = nil, snoozed: Leave? = nil, stops: [String: Stop] = [:], offs: Set<String> = []) {
        (
            self.leave,
            self.snoozed,
            self.stops,
            self.offs
        ) = (leave, snoozed, stops, offs)
    }

    // MARK: Time to leave

    static func leaveTime(_ t: JourneyTimeline) -> Double? {
        t.steps.first { $0.kind == .walk || $0.kind == .ride }?.t0
    }
    static func tripID(_ t: JourneyTimeline) -> String {
        struct Trip: Encodable { let destination: String, departure: Int, ride: [String]? }
        let trip = Trip(destination: t.destination, departure: Int(t.journey.dep),
                        ride: t.rides.first.map { [$0.legs[0].key, $0.from.stopName] })
        return Rules.ask(.reminders, ["tripId": trip])!
    }
    /// Whether `id`, a `tripID` of before, is that of `t`. (A destination called by the app's own words has another name in another language, and a pin
    /// another one once it is known what stands there, `namePins`: its journey has the present one.)
    static func isTrip(_ id: String?, _ journey: SharedJourney?, _ t: JourneyTimeline) -> Bool {
        guard let id else { return false }
        let own = tripID(t)
        return id == own ||
            (journey.map { JourneyEnd.shown($0.to.title) } == t.destination && id
                .hasSuffix(own.dropFirst(t.destination.count)))
    }

    func isLeaveSet(_ t: JourneyTimeline) -> Bool {
        isLeave(of: t) || isBeside(t)
    }
    /// The reminder that moves with the live times is this trip's.
    func isLeave(of t: JourneyTimeline) -> Bool {
        leave?.isOf(t) == true
    }
    /// It has not come yet, and moves with the live times. Once it has come it does not come again for a train that is later still (unlike "Get
    /// off"): they have left, and wait at the stop at worst. (Taken back for a ride that does not run it may come again until the train has left.)
    func isLeaveMoving(now: Double) -> Bool {
        leave?.timing(now: now).moving == true
    }
    private func isBeside(_ t: JourneyTimeline) -> Bool {
        snoozed?.isOf(t) == true
    }
    /// The one of the trip `id`, with the journey that is kept with it.
    func reminder(ofTrip id: String?) -> Leave? {
        [leave, snoozed].compactMap(\.self).first { $0.trip == id }
    }
    /// When the notifications to leave come, not when to leave: the app is awake for them.
    var alarms: [Double] { [leave, snoozed].compactMap { $0?.comes } }
    /// What the traveller has asked for and has not come yet, to be seen and taken back also once the trip's page is closed.
    func waiting(now: Double) -> [Leave] {
        [leave, snoozed].compactMap(\.self)
            .filter { $0.timing(now: now).waiting }.sorted { $0.comes < $1.comes }
    }
    /// Whether the bell is worth showing: for a trip that can be made, or to take back one that is set.
    func offersLeave(_ t: JourneyTimeline, now: Double) -> Bool {
        var query = request(.offer, for: t, now: now)
        query.blocked = t.rides.contains { $0.trouble() != nil } || t.isBroken(now: now)
        return query.decision.offer
    }
    static func leaveNotice(_ t: JourneyTimeline, now: Double) -> TripNotice? {
        guard let at = leaveTime(t) else { return nil }
        let fire = Leave(trip: "", at: at, body: "").timing(now: now).fire
        return leaveNotice(t, at: at, fire: fire)
    }
    private static func leaveNotice(_ t: JourneyTimeline, at: Double, fire: Double?) -> TripNotice {
        guard let r = t.rides.first else {
            return .init(id: leaveID, kind: .leave, title: String(localized: "Time to leave"),
                         body: t.destination
                             .isEmpty ? String(localized: "Walk to your destination") :
                             String(localized: "Walk to \(t.destination)"), at: fire)
        }
        let line = r.line.label, time = Guidance.clock(t.steps.first { $0.kind == .ride }?.t0 ?? at),
            stop = r.from.stopName
        return t.steps[0].kind == .walk
            ? .init(
                id: leaveID,
                kind: .leave,
                title: String(localized: "Time to leave"),
                body: String(localized: "Leave now for the \(line) at \(time) from \(stop)"),
                at: fire
            )
            : .init(
                id: leaveID,
                kind: .leave,
                title: String(localized: "Your ride leaves soon"),
                body: String(localized: "The \(line) at \(time) from \(stop)"),
                at: fire
            )
    }

    /// What is wrong with a ride of the trip, and the notice of it: it comes at once, while there is time for another way.
    static func offNotice(_ t: JourneyTimeline) -> (ride: Int, trouble: RideTrouble, notice: TripNotice)? {
        for st in t.steps {
            guard let n = st.ride, case let r = t.rides[n], let what = r.trouble() else { continue }
            return (
                n,
                what,
                .init(
                    id: offID,
                    kind: .off,
                    title: title(what),
                    body: troubled(r, what, at: st.t0.map { Guidance.clock($0) } ?? ""),
                    at: nil
                )
            )
        }
        return nil
    }

    /// They were told that the trip cannot be made, and it can: said where it is too late for the time to leave to say so.
    private static func onNotice(_ t: JourneyTimeline, _ n: Int, _ was: RideTrouble) -> TripNotice {
        let r = t.rides[n], line = r.line.label, stop = r.from.stopName,
            time = Guidance.clock(t.steps.first { $0.ride == n }?.t0 ?? 0)
        return .init(id: offID, kind: .off,
                     title: String(localized: "Your journey works after all"),
                     body: was == .cancelled ?
                         String(localized: "The \(line) at \(time) from \(stop) is running after all.")
                         :
                         String(
                             localized: "The \(line) at \(time) from \(stop) stops at \((was == .from ? r.from : r.to).stopName) after all."
                         ),
                     at: nil)
    }

    private enum Event: String, Encodable { case offer, toggle, follow, sync, snooze, drop, started, stop }
    private struct Request: Encodable {
        let event: Event
        let now: Double
        let previous: Leave.Snapshot?
        let beside: Bool
        var at: Double?
        var wanted = false, live = false, followed = false, blocked = false
        var off = false, heard = false, changed = false

        var decision: Decision { Rules.ask(.reminders, ["departure": self])! }
    }
    private struct Decision: Decodable {
        enum Update: String, Decodable {
            case keep, book, auto, move, departs, suspend, snooze, snoozeBeside, late, unavailable
        }
        enum Order: String, Decodable { case cancel, cancelOff, cancelBeside, book, off, recovered }
        let offer, forget, clearBeside: Bool
        let update: Update
        let fire: Double?
        let orders: [Order]
    }

    private func request(_ event: Event, for t: JourneyTimeline, now: Double) -> Request {
        Request(event: event, now: now, previous: leave?.snapshot(same: isLeave(of: t)),
                beside: isBeside(t), at: Self.leaveTime(t))
    }

    mutating func toggleLeave(_ t: JourneyTimeline, journey: SharedJourney? = nil, now: Double) -> [NoticeOrder] {
        apply(request(.toggle, for: t, now: now), to: t, journey: journey)
    }
    /// What stands where a pin was set is known by now: the reminder goes on for the same trip, whichever name that has where it is on show, and
    /// nothing is booked again for it.
    mutating func namePins(_ named: (JourneyEnd) -> JourneyEnd) {
        func name(_ l: inout Leave) {
            guard let j = l.journey else { return }
            (l.journey!.from, l.journey!.to, l.journey!.via) = (named(j.from), named(j.to), j.via?.renamed(named))
            l.kept?.nameVias(named)
        }
        if leave != nil { name(&leave!) }
        if snoozed != nil { name(&snoozed!) }
    }
    /// A manually set alarm for another trip survives following this one.
    mutating func following(
        _ t: JourneyTimeline,
        journey: @autoclosure () -> SharedJourney?,
        isLive: Bool,
        wanted: Bool,
        now: Double
    ) -> [NoticeOrder] {
        var query = request(.follow, for: t, now: now)
        query.wanted = wanted
        query.live = isLive
        query.followed = true
        query.blocked = t.isBroken(now: now)
        return apply(query, to: t, journey: journey())
    }
    mutating func dropLeave(of t: JourneyTimeline) -> [NoticeOrder] {
        apply(request(.drop, for: t, now: 0))
    }
    mutating func dropLeave(ofTrip id: String) -> [NoticeOrder] {
        apply(Request(event: .drop, now: 0, previous: leave?.snapshot(same: leave?.trip == id),
                      beside: snoozed?.trip == id))
    }
    mutating func dropSnoozed(of t: JourneyTimeline) -> [NoticeOrder] {
        apply(request(.started, for: t, now: 0))
    }
    /// "5 more minutes" can be answered after a different journey has been booked.
    mutating func snooze(_ n: TripNotice, trip: String, journey: SharedJourney?, now: Double) -> TripNotice {
        let query = Request(event: .snooze, now: now, previous: leave?.snapshot(same: leave?.trip == trip),
                            beside: snoozed?.trip == trip)
        var n = n
        let decision = query.decision, fire = decision.fire!
        n.at = fire
        if decision.forget { leave = nil }
        if decision.clearBeside { snoozed = nil }
        if decision.update == .snoozeBeside {
            snoozed = Leave(trip: trip, at: fire, body: n.body, journey: journey, isSnoozed: true)
            n.id = Self.snoozedID
        } else {
            leave = Leave(trip: trip, at: fire, body: n.body, journey: journey ?? leave?.journey,
                          isAuto: leave?.isAuto, isSnoozed: true, kept: leave?.kept)
            n.id = Self.leaveID
        }
        return n
    }
    /// What of a trip matters to its reminder: another one is a reason for `syncLeave`.
    struct LeaveNews: Equatable {
        /// That it cannot be made, or the time to leave.
        private var notice: TripNotice?
        /// Which rides have been heard of. After a start they may come one by one: the notice reads the same once a ride that was off is known to run.
        private var heard: [Bool]

        init(_ t: JourneyTimeline) {
            notice = TripReminders.offNotice(t)?.notice ?? TripReminders.leaveNotice(t, now: 0)
            heard = t.rides.indices.map { t.hasHeard(ride: $0) }
        }
    }
    /// The live times of its trip have moved. A ride that is cancelled is said at once and once, in place of the time to leave; that is
    /// booked again should the ride run after all.
    /// - Parameter isFollowed: what is wrong is said by the trip's own page and notices (`changed`)
    mutating func syncLeave(_ t: JourneyTimeline, isFollowed: Bool = false, now: Double) -> [NoticeOrder] {
        var query = request(.sync, for: t, now: now)
        query.followed = isFollowed
        return apply(query, to: t)
    }

    func saysOff(_ t: JourneyTimeline, now: Double) -> Bool {
        var query = request(.sync, for: t, now: now)
        query.off = Self.offNotice(t) != nil
        return query.decision.orders.contains(.off)
    }

    /// Apply the returned changes to the existing Codable records. Only the host knows the
    /// journey payload, localized body and identifiers of the notifications to book or remove.
    private mutating func apply(_ input: Request, to t: JourneyTimeline? = nil,
                                journey: @autoclosure () -> SharedJourney? = nil) -> [NoticeOrder]
    {
        var query = input
        let was = leave, ride = was?.troubled ?? 0
        var notice = t.flatMap { trip in query.at.map { Self.leaveNotice(trip, at: $0, fire: nil) } }
        let off = t.flatMap(Self.offNotice)
        query.changed = notice?.body != was?.body
        query.off = off != nil
        query.heard = t?.hasHeard(ride: ride) == true
        let decision = query.decision
        if decision.forget { leave = nil }
        if decision.clearBeside { snoozed = nil }
        notice?.at = decision.fire
        if let t, let at = query.at, let n = notice {
            let departs = t.rides.first?.from.live(arrival: false)
            switch decision.update {
            case .book, .auto:
                leave = Leave(trip: Self.tripID(t), at: at, body: n.body, journey: journey(),
                              isAuto: decision.update == .auto ? true : nil, departs: departs,
                              kept: KeptJourney(t))
            case .departs, .suspend, .move:
                leave?.departs = departs ?? was?.departs
                if decision.update != .departs {
                    leave?.at = at
                    leave?.trouble = off?.trouble
                    leave?.troubled = off?.ride
                    if decision.update == .move { leave?.body = n.body }
                }
            default: break
            }
        }
        return decision.orders.map { order in
            switch order {
            case .cancel: return .cancel(Self.leaveID)
            case .cancelOff: return .cancel(Self.offID)
            case .cancelBeside: return .cancel(Self.snoozedID)
            case .book: return .book(notice!)
            case .off: return .book(off!.notice)
            case .recovered: return .book(Self.onNotice(t!, ride, was!.trouble!))
            }
        }
    }

    // MARK: Get off

    static let stopPrefix = "santiago.stop."
    private static func stopID(_ key: String) -> String {
        stopPrefix + key
    }
    /// The notifications for getting off that are this trip's.
    var stopIDs: Set<String> { Set(stops.filter { !$0.value.isOff }.keys.map(Self.stopID)) }
    static let offPrefix = "santiago.now.", stopPrefixes = [stopPrefix, offPrefix]
    static let offS = 8.0
    static func stopKey(_ r: JourneyRide) -> String {
        "\(r.legs[0].vehicle)>\(r.to.stopName)"
    }

    /// Books, moves and takes back the alarms for getting off, for the rides from the one they are on. `wanted`: a setting for it is on;
    /// `isAnew`: those to come are booked once more (in another language); `isBlind`: without a position the app hears nothing out of sight, and
    /// the alarm says what its time goes by.
    mutating func syncStops(_ f: TripFollower, wanted: Bool, isAnew: Bool = false, isBlind: Bool = false,
                            now: Double) -> [NoticeOrder]
    {
        guard let exits = f.trackingView(now: now)?.exits else { return [] }
        var rides = [String: JourneyRide]()
        let looks = exits.map { x -> StopLook in
            let r = f.ride(x.i), key = Self.stopKey(r)
            rides[key] = r
            let basis: Stop.Basis? = !isBlind ? nil : r.to.hasForecast(arrival: true) ? .lastKnown : .planned
            return .init(key: key, at: f.trip.steps[x.i].t1!, want: wanted && x.ahead, basis: basis,
                         departure: (x.departure ?? 0) / 1000, far: x.far, near: x.near,
                         comesAt: x.comesAt.map { $0 / 1000 })
        }
        let request = StopRequest(state: stops, looks: looks, now: now, isAnew: isAnew)
        guard let reply = Rules.ask(.tracking, ["stops": request], as: StopReply.self) else { return [] }
        stops = reply.state
        return reply.orders.map { order in
            let key = order.key
            guard order.book else { return .cancel(Self.stopID(key)) }
            let stop = stops[key]!
            return .book(Self.stopNotice(rides[key]!, key: key, arrives: stop.at, basis: stop.basis, at: stop.fire))
        }
    }
    /// The second notice of each ride, that they have to get off now: said by the vehicle's place, else booked for the time it is expected there, so that it comes although the
    /// app sleeps or was ended. The rules say when. What `syncStops` has booked for the way there is of no use any more then.
    mutating func getOff(_ alarms: [FollowWire.Alarm], _ f: TripFollower, now: Double) -> [NoticeOrder] {
        var out: [NoticeOrder] = alarms.compactMap { a in
            let id = Self.offPrefix + a.key
            guard a.kind != .off, let i = a.step else { offs.remove(id); return .cancel(id) }
            offs.insert(id)
            let r = f.ride(i)
            return .book(.init(
                id: id,
                kind: .stop,
                title: String(localized: "Get off now: \(r.to.stopName)"),
                body: String(localized: "The \(LiveNews.name(r.line)) is at your stop."),
                at: a.at.map { $0 / 1000 }
            ))
        }
        let told = f.view?.getOff.map { Self.stopKey(f.ride($0)) }
        if let told, told != toldOff, let s = stops[told], !s.isOff {
            if s.fire > now { stops[told]!.fire = now }
            out.append(.cancel(Self.stopID(told)))
        }
        toldOff = told
        return out
    }

    /// Whether they are to get off right now, for all that shows it: from the second its notice comes, and where nobody wants notices, as long before the arrival.
    static func isGetOff(_ f: TripFollower, _ g: Guidance, now: Double) -> Bool {
        guard g.action == .alight else { return false }
        if f.host.alight == true { return f.view?.getOff == g.step }
        return !g.beforeLastDeparture && g.arrivesAt.map { max($0, g.comesAt ?? $0) - now <= offS } == true
    }

    /// Their stop comes next, to be said on screen: by where they are, once it is near. Without a position the alarm says it; where the system
    /// lets no alarm come, the app does so itself, at the alarm's time.
    static func isNext(_ g: Guidance, hasAlarms: Bool, now: Double) -> Bool {
        (g.kind == .gps || !hasAlarms) && g.isSoonOff(now: now)
    }
    /// Their stop is the next by where they are, and near: said now, should the alarm not have come yet. (Without a stop between, it is the
    /// next for the whole ride: the alarm stays as it is booked.)
    /// - Parameter isFelt: the app is on screen and buzzes itself
    mutating func alight(_ f: TripFollower, _ g: Guidance, isFelt: Bool = false, now: Double) -> [NoticeOrder] {
        guard g.kind == .gps, g.isSoonOff(now: now),
              let n = g.step.flatMap({ f.trip.steps[$0].ride }) else { return [] }
        let r = f.trip.rides[n], key = Self.stopKey(r)
        guard let s = stops[key], !s.isOff else { return [] }
        // (it came too early once: by the times alone not again so soon)
        if !g.isMeasured, let early = s.early, now - early < Self.againS { return [] }
        if isFelt { stops[key]!.isSaid = true }
        // (one that came long ago, by the times alone, was not it)
        guard s.fire > now || (g.isMeasured && s.isRight != true && now - s.fire >= Self.againS) else { return [] }
        (stops[key]!.fire, stops[key]!.isRight) = (now, g.isMeasured ? true : nil)
        return [.book(Self.stopNotice(r, key: key, arrives: s.at, basis: s.basis, at: nil))]
    }
    /// After a restart or a return from the background, a notification already due owns the alert.
    func alreadyTold(_ ride: JourneyRide, now: Double) -> Bool {
        guard let stop = stops[Self.stopKey(ride)], !stop.isOff else { return false }
        return stop.isSaid == true || stop.fire <= now
    }

    /// When it came, where no fix had the stop near then: by the times alone.
    func toldBlind(_ ride: JourneyRide) -> Double? {
        stops[Self.stopKey(ride)]
            .flatMap { $0.isRight == true ? nil : $0.fire }
    }

    /// Whether the alarm `id` is heard with the app on screen: as long as the app has not
    /// buzzed itself, for want of a position (in a tunnel) or because the buzz is switched off.
    func isHeardOnScreen(_ id: String) -> Bool {
        stops
            .contains { Self.stopID($0.key) == id && !$0.value.isOff && $0.value.isSaid != true }
    }
    /// An alarm for getting off is still to come.
    func hasStopAhead(now: Double) -> Bool {
        stops.values.contains { !$0.isOff && $0.fire > now }
    }
    private static func stopNotice(_ r: JourneyRide, key: String, arrives: Double, basis: Stop.Basis?,
                                   at: Double?) -> TripNotice
    {
        let stop = r.to.stopName, line = r.line.label, clock = Guidance.clock(arrives)
        let time = switch basis {
        case nil: clock
        case .planned: String(localized: "planned \(clock)")
        case .lastKnown: String(localized: "last known: \(clock)")
        }
        return .init(
            id: stopID(key),
            kind: .stop,
            title: String(localized: "Next stop: \(stop)"),
            body: String(localized: "Get off the \(line) at \(stop) (\(time))"),
            at: at
        )
    }

    // MARK: Changes on the way

    /// The app goes out of sight: what is on its screen is known.
    mutating func hidden(_ f: TripFollower, now: Double) {
        _ = news(f, isHidden: false, now: now)
        missed = Self.lost(f, now: now)?.key
    }
    /// It is on screen again.
    mutating func shown() -> [NoticeOrder] {
        for n in (seen ?? []).indices { seen![n].alert = nil }
        missed = nil
        return [.cancel(Self.changeID), .cancel(Self.missedID)]
    }

    private mutating func news(_ f: TripFollower, isHidden: Bool, now: Double) -> LiveWire.Changes? {
        let from = f.track.map { $0.off ? 0 : $0.i } ?? 0
        let rides = f.trip.rides.enumerated().map { n, r in
            var row = LiveNews.row(r, aboard: f.riding.contains(n))
            let i = f.step(ofRide: n), label = r.from.quay.label
            row.key = "\(r.legs[0].vehicle)|\(r.from.seq)"
            row.behind = i.map { $0 < from } ?? true
            row.dep = i.flatMap { f.trip.steps[$0].t0 }.map { $0 * 1000 }
            row.arr = i.flatMap { f.trip.steps[$0].t1 }.map { $0 * 1000 }
            row.platform = label.isEmpty ? nil : label
            return row
        }
        let out = LiveWire.news(.init(now: now * 1000, rides: rides, state: seen, unseen: isHidden))
        seen = out?.state
        return out
    }

    /// New live times: one notification for all that has changed since the app was last seen, taken back when it is undone. The shared rule says what is open.
    mutating func changed(_ f: TripFollower, isHidden: Bool, wanted: Bool, now: Double) -> [NoticeOrder] {
        let changes = news(f, isHidden: isHidden, now: now)
        var out: [NoticeOrder] = []
        if isHidden, wanted, let lost = Self.lost(f, now: now), lost.key != missed {
            missed = lost.key
            out.append(.book(.init(id: Self.missedID, kind: .missed, title: lost.title, body: lost.body)))
        }
        guard wanted, let changes, changes.alerted || changes.withdrawn else { return out }
        guard !changes.alerts.isEmpty else { return out + [.cancel(Self.changeID)] }
        let all = changes.alerts.map { (alert: $0, trouble: Self.trouble($0.kind)) }
        let title = all.contains { $0.trouble == .cancelled } ? Self.title(.cancelled) : all
            .contains { $0.trouble != nil } ? Self.title(.from) : String(localized: "Platform changed")
        let texts = all.map { a, trouble in
            let r = f.trip.rides[a.ride], leaves = f.step(ofRide: a.ride).flatMap { f.trip.steps[$0].t0 }
            let time = Guidance.clock(leaves ?? now)
            return trouble.map { Self.troubled(r, $0, at: time) } ?? Self.moved(
                QuayText.Kind(r.line), LiveNews.name(r.line), time, r.from.stopName, a.platform ?? "", a.was ?? ""
            )
        }
        return out + [.book(.init(
            id: Self.changeID,
            kind: .change,
            title: title,
            body: texts.joined(separator: " ")
        ))]
    }

    private static func trouble(_ kind: LiveWire.Kind) -> RideTrouble? {
        switch kind {
        case .cancelled: .cancelled
        case .from: .from
        case .to: .to
        case .platform, .timing: nil
        }
    }

    static func title(_ what: RideTrouble) -> String {
        what == .cancelled ? String(localized: "Ride cancelled") :
            String(localized: "Stop skipped")
    }
    private static func troubled(_ r: JourneyRide, _ what: RideTrouble, at time: String) -> String {
        let line = LiveNews.name(r.line), stop = r.from.stopName
        return what == .cancelled ?
            String(localized: "The \(line) at \(time) from \(stop) is cancelled. Open the app for another way.")
            :
            String(
                localized: "The \(line) at \(time) from \(stop) no longer stops at \((what == .from ? r.from : r.to).stopName). Open the app for another way."
            )
    }
    private static func moved(
        _ kind: QuayText.Kind,
        _ line: String,
        _ time: String,
        _ stop: String,
        _ new: String,
        _ old: String
    ) -> String {
        switch kind {
        case .platform: String(
                localized: "The \(line) at \(time) from \(stop) leaves from Platform \(new), not \(old)."
            )
        case .pier: String(localized: "The \(line) at \(time) from \(stop) leaves from Pier \(new), not \(old).")
        case .bay: String(localized: "The \(line) at \(time) from \(stop) leaves from Bay \(new), not \(old).")
        }
    }

    /// A ride missed, or a change that no longer holds.
    private static func lost(_ f: TripFollower, now: Double) -> (key: String, title: String, body: String)? {
        guard let g = f.guidance(now: now), g.action == .missed || g.action == .noTime else { return nil }
        // (no badge stands beside it here)
        let line = g.line.map(LiveNews.name) ?? ""
        let details = g.action == .noTime ? [line, g.departureText].compactMap { $0 }.filter { !$0.isEmpty } : g.details
        return (
            g.key,
            g.action == .missed ? String(localized: "Missed \(line)?") : g.title,
            (details + [String(localized: "Open the app for another way.")]).joined(separator: " · ")
        )
    }

    /// The trip is over or no longer followed.
    mutating func stop() -> [NoticeOrder] {
        let ids = stops.filter { !$0.value.isOff }.map { NoticeOrder.cancel(Self.stopID($0.key)) }
        defer { (offs, toldOff) = ([], nil) }
        (stops, seen, missed) = ([:], nil, nil)
        let end = Request(event: .stop, now: 0, previous: leave?.snapshot(), beside: false)
        return ids + offs.sorted().map { .cancel($0) } + [.cancel(Self.changeID), .cancel(Self.missedID)] + apply(end)
    }
}
