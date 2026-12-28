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
            return Rail(
                line: l.line,
                low: l.line.reduce(a, simd_min) - Self.beside,
                high: l.line.reduce(a, simd_max) + Self.beside,
                up: l.up,
                floor: l.floor
            )
        }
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

    /// The parts of a vehicle that are seen, each on its rails.
    func seen(_ parts: [Traffic.Coach], round zero: LocalFrame) -> [Traffic.Coach] {
        let field = scene.mesh.floors[floor].field
        func at(_ v: SIMD3<Float>) -> SIMD2<Double> {
            scene.frame.metres(zero.place(SIMD2(Double(v.x), Double(v.y))))
        }
        var out: [Traffic.Coach] = []
        for c in parts {
            let p = at((c.rear + c.front) / 2)
            guard field.contains(p)
            else { if !stands(before: p, Double(c.rear.z + c.front.z) / 2) { out.append(c) }; continue }
            guard !c.isBar else { continue }
            var on = c
            on.flags |= Traffic.Coach.clear
            let sea = Double(c.rear.z + c.front.z) / 2
            // (a tram over the square has no track among the station's)
            guard let r = scene.rails.rail(at: p, sea: sea) else { if abs(sea - up) < 1.5 { out.append(on) }; continue }
            guard r.floor == floor else { continue }
            on.lies(from: SIMD3(c.rear.x, c.rear.y, Float(r.up)), to: SIMD3(c.front.x, c.front.y, Float(r.up)))
            out.append(on)
        }
        return out
    }
}
