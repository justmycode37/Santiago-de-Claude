import CoreLocation
import Foundation
import simd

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
/// and how they keep behind each other is the shared fleet's (engine/rust/crates/rules, `vehicle_map/fleet.rs`): it is told of
/// each once an answer, and then only the time and what is in view. What is added here is what only this app has: tunnels and
/// tracks over each other, and the decks and ropes of the world.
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
        /// The ways it lies on, and how many metres along them each part's rear and front are: what its heights are asked by (`RideHeights`).
        var ride: RideWay? = nil, along: [(Double, Double)] = []
        /// The parts to be seen: of a long train that would lie in another one some are left out at an end.
        var seen = 0 ..< 0
        /// The middle of it as it is drawn: that may be elsewhere than its times say.
        var middle: CLLocationCoordinate2D
        /// The place in it that is so many metres ahead of its middle, and how many metres along the ways it lies on that is; nil: it is a dot.
        func place(ahead metres: Double) -> (at: CLLocationCoordinate2D, along: Double)? {
            guard let cars else { return nil }
            let query = Seat(along: along.map { [$0.0, $0.1] },
                             cars: cars.map { [VehicleBodies.point($0.0), VehicleBodies.point($0.1)] },
                             ahead: metres)
            guard let p: [Double] = Rules.ask(.vehicleMap, ["seat": query]) else { return nil }
            return (VehicleBodies.coordinate(p), p[2])
        }
        private struct Seat: Encodable { var along: [[Double]], cars: [[[Double]]], ahead: Double }
        /// Which parts are in a tunnel.
        var tunnel: [Bool] = []
        /// Metres a second.
        var speed: Double { shown.speed }
        /// Another number whenever it was laid anew: with the same one all of it lies where it lay, and looks as it did.
        var stamp = 0
    }

    enum Seen: Int { case no, near, yes }
    /// The heights of ways near a metre of them.
    typealias Decks = (RideWay, Double) -> RideHeights?

    let bodies: VehicleBodies
    /// The one the phone is in (`OwnVehicle`), and where that is shown next: where the phone says, not its times. It makes way for none: the others wait for it and step aside.
    var own: (id: String, show: (_ tNow: Double) -> Ridden?)? { didSet { if own?.id != oldValue?.id { ridden = nil } } }
    struct Ridden {
        var hop: VehicleHop, f: Double, before: VehicleHop?, speed: Double
        /// It was put elsewhere, or it comes to them: the camera is with them already.
        var jumped = false, isEntry = false
    }
    /// nil until they are read.
    var tunnels: RailTunnels? { didSet { shared = [:] } }
    /// Where a way has a tunnel and a track in the open over it, as far as somebody has been there.
    private var shared: [EncodedPath: [RailTunnels.Shared]] = [:]
    /// Whether the vehicles are drawn as they lie, or from far away as marks where their times have them: then nothing is known of how they lay.
    var drawsBodies = true {
        didSet {
            guard drawsBodies != oldValue else { return }
            if !drawsBodies { (pulls, laid) = ([:], [:]) }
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
        pulls = pulls.filter { keys.contains($0.key) }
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
        var at: [Double], middle: [Double], toward: [Double], right: Double, pan: [[Double]]?, metres: Double
        var ride: VehicleBodies.Ride?
    }
    /// Whether one that is drawn as a mark is in a tunnel, as OpenStreetMap says, and not on a track in the open over it.
    func isUnder(_ v: MapVehicle) -> Bool {
        guard let tunnels, let m: Seated = ask(["seat": Seat(id: v.id)]) else { return false }
        return isUnder(tunnels, m.middle, m.toward, m.ride, m.metres, v.hop.mode)
    }

    /// The middle of a vehicle as it is drawn: before the platform's or the track's end, or behind the one ahead, not where its times alone would have it. Of a mark that is where they have it.
    /// - Parameter ahead: the place in it that is so many metres further to the front
    func middle(of v: MapVehicle, ahead metres: Double = 0) -> CLLocationCoordinate2D? {
        guard let m: Seated = ask(["seat": Seat(id: v.id, metres: metres)]) else { return nil }
        let at = VehicleBodies.coordinate(m.at)
        guard let h = pulls[v.id], h.share > 0 else { return at }
        struct Camera: Encodable {
            var at: [Double], toward: [Double], right: Double, rope: [Double]?, share: Double, pan: [[Double]]?
        }
        let ride = m.ride?.resolve(bodies.paths, v.hop.mode), camera = Camera(
            at: m.middle, toward: m.toward, right: m.right + h.pull(m.metres, on: ride, clock),
            rope: h.rope(m.metres, on: ride).map { VehicleBodies.point($0.place) }, share: h.share, pan: m.pan
        )
        let pulled: [Double]? = Rules.ask(.vehicleMap, ["camera": camera])
        return pulled.map(VehicleBodies.coordinate) ?? at
    }

    // MARK: How they lie

    private struct Level: Encodable { var sea: Double?, under: Bool }
    private struct Picture: Encodable {
        var clock: Double, zoom: Double, sights: [String: Int] = [:], decks: [String: [[Double]]] = [:]
        var levels: [[Level]]? = nil, check = false, slack = 0.0, focus: String? = nil, only: [String]? = nil
        var roads = false
    }
    private struct Probe: Decodable {
        var id: String, ride: VehicleBodies.Ride?, at: [Double], toward: [Double], metres: Double
    }
    private struct Lie: Decodable { var rear: Double, along: [[Double]] }
    private struct Row: Decodable {
        private enum CodingKeys: String, CodingKey { case id, stamp, ride, lie, cars, seen }
        var id: String, mark: Mark, stamp: Int, ride: VehicleBodies.Ride?, lie: Lie?, cars: [[[Double]]]?, seen: [Int]?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            (id, stamp) = (try c.decode(String.self, forKey: .id), try c.decode(Int.self, forKey: .stamp))
            mark = try Mark(from: decoder)
            ride = try c.decodeIfPresent(VehicleBodies.Ride.self, forKey: .ride)
            lie = try c.decodeIfPresent(Lie.self, forKey: .lie)
            cars = try c.decodeIfPresent([[[Double]]].self, forKey: .cars)
            seen = try c.decodeIfPresent([Int].self, forKey: .seen)
        }
    }
    private struct Answer: Decodable { var checks: [[Probe]]?, rows: [Row]?, lay: Bool? }
    /// Zooms on either side of the one from which they are drawn true to size.
    private static let badges = VehicleLook.minZoom, near = VehicleLook.bodyZoom

    /// What the world pulls one by from the way it lies on: a bus onto the bridge it drives on, a cabin under its rope.
    private struct Pull {
        /// The heights of its ways, which know where it has to drive beside them to be on a bridge's deck, and how much of that it does, 0…1: none of it on the flat map.
        var deck: Deck? = nil, share = 0.0
        /// Metres to the right at a metre of the ways it lies on.
        func pull(_ metres: Double, on ride: RideWay?, _ now: Double) -> Double {
            guard share > 0, let deck, deck.heights.hasAside, let on = deck.ahead(of: ride) else { return 0 }
            return deck.heights.aside(metres + on, now: now) * share
        }
        /// Of a cabin: how much of the way over to its rope it has gone, and that rope at a metre of the ways it lies on.
        func rope(_ metres: Double, on ride: RideWay?) -> (place: CLLocationCoordinate2D, toward: SIMD2<Double>)? {
            guard share > 0, let deck, let rope = deck.heights.rope, let on = deck.ahead(of: ride),
                  case let r = rope.at(metres + on) else { return nil }
            return (r.place, r.toward)
        }
        /// Whether it is pulled anywhere between two metres of the ways it lies on.
        func isPulled(from a: Double, to b: Double, on ride: RideWay?) -> Bool {
            guard share > 0, let deck, deck.heights.hasAside, let on = deck.ahead(of: ride) else { return false }
            return deck.heights.hasAside(from: a + on, to: b + on)
        }
        /// Whether it is pulled as much at one time as at the other.
        func pulls(like o: Pull, _ was: Double) -> Bool {
            guard deck?.heights.hasAside == true || o.deck?.heights.hasAside == true || deck?.heights.rope != nil || o
                .deck?.heights.rope != nil else { return true }
            return share == o.share && deck?.heights.version == o.deck?.heights.version && was >= deck?.heights
                .settles ?? -.infinity
        }
    }
    /// The heights of the ways one lay on when they were asked for.
    private struct Deck {
        var heights: RideHeights, ride: RideWay
        /// By how many metres its count is ahead of that of the ways one lies on now: it may have gone on to the next one since. nil: they have nothing to do with each other.
        func ahead(of now: RideWay?) -> Double? {
            guard let now else { return nil }
            if now.now == ride.now { return 0 }
            if now.behind == ride.now || ride.next == now.now { return ride.length }
            return now.next == ride.now || ride.behind == now.now ? -now.length : nil
        }
    }
    private var pulls: [String: Pull] = [:]
    /// Whether a bus in view is going over to its deck or back, which a standing one does as well: frame by frame.
    private(set) var isEasing = false
    private var placedAt: Double?
    /// Seconds in which a bus goes over to its deck when the map is tilted, and back when it is laid flat.
    private static let pullS = 0.5

    /// How each lies, and what it was laid by.
    private struct Laid { var placed: Placed, row: Int, pull: Pull, knowsTunnels: Bool, at: Double }
    private var laid: [String: Laid] = [:], stamps = 0

    /// Where each of the vehicles lies now. `seen` gets a vehicle's place and how far it reaches from it (m).
    /// - Parameters:
    ///   - slack: one that has gone less than so many metres since it was laid lies as it did
    ///   - exact: the one for which that does not hold
    ///   - decks: the heights of ways near a metre of them, for the buses, which are pulled onto the bridges the world draws; nil: there is no world
    func place(
        _ list: [MapVehicle],
        clock: Double,
        slack: Double = 0,
        exact: String? = nil,
        decks: Decks? = nil,
        seen: (CLLocationCoordinate2D, Double) -> Seen
    ) -> [Placed] {
        // (a map at rest is drawn four times a second: the first step is no longer than those that follow)
        let dt = placedAt.map { min(1, max(0, clock - $0)) } ?? 0, ease = (isEasing ? dt : min(dt, 0.05)) / Self.pullS
        (placedAt, self.clock, isEasing) = (clock, max(clock, self.clock), false)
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
        for (id, h) in pulls where picture.sights[id] ?? 0 > 0 { picture.decks[id] = onDeck(id, h, clock) }
        var said: Answer? = ask(["place": picture])
        if let checks = said?.checks {
            picture.levels = checks.map { $0.map { p in level(p, of[p.id]) } }
            said = ask(["place": picture])
        }
        if said?.lay == true { waysWait?() }
        let near = pulls.filter { picture.sights[$0.key] == Seen.near.rawValue }
        var next: [String: Pull] = near.mapValues { was in
            var p = was
            if decks == nil { p.share = max(0, p.share - ease) }
            return p
        }
        let out = (said?.rows ?? []).compactMap { row -> Placed? in
            guard let v = of[row.id] else { return nil }
            let pull = self.pull(v, row, decks, ease)
            if let pull { next[v.id] = pull }
            return lay(v, row, pull ?? Pull(), clock)
        }
        pulls = next
        return out
    }

    /// One of them where it has gone since, as far behind the one ahead and as far to the side as it was.
    func again(_ p: Placed, decks: Decks? = nil) -> Placed {
        let id = p.vehicle.id
        let said: Answer? = ask(["place": Picture(
            clock: clock,
            zoom: Self.near,
            sights: [id: Seen.yes.rawValue],
            only: [id]
        )])
        guard let row = said?.rows?.first else { return p }
        var pull = pulls[id] ?? Pull()
        if decks != nil, pull.share > 0, let found = deck(p.vehicle, row, decks) { pull.deck = found; pulls[id] = pull }
        return lay(p.vehicle, row, pull, clock)
    }

    // MARK: Its parts in space

    /// What the world knows of one that it draws: how high the land or the way is under its parts, and where they lie if they were pulled from their way.
    struct Standing: Encodable {
        var id: String, at: [Double]? = nil, cars: [[[Double]]]?, seas: [[Double?]], roped = false, marked = false,
            up: Bool? = nil
    }
    /// One part, or what stands for all of them: metres round the asked place, to the east, to the north and above the sea (engine/rust/crates/coach).
    struct Coach: Decodable {
        var part: Int, rear: SIMD3<Float>, front: SIMD3<Float>, width: Float, height: Float
        /// As in `Traffic.Coach`.
        var flags: UInt32
        /// Its number in the roster; -1: a plain shape.
        var car: Int
        var link: Float, joint: Traffic.Joint?, doors: [Float]?
    }
    struct Stood: Decodable {
        var coaches: [Coach]
        /// From the roof of a plain cabin to its rope.
        var bar: Traffic.Joint?
        /// Metres above the sea of each part's rear and front, also of those that are not seen, as far as that is known.
        var seas: [[Double?]]
    }
    /// How the parts of some stand, one answer for each.
    /// - Parameters:
    ///   - zero: what they are measured from; nil: only their heights are wanted, for the flat map
    ///   - scale: points a metre
    func coaches(_ rows: [Standing], round zero: CLLocationCoordinate2D?, zoom: Double, scale: Double) -> [Stood?] {
        struct Stage: Encodable { var zero: [Double]?, zoom: Double, scale: Double, rows: [Standing] }
        guard !rows.isEmpty else { return [] }
        return ask(["coaches": Stage(zero: zero.map(VehicleBodies.point), zoom: zoom, scale: scale, rows: rows)])
            ?? rows.map { _ in nil }
    }

    private func deck(_ v: MapVehicle, _ row: Row, _ decks: Decks?) -> Deck? {
        guard let decks, let ride = row.ride?.resolve(bodies.paths, v.hop.mode), let rear = row.lie?.along.first?[0],
              let front = row.lie?.along.last?[1] else { return nil }
        return decks(ride, (rear + front) / 2).map { Deck(heights: $0, ride: ride) }
    }
    /// How far a bus or a cabin has come over to what holds it.
    private func pull(_ v: MapVehicle, _ row: Row, _ decks: Decks?, _ ease: Double) -> Pull? {
        guard v.make.road || v.make.hangs else { return nil }
        // (one that has just come into view is there at once)
        let was = pulls[v.id], had = was?.share ?? (decks == nil ? 0 : 1), found = deck(v, row, decks)
        let share = had + min(max((found == nil ? 0 : 1) - had, -ease), ease)
        // (until those of the ways it has gone on to are known, the ones it had hold)
        let now = Pull(deck: share > 0 ? found ?? was?.deck : nil, share: share)
        if share < 1, let rear = row.lie?.along.first?[0], let front = row.lie?.along.last?[1],
           case let ride = row.ride?.resolve(bodies.paths, v.hop.mode),
           now.isPulled(from: rear, to: front, on: ride) || now.rope(rear, on: ride) != nil { isEasing = true }
        return now
    }

    /// Its parts as they lie, pulled over to what holds them, and which of them are in a tunnel.
    private func lay(_ v: MapVehicle, _ row: Row, _ pull: Pull, _ now: Double) -> Placed {
        if var l = laid[v.id], l.row == row.stamp, l.placed.vehicle.looks(like: v), l.knowsTunnels == (tunnels != nil),
           pull.pulls(
               like: l.pull,
               l.at
           )
        {
            (l.placed.vehicle, l.placed.shown) = (v, row.mark)
            laid[v.id] = l
            return l.placed
        }
        stamps += 1
        var p = Placed(vehicle: v, shown: row.mark, middle: row.mark.coordinate, stamp: stamps)
        if let cars = row.cars, let lie = row.lie, let seen = row.seen {
            (p.ride, p.along) = (row.ride?.resolve(bodies.paths, v.hop.mode), lie.along.map { ($0[0], $0[1]) })
            (p.cars, p.seen) = (cars.map(Self.part), seen[0] ..< seen[1])
            let pulled = pull.isPulled(from: lie.rear, to: lie.rear + v.make.length, on: p.ride)
            if pulled || v.make.hangs {
                let query = Adjust(
                    cars: cars,
                    pull: pulled ? p.along
                        .map { [pull.pull($0.0, on: p.ride, now), pull.pull($0.1, on: p.ride, now)] } : nil,
                    rope: v.make.hangs ? p.along.indices.map { i in
                        pull.rope((p.along[i].0 + p.along[i].1) / 2, on: p.ride).map { r in
                            Cable(at: VehicleBodies.point(r.place), direction: [r.toward.x, r.toward.y],
                                  len: v.make.parts[i], share: pull.share)
                        }
                    } : nil
                )
                if let result: Adjusted = Rules.ask(.vehicleMap, ["adjust": query]) {
                    (p.cars, p.middle) = (result.cars.map(Self.part), VehicleBodies.coordinate(result.centre))
                }
            }
            if v.make.rail, let tunnels, let cars = p.cars {
                p.tunnel = zip(cars, p.along).map { car, along in isUnder(
                    tunnels, VehicleBodies.point(car.0), VehicleBodies.point(car.1), p.ride, (along.0 + along.1) / 2,
                    v.hop.mode
                ) }
            }
        }
        laid[v.id] = Laid(placed: p, row: row.stamp, pull: pull, knowsTunnels: tunnels != nil, at: now)
        return p
    }
    private static func part(_ p: [[Double]]) -> (CLLocationCoordinate2D, CLLocationCoordinate2D) {
        (VehicleBodies.coordinate(p[0]), VehicleBodies.coordinate(p[1]))
    }

    private struct Adjust: Encodable { var cars: [[[Double]]], pull: [[Double]]?, rope: [Cable?]? }
    private struct Cable: Encodable { var at: [Double], direction: [Double], len: Double, share: Double }
    private struct Adjusted: Decodable { var cars: [[[Double]]], centre: [Double] }

    /// The line a bus drives, with a point every 5 m where it is pulled onto a deck: there the others make way for it.
    private func onDeck(_ id: String, _ h: Pull, _ now: Double) -> [[Double]]? {
        struct Stretch: Encodable { var id: String, look = true }
        struct Samples: Encodable { var points: [[Double]], pull: [Double]? = nil }
        guard h.share > 0, h.deck?.heights.hasAside == true, let mode = h.deck?.ride.mode,
              let lie: VehicleBodies.Body = ask(["body": Stretch(id: id)]) else { return nil }
        let ride = lie.ride?.resolve(bodies.paths, mode)
        var samples = Samples(points: lie.points)
        guard let metres: [Double] = Rules.ask(.vehicleMap, ["deck": samples]), let last = metres.last,
              h.isPulled(from: lie.rear, to: lie.rear + last, on: ride) else { return lie.points }
        samples.pull = metres.map { h.pull(lie.rear + $0, on: ride, now) }
        return Rules.ask(.vehicleMap, ["deck": samples]) ?? lie.points
    }

    /// Of two that are at one place on the map: how high each is, and whether in a tunnel.
    private func level(_ p: Probe, _ v: MapVehicle?) -> Level {
        guard let v, v.make.rail else { return Level(sea: nil, under: false) }
        let ride = p.ride?.resolve(bodies.paths, v.hop.mode)
        return Level(sea: ride?.sea(at: p.metres), under: tunnels.map {
            isUnder($0, p.at, p.toward, ride, p.metres, v.hop.mode)
        } == true)
    }

    private func isUnder(
        _ tunnels: RailTunnels,
        _ a: [Double],
        _ b: [Double],
        _ ride: VehicleBodies.Ride?,
        _ metres: Double,
        _ mode: Kante_V1_Mode
    ) -> Bool {
        isUnder(tunnels, a, b, ride?.resolve(bodies.paths, mode), metres, mode)
    }
    /// Whether what lies from `a` to `b`, so many metres along its way, is in a tunnel, and not on a track in the open over it.
    private func isUnder(_ tunnels: RailTunnels, _ a: [Double], _ b: [Double], _ ride: RideWay?, _ metres: Double,
                         _ mode: Kante_V1_Mode) -> Bool
    {
        guard tunnels.isUnder(VehicleBodies.coordinate(a), VehicleBodies.coordinate(b), mode) else { return false }
        guard let ride else { return true }
        let (path, m) = metres < 0 && ride.behind != nil ? (ride.behind!, ride.back + metres) : metres > ride
            .length && ride.next != nil ? (
                ride.next!,
                metres - ride.length
            ) : (ride.now, metres)
        if let known = shared[path]?.first(where: { $0.metres.contains(m) }) { return !known.isOpen }
        guard let new = tunnels.shared(bodies.paths.line(path), at: m, mode) else { return true }
        if shared.count > 300 { shared = [:] }
        shared[path, default: []].append(new)
        return !new.isOpen
    }
}

/// How the vehicles look at a zoom (apps/web/src/app/live-vehicles.ts).
nonisolated enum VehicleLook {
    static let minZoom = 14.0
    /// From here on they are drawn true to size; before, as a badge.
    static let bodyZoom = 15.0

    /// How much of one is there where the world draws it, in quarters, which are the smoothest to draw, and what it says of that (`Traffic.Coach.flags`). Pale is what is hidden: in the
    /// open one without live data is as solid as any other. Only those that step back from the one that is followed are fainter, and those of which nothing is heard any more, before they go.
    static func inWorld(_ v: MapVehicle, isAside: Bool, isStale: Bool) -> (share: Double, flags: UInt32) {
        isAside ? (0.25, Traffic.Coach.aside) : isStale ? (0.5, Traffic.Coach.faded) : (1, 0)
    }

    /// Whether they are drawn again `since` seconds after the last time: when the fastest moves less than a point, a few
    /// times a second are enough, and else whenever it has gone half a point.
    /// - Parameters:
    ///   - pointsPerSecond: how fast the fastest goes on the screen
    ///   - least: seconds between two times at least: where the world draws them, each time is a frame of all of it
    static func due(since: Double, pointsPerSecond p: Double, tilted: Bool, free: Bool, least: Double = 0) -> Bool {
        struct Repaint: Encodable {
            var since: Double, speed: Double, tilted: Bool, free: Bool, least: Double
        }
        let request = Repaint(since: since, speed: p, tilted: tilted, free: free, least: least)
        return Rules.ask(.vehicleMap, ["repaint": request]) ?? true
    }

    /// Points round the screen that count as the picture.
    static let edge = 60.0

    /// How many of `n` are looked at `since` seconds after the last ones, so that all have had their turn within a second, however seldom it is drawn.
    static func looks(of n: Int, since: Double) -> Int {
        max(6, Int((Double(n) * min(1, max(0, since))).rounded(.up)))
    }

    /// Points that one moves on the resting map before it is laid out again.
    static let step = 0.25
}
