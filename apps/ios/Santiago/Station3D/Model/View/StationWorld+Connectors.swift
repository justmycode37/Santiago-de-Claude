import Foundation
import simd

/// Stairs, escalators, ramps and lifts (station3d-solid.ts `buildConnectors`).
nonisolated extension StationWorldBuilder {
    mutating func connectors() {
        let eye = plan.firstPerson, lifts = plan.wayLifts, C = \StationWorld.body
        for c in plan.solid.connectors {
            if c.kind == "elevator" { lift(c, lifts); continue }
            guard c.pts.count > 1 else { continue }
            if plan.focus != nil,
               !c.pts.contains(where: { plan.isShown(XY($0.x, $0.y)) }) || !c.pts
                   .contains(where: { plan.onLevel(plan.level(ofHeight: $0.z)) }) { continue }
            let all = c.pts.map { V($0.x, $0.y, $0.z) }, rise = max(1e-3, abs(all[all.count - 1].y - all[0].y)),
                base = all.map(\.y).min()! + 0.05
            // a landing where it ends beside the floor
            for (k, k2) in [(0, 1), (all.count - 1, all.count - 2)] where !plan.isOnSlab(
                XY(c.pts[k].x, c.pts[k].y),
                z: c.pts[k].z
            ) {
                var o = all[k] - all[k2]; o.y = 0
                if length(o) < 1e-2 { continue }
                o = normalize(o)
                out[keyPath: C].box(
                    all[k] + o - V3(0, Float(StationPlan.slabT) / 2 + 0.02, 0),
                    V3(2, Float(StationPlan.slabT), Float(min(c.width, 2.4)) + 0.4),
                    yaw: atan2(-o.z, o.x),
                    look.step
                )
            }
            out.body.cutHeight = base; out.glass.cutHeight = base; out.lines.cutHeight = base
            for (p0, p1) in zip(all, all.dropFirst()) where distance(p0, p1) >= 0.05 {
                if abs(p1.y - p0.y) < 0.05 && c.kind != "ramp" { out.body.band(
                    p0,
                    p1,
                    Float(min(c.width, 2.4)),
                    lift: 0.03,
                    look.step
                ); continue }
                switch c.kind {
                case "escalator": escalator(p0, p1, c, eye)
                case "stairs" where !c.steep && c.steps != nil: stairs(
                        p0,
                        p1,
                        width: Float(min(c.width, 2.4)),
                        steps: Double(c.steps!) * Double(abs(p1.y - p0.y) / rise),
                        eye
                    )
                case "stairs": steep(p0, p1, width: Float(min(c.width, 2.4)))
                default: out.body.band(p0, p1, Float(min(c.width, 3)), lift: 0.05, look.step)
                }
            }
            out.body.cutHeight = nil; out.glass.cutHeight = nil; out.lines.cutHeight = nil
        }
    }

    private mutating func lift(_ c: Station3D.Solid.Connector, _ mine: [(xy: XY, zs: [Double])]) {
        guard let xy = c.xy, plan.isShown(xy) else { return }
        let zs = c.zs.filter { plan.onLevel(plan.level(ofHeight: $0)) }
        guard let lo = zs.min(), let hi = zs.max() else { return }
        let H = Float((hi - lo) * S) + 2.6, centre = V(xy, lo, H / 2), size = V3(2, H, 2),
            own = mine.first { Plane.length(
                $0.xy,
                xy
            ) < 4 }
        var edge = own != nil ? look.handrail : look.glassEdge
        edge.w = own != nil ? 0.85 : 0.7
        if own != nil { out.wayGlass.box(centre, size, glassColour(0.3)); out.wayLines.boxEdges(centre, size, edge) }
        else { out.glass.box(centre, size, glassColour(0.2)); out.lines.boxEdges(centre, size, edge) }
        for z in zs {
            let on = own?.zs.contains { abs($0 - z) < 0.3 } ?? false
            if on { out.wayMarks.ring(V(xy, z, 0.08), inner: 1.25, outer: 1.75, look.route) } else { out.body.ring(
                V(xy, z, 0.06),
                inner: 1.25,
                outer: 1.5,
                look.glassEdge
            ) }
        }
    }

    private func side(_ d: V3, _ w: Float) -> V3 {
        let l = max(hypot(d.x, d.z), 1e-6); return V3(
            -d.z / l * w,
            0,
            d.x / l * w
        )
    }

    private mutating func escalator(_ p0: V3, _ p1: V3, _ c: Station3D.Solid.Connector, _ eye: Bool) {
        let (lo, hi) = p1.y >= p0.y ? (p0, p1) : (p1, p0), (from, to) = c.dir == "down" ? (hi, lo) : (lo, hi)
        let w = Float(min(1.2, max(1, c.width))), colour = look.escalator
        out.body.band(from, to, w, lift: 0.12, colour)
        // arrows the way it runs
        if c.dir == "up" || c.dir == "down" {
            let d = to - from, l = length(d), f = d / l, s = side(d, w * 0.32), n = Int(l / 1.4), up = V3(0, 0.16, 0)
            for k in 0 ..< max(0, n) {
                let tip = from + f * (Float(k) * 1.4 + 1.05) + up, back = f * 0.42, thick = f * 0.2
                for sgn: Float in [1, -1] { out.body.quad(
                    tip,
                    tip - thick,
                    tip - back - thick + s * sgn,
                    tip - back + s * sgn,
                    look.chevron
                ) }
            }
        }
        let half = side(to - from, w / 2 + 0.12)
        func at(_ p: V3, _ sgn: Float, _ up: Float) -> V3 {
            p + half * sgn + V3(0, up, 0)
        }
        for sgn: Float in [1, -1] {
            out.body.quad(at(from, sgn, -1.1), at(to, sgn, -1.1), at(to, sgn, 0.14), at(from, sgn, 0.14), look.truss)
            out.glass.quad(
                at(from, sgn, 0.14),
                at(to, sgn, 0.14),
                at(to, sgn, 1.09),
                at(from, sgn, 1.09),
                glassColour(0.2)
            )
            out.body.bar(at(from, sgn, 1.1), at(to, sgn, 1.1), 0.09, look.handrail)
        }
        out.body.quad(
            at(from, 1, -1.1),
            at(from, -1, -1.1),
            at(to, -1, -1.1),
            at(to, 1, -1.1),
            LinearColour.dim(look.riser, 0.7)
        )
        for p in [from, to] {
            out.body.quad(at(p, 1, -1.1), at(p, -1, -1.1), at(p, -1, 0.12), at(p, 1, 0.12), look.truss)
        }
    }

    private mutating func steep(_ p0: V3, _ p1: V3, width: Float) {
        let n = max(1, Int(distance(p0, p1) / 0.6))
        for k in 0 ..< n {
            let a = p0 + (p1 - p0) * (Float(k) / Float(n)), b = p0 + (p1 - p0) * (Float(k + 1) / Float(n)),
                m = a + (b - a) * 0.8
            out.body.band(a, m, width, lift: 0.05, look.step)
            out.body.band(m, b, width, lift: 0.05, look.riser)
        }
    }

    private mutating func stairs(_ p0: V3, _ p1: V3, width w: Float, steps: Double, _ eye: Bool) {
        let (lo, hi) = p1.y >= p0.y ? (p0, p1) : (p1, p0), d = hi - lo, run = V3(d.x, 0, d.z), len = length(run)
        if len < 0.2 || d.y < 0.05 { return }
        let n = max(2, min(Int(steps.rounded()), 24, Int(len / 0.28))), N = Float(n), s = side(d, w / 2), T = min(
            0.45 * Float(S),
            d.y * 0.5
        ), fc = min(1, T / max(d.y, 1e-3))
        let wide = (w / 2 + 0.06) / (w / 2), inner = 1 - 0.12 / (w / 2)
        let sideC = LinearColour.mix(look.riser, look.step, 0.35), underC = LinearColour.dim(look.riser, 0.7)
        func at(_ f: Float, _ y: Float, _ k: Float) -> V3 {
            var v = lo + run * f + s * k; v.y = y; return v
        }
        func under(_ f: Float) -> Float {
            max(lo.y, lo.y + d.y * f - T)
        }
        func top(_ f: Float) -> Float {
            min(hi.y, lo.y + d.y * (f + 1 / N)) + 0.12
        }
        for k in 0 ..< n {
            let f0 = Float(k) / N, f1 = Float(k + 1) / N, yb = lo.y + d.y * f0,
                yt = lo.y + d.y * f1 - (k == n - 1 ? 0.02 : 0)
            out.body.quad(at(f0, yb, 1), at(f0, yb, -1), at(f0, yt, -1), at(f0, yt, 1), look.riser)
            out.body.quad(at(f0, yt, 1), at(f0, yt, -1), at(f1, yt, -1), at(f1, yt, 1), look.step)
        }
        for sgn: Float in [1, -1] {
            out.body.quad(
                at(0, lo.y, sgn * wide),
                at(fc, lo.y, sgn * wide),
                at(fc, top(fc), sgn * wide),
                at(0, top(0), sgn * wide),
                sideC
            )
            out.body.quad(
                at(fc, lo.y, sgn * wide),
                at(1, under(1), sgn * wide),
                at(1, top(1), sgn * wide),
                at(fc, top(fc), sgn * wide),
                sideC
            )
            out.body.quad(
                at(0, top(0), sgn * wide),
                at(1, top(1), sgn * wide),
                at(1, top(1), sgn * inner),
                at(0, top(0), sgn * inner),
                look.step
            )
            if eye {
                let r0 = at(0, top(0), sgn * wide), r1 = at(1, top(1), sgn * wide), h0 = lo.y + d.y / N + 0.9,
                    h1 = hi.y + 0.9
                out.body.quad(r0, r1, V3(r1.x, h1 - 0.04, r1.z), V3(r0.x, h0 - 0.04, r0.z), sideC)
                out.body.bar(V3(r0.x, h0, r0.z), V3(r1.x, h1, r1.z), 0.06, look.handrail)
            } else {
                out.body.bar(at(0, lo.y + 0.9, sgn * 0.96), at(1, hi.y + 0.9, sgn * 0.96), 0.08, look.handrail)
            }
        }
        if fc < 1 { out.body.quad(at(fc, lo.y, 1), at(1, under(1), 1), at(1, under(1), -1), at(fc, lo.y, -1), underC) }
        out.body.quad(at(1, under(1), 1), at(1, under(1), -1), at(1, hi.y, -1), at(1, hi.y, 1), sideC)
    }
}
