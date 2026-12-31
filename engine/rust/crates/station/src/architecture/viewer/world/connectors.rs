use super::*;
impl World {
    pub(super) fn connectors(&self, m: &mut Mesh, stretch: f64, lifts: &[Point]) {
        for c in &self.solid.connectors {
            if let Some(q) = c.xy {
                if self.near(q, 0.) {
                    self.lift(m, c, q, stretch, lifts.iter().any(|&a| len(sub(a, q)) < 1.5))
                }
                continue;
            }
            if !c.pts.iter().any(|&q| self.near(xy(q), 0.)) || !c.pts.iter().any(|q| self.shown(self.floor(q[2]))) {
                continue;
            }
            self.landings(m, c, stretch);
            let rise = c.pts.windows(2).map(|v| (v[0][2] - v[1][2]).abs()).sum::<f64>().max(0.01);
            let top = c.pts.iter().map(|v| v[2]).fold(f64::NEG_INFINITY, f64::max);
            let low = c.pts.iter().map(|v| v[2]).fold(f64::INFINITY, f64::min);
            let width = if c.width > 0. { c.width.clamp(0.5, 20.) } else { 1.5 };
            let ramp = c.kind == "ramp";
            let moving = c.kind == "escalator";
            for pair in c.pts.windows(2) {
                let (mut a, mut b) = (pair[0], pair[1]);
                if a[2] > b[2] {
                    std::mem::swap(&mut a, &mut b)
                }
                let length = len(sub(xy(b), xy(a)));
                if length < 0.01 {
                    continue;
                }
                let dz = b[2] - a[2];
                m.levels = [self.floor(a[2]), self.floor(b[2])];
                a[2] *= stretch;
                b[2] *= stretch;
                let side = p(left(unit(sub(xy(b), xy(a)))), 0.);
                let at = |t: f64, s, h| up(plus(plus(a, diff(b, a), t), side, s), h);
                let half = width / 2.;
                m.pass = "main";
                m.use_group("body");
                m.cut = Some(low * stretch);
                let tread = self.c(if moving {
                    match c.dir.as_deref() {
                        Some("up") => "up",
                        Some("down") => "down",
                        _ => "both",
                    }
                } else {
                    "step"
                });
                let n = (c.steps.map_or(dz / 0.17, |s| s as f64 * dz / rise).round().min(length / 0.28)).clamp(1., 48.)
                    as usize;
                if c.kind == "stairs" && !c.steep && dz > 0.08 {
                    let dh = dz * stretch / n as f64;
                    for i in 0..n {
                        let x = i as f64 / n as f64;
                        let y = (i + 1) as f64 / n as f64;
                        m.quad(at(x, -half, dh), at(y, -half, 0.), at(y, half, 0.), at(x, half, dh), tread);
                        m.quad(at(x, -half, 0.), at(x, -half, dh), at(x, half, dh), at(x, half, 0.), self.c("riser"));
                        for s in [-half, half] {
                            m.tri(at(x, s, 0.), at(y, s, 0.), at(x, s, dh), self.c("riser"))
                        }
                    }
                    m.quad(
                        at(0., half, -0.25),
                        at(1., half, -0.25),
                        at(1., -half, -0.25),
                        at(0., -half, -0.25),
                        self.c("truss"),
                    );
                    self.is_rimmed(m, self.pov);
                    for s in [-half, half] {
                        m.quad(at(0., s, -0.25), at(1., s, -0.25), at(1., s, 0.), at(0., s, 0.), self.c("truss"))
                    }
                } else {
                    self.is_rimmed(m, self.pov);
                    m.beam(up(a, -0.3), up(b, -0.3), width, 0.3, self.c("truss"));
                    m.alpha = None;
                    m.beam(up(a, 0.012), up(b, 0.012), width, 0., tread);
                    if moving || c.steep {
                        let count = (length / if moving { 2. } else { 0.6 }).round().clamp(1., 500.) as usize;
                        m.mat = 7.;
                        for i in 0..count {
                            let x = (i as f64 + 0.5) / count as f64;
                            let f = match c.dir.as_deref() {
                                Some("up") => 1.,
                                Some("down") => -1.,
                                _ => 0.,
                            };
                            for s in [-1., 1.] {
                                m.beam(
                                    at(x - 0.1 * f / count as f64, s * half * 0.7, 0.03),
                                    at(x + 0.1 * f / count as f64, 0., 0.03),
                                    0.075,
                                    0.,
                                    0xffffff,
                                )
                            }
                        }
                    }
                }
                for sign in [-1., 1.] {
                    let s = sign * half;
                    if ramp && low < -0.5 && top <= 0. && top > low + 1. {
                        m.pass = "pov";
                        if self.pov || self.compact {
                            let lo = at(0., s, -0.12);
                            let hi = at(1., s, -0.12);
                            let cap = top - 0.025;
                            concrete(m, [lo, hi, p(xy(hi), cap), p(xy(lo), cap)], self.c("bed"))
                        }
                    }
                    for pov in [false, true] {
                        if !self.compact && self.pov != pov {
                            continue;
                        }
                        m.pass = if pov { "pov" } else { "over" };
                        let scale = if self.compact && !pov { 1. / STRETCH } else { 1. };
                        let h = 0.94 * scale;
                        glass(m, false);
                        m.cut = Some(low * stretch);
                        m.quad(at(0., s, 0.), at(1., s, 0.), at(1., s, h), at(0., s, h), self.c("glass"));
                        m.use_group("body");
                        m.cut = Some(low * stretch);
                        self.is_rimmed(m, pov);
                        m.beam(
                            at(0., s, h),
                            at(1., s, h),
                            if moving { 0.14 } else { 0.075 },
                            0.06 * scale,
                            self.c("handrail"),
                        );
                        if ramp {
                            m.beam(at(0., s, 0.), at(1., s, 0.), 0.16, 0.16 * scale, self.c("riser"))
                        }
                        if !pov {
                            let rim = Rim { high: 0.06, face: self.c("handrail"), is_side: false };
                            let h = if self.strokes { h + rim.high } else { h };
                            self.rim(m, at(0., s, h), at(1., s, h), rim);
                            if ramp {
                                let rim = Rim { high: 0.16, face: self.c("riser"), is_side: false };
                                self.plain_rim(m, at(0., s, 0.16), at(1., s, 0.16), rim)
                            }
                            // (its outer side is on the right of a line that goes round it)
                            let ends = if sign < 0. { [0., 1.] } else { [1., 0.] };
                            let [a, b] = ends.map(|t| at(t, s, 0.));
                            self.plain_rim(m, a, b, Rim { high: 0.28, face: self.c("truss"), is_side: true })
                        }
                    }
                }
            }
        }
    }
}
impl World {
    /// The shaft from floor to floor, so that a cutaway can lift the storeys above, and its housing on the top one.
    fn lift(&self, m: &mut Mesh, c: &Passage, q: Point, stretch: f64, mine: bool) {
        let zs: Vec<_> = c.zs.iter().copied().filter(|&z| self.shown(self.floor(z))).collect();
        let ring = square(q, 1.);
        m.pass = "main";
        for &z in &zs {
            m.level(self.floor(z));
            m.use_group(if mine { "wayMarks" } else { "body" });
            m.mat = 7.;
            let at = |i: usize, r| {
                let a = i as f64 * TAU / 24.;
                p(add(q, [a.cos(), a.sin()], r), z * stretch + 0.05)
            };
            let (wide, col) = if mine { (1.75, self.c("route")) } else { (1.5, self.c("glassEdge")) };
            for j in 0..24 {
                m.quad(at(j, 1.25), at(j, wide), at(j + 1, wide), at(j + 1, 1.25), col)
            }
        }
        let edge = self.c("glassEdge");
        for (i, &z) in zs.iter().enumerate() {
            let next = zs.get(i + 1).copied();
            let (a, b) = (self.floor(z), self.floor(next.unwrap_or(z)));
            m.levels = [a.min(b), a.max(b)];
            for pov in [false, true] {
                if !self.compact && self.pov != pov {
                    continue;
                }
                m.pass = if pov { "pov" } else { "over" };
                let scale = if self.compact && !pov { 1. / STRETCH } else { 1. };
                let low = z * stretch;
                let high = next.map_or(low + 2.6 * scale, |n| n * stretch);
                for ab in edges(&ring) {
                    glass(m, mine);
                    wall(m, ab, low, high, self.c("glass"), 1.);
                    if pov {
                        m.use_group(if mine { "wayMarks" } else { "body" });
                        m.crate_at(p(add(q, sub(ab[0], q), 0.97), low), [0.055, 0.055, high - low], edge);
                        continue;
                    }
                    for (a, b) in [(p(ab[0], low), p(ab[0], high)), (p(ab[0], high), p(ab[1], high))] {
                        if mine && !self.compact {
                            m.use_group("wayLines");
                            m.alpha = Some(0.85);
                            m.line(a, b, self.c("handrail"))
                        } else {
                            line(m, a, b, edge)
                        }
                    }
                }
                if next.is_none() {
                    glass(m, mine);
                    let r = |i: usize| p(ring[i], high);
                    m.quad(r(0), r(1), r(2), r(3), self.c("glass"))
                }
            }
        }
    }

    /// Something to step onto where the end of stairs reaches no floor, as on a bridge or a pavement.
    fn landings(&self, m: &mut Mesh, c: &Passage, stretch: f64) {
        let n = c.pts.len();
        if n < 2 {
            return;
        }
        for (a, b) in [(c.pts[0], c.pts[1]), (c.pts[n - 1], c.pts[n - 2])] {
            let out = sub(xy(a), xy(b));
            if len(out) < 0.01 || self.on_slab(xy(a), a[2]) {
                continue;
            }
            m.pass = "main";
            m.use_group("body");
            m.level(self.floor(a[2]));
            let high = if self.compact { SLAB / STRETCH } else { SLAB };
            let from = [a[0], a[1], a[2] * stretch - high - 0.02];
            let to = p(add(xy(a), unit(out), 2.), from[2]);
            m.beam(from, to, if c.width > 0. { c.width.min(2.4) } else { 1.5 } + 0.4, high, self.c("step"))
        }
    }
    fn on_slab(&self, at: Point, z: f64) -> bool {
        let Some(l) = self.solid.levels.iter().find(|l| (l.z - z).abs() < 0.3) else { return true };
        self.solid
            .slabs
            .iter()
            .filter(|s| s.level == l.id)
            .any(|s| covers(&s.rings, at) || s.rings.iter().any(|r| edges(r).any(|ab| distance(at, ab) < 1.)))
    }
}
