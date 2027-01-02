// LOGIC_TEST
import CoreLocation
import Foundation
import UserNotifications
import XCTest
@testable import Santiago

/// Made-up streets and lines in metres about a point in Bern, and a traveller on them whose fixes and engine answers are played in.
nonisolated enum Town {
    static let origin = CLLocationCoordinate2D(latitude: 46.9485, longitude: 7.4405)
    static let noon = Double(Fx.noon)
    static func at(_ east: Double, _ north: Double) -> CLLocationCoordinate2D {
        LiveGeo.offset(
            origin,
            east: east,
            north: north
        )
    }
    static func en(_ p: CLLocationCoordinate2D) -> (e: Double, n: Double) {
        let q = LiveGeo.xy(p, from: origin)
        return (q.x, q.y)
    }
    static func en(_ c: Kante_V1_Coord) -> (e: Double, n: Double) {
        en(c.coordinate)
    }

    static func stop(
        _ seq: UInt32,
        _ id: String,
        _ name: String,
        _ p: CLLocationCoordinate2D,
        at t: Double,
        live: Bool = false,
        label: String = "",
        late: Double = 0
    ) -> Kante_V1_StopCall {
        Fx.call(
            seq,
            name,
            id: "st:\(id)",
            label: label,
            arr: UInt32(t + late),
            dep: UInt32(t + late),
            aimedArr: UInt32(t),
            aimedDep: UInt32(t),
            live: live,
            pos: p,
            quay: id
        )
    }
    /// Takes the time as the ride's end or start has it.
    static func ride(
        _ name: String,
        _ from: Kante_V1_StopCall,
        _ to: Kante_V1_StopCall,
        via: [Kante_V1_StopCall] = [],
        category: String = "B",
        mode: Kante_V1_Mode = .bus,
        path: [CLLocationCoordinate2D]? = nil,
        pathAt: [UInt32] = []
    ) -> Kante_V1_Leg {
        var a = from, b = to
        a.clearArr(); a.clearAimedArr(); b.clearDep(); b.clearAimedDep()
        var leg = Fx.ride(
            "trip-\(name)",
            line: Fx.line(name, category: category, mode: mode),
            headsign: b.quay.stationName,
            from: a,
            to: b,
            via: via
        )
        if let path { (leg.ride.path, leg.ride.pathAt) = (Polyline.encode(path), pathAt) }
        return leg
    }
    static func walk(
        _ kind: Kante_V1_WalkKind,
        _ pts: [CLLocationCoordinate2D],
        dep: Double,
        seconds: Double,
        from: Kante_V1_StopCall? = nil,
        to: Kante_V1_StopCall? = nil,
        approxStart: Int? = nil,
        approxEnd: Int? = nil,
        approximate: Bool = false
    ) -> Kante_V1_Leg {
        var leg = Fx.walk(
            kind,
            dep: UInt32(dep),
            arr: UInt32(dep + seconds),
            metres: UInt32(LiveGeo.lengthKm(pts) * 1000),
            geometry: Polyline.encode(pts),
            from: pts[0],
            to: pts[pts.count - 1],
            approximate: approximate
        )
        if let from { leg.walk.from.quay = from.quay }
        if let to { leg.walk.to.quay = to.quay }
        if let approxStart { leg.walk.approxStart = UInt32(approxStart) }
        if let approxEnd { leg.walk.approxEnd = UInt32(approxEnd) }
        return leg
    }

    /// The engine's streets: along the one 60 m to the north, from 60 m east on.
    static func way(_ r: Kante_V1_WalkRequest, approxStart: Int? = nil) -> Kante_V1_Walk {
        let from = r.from.pos.coordinate, to = r.to.pos.coordinate, f = en(from), t = en(to)
        var g = [from, at(max(f.e, 60), 60), at(t.e, 60), to]
        if abs(t.n - 60) < 0.01 { g.removeLast() }
        var w = walk(
            .direct,
            g,
            dep: Double(r.time),
            seconds: (LiveGeo.lengthKm(g) * 1000 / 1.3).rounded(),
            approxStart: approxStart
        ).walk
        w.from.pos = r.from.pos
        w.to.pos = r.to.pos
        return w
    }
}

/// A walk that was asked for: the rules' own question (nil: one routed again for its platform), and the engine's.
struct WalkAsk {
    var told: FollowWire.WalkAsk?
    var step: Int
    var request: Kante_V1_WalkRequest
}

/// A traveller on a trip, and the app that does as the rules say.
struct Traveller {
    enum Answer { case walk(Kante_V1_Walk), refused, down, none }
    struct Shown { var i = -1, km = 0.0, off = false, arrived = false, says: Guidance?, done = 0.0, share = 0.0
        var isOff: Bool { says?.action == .offRoute }
    }

    var f: TripFollower
    var watch = WalkWatch()
    var now: Double
    var asked: [(ask: WalkAsk, at: Double)] = []
    var answer: (WalkAsk) -> Answer = { .walk(Town.way($0.request)) }
    /// Of "Get off now", since they were taken last.
    private(set) var alarms: [FollowWire.Alarm] = []
    /// What the live times were asked for last.
    private(set) var hearing: FollowWire.Hear?

    init(
        _ legs: [Kante_V1_Leg],
        to name: String,
        pin: CLLocationCoordinate2D? = nil,
        via: JourneyVia? = nil,
        extraMin: Int = 0,
        elsewhere: Bool = false
    ) {
        // The traveller replays walking fixes through the same local rules as the phone.
        XCTAssertNoThrow(try RulesDoor.open())
        let t = JourneyTimeline(Journey(Fx.journey("j", legs)), destination: name, via: via, extraMin: extraMin)
        var options = TripFollower.Options(walkKmh: 4.68, extraMin: extraMin)
        options.plan.walkSpeed = 1.3
        f = TripFollower(t, options: options, destination: pin, startsElsewhere: elsewhere)
        now = Double(t.journey.dep)
        f.trip.lay(now: now)
    }

    var says: Guidance? { f.guidance(now: now) }
    var shown: Shown {
        let t = f.track
        return Shown(i: t?.i ?? -1, km: t?.km ?? 0, off: t?.off ?? false, arrived: t?.arrived ?? false, says: says,
                     done: ((t?.walkedKmIn ?? t?.kmIn) ?? 0) * 1000, share: f.share(now: now))
    }
    mutating func heed(_ reply: FollowWire.Reply?) {
        alarms += reply?.alarms ?? []
        if let ask = reply?.hear { hearing = ask }
        guard let told = reply?.walk, let request = f.walkRequest(told) else { return }
        let ask = WalkAsk(told: told, step: told.step, request: request)
        asked.append((ask, now))
        give(ask, answer(ask))
    }
    mutating func takeAlarms() -> [FollowWire.Alarm] {
        defer { alarms = [] }
        return alarms
    }
    mutating func takeHearing() -> FollowWire.Hear? {
        defer { hearing = nil }
        return hearing
    }
    mutating func give(_ ask: WalkAsk, _ a: Answer) {
        guard let told = ask.told else { return }
        switch a {
        case .walk(let w): heed(f.answered(told, walk: w, now: now))
        case .refused: heed(f.answered(told, walk: nil, refused: true, now: now))
        case .down: heed(f.answered(told, walk: nil, now: now))
        case .none: break
        }
    }
    @discardableResult
    mutating func fix(
        _ p: CLLocationCoordinate2D,
        _ when: Double,
        acc: Double = 10,
        speed: Double? = nil,
        course: Double? = nil
    ) -> Shown {
        now = when
        heed(f.tell(
            fixes: [LiveFix(coordinate: p, accuracy: acc, time: when * 1000, speed: speed, course: course)],
            now: when
        ))
        return shown
    }
    @discardableResult
    mutating func fix(
        _ e: Double,
        _ n: Double,
        _ when: Double,
        acc: Double = 10,
        speed: Double? = nil,
        course: Double? = nil
    ) -> Shown {
        fix(Town.at(e, n), when, acc: acc, speed: speed, course: course)
    }
    mutating func wait(until t: Double) {
        now = t; heed(f.tell(now: t))
    }

    /// The engine's answer for the trip of ride `n`, as `change` has it.
    mutating func live(
        _ n: Int = 0,
        state: Kante_V1_LiveState = .predicted,
        observed: UInt32? = nil,
        refines: Bool = true,
        _ change: (inout Kante_V1_Trip) -> Void = { _ in }
    ) {
        let leg = f.trip.rides[n].legs[0]
        var t = Kante_V1_Trip()
        (t.tripID, t.serviceDate, t.line) = (leg.tripID, leg.serviceDate, leg.line)
        t.calls = [leg.from] + leg.intermediate + [leg.to]
        t.liveInfo.state = state
        if let observed { (t.liveInfo.observedSeq, t.liveInfo.observedKind) = (observed, .dep) }
        change(&t)
        hear(t, ride: n)
        if refines { refineWalks() }
    }
    /// The engine has `trip` for ride `n`, and says what the journey is by it.
    mutating func hear(_ trip: Kante_V1_Trip, ride n: Int) {
        write(trip, ride: n)
        f.tell(now: now)
    }
    mutating func write(_ trip: Kante_V1_Trip, ride n: Int) {
        let journey = f.trip.journey.asked()
        f.took(
            SaidStandIn.refresh([journey], [trip]),
            to: .init(journey: journey, asks: [.init(ride: n, leg: 0, trip: trip.tripID, date: trip.serviceDate)]),
            at: now
        )
    }
    /// The stations' own ways for its walks have been found.
    @discardableResult
    mutating func take(_ ways: [(step: Int, ask: StationAsk, way: StationWay)],
                       prefs: (String?) -> StationRouter.Prefs) -> Set<Int>
    {
        let took = f.took(ways, prefs: prefs)
        f.tell(now: now)
        return took
    }
    /// Asks again for the walks that a moved platform or another time makes different.
    mutating func refineWalks() {
        let before = f.trip, due = watch.due(before)
        for i in due {
            guard let request = before.walkRequest(i, options: f.options.plan, now: now) else { continue }
            asked.append((WalkAsk(step: i, request: request), now))
            f.trip.answer(i, Town.way(request), asked: before)
        }
        if !due.isEmpty { f.tell(now: now) }
    }
}

/// The phone in the pocket, as `TrackingStore.update` goes round every second: which alarms for getting off are booked, which ring, and which are taken back in time. What is booked
/// at a moment is what still rings if iOS ends the app then.
struct Pocket {
    var rules = TripReminders(), feel = TripFeel()
    private(set) var booked: [String: (stop: String, at: Double)] = [:]
    private(set) var rung: [(stop: String, at: Double)] = [], takenBack: [(stop: String, at: Double)] = []

    mutating func look(_ m: Traveller) {
        ring(until: m.now)
        run(rules.syncStops(m.f, wanted: true, now: m.now), now: m.now)
        let g = m.says
        if feel.look(g, buzz: true, isSeen: false, now: m.now).isAlight, let g { run(
            rules.alight(m.f, g, now: m.now),
            now: m.now
        ) }
    }
    /// The app is asleep or closed until `t`: iOS alone goes on.
    mutating func ring(until t: Double) {
        for (id, n) in booked.sorted(by: { $0.value.at < $1.value.at })
            where n.at <= t { rung.append(n); booked[id] = nil }
    }
    private mutating func run(_ orders: [NoticeOrder], now: Double) {
        for o in orders {
            switch o {
            case .book(let n):
                booked[n.id] = (n.title.replacingOccurrences(of: "Next stop: ", with: ""), n.at ?? now)
                ring(until: now)
            case .cancel(let id):
                if let was = booked.removeValue(forKey: id) { takenBack.append((was.stop, now)) }
            }
        }
    }
}

/// iOS's notifications: what is booked there, and what was asked of it.
final class FakeNotices: NoticeCenter {
    private(set) var attached = 0
    private(set) var pending: [String: UNNotificationRequest] = [:]
    weak var delegate: UNUserNotificationCenterDelegate?
    func attach(_ d: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) {
        (
            attached,
            delegate
        ) = (attached + 1, d)
    }
    var denied = false
    func isDenied() async -> Bool {
        denied
    }
    private(set) var buttons: [String] = []
    func name(_ categories: Set<UNNotificationCategory>) {
        buttons = categories.flatMap { $0.actions.map(\.title) }
    }
    /// The question is on the screen: until it is answered iOS keeps nothing.
    var isAsking = false
    func authorize() async -> Bool {
        while isAsking { try? await Task.sleep(for: .milliseconds(10)) }
        return !denied
    }
    func add(_ r: UNNotificationRequest) {
        guard !isAsking, !denied else { return }
        pending[r.identifier] = r
    }
    /// (iOS takes a moment)
    func book(_ r: UNNotificationRequest) async {
        try? await Task.sleep(for: .milliseconds(20)); add(r)
    }
    func remove(_ ids: [String]) {
        for id in ids { pending[id] = nil }
    }
    func pendingIDs() async -> [String] {
        Array(pending.keys)
    }
    var stops: [String] { pending.keys.filter { $0.hasPrefix(TripReminders.stopPrefix) } }
}

nonisolated extension JourneyTimeline {
    /// Walk `i` is the station's own way, as long as `walk` has it.
    mutating func goInside(_ i: Int, _ walk: Kante_V1_Walk? = nil) {
        var way = StepWay(walk ?? steps[i].walks.last, step: i, ends: steps[i].ends!)
        way.told.station = true
        add(way)
    }
}
