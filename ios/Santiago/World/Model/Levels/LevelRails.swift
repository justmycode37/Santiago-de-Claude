import CoreLocation
import Foundation
import simd

/// The tracks of a station, to tell which of its levels a vehicle is on: two stations lie one below the other at Zürich HB, and trains under the ground have no other height than that of their tunnel's survey.
nonisolated struct LevelRails: Sendable {
    typealias XY = SIMD2<Double>
    private struct Rail { var line: [XY], low: XY, high: XY, up: Double, floor: Int }
    private let rails: [Rail]

    /// - Parameters:
    ///   - lines: each track, metres round the station, as high over the sea as `up`, on that floor
    init(_ lines: [(line: [XY], up: Double, floor: Int)]) {
        rails = lines.compactMap { l in
            guard let a = l.line.first, l.line.count > 1 else { return nil }
            return Rail(line: l.line, low: l.line.reduce(a, simd_min) - Self.beside, high: l.line.reduce(a, simd_max) + Self.beside, up: l.up, floor: l.floor)
        }
    }

    /// Metres a vehicle may be beside its track, and over or under it.
    static let beside = 4.0, over = 6.0

    /// The track a vehicle is on: the nearest, and of two one above the other the one nearer to its height.
    func rail(at p: XY, sea: Double) -> (floor: Int, up: Double)? {
        var best: (cost: Double, floor: Int, up: Double)?
        for r in rails where p.x > r.low.x && p.y > r.low.y && p.x < r.high.x && p.y < r.high.y && abs(sea - r.up) < Self.over {
            var away = Double.infinity
            for i in 1..<r.line.count { away = min(away, Plane.distance(p, r.line[i - 1], r.line[i])) }
            let cost = away + abs(sea - r.up) / 2
            if away < Self.beside, cost < best?.cost ?? .infinity { best = (cost, r.floor, r.up) }
        }
        return best.map { ($0.floor, $0.up) }
    }

    /// The same on the flat map, where only the place is known, and whether that is in a tunnel.
    func floor(at p: XY, where isOn: (Int) -> Bool) -> Int? {
        var best: (away: Double, floor: Int)?
        for r in rails where p.x > r.low.x && p.y > r.low.y && p.x < r.high.x && p.y < r.high.y && isOn(r.floor) {
            for i in 1..<r.line.count {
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
        return scene.rails.floor(at: p) { (scene.levels[$0].id < 0) == isUnder }.map { $0 == floor } ?? (!isUnder && scene.levels[floor].id == 0)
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

    /// Metres along a train over which it comes from its own height to that of the level's tracks.
    private static let ramp = 80.0

    /// The parts of a vehicle that are seen. A train is on one level with all of it: on this one it stays whole, on the level's tracks in here and from there on in its own tunnel, where it is as pale as
    /// all that is under the ground. One on another level goes where this one is open.
    func seen(_ parts: [Traffic.Coach], round zero: LocalFrame) -> [Traffic.Coach] {
        let field = scene.mesh.floors[floor].field
        func at(_ v: SIMD3<Float>) -> SIMD2<Double> { scene.frame.metres(zero.place(SIMD2(Double(v.x), Double(v.y)))) }
        let all = parts.map { c in (p: at((c.rear + c.front) / 2), sea: Double(c.rear.z + c.front.z) / 2) }, isIn = all.map { field.contains($0.p) }
        guard isIn.contains(true) else { return zip(parts, all).filter { !stands(before: $1.p, $1.sea) }.map(\.0) }
        // Where it is on a track of the station; most of its parts say on which level.
        let rails = parts.indices.map { i in isIn[i] && !parts[i].isBar ? scene.rails.rail(at: all[i].p, sea: all[i].sea) : nil }
        let votes = rails.reduce(into: [Int: Int]()) { if let r = $1 { $0[r.floor, default: 0] += 1 } }
        // (a tram over the square has no track among the station's, nor has a train's end that is just leaving it: those go by their height)
        let own = votes.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key ?? parts.indices.first { isIn[$0] }.flatMap { i in abs(all[i].sea - up) < (scene.levels[floor].id < 0 ? 3 : 1.5) ? floor : nil }
        guard own == floor else {
            return parts.indices.compactMap { i in
                guard !isIn[i], !stands(before: all[i].p, all[i].sea) else { return nil }
                var c = parts[i]
                // (softly: at the edge there is none of it)
                let there = min(1, max(0, -field.at(all[i].p) / LevelField.reach))
                c.colour = c.colour & 0xffffff | UInt32(Float(c.colour >> 24) * there) << 24
                return c
            }
        }
        let known = parts.indices.compactMap { i in rails[i].flatMap { $0.floor == floor ? (i, $0.up - all[i].sea) : nil } }
        return parts.indices.compactMap { i in
            var c = parts[i]
            if isIn[i], c.isBar { return nil }
            c.flags |= Traffic.Coach.clear
            guard let near = known.min(by: { abs($0.0 - i) < abs($1.0 - i) }) else { return c }
            if near.0 == i, let r = rails[i] { c.lies(from: SIMD3(c.rear.x, c.rear.y, Float(r.up)), to: SIMD3(c.front.x, c.front.y, Float(r.up))); return c }
            // (each end by itself: two parts that meet are as high there)
            func lifted(_ v: SIMD3<Float>) -> SIMD3<Float> {
                let t = min(1, max(0, simd_distance(at(v), all[near.0].p) - 12) / Self.ramp)
                return SIMD3(v.x, v.y, v.z + Float(near.1 * (1 - t * t * (3 - 2 * t))))
            }
            c.lies(from: lifted(c.rear), to: lifted(c.front))
            return c
        }
    }
}
