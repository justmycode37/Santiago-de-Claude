import CoreLocation
import Foundation

/// A vehicle as the map draws it. `Live/` makes them of the engine's answers; `hop` says where it is at any moment.
nonisolated struct MapVehicle: Identifiable, Sendable {
    /// `tripID|serviceDate`
    var id: String
    var hop: VehicleHop
    var make: VehicleMake
    var line: ShownLine
    var headsign: String
    /// Followed by live data; the badge of one known from the timetable only, or whose data is old, is an outline.
    var live = true
    /// Not in the timetable: its badge has a dashed line inside.
    var extra = false

    /// Whether it is drawn alike, wherever it is.
    func looks(like o: MapVehicle) -> Bool {
        live == o.live && extra == o.extra && line == o.line && headsign == o
            .headsign && make == o.make
    }
}

/// The vehicles of one map. Who is on it and for how long, how each moves on along its way and lies along it part by part,
/// and how they keep behind each other and in which tunnels they are is the shared fleet's (engine/rust/crates/rules, `vehicle_map/fleet.rs`): it is told of
/// each once an answer, and then only the time and what is in view. What is added here is what only this app has: the heights of
/// tracks over each other.
nonisolated final class VehicleLayout {
    /// Where one is shown, and how far along its hop (`f`, a share of the way's length).
    struct Mark: Decodable, Sendable {
        private enum CodingKeys: String, CodingKey {
            case at, eye, from, to, f, seq, stands, speed, change, strength, leaving, stale
        }
        var coordinate: CLLocationCoordinate2D
        /// Where the camera looks that goes with it.
        var eye: CLLocationCoordinate2D
        var from: CLLocationCoordinate2D, to: CLLocationCoordinate2D
        var f: Double, seq: Int, stands: Bool
        /// Metres a second: it changes no faster than a vehicle speeds up or brakes.
        var speed: Double
        /// It goes over to another track: seconds since that began. It fades out where it is and in where it is to be, and is never seen in between; meanwhile the camera that goes with it glides there.
        var change: Double?
        /// How much of it is there, 0…1.
        var strength: Double
        /// It fades out where it was thought to be, and will be elsewhere: who is in it is there already.
        var leaving: Bool
        /// Nothing has been heard of it for a while: it is drawn faded.
        var stale: Bool

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func place(_ k: CodingKeys) throws -> CLLocationCoordinate2D {
                VehicleBodies.coordinate(try c.decode([Double].self, forKey: k))
            }
            (coordinate, eye, from, to) = (try place(.at), try place(.eye), try place(.from), try place(.to))
            (f, seq, stands) = (try c.decode(Double.self, forKey: .f), try c.decode(Int.self, forKey: .seq),
                                try c.decode(Bool.self, forKey: .stands))
            speed = try c.decode(Double.self, forKey: .speed)
            change = try c.decodeIfPresent(Double.self, forKey: .change)
            strength = try c.decode(Double.self, forKey: .strength)
            (leaving, stale) = (try c.decode(Bool.self, forKey: .leaving), try c.decode(Bool.self, forKey: .stale))
        }
    }

    struct Placed {
        var vehicle: MapVehicle
        var shown: Mark
        /// Each part's rear and front; nil where the way it lies on is not known: a dot.
        var cars: [(CLLocationCoordinate2D, CLLocationCoordinate2D)]?
        /// How many metres along its way each part's rear and front are.
        var along: [(Double, Double)] = []
        /// The parts to be seen: of a long train that would lie in another one some are left out at an end.
        var seen = 0 ..< 0
        /// The middle of it as it is drawn: that may be elsewhere than its times say.
        var middle: CLLocationCoordinate2D
        /// The place in it that is so many metres ahead of its middle; nil: it is a dot.
        func place(ahead metres: Double) -> CLLocationCoordinate2D? {
            guard let cars else { return nil }
            let query = Seat(along: along.map { [$0.0, $0.1] },
                             cars: cars.map { [VehicleBodies.point($0.0), VehicleBodies.point($0.1)] },
                             ahead: metres)
            guard let p: [Double] = Rules.ask(.vehicleMap, ["seat": query]) else { return nil }
            return VehicleBodies.coordinate(p)
        }
        private struct Seat: Encodable { var along: [[Double]], cars: [[[Double]]], ahead: Double }
        /// Which parts are in a tunnel.
        var tunnel: [Bool] = []
        /// Metres a second.
        var speed: Double { shown.speed }
    }

    enum Seen: Int { case no, near, yes }

    let bodies: VehicleBodies
    /// The one the phone is in (`OwnVehicle`), and where that is shown next: where the phone says, not its times. It makes way for none: the others wait for it and step aside.
    var own: (id: String, show: (_ tNow: Double) -> Ridden?)? { didSet { if own?.id != oldValue?.id { ridden = nil } } }
    struct Ridden {
        var hop: VehicleHop, f: Double, before: VehicleHop?, speed: Double
        /// It was put elsewhere, or it comes to them: the camera is with them already.
        var jumped = false, isEntry = false
    }
    /// Whether the vehicles are drawn as they lie, or from far away as marks where their times have them: then nothing is known of how they lay.
    var drawsBodies = true {
        didSet {
            guard drawsBodies != oldValue else { return }
            if !drawsBodies { laid = [:] }
            let _: Answer? = ask(["place": Picture(
                clock: clock,
                zoom: drawsBodies ? Self.near : Self.badges,
                only: []
            )])
        }
    }
    /// These are on the map whether an answer has them or not.
    var held: Set<String> = []
    /// Somebody brings the map's roads (`MapRoads`): a bus that is not drawn yet waits a moment for its own, and this is called when there are ways to lay on them.
    var waysWait: (() -> Void)?

    init(bodies: VehicleBodies = VehicleBodies()) {
        self.bodies = bodies
    }
    deinit { if number != nil { let _: Bool? = ask("close") } }

    // MARK: Who is on the map

    /// The fleet's number, once there is one.
    private var number: Int?
    private struct Question<Ask: Encodable>: Encodable {
        var fleet: Int, ask: Ask
        func encode(to encoder: Encoder) throws {
            var row = encoder.unkeyedContainer()
            try row.encode(fleet)
            try row.encode(ask)
        }
    }
    private func ask<A: Decodable>(_ what: some Encodable) -> A? {
        if number == nil { number = Rules.ask(.vehicleMap, ["fleet": Question(fleet: 0, ask: "open")]) }
        guard let number else { return nil }
        return Rules.ask(.vehicleMap, ["fleet": Question(fleet: number, ask: what)])
    }

    struct Known: Encodable {
        var id: String, at: [Double], tier: Int?
        /// - Parameter isKept: never left out, however many there are
        init(id: String, at: CLLocationCoordinate2D, isKept: Bool) {
            (self.id, self.at, tier) = (id, VehicleBodies.point(at), isKept ? 0 : nil)
        }
    }
    private struct Heard: Encodable {
        var scope: String, time: Double?, clock: Double, at: [Double], rows: [Known], hold: Set<String>, limit: Int?
    }
    struct Kept: Decodable { var show: [Int], keep: Set<String> }
    /// Whether anybody hears answers for this map; the vehicles of a picture are just there.
    private var isAnswered = false

    /// An answer of the engine: which of its vehicles are shown, and who stays though it has them not. nil: a later one was here before it.
    /// - Parameters:
    ///   - scope: what was asked for: another one forgives nobody a missing answer
    ///   - at: the middle of the view: the nearest to it are shown
    func answer(scope: String, time: Double?, clock: Double, at: CLLocationCoordinate2D, rows: [Known]) -> Kept? {
        isAnswered = true
        let kept: Kept? = ask(["answer": Heard(
            scope: scope, time: time, clock: clock, at: VehicleBodies.point(at), rows: rows, hold: held, limit: nil
        )])
        guard let kept else { return nil }
        lost.subtract(kept.show.map { rows[$0].id })
        forget()
        return kept
    }

    /// Those of the list the fleet knows. (Held here it is one and the same list for as long as nobody changes it.)
    private var told: [MapVehicle] = [], heardAt = 0.0
    /// Nothing has been heard of these for so long that they are on the map no more.
    private(set) var lost: Set<String> = []

    private func tell(_ list: [MapVehicle], _ clock: Double) {
        let isSame = list.count == told.count && list.withUnsafeBufferPointer { a in
            told.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress }
        }
        if !isAnswered, let first = list.first, !isSame || clock - heardAt > 20 {
            heardAt = clock
            let rows = list.map { Known(id: $0.id, at: $0.hop.from, isKept: true) }
            let _: Kept? = ask(["answer": Heard(
                scope: "", time: nil, clock: clock, at: VehicleBodies.point(first.hop.from), rows: rows, hold: [],
                limit: rows.count
            )])
        }
        guard !isSame else { return }
        keep(Set(list.map(\.id)))
        told = list
        put(list.filter { !lost.contains($0.id) }, clock)
    }
    private func put(_ some: [MapVehicle], _ clock: Double) {
        struct Rows: Encodable { var rows: [VehicleBodies.Record], clock: Double, hold: Set<String> }
        let _: Bool? = ask(["put": Rows(rows: some.map(bodies.record), clock: clock, hold: held)])
    }

    /// Nobody else is on the map any more.
    func keep(_ keys: Set<String>) {
        let _: Bool? = ask(["keep": keys])
        told = []
        lost.formIntersection(keys)
        laid = laid.filter { keys.contains($0.key) }
        forget()
    }

    // MARK: Moving

    private struct Step: Encodable {
        struct Own: Encodable {
            var record: VehicleBodies.Record, f: Double, speed: Double, jumped: Bool, entry: Bool, reduced: Bool
        }
        var now: Double, clock: Double, view: [Double]? = nil, focus: String? = nil, led: String? = nil,
            only: String? = nil
        var own: Own? = nil, reduced = false
    }
    private var ridden: Step.Own?
    /// Reduce Motion, as somebody who draws them said last.
    private var isCalm = false
    private var clock = 0.0
    private var marks: [String: Mark] = [:], hasAll = false
    private func forget() {
        (marks, hasAll) = ([:], false)
    }

    /// Where each of them is.
    var shown: [String: Mark] {
        if !hasAll { (marks, hasAll) = (ask(["shown": [String]?.none]) ?? [:], true) }
        return marks
    }
    func mark(_ id: String) -> Mark? {
        if hasAll || marks[id] != nil { return marks[id] }
        let one: [String: Mark]? = ask(["shown": [id]])
        marks[id] = one?[id]
        return marks[id]
    }

    /// Moves the vehicles on to `tNow` (the engine's clock, s); `clock`: this device's, s.
    /// - Parameters:
    ///   - led: the one the camera goes along with, which moves with the camera only (`step(one:)`)
    ///   - focus: one that is moved wherever it is
    ///   - view: those out of it take turns
    ///   - isCalm: they do not glide, but are put where they are once a second (Reduce Motion); nil: as it was said last
    func step(_ list: [MapVehicle], at tNow: Double, clock: Double, led: String? = nil, focus: String? = nil,
              view: LiveBox? = nil, isCalm: Bool? = nil)
    {
        if let isCalm { self.isCalm = isCalm }
        tell(list, clock)
        if own?.id != led || ridden == nil { ride(tNow) }
        move(Step(now: tNow, clock: clock, view: view?.corners, focus: focus, led: led, own: ridden,
                  reduced: self.isCalm))
    }
    /// Moves one on by itself, for the camera that goes along with it: in the frame that is about to be drawn it is where the camera is.
    func step(one v: MapVehicle, at tNow: Double, clock: Double) {
        if !lost.contains(v.id) { put([v], clock) }
        if own?.id == v.id { ride(tNow) }
        move(Step(now: tNow, clock: clock, only: v.id, own: ridden))
    }
    private func ride(_ tNow: Double) {
        guard let own else { return }
        ridden = own.show(tNow).map { r in
            let v = told.first { $0.id == own.id }, m = v.map(bodies.record)?.make ?? .init(length: 0)
            return .init(record: bodies.record(r.hop, m, id: own.id, before: r.before), f: r.f, speed: r.speed,
                         jumped: r.jumped, entry: r.isEntry, reduced: isCalm)
        }
    }
    private func move(_ step: Step) {
        struct Moved: Decodable { var gone: Set<String> }
        clock = step.clock
        let moved: Moved? = ask(["step": step])
        ridden?.jumped = false
        lost.formUnion(moved?.gone ?? [])
        forget()
    }

    // MARK: Where one is

    /// It fades out where it was thought to be, and will be elsewhere: who is in it is there already.
    func isGoing(_ id: String) -> Bool {
        mark(id)?.leaving == true
    }

    private struct Seat: Encodable { var id: String, metres = 0.0 }
    private struct Seated: Decodable {
        var at: [Double]
    }
    /// The middle of a vehicle as it is drawn: before the platform's or the track's end, or behind the one ahead, not where its times alone would have it. Of a mark that is where they have it.
    /// - Parameter ahead: the place in it that is so many metres further to the front
    func middle(of v: MapVehicle, ahead metres: Double = 0) -> CLLocationCoordinate2D? {
        guard let m: Seated = ask(["seat": Seat(id: v.id, metres: metres)]) else { return nil }
        return VehicleBodies.coordinate(m.at)
    }

    // MARK: How they lie

    private struct Level: Encodable { var sea: Double? }
    private struct Picture: Encodable {
        var clock: Double, zoom: Double, sights: [String: Int] = [:]
        var levels: [[Level]]? = nil, check = false, slack = 0.0, focus: String? = nil, only: [String]? = nil
        var roads = false
    }
    private struct Probe: Decodable {
        var id: String, ride: VehicleBodies.Ride?, at: [Double], toward: [Double], metres: Double
    }
    private struct Lie: Decodable { var along: [[Double]] }
    private struct Row: Decodable {
        private enum CodingKeys: String, CodingKey { case id, stamp, lie, cars, seen, tunnel }
        var id: String, mark: Mark, stamp: Int, lie: Lie?, cars: [[[Double]]]?, seen: [Int]?
        /// nil: none of its parts is in one.
        var tunnel: [Bool]?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            (id, stamp) = (try c.decode(String.self, forKey: .id), try c.decode(Int.self, forKey: .stamp))
            mark = try Mark(from: decoder)
            lie = try c.decodeIfPresent(Lie.self, forKey: .lie)
            cars = try c.decodeIfPresent([[[Double]]].self, forKey: .cars)
            seen = try c.decodeIfPresent([Int].self, forKey: .seen)
            tunnel = try c.decodeIfPresent([Bool].self, forKey: .tunnel)
        }
    }
    private struct Answer: Decodable { var checks: [[Probe]]?, rows: [Row]?, lay: Bool? }
    /// Zooms on either side of the one from which they are drawn true to size.
    private static let badges = VehicleLook.minZoom, near = VehicleLook.bodyZoom

    /// How each lies, and by which of the fleet's answers.
    private var laid: [String: (placed: Placed, row: Int)] = [:]

    /// Where each of the vehicles lies now. `seen` gets a vehicle's place and how far it reaches from it (m).
    /// - Parameters:
    ///   - slack: one that has gone less than so many metres since it was laid lies as it did
    ///   - exact: the one for which that does not hold
    func place(
        _ list: [MapVehicle],
        clock: Double,
        slack: Double = 0,
        exact: String? = nil,
        seen: (CLLocationCoordinate2D, Double) -> Seen
    ) -> [Placed] {
        self.clock = max(clock, self.clock)
        let of = Dictionary(list.map { ($0.id, $0) }) { a, _ in a }, spots: [String: [Double]] = ask("spots") ?? [:]
        var picture = Picture(
            clock: clock,
            zoom: drawsBodies ? Self.near : Self.badges,
            check: true,
            slack: slack,
            focus: exact,
            roads: waysWait != nil
        )
        for (id, s) in spots {
            let at = VehicleBodies.coordinate(s)
            picture.sights[id] = (of[id] == nil ? .no : seen(at, drawsBodies ? s[2] : 0)).rawValue
        }
        var said: Answer? = ask(["place": picture])
        if let checks = said?.checks {
            picture.levels = checks.map { $0.map { p in level(p, of[p.id]) } }
            said = ask(["place": picture])
        }
        if said?.lay == true { waysWait?() }
        return (said?.rows ?? []).compactMap { row in of[row.id].map { lay($0, row) } }
    }

    /// One of them where it has gone since, as far behind the one ahead and as far to the side as it was.
    func again(_ p: Placed) -> Placed {
        let id = p.vehicle.id
        let said: Answer? = ask(["place": Picture(
            clock: clock,
            zoom: Self.near,
            sights: [id: Seen.yes.rawValue],
            only: [id]
        )])
        return said?.rows?.first.map { lay(p.vehicle, $0) } ?? p
    }

    /// Its parts as they lie, and which of them are in a tunnel.
    private func lay(_ v: MapVehicle, _ row: Row) -> Placed {
        if var l = laid[v.id], l.row == row.stamp, l.placed.vehicle.looks(like: v) {
            (l.placed.vehicle, l.placed.shown) = (v, row.mark)
            laid[v.id] = l
            return l.placed
        }
        var p = Placed(vehicle: v, shown: row.mark, middle: row.mark.coordinate)
        if let cars = row.cars, let lie = row.lie, let seen = row.seen {
            p.along = lie.along.map { ($0[0], $0[1]) }
            (p.cars, p.seen) = (cars.map(Self.part), seen[0] ..< seen[1])
            p.tunnel = row.tunnel ?? [Bool](repeating: false, count: cars.count)
        }
        laid[v.id] = (p, row.stamp)
        return p
    }
    private static func part(_ p: [[Double]]) -> (CLLocationCoordinate2D, CLLocationCoordinate2D) {
        (VehicleBodies.coordinate(p[0]), VehicleBodies.coordinate(p[1]))
    }

    /// Of two that are at one place on the map: how high each is.
    private func level(_ p: Probe, _ v: MapVehicle?) -> Level {
        guard let v, v.make.rail else { return Level(sea: nil) }
        return Level(sea: p.ride?.resolve(bodies.paths, v.hop.mode)?.sea(at: p.metres))
    }
}

/// How the vehicles look at a zoom (apps/web/src/app/live-vehicles.ts).
nonisolated enum VehicleLook {
    static let minZoom = 14.0
    /// From here on they are drawn true to size; before, as a badge.
    static let bodyZoom = 15.0

    /// Whether they are drawn again `since` seconds after the last time: when the fastest moves less than a point, a few
    /// times a second are enough, and else whenever it has gone half a point.
    /// - Parameters:
    ///   - pointsPerSecond: how fast the fastest goes on the screen
    static func due(since: Double, pointsPerSecond p: Double, tilted: Bool, free: Bool) -> Bool {
        struct Repaint: Encodable {
            var since: Double, speed: Double, tilted: Bool, free: Bool
            /// (the speed is that on the tilted map already)
            var least = 0.0
        }
        let request = Repaint(since: since, speed: p, tilted: tilted, free: free)
        return Rules.ask(.vehicleMap, ["repaint": request]) ?? true
    }

    /// Points round the screen that count as the picture.
    static let edge = 60.0

    /// Points that one moves on the resting map before it is laid out again.
    static let step = 0.25
}
