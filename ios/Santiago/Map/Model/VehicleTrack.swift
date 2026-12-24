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
    }

    private static func length(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }

    func at(_ s: Double) -> SIMD2<Double> {
        let k = LiveGeo.segAt(lengths, s)
        return points[k - 1] + (points[k] - points[k - 1]) * min(1, max(0, (s - lengths[k - 1]) / (lengths[k] - lengths[k - 1])))
    }

    func direction(_ s: Double) -> SIMD2<Double> {
        let k = LiveGeo.segAt(lengths, s)
        return (points[k] - points[k - 1]) / (lengths[k] - lengths[k - 1])
    }

    func isNear(_ o: VehicleTrack, _ room: Double) -> Bool {
        low.x - room <= o.high.x && o.low.x - room <= high.x && low.y - room <= o.high.y && o.low.y - room <= high.y
    }

    /// How far `p` is from the stretch `a`…`b` of it, and where along it that is.
    private func distance(_ p: SIMD2<Double>, _ a: Double, _ b: Double) -> (d: Double, s: Double) {
        var best = Double.infinity, place = a, k = LiveGeo.segAt(lengths, a)
        while k < points.count, lengths[k - 1] < b || k == 1 {
            let from = points[k - 1], v = points[k] - from, l = lengths[k] - lengths[k - 1], q = p - from
            let s = min(min(l, b - lengths[k - 1]), max(max(0, a - lengths[k - 1]), (q.x * v.x + q.y * v.y) / l)), r = q - v * (s / l), d = r.x * r.x + r.y * r.y
            if d < best { (best, place) = (d, lengths[k - 1] + s) }
            k += 1
        }
        return (best.squareRoot(), place)
    }

    /// The first place on the stretch `a`…`b` of this one that is within `r` metres of the stretch `c`…`d` of another.
    private func first(_ a: Double, _ b: Double, _ o: VehicleTrack, _ c: Double, _ d: Double, within r: Double) -> (s: Double, there: Double)? {
        guard b > a, d > c else { return nil }
        var s = a
        while true {
            let n = o.distance(at(s), c, d)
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
            var s = hit.s, there = hit.there, least = Double.infinity, low = Double.infinity, high = -Double.infinity
            let turn = { let u = direction(s), v = o.direction(there); return u.x * v.x + u.y * v.y }()
            while true {
                let p = self.at(s), n = o.distance(p, c, d)
                guard n.d < near else { break }
                there = n.s
                let w = o.at(there) - p, u = direction(s), side = w.x * u.y - w.y * u.x
                (least, low, high) = (min(least, n.d), min(low, side), max(high, side))
                guard s < b else { break }
                s = min(b, s + 3)
            }
            let it = Contact(from: hit.s, to: s, there: hit.there, deep: least < on, turn: turn, right: low...high)
            if let was = found {
                found?.to = it.to
                found?.right = min(was.right.lowerBound, low)...max(was.right.upperBound, high)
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
        guard isNear(o, (width + o.width) / 2) else { return nil }
        let a = contact(0, reach, o, 0, o.body), b = o.contact(0, o.reach, self, 0, body)
        if a?.deep == true || b?.deep == true { return Meeting(a: a?.deep == true ? a : nil, b: b?.deep == true ? b : nil) }
        if let c = contact(body, reach, o, o.body, o.reach), c.deep, let d = o.contact(o.body, o.reach, self, body, reach), d.deep { return Meeting(a: c, b: d, ahead: true) }
        return a != nil || b != nil ? Meeting(a: a, b: b) : nil
    }
}
