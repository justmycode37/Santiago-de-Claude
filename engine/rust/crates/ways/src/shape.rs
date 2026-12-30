//! The line somebody walks. The graph knows which stairs, lifts and doors a
//! way takes, but between them it goes from corner to corner. Each walk on one
//! level is laid anew on the floor there: through the middle, with room to
//! walls, openings and platform edges, without needless bends.
use super::{floor::Window, *};
use std::{cmp::Reverse, collections::BinaryHeap};

/// People keep this far from an edge where there is room (m); each metre right
/// beside one counts as `EDGE` metres more.
const ROOM: f64 = 4.;
const EDGE: f64 = 4.;
/// Off the floor, where only the graph knows of a way.
const OUTSIDE: f64 = 4.;
/// So far from the graph's way it may go (m). Where that finds a much shorter
/// one the graph knows of something the floor does not show: nearer to it then.
const REACH: [f64; 3] = [14., 5., 1.5];
const SHORT: f64 = 0.85;
/// Straight out of stairs (m), and at the very mouth of them without any bend.
const LEAD: f64 = 2.4;
const MOUTH: usize = 2;
/// A bend has to save this much (m), and so much more the sharper it is (m for
/// one right about).
const BEND: f64 = 1.;
const TURN: f64 = 20.;
/// How finely (m) and how often bends are rounded.
const STEP: f64 = 0.8;
const ROUNDS: usize = 120;

type Flat = [f64; 2];
fn dist(a: Flat, b: Flat) -> f64 {
    (a[0] - b[0]).hypot(a[1] - b[1])
}
fn heading(a: Flat, b: Flat) -> Flat {
    let l = dist(a, b).max(1e-9);
    [(b[0] - a[0]) / l, (b[1] - a[1]) / l]
}
fn mix(a: Flat, b: Flat, t: f64) -> Flat {
    [a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])]
}

#[derive(Clone, Copy, PartialEq)]
struct Cost(f64);
impl Eq for Cost {}
impl PartialOrd for Cost {
    fn partial_cmp(&self, o: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(o))
    }
}
impl Ord for Cost {
    fn cmp(&self, o: &Self) -> std::cmp::Ordering {
        self.0.total_cmp(&o.0)
    }
}

impl Window {
    /// On the floor, or where the graph knows a way over what is drawn as none;
    /// through a wall only where it has a door.
    fn can(&self, i: usize) -> bool {
        self.open[i] || self.way[i] < floor::CELL && !self.wall[i]
    }
    /// No wall and no railing between two places.
    fn clear(&self, a: Flat, b: Flat) -> bool {
        let n = (dist(a, b) / (floor::CELL / 2.)).ceil().max(1.) as usize;
        (0..=n).all(|k| self.cell(mix(a, b, k as f64 / n as f64)).is_some_and(|i| !self.wall[i]))
    }
    fn weight(&self, room: f64) -> f64 {
        let near = (1. - room / ROOM).max(0.);
        1. + EDGE * near * near
    }
    /// What a straight line costs; none where it leaves the floor.
    fn straight(&self, a: Flat, b: Flat) -> Option<f64> {
        let l = dist(a, b);
        let n = (l / (floor::CELL / 2.)).ceil().max(1.) as usize;
        let mut sum = 0.;
        for k in 0..=n {
            let p = mix(a, b, k as f64 / n as f64);
            let i = self.cell(p).filter(|&i| self.can(i))?;
            sum += if self.open[i] { self.weight(self.room(p)) } else { OUTSIDE };
        }
        Some(sum * l / (n + 1) as f64)
    }
    fn cheapest(&self, a: Flat, b: Flat) -> Option<Vec<Flat>> {
        let (from, to) = (self.cell(a)?, self.cell(b)?);
        if from == to {
            return Some(vec![a, b]);
        }
        let mut cost = vec![f64::INFINITY; self.w * self.h];
        let mut back = vec![u32::MAX; self.w * self.h];
        let mut queue = BinaryHeap::from([(Reverse(Cost(0.)), from)]);
        let goal = self.centre(to);
        let ahead = |i: usize| dist(self.centre(i), goal);
        cost[from] = 0.;
        while let Some((Reverse(Cost(d)), i)) = queue.pop() {
            if i == to {
                let (mut out, mut i) = (vec![b], i);
                while back[i] != u32::MAX {
                    i = back[i] as usize;
                    out.push(self.centre(i));
                }
                *out.last_mut()? = a;
                out.reverse();
                return Some(out);
            }
            if d > cost[i] + ahead(i) + 1e-9 {
                continue;
            }
            let (x, y) = ((i % self.w) as isize, (i / self.w) as isize);
            for (dx, dy) in [(1, 0), (0, 1), (-1, 0), (0, -1), (1, 1), (-1, 1), (1, -1), (-1, -1)] {
                let (u, v) = (x + dx, y + dy);
                if u < 0 || v < 0 || u >= self.w as isize || v >= self.h as isize {
                    continue;
                }
                let j = v as usize * self.w + u as usize;
                // Not between two closed cells that touch at a corner.
                if !self.can(j)
                    || dx != 0
                        && dy != 0
                        && !(self.can(y as usize * self.w + u as usize) && self.can(v as usize * self.w + x as usize))
                {
                    continue;
                }
                let step = floor::CELL * if dx != 0 && dy != 0 { std::f64::consts::SQRT_2 } else { 1. };
                let nd = cost[i] + step * if self.open[j] { self.weight(self.room[j]) } else { OUTSIDE };
                if nd < cost[j] {
                    (cost[j], back[j]) = (nd, i as u32);
                    queue.push((Reverse(Cost(nd + ahead(j))), j));
                }
            }
        }
        None
    }
    /// Of the cells' zigzag as few straight pieces as cost no more.
    fn pull(&self, path: &[Flat], from: Option<Flat>, to: Option<Flat>) -> Vec<Flat> {
        if path.len() < 2 {
            return path.to_vec();
        }
        let every = (path.len() / 220).max(3);
        let mut some: Vec<_> = path.iter().copied().step_by(every).collect();
        if !(path.len() - 1).is_multiple_of(every) {
            some.push(path[path.len() - 1]);
        }
        let own: Vec<f64> = path
            .chunks(every)
            .enumerate()
            .map(|(k, _)| {
                let part = &path[k * every..=((k + 1) * every).min(path.len() - 1)];
                part.windows(2).map(|w| self.straight(w[0], w[1]).unwrap_or(OUTSIDE * dist(w[0], w[1]))).sum()
            })
            .collect();
        let n = some.len();
        // What the straight piece between any two costs, and the best way that
        // ends with it: only so a bend can cost by its angle.
        let at = |i: usize, j: usize| i * n + j;
        let mut leg = vec![f64::INFINITY; n * n];
        let mut head = vec![[0.; 2]; n * n];
        for j in 1..n {
            for i in 0..j {
                let c = self.straight(some[i], some[j]).or((i + 1 == j).then(|| own[i]));
                if let Some(c) = c {
                    leg[at(i, j)] = c;
                    head[at(i, j)] = heading(some[i], some[j]);
                }
            }
        }
        let bend = |a: Flat, b: Flat| TURN * (1. - (a[0] * b[0] + a[1] * b[1])) / 2.;
        let mut best = vec![f64::INFINITY; n * n];
        let mut back = vec![usize::MAX; n * n];
        for j in 1..n {
            for i in 0..j {
                let (c, h) = (leg[at(i, j)], head[at(i, j)]);
                if c.is_infinite() {
                    continue;
                }
                let (mut least, mut of) = (f64::INFINITY, usize::MAX);
                if i == 0 {
                    least = from.map_or(0., |d| bend(d, h));
                }
                for k in 0..i {
                    let b = best[at(k, i)];
                    if b + BEND < least {
                        let b = b + BEND + bend(head[at(k, i)], h);
                        if b < least {
                            (least, of) = (b, k);
                        }
                    }
                }
                best[at(i, j)] = least + c + if j + 1 == n { to.map_or(0., |d| bend(h, d)) } else { 0. };
                back[at(i, j)] = of;
            }
        }
        let mut j = n - 1;
        let mut out = vec![some[j]];
        let mut i = (0..j).min_by(|&a, &b| best[at(a, j)].total_cmp(&best[at(b, j)])).unwrap_or(0);
        loop {
            // (where no straight line goes the cells do)
            if self.straight(some[i], some[j]).is_none() {
                let (a, b) = (i * every, (j * every).min(path.len() - 1));
                out.extend(path[a + 1..b].iter().rev());
            }
            out.push(some[i]);
            let k = back[at(i, j)];
            if k == usize::MAX {
                break;
            }
            (i, j) = (k, i);
        }
        out.reverse();
        out
    }
    /// Bends as somebody walks them. No point leaves the floor or comes nearer
    /// to an edge than 1.2 m where it had that much.
    fn round(&self, path: &[Flat], from: bool, to: bool) -> Vec<Flat> {
        let mut pts = vec![path[0]];
        for w in path.windows(2) {
            let n = (dist(w[0], w[1]) / STEP).ceil().max(1.) as usize;
            pts.extend((1..=n).map(|k| mix(w[0], w[1], k as f64 / n as f64)));
        }
        let first = 1 + if from { MOUTH } else { 0 };
        let last = (pts.len() - 1).saturating_sub(if to { MOUTH } else { 0 });
        for _ in 0..ROUNDS {
            for i in first..last.max(first) {
                let q = mix(pts[i], mix(pts[i - 1], pts[i + 1], 0.5), 0.6);
                let (was, now) = (self.room(pts[i]), self.room(q));
                if now + 1e-9 >= was.min(1.2)
                    && self.straight(pts[i - 1], q).is_some()
                    && self.straight(q, pts[i + 1]).is_some()
                {
                    pts[i] = q;
                }
            }
        }
        pts
    }
}

/// Without the points a straight line does not need (Douglas, Peucker).
fn thin(pts: &[Flat], tol: f64) -> Vec<Flat> {
    let mut keep = vec![false; pts.len()];
    let mut open = vec![(0, pts.len() - 1)];
    (keep[0], keep[pts.len() - 1]) = (true, true);
    while let Some((a, b)) = open.pop() {
        let off = |i: usize| {
            let [p, q, x] = [a, b, i].map(|k| [pts[k][0], pts[k][1], 0.]);
            distance(x, along(p, q, project(p, q, x)))
        };
        if let Some(i) = (a + 1..b).max_by(|&i, &j| off(i).total_cmp(&off(j))).filter(|&i| off(i) > tol) {
            keep[i] = true;
            open.extend([(a, i), (i, b)]);
        }
    }
    pts.iter().zip(keep).filter(|(_, k)| *k).map(|(p, _)| *p).collect()
}

/// The drawn line, and of which of the route's segments each piece is.
#[derive(Serialize, Default)]
pub struct Shape {
    pub pts: Vec<Point>,
    pub segs: Vec<usize>,
    /// Graph point (including the end of the walk) to drawn point.
    pub starts: Vec<usize>,
    /// Cumulative graph metres at each drawn point, rounded only for output.
    pub dists: Vec<f64>,
}

impl Shape {
    // A bend can introduce many drawing points. Allocate the graph length
    // proportionally, without changing instruction boundaries or stair distances.
    fn index(&mut self, route: &Route) -> Option<()> {
        let mut next = 0;
        let mut along = 0.;
        self.dists.push(0.);
        for (segment, s) in route.segs.iter().enumerate() {
            let start = next;
            self.starts.push(start);
            while self.segs.get(next) == Some(&segment) {
                next += 1;
            }
            if start == next {
                return None;
            }
            let line = &self.pts[start..=next];
            if line.len() > 2 {
                let total: f64 = line.windows(2).map(|w| distance(w[0], w[1])).sum();
                let mut at = 0.;
                for w in line[..line.len() - 1].windows(2) {
                    at += distance(w[0], w[1]);
                    // Even if the rounded line collapses, its last point keeps the full distance.
                    let fraction = if total > 0. { at / total } else { 0. };
                    self.dists.push(((along + s.len * fraction) * 100.).round() / 100.);
                }
            }
            along += s.len;
            self.dists.push(route.dists[segment + 1]);
        }
        self.starts.push(next);
        (next == self.segs.len()).then_some(())
    }
}

impl Station {
    /// The way between two places on one level, straight out of what it comes
    /// from and into what it goes to.
    fn lay(&self, run: &[Point], reach: f64, before: Option<Flat>, after: Option<Flat>) -> Option<Vec<Flat>> {
        let level = run[0][2];
        let g = self.floors.get()?.window(level, run, reach)?;
        let (a, b) = (run[0], run[run.len() - 1]);
        let (a, b) = ([a[0], a[1]], [b[0], b[1]]);
        let lead = |p: Flat, dir: Option<Flat>| {
            let d = dir?;
            let l = d[0].hypot(d[1]);
            if l <= 0.2 || dist(a, b) <= 2.5 * LEAD {
                return None;
            }
            // Shorter where a railing or a wall stands in front of them.
            [1., 0.7, 0.45]
                .into_iter()
                .map(|k| [p[0] + d[0] / l * LEAD * k, p[1] + d[1] / l * LEAD * k])
                .find(|&q| g.cell(q).is_some_and(|i| g.open[i]) && g.clear(p, q))
        };
        let (from, to) = (lead(a, before), lead(b, after));
        let path = g.cheapest(from.unwrap_or(a), to.unwrap_or(b))?;
        let way = |p: Option<Flat>, d: Option<Flat>| p.and(d).map(|d| heading([0., 0.], d));
        let mut line = g.pull(&path, way(from, before), way(to, after).map(|d| [-d[0], -d[1]]));
        if from.is_some() {
            line.insert(0, a);
        }
        if to.is_some() {
            line.push(b);
        }
        Some(thin(&g.round(&line, from.is_some(), to.is_some()), 0.06))
    }

    /// The route with the line somebody walks.
    pub fn walk(&self, from: &Value, to: &Value, p: &Prefs) -> Result<Route, &'static str> {
        let mut route = self.route(from, to, p)?;
        route.shape = self.shape(&route);
        Ok(route)
    }
    fn shape(&self, r: &Route) -> Option<Shape> {
        if self.floors.get().is_none_or(|f| f.is_empty()) || r.segs.is_empty() || r.pts.len() != r.segs.len() + 1 {
            return None;
        }
        let mut out = Shape { pts: vec![r.pts[0]], ..Shape::default() };
        let flat = |i: usize| {
            let (s, l) = (&r.segs[i], r.pts[i][2]);
            s.kind() == Walk && l == r.pts[i + 1][2] && l == l.round()
        };
        let mut i = 0;
        while i < r.segs.len() {
            let mut j = i;
            while j < r.segs.len() && flat(j) {
                j += 1;
            }
            let run = &r.pts[i..=j];
            let length: f64 = run.windows(2).map(|w| distance(w[0], w[1])).sum();
            let axis = |a: usize, b: usize| {
                (r.segs[a.min(b)].kind() != Elevator).then(|| [r.pts[b][0] - r.pts[a][0], r.pts[b][1] - r.pts[a][1]])
            };
            let line = (length > 2.)
                .then(|| {
                    let before = if i > 0 { axis(i - 1, i) } else { None };
                    let after = if j < r.segs.len() { axis(j + 1, j) } else { None };
                    REACH.iter().find_map(|&reach| {
                        let line = self.lay(run, reach, before, after)?;
                        let new: f64 = line.windows(2).map(|w| dist(w[0], w[1])).sum();
                        // (a round that ends where it began is no line: the graph's stays)
                        (line.len() > 1 && new > (SHORT * length - 2.).max(floor::CELL)).then_some(line)
                    })
                })
                .flatten();
            match line {
                Some(line) => {
                    // Each piece belongs to the edge as far along; which one it is
                    // decides only what is said of it.
                    let whole: f64 = line.windows(2).map(|w| dist(w[0], w[1])).sum();
                    let mut ends = vec![];
                    let mut sum = 0.;
                    for w in run.windows(2) {
                        sum += distance(w[0], w[1]) / length;
                        ends.push(sum);
                    }
                    let (mut s, mut at) = (0, 0.);
                    let last = line.len() - 2;
                    for (k, w) in line.windows(2).enumerate() {
                        let (from, to) = (at, at + dist(w[0], w[1]) / whole);
                        // A piece over several edges is divided, so that every edge keeps its part.
                        while s + 1 < ends.len() && (ends[s] < to - 1e-9 || k == last) {
                            let t = ((ends[s] - from) / (to - from).max(1e-12)).clamp(0., 1.);
                            let p = mix(w[0], w[1], t);
                            out.pts.push([p[0], p[1], run[0][2]]);
                            out.segs.push(i + s);
                            s += 1;
                        }
                        out.pts.push([w[1][0], w[1][1], run[0][2]]);
                        out.segs.push(i + s);
                        at = to;
                    }
                }
                None => {
                    for k in i..j {
                        out.pts.push(r.pts[k + 1]);
                        out.segs.push(k);
                    }
                }
            }
            if j < r.segs.len() {
                out.pts.push(r.pts[j + 1]);
                out.segs.push(j);
            }
            i = j + 1;
        }
        for p in &mut out.pts {
            for v in &mut p[..2] {
                *v = (*v * 100.).round() / 100.;
            }
        }
        out.index(r)?;
        Some(out)
    }
}
