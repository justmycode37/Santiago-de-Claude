use super::graph::hypot;
use super::graph::{cos, dist, Edge, Graph, Point, Vertices, DEG, REACH};
use super::{Plan, Way};

const WALK: f64 = 0.9;
pub fn push(m: f64, dz: f64, climb: f64) -> f64 {
    if dz > 0.0 {
        hypot(m / WALK, dz.min(0.4 * m) / (0.6 * climb / 3600.0))
    } else {
        m / WALK
    }
}

pub fn seconds(m: f64, dz: f64, d: usize, kmh: f64, climb: f64) -> f64 {
    if m <= 0.0 {
        return 0.0;
    }
    let d = d.min(5);
    let flat = [1.0, 0.8, 0.6, 0.4, 0.25, 0.2][d];
    let down = [1.8, 1.3, 0.9, 0.55, 0.3, 0.2][d];
    let g = (dz / m).clamp(-0.4, 0.4);
    let v = kmh / 3.6;
    if g <= 0.0 {
        // Speed increases until 6%, then braking above 15% costs up to half.
        let a = -g;
        let factor = if a < 0.06 {
            flat + (down - flat) * a / 0.06
        } else if a <= 0.15 {
            down
        } else {
            down * (1.0 - 2.5 * (a - 0.15)).max(0.5)
        };
        return m / (v * factor).clamp(WALK, 50.0 / 3.6);
    }
    if g > [0.2, 0.15, 0.12, 0.05, 0.0, 0.0][d] {
        return push(m, g * m, climb);
    }
    let up = [1.0, 0.85, 0.7, 0.5][d];
    hypot(m / (v * flat * up), g * m / (climb / 3600.0 * up))
}

impl Way {
    // Integrate the piecewise linear height over a centred window, shrinking
    // near either end so that the profile still meets the adjacent trail.
    pub fn profile(&self, android: bool) -> Vec<f64> {
        let z = &self.heights;
        if z.len() != self.path.len() {
            return vec![0.0; self.path.len()];
        }
        let mut at = vec![0.0];
        for (i, w) in self.path.windows(2).enumerate() {
            at.push(at[i] + dist(w[0], w[1], android))
        }
        (0..z.len())
            .map(|i| {
                let a = at[i];
                let r = a.min(at[z.len() - 1] - a).min(50.0);
                if r <= 0.0 {
                    return z[i];
                }
                let piece = |j: usize| {
                    let lo = at[j - 1].max(a - r);
                    let hi = at[j].min(a + r);
                    if hi <= lo {
                        return 0.0;
                    }
                    let height = |x: f64| z[j - 1] + (z[j] - z[j - 1]) * (x - at[j - 1]) / (at[j] - at[j - 1]);
                    (hi - lo) * (height(lo) + height(hi)) / 2.0
                };
                let mut sum = 0.0;
                for j in (1..=i).rev().take_while(|&j| at[j] > a - r) {
                    sum += piece(j)
                }
                for j in (i + 1..z.len()).take_while(|&j| at[j - 1] < a + r) {
                    sum += piece(j)
                }
                sum / (2.0 * r)
            })
            .collect()
    }

    fn beside(&self, p: Point, android: bool) -> Option<(usize, f64, Point)> {
        let kx = cos(p[1]) * DEG;
        let mut best = f64::INFINITY;
        let mut nearest = None;
        for (j, w) in self.path.windows(2).enumerate() {
            let x = (w[0][0] - p[0]) * kx;
            let y = (w[0][1] - p[1]) * DEG;
            let dx = (w[1][0] - p[0]) * kx - x;
            let dy = (w[1][1] - p[1]) * DEG - y;
            let l = hypot(dx, dy);
            let t = if l > 0.0 { (-(x * dx + y * dy) / (l * l)).clamp(0.0, 1.0) } else { 0.0 };
            let d = hypot(x + t * dx, y + t * dy);
            if d < best {
                best = d;
                let len = dist(w[0], w[1], android);
                nearest = if d > REACH || t * len < 1.0 || (1.0 - t) * len < 1.0 {
                    None
                } else {
                    Some((j + 1, t, std::array::from_fn(|k| w[0][k] + (w[1][k] - w[0][k]) * t)))
                }
            }
        }
        nearest
    }
}

struct Snap {
    v: usize,
    j: usize,
    i: usize,
    t: f64,
    z: f64,
}

impl Plan {
    // A lift drawn in pieces charges one wait. Only a rider arriving on the
    // preceding piece reaches the extra vertex with a wait-free continuation.
    fn lifts(&self, g: &mut Graph, ends: &[Option<[usize; 2]>]) {
        for dir in 0..2 {
            let reverse = dir == 1;
            if reverse && self.no_lift_down {
                break;
            }
            let mut arrivals = vec![0; ends.len()];
            let mut next = vec![vec![]; ends.len()];
            for (f, l) in self.lifts.iter().enumerate() {
                let Some(end) = ends[f] else { continue };
                if reverse && !l.down {
                    continue;
                }
                let dest = end[1 - dir];
                for (i, other) in self.lifts.iter().enumerate() {
                    if ends[i].is_none() || other.name != l.name || other.kind != l.kind {
                        continue;
                    }
                    if if reverse {
                        l.joined && i != f && other.path.last() == l.path.first()
                    } else {
                        other.joined && other.path.first() == l.path.last()
                    } {
                        next[f].push(i);
                    }
                }
                arrivals[f] = if next[f].is_empty() { dest } else { g.extra(g.points[dest]) };
            }
            let ride = |f: usize, joined: bool| {
                let l = &self.lifts[f];
                let m = l.path.windows(2).map(|w| self.distance(w[0], w[1])).sum();
                Edge {
                    to: arrivals[f],
                    s: l.ride(m, self.android) + if joined { 0.0 } else { 240.0 },
                    m,
                    f: Some(f),
                    joined,
                    reverse,
                    ..Edge::default()
                }
            };
            for (f, end) in ends.iter().enumerate() {
                let Some(end) = end else { continue };
                if reverse && !self.lifts[f].down {
                    continue;
                }
                g.out[end[dir]].push(ride(f, false));
                if !next[f].is_empty() {
                    let row = &mut g.out[arrivals[f]];
                    row.push(Edge { to: end[1 - dir], f: Some(f), exit: true, ..Edge::default() });
                    row.extend(next[f].iter().map(|&i| ride(i, true)));
                }
            }
        }
    }

    pub fn bike(&self, climb: f64) -> Graph {
        let mut v = Vertices::default();
        let n = self.lifts.len();
        let ends: Vec<_> = self
            .lifts
            .iter()
            .enumerate()
            .map(|(f, l)| {
                (l.path.len() >= 2)
                    .then(|| [v.at(l.path[0], f, self.android), v.at(l.path[l.path.len() - 1], f, self.android)])
            })
            .collect();
        let nodes: Vec<Vec<_>> = self
            .ways
            .iter()
            .enumerate()
            .map(|(j, w)| w.path.iter().map(|&p| v.at(p, n + j, self.android)).collect())
            .collect();
        let mut g = Graph::new(v, self);
        self.lifts(&mut g, &ends);
        let heights: Vec<_> = self.ways.iter().map(|w| w.profile(self.android)).collect();
        let mut height = vec![f64::NAN; g.start];
        let along = |g: &mut Graph, j: usize, a: usize, b: usize, dz: f64| {
            let w = &self.ways[j];
            let m = self.distance(g.points[a], g.points[b]);
            if a == b || m <= 0.0 {
                return;
            }
            let edge = |to, dz| Edge {
                to,
                s: seconds(m, dz, w.difficulty, self.kmh, climb),
                m,
                dz,
                f: Some(n + j),
                grade: w.difficulty,
                ..Edge::default()
            };
            g.out[a].push(edge(b, dz));
            if w.two_way {
                g.out[b].push(edge(a, -dz))
            }
        };
        for (j, line) in nodes.iter().enumerate() {
            let z = &heights[j];
            for (i, &a) in line.iter().enumerate() {
                if height[a].is_nan() {
                    height[a] = z[i]
                }
                if i > 0 {
                    along(&mut g, j, line[i - 1], a, z[i] - z[i - 1])
                }
            }
        }
        let walk = |to, m, dz| Edge { s: push(m, dz, climb), ..Edge::walk(to, m) };
        let foot = g.foot;
        g.joins(|i, j, m| walk(foot + j, m, height[j] - height[i]));
        let snap = |g: &mut Graph, p| {
            self.ways
                .iter()
                .enumerate()
                .filter_map(|(j, w)| {
                    let (i, t, point) = w.beside(p, self.android)?;
                    let h = &heights[j];
                    let z = h[i - 1] + (h[i] - h[i - 1]) * t;
                    let v = g.extra(point);
                    along(g, j, nodes[j][i - 1], v, z - h[i - 1]);
                    along(g, j, v, nodes[j][i], h[i] - z);
                    Some(Snap { v, j, i, t, z })
                })
                .collect::<Vec<_>>()
        };
        let starts = snap(&mut g, self.from);
        let stops = snap(&mut g, self.to);
        let from = g.near(self.from, REACH);
        let to = g.near(self.to, REACH);
        let height_at = |p, snaps: &[Snap], near: &[(usize, f64)]| {
            let mut best = (f64::INFINITY, f64::NAN);
            for (m, z) in snaps
                .iter()
                .map(|s| (self.distance(p, g.points[s.v]), s.z))
                .chain(near.iter().map(|&(i, m)| (m, height[i])))
            {
                if m < best.0 && z.is_finite() {
                    best = (m, z)
                }
            }
            best.1
        };
        let a = height_at(self.from, &starts, &from);
        let b = height_at(self.to, &stops, &to);
        for s in starts {
            g.out[g.start].push(walk(s.v, self.distance(self.from, g.points[s.v]), s.z - a));
            // Both endpoints can lie inside the same long segment.
            for e in &stops {
                if e.j == s.j && e.i == s.i && self.distance(g.points[s.v], g.points[e.v]) >= 1.0 {
                    if s.t < e.t {
                        along(&mut g, s.j, s.v, e.v, e.z - s.z)
                    } else {
                        along(&mut g, s.j, e.v, s.v, s.z - e.z)
                    }
                }
            }
        }
        for e in stops {
            g.out[e.v].push(walk(g.end, self.distance(g.points[e.v], self.to), b - e.z))
        }
        for (i, m) in from {
            g.out[g.start].push(walk(foot + i, m, height[i] - a))
        }
        for (i, m) in to {
            g.out[i].push(walk(g.end, m, b - height[i]))
        }
        let direct = self.distance(self.from, self.to);
        if direct <= REACH {
            g.out[g.start].push(walk(g.end, direct, b - a))
        }
        for i in 0..g.start {
            g.out[foot + i] = g.out[i].iter().copied().filter(|e| e.f.is_some()).collect()
        }
        g
    }
}

// Measured stretches, aggregated by slope and difficulty. Fit both parameters
// here so that a whole history crosses the native boundary only once.
#[derive(serde::Deserialize)]
pub struct Sample {
    d: usize,
    m: f64,
    dz: f64,
    s: f64,
}

fn solve(samples: &[Sample], mut lo: f64, mut hi: f64, step: f64, rates: impl Fn(f64) -> (f64, f64)) -> Option<f64> {
    let target: f64 = samples.iter().map(|x| x.s).sum();
    if target < 600.0 {
        return None;
    }
    for _ in 0..30 {
        let mid = (lo + hi) / 2.0;
        let (kmh, climb) = rates(mid);
        let time: f64 = samples.iter().map(|x| seconds(x.m, x.dz, x.d, kmh, climb)).sum();
        if time > target {
            lo = mid
        } else {
            hi = mid
        }
    }
    Some(((lo + hi) / 2.0 / step).round() * step)
}

pub fn climb(kmh: f64, up: &[Sample]) -> Option<f64> {
    solve(up, 100.0, 2000.0, 10.0, |c| (kmh, c))
}

pub fn speed(level: &[Sample], up: &[Sample]) -> Option<f64> {
    let mut kmh = 16.0;
    for _ in 0..3 {
        let Some(c) = climb(kmh, up) else { return solve(level, 6.0, 40.0, 1.0, |v| (v, v * 37.5)) };
        kmh = solve(level, 6.0, 40.0, 1.0, |v| (v, c))?;
    }
    Some(kmh)
}
