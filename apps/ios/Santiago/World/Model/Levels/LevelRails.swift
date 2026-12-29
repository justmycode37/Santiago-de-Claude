import CoreLocation
import Foundation
import simd

/// The tracks of a station, to tell which of its levels a vehicle is on: two stations lie one below the other at Zürich HB, and trains under the ground have no other height than that of their tunnel's survey.
nonisolated struct LevelRails: Sendable {
    typealias XY = SIMD2<Double>
    private struct Rail { var line: [XY], low: XY, high: XY, up: Double, floor: Int }
    private let rails: [Rail]
    /// From where a track ends straight on to where the land is closed again: the station's plan ends before its pit does.
    private var onward: [Rail] = []

    /// - Parameters:
    ///   - lines: each track, metres round the station, as high over the sea as `up`, on that floor
    init(_ lines: [(line: [XY], up: Double, floor: Int)]) {
        rails = lines.compactMap { l in
            guard let a = l.line.first, l.line.count > 1 else { return nil }
            return Rail(
                line: l.line,
                low: l.line.reduce(a, simd_min) - Self.beside,
                high: l.line.reduce(a, simd_max) + Self.beside,
                up: l.up,
                floor: l.floor
            )
        }
    }

    /// - Parameter isOpen: whether the land is open at a place while that floor is looked at
    mutating func lead(out isOpen: (Int, XY) -> Bool) {
        onward = rails.flatMap { r in
            [(r.line[0], r.line[1]), (r.line[r.line.count - 1], r.line[r.line.count - 2])].compactMap { end, before in
                guard end != before, isOpen(r.floor, end) else { return nil }
                let way = simd_normalize(end - before)
                return stride(from: 5.0, through: 200, by: 5).first { !isOpen(r.floor, end + way * $0) }.map { d in
                    let out = end + way * d
                    return Rail(
                        line: [end, out],
                        low: simd_min(end, out) - Self.beside,
                        high: simd_max(end, out) + Self.beside,
                        up: r.up,
                        floor: r.floor
                    )
                }
            }
        }
    }

    /// The track nearest to a place in or before the station, as far as `reach` metres away, and how far that is.
    func nearest(to p: XY, sea: Double, on isOne: (Int) -> Bool,
                 reach: Double) -> (floor: Int, up: Double, away: Double)?
    {
        var best: (cost: Double, floor: Int, up: Double, away: Double)?
        for r in [rails, onward].joined() where isOne(r.floor) && abs(sea - r.up) < Self.over * 2 {
            // (of two stations one below the other it is the one as high)
            let high = abs(sea - r.up) * 2, least = simd_length(simd_max(simd_max(r.low - p, p - r.high), .zero))
            guard least < reach, least + high < best?.cost ?? .infinity else { continue }
            var away = Double.infinity
            for i in 1 ..< r.line.count { away = min(away, Plane.distance(p, r.line[i - 1], r.line[i])) }
            if away < reach, away + high < best?.cost ?? .infinity { best = (away + high, r.floor, r.up, away) }
        }
        return best.map { ($0.floor, $0.up, $0.away) }
    }

    /// Metres a vehicle may be beside its track, and over or under it.
    static let beside = 4.0, over = 6.0

    /// The track a vehicle is on: the nearest, and of two one above the other the one nearer to its height.
    func rail(at p: XY, sea: Double) -> (floor: Int, up: Double)? {
        var best: (cost: Double, floor: Int, up: Double)?
        for r in rails
            where p.x > r.low.x && p.y > r.low.y && p.x < r.high.x && p.y < r.high.y && abs(sea - r.up) < Self.over
        {
            var away = Double.infinity
            for i in 1 ..< r.line.count { away = min(away, Plane.distance(p, r.line[i - 1], r.line[i])) }
            let cost = away + abs(sea - r.up) / 2
            if away < Self.beside, cost < best?.cost ?? .infinity { best = (cost, r.floor, r.up) }
        }
        return best.map { ($0.floor, $0.up) }
    }

    /// The floor of the track nearest to any of these places on the flat map, as far as `reach` metres away.
    func floor(near all: [XY], reach: Double, where isOn: (Int) -> Bool) -> Int? {
        var best = (away: reach, floor: -1)
        for r in [rails, onward].joined() where isOn(r.floor) {
            for p in all where simd_length(simd_max(simd_max(r.low - p, p - r.high), .zero)) < best.away {
                for i in 1 ..< r.line.count {
                    let away = Plane.distance(p, r.line[i - 1], r.line[i])
                    if away < best.away { best = (away, r.floor) }
                }
            }
        }
        return best.floor < 0 ? nil : best.floor
    }

    /// The same on the flat map, where only the place is known, and whether that is in a tunnel.
    func floor(at p: XY, where isOn: (Int) -> Bool) -> Int? {
        var best: (away: Double, floor: Int)?
        for r in rails where p.x > r.low.x && p.y > r.low.y && p.x < r.high.x && p.y < r.high.y && isOn(r.floor) {
            for i in 1 ..< r.line.count {
                let away = Plane.distance(p, r.line[i - 1], r.line[i])
                if away < min(Self.beside, best?.away ?? .infinity) { best = (away, r.floor) }
            }
        }
        return best?.floor
    }
}

/// What of the vehicles is seen while one looks at a level: those on it stand on its tracks, those on the others are not in the way.
nonisolated struct LevelSight {
    let scene: LevelScene, floor: Int
    /// Where the eye is, and how high above the sea; nil: the map lies flat.
    var eye: (place: CLLocationCoordinate2D, height: Double)?
    private var up: Double { scene.sea + scene.levels[floor].z }

    /// Whether something at a place, that high above the sea, is there to be seen.
    func sees(_ c: CLLocationCoordinate2D, sea: Double) -> Bool {
        let p = scene.frame.metres(c)
        guard scene.mesh.floors[floor].field.contains(p) else { return !stands(before: p, sea) }
        return scene.rails.rail(at: p, sea: sea).map { $0.floor == floor } ?? (abs(sea - up) < 1.5)
    }

    /// The same on the flat map, by whether it is in a tunnel.
    func sees(_ c: CLLocationCoordinate2D, isUnder: Bool) -> Bool {
        let p = scene.frame.metres(c)
        guard scene.mesh.floors[floor].field.contains(p) else { return true }
        return scene.rails.floor(at: p) { (scene.levels[$0].id < 0) == isUnder }
            .map { $0 == floor } ?? (!isUnder && scene.levels[floor].id == 0)
    }

    /// Whether what stands on the land there has to go: the land is open there, or it is between the eye and the level.
    func hides(_ c: CLLocationCoordinate2D, land: Double) -> Bool {
        let p = scene.frame.metres(c)
        return scene.mesh.floors[floor].field.contains(p) || stands(before: p, land)
    }

    /// Whether it is between the eye and the level: a tram on the street before a pit (`cutAway` in the shaders).
    private func stands(before p: SIMD2<Double>, _ sea: Double) -> Bool {
        let f = scene.mesh.floors[floor], top = scene.sea + f.top
        guard let eye, sea > top + 0.1, eye.height > sea + 0.1 else { return false }
        let e = scene.frame.metres(eye.place)
        return f.field.contains(e + (p - e) * ((eye.height - top) / (eye.height - sea)))
    }

    /// How much is left so many metres within a level's rim (before it: below 0).
    static func rim(_ inside: Float) -> Float {
        let t = min(1, max(0, (inside + LevelField.soft) / LevelField.soft)); return 1 - t * t * (3 - 2 * t)
    }

    /// How much there is to be seen of what stands there and is on no part of this level, 0…1: all of it as far as the rim, none within, and none of what stands between the eye and the level. The
    /// shaders ask the same for each pixel (`outOf` in `WorldShaders.common`), so a train ends in one soft edge, wherever its coaches begin and end.
    func out(_ p: SIMD2<Double>, sea: Double) -> Float {
        out(p, sea: sea, from: eye.map { scene.frame.metres($0.place) })
    }
    /// - Parameter e: where the eye is on the station's plan
    private func out(_ p: SIMD2<Double>, sea: Double, from e: SIMD2<Double>?) -> Float {
        let f = scene.mesh.floors[floor], top = scene.sea + f.top, own = Self.rim(f.field.at(p))
        guard let eye, let e, sea > top, eye.height > sea + 0.1, eye.height > top + 0.5 else { return own }
        return min(own, Self.rim(f.field.at(e + (p - e) * ((eye.height - top) / (eye.height - sea)))))
    }
    private static let steps = 5
    /// The same of a whole vehicle: the share of its length.
    func out(_ parts: [Traffic.Coach], round zero: LocalFrame) -> Float {
        let e = eye.map { scene.frame.metres($0.place) }
        var sum: Float = 0
        for c in parts { for k in 0 ..< Self.steps {
            let v = c.rear + (c.front - c.rear) * ((Float(k) + 0.5) / Float(Self.steps))
            sum += 1 - c.cut * (1 - out(place(v, zero), sea: Double(v.z), from: e))
        } }
        return parts.isEmpty ? 1 : sum / Float(parts.count * Self.steps)
    }
    /// Whether nothing of a part is to be seen: it need not be drawn.
    func covers(_ c: Traffic.Coach, round zero: LocalFrame) -> Bool {
        let field = scene.mesh.floors[floor].field, n = max(2, Int(simd_distance(c.rear, c.front) / 3))
        guard c.cut >= 1 else { return false }
        return (0 ... n).allSatisfy {
            field.at(place(c.rear + (c.front - c.rear) * (Float($0) / Float(n)), zero)) > c.width / 2 + 1
        }
    }
    private func place(_ v: SIMD3<Float>, _ zero: LocalFrame) -> SIMD2<Double> {
        zero.metres(SIMD2(Double(v.x), Double(v.y)), in: scene.frame)
    }

    /// Which level a vehicle is on, with all of it: that of the track most of its parts are on. One that is under the ground and only comes, or has nearly left, is on that of the track it goes to.
    /// - Returns: its level (nil: it is on none of the station's tracks), and whether that is the one that is looked at
    private func stands(_ parts: [Traffic.Coach], _ zero: LocalFrame) -> (rail: Int?, isHere: Bool) {
        let field = scene.mesh.floors[floor].field, reach = LineRide.ramp + LevelRails.beside
        var votes: [Int: Int] = [:], first: Double?
        for c in parts {
            let m = (c.rear + c.front) / 2, p = place(m, zero)
            guard field.contains(p) else { continue }
            if first == nil { first = Double(m.z) }
            if !c.isBar, let r = scene.rails.rail(at: p, sea: Double(m.z)) { votes[r.floor, default: 0] += 1 }
        }
        var rail = votes.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key
        if rail == nil, scene.levels[floor].id < 0 {
            rail = parts.flatMap { [$0.rear, $0.front] }.filter { Double($0.z) < scene.sea - 3 }
                .compactMap { scene.rails.nearest(
                    to: place($0, zero),
                    sea: Double($0.z),
                    on: { scene.levels[$0].id < 0 },
                    reach: reach
                ) }.min { $0.away < $1.away }?.floor
        }
        // (a tram over the square has no track among the station's: that goes by its height)
        return (rail, rail.map { $0 == floor } ?? first.map { abs($0 - up) < 1.5 } ?? false)
    }

    /// The same on the flat map, where only the places are known, and whether it is in a tunnel.
    func has(_ parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)], isUnder: Bool) -> Bool {
        let field = scene.mesh.floors[floor].field, isOn = { (scene.levels[$0].id < 0) == isUnder }
        var votes: [Int: Int] = [:]
        for (a, b) in parts {
            let p = (scene.frame.metres(a) + scene.frame.metres(b)) / 2
            guard field.contains(p) else { continue }
            if let f = scene.rails.floor(at: p, where: isOn) { votes[f, default: 0] += 1 }
        }
        if let f = votes.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) })?.key { return f == floor }
        // (one that comes in a tunnel is on that of the track it comes to, before any of it is there)
        if isUnder,
           let f = scene.rails.floor(near: parts.flatMap { [scene.frame.metres($0.0), scene.frame.metres($0.1)] },
                                     reach: LineRide.ramp + LevelRails.beside, where: isOn)
        {
            return f == floor
        }
        return !isUnder && scene.levels[floor].id == 0
    }
    /// How much of its length lies beside the level's plan.
    func out(_ parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)]) -> Float {
        let field = scene.mesh.floors[floor].field
        var sum: Float = 0
        for (a, b) in parts {
            let a = scene.frame.metres(a), b = scene.frame.metres(b)
            for k in 0 ..< Self
                .steps { sum += Self.rim(field.at(a + (b - a) * ((Double(k) + 0.5) / Double(Self.steps)))) }
        }
        return parts.isEmpty ? 1 : sum / Float(parts.count * Self.steps)
    }

    /// Whether a vehicle is on the level that is looked at, with all of it.
    func has(_ parts: [Traffic.Coach], round zero: LocalFrame) -> Bool {
        stands(parts, zero).isHere
    }

    /// A vehicle as it is seen where one looks at this level. None of its parts goes: one that is on the level stays whole, on the level's tracks in here and from there on in its own tunnel, where it is as
    /// pale as all that is under the ground; one on another level or on the land is left out within the rim, each pixel by itself.
    /// - Parameter on: how far it counts as being on this level, 0…1: it goes over from one to the other in a moment (`LevelStay`)
    func seen(_ parts: [Traffic.Coach], round zero: LocalFrame, on: Float) -> [Traffic.Coach] {
        guard on > 0 else { return parts }
        let field = scene.mesh.floors[floor].field, rail = stands(parts, zero).rail, ramp = LineRide.ramp,
            reach = ramp + LevelRails.beside
        // (each end by itself, and only by where it is: two parts that meet are as high there, and nothing jumps as it goes. The journey's line comes to the level over as many metres)
        func lifted(_ v: SIMD3<Float>) -> (at: SIMD3<Float>, clear: Float) {
            guard let rail else { return (v, on) }
            guard let r = scene.rails.nearest(to: place(v, zero), sea: Double(v.z), on: { $0 == rail }, reach: reach)
            else { return (v, 0) }
            let t = min(1, max(0, r.away - LevelRails.beside) / ramp), there = Float(1 - t * t * (3 - 2 * t)) * on
            return (SIMD3(v.x, v.y, v.z + Float(r.up - Double(v.z)) * there), there)
        }
        return parts.compactMap { c in
            if c.isBar, on >= 1, field.contains(place((c.rear + c.front) / 2, zero)) { return nil }
            var c = c
            let rear = lifted(c.rear), front = lifted(c.front)
            c.lies(from: rear.at, to: front.at)
            (c.cut, c.clear) = (1 - on, (rear.clear, front.clear))
            return c
        }
    }
}

/// How far a vehicle counts as being on the level that is looked at: it goes over from one to the other as the levels do, in `LevelStay.takes`, whether another level is opened or the train is found to be on another one.
nonisolated struct LevelStay: Equatable, Sendable {
    static let takes = 0.45
    private(set) var on: Float = 0
    private var at: Double?

    /// - Parameters:
    ///   - isNew: the level has only just been opened, and nothing was left out for it before
    /// - Returns: whether it is still on its way
    mutating func go(_ isHere: Bool, isNew: Bool, now: Double) -> Bool {
        let goal: Float = isHere ? 1 : 0
        // (who was not there before is what it is at once)
        guard let last = at ?? (isNew ? now : nil) else { (on, at) = (goal, now); return false }
        // (out of the picture nothing was asked)
        let step = Float(now - last > 1 ? 1 : max(0, now - last) / Self.takes)
        on = on < goal ? min(goal, on + step) : max(goal, on - step)
        at = now
        return on != goal
    }
    /// No level is looked at, nor was one a moment ago.
    mutating func leave(_ now: Double) {
        (on, at) = (0, now)
    }
}
