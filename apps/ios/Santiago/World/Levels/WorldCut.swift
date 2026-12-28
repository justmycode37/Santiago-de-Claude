import CoreLocation
import Metal
import simd

/// What the world leaves out while a level of a station is looked at: all that stands, lies or hangs within the outline of the place one looks into, at any height, and all that stands between that and the eye.
/// The station's own model is there instead (`LevelPart`). A picture of the outlines and a few numbers: another level comes in by those, and no tile is made anew for it.
///
/// Whoever draws a thing that may lie there asks `WorldContext.isCut` and draws it with the program that asks `cutAway` for each pixel (`WorldShaders.common`); all others go on as ever.
struct WorldCut {
    /// Of the station: what `low` and `size` are measured from.
    let frame: LocalFrame
    /// The corner in the south-west, and to the one in the north-east; metres.
    let low: SIMD2<Double>, size: SIMD2<Double>
    /// One picture for each level, and before them an empty one: nothing is left out.
    let mask: any MTLTexture
    /// Which of them it was and which it is, and how far it has gone over, 0…1.
    var was: Int, now: Int, share: Double
    /// How high their ground is, metres above the sea; nil: no level.
    var tops: (was: Double?, now: Double?)
    /// How far all round it steps back, 0…1.
    var dim: Double
    /// Of the level that is or comes, and how high its floor lies above the sea.
    var field: LevelField?, height: Double?

    /// Its box as the parts have theirs: metres round the anchor.
    func box(_ f: WorldFrame) -> WorldCutBox {
        let c = SIMD2(frame.x - f.anchor.x, f.anchor.y - frame.y) / f.anchor.metre, k = frame.metre / f.anchor.metre
        return WorldCutBox(
            low: c + low * k,
            high: c + (low + size) * k,
            eye: f.eye,
            top: [tops.was, tops.now].compactMap { $0.map(f.up) }.min() ?? 0
        )
    }
    func isIn(_ p: CLLocationCoordinate2D) -> Bool {
        field?.contains(frame.metres(p)) ?? false
    }

    /// `WorldUniforms.cutAt`, `cutBy` and `cutUp`.
    func uniforms(_ f: WorldFrame) -> (at: SIMD4<Float>, by: SIMD4<Float>, up: SIMD4<Float>) {
        let b = box(f), s = b.high - b.low, p = b.low - SIMD2(f.eye.x, f.eye.y)
        func up(_ h: Double?) -> Float {
            Float((h.map(f.up) ?? 0) - f.eye.z)
        }
        return (
            SIMD4(Float(p.x), Float(p.y), Float(1 / s.x), Float(1 / s.y)),
            SIMD4(Float(share), Float(was), Float(now), Float(dim)),
            SIMD4(up(tops.was), up(tops.now), 0, 0)
        )
    }

    /// How a thing that stands on some of the levels (a bit for each) is drawn in this frame, as the parts' `shown`: whole things come and go by the same pattern as the levels. nil: not at all; 1: nothing is changed.
    func shown(_ floors: UInt32) -> Float? {
        func isOn(_ n: Int) -> Bool {
            n > 0 && floors >> UInt32(n - 1) & 1 != 0
        }
        if share >= 1 || isOn(was) == isOn(now) { return isOn(now) ? nil : 1 }
        return isOn(now) ? 1 - Float(share) : -Float(share)
    }
}

/// Where something may be left out in a frame.
struct WorldCutBox {
    var low: SIMD2<Double>, high: SIMD2<Double>
    /// The eye, and how high the lowest ground one looks at is.
    var eye: SIMD3<Double>, top: Double

    /// Whether a box lies over it, or between it and the eye.
    func meets(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool {
        var from = SIMD2(a.x, a.y), to = SIMD2(b.x, b.y)
        if b.z > top, eye.z > top {
            let left = eye.z - b.z
            guard left > 1 else { return true }
            let far = (eye.z - top) / left, e = SIMD2(eye.x, eye.y), p = e + (from - e) * far, q = e + (to - e) * far
            (from, to) = (simd_min(from, simd_min(p, q)), simd_max(to, simd_max(p, q)))
        }
        return from.x < high.x && to.x > low.x && from.y < high.y && to.y > low.y
    }
}

/// A station whose levels can be looked at stands ready: what stands on them is found out before one does (`floors`).
nonisolated struct WorldOpening: Sendable {
    /// Another number for another station.
    let id: Int
    let frame: LocalFrame, fields: [LevelField]

    /// Where another place's metres are in this one's: `offset + p * scale`.
    func from(_ f: LocalFrame) -> (offset: SIMD2<Double>, scale: Double) {
        (
            SIMD2(f.x - frame.x, frame.y - f.y) / frame.metre,
            f.metre / frame.metre
        )
    }

    /// Whether it may reach so far round a place.
    func isNear(_ f: LocalFrame, _ reach: SIMD2<Double>) -> Bool {
        guard let first = fields.first else { return false }
        let t = from(f), a = t.offset - reach * t.scale, b = t.offset + reach * t.scale, low = first.corner,
            high = low + first.size
        return a.x < high.x && b.x > low.x && a.y < high.y && b.y > low.y
    }

    /// The levels a triangle lies over, a bit for each, but those in `known`.
    func floors(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, known: UInt32 = 0) -> UInt32 {
        guard let first = fields.first else { return 0 }
        let low = simd_min(a, simd_min(b, c)), high = simd_max(a, simd_max(b, c)), all: UInt32 = (1 << UInt32(min(
            16,
            fields.count
        ))) - 1
        guard known != all, low.x < first.corner.x + first.size.x, high.x > first.corner.x,
              low.y < first.corner.y + first.size.y, high.y > first.corner.y else { return 0 }
        var out: UInt32 = 0
        let n = min(
            80,
            max(1, Int((max(simd_distance(a, b), max(simd_distance(b, c), simd_distance(c, a))) / 2).rounded(.up)))
        )
        for i in 0 ... n { for j in 0 ... (n - i) {
            let p = a + (b - a) * (Double(i) / Double(n)) + (c - a) * (Double(j) / Double(n))
            for (k, f) in fields.prefix(16).enumerated()
                where (known | out) >> UInt32(k) & 1 == 0 && f.contains(p) { out |= 1 << UInt32(k) }
        } }
        return out
    }
}

extension WorldContext {
    /// What one looks at there, and the map's plane with it: the floor of the level that is looked at, else the land.
    func foot(at p: CLLocationCoordinate2D) -> Double? {
        if let cut, let h = cut.height,
           cut.isIn(p) { h } else { height(at: p) }
    }
    /// Whether some of what lies in this box, metres round the anchor, may be left out in this frame.
    func isCut(_ low: SIMD3<Double>, _ high: SIMD3<Double>) -> Bool {
        cutBox?.meets(low, high) ?? false
    }
}
