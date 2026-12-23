import CoreLocation
import Foundation
import simd

/// A vehicle at a moment, as the world draws it: whoever knows the vehicles makes these (`VehicleFeed`).
nonisolated struct WorldVehicle: Sendable {
    /// One part of it, from its rear to its front.
    struct Car: Sendable { var rear: CLLocationCoordinate2D, front: CLLocationCoordinate2D, isUnder = false }

    var id: String
    var place: CLLocationCoordinate2D
    /// Empty: it is only a dot.
    var cars: [Car] = []
    /// Metres.
    var width = 2.5, height = 3.2
    /// Driver's cabs: a rounded end with a windscreen.
    var cabAtRear = false, cabAtFront = true
    /// The line's colour on the light map and on the dark one.
    var colour: UInt32 = 0, darkColour: UInt32 = 0
    /// How strongly it is seen, and what is written over it.
    var alpha = 1.0, wordsAlpha = 1.0
    /// Metres a second.
    var speed = 0.0
    /// Metres its way climbs on a metre at most: a railway does not go up and down with every edge of the land.
    var steepest = 0.12
    /// It runs on rails: in stations these have a height of their own.
    var onRails = false
    /// What `WorldVehicles.picture` draws for it: its dot, its line, and where it goes ("": nothing).
    var dot = "", badge = "", sign = ""
    /// The one that is followed or open: over all others.
    var isChosen = false
}

/// Where the vehicles are between two moments: all of them are worked out for a moment ahead, and the graphics chip moves them there.
nonisolated struct VehicleMoves {
    /// Seconds between two moments: on the tightest curve of a tram the straight line between them is 3 cm off.
    static let span = 0.5
    /// How much longer they go on straight ahead when the next moment is late, of a span.
    static let over = 0.3

    struct Posed {
        var v: WorldVehicle
        /// Metres above the sea under the rear and the front of each part, and under its place.
        var ups: [SIMD2<Float>], up: Float
        /// How much higher it counts as being than what hides it (`WorldContext.before`).
        var before: Float = 0.7
        /// It has just come, or is about to go.
        var isGhost = false
    }
    struct Moment { var time: Double, all: [String: Posed] }

    /// `Car` in the shader.
    struct Car: Equatable {
        /// Metres round the origin: x and y at the first moment, then at the second.
        var rear: SIMD4<Float>, front: SIMD4<Float>
        /// Above the origin's height: rear and front at the first moment, then at the second.
        var ups: SIMD4<Float>
        /// Half its width, its height, metres of its nose at the rear and at the front.
        var body: SIMD4<Float>
        /// Its colour; how strongly it is seen at the first moment. (The second is in `more`.)
        var colour: SIMD4<Float>
        /// y: metres it counts as higher (`forward`); z: 1 for the chosen one; w: more metres, for what is seen of it through a house.
        var more: SIMD4<Float>
    }

    private(set) var from: Moment?, to: Moment?

    /// The next moment is known. The one before it is where they are now: nothing jumps, whether it comes early or late.
    mutating func next(_ list: [Posed], at time: Double, now: Double) {
        var all = Dictionary(list.map { ($0.v.id, $0) }, uniquingKeysWith: { a, _ in a })
        // (after a pause there is no way from there to here worth showing)
        guard let to, now - to.time < 2 else { (from, to) = (nil, Moment(time: time, all: all)); return }
        let share = self.share(now)
        var start: [String: Posed] = [:]
        for (id, b) in to.all where !b.isGhost || all[id] != nil {
            start[id] = from?.all[id].map { Self.mix($0, b, share) } ?? b
            if all[id] == nil { var gone = b; (gone.isGhost, gone.v.alpha, gone.v.wordsAlpha) = (true, 0, 0); all[id] = gone }
        }
        for (id, b) in all where start[id] == nil { var new = b; (new.v.alpha, new.v.wordsAlpha) = (0, 0); start[id] = new }
        (from, self.to) = (Moment(time: now, all: start), Moment(time: time, all: all))
    }

    /// The heights of a way over the land under it (`ups` at places `along` it, metres): nowhere steeper than it can be, and rather over
    /// a dip than through a rise.
    static func eased(_ ups: [Float], along: [Double], steepest: Double) -> [Float] {
        ups.indices.map { i in ups.indices.reduce(ups[i]) { max($0, ups[$1] - Float(abs(along[$1] - along[i]) * steepest)) } }
    }

    mutating func clear() { (from, to) = (nil, nil) }

    /// How far from the first moment to the second it is.
    func share(_ now: Double) -> Double {
        guard let from, let to, to.time > from.time else { return 1 }
        return min(1 + Self.over, max(0, (now - from.time) / (to.time - from.time)))
    }

    /// Whether anything on the way to the second moment is seen: a vehicle that moves, comes or goes.
    var isMoving: Bool {
        guard let from, let to else { return false }
        return to.all.contains { id, b in
            guard let a = from.all[id] else { return true }
            return a.v.place.latitude != b.v.place.latitude || a.v.place.longitude != b.v.place.longitude || a.v.alpha != b.v.alpha || a.v.wordsAlpha != b.v.wordsAlpha
        }
    }
    var fastest: Double { to?.all.values.reduce(0) { max($0, $1.isGhost ? 0 : $1.v.speed) } ?? 0 }

    /// Where one is, and how high the ground is under it.
    func spot(of id: String, at now: Double) -> (place: CLLocationCoordinate2D, up: Double)? {
        guard let b = to?.all[id], !b.isGhost else { return nil }
        guard let a = from?.all[id] else { return (b.v.place, Double(b.up)) }
        let t = share(now)
        return (Self.mix(a.v.place, b.v.place, t), Self.mix(Double(a.up), Double(b.up), t))
    }

    // MARK: For the graphics chip

    /// The parts of all vehicles: first those that are solid all the way, then those one sees through, and the chosen one's again:
    /// what is hidden of it shines through whatever stands before it.
    func cars(round f: LocalFrame, height: Double, dark: Bool) -> (all: [Car], solid: Int, hidden: Int) {
        guard let to else { return ([], 0, 0) }
        var solid: [Car] = [], glass: [Car] = [], hidden: [Car] = []
        func xy(_ p: CLLocationCoordinate2D) -> SIMD2<Float> { SIMD2<Float>(f.metres(p)) }
        for (id, b) in to.all.sorted(by: { $0.key < $1.key }) {
            let a = from?.all[id].flatMap { $0.v.cars.count == b.v.cars.count ? $0 : nil } ?? b
            let hex = dark ? b.v.darkColour : b.v.colour, n = b.v.cars.count
            let colour = SIMD3(Float(hex >> 16 & 0xff), Float(hex >> 8 & 0xff), Float(hex & 0xff)) / 255
            for i in 0..<n {
                let p = a.v.cars[i], q = b.v.cars[i], r0 = xy(p.rear), f0 = xy(p.front), r1 = xy(q.rear), f1 = xy(q.front)
                let base = Float(height), u0 = a.ups[i] - base, u1 = b.ups[i] - base
                let s0 = Float(a.v.alpha * (p.isUnder ? 0.4 : 1)), s1 = Float(b.v.alpha * (q.isUnder ? 0.4 : 1))
                let c = Car(rear: SIMD4(lowHalf: r0, highHalf: r1), front: SIMD4(lowHalf: f0, highHalf: f1), ups: SIMD4(lowHalf: u0, highHalf: u1),
                            body: SIMD4(Float(b.v.width / 2), Float(b.v.height), i == 0 && b.v.cabAtRear ? 1.6 : 0.12, i == n - 1 && b.v.cabAtFront ? 1.6 : 0.12),
                            colour: SIMD4(colour, s0), more: SIMD4(s1, b.before, b.v.isChosen ? 1 : 0, 0))
                if s0 == 1, s1 == 1 { solid.append(c) } else { glass.append(c) }
                // (higher than itself: neither its own parts nor a train beside it count as hiding it)
                if b.v.isChosen { var h = c; h.more.w = Float(b.v.height) + 1.5; hidden.append(h) }
            }
        }
        return (solid + glass + hidden, solid.count, hidden.count)
    }

    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private static func mix(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ t: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: mix(a.latitude, b.latitude, t), longitude: mix(a.longitude, b.longitude, t))
    }
    private static func mix(_ a: Posed, _ b: Posed, _ t: Double) -> Posed {
        var out = b
        let level = min(1, t), tf = Float(t)
        out.v.place = mix(a.v.place, b.v.place, t)
        (out.v.alpha, out.v.wordsAlpha) = (mix(a.v.alpha, b.v.alpha, level), mix(a.v.wordsAlpha, b.v.wordsAlpha, level))
        out.up = a.up + (b.up - a.up) * tf
        guard a.v.cars.count == b.v.cars.count else { return out }
        for i in out.v.cars.indices {
            out.v.cars[i].rear = mix(a.v.cars[i].rear, b.v.cars[i].rear, t)
            out.v.cars[i].front = mix(a.v.cars[i].front, b.v.cars[i].front, t)
            out.ups[i] = a.ups[i] + (b.ups[i] - a.ups[i]) * tf
        }
        return out
    }

    /// Seconds until the next picture is worth it while the map stands still; nil: nothing moves.
    /// - Parameter pace: points a second of the fastest one
    static func pause(pace: Double) -> Double? {
        if pace <= 0.05 { return nil }
        // (each picture at rest is a whole frame of the map: half a point is not seen, and 30 a second are smooth)
        return min(0.25, max(1.0 / 30, 0.6 / pace))
    }
}
