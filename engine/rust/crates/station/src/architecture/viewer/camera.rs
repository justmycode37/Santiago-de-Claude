use super::*;

#[derive(Deserialize)]
pub struct Frame {
    pub points: Vec<V>,
    pub elev: f64,
    pub az: Option<f64>,
    pub pad: f64,
    pub fov: f64,
    pub aspect: f64,
    // Available screen bounds in normalized device coordinates. A shifted
    // projection supplies centred bounds, a symmetric projection supplies
    // asymmetric bounds. Both solve the same four supporting planes.
    pub viewport: [f64; 4],
    #[serde(default)]
    pub most: f64,
    #[serde(default)]
    pub room: f64,
}
impl Frame {
    pub fn best(&self) -> Option<[V; 2]> {
        let [x, _, z] = diff(*self.points.last()?, self.points[0]);
        let az =
            self.az
                .map(f64::to_radians)
                .unwrap_or_else(|| if x.hypot(z) > 2. { x.atan2(z) + PI / 2. } else { PI / 4. });
        let (sp, cp) = self.elev.to_radians().sin_cos();
        let y = (self.fov.clamp(1., 175.).to_radians() / 2.).tan();
        let x = y * self.aspect.clamp(0.05, 20.);
        let [l, r, b, t] = self.viewport;
        let limits = |lo: f64, hi: f64, f: f64| {
            let h = (hi - lo).max(0.05) * 0.5 * f / self.pad.max(0.1);
            let c = (hi + lo) * 0.5 * f;
            (c - h, c + h)
        };
        let (l, r) = limits(l, r, x);
        let (b, t) = limits(b, t, y);
        let mut best = f64::INFINITY;
        let mut camera = None;
        for n in 0..=(self.most.clamp(0., 180.) / 15.) as i32 * 2 {
            let turn = if n % 2 == 0 { n / 2 } else { -(n + 1) / 2 } as f64 * 15.;
            let (s, c) = (az + turn.to_radians()).sin_cos();
            let back = [cp * s, sp, cp * c];
            let right = [c, 0., -s];
            let up = normal(back, right);
            let fit = |axis: V, lo: f64, hi: f64| {
                let (mut a, mut b) = (f64::NEG_INFINITY, f64::INFINITY);
                for &p in &self.points {
                    let x = scalar(p, axis);
                    let z = scalar(p, back);
                    a = a.max(x + z * hi);
                    b = b.min(x + z * lo);
                }
                ((a - b) / (hi - lo), move |eye: f64| (a + b - eye * (lo + hi)) * 0.5)
            };
            let (ex, cx) = fit(right, l, r);
            let (ey, cy) = fit(up, b, t);
            let (lo, hi) = self
                .points
                .iter()
                .map(|&p| scalar(p, back))
                .fold((f64::INFINITY, f64::NEG_INFINITY), |(a, b), z| (a.min(z), b.max(z)));
            let mid = (lo + hi) * 0.5;
            let eye = ex.max(ey).max(hi + 0.2).max(mid + 15.).max(mid + self.room * 2. / (r - l).min(t - b));
            let cost = (eye - mid) * (1. + turn.abs() / 400.);
            if cost < best {
                best = cost;
                // Centre the projected rectangle also on the less constrained axis.
                // The mid-plane centre alone is biased for a long oblique platform.
                let hi_depth = hi;
                let centre = |axis: V, guess: f64, aim: f64| {
                    let mut v = guess;
                    for _ in 0..5 {
                        let (lo, hi) = self
                            .points
                            .iter()
                            .map(|&p| (scalar(p, axis) - v) / (eye - scalar(p, back)))
                            .fold((f64::INFINITY, f64::NEG_INFINITY), |(lo, hi), q| (lo.min(q), hi.max(q)));
                        v += ((lo + hi) * 0.5 - aim) * (eye - hi_depth);
                    }
                    v
                };
                let at = plus(
                    plus([0.; 3], right, centre(right, cx(eye), (l + r) / 2.)),
                    up,
                    centre(up, cy(eye), (b + t) / 2.),
                );
                camera = Some([plus(at, back, eye), plus(at, back, mid)])
            }
        }
        camera
    }
}

#[derive(Deserialize)]
pub struct Cut {
    pub points: Vec<V>,
    pub ceilings: Vec<f64>,
    pub way: f64,
    pub radius: f64,
    pub limit: Option<usize>,
}
#[derive(Serialize)]
pub struct CutPiece {
    pub a: V,
    pub b: V,
    pub y: f64,
    pub r: f64,
}
impl Cut {
    pub fn pieces(&self) -> Vec<CutPiece> {
        let above = |y: f64| {
            self.ceilings.iter().filter(|&&h| h > y - self.way + 0.3).fold(y - self.way + 3., |h, c| h.min(c - 0.05))
        };
        let mut out = vec![];
        for ab in self.points.windows(2) {
            let (a, b) = (ab[0], ab[1]);
            let d = diff(b, a);
            let flat = d[0].hypot(d[2]);
            if flat < 0.5 && d[1].abs() > 1. {
                out.push(CutPiece { a, b, y: above(a[1].min(b[1])), r: 3.5 });
                continue;
            }
            if flat < 0.01 {
                continue;
            }
            let n = (d[1].abs() / 1.5).clamp(1., 24.) as usize;
            for i in 0..n {
                let p = plus(a, d, i as f64 / n as f64);
                let q = plus(a, d, (i + 1) as f64 / n as f64);
                out.push(CutPiece { a: p, b: q, y: above(p[1].max(q[1])), r: self.radius });
            }
        }
        if let Some(limit) = self.limit {
            while out.len() > limit.max(1) {
                let i = out
                    .windows(2)
                    .enumerate()
                    .min_by_key(|(_, p)| {
                        (p[0].r != self.radius || p[1].r != self.radius, (norm(diff(p[0].a, p[1].b)) * 1000.) as u64)
                    })
                    .map_or(0, |(i, _)| i);
                let next = out.remove(i + 1);
                let p = &mut out[i];
                p.b = next.b;
                p.y = p.y.max(next.y);
                p.r = p.r.max(next.r);
            }
        }
        out
    }
}
