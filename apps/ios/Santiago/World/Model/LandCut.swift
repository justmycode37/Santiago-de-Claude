import CoreLocation
import Foundation
import simd

/// A place where the drawn land is not swisstopo's: inside a polygon it is never higher than `most` and never lower than `least`. For landmarks: the land's mesh has a false
/// hump under the hollow pavilion of the Sphinx, and some stations were rebuilt after the scan. The polygons come with the landmarks (`landmarks.json`). And for the mouths of tunnels
/// (`TunnelCuts`): the way in lies free up to the front, and right behind that the land steps up; the step itself is left out of the picture where one looks in.
///
/// The tile gets new points along the polygon and along a line `ramp` outside of it; between the two the land goes steeply from one height to the other. So the mesh stays
/// closed, the cut has a sharp edge, and the land's height, the trees and the houses all see it.
nonisolated struct LandCut: Sendable {
    let most: Double?, least: Double?
    /// Both may rise: metres for each metre east and north, from this place of Mercator's square on.
    let from: SIMD2<Double>, slope: SIMD2<Double>
    /// On Mercator's square, and the same with the ramp round it.
    let inner: [SIMD2<Double>], outer: [SIMD2<Double>]
    let rect: MercatorRect
    /// What is not drawn of the land, a part of the ramp: nothing, or four corners, from the foot's left one to the right, and then the head's, a little (`brim`) beyond the ramp's two ends. (It is there all the same for whoever asks how high the land is.)
    let mouth: [SIMD2<Double>]
    /// Metres above the sea of what is built before that: the land behind it begins no higher, so that none is missing over it.
    let crown: Double
    /// How steep land may have been to keep its light where it is moved (as `LandMesh.Point.lean`, 0…1): earth over a tunnel is as light as the slope it is a part of, or it would be a patch on that. Steeper than that it was the front itself,
    /// and what is there now has the light of `slope`.
    let keeps: Double
    /// The way in begins as light as the land before it (`light`, in the place of `keeps`), and gets its own light from there on: where it begins on Mercator's square, and which part of that a step there is. Else a lighter strip would begin at its edge, and where some of its points are lowered and some are not it would be torn.
    let fade: (at: SIMD2<Double>, step: SIMD2<Double>)?
    static let light = 0.4
    /// What it takes away stays in the tile as a lid over it (`LandMesh.lids`), which is drawn until something else stands there: a gallery, whose roof is the land's own.
    let hasLid: Bool
    /// The way into a tunnel: what is no higher than that is ground, unless it lies more than `level` metres below. (Not that through a gallery: along its open edge the light of the slope below was in specks then.)
    var isWay: Bool { most != nil && keeps > 0 && !hasLid }
    static let level = 1.0
    /// Nothing is cut out: the land before a wall is set right.
    private(set) var foot: Foot?
    private let metre: Double

    /// The foot of a wall that holds a slope. The land has a step there that is not sharp: it begins some two metres before the wall and stood before that as wedges and teeth. So the land is as high right up to the wall as it is `far` before that,
    /// where it was higher, and steps up inside of the wall. It is asked itself how high that is: a slope that comes down along the wall goes on up to it.
    struct Foot: Sendable {
        /// The wall's face from its one end to the other, and a metre straight away from it, on Mercator's square.
        let from: SIMD2<Double>, to: SIMD2<Double>, out: SIMD2<Double>
        /// Metres behind the face the step stands; and metres before `to` from which on the land comes back to where it was, since the wall ends in the slope there.
        let inside: Double, fades: Double
        /// Earth lies against its back: the step reaches as far behind it as before it, and that stood as a ditch between the wall and what it holds.
        let back: Back?
    }
    /// How high the earth behind a wall may be: right below the top of all that is drawn there. The wall comes out of a front's, and what is behind it is before that one, or in it.
    struct Back: Sendable {
        /// The wall's top at its two ends, metres above the sea, and how far along the foot the first of them is.
        let wall: SIMD2<Double>, begins: Double
        /// The top of the front's wall: metres from where this one meets it out along that, and above the sea. Past its end the earth stays as high as that is.
        let front: [SIMD2<Double>]
        /// Metres a place is behind the front's face, and from this wall out along that: at the foot's beginning, and how much more for each metre along the foot and away from it.
        let inward: SIMD3<Double>, aside: SIMD3<Double>
        /// Metres before the front its coping reaches, and below a top the earth stays; and behind the wall's face it begins, at its back: further in it lay over the top there where it rises steeply.
        static let brim = 0.15, below = 0.05, begins = TunnelMesh.thick + 0.01

        private func line(_ along: Double,
                          _ long: Double) -> Double
        {
            wall.x + (wall.y - wall.x) * (along - begins) / max(
                0.1,
                long - begins
            )
        }
        private func brow(_ along: Double, _ back: Double) -> Double {
            TunnelFile.Front.height(
                front,
                aside.x + aside.y * along + aside.z * back
            )
        }
        /// Metres above the sea, so far along the foot and so far behind it. (None of it is hollow but at `bends`: between two places it is no lower than from the one straight to the other.)
        func most(_ along: Double, _ back: Double, _ long: Double) -> Double {
            let own = along < begins ? min(wall.x, line(along, long)) : line(along, long)
            return (inward.x + inward.y * along + inward.z * back > -Self
                .brim - 0.03 ? min(own, brow(along, back)) : own) - Self.below
        }
        /// Where the land needs corners, from the one place to the other, along the foot and behind it: where it comes to the front's wall, if that is lower, and at that one's end, if its top comes down to that.
        func bends(_ long: Double) -> [(SIMD2<Double>, SIMD2<Double>)] {
            var out: [(SIMD2<Double>, SIMD2<Double>)] = []
            func over(_ p: SIMD2<Double>) -> Double {
                line(max(begins, p.x), long) - brow(p.x, p.y)
            }
            var end = front.count > 1 && front[front.count - 2].y - front[front.count - 1].y > Self
                .below ? bend(long) : nil
            if let e = end, max(over(e.0), over(e.1)) < 0 { end = nil }
            if abs(inward.y) > 0.2 {
                let some = [0, LandCut.far].map { back in SIMD2(
                    (-Self.brim - inward.x - inward.z * back) / inward.y,
                    back
                ) }
                let most = some.flatMap { [over(SIMD2(0, $0.y)), over(SIMD2(max(0, min(long, $0.x)), $0.y))] }.max()!
                if most > 0 || end != nil, max(some[0].x, some[1].x) > 0,
                   min(some[0].x, some[1].x) < long
                { out.append((
                    some[0],
                    some[1]
                )) }
            }
            return end.map { out + [$0] } ?? out
        }
        /// The end of the front's wall, as far as that is beside this one's back.
        private func bend(_ long: Double) -> (SIMD2<Double>, SIMD2<Double>)? {
            let away = SIMD2(aside.y, aside.z), at = away * (front[front.count - 1].x - aside.x), way = SIMD2(
                -away.y,
                away.x
            ) * 400
            guard var (p, q) = Cutter.within(at - way, at + way, SIMD2(long, LandCut.far)) else { return nil }
            let (a, b) = (
                inward.x + inward.y * p.x + inward.z * p.y + Self.brim,
                inward.x + inward.y * q.x + inward.z * q.y + Self.brim
            )
            if a < 0, b < 0 { return nil }
            if a < 0 { p += (q - p) * (a / (a - b)) } else if b < 0 { q += (p - q) * (b / (b - a)) }
            return (p, q)
        }
    }

    /// Metres. (Coarser tiles than `first` are only seen from so far that the land may be off by more than a cut.)
    static let ramp = 0.25, first = 13, far = 2.5
    /// Metres over which a quay's own end rises out of the land, and over which the land behind it comes back to where it was.
    static let quayEnd = 1.5, quayFades = 0.75
    /// The same for a retaining wall's own end: there the torn step mostly goes on as high as the wall is, and over some metres of it the wall ended pinched in, with that one's teeth. (Where the land beyond is level its height comes down in the file: `make-walls.py`, `with_ends`.)
    static let wallEnd = 0.75
    /// Metres beyond the land beside a retaining wall over which its light comes back to what it was.
    static let quayLight = 6.0
    static let brim = (foot: 0.02, head: 0.05)

    /// `polygon`: longitude and latitude of its corners, either way round.
    init?(most: Double?, least: Double?, polygon: [[Double]]) {
        guard most != nil || least != nil, polygon.allSatisfy({ $0.count == 2 && $0[0].isFinite && abs($0[1]) < 85 }),
              let f = polygon.first else { return nil }
        let frame = LocalFrame(CLLocationCoordinate2D(latitude: f[1], longitude: f[0]))
        self.init(
            most: most,
            least: least,
            frame,
            polygon.map { frame.metres(CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0])) }
        )
    }

    /// - Parameters:
    ///   - polygon: metres round the frame's middle
    ///   - from, slope: `most` and `least` are those at `from`, and rise so much for each metre
    ///   - mouth, crown: what is not drawn, and how high what stands before it is
    ///   - fades: from where to where its light becomes its own
    init?(
        most: Double?,
        least: Double?,
        _ frame: LocalFrame,
        _ polygon: [SIMD2<Double>],
        from: SIMD2<Double> = .zero,
        slope: SIMD2<Double> = .zero,
        mouth: [SIMD2<Double>] = [],
        crown: Double = .infinity,
        keeps: Double = 0,
        fades: (from: SIMD2<Double>, to: SIMD2<Double>)? = nil,
        hasLid: Bool = false
    ) {
        guard most != nil || least != nil else { return nil }
        var p: [SIMD2<Double>] = []
        for m in polygon where p.isEmpty || simd_distance(p[p.count - 1], m) > 0.05 { p.append(m) }
        if p.count > 1, simd_distance(p[0], p[p.count - 1]) <= 0.05 { p.removeLast() }
        let n = p.count, area = p.indices.reduce(0) { $0 + simd_cross(p[$1], p[($1 + 1) % n]).z }
        guard n >= 3, abs(area) > 0.5 else { return nil }
        // Each corner goes out along the middle of its two sides, so that both sides move by `ramp`.
        func out(_ i: Int,
                 _ j: Int) -> SIMD2<Double>
        {
            let d = simd_normalize(p[j] - p[i]); return SIMD2(d.y, -d.x) *
                (area > 0 ? 1 : -1)
        }
        let wide = p.indices.map { i in
            let a = out((i + n - 1) % n, i), b = out(i, (i + 1) % n)
            return p[i] + (a + b) / max(0.3, 1 + simd_dot(a, b)) * Self.ramp
        }
        func square(_ m: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(
                frame.x + m.x * frame.metre,
                frame.y - m.y * frame.metre
            )
        }
        (self.most, self.least, inner, outer, self.mouth) = (
            most,
            least,
            p.map(square),
            wide.map(square),
            mouth.map(square)
        )
        (self.from, self.slope, self.crown, self.keeps, self.hasLid, foot, metre) = (
            square(from),
            slope,
            crown,
            keeps,
            hasLid,
            nil,
            frame.metre
        )
        fade = fades.map { let (a, b) = (square($0.from), square($0.to)); return (
            a,
            (b - a) / max(1e-30, simd_length_squared(b - a))
        ) }
        // (a mouth may be wider than the cut it is in: whatever lies under it is looked at, too)
        let all = outer + self.mouth
        rect = MercatorRect(
            west: all.map(\.x).min()!,
            north: all.map(\.y).min()!,
            east: all.map(\.x).max()!,
            south: all.map(\.y).max()!
        )
    }

    /// The foot of a wall (`Foot`), in metres round the frame's middle.
    /// - Parameter least: the land is not brought further down than that, `from` and `slope` as above: before a road on a dam it may fall away
    init?(
        foot a: SIMD2<Double>,
        _ b: SIMD2<Double>,
        out: SIMD2<Double>,
        inside: Double,
        fades: Double,
        back: Back? = nil,
        least: Double,
        _ frame: LocalFrame,
        from: SIMD2<Double>,
        slope: SIMD2<Double>
    ) {
        guard simd_distance(a, b) > 0.2, simd_length(out) > 0.9, least.isFinite else { return nil }
        func square(_ m: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(
                frame.x + m.x * frame.metre,
                frame.y - m.y * frame.metre
            )
        }
        let deep = back == nil && inside >= 0 ? inside + Self.ramp : Self.far
        inner = [a - out * deep, b - out * deep, b + out * Self.far, a + out * Self.far].map(square)
        (most, self.least, outer, mouth, crown, keeps, fade, hasLid) = (nil, least, inner, [], .infinity, 0, nil, false)
        (self.from, self.slope, metre) = (square(from), slope, frame.metre)
        foot = Foot(
            from: square(a),
            to: square(b),
            out: SIMD2(out.x, -out.y) * frame.metre,
            inside: inside,
            fades: fades,
            back: back
        )
        rect = MercatorRect(
            west: inner.map(\.x).min()!,
            north: inner.map(\.y).min()!,
            east: inner.map(\.x).max()!,
            south: inner.map(\.y).max()!
        )
    }

    /// Whether none of these goes in right behind the wall this is the foot of.
    func isFree(of ways: [LandCut]) -> Bool {
        guard let foot, foot.back != nil else { return true }
        let near = ways.filter { $0.rect.meets(rect) }, n = max(2, Int(simd_distance(foot.from, foot.to) / metre))
        return near.isEmpty || !(0 ... n).contains { i in
            let p = foot.from + (foot.to - foot.from) * (Double(i) / Double(n))
            return [0.5, 1, 1.5, 2, 2.5].contains { back in near.contains { $0.holds(p - foot.out * back) } }
        }
    }
    /// A wall that is drawn: its face from end to end and how thick it is, on Mercator's square, and how high its top is at both ends.
    struct Wall {
        let from: SIMD2<Double>, to: SIMD2<Double>, thick: SIMD2<Double>, top: SIMD2<Double>
        /// All of it, and what is so close that it counts as in it (`isFree`).
        let rect: MercatorRect

        init(from: SIMD2<Double>, to: SIMD2<Double>, thick: SIMD2<Double>, top: SIMD2<Double>, metre: Double) {
            (self.from, self.to, self.thick, self.top) = (from, to, thick, top)
            let low = simd_min(from, to) + simd_min(thick, .zero) - 0.2 * metre, high = simd_max(from, to) + simd_max(
                thick,
                .zero
            ) + 0.2 * metre
            rect = MercatorRect(west: low.x, north: low.y, east: high.x, south: high.y)
        }
    }
    /// Whether no other wall stands behind it that is lower than the earth may be there.
    func isFree(of walls: [Wall]) -> Bool {
        guard let foot, let back = foot.back else { return true }
        let long = simd_distance(foot.from, foot.to) / metre, way = (foot.to - foot.from) / (long * metre),
            away = -foot.out / metre
        return !walls.contains { w in
            // (most are nowhere near)
            guard w.rect.meets(rect) else { return false }
            let n = max(1, Int(simd_distance(w.from, w.to) / metre * 6)), a = (w.from - foot.from) / metre,
                step = (w.to - w.from) / (metre * Double(n)), thick = w.thick / metre
            return (0 ... n).contains { i in
                let top = w.top.x + (w.top.y - w.top.x) * Double(i) / Double(n)
                return (0 ... 4).contains { k in
                    let p = a + step * Double(i) + thick * (Double(k) / 4), along = simd_dot(p, way), behind = simd_dot(
                        p,
                        away
                    )
                    return along > -0.1 && along < long + 0.1 && behind > -0.1 && behind < Self.far + 0.1 && back.most(
                        max(0, along),
                        max(0, behind),
                        long
                    ) > top - 0.05
                }
            }
        }
    }
    /// The same without the earth behind the wall.
    var withoutBack: LandCut {
        var c = self
        c.foot = foot.map { Foot(from: $0.from, to: $0.to, out: $0.out, inside: $0.inside, fades: $0.fades, back: nil) }
        return c
    }
    private func holds(_ p: SIMD2<Double>) -> Bool {
        var isIn = false, a = inner[inner.count - 1]
        for b in inner { if (a.y > p.y) != (b.y > p.y),
                            p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x) { isIn.toggle() }; a = b
        }
        return isIn
    }

    /// How high the land may be at a place of Mercator's square, when it is that high now.
    func height(_ h: Double, _ x: SIMD2<Double>) -> Double {
        let up = ((x.x - from.x) * slope.x - (x.y - from.y) * slope.y) / metre
        return max(least.map { $0 + up } ?? -.infinity, min(most.map { $0 + up } ?? .infinity, h))
    }

    /// How the land leans once it is moved, when it leant so before, at a place of Mercator's square.
    func lean(_ was: SIMD2<Double>, _ x: SIMD2<Double>? = nil) -> SIMD2<Double> {
        var keeps = keeps
        if let fade,
           let x { keeps += max(0, Self.light - keeps) * (1 - max(0, min(1, simd_dot(x - fade.at, fade.step)))) }
        let long = (1 + simd_length_squared(slope)).squareRoot(), own = SIMD2(-slope.x / long, -slope.y / long),
            more = was - own, square = simd_length_squared(more), most = keeps * keeps
        let share: Double = square > most ? most / square : 1
        return own + more * share
    }

    /// The tile with the cuts that touch it, one after the other; most tiles come back as they are.
    /// - Parameters:
    ///   - tubes: where one lies under the tile's edge the skirt hangs down to its ceiling only
    ///   - shores: the quays near it; they are there before anything is cut
    static func apply(
        _ cuts: [LandCut],
        tubes: [LandTube] = [],
        shores: [ShoreLine] = [],
        to blob: TileBlob,
        _ key: TileKey
    ) -> TileBlob {
        guard key.level >= first, !cuts.isEmpty || !tubes.isEmpty || !shores.isEmpty else { return blob }
        let rect = LandGrid.rect(key), here = cuts.filter { $0.rect.meets(rect) }, corner = SIMD2(
            rect.west,
            rect.north
        ),
              size = SIMD2(
                  rect.width,
                  rect.height
              )
        let bare = tubes.map { $0.within(corner, size) }.filter { tube in
            let ring = tube.ring
            // (what lies inside of the tile, or beside it, is not under its edge; and one that is nowhere is under none)
            guard ring.count > 2, ring.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return false }
            let low = ring.reduce(ring[0]) { simd_min($0, $1) }, high = ring.reduce(ring[0]) { simd_max($0, $1) },
                full = Double(LandMesh.full)
            return low.x < full && low.y < full && high.x > 0 && high
                .y > 0 && (low.x < 0 || low.y < 0 || high.x > full || high.y > full)
        }
        let quays = shores.compactMap { Quay($0, rect) }
        guard !here.isEmpty || !bare.isEmpty || !quays.isEmpty, let mesh = LandMesh(blob) else { return blob }
        var c = Cutter(mesh, rect, near: here.map(\.rect), quays)
        guard !c.isEmpty || !bare.isEmpty else { return blob }
        c.build(quays)
        // (a quay may be near and still move nothing)
        guard !here.isEmpty || !bare.isEmpty || !c.isAsItWas else { return blob }
        for cut in here where cut.foot == nil { c.cut(cut, rect) }
        // (first what lies behind the walls: that may be before another one. And no earth on a way that is cut out there, or over what a landmark leaves of the land)
        let held = here.contains { $0.foot != nil } ? c.held(
            here.filter { $0.foot == nil && ($0.most != nil || $0.least != nil) },
            rect
        ) : []
        for cut in here { if let foot = cut.foot, foot.back != nil { c.level(
            cut,
            foot,
            rect,
            isBehind: true,
            over: held.filter { $0.cut.most != nil && $0.cut.rect.meets(cut.rect) }
        ) } }
        for cut in here { if let foot = cut.foot { c.level(
            cut,
            foot,
            rect,
            over: held.filter { $0.cut.least != nil && $0.cut.rect.meets(cut.rect) }
        ) } }
        for cut in here where !cut.mouth.isEmpty { c.open(cut, rect) }
        c.shade()
        c.face(quays)
        c.wall()
        return (try? c.mesh(mesh, bare).blob()) ?? blob
    }
}

/// A piece of a tube one looks into, under the land: its ring, seen from above, and its ceiling, a plane over that: so high at `from`, and so much more for each step to the east and to the south. On Mercator's square, or in a tile's own units.
nonisolated struct LandTube: Sendable {
    var ring: [SIMD2<Double>], top: Double, from: SIMD2<Double>, slope: SIMD2<Double>
    func top(at p: SIMD2<Double>) -> Double {
        top + simd_dot(p - from, slope)
    }
    /// The same on a tile, as `LandMesh.Point` counts there.
    func within(_ corner: SIMD2<Double>, _ size: SIMD2<Double>) -> LandTube {
        let unit = size / Double(LandMesh.full)
        return LandTube(
            ring: ring.map { ($0 - corner) / unit },
            top: top,
            from: (from - corner) / unit,
            slope: slope * unit
        )
    }
}

/// A quay on a tile, in metres from its north-west, x to the east and y to the south; the land is on its right.
private nonisolated struct Quay {
    struct Point {
        /// The wall's foot, on the painted edge, and its head, `LandCut.ramp` behind it.
        var foot: SIMD2<Double>, head: SIMD2<Double>
        /// Towards the land: of the side before it, of the one behind it, and of the two together; and whether it is a corner one sees.
        var before = SIMD2<Double>.zero, behind = SIMD2<Double>.zero, both = SIMD2<Double>.zero, isCorner = false
        var level: Double, high: Double, land: Double, water: Double
        /// How much of a wall there is: none at its own end, all of it `LandCut.quayEnd` further on (`wallEnd`).
        var share = 1.0
    }
    private(set) var points: [Point] = []
    let begins: Bool, ends: Bool, isDry: Bool

    init?(_ line: ShoreLine, _ rect: MercatorRect) {
        (begins, ends, isDry) = (line.begins, line.ends, line.isDry)
        let metre = cosh(.pi * (1 - rect.north - rect.south)) / LocalFrame.equatorM, corner = SIMD2(
            rect.west,
            rect.north
        )
        for p in line.points {
            let at = (p.at - corner) / metre
            if let last = points.last, simd_distance(last.foot, at) < 0.03 { continue }
            points.append(Point(foot: at, head: at, level: p.level, high: p.high, land: p.land, water: p.water))
        }
        guard points.count > 1 else { return nil }
        if begins { enter() }
        if ends { points.reverse(); enter(); points.reverse() }
        let n = points.count,
            isRing = !begins && !ends && n > 3 && simd_distance(points[0].foot, points[n - 1].foot) < 0.03
        func side(_ i: Int)
            -> SIMD2<Double>
        {
            let d = simd_normalize(points[i + 1].foot - points[i].foot); return SIMD2(
                -d.y,
                d.x
            )
        }
        for i in 0 ..< n {
            let a = i > 0 ? side(i - 1) : isRing ? side(n - 2) : side(0),
                b = i < n - 1 ? side(i) : isRing ? side(0) : side(n - 2), turn = simd_dot(
                    a,
                    b
                )
            (points[i].before, points[i].behind, points[i].isCorner) = (a, b, turn < 0.8)
            points[i].both = turn > -0.99 ? simd_normalize(a + b) : a
            points[i].head = points[i].foot + (a + b) / max(0.3, 1 + turn) * LandCut.ramp
        }
    }
    /// A place more on its first side, up to which it rises out of the land that is there.
    private mutating func enter() {
        points[0].share = 0
        let end = isDry ? LandCut.wallEnd : LandCut.quayEnd
        var long = 0.0
        for i in 1 ..< points.count {
            let (a, b) = (points[i - 1], points[i]), d = simd_distance(a.foot, b.foot)
            if long + d < end - 0.1 { long += d; points[i].share = min(points[i].share, long / end); continue }
            let t = (end - long) / d
            guard t < 0.95 else { return }
            var m = a
            m.foot = a.foot + (b.foot - a.foot) * t
            (m.level, m.high, m.land, m.water, m.share) = (
                a.level + (b.level - a.level) * t,
                a.high + (b.high - a.high) * t,
                a.land + (b.land - a.land) * t,
                a.water + (b.water - a.water) * t,
                1
            )
            points.insert(m, at: i)
            return
        }
    }
    /// The box round one of its sides, with what is put right beside it.
    func box(_ i: Int, _ room: Double) -> (low: SIMD2<Double>, high: SIMD2<Double>) {
        (
            simd_min(points[i].foot, points[i + 1].foot) - room,
            simd_max(points[i].foot, points[i + 1].foot) + room
        )
    }
    /// The farthest from it that anything is put right.
    var reach: Double { points.reduce(0) { max($0, $1.land, $1.water) } }
    func room(_ i: Int) -> Double {
        max(points[i].land, points[i].water, points[i + 1].land, points[i + 1].water)
    }
}

/// Plain values one after the other, as many as there come, in memory of its own: so there is never a second one of it. An array asks at every step whether it is its own and whether it is as long as that, and was half of the time a cut took.
private nonisolated struct Pile<T: BitwiseCopyable>: ~Copyable {
    private(set) var count = 0
    private var room: Int, at: UnsafeMutablePointer<T>

    init(room: Int) {
        self.room = max(16, room); at = .allocate(capacity: self.room)
    }
    init(_ value: T, _ count: Int) {
        self.init(room: count); at.initialize(repeating: value, count: count); self.count = count
    }
    deinit { at.deallocate() }

    @inline(__always) mutating func append(_ v: T) {
        if count == room { grow() }
        (at + count).initialize(to: v)
        count += 1
    }
    @inline(never) private mutating func grow() {
        let new = UnsafeMutablePointer<T>.allocate(capacity: 2 * room)
        new.moveInitialize(from: at, count: count)
        at.deallocate()
        (at, room) = (new, 2 * room)
    }
    mutating func clear() {
        count = 0
    }
    subscript(i: Int) -> T {
        @inline(__always) get { assert(i >= 0 && i < count); return at[i] }
        @inline(__always) nonmutating _modify { assert(i >= 0 && i < count); yield &at[i] }
    }
    subscript(i: Int32) -> T {
        @inline(__always) get { self[Int(i)] }
        @inline(__always) nonmutating _modify { yield &self[Int(i)] }
    }
    /// As long as nothing is added to it, and it is there.
    var all: UnsafeBufferPointer<T> { UnsafeBufferPointer(start: at, count: count) }
}

/// The part of a tile's mesh that lies near its cuts, while it is cut: in metres from the north-west, x to the east and y to the south. A tile has up to some ten thousand triangles and a cut a hundred near it: the others are neither
/// looked at one by one nor sorted anew, they go back into the tile as they lie. (Some sixty triangles are split for each cut: so all of one lies together.)
private nonisolated struct Cutter: ~Copyable {
    /// What is at one of `spots`.
    private struct Corner: BitwiseCopyable { var lean: SIMD2<Double>, height: Double, wall: Double, seen: Int32 = 0
        /// When it was found last that the land falls away from it (`brinks`), which of `lid` is there, and which of `before` says what light it had until it became ground, if it was a part of a wall.
        var brink: Int32 = -1, lid: Int32 = -1, before: Int32 = -1
        /// Which of `new` was made last on an edge from here to a corner with a higher number.
        var made: Int32 = -1
        /// Ground: it lies as it did, and only its light is another one.
        var isChanged = false, isMoved = false, isFoot = false, isGround = false
        var isKept: Bool { isGround && before >= 0 && wall == 0 }
        /// Metres above the sea a quay has put it, level land or water, as long as nothing else was done to it; and whether it is one of a quay's face.
        var quay = Double.nan, isFace = false
    }
    /// One of the tile's own triangles, or a piece of one.
    private struct Piece: BitwiseCopyable {
        var a: Int32, b: Int32, c: Int32
        /// The tile's own it lies in.
        var root: Int32
        /// Which of `faces` it is a part of; -1: none.
        var face: Int32 = -1
        /// Whether it is another one than in the tile, whether it is not drawn, and whether a cut moved one end of it and not the other: where that is steep it is a step.
        var isOther = false, isHidden = false, isStep = false
        /// It is under a lid.
        var isCovered = false
    }
    /// Its west and north side, and its east and south one the other way round: so two are compared at once.
    private struct Box: BitwiseCopyable {
        let sides: SIMD4<Float>
        init(_ low: SIMD2<Double>, _ high: SIMD2<Double>, room: Float = 0) {
            sides = SIMD4(
                Float(low.x) - room,
                Float(low.y) - room,
                -(Float(high.x) + room),
                -(Float(high.y) + room)
            )
        }
        /// What another one that meets it has at most.
        var most: SIMD4<Float> { SIMD4(-sides.z, -sides.w, -sides.x, -sides.y) }
        @inline(__always) func isWithin(_ most: SIMD4<Float>) -> Bool {
            all(sides .<= most)
        }
        /// Whether a line may cross it that goes through `from` and that way.
        @inline(__always) func meets(_ from: SIMD2<Float>, _ way: SIMD2<Float>) -> Bool {
            let (west, north, east, south) = (sides.x, sides.y, -sides.z, -sides.w)
            return abs(way.x * ((north + south) / 2 - from.y) - way.y * ((west + east) / 2 - from.x)) <= abs(way.x) *
                ((south - north) / 2 + 0.02) + abs(way.y) * ((east - west) / 2 + 0.02)
        }
    }
    /// The box round a piece, and the next piece of the same one of the tile's own.
    private struct Slot: BitwiseCopyable { var box: Box, next: Int32 }
    private struct Link: BitwiseCopyable { let next: Int32, root: Int32 }
    private struct Made: BitwiseCopyable { let b: Int32, m: Int32, next: Int32 }
    /// Of the tile's own: where the first corner stands there, the box round the whole of it, and when it was looked at last.
    private struct Root: BitwiseCopyable { let place: Int32, whole: Box; var met: Int32 = 0 }
    /// A polygon many places are asked for.
    struct Ring {
        /// From the one corner to the next, and how far that is squared.
        private struct Side {
            let a: SIMD2<Double>, b: SIMD2<Double>, way: SIMD2<Double>, long: Double
            /// Times how long it is: so far beside it a place is surely not on it.
            let far: Double
            /// The side of it all of the polygon is on, 1 or -1; 0: some of it is on either, or that was not asked.
            var inward = 0.0
        }
        private let sides: [Side]
        let low: SIMD2<Double>, high: SIMD2<Double>

        init(_ ring: [SIMD2<Double>]) {
            var some: [Side] = [], a = ring[ring.count - 1], (low, high) = (a, a)
            some.reserveCapacity(ring.count)
            for b in ring {
                let d = b - a, long = d.x * d.x + d.y * d.y
                var s = Side(a: a, b: b, way: d, long: long, far: long.squareRoot() * 1.05 * Cutter.same), (
                    left,
                    right
                ) = (0.0, 0.0)
                // (a landmark's ground may have hundreds of corners, and each side would ask for all of them)
                if ring.count <= 32 {
                    for p in ring { let c = Cutter.cross(d, p - a); left = max(left, c); right = max(right, -c) }
                    if min(left, right) < s.far * 1e-3 { s.inward = left > right ? 1 : -1 }
                }
                some.append(s)
                (low, high, a) = (simd_min(low, b), simd_max(high, b), b)
            }
            (sides, self.low, self.high) = (some, low, high)
        }
        /// Inside the polygon or on its edge.
        func holds(_ p: SIMD2<Double>) -> Bool {
            sides.withUnsafeBufferPointer { sides in
                var inside = false, i = 0
                while i < sides.count {
                    let s = sides[i], e = p - s.a, beside = Cutter.cross(s.way, e)
                    if abs(beside) <= s.far {
                        let t = max(0, min(1, (e.x * s.way.x + e.y * s.way.y) / s.long)), o = e - s.way * t
                        if o.x * o.x + o.y * o.y < Cutter.same * Cutter.same { return true }
                    } else if beside * s.inward < 0 { return false }
                    if (s.a.y > p.y) != (s.b.y > p.y), p.x < s.a.x + e.y / s.way.y * s.way.x { inside.toggle() }
                    i += 1
                }
                return inside
            }
        }
    }
    /// First those of the tile's points that are near a cut, then the new ones: where they are, and what is there; and which of the tile's points the first are.
    private var spots: Pile<SIMD2<Double>>, corners: Pile<Corner>, number: Pile<UInt32>
    private var before: [(lean: SIMD2<Double>, wall: Double)] = []
    /// First those of the tile's triangles, in its order, then the new ones; and the box round each.
    private var pieces: Pile<Piece>, boxes: Pile<Slot>, roots: Pile<Root>
    /// How the steps beside the galleries' open edges lean: each is one straight wall, and has one light. That is of a steep slope, as the land below: as light as the way where the sun is on it, and in the shadow no darker than the rock.
    private var faces: [SIMD2<Double>] = []
    /// What was there before a cut with a lid: corners of its own, three for each triangle.
    private var lid: (corners: [(at: SIMD2<Double>, corner: Corner)], triangles: [UInt32]) = ([], [])
    /// A net over the tile: which of its triangles come near to one of its squares, one after the other.
    private var first: Pile<Int32>, links: Pile<Link>
    private let square: SIMD2<Double>
    private static let net = 32
    /// What comes near to the point, the line or the polygon that was looked for last.
    private var near: Pile<Int32>, turn: Int32 = 0
    /// The points the line that is drawn has made, by the edges they are on.
    private var new: Pile<Made>, begin: Int32 = 0
    private let scale: SIMD2<Double>, metre: Double

    /// Metres: closer than that is the same point, or on the line.
    static let same = 0.02, line = 0.005
    /// The lean of a step's face, as the light has it: as steep as `LandShader` needs to take none of the ground's picture there (it lay below a gallery as a pale blue patch, the lake's).
    static let steep = 0.94
    var isEmpty: Bool { pieces.count == 0 }
    /// Whether nothing of the land is another one yet.
    var isAsItWas: Bool { !corners.all.contains(where: \.isChanged) }

    /// Every triangle's corners are read without asking whether there is such a point: `LandMesh(blob)` has asked that of each.
    init(_ m: LandMesh, _ rect: MercatorRect, near cuts: [MercatorRect], _ quays: [Quay] = []) {
        metre = 1 / (LocalFrame.equatorM / cosh(.pi * (1 - rect.north - rect.south)))
        scale = SIMD2(rect.width, rect.height) / metre / Double(LandMesh.full)
        square = SIMD2(rect.width, rect.height) / metre / Double(Self.net)
        // The squares of a finer net a cut comes near to; the triangles that touch one of them are the ones.
        let side = 64, cell = Int(LandMesh.full) / side + 1
        var isNear = [Bool](repeating: false, count: side * side)
        func of(_ v: Double) -> Int {
            max(0, min(side - 1, Int(max(-1, min(2, v)) * Double(LandMesh.full)) / cell))
        }
        for b in cuts {
            let room = 0.2 * metre
            for y in of((b.north - room - rect.north) / rect.height) ...
                of((b.south + room - rect.north) / rect.height)
            {
                for x in of((b.west - room - rect.west) / rect.width) ...
                    of((b.east + room - rect.west) / rect.width) { isNear[y * side + x] = true }
            }
        }
        let tile = SIMD2(rect.width, rect.height) / metre
        var sides = 0
        for q in quays { for i in 0 ..< q.points.count - 1 {
            let b = q.box(i, q.room(i) + 0.2), low = b.low / tile, high = b.high / tile
            guard high.x > 0, high.y > 0, low.x < 1, low.y < 1 else { continue }
            sides += 1
            for y in of(low.y) ... of(high.y) { for x in of(low.x) ... of(high.x) { isNear[y * side + x] = true } }
        } }
        var found: [Int32] = []
        m.points
            .withUnsafeBufferPointer { p in m.triangles.withUnsafeBufferPointer { t in
                isNear.withUnsafeBufferPointer { isNear in
                    func touches(_ west: Int, _ north: Int, _ east: Int, _ south: Int) -> Bool {
                        var y = north / cell
                        while y <= south / cell {
                            var x = west / cell
                            while x <= east / cell { if isNear[y * side + x] { return true }; x += 1 }
                            y += 1
                        }
                        return false
                    }
                    for k in 0 ..< 16 {
                        let part = m.parts[k]
                        guard part.count > 0,
                              touches(Int(part.west), Int(part.north), Int(part.east), Int(part.south))
                        else { continue }
                        var i = Int(part.first)
                        let end = i + Int(part.count)
                        while i < end {
                            let a = p[Int(t[i])], b = p[Int(t[i + 1])], c = p[Int(t[i + 2])]
                            if touches(
                                Int(min(a.x, b.x, c.x)),
                                Int(min(a.y, b.y, c.y)),
                                Int(max(a.x, b.x, c.x)),
                                Int(max(a.y, b.y, c.y))
                            ) { found.append(Int32(i)) }
                            i += 3
                        }
                    }
                }
            } }
        // (what is never reached of the room is no memory yet, and what is copied into a larger one is)
        let (some, more) = found.isEmpty ? (0, 0) : (
            found.count + 200 * cuts.count + 20 * sides,
            found.count + 400 * cuts.count + 40 * sides
        )
        spots = Pile(room: some); corners = Pile(room: some); number = Pile(room: found.count)
        pieces = Pile(room: more); boxes = Pile(room: more); roots = Pile(room: found.count)
        first = Pile(-1,
                     Self.net * Self.net); links = Pile(room: 3 * found.count); near = Pile(room: 256); new = Pile(
            room: 256
        )
        guard !found.isEmpty else { return }
        // The points of those get numbers of their own.
        let own = Pile<Int32>(-1, m.points.count)
        let low = Double(m.low), range = Double(m.range)
        m.points.withUnsafeBufferPointer { points in m.triangles.withUnsafeBufferPointer { triangles in
            func point(_ i: UInt32) -> Int32 {
                if own[Int(i)] >= 0 { return own[Int(i)] }
                let p = points[Int(i)], n = Int32(corners.count)
                own[Int(i)] = n
                number.append(i)
                spots.append(SIMD2(Double(p.x), Double(p.y)) * scale)
                corners.append(Corner(
                    lean: SIMD2(Double(p.lean.x), Double(p.lean.y)) / 127,
                    height: low + Double(p.h) / 65535 * range,
                    wall: Double(p.wall)
                ))
                return n
            }
            for f in found {
                let i = Int(f), n = Int32(pieces.count), t = Piece(
                    a: point(triangles[i]),
                    b: point(triangles[i + 1]),
                    c: point(triangles[i + 2]),
                    root: n
                ), box = box(t.a, t.b, t.c)
                pieces.append(t); boxes.append(Slot(box: box, next: -1)); roots.append(Root(place: f, whole: box))
                let (x, y) = squares(
                    SIMD2(Double(box.sides.x), Double(box.sides.y)),
                    SIMD2(Double(-box.sides.z), Double(-box.sides.w))
                )
                for y in y {
                    for x in x {
                        links
                            .append(Link(next: first[y * Self.net + x], root: n)); first[y * Self.net + x] = Int32(links
                                .count - 1)
                    }
                }
            }
        } }
    }

    /// The tile with what was cut. What is new lies in the triangles that were there: it goes where those were, so nothing is sorted anew, and the parts' boxes stay, too.
    func mesh(_ m: LandMesh, _ bare: [LandTube]) throws -> LandMesh {
        let n = m.points.firstIndex { $0.x & LandMesh.hang != 0 } ?? m.points.count, old = (
            low: Double(m.low),
            range: Double(m.range)
        ), own = number.count
        var low = old.low, high = low + old.range
        for c in corners.all where c.isChanged { low = min(low, c.height); high = max(high, c.height) }
        for c in lid.corners { low = min(low, c.corner.height); high = max(high, c.corner.height) }
        let isSame = low == old.low && high == old.low + old.range, range = isSame ? old.range : max(0.01, high - low),
            least = low
        /// The nearest whole number, from nothing to that; of what is no number that. (Without `rounded()`, which is a call on some machines.)
        func whole(_ v: Double, _ most: Double) -> UInt16 {
            guard v > 0 else { return v.isNaN ? UInt16(most) : 0 }
            guard v < most else { return UInt16(most) }
            let down = Double(Int(v))
            return UInt16(v - down >= 0.5 ? down + 1 : down)
        }
        func point(_ at: SIMD2<Double>, _ c: Corner) -> LandMesh.Point {
            let p = at / scale
            return LandMesh.Point(
                x: whole(p.x, 32767),
                y: whole(p.y, 32767),
                h: whole((c.height - least) / range * 65535, 65535),
                lean: LandMesh.Point.lean(SIMD2<Float>(c.lean), wall: Int(c.wall.rounded()))
            )
        }
        var quays: [UInt32] = []
        let points = [LandMesh.Point](unsafeUninitializedCapacity: n + corners.count - own) { out, filled in
            m.points
                .withUnsafeBufferPointer { if n > 0 { out.baseAddress!.initialize(from: $0.baseAddress!, count: n) } }
            if !isSame {
                let k = old.range / range, up = (old.low - low) / range * 65535
                for i in 0 ..< n { out[i].h = whole(Double(out[i].h) * k + up, 65535) }
            }
            for i in 0 ..< corners.count where i >= own || corners[i].isChanged {
                let c = corners[i], p = point(spots[i], c), to = i >= own ? n + i - own : Int(number[i])
                if i >= own { out.initializeElement(at: to, to: p) } else { out[to].h = p.h; out[to].lean = p.lean }
                if c.isFace || c.height == c.quay && p.wall == 0 { quays.append(UInt32(to)) }
            }
            filled = n + corners.count - own
        }

        let surface = Int(m.parts[16].first), count = surface + 3 * (pieces.count - roots.count)
        var parts = m.parts, hidden: [Int] = []
        // (with room for the skirt that comes behind them)
        let triangles = [UInt32](unsafeUninitializedCapacity: count + Int(m.parts[16].count) + 24 * corners.count) {
            out,
                filled in
            guard let to = out.baseAddress else { return }
            var at = 0, r = 0
            m.triangles.withUnsafeBufferPointer { from in
                func put(_ at: Int, _ q: Piece) {
                    func name(_ v: Int32) -> UInt32 {
                        Int(v) < own ? number[v] : UInt32(n + Int(v) - own)
                    }
                    (to[at], to[at + 1], to[at + 2]) = (name(q.a), name(q.b), name(q.c))
                }
                func copy(_ at: Int, _ i: Int, _ end: Int) -> Int {
                    if end > i
                    { (to + at).update(
                        from: from.baseAddress! + i,
                        count: end - i
                    ) }; return at + max(0, end - i)
                }
                for p in 0 ..< 16 {
                    var i = Int(m.parts[p].first), (least, most) = (parts[p].low, parts[p].high)
                    let end = i + Int(m.parts[p].count), begin = at
                    while r < roots.count, Int(roots[r].place) < end {
                        let place = Int(roots[r].place), isOther = pieces[r].isOther || pieces[r].isHidden
                        if isOther { at = copy(at, i, place); i = place + 3 }
                        var k = r
                        while k >= 0 {
                            let q = pieces[k]
                            if corners[q.a]
                                .isChanged
                            { let h = Float(corners[q.a].height); least = min(least, h); most = max(
                                most,
                                h
                            ) }
                            if corners[q.b]
                                .isChanged
                            { let h = Float(corners[q.b].height); least = min(least, h); most = max(
                                most,
                                h
                            ) }
                            if corners[q.c]
                                .isChanged
                            { let h = Float(corners[q.c].height); least = min(least, h); most = max(
                                most,
                                h
                            ) }
                            if q.isHidden { hidden.append(k) } else if isOther { put(at, q); at += 3 }
                            k = Int(boxes[k].next)
                        }
                        r += 1
                    }
                    at = copy(at, i, end)
                    (parts[p].low, parts[p].high, parts[p].first, parts[p].count) = (
                        least,
                        most,
                        UInt32(begin),
                        UInt32(at - begin)
                    )
                }
                at = copy(at, m.drawn, surface)
                for k in hidden { put(at, pieces[k]); at += 3 }
            }
            filled = at
        }
        return try LandMesh(
            low: Float(low),
            range: Float(range),
            points,
            triangles,
            parts: parts,
            tubes: bare,
            lid: (lid.corners.map { point($0.at, $0.corner) }, lid.triangles),
            quays: quays.sorted()
        )
    }

    /// Sets `near`: the triangles that come near a box, and to a line in it. Pieces are only looked at where the triangle they are of is near.
    private mutating func look(
        _ low: SIMD2<Double>,
        _ high: SIMD2<Double>,
        along line: (from: SIMD2<Double>, way: SIMD2<Double>)? = nil
    ) {
        near.clear()
        turn += 1
        let to = Box(low, high, room: 0.02).most, (x, y) = squares(low - 0.05, high + 0.05), isLine = line != nil,
            from = line.map { SIMD2(
                Float($0.from.x),
                Float($0.from.y)
            ) } ?? .zero, way = line.map { SIMD2(Float($0.way.x), Float($0.way.y)) } ?? .zero
        for y in y { for x in x {
            var k = first[y * Self.net + x]
            while k >= 0 {
                let l = links[k], r = l.root
                k = l.next
                guard roots[r].met != turn else { continue }
                roots[r].met = turn
                guard roots[r].whole.isWithin(to), !isLine || roots[r].whole.meets(from, way) else { continue }
                var i = r
                while i >= 0 {
                    let b = boxes[i]
                    if b.box.isWithin(to), !isLine || b.box.meets(from, way) { near.append(i) }
                    i = b.next
                }
            }
        } }
    }
    private func squares(_ low: SIMD2<Double>, _ high: SIMD2<Double>) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        func one(_ v: Double, _ size: Double) -> Int {
            Int(max(0, min(Double(Self.net - 1), v / size)))
        }
        return (one(low.x, square.x) ... one(high.x, square.x), one(low.y, square.y) ... one(high.y, square.y))
    }
    private func box(_ a: Int32, _ b: Int32, _ c: Int32) -> Box {
        let (a, b, c) = (spots[a], spots[b], spots[c])
        return Box(simd_min(simd_min(a, b), c), simd_max(simd_max(a, b), c))
    }
    private func middle(_ t: Piece) -> SIMD2<Double> {
        (spots[t.a] + spots[t.b] + spots[t.c]) / 3
    }

    /// The quays: the water is level up to the painted edge, there the wall stands, and the land behind it is as high as its head. What the tile knew of it, a row of teeth before or behind the edge, is gone.
    /// How high a place is follows from where it is and how high it was: so two tiles find the same at the edge between them.
    mutating func build(_ quays: [Quay]) {
        guard !quays.isEmpty else { return }
        let size = square * Double(Self.net)
        for q in quays { for isHead in [false, true] {
            // (from place to place: each is asked for once)
            var last: (at: SIMD2<Double>, i: Int32)?
            for i in 1 ..< q.points.count {
                guard let (a, b) = isHead ? Self.within(q.points[i - 1].head, q.points[i].head, size) : Self.within(
                    q.points[i - 1].foot,
                    q.points[i].foot,
                    size
                ) else { continue }
                guard let i = last?.at == a ? last?.i : insert(a), let j = insert(b) else { last = nil; continue }
                draw(i, j)
                last = (b, j)
            }
        } }
        // (for each point the nearest wall counts)
        struct Spot: BitwiseCopyable { var away = Double.infinity, t = 0.0, quay: Int32 = -1, side: Int32 = 0,
                                           isLand = false
        }
        let nearest = Pile(Spot(), corners.count), own = Pile(Spot(), corners.count)
        var asked = Pile<Int32>(room: 256)
        for (n, q) in quays.enumerated() {
            // Of each wall its nearest side: where that is its own end and the place lies beyond, there is no wall, though another of its sides may not be far.
            asked.clear()
            let reach = q.reach
            for s in 0 ..< q.points.count - 1 {
                let isFirst = s == 0 && q.begins, isLast = s == q.points.count - 2 && q.ends
                let room = q.room(s), box = q.box(s, isFirst || isLast ? reach : room), a = q.points[s],
                    b = q.points[s + 1], way = b.foot - a.foot, long = simd_length_squared(way)
                guard box.high.x > 0, box.high.y > 0, box.low.x < size.x, box.low.y < size.y else { continue }
                look(box.low, box.high)
                func ask(_ i: Int32) {
                    guard corners[i].seen != turn else { return }
                    corners[i].seen = turn
                    let e = spots[i] - a.foot, along = simd_dot(e, way) / long, t = max(0, min(1, along)),
                        off = e - way * t, away = simd_length_squared(off)
                    let isBeyond = isFirst && along < 0 || isLast && along > 1
                    guard isBeyond || away < room * room else { return }
                    if own[i].quay != Int32(n) { own[i] = Spot(quay: Int32(n)); asked.append(i) }
                    guard away < own[i].away - 1e-9 else { return }
                    own[i] = Spot(
                        away: away,
                        t: t,
                        quay: Int32(n),
                        side: isBeyond ? -1 : Int32(s),
                        isLand: simd_dot(off, t <= 0 ? a.both : t >= 1 ? b.both : a.behind) > 0
                    )
                }
                for k in near.all { let t = pieces[k]; ask(t.a); ask(t.b); ask(t.c) }
            }
            for k in 0 ..< asked
                .count
            { let i = asked[k]; if own[i].side >= 0,
                                   own[i].away < nearest[i].away - 1e-9 { nearest[i] = own[i] }
            }
        }
        for i in 0 ..< corners.count where nearest[i].quay >= 0 {
            let n = nearest[i], q = quays[Int(n.quay)], a = q.points[Int(n.side)], b = q.points[Int(n.side) + 1],
                away = n.away.squareRoot()
            func at(_ a: Double, _ b: Double) -> Double {
                a + (b - a) * n.t
            }
            let old = corners[i], level = at(a.level, b.level)
            var share = at(a.share, b.share), h = level
            if away > Self.same {
                if n.isLand {
                    share *= max(0, min(1, (at(a.land, b.land) - away) / LandCut.quayFades))
                    h += at(a.high, b.high) * min(1, (away - Self.same) / (LandCut.ramp - 2 * Self.same))
                } else {
                    guard away < at(a.water, b.water) else { continue }
                    h = min(old.height, level)
                }
            }
            guard share > 0 else { continue }
            var lean = SIMD2<Double>.zero
            if q.isDry {
                // (what lies before it and behind it climbs along it: a street, a slope. A bank behind it that goes on up stays, and so does what falls away before it)
                if n.isLand, away > LandCut.ramp + Self.same { h = max(old.height, h) }
                let way = b.foot - a.foot, long = max(0.01, simd_length(way)),
                    climbs = (b.level - a.level + (n.isLand ? b.high - a.high : 0)) / long
                lean = SIMD2(-way.x, way.y) / long * max(-0.3, min(0.3, climbs))
                if away > LandCut.ramp + Self.same, abs(h - old.height) < 0.02, old.wall == 0,
                   simd_length_squared(old.lean) < 0.25 { continue }
            }
            (corners[i].height, corners[i].lean, corners[i].wall, corners[i].isChanged) = (
                old.height + (h - old.height) * share,
                old.lean * (1 - share) + lean * share,
                old.wall * (1 - share),
                true
            )
            corners[i].quay = corners[i].height
        }
        if quays.contains(where: \.isDry) { lighten(quays) }
    }

    /// The land beside a retaining wall has the light of how it lies now: what stood at the torn edge had a part of the wall's, and that lay in stripes across the street behind it. (On the tile's own edge it is as it was put right, for the tile beside it knows no more either.)
    /// swisstopo's light goes round an edge in a wide bend: beyond the land that was put right the change fades out. How much of it a place has follows from how far it is from the wall alone, not from the mesh, or the border of it was as ragged as that.
    /// And it is the slope of the land some metres round a place, on its side of the wall: each triangle's own is as restless as the torn edge was (`LandMesh.calm` evens the rest out, too).
    private mutating func lighten(_ quays: [Quay]) {
        struct Beside: BitwiseCopyable { var away = Double.infinity, share = 0.0, isLand = false }
        let beside = Pile(Beside(), corners.count), size = square * Double(Self.net)
        for q in quays { for s in 0 ..< q.points.count - 1 {
            let a = q.points[s], b = q.points[s + 1], way = b.foot - a.foot, long = simd_length_squared(way),
                box = q.box(s, q.room(s) + LandCut.quayLight)
            guard box.high.x > 0, box.high.y > 0, box.low.x < size.x, box.low.y < size.y else { continue }
            look(box.low, box.high)
            let isFirst = s == 0 && q.begins, isLast = s == q.points.count - 2 && q.ends
            func ask(_ i: Int32) {
                guard corners[i].seen != turn else { return }
                corners[i].seen = turn
                let e = spots[i] - a.foot, along = simd_dot(e, way) / long, t = max(0, min(1, along)),
                    off = e - way * t, away = simd_length(off)
                // (beyond its own end the torn edge goes on, and has the light it had)
                let isBeyond = isFirst && along < 0 || isLast && along > 1
                guard away < beside[i].away - 1e-9 else { return }
                let isLand = away > Self.same && simd_dot(off, t <= 0 ? a.both : t >= 1 ? b.both : a.behind) > 0,
                    zone = isLand ? a.land + (b.land - a.land) * t : a.water + (b.water - a.water) * t
                // (what is nearer to a quay is that one's: level, and lit so)
                beside[i] = Beside(
                    away: away,
                    share: q.isDry && !isBeyond ? max(0, min(1, (zone - away) / LandCut.quayLight + 1)) : 0,
                    isLand: isLand
                )
            }
            for k in near.all { let t = pieces[k]; ask(t.a); ask(t.b); ask(t.c) }
        } }
        // The slopes, each triangle's where its middle is, sorted into squares; and those that meet at a point, which may be longer than that.
        let cell = max(1.5, max(size.x, size.y) / 96), wide = Int(size.x / cell) + 1, tall = Int(size.y / cell) + 1
        let slopes = Pile(SIMD3<Double>.zero, 2 * wide * tall), own = Pile(SIMD3<Double>.zero, corners.count)
        func place(_ p: SIMD2<Double>) -> (x: Int, y: Int) {
            (max(0, min(wide - 1, Int(p.x / cell))), max(0, min(tall - 1, Int(p.y / cell))))
        }
        for t in pieces.all {
            let (a, b, c) = (beside[t.a], beside[t.b], beside[t.c])
            guard a.share + b.share + c.share > 0, !isSteep(t, 0.7) else { continue }
            let area = abs(Self.cross(spots[t.b] - spots[t.a], spots[t.c] - spots[t.a])), r = rise(t) * area,
                all = SIMD3(r.x, r.y, area), at = place(middle(t)),
                isLand = (a.isLand ? 1 : 0) + (b.isLand ? 1 : 0) + (c.isLand ? 1 : 0) > 1
            slopes[2 * (at.y * wide + at.x) + (isLand ? 1 : 0)] += all
            own[t.a] += all; own[t.b] += all; own[t.c] += all
        }
        for i in 0 ..< Int32(corners.count) where beside[i].share > 0 && edges(spots[i]) == 0 {
            let at = place(spots[i]), side = beside[i].isLand ? 1 : 0
            var all = own[i]
            for y in max(0, at.y - 3) ... min(tall - 1, at.y + 3) { for x in max(0, at.x - 3) ... min(
                wide - 1,
                at.x + 3
            ) {
                let off = simd_distance(spots[i] / cell, SIMD2(Double(x) + 0.5, Double(y) + 0.5)) / 3.5
                guard off < 1 else { continue }
                let near: Double = 1 - off * off, there = slopes[2 * (y * wide + x) + side]
                all += there * (near * near)
            } }
            guard all.z > 1e-6 else { continue }
            // (a low bank has next to no light of its own, as everywhere: `LandMesh.calm`)
            let r = SIMD2(-all.x, all.y) / all.z, steep = simd_length(r),
                much = 0.3 + 0.7 * max(0, min(1, (steep - 0.15) / 0.4)), old = corners[i].lean,
                lean = old + (r * much / (1 + steep * steep).squareRoot() - old) * beside[i].share
            guard simd_length_squared(lean - old) > 0.0004 else { continue }
            if corners[i].isChanged { corners[i].lean = lean } else { light(i, lean) }
        }
    }

    /// Once all is cut: the quays' faces have points of their own, for neither the water before them nor the land behind them is a wall.
    mutating func face(_ quays: [Quay]) {
        let size = square * Double(Self.net)
        var own: [(i: Int32, new: Int32)] = []
        for q in quays { for s in 0 ..< q.points.count - 1 {
            let a = q.points[s], b = q.points[s + 1], way = b.foot - a.foot, box = q.box(s, 0.9)
            guard box.high.x > 0, box.high.y > 0, box.low.x < size.x, box.low.y < size.y else { continue }
            // (its foot and its head may be at points that were there already)
            let room = Self.same * simd_length(way)
            own.removeAll(keepingCapacity: true)
            func point(_ i: Int32) -> Int32 {
                if let n = own.first(where: { $0.i == i }) { return n.new }
                let along = max(0, min(1, simd_dot(spots[i] - a.foot, way) / simd_length_squared(way)))
                // (round a bend the light goes on, at a corner it changes)
                let to =
                    simd_normalize((a.isCorner ? a.behind : a.both) * (1 - along) + (b.isCorner ? b.before : b.both) *
                        along)
                // (both are as high to the last bit: `shade`)
                corners[i].isChanged = true
                let n = twin(i, lean: SIMD2(-to.x, to.y) * 0.95, wall: 2)
                corners[n].isFace = true
                own.append((i, n))
                return n
            }
            look(box.low, box.high)
            for k in near.all {
                let t = pieces[k], m = middle(t)
                guard !t.isHidden, Self.cross(way, m - a.foot) > -room, Self.cross(b.head - a.head, m - a.head) < room,
                      Self.cross(
                          a.head - a.foot,
                          m - a.foot
                      ) <= 0, Self.cross(b.head - b.foot, m - b.foot) > 0 else { continue }
                // (a cut may have taken it away)
                guard isSteep(t, 0.7) else { continue }
                let (i, j, l) = (point(t.a), point(t.b), point(t.c))
                (pieces[k].a, pieces[k].b, pieces[k].c, pieces[k].isOther) = (i, j, l, true)
            }
        } }
    }

    /// Leaves out what of the ramp is in a mouth, once all is cut. A rock that goes on over the front begins at its top, behind it.
    mutating func open(_ c: LandCut, _ rect: MercatorRect) {
        let ring = c.mouth.map { ($0 - SIMD2(rect.west, rect.north)) / metre }, all = Ring(ring), (low, high) = (
            all.low,
            all.high
        )
        // (it ends at its two sides to the centimetre: beside them no wall stands before it)
        let long = LandCut.brim.foot + LandCut.ramp + LandCut.brim.head
        for (a, b) in [(ring[0], ring[3]), (ring[1], ring[2])] {
            guard let i = insert(a + (b - a) * (LandCut.brim.foot / long)),
                  let j = insert(b - (b - a) * (LandCut.brim.head / long)) else { continue }
            draw(i, j)
        }
        look(low, high)
        // (nor does it go on behind the step's head: thin pieces stand on that, with only a third of them before the brim's end. Nor before its foot: the step beside a tube that stands free is in long pieces, and what is before the slope is in the open)
        let front = ring[1] - ring[0], back = Self.cross(front, ring[3] - ring[0])
        func isWithin(_ i: Int32) -> Bool {
            let d = Self
                .cross(front, spots[i] - ring[0]); return back > 0 ? d >= 0 && d <= back : d <= 0 && d >= back
        }
        for i in near.all {
            let t = pieces[i], m = middle(t)
            guard m.x > low.x, m.x < high.x, m.y > low.y, m.y < high.y, isWithin(t.a), isWithin(t.b), isWithin(t.c),
                  all.holds(m) else { continue }
            pieces[i].isHidden = true
            for v in [t.a, t.b, t.c] where edges(spots[v]) == 0 { lower(v, c.crown) }
        }
        // (on the tile's edge all that lies in it, whether the piece that is left out there is this tile's or that of the one beside it)
        for i in near.all {
            let t = pieces[i]
            for v in [t.a, t.b, t.c]
                where edges(spots[v]) != 0 && isWithin(v) && all.holds(spots[v]) { lower(v, c.crown) }
        }
    }
    private func lower(_ i: Int32, _ h: Double) {
        if corners[i].height > h
        { (
            corners[i].height,
            corners[i].isChanged,
            corners[i].isGround
        ) = (h, true, false) }
    }

    mutating func cut(_ c: LandCut, _ rect: MercatorRect) {
        let corner = SIMD2(rect.west, rect.north), size = SIMD2(rect.width, rect.height) / metre
        let inner = c.inner.map { ($0 - corner) / metre }, outer = c.outer.map { ($0 - corner) / metre }
        for ring in [outer, inner] {
            var all: [Int32] = []
            for p in Self.clip(ring, size) { if let i = insert(p) { all.append(i) } }
            for i in all.indices { draw(all[i], all[(i + 1) % all.count]) }
        }
        if c.hasLid { cover(outer) }
        let ring = Ring(inner), low = ring.low - Self.same, high = ring.high + Self.same
        look(low, high)
        var still: [Int32] = []
        func change(_ i: Int32) {
            guard corners[i].seen != turn else { return }
            corners[i].seen = turn
            corners[i].isMoved = false
            let p = spots[i]
            guard p.x >= low.x, p.x <= high.x, p.y >= low.y, p.y <= high.y, ring.holds(p) else { return }
            let h = c.height(corners[i].height, corner + p * metre)
            guard h != corners[i].height else {
                // (what lies in a way as it did is as much of that as what was lowered to it. It was the foot of swisstopo's step, a part of a wall, and there the ground's picture is not drawn: a torn pale strip lay across the rails before a mouth)
                if c.isWay, c.height(.infinity, corner + p * metre) - h < LandCut.level { still.append(i) }
                return
            }
            (
                corners[i].height,
                corners[i].lean,
                corners[i].wall,
                corners[i].isChanged,
                corners[i].isMoved,
                corners[i].isGround
            ) = (h, c.lean(corners[i].lean, corner + p * metre), 0, true, true, false)
            if c.keeps > 0 { corners[i].isFoot = true }
        }
        for j in near.all {
            let t = pieces[j]
            change(t.a); change(t.b); change(t.c)
            guard c.keeps > 0 else { continue }
            // (between the two rings, and inside where the land goes on up over what is raised)
            let (a, b, d) = (corners[t.a].isMoved, corners[t.b].isMoved, corners[t.c].isMoved)
            if a != b || b != d { pieces[j].isStep = true }
        }
        guard !still.isEmpty else { return }
        brinks()
        for i in still where corners[i].brink != turn { light(i, c.lean(corners[i].lean, corner + spots[i] * metre)) }
    }

    /// Those cuts, each with its polygon: once for all walls that are near it.
    func held(_ cuts: [LandCut], _ rect: MercatorRect) -> [(cut: LandCut, ring: Ring)] {
        let corner = SIMD2(rect.west, rect.north)
        return cuts.map { ($0, Ring($0.inner.map { ($0 - corner) / metre })) }
    }
    /// Sets the land right before a wall, or right behind it. Two tiles find the same at the edge between them: what lies on that is asked for along it, where both have the same land.
    /// - Parameter held: what is raised near it stays: the earth over another front's tube, the ground of a landmark; behind a wall: what is cut out near it stays as low
    mutating func level(
        _ c: LandCut,
        _ foot: LandCut.Foot,
        _ rect: MercatorRect,
        isBehind: Bool = false,
        over held: [(cut: LandCut, ring: Ring)]
    ) {
        let corner = SIMD2(rect.west, rect.north), size = SIMD2(rect.width, rect.height) / metre,
            a = (foot.from - corner) / metre, b = (foot.to - corner) / metre, out = foot.out / metre
        let long = simd_length(b - a), way = (b - a) / long,
            head = isBehind ? LandCut.Back.begins : foot.inside + LandCut.ramp, ends = isBehind ? (
                -LandCut.far,
                -head
            ) : (-head, LandCut.far)
        var lines: [(SIMD2<Double>, SIMD2<Double>)] = isBehind ? [] : [(a - out * foot.inside, b - out * foot.inside)]
        lines += [
            (a - out * head, b - out * head),
            (a + out * ends.0, a + out * ends.1),
            (b + out * ends.0, b + out * ends.1)
        ]
        if isBehind, let back = foot.back { lines += back.bends(long).map { p, q in (
            a + way * p.x - out * p.y,
            a + way * q.x - out * q.y
        ) } }
        for (p, q) in lines {
            guard let (p, q) = Self.within(p, q, size), let i = insert(p), let j = insert(q) else { continue }
            draw(i, j)
        }
        let ring = c.inner.map { ($0 - corner) / metre }
        let low = ring.reduce(ring[0]) { simd_min($0, $1) }, high = ring.reduce(ring[0]) { simd_max($0, $1) }
        look(low, high)
        let now = turn
        var some: [Int32] = []
        for n in near.all {
            let t = pieces[n]
            func ask(_ i: Int32) {
                guard corners[i].seen != turn else { return }
                corners[i].seen = turn
                let e = spots[i] - a, before = simd_dot(e, out), along = simd_dot(e, way)
                // (beside a gallery the step itself is seen: the tile's own points in it have to lie on it)
                let isIn = isBehind ? before < -head + Self.same && before > -LandCut
                    .far : before > (foot.inside < 0 ? -head + Self.same : -foot.inside - Self.same) && before < LandCut
                    .far
                if isIn, along > -Self.same, along < long + Self.same { some.append(i) }
            }
            ask(t.a); ask(t.b); ask(t.c)
        }
        if !isBehind, foot.inside >= 0, some.contains(where: { corners[$0].wall > 0 }) { brinks() }
        // (first all are asked for, then all are changed: none is asked for where another has been)
        let new: [(i: Int32, height: Double, lean: SIMD2<Double>)] = some.compactMap { i in
            let p = spots[i], out = isBehind ? -out : out, more = LandCut.far - simd_dot(p - a, out), along = simd_dot(
                p - a,
                way
            ), step = LandCut.far - more + head
            let share = foot.fades > 0 ? max(0, min(1, (long - along) / foot.fades)) : foot.inside < 0 && step < LandCut
                .ramp - Self.same ? step / LandCut.ramp : 1
            // (and what is some millimetres beside that as what is on it: in the tile it may well be the same place)
            let edge = edges(p, Self.line)
            var q = p + out * more
            if edge != 0 {
                // (a tile's corner is one of four, and stays)
                let axis = edge < 4 ? 1 : 0
                guard edge < 4 || edge & 3 == 0, abs(out[axis]) > 0.35 else { return nil }
                // (and only as far as the cut reaches: what lies beyond that a tile may not have looked at)
                q = p
                q[axis] = max(0, low[axis], min(size[axis], high[axis], p[axis] + more / out[axis]))
            } else if let to = Self.within(p, q, size)?.1 { q = to }
            guard share > 0, let there = land(at: q) else { return nil }
            if isBehind, let back = foot.back {
                var most = min(there.height, back.most(along, LandCut.far - more, long))
                for o in held where o.ring.holds(p) { most = min(most, o.cut.height(.infinity, corner + p * metre)) }
                let old = corners[i].height, h = old + (max(old, most) - old) * share
                return h > old + 0.01 ? (i, h, corners[i].lean + (there.lean - corners[i].lean) * share) : nil
            }
            var least = c.height(-.infinity, corner + p * metre)
            for o in held where o.ring.holds(p) { least = max(least, o.cut.height(-.infinity, corner + p * metre)) }
            let low = max(there.height, least), old = corners[i].height, h = old + (min(old, low) - old) * share,
                lean = corners[i].lean + (there.lean - corners[i].lean) * share
            if h < old - 0.01 { return (i, h, lean) }
            // (and what is as low as that already is no part of the wall either: `cut`. It becomes no steeper by that, or it would look like one still)
            return foot.inside >= 0 && corners[i].wall > 0 && corners[i].brink != now && abs(low - old) < LandCut
                .level ? (
                    i,
                    old,
                    simd_length_squared(lean) < simd_length_squared(corners[i].lean) ? lean : corners[i].lean
                ) : nil
        }
        for n in new {
            if n.height == corners[n.i].height { light(n.i, n.lean); continue }
            (corners[n.i].height, corners[n.i].lean, corners[n.i].wall, corners[n.i].isChanged,
             corners[n.i].isGround) = (
                n.height,
                n.lean,
                0,
                true,
                false
            )
        }
        // (a step before the wall's face is seen: beside a gallery)
        guard foot.inside < 0 else { return }
        faces.append(SIMD2(out.x, -out.y) * Self.steep)
        look(low, high)
        func isBeside(_ i: Int32) -> Bool {
            let e = spots[i] - a, before = simd_dot(e, out), along = simd_dot(e, way)
            return before > -LandCut.far - Self.same && before < -foot.inside + Self.same && along > -Self
                .same && along < long + Self.same
        }
        for n in near.all {
            let t = pieces[n]
            // (Here and there the land falls away some decimetres before the edge already, as notches: that is the same wall, with their sides.)
            guard isBeside(t.a), isBeside(t.b), isBeside(t.c), case let rise = rise(t),
                  case let steep = simd_length(rise), steep > 1, simd_dot(
                      rise,
                      out
                  ) < 0.5 * steep else { continue }
            pieces[n].face = Int32(faces.count - 1)
        }
    }
    /// What lies as it did is ground from here on, with another light.
    private mutating func light(_ i: Int32, _ lean: SIMD2<Double>) {
        let c = corners[i]
        if !c.isChanged, c.wall > 0 { corners[i].before = Int32(before.count); before.append((c.lean, c.wall)) }
        (corners[i].lean, corners[i].wall, corners[i].isGround, corners[i].isChanged, corners[i].quay) = (
            lean,
            0,
            c.isGround || !c.isChanged,
            true,
            .nan
        )
    }
    /// Finds those of the corners near from which the land falls away steeply. They keep their light: with a flat way's they were pale teeth in the cliff below it. (On the tile's edge only a fall along that edge counts, which the tile beside it has too: or the two had another light there.)
    private func brinks() {
        for n in near.all {
            let t = pieces[n], (a, b, c) = (corners[t.a].height, corners[t.b].height, corners[t.c].height), low = min(
                a,
                b,
                c
            ) + 0.5
            guard max(a, b, c) > low else { continue }
            let p = spots[t.b] - spots[t.a], q = spots[t.c] - spots[t.a], flat = Self.cross(p, q)
            guard simd_length_squared((b - a) * q - (c - a) * p) > flat * flat else { continue }
            for i in [t.a, t.b, t.c] where corners[i].height > low {
                let at = spots[i], height = corners[i].height, edge = edges(at)
                if edge == 0 || [t.a, t.b, t.c]
                    .contains(where: { edges(spots[$0]) & edge != 0 && height - corners[$0].height > max(
                        0.5,
                        simd_distance(at, spots[$0])
                    ) }) { corners[i].brink = turn }
            }
        }
    }
    /// How a piece climbs, metres for each metre.
    private func rise(_ t: Piece) -> SIMD2<Double> {
        let p = spots[t.b] - spots[t.a], q = spots[t.c] - spots[t.a], h = SIMD2(
            corners[t.b].height - corners[t.a].height,
            corners[t.c].height - corners[t.a].height
        ), flat = Self.cross(p, q)
        return abs(flat) > 1e-9 ? SIMD2(h.x * q.y - h.y * p.y, h.y * p.x - h.x * q.x) / flat : .zero
    }
    /// Whether it is steeper than that, squared.
    private func isSteep(_ t: Piece, _ most: Double) -> Bool {
        let p = spots[t.b] - spots[t.a], q = spots[t.c] - spots[t.a], h = SIMD2(
            corners[t.b].height - corners[t.a].height,
            corners[t.c].height - corners[t.a].height
        ), flat = Self.cross(p, q)
        return simd_length_squared(h.x * q - h.y * p) > most * flat * flat
    }
    /// How high the land is at a place of the tile, and how it leans there.
    private mutating func land(at p: SIMD2<Double>) -> (height: Double, lean: SIMD2<Double>)? {
        look(p - 0.05, p + 0.05)
        var best = -1e-3, found: (t: Piece, u: Double, v: Double, w: Double)?
        for n in near.all {
            let t = pieces[n], a = spots[t.a] - p, b = spots[t.b] - p, c = spots[t.c] - p, area = Self.cross(
                b - a,
                c - a
            )
            guard abs(area) > 1e-9 else { continue }
            let v = Self.cross(c, a) / area, w = Self.cross(a, b) / area, u = 1 - v - w, least = min(u, v, w)
            if least > best { (best, found) = (least, (t, u, v, w)) }
        }
        return found.map { t, u, v, w in
            let (i, j, k) = (corners[t.a], corners[t.b], corners[t.c])
            return (u * i.height + v * j.height + w * k.height, u * i.lean + v * j.lean + w * k.lean)
        }
    }
    /// The part of a line on the tile.
    static func within(_ a: SIMD2<Double>, _ b: SIMD2<Double>,
                       _ size: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>)?
    {
        var from = 0.0, to = 1.0
        let d = b - a
        for axis in 0 ..< 2 {
            if abs(d[axis]) < 1e-9 { if a[axis] < 0 || a[axis] > size[axis] { return nil }; continue }
            let s = -a[axis] / d[axis], e = (size[axis] - a[axis]) / d[axis]
            (from, to) = (max(from, min(s, e)), min(to, max(s, e)))
        }
        guard to > from else { return nil }
        return (simd_clamp(a + d * from, .zero, size), simd_clamp(a + d * to, .zero, size))
    }

    /// Keeps the land inside a ring as it is now, as a lid over what will be cut there. What has one already is as low as that was cut.
    private mutating func cover(_ polygon: [SIMD2<Double>]) {
        let ring = Ring(polygon)
        look(ring.low, ring.high)
        for i in near.all where !pieces[i].isCovered {
            let t = pieces[i]
            guard ring.holds(middle(t)) else { continue }
            pieces[i].isCovered = true
            for v in [t.a, t.b, t.c] {
                if corners[v].lid < 0 { corners[v].lid = Int32(lid.corners.count); lid.corners.append((
                    spots[v],
                    corners[v]
                )) }
                lid.triangles.append(UInt32(corners[v].lid))
            }
        }
    }

    /// A corner once more, with another light and wall there. (With another light it is no quay's any more: that is level.)
    /// Only once every line is drawn and every lid kept (`draw`, `cover`): `shade`, `face` and `wall` come after all of those. A line would find one of the two at that place, and leave the other's pieces open.
    private mutating func twin(_ i: Int32, lean: SIMD2<Double>? = nil, wall: Double? = nil) -> Int32 {
        var c = corners[i]
        if let lean { (c.lean, c.quay) = (lean, .nan) }
        if let wall { c.wall = wall }
        spots.append(spots[i]); corners.append(c)
        return Int32(corners.count - 1)
    }

    /// Once all is cut: a step between a flat way and a cliff went from the light of the one at its foot to that of the other at its head, and where it is high, behind a gallery, white teeth stood in the dark rock. It has the light of the
    /// steeper of the two from its foot on; so there are two points at that, one for the way and one for the step.
    mutating func shade() {
        /// Of each corner: the light of the steepest step it is the foot of, and which one it has for that.
        struct Foot: BitwiseCopyable { var lean = SIMD2<Double>.zero, own: Int32 = -1, isFoot = false }
        let most = Pile(Foot(), corners.count)
        var steps: [Int] = []
        for n in 0 ..< pieces.count where pieces[n].isStep && !pieces[n].isHidden && pieces[n].face < 0 {
            let t = pieces[n]
            // (where the land is as high as the cut there is no step)
            guard isSteep(t, 0.5) else { continue }
            var lean = corners[t.a].lean
            if simd_length_squared(lean) < simd_length_squared(corners[t.b].lean) { lean = corners[t.b].lean }
            if simd_length_squared(lean) < simd_length_squared(corners[t.c].lean) { lean = corners[t.c].lean }
            steps.append(n)
            func set(_ i: Int32) {
                if corners[i].isFoot,
                   simd_length_squared(lean) >
                   simd_length_squared(most[i].isFoot ? most[i].lean : corners[i].lean)
                { (
                    most[i].lean,
                    most[i].isFoot
                ) = (lean, true) }
            }
            set(t.a); set(t.b); set(t.c)
        }
        func foot(_ i: Int32) -> Int32 {
            let m = most[i]
            guard m.isFoot, simd_length(m.lean - corners[i].lean) > 0.05 else { return i }
            if m.own >= 0 { return m.own }
            // (both are as high to the last bit: what is new is rounded otherwise than what lies as it did)
            (corners[i].isChanged, corners[i].isGround) = (true, false)
            most[i].own = twin(i, lean: m.lean)
            return most[i].own
        }
        for n in steps {
            let t = pieces[n], a = foot(t.a), b = foot(t.b), c = foot(t.c)
            if a != t.a || b != t.b || c != t.c { (pieces[n].a, pieces[n].b, pieces[n].c, pieces[n].isOther) = (
                a,
                b,
                c,
                true
            ) }
        }
        // (beside a gallery it has a light of its own: that of the slope below it was in stripes)
        guard !faces.isEmpty else { return }
        var ends: [SIMD2<Int32>: Int32] = [:]
        func end(_ i: Int32, _ face: Int32) -> Int32 {
            if let n = ends[SIMD2(i, face)] { return n }
            (corners[i].isChanged, corners[i].isGround) = (true, false)
            let n = twin(i, lean: faces[Int(face)])
            ends[SIMD2(i, face)] = n
            return n
        }
        for n in 0 ..< pieces.count where pieces[n].face >= 0 && !pieces[n].isHidden {
            let t = pieces[n], a = end(t.a, t.face), b = end(t.b, t.face), c = end(t.c, t.face)
            (pieces[n].a, pieces[n].b, pieces[n].c, pieces[n].isOther) = (a, b, c, true)
        }
    }

    /// Once all is cut: a step is a wall (`LandMesh.Point.wall`), from its foot to its head. Two thirds are enough for all of it, and not for the flat land beside it. (A bank that nothing was done to but that the way beside it has another light is as it was.)
    /// (Those left out in a tunnel's mouth, too: until the front is there they are drawn, and had streaks of the ground's picture. But they have points of their own where the road before them or the land behind them has the same: neither of
    /// the two is a wall. And a step may be in pieces of which no corner was moved: those a mouth's edges have cut out of its middle.)
    mutating func wall() {
        var steps: [Int] = [], left: [Int] = []
        func isNew(_ i: Int32) -> Bool {
            corners[i].isChanged && !corners[i].isGround
        }
        for n in 0 ..< pieces.count {
            let t = pieces[n], (a, b, c) = (corners[t.a].height, corners[t.b].height, corners[t.c].height)
            // (steeper than 60°)
            guard max(a, b, c) - min(a, b, c) > 1, t.isStep || t.isHidden || isNew(t.a) || isNew(t.b) || isNew(t.c),
                  isSteep(
                      t,
                      3
                  ) else { continue }
            if t.isHidden { left.append(n) } else { steps.append(n) }
        }
        for n in steps { let t = pieces[n]; for i in [t.a, t.b, t.c] { (corners[i].wall, corners[i].isChanged) = (
            2,
            true
        ) } }
        keep()
        guard !left.isEmpty else { return }
        let isDrawn = Pile(false, corners.count), own = Pile<Int32>(-1, corners.count)
        for t in pieces.all where !t.isHidden { isDrawn[t.a] = true; isDrawn[t.b] = true; isDrawn[t.c] = true }
        func point(_ i: Int32) -> Int32 {
            // (both are as high to the last bit: `shade`)
            corners[i].isChanged = true
            guard Int(i) < isDrawn.count, isDrawn[i], corners[i].wall != 2 else { corners[i].wall = 2; return i }
            if own[i] < 0 { own[i] = twin(i, wall: 2) }
            return own[i]
        }
        for n in left { let t = pieces[n], a = point(t.a), b = point(t.b), c = point(t.c); (
            pieces[n].a,
            pieces[n].b,
            pieces[n].c,
            pieces[n].isOther
        ) = (a, b, c, true) }
    }

    /// A wall that rises right beside a way was one before, and is: only what lies before it has become ground. So the two have points of their own at its foot, or that had the way's light and the ground's picture.
    private mutating func keep() {
        guard !before.isEmpty else { return }
        let own = Pile<Int32>(-1, corners.count)
        func point(_ i: Int32) -> Int32 {
            guard corners[i].isKept else { return i }
            if own[i] < 0 { let was = before[Int(corners[i].before)]; own[i] = twin(i, lean: was.lean, wall: was.wall) }
            return own[i]
        }
        for n in 0 ..< pieces.count where !pieces[n].isHidden {
            let t = pieces[n], (a, b, c) = (corners[t.a].height, corners[t.b].height, corners[t.c].height)
            guard corners[t.a].isKept || corners[t.b].isKept || corners[t.c].isKept, max(a, b, c) - min(a, b, c) > 1,
                  isSteep(
                      t,
                      3
                  ) else { continue }
            let (i, j, k) = (point(t.a), point(t.b), point(t.c))
            (pieces[n].a, pieces[n].b, pieces[n].c, pieces[n].isOther) = (i, j, k, true)
        }
    }

    /// The part of a polygon on the tile.
    static func clip(_ ring: [SIMD2<Double>], _ size: SIMD2<Double>) -> [SIMD2<Double>] {
        guard ring.contains(where: { $0.x < 0 || $0.y < 0 || $0.x > size.x || $0.y > size.y }) else { return ring }
        var p = ring
        for side in 0 ..< 4 {
            let axis = side & 1, limit = side < 2 ? 0 : size[axis], sign: Double = side < 2 ? 1 : -1
            var out: [SIMD2<Double>] = []
            for i in p.indices {
                let a = p[i], b = p[(i + 1) % p.count], da = (a[axis] - limit) * sign, db = (b[axis] - limit) * sign
                if da >= 0 { out.append(a) }
                if da * db < 0 { var m = a + (b - a) * (da / (da - db)); m[axis] = limit; out.append(m) }
            }
            p = out
        }
        return p
    }

    @inline(__always) fileprivate static func cross(_ a: SIMD2<Double>,
                                                    _ b: SIMD2<Double>) -> Double
    {
        a.x * b.y - a.y * b.x
    }

    private mutating func between(_ i: Int32, _ j: Int32, _ t: Double) -> Int32 {
        let a = corners[i], b = corners[j], p = spots[i]
        spots.append(p + (spots[j] - p) * t)
        corners.append(Corner(
            lean: a.lean + (b.lean - a.lean) * t,
            height: a.height + (b.height - a.height) * t,
            wall: a.wall + (b.wall - a.wall) * t,
            isFoot: a.isFoot || b.isFoot
        ))
        return Int32(corners.count - 1)
    }
    /// A new piece of one of the tile's triangles.
    /// - Parameter t: the piece it is a part of
    private mutating func add(_ a: Int32, _ b: Int32, _ c: Int32, _ t: Piece) {
        let i = Int32(pieces.count), box = box(a, b, c)
        pieces.append(Piece(
            a: a,
            b: b,
            c: c,
            root: t.root,
            face: t.face,
            isHidden: t.isHidden,
            isStep: t.isStep,
            isCovered: t.isCovered
        ))
        boxes.append(Slot(box: box, next: boxes[t.root].next))
        boxes[t.root].next = i
    }
    /// One in the place of another it is a part of: from here on that is only looked at where this lies.
    private func set(_ i: Int32, _ a: Int32, _ b: Int32, _ c: Int32) {
        (pieces[i].a, pieces[i].b, pieces[i].c, pieces[i].isOther) = (a, b, c, true)
        boxes[i].box = box(a, b, c)
    }

    /// A new point of the mesh; or the one that is there already.
    private mutating func insert(_ p: SIMD2<Double>) -> Int32? {
        var next = (i: Int32(-1), away: Self.same * Self.same), best = -Double.infinity, inside = Int32(-1), share = (
            0.0,
            0.0,
            0.0
        )
        // (on the tile's edge only what is on that, too, is the same point: the tile beside it has nothing of what lies further in, and both need a point there)
        let edge = edges(p)
        look(p - 0.1, p + 0.1)
        func isSame(_ i: Int32) -> Bool {
            edge == 0 || edges(spots[i]) & edge == edge
        }
        for n in near.all {
            let t = pieces[n], a = spots[t.a] - p, b = spots[t.b] - p, c = spots[t.c] - p
            let (da, db, dc) = (a.x * a.x + a.y * a.y, b.x * b.x + b.y * b.y, c.x * c.x + c.y * c.y)
            if da < next.away, isSame(t.a) { next = (t.a, da) }
            if db < next.away, isSame(t.b) { next = (t.b, db) }
            if dc < next.away, isSame(t.c) { next = (t.c, dc) }
            let area = Self.cross(b - a, c - a)
            guard abs(area) > 1e-9 else { continue }
            let v = Self.cross(c, a) / area, w = Self.cross(a, b) / area, u = 1 - v - w, least = min(u, v, w)
            if least > best { (best, inside, share) = (least, n, (u, v, w)) }
        }
        if next.i >= 0 { return next.i }
        guard best > -1e-3 else { return nil }
        let t = pieces[inside], area = abs(Self.cross(spots[t.b] - spots[t.a], spots[t.c] - spots[t.a]))
        // On an edge: that is split, for both triangles on it.
        for k in 0 ..< 3 {
            let (s, i, j) = k == 0 ? (share.0, t.b, t.c) : k == 1 ? (share.1, t.c, t.a) : (share.2, t.a, t.b),
                from = spots[i], d = spots[j] - from
            // (nor does what lies further in split the tile's edge)
            guard s * area / simd_length(d) < Self.line, case let on = edges(spots[i]) & edges(spots[j]),
                  edge == 0 ? on == 0 : on & edge != 0 else { continue }
            let m = between(i, j, max(0, min(1, simd_dot(p - from, d) / simd_length_squared(d))))
            for n in near.all {
                let o = pieces[n]
                func on(_ x: Int32, _ y: Int32) -> Int32 {
                    x == i && y == j || x == j && y == i ? m : -1
                }
                split(n, on(o.a, o.b), on(o.b, o.c), on(o.c, o.a))
            }
            return m
        }
        let m = Int32(corners.count), (a, b, c) = (corners[t.a], corners[t.b], corners[t.c])
        spots.append(p)
        corners.append(Corner(
            lean: a.lean * share.0 + b.lean * share.1 + c.lean * share.2,
            height: share.0 * a.height + share.1 * b.height + share.2 * c.height,
            wall: share.0 * a.wall + share.1 * b.wall + share.2 * c.wall,
            isFoot: a.isFoot || b.isFoot || c.isFoot
        ))
        set(inside, t.a, t.b, m)
        add(t.b, t.c, m, t)
        add(t.c, t.a, m, t)
        return m
    }

    /// Which of the tile's four edges a place is on. (To the micrometre: a point some millimetres further in, that was taken for one on it, got what belongs there. So the edge had one point less than that of the tile beside it.)
    private func edges(_ p: SIMD2<Double>, _ near: Double = 1e-6) -> Int {
        let far = square * Double(Self.net) - near
        return (p.x < near ? 1 : 0) | (p.x > far.x ? 2 : 0) | (p.y < near ? 4 : 0) | (p.y > far.y ? 8 : 0)
    }
    /// Makes a line between two points an edge of the mesh: whatever it crosses gets a point there.
    private mutating func draw(_ a: Int32, _ b: Int32) {
        guard a != b else { return }
        let from = spots[a], way = spots[b] - from, long = simd_length(way), d = way / long
        begin = Int32(new.count)
        // (those that are split are not looked at again: their pieces end at the line)
        look(simd_min(from, from + way), simd_max(from, from + way), along: (from, d))
        for n in near.all {
            let t = pieces[n], p = Self.cross(d, spots[t.a] - from), q = Self.cross(d, spots[t.b] - from),
                r = Self.cross(
                    d,
                    spots[t.c] - from
                )
            guard min(p, q, r) < -Self.line, max(p, q, r) > Self.line else { continue }
            split(
                n,
                cross(t.a, t.b, p, q, from, d, long),
                cross(t.b, t.c, q, r, from, d, long),
                cross(t.c, t.a, r, p, from, d, long)
            )
        }
    }
    /// The point where the line crosses an edge, whose ends are so far to its two sides; less than nothing where it does not.
    private mutating func cross(
        _ i: Int32,
        _ j: Int32,
        _ a: Double,
        _ b: Double,
        _ from: SIMD2<Double>,
        _ d: SIMD2<Double>,
        _ long: Double
    ) -> Int32 {
        guard a * b < 0, abs(a) > Self.line, abs(b) > Self.line else { return -1 }
        // (always from the lower number to the higher: so both triangles at an edge find the same)
        let (p, q, f) = i < j ? (i, j, a / (a - b)) : (j, i, b / (b - a)), s = spots[p],
            m = s + (spots[q] - s) * f - from, along = m.x * d.x + m.y * d.y
        guard along > 0, along < long else { return -1 }
        var k = corners[p].made
        while k >= begin { if new[k].b == q { return new[k].m }; k = new[k].next }
        let i = between(p, q, f)
        new.append(Made(b: q, m: i, next: corners[p].made))
        corners[p].made = Int32(new.count - 1)
        return i
    }

    /// In its place, at new points on its three edges: less than nothing where there is none.
    private mutating func split(_ n: Int32, _ x: Int32, _ y: Int32, _ z: Int32) {
        let t = pieces[n], (a, b, c) = (t.a, t.b, t.c)
        switch (x >= 0, y >= 0, z >= 0) {
        case (false, false, false): break
        case (true, false, false): set(n, a, x, c); add(x, b, c, t)
        case (false, true, false): set(n, b, y, a); add(y, c, a, t)
        case (false, false, true): set(n, c, z, b); add(z, a, b, t)
        case (true, true, false): set(n, x, b, y); add(a, x, y, t); add(a, y, c, t)
        case (false, true, true): set(n, y, c, z); add(b, y, z, t); add(b, z, a, t)
        case (true, false, true): set(n, z, a, x); add(c, z, x, t); add(c, x, b, t)
        case (true, true, true): set(n, a, x, z); add(x, b, y, t); add(z, y, c, t); add(x, y, z, t)
        }
    }
}
