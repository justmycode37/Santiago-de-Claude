//! Path distances follow the great circle. Projections and short distances use local metres.
pub(super) type Point = [f64; 2];
const M: f64 = 6_371_000. * std::f64::consts::PI / 180.;
const BLOCK: usize = 32;

fn delta(a: Point, b: Point) -> (f64, f64) {
    ((b[0] - a[0]) * ((a[1] + b[1]) / 2.).to_radians().cos(), b[1] - a[1])
}

pub(super) fn distance(a: Point, b: Point) -> f64 {
    let (x, y) = delta(a, b);
    (x * M).hypot(y * M)
}

pub(super) fn bearing(a: Point, b: Point) -> f64 {
    let (x, y) = delta(a, b);
    (x.atan2(y).to_degrees() + 360.) % 360.
}

fn km(a: Point, b: Point) -> f64 {
    let half = |d: f64| (d.to_radians() / 2.).sin().powi(2);
    let h = half(b[1] - a[1]) + a[1].to_radians().cos() * b[1].to_radians().cos() * half(b[0] - a[0]);
    12_742. * h.sqrt().min(1.).asin()
}

pub(super) struct Line<'a> {
    path: &'a [Point],
    cum: Vec<f64>,
    bounds: Vec<(Point, Point)>,
}

#[derive(Clone, Copy)]
pub(super) struct Foot {
    pub km: f64,
    pub d: f64,
}

impl<'a> Line<'a> {
    pub fn new(path: &'a [Point]) -> Self {
        let mut cum = Vec::with_capacity(path.len());
        cum.push(0.);
        let mut bounds = Vec::with_capacity((path.len() - 1).div_ceil(BLOCK));
        for i in (0..path.len() - 1).step_by(BLOCK) {
            let (mut lo, mut hi) = (path[i], path[i]);
            for j in i + 1..=(i + BLOCK).min(path.len() - 1) {
                cum.push(cum[j - 1] + km(path[j - 1], path[j]));
                for k in 0..2 {
                    lo[k] = lo[k].min(path[j][k]);
                    hi[k] = hi[k].max(path[j][k]);
                }
            }
            bounds.push((lo, hi));
        }
        Self { path, cum, bounds }
    }

    pub fn point(&self, km: f64) -> Point {
        let i = self.cum.partition_point(|&x| x < km).clamp(1, self.cum.len() - 1);
        let span = self.cum[i] - self.cum[i - 1];
        let t = if span > 0. { ((km - self.cum[i - 1]) / span).clamp(0., 1.) } else { 0. };
        let (a, b) = (self.path[i - 1], self.path[i]);
        std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t)
    }

    pub fn turn(&self, km: f64, head: f64) -> Option<f64> {
        let (a, b) = (self.point(km - 0.02), self.point(km + 0.02));
        let d = (bearing(a, b) - head).abs();
        (distance(a, b) >= 5.).then_some(d.min(360. - d))
    }

    pub fn toward(&self, km: f64, dest: Point) -> Option<bool> {
        let here = distance(self.point(km), dest);
        let on = (km + (here / 1000.).clamp(0.1, 1.)).min(*self.cum.last()?);
        (on - km >= 0.1).then(|| distance(self.point(on), dest) < here - (here / 4.).min(50.))
    }

    // A loop can pass the same fix several times. Keep one minimum per contiguous
    // stretch within tolerance, including when whole blocks between passes are skipped.
    pub fn passes(&self, p: Point, tol: f64) -> Vec<Foot> {
        let mut out = Vec::new();
        self.project(p, 0., Some(tol), |q| out.push(q));
        out
    }

    pub fn nearest(&self, p: Point, from: f64) -> Foot {
        let mut best = Foot { km: 0., d: f64::INFINITY };
        self.project(p, from, None, |q| best = q);
        best
    }

    // Without a tolerance, find one nearest point along the remaining path.
    fn project(&self, p: Point, from: f64, tolerance: Option<f64>, mut emit: impl FnMut(Foot)) {
        let kx = M * p[1].to_radians().cos();
        let tol = tolerance.unwrap_or(f64::INFINITY);
        let epsilon = if tolerance.is_some() { 0. } else { 1e-9 };
        let mut best: Option<Foot> = None;
        let mut limit = tol;
        for (block, &(lo, hi)) in self.bounds.iter().enumerate() {
            let start = block * BLOCK;
            let end = (start + BLOCK).min(self.path.len() - 1);
            if self.cum[end] < from {
                continue;
            }
            let dx = (p[0] - p[0].clamp(lo[0], hi[0])) * kx;
            let dy = (p[1] - p[1].clamp(lo[1], hi[1])) * M;
            if dx * dx + dy * dy > (limit + 1e-6).powi(2) {
                if tolerance.is_some() {
                    if let Some(q) = best.take() {
                        emit(q);
                    }
                }
                continue;
            }
            for j in start..end {
                if self.cum[j + 1] < from {
                    continue;
                }
                let (a, b) = (self.path[j], self.path[j + 1]);
                let (x, y) = ((a[0] - p[0]) * kx, (a[1] - p[1]) * M);
                let (dx, dy) = ((b[0] - a[0]) * kx, (b[1] - a[1]) * M);
                let len2 = dx * dx + dy * dy;
                let span = self.cum[j + 1] - self.cum[j];
                let min = if span > 0. { (from - self.cum[j]) / span } else { 0. };
                let t = if len2 > 0. { -(x * dx + y * dy) / len2 } else { 0. }.clamp(min.max(0.), 1.);
                let (x, y) = (x + t * dx, y + t * dy);
                if tolerance.is_none() && x * x + y * y > limit * limit {
                    continue;
                }
                let d = x.hypot(y);
                if d > tol {
                    if let Some(q) = best.take() {
                        emit(q);
                    }
                } else if best.is_none_or(|q| d < q.d - epsilon) {
                    best = Some(Foot { km: from.max(self.cum[j] + t * span), d });
                    limit = tolerance.unwrap_or(d);
                }
            }
        }
        if let Some(q) = best {
            emit(q);
        }
    }
}
