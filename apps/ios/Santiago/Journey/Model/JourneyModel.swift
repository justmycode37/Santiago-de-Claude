import CoreLocation
import Foundation
import SwiftProtobuf

// A journey as the app shows it (`Journey` of apps/web/src/engine-journey.ts): the engine's journey with its legs laid out as
// the trip is shown, which the shared rules say. Rides you stay seated on while the vehicle goes on as another trip are
// one ride; a change at the very same boarding point has no walk. Times are Unix seconds, as the engine sends them.

nonisolated extension Kante_V1_Leg {
    var rideLeg: Kante_V1_RideLeg? { if case .ride(let r)? = kind { return r } else { return nil } }
    var walkLeg: Kante_V1_Walk? { if case .walk(let w)? = kind { return w } else { return nil } }
}

nonisolated extension Kante_V1_RideLeg {
    /// Every call of the leg, boarding and getting off included.
    var calls: [Kante_V1_StopCall] { [from] + intermediate + [to] }

    /// How a ride is named wherever it is kept or shared (docs/shared-trips.md), also after a new timetable: "station|planned departure|station|line".
    var key: String {
        let name = (line.name.isEmpty ? line.category : line.name).filter { !$0.isWhitespace && $0 != "|" }
        return "\(from.quay.stationID)|\(from.aimedDep)|\(to.quay.stationID)|\(name)"
    }

    /// The very vehicle, wherever one gets on: only for while it runs, the next timetable numbers it anew.
    var vehicle: String { "\(tripID)@\(serviceDate)" }
}

nonisolated extension Kante_V1_StopCall {
    /// The expected arrival / departure, nil where the call has none.
    var expectedArr: UInt32? { hasArr ? arr : nil }
    var expectedDep: UInt32? { hasDep ? dep : nil }
    var timetabledArr: UInt32? { hasAimedArr ? aimedArr : nil }
    var timetabledDep: UInt32? { hasAimedDep ? aimedDep : nil }

    /// The station's name.
    var stopName: String { quay.stationName }

    /// The station's UIC number ("8507000") as SBB and the 3D models know it; else the engine's own id.
    var uic: String { Station.uic(of: quay) ?? quay.stationID }

    /// Minutes late, as the two times are shown (the planned one and these make the expected one; 0 without a forecast beside the timetable's): an extra journey's live time with no timetable
    /// time to be late against is not one.
    func lateMinutes(arrival: Bool) -> Int {
        let expected = arrival ? expectedArr : expectedDep, aimed = arrival ? timetabledArr : timetabledDep
        guard live, let expected, let aimed else { return 0 }
        return OutsideClock.delay(expected, aimed)
    }

    /// The platform or stop edge, as the engine names it: "7", "H"; nil where it only knows the stop.
    var edgeLabel: String? { hasExactEdge && !quay.label.isEmpty ? quay.label : nil }
    var hasExactEdge: Bool { quay.precision == .edge || (quay.precision == .edgeAtStation && !quay.label.isEmpty) }
}

/// One ride: the engine's legs you ride (more than one where you stay seated while the vehicle goes on as another
/// trip; it is shown under the line you board), and every stop it stops at.
nonisolated struct JourneyRide: Sendable {
    var legs: [Kante_V1_RideLeg]
    var line: ShownLine
    var headsign: String
    /// The calls at every stop it stops at, where you board and get off included (stops it skips today are left
    /// out). Where the trip changes there is one, with the arrival of the trip before and the departure of the next.
    var stops: [Kante_V1_StopCall]
    /// Per leg, what was heard of its trip.
    private(set) var live: [RideLive]
    /// The place of its first leg among the journey's, and what the engine says of it; nil: nothing yet.
    private(set) var leg = 0
    private(set) var said: Kante_V1_SaidRide?
    /// The legs where the vehicle goes on as another line or to another place while you stay on board.
    private(set) var turns: [Int] = []

    var from: Kante_V1_StopCall { stops[0] }
    var to: Kante_V1_StopCall { stops[stops.count - 1] }
    var intermediate: ArraySlice<Kante_V1_StopCall> { stops.dropFirst().dropLast() }
    /// By what was heard last, however long ago: a cancellation stays until a newer answer says otherwise, also the one it was planned with.
    var cancelled: Bool { said?.cancelled ?? false }
    var headwayS: UInt32? { legs.compactMap { $0.hasHeadwayS && $0.headwayS > 0 ? $0.headwayS : nil }.first }
    var mode: Kante_V1_Mode { legs[0].line.mode }

    /// - Parameter part: what the rules say of it in `journey`
    init(legs: [Kante_V1_RideLeg], part: FollowWire.ShownPart? = nil, of journey: Kante_V1_Journey? = nil) {
        self.legs = legs
        line = ShownLine(legs[0].line, to: legs[0].headsign)
        headsign = legs[0].headsign
        stops = legs.dropLast().flatMap { $0.calls.dropLast() } + legs[legs.count - 1].calls
        live = legs.map { leg in
            journey?.known.heard.first { $0.trip.tripID == leg.tripID && $0.trip.serviceDate == leg.serviceDate }
                .map(RideLive.init) ?? RideLive()
        }
        guard let part else { return }
        (leg, turns) = (part.first, part.turns)
        said = journey?.said.rides.first { $0.firstLeg == part.first }
    }

    /// Which of the stops is the call `seq` of leg `n`.
    func stop(_ n: Int, _ seq: UInt32) -> Int? {
        legs[n].calls.firstIndex { $0.seq == seq }.map { k in legs[..<n].reduce(k) { $0 + $1.calls.count - 1 } }
    }

    /// Where the ride stops at its stop `k`: the point, and the platform edge where it is known.
    func platform(at k: Int) -> PlatformPoint {
        let q = stops[k].quay
        return PlatformPoint(coordinate: q.pos.coordinate, quay: q.id, edge: stops[k].hasExactEdge
            ? .init(ref: q.label, level: q.hasLevel ? Double(q.level) : nil, side: q.hasSide ? q.side.text : "") : nil,
            travel: k == 0 && legs[0].hasBearing ? Double(legs[0].bearing) : nil)
    }
}

/// What was heard last of a trip.
nonisolated struct RideLive: Sendable {
    /// As the engine told it. The times that hold now are in the ride's stops: the place of the vehicle they are in may know better.
    var trip: Kante_V1_Trip?
    /// When it came.
    var at: Date = .distantPast
    /// How long an answer counts as today's truth, seconds.
    static let freshS = 100.0

    init() {}
    init(_ heard: Kante_V1_Journey.Heard) {
        trip = heard.trip.calls.isEmpty ? nil : heard.trip
        if heard.at > 0 { at = Date(timeIntervalSince1970: heard.at) }
    }

    func fresh(now: Date) -> Kante_V1_Trip? {
        now.timeIntervalSince(at) <= Self.freshS ? trip : nil
    }
}

/// The point a ride is boarded or left at, and its platform edge where the engine knows it.
nonisolated struct PlatformPoint: Sendable {
    struct Edge: Hashable, Sendable { var ref: String; var level: Double?; var side: String }
    var coordinate: CLLocationCoordinate2D
    var quay: String
    var edge: Edge?
    /// The direction the vehicle leaves in, degrees.
    var travel: Double?
    var level: Double { edge?.level ?? 0 }
}

nonisolated extension CLLocationCoordinate2D {
    func isSame(as o: CLLocationCoordinate2D) -> Bool {
        latitude == o.latitude && longitude == o.longitude
    }
}

nonisolated enum JourneyPart: Sendable {
    case ride(JourneyRide)
    case walk(Kante_V1_Walk)

    var ride: JourneyRide? { if case .ride(let r) = self { return r } else { return nil } }
    var walk: Kante_V1_Walk? { if case .walk(let w) = self { return w } else { return nil } }
}

nonisolated struct Journey: Identifiable, Sendable {
    /// The engine's journey, its rides as they run now.
    private(set) var api: Kante_V1_Journey
    /// All of it in the engine's words, as the rules keep it (docs/shared-logic.md#a-journey-and-its-live-times): handed back to them as it is.
    private(set) var words: String
    /// Its legs as the trip is shown, in order.
    private(set) var parts: [JourneyPart] = []
    /// The first leg of each.
    private var firstLegs: [Int] = []
    /// When it arrives as timetabled (a later live arrival is the rides'): the last ride's arrival plus the walk after
    /// it, to the nearest minute.
    private(set) var timetabledArrival: UInt32
    /// Seconds waited before a walk after the last ride (an entrance that opens later), by the walk's place in `parts`.
    private(set) var waits: [Int: Int] = [:]
    /// Planned without the via: it was too close to the start or the destination.
    var viaLeftOut = false
    /// The parts that have had another walk than the engine's since, a station's own say (`setWalk`).
    private(set) var newWalks: Set<Int> = []
    /// How long it keeps the traveller outside ("Less outside"); nil: nobody has worked it out.
    var outside: Outside? { api.hasOutside ? Outside(api.outside) : nil }

    var id: String { api.id }
    var dep: UInt32 { api.dep }
    var arr: UInt32 { api.arr }
    var departure: Date { Date(kante: api.dep) }
    var arrival: Date { Date(kante: api.arr) }
    var durationS: Int { Int(api.durationS) }
    var transfers: Int { Int(api.transfers) }
    var alerts: [Kante_V1_JourneyAlert] { api.alerts }
    var rides: [JourneyRide] { parts.compactMap(\.ride) }
    var walks: [Kante_V1_Walk] { parts.compactMap(\.walk) }
    /// On foot all the way.
    var isWalkOnly: Bool { rides.isEmpty }
    var cancelled: Bool { rides.contains { $0.cancelled } }

    init(_ api: Kante_V1_Journey) {
        (self.api, words, timetabledArrival) = (api, api.words, api.arr)
        if let shown = TimelineWire.open(.init(journey: words)).map(FollowWire.Shown.init) {
            show(shown)
            if parts.isEmpty { lay(shown) }
        }
    }
    /// One that was kept. nil: nobody can read it.
    init?(words: String) {
        guard let shown = TimelineWire.open(.init(journey: words)).map(FollowWire.Shown.init),
              let api = Kante_V1_Journey(words: shown.journey ?? words) else { return nil }
        (self.api, self.words, timetabledArrival) = (api, shown.journey ?? words, api.arr)
        lay(shown)
    }
    /// It is as the rules show it now.
    mutating func show(_ now: FollowWire.Shown) {
        guard let words = now.journey, words != self.words, let api = Kante_V1_Journey(words: words) else { return }
        (self.api, self.words) = (api, words)
        lay(now)
    }
    private mutating func lay(_ now: FollowWire.Shown) {
        timetabledArrival = UInt32(clamping: Int(now.arrival))
        let was = parts
        (parts, firstLegs, waits) = ([], [], [:])
        for (i, part) in now.parts.enumerated() {
            if let w = api.legs[part.first].walkLeg {
                if part.waitS > 0 { waits[i] = Int(part.waitS) }
                parts.append(newWalks.contains(i) ? was[i] : .walk(w))
            } else {
                let legs = api.legs[part.first ... part.last].compactMap(\.rideLeg)
                parts.append(.ride(JourneyRide(legs: legs, part: part, of: api)))
            }
            firstLegs.append(part.first)
        }
    }
    /// Its legs as they were planned, or as the vehicle runs that they have taken instead.
    var planned: [Kante_V1_Leg] { api.hasKnown && api.known.hasPlan ? api.known.plan.legs : api.legs }
    /// When something was heard of it last.
    var heardAt: Double { api.known.heard.map(\.at).max() ?? 0 }
    /// Another way for one of its walks.
    mutating func setWalk(_ w: Kante_V1_Walk, part p: Int) {
        guard parts.indices.contains(p), let old = parts[p].walk, old != w else { return }
        newWalks.insert(p)
        parts[p] = .walk(w)
    }
    /// The part that leg `n` of the engine's journey is in.
    func part(ofLeg n: Int) -> Int? {
        firstLegs.lastIndex { $0 <= n }
    }

    /// The rides it makes, by their names ("" with none).
    var ridesKey: String { planned.compactMap(\.rideLeg?.key).joined(separator: " ") }

    /// The walks the journey makes that are longer than the maximum walk of Settings (to the first stop: access, from
    /// the last: egress).
    var longWalks: Set<Kante_V1_WalkKind> {
        Set(api.alerts.filter { $0.kind == .longWalk && $0.hasLeg && Int($0.leg) < api.legs.count }
            .compactMap { api.legs[Int($0.leg)].walkLeg?.kind })
    }
    /// Of these walks only: there may be several to and from a via, and each is long or not by itself.
    func longWalks(_ walks: [Kante_V1_Walk]) -> Set<Kante_V1_WalkKind> {
        Set(api.alerts.lazy.filter { $0.kind == .longWalk && $0.hasLeg && Int($0.leg) < api.legs.count }
            .compactMap { a in
                guard let w = api.legs[Int(a.leg)].walkLeg,
                      (w.kind != .toVia && w.kind != .fromVia) || walks.contains(where: { $0.dep == w.dep })
                else { return nil }
                return w.kind
            })
    }

    /// The first time of the journey as a headline: "14:05 – 15:10 · IC 8 → Tram 6".
    var headline: String {
        let lines = rides.map { $0.line.label }.joined(separator: " → ")
        return "\(SwissTime.clock(dep)) – \(SwissTime.clock(timetabledArrival)) · \(lines.isEmpty ? String(localized: "On foot") : lines)"
    }
}

nonisolated extension FollowWire.Shown {
    init(_ s: TimelineWire.Shown) {
        self.init(arrival: s.arrival, journey: s.journey, parts: s.parts.map {
            .init(first: $0.first, last: $0.last, turns: $0.turns, waitS: $0.waitS)
        })
    }
}

nonisolated extension SwiftProtobuf.Message {
    /// It in the words that the rules read it by.
    var words: String { (try? serializedData())?.base64EncodedString() ?? "" }
    init?(words: String) {
        guard let data = Data(base64Encoded: words), let it = try? Self(serializedBytes: data) else { return nil }
        self = it
    }
}
