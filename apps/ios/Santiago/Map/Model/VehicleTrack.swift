import CoreLocation
import Foundation

/// The rails or the lane a vehicle lies on, from its rear on past its front as far as it needs to brake: where two of them
/// come together is where one has to wait for the other.
nonisolated struct VehicleTrack {
    private var points: [SIMD2<Double>], lengths: [Double]
    /// Metres of it the vehicle covers, and as far as it is known.
    let body: Double, reach: Double
    let width: Double
    private var low: SIMD2<Double>, high: SIMD2<Double>
    /// The corners round each eight stretches between two points: what is far away is left out by them.
    private var boxes: [(low: SIMD2<Double>, high: SIMD2<Double>)] = []
    private static let eight = 8

    /// `line`: from its rear, in metres on a plane.
    init?(_ line: [SIMD2<Double>], body: Double, width: Double) {
        guard line.count > 1 else { return nil }
        points = [line[0]]
        lengths = [0]
        points.reserveCapacity(line.count)
        lengths.reserveCapacity(line.count)
        (low, high) = (line[0], line[0])
        for p in line.dropFirst() {
            let l = Self.length(p - points[points.count - 1])
            guard l > 0.01 else { continue }
            lengths.append(lengths[lengths.count - 1] + l)
            points.append(p)
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        guard points.count > 1 else { return nil }
        reach = lengths[lengths.count - 1]
        self.body = min(body, reach)
        self.width = width
        boxes.reserveCapacity(points.count / Self.eight + 1)
        for from in stride(from: 0, to: points.count - 1, by: Self.eight) {
            var box = (low: points[from], high: points[from])
            for k in from + 1 ... min(from + Self.eight, points.count - 1) { box = (
                pointwiseMin(box.low, points[k]),
                pointwiseMax(box.high, points[k])
            ) }
            boxes.append(box)
        }
    }

    private static func length(_ v: SIMD2<Double>) -> Double {
        (v.x * v.x + v.y * v.y).squareRoot()
    }

    func at(_ s: Double) -> SIMD2<Double> {
        let k = LiveGeo.segAt(lengths, s)
        return points[k - 1] + (points[k] - points[k - 1]) * min(
            1,
            max(0, (s - lengths[k - 1]) / (lengths[k] - lengths[k - 1]))
        )
    }

    func direction(_ s: Double) -> SIMD2<Double> {
        let k = LiveGeo.segAt(lengths, s)
        return (points[k] - points[k - 1]) / (lengths[k] - lengths[k - 1])
    }

    /// Which of `tracks` may meet at all: pairs of one kind whose corners come close, in the order of the list. The corners lie side
    /// by side in memory, so that hundreds of vehicles are told apart in some microseconds, sooner than a grid is filled.
    static func close(_ tracks: [(kind: Int, track: VehicleTrack)]) -> [(Int, Int)] {
        let corners = tracks.map { t in
            let room = t.track.width / 2
            return (
                low: SIMD4(t.track.low.x - room, t.track.low.y - room, -t.track.high.x - room, -t.track.high.y - room),
                high: SIMD4(t.track.high.x + room, t.track.high.y + room, -t.track.low.x + room, -t.track.low.y + room),
                kind: t.kind
            )
        }
        var all: [(Int, Int)] = []
        for i in corners.indices {
            let a = corners[i]
            for j in corners.indices.dropFirst(i + 1)
                where corners[j].kind == a.kind && Swift.all(a.low .<= corners[j].high)
            { all.append((
                i,
                j
            )) }
        }
        return all
    }

    /// How far `p` is from the stretch `a`…`b` of it, and where along it that is. `near`: the part it was nearest to the last time,
    /// where it most likely is again; it only saves looking at what is further away.
    private func distance(_ p: SIMD2<Double>, _ a: Double, _ b: Double, _ near: inout Int) -> (d: Double, s: Double) {
        func on(_ k: Int) -> (d: Double, s: Double) {
            let from = points[k - 1], v = points[k] - from, l = lengths[k] - lengths[k - 1], q = p - from
            let s = min(min(l, b - lengths[k - 1]), max(max(0, a - lengths[k - 1]), (q.x * v.x + q.y * v.y) / l)),
                r = q - v * (s / l)
            return (r.x * r.x + r.y * r.y, lengths[k - 1] + s)
        }
        let start = LiveGeo.segAt(lengths, a)
        var best = Double.infinity, place = a, k = start
        let most = near >= start && near < points.count && (lengths[near - 1] < b || near == 1) ? on(near)
            .d + 1e-6 : .infinity
        while k < points.count, lengths[k - 1] < b || k == 1 {
            if k == start || (k - 1) % Self.eight == 0 {
                let n = (k - 1) / Self.eight, box = boxes[n], out = pointwiseMax(
                    pointwiseMax(box.low - p, p - box.high),
                    .zero
                )
                if out.x * out.x + out.y * out.y > min(best, most) + 1e-6 { k = (n + 1) * Self.eight + 1; continue }
            }
            let it = on(k)
            if it.d < best { (best, place, near) = (it.d, it.s, k) }
            k += 1
        }
        return (best.squareRoot(), place)
    }

    /// The first place on the stretch `a`…`b` of this one that is within `r` metres of the stretch `c`…`d` of another.
    private func first(_ a: Double, _ b: Double, _ o: VehicleTrack, _ c: Double, _ d: Double,
                       within r: Double) -> (s: Double, there: Double)?
    {
        guard b > a, d > c else { return nil }
        var s = a, near = 0
        while true {
            let n = o.distance(at(s), c, d, &near)
            if n.d < r { return (s, n.s) }
            if s >= b { return nil }
            // (nothing is nearer than that: what is far away takes a few looks)
            s = min(b, s + max(2, n.d - r))
        }
    }

    /// A stretch of one on which another is too near.
    struct Contact {
        /// Metres along it where that begins and ends.
        var from: Double, to: Double
        /// Where along the other it begins.
        var there: Double
        /// They would lie in each other, not only touch.
        var deep: Bool
        /// The cosine of the angle between them where it begins: 1 the same way, −1 against each other.
        var turn: Double
        /// The other's middle line lies this far to its right, at least and at most.
        var right: ClosedRange<Double>
    }

    /// The first stretch of `a`…`b` on which the stretch `c`…`d` of the other lies in its way (to where it is the last time); else
    /// one where they touch.
    private func contact(_ a: Double, _ b: Double, _ o: VehicleTrack, _ c: Double, _ d: Double) -> Contact? {
        let near = (width + o.width) / 2 - 0.1, on = near * 0.55
        var at = a, touch: Contact?, found: Contact?
        while let hit = first(at, b, o, c, d, within: near) {
            var s = hit.s, there = hit.there, part = 0, least = Double.infinity, low = Double.infinity,
                high = -Double.infinity
            let turn = { let u = direction(s), v = o.direction(there); return u.x * v.x + u.y * v.y }()
            while true {
                let p = self.at(s), n = o.distance(p, c, d, &part)
                guard n.d < near else { break }
                there = n.s
                let w = o.at(there) - p, u = direction(s), side = w.x * u.y - w.y * u.x
                (least, low, high) = (min(least, n.d), min(low, side), max(high, side))
                guard s < b else { break }
                s = min(b, s + 3)
            }
            let it = Contact(from: hit.s, to: s, there: hit.there, deep: least < on, turn: turn, right: low ... high)
            if let was = found {
                found?.to = it.to
                found?.right = min(was.right.lowerBound, low) ... max(was.right.upperBound, high)
            } else if it.deep { found = it } else { touch = touch ?? it }
            at = s + 1
        }
        return found ?? touch
    }

    /// Where two come together.
    struct Meeting {
        /// On each of them; nil: the other does not lie in its way.
        var a: Contact?, b: Contact?
        /// Neither lies in the other's way yet: their ways come together ahead of both.
        var ahead = false
    }

    func meeting(_ o: VehicleTrack) -> Meeting? {
        let a = contact(0, reach, o, 0, o.body), b = o.contact(0, o.reach, self, 0, body)
        if a?.deep == true || b?.deep == true { return Meeting(
            a: a?.deep == true ? a : nil,
            b: b?.deep == true ? b : nil
        ) }
        if let c = contact(body, reach, o, o.body, o.reach), c.deep, let d = o.contact(
            o.body,
            o.reach,
            self,
            body,
            reach
        ), d.deep { return Meeting(a: c, b: d, ahead: true) }
        return a != nil || b != nil ? Meeting(a: a, b: b) : nil
    }
}
