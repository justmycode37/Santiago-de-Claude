import CoreLocation
import Foundation
import simd

/// One cableway as a line in space: over its supports from the lower to the upper station, with the sag between them. What is drawn of its ropes and what hangs on them are the same line, to the centimetre.
nonisolated struct CablewayRope: Sendable {
    struct Spot: Sendable {
        /// Metres round the lower station, and above the sea: the middle between the two directions, the ground there, and the rope.
        var p: SIMD2<Double>, ground: Double, rope: Double, kind: CablewayFile.SpotKind
        /// Masts stand about square to the rope: metres their foot is further up the line than their head, and the land there above the sea.
        var lean = 0.0, foot = 0.0
        /// To the right of the way up, across the angle the line makes here; longer than 1 in a bend, so that the ropes stay as far apart between the supports.
        var right = SIMD2<Double>(1, 0)
        /// Metres from the lower station, on the map.
        var along = 0.0
        /// In the middle of the span that begins here, and in how many straight pieces that is drawn.
        var sag = 0.0, pieces = 1
    }
    let frame: LocalFrame, spots: [Spot]
    /// From the middle to each direction's rope, metres.
    let half: Double
    var length: Double { spots.last!.along }

    /// How far a piece may lie off the curve, metres.
    static let fine = 0.2
    private static func pieces(_ sag: Double) -> Int {
        min(40, max(1, Int((sag / fine).squareRoot().rounded(.up))))
    }

    /// - Returns: nil for one that has no length
    init?(_ line: CablewayFile.Line, of file: CablewayFile) {
        guard line.spots.count > 1, line.spots.lowerBound >= 0,
              line.spots.upperBound <= file.spots.count else { return nil }
        let all = file.spots[line.spots], frame = LocalFrame(BridgeFile.place(all.first!.point))
        var spots: [Spot] = []
        for s in all {
            let p = frame.metres(BridgeFile.place(s.point))
            var new = Spot(
                p: p,
                ground: Double(s.point.z) / 100,
                rope: Double(s.rope) / 100,
                kind: s.kind,
                lean: Double(s.lean) / 100,
                foot: Double(s.foot) / 100,
                sag: Double(max(0, s.sag)) / 100
            )
            if let last = spots.last {
                let l = simd_distance(last.p, p)
                // (twice the same place has no direction)
                guard l > 0.5 else {
                    (spots[spots.count - 1].sag, spots[spots.count - 1].pieces) = (new.sag, Self.pieces(new.sag))
                    if new.kind == .station { spots[spots.count - 1].kind = .station }
                    continue
                }
                new.along = last.along + l
            }
            new.pieces = Self.pieces(new.sag)
            spots.append(new)
        }
        guard spots.count > 1 else { return nil }
        for i in spots.indices {
            let came = simd_normalize(spots[max(1, i)].p - spots[max(1, i) - 1].p), goes = simd_normalize(spots[min(
                spots.count - 1,
                i + 1
            )].p - spots[min(spots.count - 1, i + 1) - 1].p)
            let sum = came + goes, d = simd_length(sum) > 0.2 ? simd_normalize(sum) : goes
            spots[i].right = SIMD2(d.y, -d.x) / max(0.7, simd_dot(d, goes))
        }
        (self.frame, self.spots, half) = (frame, spots, Double(line.gauge) / 2)
    }

    /// One rope drawn taut from a place to another, as low as it can hang and still clear the land: for what runs where no rope is known.
    /// - Parameter land: metres above the sea of the land; nil: not known yet
    init?(taut a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, over land: (CLLocationCoordinate2D) -> Double?) {
        let frame = LocalFrame(a), way = frame.metres(b), long = simd_length(way)
        guard long > 20 else { return nil }
        // (so close to each other that no hill between two of them sticks out by more than some decimetres)
        let n = min(300, max(4, Int(long / 10))), d = way / long
        var spots: [Spot] = []
        for i in 0 ... n {
            let s = long * Double(i) / Double(n), p = d * s
            guard let ground = land(frame.place(p)) else { return nil }
            let rope: Double = ground + CablewayArm.plain + Self.clear * min(1, min(s, long - s) / 60)
            let new = Spot(
                p: p,
                ground: ground,
                rope: rope,
                kind: i == 0 || i == n ? .station : .bend,
                foot: ground,
                right: SIMD2(d.y, -d.x),
                along: s
            )
            // (it touches only what sticks out)
            while spots.count > 1 {
                let a = spots[spots.count - 2], b = spots[spots.count - 1],
                    came = (b.rope - a.rope) / (b.along - a.along), goes = (new.rope - a.rope) / (new.along - a.along)
                guard came <= goes else { break }
                spots.removeLast()
            }
            spots.append(new)
        }
        (self.frame, self.spots, half) = (frame, spots, 0)
    }
    /// Metres between the land and a cabin's floor on such a one, away from the stations.
    private static let clear = 9.0

    /// The span a place of the line is in.
    func span(at s: Double) -> Int {
        var (low, up) = (0, spots.count - 1)
        while up - low > 1 { let m = (low + up) / 2; if spots[m].along <= s { low = m } else { up = m } }
        return low
    }

    /// Metres above the sea a share of the way along a span, on the pieces it is drawn in.
    private func height(_ i: Int, _ t: Double) -> Double {
        let a = spots[i], b = spots[i + 1], n = Double(a.pieces), k = min(n - 1, (t * n).rounded(.down)), u = k / n,
            v = (k + 1) / n
        func curve(_ t: Double) -> Double {
            a.rope + (b.rope - a.rope) * t - 4 * a.sag * t * (1 - t)
        }
        return curve(u) + (curve(v) - curve(u)) * (t * n - k)
    }

    /// The rope so many metres along the line; beyond a station straight on and level.
    /// - Parameter across: metres to the right of the way up: `half` for the rope of one direction, `-half` for the other's, 0 for the middle between them
    func at(_ s: Double, across: Double = 0) -> SIMD3<Double> {
        let on = min(length, max(0, s)), i = span(at: on), a = spots[i], b = spots[i + 1],
            t = (on - a.along) / (b.along - a.along)
        let p = a
            .p + (b.p - a.p) * t + (a.right + (b.right - a.right) * t) * across + (b.p - a.p) / (b.along - a.along) *
            (s - on)
        return SIMD3(p, height(i, t))
    }

    /// Which way the line goes there, of one metre, up the line. (It turns within some metres at a support, as the cabin on it does.)
    func toward(_ s: Double) -> SIMD2<Double> {
        let on = min(length, max(0, s)), turn = 3.0
        return simd_normalize(at(min(length, on + turn)).xy - at(max(0, on - turn)).xy)
    }

    /// How steep the rope is on both sides of a support: metres up for each along, in the first and last piece at it.
    func slopes(at i: Int) -> (before: Double, after: Double) {
        func slope(_ i: Int, _ end: Double) -> Double {
            let l = spots[i + 1].along - spots[i].along, n = Double(spots[i].pieces)
            return (end == 0 ? height(i, 1 / n) - spots[i].rope : spots[i + 1].rope - height(i, 1 - 1 / n)) / (l / n)
        }
        let after = i < spots.count - 1 ? slope(i, 0) : nil, before = i > 0 ? slope(i - 1, 1) : nil
        return (before ?? after!, after ?? before!)
    }

    /// The nearest place of the line, and how far that is.
    func project(_ c: CLLocationCoordinate2D) -> (along: Double, away: Double) {
        let q = frame.metres(c)
        var best = (along: 0.0, away: Double.infinity)
        for i in 0 ..< spots.count - 1 {
            let a = spots[i], d = spots[i + 1].p - a.p, t = min(
                1,
                max(0, simd_dot(q - a.p, d) / simd_length_squared(d))
            ), away = simd_distance(q, a.p + d * t)
            if away < best.away { best = (a.along + (spots[i + 1].along - a.along) * t, away) }
        }
        return best
    }
}

nonisolated extension SIMD3 { var xy: SIMD2<Scalar> { SIMD2(x, y) } }

/// All cableways, and which are near a place.
nonisolated struct CablewayIndex: Sendable {
    let file: CablewayFile
    /// By the lines of the file; nil: one that cannot be drawn.
    let ropes: [CablewayRope?]
    /// Mercator's square round each, and how low and high it reaches.
    let boxes: [(rect: MercatorRect, low: Double, high: Double)]
    /// Which lines go over a square, or right beside it.
    let cells: [SIMD2<Int32>: [Int32]]
    /// What stands over some of their ends, and the land under their towers' legs.
    let halls: [CablewayHall], feet: CablewayFeet
    /// (some 600 m)
    static func key(_ x: Double, _ y: Double) -> SIMD2<Int32> {
        SIMD2(Int32(x * 45_000), Int32(y * 45_000))
    }

    init(_ file: CablewayFile, halls: [CablewayHall] = [], feet: CablewayFeet = CablewayFeet()) {
        (self.file, self.halls, self.feet) = (file, halls, feet)
        ropes = file.lines.map { CablewayRope($0, of: file) }
        boxes = ropes.map { r in
            guard let r else { return (MercatorRect(west: 2, north: 2, east: 2, south: 2), 0, 0) }
            var box = MercatorRect(west: 1, north: 1, east: 0, south: 0), low = Double.infinity, high = -Double.infinity
            for s in r.spots {
                let x = r.frame.x + s.p.x * r.frame.metre, y = r.frame.y - s.p.y * r.frame.metre,
                    wide = (r.half + 6) * r.frame.metre
                box = MercatorRect(
                    west: min(box.west, x - wide),
                    north: min(box.north, y - wide),
                    east: max(box.east, x + wide),
                    south: max(box.south, y + wide)
                )
                (low, high) = (min(low, s.ground - 5, s.foot - 5, s.rope - s.sag), max(high, s.rope + 5))
            }
            return (box, low, high)
        }
        var cells: [SIMD2<Int32>: [Int32]] = [:]
        for (i, r) in ropes.enumerated() {
            guard let r else { continue }
            var own: Set<SIMD2<Int32>> = []
            for s in stride(from: 0, through: r.length + 100, by: 100) {
                let p = r.at(min(s, r.length)), x = r.frame.x + p.x * r.frame.metre,
                    y = r.frame.y - p.y * r.frame.metre,
                    wide = (r.half + 70) * r.frame.metre
                for (u, v) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)] {
                    own.insert(Self.key(x + u * wide, y + v * wide))
                }
            }
            for k in own { cells[k, default: []].append(Int32(i)) }
        }
        self.cells = cells
    }

    /// The lines that come nearer than so many metres to a place.
    func near(_ c: CLLocationCoordinate2D, _ metres: Double) -> [Int] {
        let f = LocalFrame(c), r = metres * f.metre
        return boxes.indices.filter { i in
            let b = boxes[i].rect, dx = max(0, b.west - f.x, f.x - b.east), dy = max(0, b.north - f.y, f.y - b.south)
            return ropes[i] != nil && dx * dx + dy * dy < r * r
        }
    }
}

nonisolated extension CablewayIndex {
    /// How high the rope is that goes over a place in some direction, metres above the sea; nil: none does. A look into a table.
    /// - Parameter room: metres it may be beside the place
    func rope(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, room: Double = 12) -> Double? {
        nearest(
            c,
            toward,
            room
        ).flatMap { ropes[$0.line]?.at($0.along).z }
    }
    private func nearest(_ c: CLLocationCoordinate2D, _ toward: SIMD2<Double>,
                         _ room: Double) -> (line: Int, along: Double)?
    {
        var best: (away: Double, line: Int, along: Double)?
        let long = simd_length(toward)
        for i in cells[Self.key(LocalFrame.x(c.longitude), LocalFrame.y(c.latitude))] ?? [] {
            guard let r = ropes[Int(i)], case let p = r.project(c), p.away < r.half + room,
                  p.away < best?.away ?? .infinity else { continue }
            guard long == 0 || abs(simd_dot(r.toward(p.along), toward)) > 0.8 * long else { continue }
            best = (p.away, Int(i), p.along)
        }
        return best.map { ($0.line, $0.along) }
    }
    /// Which cableway a line is that some map has for one: its rope goes along that at three of five places. (The ends are often drawn to another corner of the station.)
    func line(along way: [CLLocationCoordinate2D], room: Double = 25) -> Int? {
        guard way.count > 1 else { return nil }
        let f = LocalFrame(way[0]), points = way.map(f.metres),
            steps = zip(points, points.dropFirst()).map { simd_distance(
                $0,
                $1
            ) }, long = steps.reduce(0, +)
        let hits = [0.1, 0.3, 0.5, 0.7, 0.9].compactMap { share -> Int? in
            var left = share * long, i = 0
            while i < steps.count - 1, left > steps[i] { left -= steps[i]; i += 1 }
            let p = points[i] + (points[i + 1] - points[i]) * (steps[i] > 0 ? min(1, left / steps[i]) : 0)
            return nearest(f.place(p), .zero, room)?.line
        }
        return hits.count > 2 ? hits[hits.count / 2] : nil
    }
    /// How high the floor of a cabin hangs there that is only a mark, seen from far away, and on which line: its place is the timetable's, which may be beside the rope.
    func floor(at c: CLLocationCoordinate2D,
               toward: SIMD2<Double>) -> (line: Int, sea: Double)?
    {
        nearest(c, toward, 40)
            .flatMap { n in ropes[n.line].map { (
                n.line,
                $0.at(n.along).z - CablewayArm.plain
            ) } }
    }
}

/// How far below its rope a cabin's floor hangs.
nonisolated enum CablewayArm {
    /// Metres from the floor of each modelled cabin to the rope in its grip or under its carriage, as `scripts/vehicles/models` has them. (A lift in a shaft hangs on none.)
    static let known: [String: Double] = [
        "neutral-gondola/cabin": 4.7, "neutral-cablecar/cabin": 6.2, "neutral-chair/chair": 3.4,
        "others-eiger/cabin": 6.0, "others-gondola/red": 4.7, "others-gondola/black": 4.7, "others-gondola/silver": 4.7,
        "others-gondola/blue": 4.7,
        "others-tramway/red": 6.4, "others-tramway/blue": 6.4, "others-tramway/dragon": 6.4,
        "others-entlebuch/rothorn": 8.0, "others-entlebuch/rossweid": 4.7, "others-entlebuch/marbachegg": 4.7,
        "others-gruetschalp/cabin": 7.9,
    ]
    /// That of a plain cabin without a model.
    static let plain = 6.4
}
