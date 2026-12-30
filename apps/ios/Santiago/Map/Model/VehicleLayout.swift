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
    /// How many answers have come without it.
    var missed = 0

    /// Whether it is drawn alike, wherever it is.
    func looks(like o: MapVehicle) -> Bool {
        live == o.live && extra == o.extra && line == o.line && headsign == o
            .headsign && make == o.make
    }

    /// The vehicles of a new answer, and those it left out: an answer sometimes misses one, so it goes only after `misses`.
    static func merge(_ old: [MapVehicle], _ new: [MapVehicle], misses: Int = 2) -> [MapVehicle] {
        struct Previous: Encodable { var id: String, missed: Int }
        struct Batch: Encodable { var present: [String], previous: [Previous], limit: Int }
        let query = Batch(
            present: new.map(\.id), previous: old.map { Previous(id: $0.id, missed: $0.missed) }, limit: misses
        )
        let kept: [[Int]] = Rules.ask(.vehicleMap, ["missed": query]) ?? []
        return new + kept.map { row in var v = old[row[0]]; v.missed = row[1]; return v }
    }
}

/// Where the vehicles are shown, frame by frame (apps/web/src/live.ts `VehicleLayout`): each moves on along its way, lies along it
/// part by part, and keeps behind the one ahead on the same track or lane (the times two are placed by are not as exact as
/// their length is long).
nonisolated final class VehicleLayout {
    struct Placed {
        var vehicle: MapVehicle
        var shown: VehicleMotion.Shown
        /// Each part's rear and front; nil where the way it lies on is not known: a dot.
        var cars: [(CLLocationCoordinate2D, CLLocationCoordinate2D)]?
        /// The ways it lies on, and how many metres along them each part's rear and front are: what its heights are asked by (`RideHeights`).
        var ride: RideWay? = nil, along: [(Double, Double)] = []
        /// The parts to be seen: of a long train that would lie in another one some are left out at an end.
        var seen = 0 ..< 0
        /// The middle of it as it is drawn: that may be elsewhere than its times say (`VehicleBodies.place`).
        var centre: CLLocationCoordinate2D?
        var middle: CLLocationCoordinate2D { centre ?? shown.coordinate }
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
        var speed: Double
        /// Another number whenever it was laid anew: with the same one all of it lies where it lay, and looks as it did.
        var stamp = 0
    }

    enum Seen { case yes, near, no }
    /// The heights of ways near a metre of them.
    typealias Decks = (RideWay, Double) -> RideHeights?

    let bodies: VehicleBodies
    /// The one the phone is in (`OwnVehicle`), and where that is shown next: where the phone says, not its times. It makes way for none: the others wait for it and step aside.
    var own: (id: String, show: (_ was: VehicleMotion.Shown?, _ tNow: Double) -> VehicleMotion.Shown?)?
    /// nil until they are read.
    var tunnels: RailTunnels? { didSet { shared = [:] } }
    /// Where a way has a tunnel and a track in the open over it, as far as somebody has been there.
    private var shared: [EncodedPath: [RailTunnels.Shared]] = [:]
    private(set) var shown: [String: VehicleMotion.Shown] = [:]
    /// Whether the vehicles are drawn as they lie, or from far away as marks where their times have them: then nothing is known of how they lay.
    var drawsBodies = true {
        didSet { if !drawsBodies, oldValue { (held, laid, placedAt, traffic) = ([:], [:], nil, nil) } }
    }

    private struct Held {
        var back: Double, speed: Double, inset: Double, aside: Double, len: Double
        /// Of a bus: the heights of its ways, which know where it has to drive beside them to be on a bridge's deck, and how much of that it does, 0…1: none of it on the flat map.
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
        func pulls(like o: Held, _ was: Double) -> Bool {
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
    private struct Item {
        var v: MapVehicle, s: VehicleMotion.Shown, len: Double, near: Bool
    }

    private var held: [String: Held] = [:]
    /// How each lies, and what it was laid by.
    private final class Laid {
        var placed: Placed
        let held: Held, cut: Cut?, knowsTunnels: Bool, lenM: Double, at: Double
        init(_ placed: Placed, held: Held, cut: Cut?, knowsTunnels: Bool, lenM: Double, at: Double) {
            (
                self.placed,
                self.held,
                self.cut,
                self.knowsTunnels,
                self.lenM,
                self.at
            ) = (placed, held, cut, knowsTunnels, lenM, at)
        }
    }
    private var laid: [String: Laid] = [:], stamps = 0
    private var traffic: String?
    private(set) var cuts: [String: Cut] = [:]
    private var changes: [String: Double] = [:]
    /// Whether a bus in view is going over to its deck or back, which a standing one does as well: frame by frame.
    private(set) var isEasing = false
    private var placedAt: Double?
    private var stepped: [String: Double] = [:]
    private var frame = 0

    /// Seconds in which a bus goes over to its deck when the map is tilted, and back when it is laid flat.
    private static let pullS = 0.5

    init(bodies: VehicleBodies = VehicleBodies()) {
        self.bodies = bodies
    }

    func keep(_ keys: Set<String>) {
        shown = shown.filter { keys.contains($0.key) }
        stepped = stepped.filter { keys.contains($0.key) }
        held = held.filter { keys.contains($0.key) }
        laid = laid.filter { keys.contains($0.key) }
        changes = changes.filter { keys.contains($0.key) }
        if keys.isEmpty { traffic = nil }
    }

    /// Moves the vehicles on to `tNow` (the engine's clock, s); `clock`: this device's, s. Those far out of view, for which
    /// `near` is false, take turns. `led`: the one the camera goes along with, which moves with the camera only (`step(one:)`).
    func step(
        _ list: [MapVehicle],
        at tNow: Double,
        clock: Double,
        led: String? = nil,
        near: ((CLLocationCoordinate2D) -> Bool)? = nil
    ) {
        frame += 1
        var rows: [VehicleMotion.Picture] = [], keys: [String] = []
        rows.reserveCapacity(list.count)
        for (i, v) in list.enumerated() {
            let s = shown[v.id]
            if s != nil, v.id == led { continue }
            if let s, let near, (i + frame) % 8 != 0, !near(s.coordinate) { continue }
            if let own, own.id == v.id, let placed = own.show(s, tNow) {
                shown[v.id] = placed
            } else {
                rows.append(.init(old: s, hop: v.hop, dt: clock - (stepped[v.id] ?? clock)))
                keys.append(v.id)
            }
            stepped[v.id] = clock
        }
        let active = VehicleMotion.active(rows.map(\.hop), tNow, paths: bodies.paths)
        for i in rows.indices { rows[i].hop = active[i] }
        for (id, s) in zip(keys, VehicleMotion.display(rows, at: tNow, paths: bodies.paths)) { shown[id] = s }
    }
    private func show(_ v: MapVehicle, at tNow: Double, _ clock: Double) -> VehicleMotion.Shown {
        if let own, own.id == v.id, let s = own.show(shown[v.id], tNow) { return s }
        return VehicleMotion.show(
            shown[v.id],
            answer: v.hop,
            at: tNow,
            dt: clock - (stepped[v.id] ?? clock),
            paths: bodies.paths
        )
    }

    /// Moves one on by itself, for the camera that goes along with it: in the frame that is about to be drawn it is where the camera is.
    func step(one v: MapVehicle, at tNow: Double, clock: Double) {
        shown[v.id] = show(v, at: tNow, clock)
        stepped[v.id] = clock
    }

    /// Whether one that is drawn as a mark is in a tunnel, as OpenStreetMap says, and not on a track in the open over it.
    func isUnder(_ v: MapVehicle) -> Bool {
        guard let tunnels, let s = shown[v.id], let m = bodies.middle(
            s.hop,
            share: s.f,
            length: v.make.length,
            before: s.before,
            back: 0
        ) else { return false }
        return isUnder(tunnels, m.at, m.toward, m.ride, m.metres, v.hop.mode)
    }

    /// It fades out where it was thought to be, and will be elsewhere: who is in it is there already.
    func isGoing(_ id: String) -> Bool {
        shown[id]?.change.map { $0 < VehicleMotion.changeS / 2 } == true
    }

    /// The middle of a vehicle as it is drawn: before the platform's or the track's end, or behind the one ahead, not where its times alone would have it. Of a mark that is where they have it.
    /// - Parameter ahead: the place in it that is so many metres further to the front
    func middle(of v: MapVehicle, ahead metres: Double = 0) -> CLLocationCoordinate2D? {
        guard let s = shown[v.id] else { return nil }
        guard drawsBodies || metres != 0 else { return s.eye }
        let h = drawsBodies ? held[v.id] : nil
        guard let m = bodies.middle(
            s.hop, share: s.f, length: h?.len ?? v.make.length, before: s.before, back: (h?.back ?? 0) - metres
        ) else { return s.eye }
        struct Camera: Encodable {
            var at: [Double], toward: [Double], right: Double, rope: [Double]?, share: Double, pan: [[Double]]?
        }
        let query = Camera(
            at: VehicleBodies.point(m.at), toward: VehicleBodies.point(m.toward),
            right: (h?.aside ?? 0) + (h?.pull(m.metres, on: m.ride, time(v.id)) ?? 0),
            rope: h?.rope(m.metres, on: m.ride).map { VehicleBodies.point($0.place) }, share: h?.share ?? 0,
            pan: s.change == nil ? nil : [VehicleBodies.point(s.coordinate), VehicleBodies.point(s.eye)]
        )
        let at: [Double]? = Rules.ask(.vehicleMap, ["camera": query])
        return at.map(VehicleBodies.coordinate) ?? m.at
    }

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
        let dt = placedAt.map { min(1, max(0, clock - $0)) } ?? 0
        placedAt = clock
        var items = list.compactMap { v in
            shown[v.id].map { Item(v: v, s: $0, len: v.make.length, near: false) }
        }
        let radii = items.map { item in
            let s = item.s, h = s.hop
            let limits = [h.way, h.behind, h.onward?.way, s.before?.way].compactMap { $0?.beyond }
                .flatMap { [$0.before, $0.after] }
            return Reach(
                len: item.len,
                mode: h.mode.rawValue,
                limits: limits,
                raised: item.v.make.hangs && decks != nil
            )
        }
        guard let reach: [Double] = Rules.ask(.vehicleMap, ["reach": radii]) else { return [] }
        items = zip(items, reach).compactMap { item, radius in
            var item = item
            let visible = seen(item.s.coordinate, radius)
            item.near = visible == .near
            return visible == .no ? nil : item
        }
        guard let positions = arrange(items, clock) else { return [] }
        let was = held
        held = [:]
        // (a map at rest is drawn four times a second: the first step is no longer than those that follow)
        let ease = (isEasing ? dt : min(dt, 0.05)) / Self.pullS
        isEasing = false
        changes.removeAll(keepingCapacity: true)
        cuts.removeAll(keepingCapacity: true)
        return zip(items, positions).compactMap { item, row in
            var P = item
            let id = P.v.id, u = row.speed
            P.s.change = row.change
            changes[id] = row.change
            cuts[id] = row.cut
            var now = Held(back: row.back, speed: u, inset: row.inset, aside: row.aside, len: P.len)
            if P.v.make.road || P.v.make.hangs {
                // (one that has just come into view is there at once)
                let had = was[id]?.share ?? (decks == nil ? 0 : 1)
                var goal = decks == nil ? 0 : had, deck = was[id]?.deck
                // (until those of the ways it has gone on to are known, the ones it had hold)
                if let decks, !P.near, let l = laid[id]?.placed {
                    let found = Self.deck(l.ride, l.along, decks)
                    (goal, deck) = (found == nil ? 0 : 1, found ?? deck)
                }
                now.share = had + min(max(goal - had, -ease), ease)
                now.deck = now.share > 0 ? deck : nil
                if !P.near, now.share < 1, let l = laid[id]?.placed, let rear = l.along.first?.0,
                   let front = l.along.last?.1, now.isPulled(
                       from: rear,
                       to: front,
                       on: l.ride
                   ) || now.rope(rear, on: l.ride) != nil { isEasing = true }
            }
            held[id] = now
            if P.near { return nil }
            if let l = laid[id], lies(l, P, now, slack: id == exact ? 0 : slack) {
                l.placed.vehicle = P.v
                l.placed.speed = u
                return l.placed
            }
            let lie = row.body?.lie(bodies.paths, P.s.hop.mode)
            goesOn(P.v, lie, decks)
            return lay(P.v, P.s, on: lie, speed: u, clock)
        }
    }

    /// Whether one still lies as it was laid.
    private func lies(_ l: Laid, _ P: Item, _ now: Held, slack: Double) -> Bool {
        // (first what tells most of them apart, and costs nothing)
        let share = l.placed.shown.f - P.s.f,
            gone = abs(share) * l.lenM + abs(l.held.back - now.back) + abs(l.held.inset - now.inset)
        guard gone <= slack, abs(l.held.aside - now.aside) <= slack, l.knowsTunnels == (tunnels != nil), now.pulls(
            like: l.held,
            l.at
        ) else { return false }
        let was = l.placed.shown, s = P.s, cut = cuts[P.v.id]
        // (one that goes over to another track looks otherwise in each frame, wherever it is)
        return was.change == nil && s.change == nil && l.cut?.rear == cut?.rear && l.cut?.front == cut?.front && l
            .placed.vehicle.looks(like: P.v) && VehicleMotion.isSameWay(
                was.hop,
                s.hop
            )
            && was.before?.nextSeq == s.before?.nextSeq && was.before?.way?.path == s.before?.way?.path
    }

    /// One of them where it has gone since, as far behind the one ahead and as far to the side as it was.
    func again(_ p: Placed, decks: Decks? = nil) -> Placed {
        let id = p.vehicle.id
        guard var s = shown[id] else { return p }
        s.change = s.change ?? changes[id]
        let lie = bodies.lie(
            s.hop,
            share: s.f,
            length: p.vehicle.make.length,
            before: s.before,
            back: held[id]?.back ?? 0,
            make: p.vehicle.make,
            aside: held[id]?.aside ?? 0,
            cut: cuts[id].map { [$0.rear, $0.front] }
        )
        goesOn(p.vehicle, lie, decks)
        return lay(p.vehicle, s, on: lie, speed: p.speed, time(p.vehicle.id))
    }

    private static func deck(_ ride: RideWay?, _ along: [(Double, Double)], _ decks: Decks) -> Deck? {
        guard let ride, let rear = along.first?.0, let front = along.last?.1 else { return nil }
        return decks(ride, (rear + front) / 2).map { Deck(heights: $0, ride: ride) }
    }
    /// A bus that has gone on to other ways than it was laid on takes the heights of these, if they are known.
    private func goesOn(_ v: MapVehicle, _ lie: VehicleBodies.Lie?, _ decks: Decks?) {
        guard v.make.road || v.make.hangs, let decks, let lie, lie.ride != laid[v.id]?.placed.ride,
              let found = Self.deck(
                  lie.ride,
                  [(lie.rear, lie.rear + v.make.length)],
                  decks
              ) else { return }
        held[v.id]?.deck = found
    }

    /// Its parts along the way it covers, to the side where it gives way, and which of them are to be seen.
    private func lay(_ v: MapVehicle, _ s: VehicleMotion.Shown, on lie: VehicleBodies.Lie?, speed: Double,
                     _ now: Double) -> Placed
    {
        var p = parts(v, s, on: lie, speed: speed, now)
        stamps += 1
        p.stamp = stamps
        if let h = held[v.id] { laid[v.id] = Laid(
            p,
            held: h,
            cut: cuts[v.id],
            knowsTunnels: tunnels != nil,
            lenM: VehicleMotion.wayLenM(s.hop, paths: bodies.paths),
            at: now
        ) }
        return p
    }

    private func parts(
        _ v: MapVehicle,
        _ s: VehicleMotion.Shown,
        on lie: VehicleBodies.Lie?,
        speed: Double,
        _ now: Double
    ) -> Placed {
        guard let lie else { return Placed(
            vehicle: v,
            shown: s,
            cars: nil,
            speed: speed
        ) }
        var cars = lie.cars, centre = lie.centre
        let along = lie.along
        if let h = held[v.id] {
            let pulled = h.isPulled(from: lie.rear, to: lie.rear + v.make.length, on: lie.ride)
            if pulled || v.make.hangs {
                let query = Adjust(
                    cars: cars.map { [VehicleBodies.point($0.0), VehicleBodies.point($0.1)] },
                    pull: pulled ? along
                        .map { [h.pull($0.0, on: lie.ride, now), h.pull($0.1, on: lie.ride, now)] } : nil,
                    rope: v.make.hangs ? along.indices.map { i in
                        h.rope((along[i].0 + along[i].1) / 2, on: lie.ride).map { r in
                            Cable(at: VehicleBodies.point(r.place), direction: [r.toward.x, r.toward.y],
                                  len: v.make.parts[i], share: h.share)
                        }
                    } : nil
                )
                if let result: Adjusted = Rules.ask(.vehicleMap, ["adjust": query]) {
                    cars = result.cars.map { (VehicleBodies.coordinate($0[0]), VehicleBodies.coordinate($0[1])) }
                    centre = VehicleBodies.coordinate(result.centre)
                }
            }
        }
        let under = v.make.rail ? tunnels.map { t in cars.indices.map { isUnder(
            t,
            cars[$0].0,
            cars[$0].1,
            lie.ride,
            (along[$0].0 + along[$0].1) / 2,
            v.hop.mode
        ) } } : nil
        return Placed(
            vehicle: v,
            shown: s,
            cars: cars,
            ride: lie.ride,
            along: along,
            seen: lie.seen,
            centre: centre,
            tunnel: under ?? [],
            speed: speed
        )
    }

    /// The time one was moved to last, the camera's own too: what glides is where it is then.
    private func time(_ id: String) -> Double {
        max(stepped[id] ?? -.infinity, placedAt ?? -.infinity)
    }

    /// The line a bus drives, with a point every 5 m where it is pulled onto a deck.
    private func onDeck(_ lie: VehicleBodies.Lie, _ h: Held?, _ now: Double) -> [CLLocationCoordinate2D] {
        guard let h, h.share > 0, h.deck?.heights.hasAside == true else { return lie.points }
        struct Samples: Encodable { var points: [[Double]], pull: [Double]? = nil }
        var samples = Samples(points: lie.points.map(VehicleBodies.point))
        guard let metres: [Double] = Rules.ask(.vehicleMap, ["deck": samples]),
              h.isPulled(from: lie.rear, to: lie.rear + metres.last!, on: lie.ride) else { return lie.points }
        samples.pull = metres.map { h.pull(lie.rear + $0, on: lie.ride, now) }
        let points: [[Double]]? = Rules.ask(.vehicleMap, ["deck": samples])
        return points?.map(VehicleBodies.coordinate) ?? lie.points
    }

    private struct Adjust: Encodable {
        var cars: [[[Double]]], pull: [[Double]]?, rope: [Cable?]?
    }
    private struct Cable: Encodable { var at: [Double], direction: [Double], len: Double, share: Double }
    private struct Adjusted: Decodable { var cars: [[[Double]]], centre: [Double] }

    struct Cut: Decodable { var rear: Double, front: Double, at: Double, by: String }
    private struct Reach: Encodable { var len: Double, mode: Int, limits: [Double?], raised: Bool }
    private struct Row: Encodable {
        var id: String, plan: VehicleBodies.Plan, at: [Double], speed: Double, width: Double
        var dep: Double, onward: Double?, change: Double?, own: Bool, near: Bool, deck: [[Double]]?
    }
    private struct Position: Decodable {
        var back: Double, speed: Double, inset: Double, aside: Double, change: Double?
        var cut: Cut?, body: VehicleBodies.Result?
    }
    private struct Probe: Decodable {
        var i: Int, ride: VehicleBodies.Ride?, at: [Double], toward: [Double], metres: Double
    }
    private struct Level: Encodable { var sea: Double?, under: Bool }
    private struct Batch: Encodable {
        var clock: Double, items: [Row], state: String?
        var levels: [[Level]]? = nil, check = true, draw = true
    }
    private struct Answer: Decodable {
        var checks: [[Probe]]?, state: String?, rows: [Position]?
    }

    private func arrange(_ items: [Item], _ clock: Double) -> [Position]? {
        let rows = items.map { item in
            let s = item.s, v = item.v
            var deck: [[Double]]?
            if let h = held[v.id], h.share > 0, h.deck?.heights.hasAside == true,
               let lie = bodies
                   .lie(s.hop, share: s.f, length: item.len, before: s.before, back: h.back, look: h.speed)
            {
                deck = onDeck(lie, h, clock).map(VehicleBodies.point)
            }
            return Row(
                id: v.id, plan: bodies.plan(s.hop, share: s.f, length: item.len, before: s.before, make: v.make),
                at: VehicleBodies.point(s.coordinate), speed: s.speed, width: v.make.width,
                dep: s.hop.dep, onward: s.hop.onward?.dep, change: s.change, own: v.id == own?.id, near: item.near,
                deck: deck
            )
        }
        var batch = Batch(clock: clock, items: rows, state: traffic)
        var result: Answer? = Rules.ask(.vehicleMap, ["arrange": batch])
        if let checks = result?.checks {
            batch.levels = checks.map { pair in pair.map { sample in
                let v = items[sample.i].v, mode = v.hop.mode
                let ride = sample.ride?.resolve(bodies.paths, mode)
                let under = v.make.rail && tunnels.map { isUnder(
                    $0, VehicleBodies.coordinate(sample.at), VehicleBodies.coordinate(sample.toward), ride,
                    sample.metres, mode
                ) } == true
                return Level(sea: v.make.rail ? ride?.sea(at: sample.metres) : nil, under: under)
            } }
            result = Rules.ask(.vehicleMap, ["arrange": batch])
        }
        traffic = result?.state
        return result?.rows
    }

    /// Whether what lies from `a` to `b`, so many metres along its way, is in a tunnel, and not on a track in the open over it.
    private func isUnder(
        _ tunnels: RailTunnels,
        _ a: CLLocationCoordinate2D,
        _ b: CLLocationCoordinate2D,
        _ ride: RideWay?,
        _ metres: Double,
        _ mode: Kante_V1_Mode
    ) -> Bool {
        guard tunnels.isUnder(a, b, mode) else { return false }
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
    /// How strongly they are drawn while the map is zoomed out past `minZoom`, 0…1.
    static func strength(_ zoom: Double) -> Double {
        min(1, max(0, (zoom - (minZoom - 0.25)) * 4))
    }
    /// From here on they are drawn true to size; before, as a badge.
    static let bodyZoom = 15.0
    /// From here on they say where they go.
    static let signZoom = 17.0
    /// Faded when the live data has not come for `dimAfter` seconds, gone after `dropAfter`.
    static let dimAfter = 45.0, dropAfter = 120.0

    /// How much of one is there where the world draws it, in quarters, which are the smoothest to draw, and what it says of that (`Traffic.Coach.flags`). Pale is what is hidden: in the
    /// open one without live data is as solid as any other. Only those that step back from the one that is followed are fainter, and all of them while nothing is heard any more, before they go.
    static func inWorld(_ v: MapVehicle, isAside: Bool, isStale: Bool) -> (share: Double, flags: UInt32) {
        isAside ? (0.25, Traffic.Coach.aside) : isStale ? (0.5, Traffic.Coach.faded) : (1, 0)
    }

    /// The size of a dot before `bodyZoom`, of its full one.
    static func dotScale(_ zoom: Double) -> Double {
        min(1, max(0.6, 1 - 0.3 * (bodyZoom - zoom)))
    }

    /// Points across: true to size, from further away wider, but never so wide that two on tracks beside each other touch.
    static func width(_ make: VehicleMake, zoom: Double, pointsPerMetre: Double) -> Double {
        let most = make.road ? 3.3 : make.width >= 2.8 ? 4.0 : make.width + 0.4 // m from one lane or track to the next
        return max(
            make.width * pointsPerMetre,
            min(5 + min(max((zoom - bodyZoom) * 1.5, 0), 3), most * pointsPerMetre),
            2.5
        )
    }

    /// Which of two lines on a tilted map is nearer where one is before the other: above 0 the first, below 0 the second;
    /// nil: they are beside each other.
    static func nearer(_ a: [CGPoint], _ b: [CGPoint]) -> Double? {
        /// How far down it is at an x: its lowest point there.
        func down(_ l: [CGPoint], _ x: CGFloat) -> CGFloat? {
            var y: CGFloat?
            for (p, q) in zip(l, l.dropFirst()) where min(p.x, q.x) <= x && x <= max(p.x, q.x) {
                let at = p.x == q.x ? max(p.y, q.y) : p.y + (q.y - p.y) * (x - p.x) / (q.x - p.x)
                y = max(y ?? at, at)
            }
            return y
        }
        let low = max(a.map(\.x).min() ?? 0, b.map(\.x).min() ?? 0), high = min(
            a.map(\.x).max() ?? 0,
            b.map(\.x).max() ?? 0
        )
        guard low <= high else { return nil }
        var sum = 0.0, n = 0
        for k in 0 ..< 3 { if let y = down(a, low + (high - low) * (CGFloat(k) + 0.5) / 3), let z = down(
            b,
            low + (high - low) * (CGFloat(k) + 0.5) / 3
        ) { sum += Double(y - z); n += 1 } }
        return n > 0 ? sum : nil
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

    /// And as many more for one that goes so many points a second: as far as it comes between two drawings where nothing else moves.
    static func ahead(_ pointsPerSecond: Double) -> Double {
        0.25 * pointsPerSecond
    }

    /// Seconds for which one that is so many points from the picture need not be laid out: half of what it takes there, for it looks larger the nearer it comes, and may go faster by then; a second at most.
    static func away(_ gap: Double, speed: Double, pointsPerMetre: Double) -> Double {
        let p = (speed + 2) * pointsPerMetre
        return p > 0 ? min(1, max(0, 0.5 * (gap - ahead(p)) / p)) : 0
    }

    /// How many of `n` are looked at `since` seconds after the last ones, so that all have had their turn within a second, however seldom it is drawn.
    static func looks(of n: Int, since: Double) -> Int {
        max(6, Int((Double(n) * min(1, max(0, since))).rounded(.up)))
    }

    /// Points that one moves on the resting map before it is laid out again.
    static let step = 0.25

    /// `f` ≤ 1 darkens, above 1 lightens.
    static func shade(_ hex: UInt32, _ f: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((hex >> shift) & 255)
            return UInt32(min(255, max(0, (f <= 1 ? x * f : x + (255 - x) * (f - 1)).rounded()))) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}
