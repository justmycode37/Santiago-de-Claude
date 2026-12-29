use super::Plan;
use std::collections::HashMap;

pub type Point = [f64; 2];
pub const DEG: f64 = 111_195.0;
const JOIN: f64 = 40.0;
pub const REACH: f64 = 300.0;
pub fn cos(lat: f64) -> f64 {
    (lat * std::f64::consts::PI / 180.0).cos()
}
// Match the scaled Math.hypot used by the web router. Even a last-bit
// difference in segment length can split a level trail into a tiny climb.
pub fn hypot(x: f64, y: f64) -> f64 {
    if !cfg!(target_arch = "wasm32") {
        return x.hypot(y);
    }
    let max = x.abs().max(y.abs());
    if max == 0.0 {
        return 0.0;
    }
    let ratio = x.abs().min(y.abs()) / max;
    (1.0 + ratio * ratio).sqrt() * max
}
pub fn dist(a: Point, b: Point, android: bool) -> f64 {
    let x = (a[0] - b[0]) * cos((a[1] + b[1]) / 2.0);
    let y = a[1] - b[1];
    let d = if android { kotlin_hypot(x, y) } else { hypot(x, y) };
    d * DEG
}

#[derive(Default)]
pub struct Vertices {
    points: Vec<Point>,
    owner: Vec<Option<usize>>,
    ids: HashMap<[u64; 2], usize>,
}

impl Vertices {
    pub fn at(&mut self, p: Point, f: usize, android: bool) -> usize {
        let key = p.map(|x| {
            if android {
                (x * 1e7 + 0.5).floor() as i64 as u64
            } else if x == 0.0 {
                0
            } else {
                x.to_bits()
            }
        });
        if let Some(&i) = self.ids.get(&key) {
            if self.owner[i] != Some(f) {
                self.owner[i] = None
            }
            return i;
        }
        let i = self.points.len();
        self.ids.insert(key, i);
        self.points.push(p);
        self.owner.push(Some(f));
        i
    }
}

#[derive(Clone, Copy, Default)]
pub struct Edge {
    pub to: usize,
    pub s: f64,
    pub m: f64,
    pub dz: f64,
    pub f: Option<usize>,
    pub grade: usize,
    pub reverse: bool,
    pub joined: bool,
    pub exit: bool,
}

impl Edge {
    pub fn walk(to: usize, m: f64) -> Self {
        Self { to, s: m, m, ..Self::default() }
    }
}

pub struct Graph {
    pub points: Vec<Point>,
    pub out: Vec<Vec<Edge>>,
    pub start: usize,
    pub end: usize,
    pub foot: usize,
    owner: Vec<Option<usize>>,
    android: bool,
    grid: HashMap<[i32; 2], Vec<usize>>,
}

fn cell(p: Point) -> [i32; 2] {
    p.map(|x| (x / (JOIN / DEG)).floor() as i32)
}

impl Graph {
    pub fn new(v: Vertices, p: &Plan) -> Self {
        let start = v.points.len();
        let mut grid: HashMap<_, Vec<_>> = HashMap::new();
        for (i, &x) in v.points.iter().enumerate() {
            grid.entry(cell(x)).or_default().push(i)
        }
        // After a short walk you must ski, ride, or board before walking again.
        // A separate copy of each vertex enforces this without search history.
        let mut points = v.points;
        points.extend([p.from, p.to]);
        points.extend_from_within(..start);
        Self {
            out: vec![vec![]; points.len()],
            points,
            start,
            end: start + 1,
            foot: start + 2,
            owner: v.owner,
            android: p.android,
            grid,
        }
    }

    pub fn extra(&mut self, point: Point) -> usize {
        self.points.push(point);
        self.out.push(vec![]);
        self.out.len() - 1
    }

    pub fn near(&self, p: Point, r: f64) -> Vec<(usize, f64)> {
        let [x, y] = cell(p);
        let span = (r / JOIN / cos(p[1])).ceil().clamp(0.0, 100.0) as i32;
        let mut result = vec![];
        for dx in -span..=span {
            for dy in -span..=span {
                if let Some(ids) = self.grid.get(&[x.saturating_add(dx), y.saturating_add(dy)]) {
                    for &i in ids {
                        let d = dist(p, self.points[i], self.android);
                        if d <= r {
                            result.push((i, d))
                        }
                    }
                }
            }
        }
        result
    }

    pub fn joins(&mut self, walk: impl Fn(usize, usize, f64) -> Edge) {
        for i in 0..self.start {
            for (j, m) in self.near(self.points[i], JOIN) {
                if i != j && (self.owner[i].is_none() || self.owner[i] != self.owner[j]) {
                    self.out[i].push(walk(i, j, m));
                }
            }
        }
    }

    pub fn path(&self, limit: usize) -> Option<(f64, Vec<(usize, Edge)>)> {
        let mut via = vec![None; self.out.len()];
        let best = search(&self.out, self.start, Some(self.end), limit, |v, e| via[e.to] = Some((v, e)));
        let s = best[self.end];
        if !s.is_finite() {
            return None;
        }
        let mut path = vec![];
        let mut v = self.end;
        while v != self.start {
            let step = via[v]?;
            path.push(step);
            v = step.0;
        }
        path.reverse();
        Some((s, path))
    }
}

// The order of equal-time paths is observable. Preserve the apps' heap ordering:
// strict comparisons, left child on ties, last item replaces the root.
pub fn search(
    out: &[Vec<Edge>],
    src: usize,
    stop: Option<usize>,
    limit: usize,
    mut relax: impl FnMut(usize, Edge),
) -> Vec<f64> {
    let mut best = vec![f64::INFINITY; out.len()];
    let mut heap = vec![(0.0, src)];
    best[src] = 0.0;
    while !heap.is_empty() {
        let (s, v) = heap.swap_remove(0);
        let mut i = 0;
        while 2 * i + 1 < heap.len() {
            let l = 2 * i + 1;
            let child = if l + 1 < heap.len() && heap[l + 1].0 < heap[l].0 { l + 1 } else { l };
            if heap[child].0 >= heap[i].0 {
                break;
            }
            heap.swap(i, child);
            i = child;
        }
        if s > best[v] {
            continue;
        }
        if Some(v) == stop {
            break;
        }
        for &e in &out[v] {
            let t = s + e.s;
            if e.grade > limit || e.s < 0.0 || !t.is_finite() || t >= best[e.to] {
                continue;
            }
            best[e.to] = t;
            relax(v, e);
            let mut i = heap.len();
            heap.push((t, e.to));
            while i > 0 && heap[(i - 1) / 2].0 > heap[i].0 {
                heap.swap(i, (i - 1) / 2);
                i = (i - 1) / 2;
            }
        }
    }
    best
}
// Compensated sum of squares to retain the rounding of Kotlin's hypot.
// Route lengths are in degrees or metres, far from overflow or underflow.
fn kotlin_hypot(x: f64, y: f64) -> f64 {
    let a = x.abs().max(y.abs());
    let b = x.abs().min(y.abs());
    let high = |n: f64| f64::from_bits(n.to_bits() & 0xffff_ffff_0000_0000);
    let d = a - b;
    if d > b {
        let h = high(a);
        (h * h + (b * b + (a - h) * (a + h))).sqrt()
    } else {
        let h = high(2.0 * a);
        let k = high(b);
        (h * k + (d * d + (h * (b - k) + (2.0 * a - h) * b))).sqrt()
    }
}
