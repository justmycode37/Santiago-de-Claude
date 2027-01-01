import CoreLocation
import Foundation

/// Every tracker (including concurrent replays) owns exactly one Rust session.
nonisolated final class OwnSession: Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var next: UInt32 = 0
    let id = lock.withLock { next &+= 1; return next }

    /// The pieces of the way as they are drawn. Each frame asks for one, with all its line: they are kept until Rust has laid the way anew.
    struct Piece {
        var start: Double, length: Double, hop: VehicleHop, before: VehicleHop?
        /// (the first and the last one also have what lies beyond them)
        func has(_ s: Double) -> Bool {
            (s > start || before == nil) && (s <= start + length || !hop.goesOn)
        }
    }
    private struct Drawn {
        var pieces: [Piece] = [], revision: UInt32 = 0
        /// The ways of the ride as the app has told of them, by their text.
        var ways: [String: HopWayData] = [:]
        var surveys = OwnWire.Surveys()
    }
    private let access = NSLock()
    nonisolated(unsafe) private var drawn = Drawn()

    /// - Parameter t: on the tracker's own clock (`OwnClock`), as are all times in the app and in a recording: Rust takes them as they are. A fix or a step that comes late keeps the time it was measured at.
    func ask(_ op: OwnWire.Op, _ t: Double, _ fill: (inout OwnWire.Track) -> Void = { _ in }) -> OwnWire.Reply? {
        var input = OwnWire.Track(engine: t, op: op, tracker: id)
        fill(&input)
        guard let reply = OwnWire.track(input) else { return nil }
        access.withLock {
            if drawn.revision != reply.revision { (drawn.pieces, drawn.revision) = ([], reply.revision) }
        }
        return reply
    }
    /// Those around, as Rust is told of them.
    func wire(_ near: [OwnTracker.Near]) -> [OwnWire.Near] {
        access.withLock {
            drawn.surveys.turn()
            return near.map {
                .init(hop: OwnWire.hop($0.hop, &drawn.surveys), id: $0.id, isLive: $0.isLive, length: $0.length,
                      likely: $0.hop.likely)
            }
        }
    }
    /// - Parameter isNew: of another ride than those before
    func keep(_ hops: [VehicleHop], isNew: Bool = false) {
        access.withLock {
            if isNew { drawn.ways = [:] }
            drawn.pieces = []
            for w in hops.flatMap({ [$0.way, $0.behind, $0.onward?.way] }) {
                if let w, let text = w.path?.text { drawn.ways[text] = w }
            }
        }
    }
    func piece(at s: Double) -> (piece: Piece, share: Double)? {
        let (known, ways) = access.withLock { (drawn.pieces.first { $0.has(s) }, drawn.ways) }
        if let p = known { return (p, (s - p.start) / p.length) }
        guard let x = OwnWire.geometry(.init(metres: s, piece: true, tracker: id)), let hop = x.hop else { return nil }
        let p = Piece(start: x.start, length: x.length, hop: hop.vehicle(ways), before: x.before?.vehicle(ways))
        access.withLock { drawn.pieces.append(p) }
        return (p, x.share)
    }

    deinit { _ = ask(.forget, 0) }
}

/// Adapts the app's map and recording types to the same tracker used by the other clients.
/// All times here are engine seconds, including in recordings.
nonisolated struct OwnTracker: Sendable {
    struct Near: Sendable {
        var id: String, hop: VehicleHop, length: Double, isLive = true
        var bounds: OwnWire.Bounds {
            .init(from: VehicleBodies.point(hop.from), id: id, to: VehicleBodies.point(hop.to))
        }
    }
    struct Plan: Sendable {
        var id: String, hops: [VehicleHop], length: Double, isLive = true
        var follows: String?
        var isSure = false
        var from: Int?, to: Int?
        var mode: Kante_V1_Mode { hops.first?.mode ?? .unspecified }
        var wire: OwnWire.Plan {
            .init(follows: follows, from: from, hops: hops.map { OwnWire.hop($0) }, id: id,
                  isLive: isLive, isSure: isSure, length: length, to: to)
        }
    }
    struct GotOff: Sendable {
        var id: String, seq: Int, t: Double
        var place: CLLocationCoordinate2D?, sigma: Double
    }

    private let session = OwnSession()
    /// Under which the rules know it, for those of the followed journey.
    var number: UInt32 { session.id }
    private var state: OwnWire.Reply?
    /// Those around as they were told of last: one of them may turn out to be theirs.
    private var around: [Near] = []
    private(set) var plan: Plan?
    var ride: OwnRide? {
        guard let state, state.id != nil else { return nil }
        return OwnRide(way: .init(session: session), state: state)
    }
    var out: OwnRide.Out? { state?.out }
    var trial: Bool? { state?.isTrial == true ? true : nil }
    var isLooking: Bool { state?.isLooking ?? true }
    var gotOff: GotOff? {
        state?.gotOff.map { .init(id: $0.id, seq: $0.seq, t: $0.t,
                                  place: $0.at.map(VehicleBodies.coordinate), sigma: $0.sigma) }
    }
    var gotOffEarly: OwnWire.GotOffEarly? { state?.gotOffEarly }

    /// (a question that cannot be asked, as with a place that is no number, changes nothing)
    private mutating func heard(_ reply: OwnWire.Reply?) {
        guard let reply else { return }
        if let id = reply.id, id != state?.id { session.keep(told(of: id), isNew: true) }
        state = reply
    }
    private func told(of id: String) -> [VehicleHop] {
        around.filter { $0.id == id }.map(\.hop) + (plan?.id == id ? plan?.hops ?? [] : [])
    }
    private func status(_ now: Double) -> OwnWire.Reply? {
        state?.now == now ? state : session.ask(.status, now)
    }
    func isGoing(at now: Double) -> Bool {
        status(now)?.isGoing == true
    }
    func wantsGps(at now: Double) -> Bool {
        status(now)?.wantsGps == true
    }
    func isUnderWay(at now: Double) -> Bool {
        status(now)?.isUnderWay == true
    }
    func isAboard(at now: Double) -> Bool {
        status(now)?.isAboard == true
    }
    func isNearExit(at now: Double) -> Bool {
        status(now)?.isNearExit == true
    }
    func stands(at now: Double) -> (id: String, seq: Int)? {
        guard let s = status(now), let id = s.id, let n = s.stands else { return nil }
        return (id, n)
    }
    func nearby(_ all: [Near], recording: Bool) -> [Near] {
        let query = OwnWire.Nearby(record: recording, tracker: session.id, vehicles: all.map(\.bounds))
        return (OwnWire.nearby(query) ?? []).map { all[$0] }
    }
    func looksAt(_ v: Near) -> Bool {
        !nearby([v], recording: true).isEmpty
    }
    mutating func know(_ all: [Near], at now: Double) {
        around = nearby(all, recording: false)
        let near = session.wire(around)
        heard(session.ask(.know, now) { $0.near = near })
        if let id = state?.id { session.keep(told(of: id)) }
    }
    mutating func plan(_ p: Plan?) {
        plan = p
        heard(session.ask(.plan, state?.now ?? 0) { $0.plan = p?.wire })
        if let id = state?.id, id == p?.id { session.keep(told(of: id)) }
    }
    /// - Parameter stands: only of an old recording: where the middle of a vehicle was drawn that halts at a stop of its way. Else Rust works that out.
    mutating func take(
        _ fix: LiveFix,
        stands: ((String, Double) -> Double)? = nil,
        shown: (String) -> (seq: Int, share: Double)? = { _ in nil },
        dot: CLLocationCoordinate2D? = nil
    ) {
        let t = fix.time / 1000
        func positions(_ r: OwnRide?) -> [OwnWire.Stand]? {
            guard let r, let stands else { return nil }
            return r.way.stops.map { .init(at: stands(r.id, $0), stop: $0) }
        }
        let before = positions(ride)
        let reply = session.ask(.fix, t) {
            $0.fix = OwnWire.seen(fix)
            $0.dot = dot.map(VehicleBodies.point)
            $0.probe = true
            $0.stands = before
        }
        heard(reply)
        // Only the winner needs the map's answer. The same callback supplies
        // recording evidence in a replay without a map.
        if reply?.needsMap == true, let r = ride {
            let at = shown(r.id)
            heard(session.ask(.attach, t) { event in
                event.stands = positions(r)
                event.shown = at.map { [.init(id: r.id, seq: $0.seq, share: $0.share)] }
            })
        }
    }
    mutating func step(_ n: Int, up: Double? = nil, at t: Double) {
        heard(session.ask(.step, t) { $0.steps = UInt32(clamping: n); $0.up = up })
    }
    mutating func walks(at now: Double, steps: Int? = nil, isProven: Bool = false) -> Bool {
        let reply = session.ask(.walks, now) { $0.steps = steps.map { UInt32(clamping: $0) }; $0.isProven = isProven }
        heard(reply)
        return reply?.left == true
    }
    mutating func leave(_ t: Double, _ why: OwnRide.Out) {
        heard(session.ask(.leave, t) { $0.reason = why })
    }
    mutating func show(at t: Double) -> OwnRide.Now? {
        guard state?.id != nil else { return nil }
        heard(session.ask(.show, t))
        return ride.map { OwnRide.Now($0.state) }
    }
    func place(at _: Double, ahead: Double = 0) -> CLLocationCoordinate2D? {
        if ahead == 0, let dot = state?.dot { return VehicleBodies.coordinate(dot) }
        return session.ask(.place, state?.now ?? 0) { $0.ahead = ahead }?.dot.map(VehicleBodies.coordinate)
    }
    mutating func times(at t: Double, steady: Bool = false) -> [OwnRide.Times] {
        let reply = session.ask(steady ? .times : .rawTimes, t)
        heard(reply)
        return reply?.times.map(\.local) ?? []
    }
    func said(at t: Double) -> RideLog.Said {
        guard let s = session.ask(.said, t) else { return .init() }
        var said = RideLog.Said()
        (said.out, said.rival) = (s.out?.rawValue, s.rival)
        guard s.id != nil else { return said }
        (said.id, said.middle, said.speed, said.seat) = (s.id, s.middle, s.speed, s.seat)
        (said.isSeen, said.isSure, said.waits, said.doubt) = (s.isSeen, s.isSure, s.waits?.seq, s.doubt)
        said.times = s.times.map { [Double($0.seq), $0.arr] + ($0.dep.map { [$0] } ?? []) }
        return said
    }
    #if DEBUG
        var debugSaid: String { "rival \(state?.rival ?? "-") doubt \(state?.doubt ?? 0) looking \(isLooking)" }
    #endif
}
