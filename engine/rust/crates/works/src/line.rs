use glam::{DVec2, DVec3, Vec3Swizzles as _};

/// The middle line of a way, and how far what lies on it reaches to the left and to the right.
#[derive(Clone, Debug, Default)]
pub struct Line {
    pub points: Vec<DVec3>,
    pub sides: Vec<DVec2>,
    /// Metres along it, of each point.
    pub along: Vec<f64>,
}
/// A place on a line: its direction is one metre long.
#[derive(Clone, Copy, Debug)]
pub struct Spot {
    pub p: DVec3,
    pub d: DVec2,
    pub sides: DVec2,
}

/// A direction, of one metre; between two points at one place there is none: to the east.
pub fn way(v: DVec2) -> DVec2 {
    let l = v.length();
    if l > 1e-6 {
        v / l
    } else {
        DVec2::X
    }
}

impl Line {
    /// - `s`: of each point, or one for all
    pub fn new(p: &[DVec3], s: &[DVec2]) -> Self {
        let mut out = Self { points: vec![p[0]], sides: vec![s[0]], along: vec![0.] };
        for (i, q) in p.iter().enumerate().skip(1) {
            let l = q.xy().distance(out.points[out.points.len() - 1].xy());
            // (twice the same point has no direction)
            if l > 0.05 {
                out.points.push(*q);
                out.sides.push(if s.len() == 1 { s[0] } else { s[i] });
                out.along.push(out.length() + l);
            }
        }
        out
    }
    pub fn len(&self) -> usize {
        self.points.len()
    }
    pub fn length(&self) -> f64 {
        self.along[self.along.len() - 1]
    }
    /// Metres across, where it is widest.
    pub fn widest(&self) -> f64 {
        self.sides.iter().fold(0., |a, s| a.max(s.x + s.y))
    }
    pub fn first(&self) -> DVec3 {
        self.points[0]
    }
    pub fn last(&self) -> DVec3 {
        self.points[self.points.len() - 1]
    }
    /// Its first end (0), or its last one (1).
    pub fn tip(&self, end: usize) -> DVec3 {
        [self.first(), self.last()][end]
    }
    /// So many metres from its first end, or from its last one.
    pub fn from(&self, end: usize, s: f64) -> Spot {
        self.at(if end == 0 { s } else { self.length() - s })
    }

    pub fn at(&self, s: f64) -> Spot {
        if self.len() < 2 {
            return Spot { p: self.points[0], d: DVec2::X, sides: self.sides[0] };
        }
        let up = self.along.partition_point(|a| *a <= s).clamp(1, self.len() - 1);
        let low = up - 1;
        let l = self.along[up] - self.along[low];
        let t = if l > 1e-6 { ((s - self.along[low]) / l).clamp(0., 1.) } else { 0. };
        let d = self.points[up] - self.points[low];
        Spot { p: self.points[low] + d * t, d: way(d.xy()), sides: self.sides[low].lerp(self.sides[up], t) }
    }

    /// The line without its first or last so many metres. False: it is not that long.
    pub fn cut(&mut self, s: f64, at_end: bool) -> bool {
        if s <= 0.01 {
            return true;
        }
        let whole = self.length();
        if s >= whole - 0.5 {
            return false;
        }
        let to = if at_end { whole - s } else { s };
        let new = self.at(to);
        let keep = |i: &usize| if at_end { self.along[*i] < to - 0.05 } else { self.along[*i] > to + 0.05 };
        let keep: Vec<usize> = (0..self.len()).filter(keep).collect();
        let mut points: Vec<_> = keep.iter().map(|i| self.points[*i]).collect();
        let mut sides: Vec<_> = keep.iter().map(|i| self.sides[*i]).collect();
        let k = if at_end { points.len() } else { 0 };
        points.insert(k, new.p);
        sides.insert(k, new.sides);
        (self.points, self.sides) = (points, sides);
        self.measure();
        true
    }
    /// Its first or last point is there now. (One next to it at the same place goes: between the two there is no direction.)
    pub fn put(&mut self, p: DVec3, at_end: bool) {
        let last = self.len() - 1;
        self.points[if at_end { last } else { 0 }] = p;
        while self.len() > 2 {
            let k = if at_end { self.len() - 2 } else { 1 };
            if self.points[k].xy().distance(p.xy()) >= 0.05 {
                break;
            }
            self.points.remove(k);
            self.sides.remove(k);
        }
        self.measure();
    }
    fn measure(&mut self) {
        self.along = vec![0.];
        for w in self.points.windows(2) {
            self.along.push(self.along[self.along.len() - 1] + w[1].xy().distance(w[0].xy()));
        }
    }
    /// As wide as this at its first or last point, and as before a little further on.
    pub fn widen(&mut self, to: DVec2, over: f64, at_end: bool) {
        let was = self.sides[if at_end { self.sides.len() - 1 } else { 0 }];
        if (to - was).length() <= 0.05 {
            return;
        }
        let whole = self.length();
        let from = over.min(whole / 2.);
        self.add([if at_end { whole - from } else { from }]);
        for i in 0..self.len() {
            let s = if at_end { whole - self.along[i] } else { self.along[i] };
            if s < from {
                self.sides[i] += (to - was) * (1. - s / from);
            }
        }
    }
    /// The same line without the points it does not need: neither it nor its edges are anywhere further from where they were
    /// than so many metres to a side, and up or down. (Metres along it stay what they were.)
    pub fn thin(&mut self, flat: f64, high: f64) {
        let n = self.len();
        if n < 3 {
            return;
        }
        let keep = kept(n, |a, b, k| {
            let (p, s, long) = (self.points[a], self.sides[a], self.along[b] - self.along[a]);
            let t = (self.along[k] - self.along[a]) / long;
            let v = self.points[k] - p - (self.points[b] - p) * t;
            let u = (self.sides[k] - s - (self.sides[b] - s) * t).abs();
            (v.xy().length() / flat).max(v.z.abs() / high).max(u.x.max(u.y) / flat)
        });
        if keep.len() < n {
            self.points = keep.iter().map(|i| self.points[*i]).collect();
            self.sides = keep.iter().map(|i| self.sides[*i]).collect();
            self.along = keep.iter().map(|i| self.along[*i]).collect();
        }
    }
    /// The same line with points at these distances, too.
    pub fn add(&mut self, at: impl IntoIterator<Item = f64>) {
        let whole = self.length();
        let mut new: Vec<f64> = at.into_iter().filter(|s| *s > 0.05 && *s < whole - 0.05).collect();
        if new.is_empty() {
            return;
        }
        new.sort_by(f64::total_cmp);
        let old = std::mem::take(self);
        *self = Self { points: vec![old.points[0]], sides: vec![old.sides[0]], along: vec![0.] };
        let mut new = new.into_iter().peekable();
        for i in 1..old.len() {
            let (from, to) = (old.along[i - 1], old.along[i]);
            while let Some(x) = new.next_if(|x| *x < to) {
                // (never two at one place)
                if to - x > 0.05 && x - self.length() > 0.05 {
                    let t = (x - from) / (to - from);
                    self.points.push(old.points[i - 1].lerp(old.points[i], t));
                    self.sides.push(old.sides[i - 1].lerp(old.sides[i], t));
                    self.along.push(x);
                }
            }
            self.points.push(old.points[i]);
            self.sides.push(old.sides[i]);
            self.along.push(to);
        }
    }
}

/// Which of `n` places are needed for none to be missed: `off(a, b, k)` says how far the place `k` is from the straight way
/// between two others; up to 1 it may go.
pub fn kept(n: usize, off: impl Fn(usize, usize, usize) -> f64) -> Vec<usize> {
    let (mut keep, mut parts) = (vec![0, n - 1], vec![(0, n - 1)]);
    while let Some((a, b)) = parts.pop() {
        let (mut worst, mut at) = (1., 0);
        for k in a + 1..b {
            let far = off(a, b, k);
            if far > worst {
                (worst, at) = (far, k);
            }
        }
        if at > 0 {
            keep.push(at);
            parts.extend([(a, at), (at, b)]);
        }
    }
    keep.sort_unstable();
    keep.dedup();
    keep
}
