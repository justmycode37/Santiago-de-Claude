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

    /// The parts of a vehicle that are seen. A train is on one level with all of it: on this one it stays whole, on the level's tracks in here and from there on in its own tunnel, where it is as pale as
    /// all that is under the ground. One on another level goes where this one is open.
    func seen(_ parts: [Traffic.Coach], round zero: LocalFrame) -> [Traffic.Coach] {
        let field = scene.mesh.floors[floor].field, ramp = LineRide.ramp, reach = ramp + LevelRails.beside
        func at(_ v: SIMD3<Float>) -> SIMD2<Double> {
            scene.frame.metres(zero.place(SIMD2(Double(v.x), Double(v.y))))
        }
        let all = parts.map { c in (p: at((c.rear + c.front) / 2), sea: Double(c.rear.z + c.front.z) / 2) },
            isIn = all.map { field.contains($0.p) }
        // Where it is on a track of the station; most of its parts say on which level. One that is under the ground and only comes, or has nearly left, is on that of the track it goes to.
        let votes = parts.indices
            .reduce(into: [Int: Int]()) { n, i in if isIn[i], !parts[i].isBar, let r = scene.rails.rail(
                at: all[i].p,
                sea: all[i].sea
            ) { n[r.floor, default: 0] += 1 } }
        var rail = votes.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key
        if rail == nil, scene.levels[floor].id < 0 {
            rail = parts.flatMap { [$0.rear, $0.front] }.filter { Double($0.z) < scene.sea - 3 }
                .compactMap { scene.rails.nearest(
                    to: at($0),
                    sea: Double($0.z),
                    on: { scene.levels[$0].id < 0 },
                    reach: reach
                ) }.min { $0.away < $1.away }?.floor
        }
        guard rail != nil || isIn.contains(true)
        else { return zip(parts, all).filter { !stands(before: $1.p, $1.sea) }.map(\.0) }
        // (a tram over the square has no track among the station's: that goes by its height)
        guard (rail ?? parts.indices.first { isIn[$0] }.flatMap { i in abs(all[i].sea - up) < 1.5 ? floor : nil }) ==
            floor
        else {
            return parts.indices.compactMap { i in
                guard !isIn[i], !stands(before: all[i].p, all[i].sea) else { return nil }
                var c = parts[i]
                // (softly: at the edge there is none of it)
                let there = min(1, max(0, -field.at(all[i].p) / LevelField.reach))
                c.colour = c.colour & 0xffffff | UInt32(Float(c.colour >> 24) * there) << 24
                return c
            }
        }
        // (each end by itself, and only by where it is: two parts that meet are as high there, and nothing jumps as it goes. The journey's line comes to the level over as many metres)
        func lifted(_ v: SIMD3<Float>) -> SIMD3<Float> {
            guard let r = scene.rails.nearest(to: at(v), sea: Double(v.z), on: { $0 == rail }, reach: reach)
            else { return v }
            let t = max(0, r.away - LevelRails.beside) / ramp
            return SIMD3(v.x, v.y, v.z + Float((r.up - Double(v.z)) * (1 - t * t * (3 - 2 * t))))
        }
        return parts.indices.compactMap { i in
            var c = parts[i]
            if isIn[i], c.isBar { return nil }
            c.flags |= Traffic.Coach.clear
            if rail != nil { c.lies(from: lifted(c.rear), to: lifted(c.front)) }
            return c
        }
    }
}
