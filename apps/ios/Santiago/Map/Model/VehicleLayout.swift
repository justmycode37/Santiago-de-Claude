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
        let keys = Set(new.map(\.id))
        return new + old.filter { !keys.contains($0.id) && $0.missed < misses }
            .map { var v = $0; v.missed += 1; return v }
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
        var ride: RideWay?, along: [(Double, Double)] = []
        /// The parts to be seen: of a long train that would lie in another one some are left out at an end.
        var seen = 0 ..< 0
        /// The middle of it as it is drawn: that may be elsewhere than its times say (`VehicleBodies.place`).
        var middle: CLLocationCoordinate2D {
            guard let cars, !cars.isEmpty,
                  case let (a, b) = (cars[(cars.count - 1) / 2].0, cars[cars.count / 2].1)
            else { return shown.coordinate }
            return CLLocationCoordinate2D(
                latitude: (a.latitude + b.latitude) / 2,
                longitude: (a.longitude + b.longitude) / 2
            )
        }
        /// The place in it that is so many metres ahead of its middle, and how many metres along the ways it lies on that is; nil: it is a dot.
        func place(ahead metres: Double) -> (at: CLLocationCoordinate2D, along: Double)? {
            guard let cars, let rear = along.first?.0, let front = along.last?.1, case let m = min(
                front - 0.5,
                max(rear + 0.5, (rear + front) / 2 + metres)
            ) else { return nil }
            // (between two coaches it is in the nearer one)
            let k = along.indices
                .min { max(along[$0].0 - m, m - along[$0].1) < max(along[$1].0 - m, m - along[$1].1) } ?? 0, (
                    a,
                    b
                ) = along[k], u = min(1, max(0, (m - a) / max(0.1, b - a)))
            let (p, q) = cars[k]
            return (
                CLLocationCoordinate2D(latitude: p.latitude + (q.latitude - p.latitude) * u,
                                       longitude: p.longitude + (q.longitude - p.longitude) * u),
                m
            )
        }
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
    var drawsBodies = true { didSet { if !drawsBodies, oldValue { (held, laid, placedAt) = ([:], [:], nil) } } }

    private struct Held {
        var back: Double, speed: Double, inset: Double, aside: Double, len: Double
        /// Of a bus: the heights of its ways, which know where it has to drive beside them to be on a bridge's deck, and how much of that it does, 0…1: none of it on the flat map.
        var deck: Deck?, share = 0.0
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
        var v: MapVehicle, s: VehicleMotion.Shown, len: Double, inset: Double, near: Bool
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
    /// Of two on one track, the one in front.
    private var order: [String: String] = [:]
    private var waits: [String: Wait] = [:]
    /// Metres to the right each is to give way to those that come towards it.
    private var asides: [String: Double] = [:]
    private(set) var cuts: [String: Cut] = [:]
    /// Since when one goes away from behind another one to where its times have it.
    private var passing: [String: Double] = [:]
    /// How far back those start that have just come into view.
    private var fresh: [String: Double] = [:]
    /// Whether a bus in view is going over to its deck or back, which a standing one does as well: frame by frame.
    private(set) var isEasing = false
    private var placedAt: Double?, metAt = -Double.infinity
    private var stepped: [String: Double] = [:]
    private var frame = 0

    private static let roomM = 3.0, moveUp = 6.0, glideUpS = 3.0, lookM = 400.0, brake = 1.2, accel = 1.2
    /// How often is looked who is in whose way (s), and how fast one gives way to the side (m/s).
    private static let lookS = 0.1, giveWay = 0.8, asideM = 1.8, passM = 0.3, cutS = 3.0, levelM = 3.5, crossM = 120.0
    /// One that would wait further behind its times than so many metres does not: what stands in its way is not really there. It fades out and in again where its times have it.
    private static let mostBack = 500.0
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
        passing = passing.filter { keys.contains($0.key) }
        order = order.filter { pair, _ in pair.split(separator: "\n").allSatisfy { keys.contains(String($0)) } }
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
        for (i, v) in list.enumerated() {
            let s = shown[v.id]
            if s != nil, v.id == led { continue }
            if let s, let near, (i + frame) % 8 != 0, !near(s.coordinate) { continue }
            shown[v.id] = show(v, at: tNow, clock)
            stepped[v.id] = clock
        }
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
        var at = s.coordinate
        if drawsBodies {
            // (one that is not laid yet, as after a while in the background, will be there in the frame to come)
            let h = held[v.id]
            if let m = bodies.middle(
                s.hop,
                share: s.f,
                length: h?.len ?? v.make.length,
                before: s.before,
                back: (h?.back ?? 0) - metres
            ) {
                at = Self.aside(
                    m.at,
                    toward: m.toward,
                    (h?.aside ?? 0) + (h?.pull(m.metres, on: m.ride, time(v.id)) ?? 0)
                )
                if let h, let r = h.rope(m.metres, on: m.ride) { at = Self.between(at, r.place, h.share) }
            }
        } else if metres != 0, let m = bodies.middle(
            s.hop,
            share: s.f,
            length: v.make.length,
            before: s.before,
            back: -metres
        ) {
            at = m.at
        }
        guard s.change != nil, case let v = LiveGeo.xy(s.eye, from: s.coordinate) else { return at }
        return LiveGeo.offset(at, east: v.x, north: v.y)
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
        var items: [Item] = []
        items.reserveCapacity(list.count)
        for v in list {
            guard let s = shown[v.id] else { continue }
            // (a cabin may hang a hundred metres above its place on the map, and more)
            let len = v.make.length, d = seen(
                s.coordinate,
                (bodies.isShort(s.hop, length: len, before: s.before) ? len : len / 2) +
                    (v.make.hangs && decks != nil ? 150 : 10)
            )
            if d == .no { continue }
            items.append(Item(
                v: v,
                s: s,
                len: len,
                inset: bodies.inset(s.hop, share: s.f, length: len),
                near: d == .near
            ))
        }
        if clock - metAt >= Self.lookS || clock < metAt || items.contains(where: { held[$0.v.id] == nil }) {
            metAt = clock
            meet(items)
        }
        let was = held
        held = [:]
        // (a map at rest is drawn four times a second: the first step is no longer than those that follow)
        let ease = (isEasing ? dt : min(dt, 0.05)) / Self.pullS
        isEasing = false
        return items.compactMap { item in
            var P = item
            let id = P.v.id
            var back = fresh[id] ?? 0, u = P.s.speed
            if id == own?.id { back = 0 } else if let h = was[id] {
                let (r, ahead) = waits[id].map { ($0.room, $0.speed) } ?? (.infinity, 0)
                let gone = max(0, u * dt + h.inset - P.inset), v = dt > 0 ? gone / dt : u
                // (one that waits for none and lies where its times have it goes along with them, also as they make good what it was behind: that is quicker than one sets off that was held up)
                let accel = waits[id] == nil && h.back < 1 ? VehicleMotion.accelMax : Self.accel
                let free = !r.isFinite ? Double.infinity : r < 0 ? 0 : ahead + (2 * Self.brake * 0.8 * max(0, r - 0.5))
                    .squareRoot()
                u = max(
                    0,
                    h.speed + min(
                        max(min(v + min(Self.moveUp, h.back / Self.glideUpS), free) - h.speed, -Self.brake * 2 * dt),
                        accel * dt
                    )
                )
                let left = h.back + gone - u * dt
                back = max(0, left)
                if left <= 0 { u = v }
                waits[id]?.room += (ahead - u) * dt
            }
            if back > Self.mostBack, passing[id] == nil, P.s.change == nil { passing[id] = clock }
            if let since = passing[id], clock - since >= VehicleMotion.changeS / 2 { (back, u) = (0, P.s.speed) }
            P.s = passes(id, P.s, clock)
            if P.s.change == nil { passing[id] = nil }
            let want = asides[id] ?? 0, before = was[id]?.aside ?? want, aside = before + min(
                max(want - before, -Self.giveWay * dt),
                Self.giveWay * dt
            )
            var now = Held(back: back, speed: u, inset: P.inset, aside: aside, len: P.len)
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
            let lie = bodies.lie(P.s.hop, share: P.s.f, length: P.len, before: P.s.before, back: back > 0.01 ? back : 0)
            goesOn(P.v, lie, decks)
            return lay(P.v, P.s, on: lie, speed: u, clock)
        }
    }

    /// One that goes away from behind another one, as much of it as is seen then.
    private func passes(_ id: String, _ s: VehicleMotion.Shown, _ now: Double) -> VehicleMotion.Shown {
        guard s.change == nil, let since = passing[id], now - since < VehicleMotion.changeS else { return s }
        var s = s
        s.change = max(0, now - since)
        return s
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
        guard let s = shown[p.vehicle.id].map({ passes(p.vehicle.id, $0, time(p.vehicle.id)) }) else { return p }
        let lie = bodies.lie(
            s.hop,
            share: s.f,
            length: p.vehicle.make.length,
            before: s.before,
            back: held[p.vehicle.id]?.back ?? 0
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
        guard let lie, case let body = lie.points, body.count > 1 else { return Placed(
            vehicle: v,
            shown: s,
            cars: nil,
            speed: speed
        ) }
        let cum = LiveGeo.cumKm(body), total = cum[cum.count - 1], scale = total > 0 ? total / v.make.length : 0.001
        var cars: [(CLLocationCoordinate2D, CLLocationCoordinate2D)] = [], along: [(Double, Double)] = [], at = 0.0
        for part in v.make.parts {
            along.append((lie.rear + at, lie.rear + at + part))
            cars.append((
                LiveGeo.pointAt(body, cum, km: at * scale),
                LiveGeo.pointAt(body, cum, km: (at + part) * scale)
            ))
            at += part + v.make.gap
        }
        if let h = held[v.id], case let isPulled = h.isPulled(
            from: lie.rear,
            to: lie.rear + v.make.length,
            on: lie.ride
        ), abs(h.aside) > 0.01 || isPulled {
            func right(_ metres: Double) -> Double {
                h.aside + (isPulled ? h.pull(metres, on: lie.ride, now) : 0)
            }
            for (i, (a, b)) in cars.enumerated() { cars[i] = (
                Self.aside(a, toward: b, right(along[i].0)),
                Self.aside(b, toward: a, -right(along[i].1))
            ) }
        }
        // (over to its rope, as long as it is, and turned as that goes)
        if let h = held[v.id], v.make.hangs {
            for (i, (a, b)) in cars.enumerated() {
                guard let r = h.rope((along[i].0 + along[i].1) / 2, on: lie.ride) else { continue }
                let half = v.make.parts[i] / 2 * r.toward, m = LiveGeo.xy(r.place, from: a)
                cars[i] = (
                    Self.between(a, LiveGeo.offset(a, east: m.x - half.x, north: m.y - half.y), h.share),
                    Self.between(b, LiveGeo.offset(a, east: m.x + half.x, north: m.y + half.y), h.share)
                )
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
        var from = 0, to = cars.count
        if let c = cuts[v.id] {
            // (two are left: a train there is one)
            let part = v.make.length / Double(cars.count)
            from = min(Int((c.rear / part).rounded(.up)), max(0, to - 2))
            to = max(to - Int((c.front / part).rounded(.up)), min(from + 2, to))
        }
        return Placed(
            vehicle: v,
            shown: s,
            cars: cars,
            ride: lie.ride,
            along: along,
            seen: from ..< to,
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
        guard let h, h.share > 0, h.deck?.heights.hasAside == true, lie.points.count > 1 else { return lie.points }
        let cum = LiveGeo.cumKm(lie.points), metres = cum[cum.count - 1] * 1000, n = max(
            1,
            Int((metres / 5).rounded(.up))
        )
        guard h.isPulled(from: lie.rear, to: lie.rear + metres, on: lie.ride) else { return lie.points }
        let places = (0 ... n).map { metres * Double($0) / Double(n) }, points = places.map { LiveGeo.pointAt(
            lie.points,
            cum,
            km: $0 / 1000
        ) }
        return points.indices.map { k in
            let pull = h.pull(lie.rear + places[k], on: lie.ride, now)
            return k < n ? Self.aside(points[k], toward: points[k + 1], pull) : Self.aside(
                points[k],
                toward: points[k - 1],
                -pull
            )
        }
    }

    // MARK: Out of each other's way

    private static func between(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D,
                                _ share: Double) -> CLLocationCoordinate2D
    {
        CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * share,
            longitude: a.longitude + (b.longitude - a.longitude) * share
        )
    }

    /// `p`, as many metres to the right of the way to `q`.
    private static func aside(_ p: CLLocationCoordinate2D, toward q: CLLocationCoordinate2D,
                              _ right: Double) -> CLLocationCoordinate2D
    {
        let v = LiveGeo.xy(q, from: p), l = max(hypot(v.x, v.y), 0.01)
        return LiveGeo.offset(p, east: v.y / l * right, north: -v.x / l * right)
    }

    /// Who waits for whom: metres from its front to where the other lies in its way, that one's speed, and since when that holds.
    /// Metres not shown at its ends, and when that was last needed.
    struct Cut { var rear: Double; var front: Double; var at: Double; var by = "" }
    private struct Wait { var room: Double; var speed: Double; var front: String }

    private static func kind(_ v: MapVehicle) -> Int {
        v.make.road ? 1 : v.hop.mode == .rail ? 2 : v.hop
            .mode == .tram ? 3 : 4 + v.hop.mode.rawValue
    }

    /// When a train leaves the stop it is at or near; nil: that is not known.
    private static func leaves(_ P: Item) -> Double? {
        let h = P.s.hop
        return h.standing ? h.onward?.dep ?? h.dep : P.s.f < 0.5 ? h.dep : h.onward?.dep
    }

    /// The two cars of a funicular beside each other in their loop: the survey has some loops narrower than two cars are, so each goes over to its own side, the right one, by half of what is missing:
    /// never further than one sees, and softly, as it looks a little ahead and back.
    private func pass(_ cars: [Item]) {
        for (n, A) in cars.enumerated() { for B in cars.dropFirst(n + 1) {
            let reach = max(4, max(A.s.speed, B.s.speed) * 1.5), wide = (A.v.make.width + B.v.make.width) / 2 + 0.05
            guard LiveGeo.distM(A.s.coordinate, B.s.coordinate) < (A.len + B.len) / 2 + 2 * reach + 2 else { continue }
            func ends(_ P: Item, _ on: Double) -> [SIMD2<Double>]? {
                let share = P.s.hop.standing ? P.s.f : min(
                    1,
                    max(0, P.s.f + on / VehicleMotion.wayLenM(P.s.hop, paths: bodies.paths))
                )
                guard let l = bodies.body(
                    P.s.hop,
                    share: share,
                    length: P.len,
                    before: P.s.before,
                    back: held[P.v.id]?.back ?? 0
                ), l.count > 1 else { return nil }
                return [l[0], l[l.count - 1]]
                    .map { let p = LiveGeo.xy($0, from: A.s.coordinate); return SIMD2(p.x, p.y) }
            }
            func away(_ p: SIMD2<Double>, _ l: [SIMD2<Double>]) -> Double {
                let d = l[1] - l[0]; return simd_distance(
                    p,
                    l[0] + d * min(1, max(0, simd_dot(p - l[0], d) / max(simd_length_squared(d), 0.01)))
                )
            }
            for k in -4 ... 4 {
                let x = Double(k) / 4
                guard let a = ends(A, x * reach), let b = ends(B, x * reach) else { continue }
                let missing = wide - min(away(a[0], b), away(a[1], b), away(b[0], a), away(b[1], a))
                // (nearer still they are on one track: the car that has come and the same one that goes back, in a station)
                guard missing > 0, missing < 1.5 else { continue }
                let by = min(Self.passM, missing / 2) * (1 + cos(.pi * x)) / 2
                for P in [A, B] { asides[P.v.id] = max(asides[P.v.id] ?? 0, by) }
            }
        } }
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

    /// Looks at the vehicles near each other, along the ways they really take: round curves, over switches and crossings. Of two
    /// in the same place the later one waits; two that come towards each other on one line each keep to their left (rails) or
    /// right (roads).
    /// Whether one goes over the other's track from one side to the other, as over points, and does not lie along it: a short piece, on which the other one is first to its one side and then to its other.
    private static func crosses(_ c: VehicleTrack.Contact) -> Bool {
        c.to - c.from < crossM && c.right.upperBound - c
            .right.lowerBound > 2
    }

    private func meet(_ items: [Item]) {
        waits = [:]
        asides = [:]
        cuts = cuts.filter { metAt - $0.value.at < Self.cutS }
        pass(items.filter { $0.v.hop.mode == .funicular })
        guard let zero = items.first?.s.coordinate else { return }
        let kx = LiveGeo.kx(at: zero.latitude), ky = LiveGeo.mPerDeg
        let tracks: [(n: Int, kind: Int, track: VehicleTrack, ride: RideWay?, rear: Double)] = items.indices
            .compactMap { n in
                let P = items[n]
                // (a funicular's two cars have a track each in their loop, `FunicularTracks`, and may be closer there than any others: none waits, `pass`)
                guard P.v.make.rail || P.v.make.road, P.v.hop.mode != .funicular else { return nil }
                let h = held[P.v.id], u = h?.speed ?? P.s.speed, look = min(
                    Self.lookM,
                    u * u / (2 * Self.brake * 0.8) + 25
                )
                guard let lie = bodies.lie(
                    P.s.hop,
                    share: P.s.f,
                    length: P.len,
                    before: P.s.before,
                    back: h?.back ?? 0,
                    ahead: look
                ) else { return nil }
                return VehicleTrack(
                    onDeck(lie, h, metAt).map { SIMD2(
                        ($0.longitude - zero.longitude) * kx,
                        ($0.latitude - zero.latitude) * ky
                    ) },
                    body: P.len,
                    width: P.v.make.width
                )
                .map { (n, Self.kind(P.v), $0, lie.ride, lie.rear) }
            }
        var pairs: [(rear: String, front: String, gap: Double)] = [], kept: [String: String] = [:]
        func wait(_ r: Item, for f: Item, _ gap: Double, _ turn: Double) {
            if r.v.id == own?.id { return }
            pairs.append((r.v.id, f.v.id, gap))
            let w = Wait(
                room: gap - Self.roomM,
                speed: turn > 0.5 ? held[f.v.id]?.speed ?? f.s.speed : 0,
                front: f.v.id
            )
            if w.room < waits[r.v.id]?.room ?? .infinity { waits[r.v.id] = w }
        }
        /// What of a long train lies in another is not shown: how many coaches it has is not known anyway.
        func shorten(_ A: Item, _ a: VehicleTrack.Contact?, _ B: Item?, _ b: VehicleTrack.Contact?, by: String) {
            var best: (id: String, cut: Cut, share: Double)?
            for case let (P?, c?) in [(Optional(A), a), (B, b)]
                where P.v.id != own?.id && P.v.hop.mode == .rail && held[P.v.id] != nil && c.from < P.len - 1
            {
                let front = P.len - c.from, rear = min(c.to, P.len), least = min(front, rear), share = least / P.len
                if share < best?.share ?? .infinity { best = (
                    P.v.id,
                    front <= rear ? Cut(rear: 0, front: front, at: metAt) : Cut(rear: rear, front: 0, at: metAt),
                    share
                ) }
            }
            guard let best else { return }
            let was = cuts[best.id]
            cuts[best.id] = Cut(
                rear: max(best.cut.rear, was?.rear ?? 0),
                front: max(best.cut.front, was?.front ?? 0),
                at: metAt,
                by: by
            )
        }
        for (i, j) in VehicleTrack.close(tracks.map { ($0.kind, $0.track) }) {
            guard let m = tracks[i].track.meeting(tracks[j].track), let c = m.a ?? m.b else { continue }
            // (one under the ground and one above it do not meet, nor two at other heights there)
            if tracks[i].kind > 1, let x = tracks[i].ride?.sea(at: tracks[i].rear + (m.a?.from ?? m.b?.there ?? 0)),
               let y = tracks[j].ride?.sea(at: tracks[j].rear + (m.a?.there ?? m.b?.from ?? 0))
            {
                if abs(x - y) > Self.levelM { continue }
            } else if tracks[i].kind > 1, let tunnels {
                func isUnder(_ n: Int, _ s: Double) -> Bool {
                    let (t, P) = (tracks[n].track, items[tracks[n].n])
                    func place(_ s: Double) -> CLLocationCoordinate2D {
                        let p = t.at(s); return .init(
                            latitude: zero.latitude + p.y / ky,
                            longitude: zero.longitude + p.x / kx
                        )
                    }
                    return self.isUnder(
                        tunnels,
                        place(s),
                        place(min(s + 10, t.reach)),
                        tracks[n].ride,
                        tracks[n].rear + s,
                        P.v.hop.mode
                    )
                }
                let s = m.a?.from ?? m.b?.there ?? 0, t = m.a?.there ?? m.b?.from ?? 0
                if isUnder(i, s) != isUnder(j, t) { continue }
            }
            let A = items[tracks[i].n], B = items[tracks[j].n], a = A.v.id, b = B.v.id,
                apart = (A.v.make.width + B.v.make.width) / 2 + 0.2
            // to the side: how far the first has to be to the right or left of the other for all of it to be clear
            // (seen from the other one, that lies on its right when they come towards each other, and else on its left)
            let side = m.a != nil || c.turn < 0 ? c.right : -c.right.upperBound ... -c.right.lowerBound
            let toRight = apart + side.upperBound, toLeft = apart - side.lowerBound
            let goesRight = abs(toRight - toLeft) < 0.8 ? A.v.make.road : toRight < toLeft,
                by = (goesRight ? toRight : -toLeft) / 2
            // Two trains whose ways cross where they come towards each other, in front of a station: the one that is there first goes, the other one waits before that place, as at a signal. (Where they do
            // not part again none of them could go on.) On the open line both directions are often drawn on one line, or it has a single track: there none waits.
            if c.deep, c.turn < -0.85, tracks[i].kind == 2, [m.a, m.b].allSatisfy({ $0.map(Self.crosses) ?? true }) {
                let key = a < b ? "\(a)\n\(b)" : "\(b)\n\(a)", x = m.a.map { $0.from - A.len },
                    y = m.b.map { $0.from - B.len }
                var front: String?
                if m.ahead, let p = m.a, let q = m.b, let x, let y {
                    if p.to < tracks[i].track.reach - 1,
                       q.to < tracks[j].track.reach - 1
                    { front = order[key] ?? (x / max(
                        A.s.speed,
                        1
                    ) <= y / max(B.s.speed, 1) ? a : b) }
                } else if let x, y == nil, x > 0 { front = b } else if let y, x == nil, y > 0 { front = a }
                // (the one the phone is in never waits)
                if front != nil, a == own?.id || b == own?.id { front = own!.id }
                if let front {
                    kept[key] = front
                    if front == b, let x { wait(A, for: B, x, c.turn) } else if front == a, let y { wait(
                        B,
                        for: A,
                        y,
                        c.turn
                    ) }
                    continue
                }
            }
            if !c.deep || c.turn < -0.85 {
                if abs(by) <= Self.asideM {
                    // (all of it by the other one, where the phone is in one of them)
                    let (x, y) = a == own?.id ? (0.0, 2.0) : b == own?.id ? (2, 0) : (1, 1)
                    if abs(by * x) > abs(asides[a] ?? 0) { asides[a] = by * x }
                    if abs(by * y) > abs(asides[b] ?? 0) { asides[b] = (c.turn < 0 ? by : -by) * y }
                } else if !m.ahead {
                    shorten(A, m.a, B, m.b, by: a + " " + b)
                }
                continue
            }
            let key = a < b ? "\(a)\n\(b)" : "\(b)\n\(a)", x = m.a.map { $0.from - A.len },
                y = m.b.map { $0.from - B.len }
            var front: String
            switch (x, y) {
            case (_?, nil): front = b
            case (nil, _?): front = a
            case let (x?, y?):
                if let was = order[key] { front = was }
                else if m.ahead { front = x / max(A.s.speed, 1) <= y / max(B.s.speed, 1) ? a : b }
                else { front = x >= y ? b : a } // (the one that is the shorter way out of it goes back)
                if !m.ahead, abs(x - y) > (A.len + B.len) / 4 { front = x >= y ? b : a }
                // (two trains at one platform, one after the other: the one that leaves first is in front, however long the other is)
                else if !m.ahead, c.turn > 0.5, A.v.make.rail, let p = Self.leaves(A), let q = Self.leaves(B),
                        abs(p - q) > 5 { front = p < q ? a : b }
            default: continue
            }
            // (nobody stands in the way of the one the phone is in: what comes the other way or stands there is behind it, or out of the picture where it would lie in it)
            if a == own?.id || b == own?.id {
                kept[key] = own!.id
                if front != own!.id { a == front ? shorten(A, m.a, nil, nil, by: own!.id) : shorten(
                    B,
                    m.b,
                    nil,
                    nil,
                    by: own!.id
                ) }
                front = own!.id
            }
            kept[key] = front
            if front == b { if let x { wait(A, for: B, x, c.turn); shorten(A, m.a, nil, nil, by: b) } }
            else if let y { wait(
                B,
                for: A,
                y,
                c.turn
            ); shorten(B, m.b, nil, nil, by: a) }
        }
        order = kept
        // three that wait for each other in a ring: one of them goes
        for id in waits.keys.sorted() {
            var at = id, n = 0
            while let next = waits[at]?.front, n < 6 { at = next; n += 1; if at == id { waits[id] = nil; break } }
        }
        // one that comes into view behind another starts behind it
        fresh = [:]
        for P in items where held[P.v.id] == nil { fresh[P.v.id] = 0 }
        if !fresh.isEmpty {
            for _ in 0 ..< 4 { for p in pairs { if let was = fresh[p.rear] { fresh[p.rear] = max(
                was,
                Self.roomM - p.gap + (fresh[p.front] ?? 0)
            ) } } }
        }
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
        free || since >= (p <= 4 ? 0.25 : max(0.5 / p, p <= 20 && !tilted ? 0.05 : least)) - 0.004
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
