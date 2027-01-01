//! An outdoor network, built and searched on the device. Feature numbers index the area's lifts, then its ways.
use super::area::{distance, Area, Way, M_PER_DEG, REACH_M as REACH};
use super::speed::{SKI_PACE, STEEPEST};
use super::wire::{Ll, Sport};
use std::collections::{HashMap, VecDeque};

const JOIN: f64 = 40.;
const CELL: f64 = JOIN / M_PER_DEG;

// Edge order in each adjacency list is significant. A missing cost means a disabled
// edge and still occupies its slot. Geometry and names remain in the owning app.
type Arc = (usize, Option<f64>, i32);
type Graph = Vec<Vec<Arc>>;
type Steps = Vec<[usize; 2]>;

/// Preserve the original heap's tie order on all platforms. Equal keys never swap
/// when pushed. On removal the last entry replaces the root and the left child wins ties.
#[derive(Default)]
struct Queue(Vec<(f64, usize)>);

impl Queue {
    fn push(&mut self, cost: f64, v: usize) {
        let mut i = self.0.len();
        self.0.push((cost, v));
        while i > 0 {
            let parent = (i - 1) / 2;
            if self.0[parent].0 <= cost {
                break;
            }
            self.0.swap(i, parent);
            i = parent;
        }
    }

    fn pop(&mut self) -> Option<(f64, usize)> {
        if self.0.is_empty() {
            return None;
        }
        let next = self.0.swap_remove(0);
        let mut i = 0;
        while 2 * i + 1 < self.0.len() {
            let left = 2 * i + 1;
            let right = left + 1;
            let child = if right < self.0.len() && self.0[right].0 < self.0[left].0 { right } else { left };
            if self.0[child].0 >= self.0[i].0 {
                break;
            }
            self.0.swap(child, i);
            i = child;
        }
        Some(next)
    }
}

fn shortest(out: &Graph, src: usize, stop: Option<usize>, max: i32) -> (Vec<f64>, Steps) {
    let mut best = vec![f64::INFINITY; out.len()];
    let mut via = vec![[0; 2]; if stop.is_some() { out.len() } else { 0 }];
    let mut queue = Queue::default();
    if src < out.len() {
        best[src] = 0.;
        queue.push(0., src);
    }
    while let Some((cost, v)) = queue.pop() {
        if cost > best[v] {
            continue;
        }
        if Some(v) == stop {
            let mut path = Vec::new();
            let mut at = v;
            while at != src {
                path.push(via[at]);
                at = via[at][0];
            }
            path.reverse();
            return (best, path);
        }
        for (slot, &(to, seconds, grade)) in out[v].iter().enumerate() {
            let Some(s) = seconds else { continue };
            if to >= out.len() || s < 0. || (grade >= 0 && grade > max) || cost + s >= best[to] {
                continue;
            }
            best[to] = cost + s;
            if stop.is_some() {
                via[to] = [v, slot];
            }
            queue.push(cost + s, to);
        }
    }
    (best, Vec::new())
}

fn travel_times(out: Graph, stop: usize) -> Vec<f64> {
    let mut reverse = vec![vec![]; out.len()];
    for (v, edges) in out.into_iter().enumerate() {
        for (to, seconds, grade) in edges {
            if let Some(incoming) = reverse.get_mut(to) {
                incoming.push((v, seconds, grade));
            }
        }
    }
    // JSON represents an unreachable point by null, including a disconnected foot copy.
    shortest(&reverse, stop, None, i32::MAX).0
}

// Reachability does not need costs. Use the same directed graph for all starts.
// Vertex i has a copy at foot+i after a walk. Count a run only once across both copies.
type ReachGraph = Vec<Vec<(usize, i32, f64)>>;

fn reach(out: &ReachGraph, starts: Vec<Vec<usize>>, lifts: i32, foot: usize) -> Vec<Reach> {
    let n = foot.saturating_sub(2).min(out.len().saturating_sub(foot));
    let mut seen = vec![false; out.len()];
    let mut queue = VecDeque::new();
    let mut measure = |start: &[usize], board: bool| {
        seen.fill(false);
        for &v in start {
            if v < seen.len() && !seen[v] {
                seen[v] = true;
                queue.push_back(v);
            }
        }
        while let Some(v) = queue.pop_front() {
            for &(to, feature, _) in &out[v] {
                if to < seen.len() && !seen[to] && (board || !(0..lifts).contains(&feature)) {
                    seen[to] = true;
                    queue.push_back(to);
                }
            }
        }
        let mut metres = 0.;
        for i in 0..n {
            if seen[i] || seen[foot + i] {
                for &(_, feature, m) in &out[i] {
                    if feature >= lifts {
                        metres += m;
                    }
                }
            }
        }
        metres / 1000.
    };
    let of = |start: Vec<usize>| Reach { km: measure(&start, true), down: measure(&start, false) };
    starts.into_iter().map(of).collect()
}

/// How many km of runs a start gets to on skis and lifts, and how many of them with no lift.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub(super) struct Reach {
    pub km: f64,
    pub down: f64,
}

// Average the piecewise linear profile over a symmetric window of at most
// 50 metres each way. A repeated vertex contributes no area.
/// A trail's heights evened out: the steps of a terrain model are no climbs.
pub(super) fn smooth(way: &Way) -> Vec<f64> {
    let line = &way.line;
    let z_at = &way.heights;
    let mut at = vec![0.; line.len()];
    for (i, pair) in line.windows(2).enumerate() {
        at[i + 1] = at[i] + distance(pair[0], pair[1]);
    }
    at.iter()
        .enumerate()
        .map(|(i, &a)| {
            let r = 50_f64.min(a).min(at[at.len() - 1] - a);
            if r <= 0. {
                return z_at[i];
            }
            let (lo, hi) = (a - r, a + r);
            let piece = |j: usize| {
                let (x, y) = (at[j - 1].max(lo), at[j].min(hi));
                if x >= y {
                    return 0.;
                }
                let z = |p| z_at[j - 1] + (z_at[j] - z_at[j - 1]) * (p - at[j - 1]) / (at[j] - at[j - 1]);
                (y - x) * (z(x) + z(y)) / 2.
            };
            let before = (1..=i).rev().take_while(|&j| at[j] > lo);
            let after = (i + 1..at.len()).take_while(|&j| at[j - 1] < hi);
            before.chain(after).map(piece).sum::<f64>() / (2. * r)
        })
        .collect()
}

// Segments are [metres, rise, difficulty]. A negative difficulty means
// pushing between trails. Unknown rises on those links are flat.
pub(super) fn bike_seconds([m, dz, grade]: [f64; 3], kmh: f64, climb: f64) -> f64 {
    if m <= 0. {
        return 0.;
    }
    let g = (dz / m).clamp(-0.4, 0.4);
    let d = grade.clamp(0., 5.) as usize;
    let push = 0.9;
    if grade < 0. || g > STEEPEST[d] {
        return (m / push).hypot(dz.clamp(0., 0.4 * m) / (0.6 * climb / 3600.));
    }
    let flat = [1., 0.8, 0.6, 0.4, 0.25, 0.2][d];
    let v = kmh / 3.6;
    if g > 0. {
        let up = [1., 0.85, 0.7, 0.5, 0.5, 0.5][d];
        return (m / (v * flat * up)).hypot(g * m / (climb / 3600. * up));
    }
    let down = [1.8, 1.3, 0.9, 0.55, 0.3, 0.2][d];
    let a = -g;
    let pace = if a < 0.06 {
        flat + (down - flat) * a / 0.06
    } else if a <= 0.15 {
        down
    } else {
        down * (1. - 2.5 * (a - 0.15)).max(0.5)
    };
    m / (v * pace).clamp(push, 50. / 3.6)
}

pub(super) fn station_indices(points: &[Ll], max: usize) -> Vec<usize> {
    let mut chosen: Vec<usize> = Vec::new();
    for (i, &p) in points.iter().enumerate() {
        if chosen.len() >= max {
            break;
        }
        if chosen.iter().all(|&j| distance(points[j], p) >= 100.) {
            chosen.push(i);
        }
    }
    chosen
}

/// What a way counts with. `climb` is set for bikes alone: the metres climbed in an hour.
pub(super) struct Request<'a> {
    pub area: &'a Area,
    pub kmh: f64,
    pub climb: Option<f64>,
    /// No lift is ridden down.
    pub no_down: bool,
    /// The wait at each lift (s), None for a closed one. Empty: two minutes at each.
    pub waits: &'a [Option<f64>],
}

#[derive(Clone, Copy, PartialEq)]
enum To {
    Way(Ll, Ll),
    Times(Ll),
    Reach,
}

fn ride(l: &super::area::Lift, m: f64) -> f64 {
    if let Some(seconds) = l.seconds.filter(|s| *s > 0. && *s <= 7200.) {
        return seconds;
    }
    m / match l.kind.as_str() {
        "gondola" => 5.5,
        "cable_car" => 8.,
        "mixed_lift" => 5.,
        "funicular" => 6.,
        "drag_lift" | "t-bar" | "j-bar" | "platter" => 2.8,
        "rope_tow" => 2.,
        "magic_carpet" => 0.6,
        _ => 4.,
    }
}

#[derive(Default)]
struct Vertices {
    points: Vec<Ll>,
    ids: HashMap<[u64; 2], usize>,
    owner: Vec<i32>,
    cells: HashMap<[i32; 2], Vec<usize>>,
}

fn cell(p: Ll) -> [i32; 2] {
    p.0.map(|x| (x / CELL).floor() as i32)
}

impl Vertices {
    fn vertex(&mut self, p: Ll, f: i32) -> usize {
        let key = p.0.map(|x| if x == 0. { 0 } else { x.to_bits() });
        if let Some(&i) = self.ids.get(&key) {
            if self.owner[i] != f {
                self.owner[i] = -2;
            }
            return i;
        }
        let i = self.points.len();
        self.ids.insert(key, i);
        self.points.push(p);
        self.owner.push(f);
        self.cells.entry(cell(p)).or_default().push(i);
        i
    }

    fn near(&self, p: Ll, radius: f64) -> Vec<(usize, f64)> {
        let [x, y] = cell(p);
        let span = (radius / JOIN / p[1].to_radians().cos()).ceil().clamp(1., 100.) as i32;
        let mut found = Vec::new();
        // Iterate cells in the same order as the phone, independent of map hashing.
        for dx in -span..=span {
            for dy in -span..=span {
                if let Some(indices) = self.cells.get(&[x.saturating_add(dx), y.saturating_add(dy)]) {
                    for &i in indices {
                        let m = distance(p, self.points[i]);
                        if m <= radius {
                            found.push((i, m));
                        }
                    }
                }
            }
        }
        found
    }
}

#[derive(Clone, Copy)]
struct Edge {
    to: usize,
    s: f64,
    m: f64,
    f: i32,
    dz: f64,
    grade: i32,
    reverse: bool,
    joined: bool,
}

impl Edge {
    fn new(to: usize, s: f64, m: f64, f: i32) -> Self {
        Self { to, s, m, f, dz: 0., grade: -1, reverse: false, joined: false }
    }
}

struct Network<'a> {
    q: &'a Request<'a>,
    to: To,
    base: Vertices,
    points: Vec<Ll>,
    out: Vec<Vec<Edge>>,
    height: Vec<f64>,
    src: usize,
    stop: usize,
    foot: usize,
}

struct Line {
    ids: Vec<usize>,
    heights: Vec<f64>,
}

struct Snap {
    node: usize,
    way: usize,
    segment: usize,
    t: f64,
    z: f64,
}

impl Request<'_> {
    fn sport(&self) -> Sport {
        if self.climb.is_some() { Sport::Mtb } else { Sport::Ski }
    }
    fn wait(&self, f: usize) -> Option<f64> {
        self.waits.get(f).copied().unwrap_or(Some(120.)).filter(|w| *w >= 0.)
    }

    fn network(&self, max: i32, goal: To) -> Network<'_> {
        let (bike, sport) = (self.climb.is_some(), self.sport());
        let mut base = Vertices::default();
        let ends: Vec<_> = self
            .area
            .lifts
            .iter()
            .enumerate()
            .map(|(f, l)| {
                if l.retired() || self.wait(f).is_none() {
                    return None;
                }
                let a = base.vertex(l.line[0], f as i32);
                let b = base.vertex(l.line[l.line.len() - 1], f as i32);
                Some([a, b])
            })
            .collect();
        let mut lines = Vec::with_capacity(self.area.ways.len());
        for (j, w) in self.area.ways.iter().enumerate() {
            // Ski routing omits harder runs before joining nearby stations. Bike
            // routing keeps one fixed network and applies the limit while searching.
            if !bike && w.counted(sport) > max {
                lines.push(None);
                continue;
            }
            let f = (self.area.lifts.len() + j) as i32;
            let ids = w.line.iter().map(|&p| base.vertex(p, f)).collect();
            let heights = if bike { smooth(w) } else { vec![0.; w.line.len()] };
            lines.push(Some(Line { ids, heights }));
        }
        let src = base.points.len();
        let stop = src + 1;
        let foot = src + 2;
        let mut points = base.points.clone();
        let (from, to) = match goal {
            To::Way(from, to) => (from, to),
            To::Times(to) => (to, to),
            To::Reach => (Ll::default(), Ll::default()),
        };
        points.extend([from, to]);
        points.extend_from_slice(&base.points);
        let mut g = Network {
            q: self,
            to: goal,
            base,
            out: vec![Vec::new(); points.len()],
            points,
            src,
            stop,
            foot,
            height: vec![f64::NAN; src],
        };
        g.lifts(&ends);
        for (j, line) in lines.iter().enumerate() {
            let Some(line) = line else { continue };
            for (k, &v) in line.ids.iter().enumerate() {
                if g.height[v].is_nan() {
                    g.height[v] = line.heights[k];
                }
                if k > 0 {
                    g.along(j, line.ids[k - 1], v, line.heights[k] - line.heights[k - 1]);
                }
            }
        }
        for i in 0..src {
            for (j, m) in g.base.near(g.points[i], JOIN) {
                if i != j && (g.base.owner[i] != g.base.owner[j] || g.base.owner[i] == -2) {
                    g.walk(i, foot + j, m, g.height[j] - g.height[i]);
                }
            }
        }
        g.connect(&lines);
        // A transfer walk reaches a copy without another transfer walk. This
        // prevents shortcuts made of a chain of disconnected trail endpoints.
        for i in 0..src {
            g.out[foot + i] = g.out[i].iter().copied().filter(|e| e.f >= 0 || (!bike && e.to == stop)).collect();
        }
        g
    }

    /// The upper stations that one comes up to from a valley, from which `to` is reached the quickest: the lift and the seconds from there.
    /// Only lifts that carry passengers both ways count, and with a bike those that are known to take it, which are not timed.
    pub(super) fn stations(&self, to: Ll, max: usize) -> Vec<(usize, f64)> {
        let bike = self.climb.is_some();
        let counts = |f: usize| {
            let l = &self.area.lifts[f];
            l.down() && !l.retired() && self.wait(f).is_some() && !(bike && l.unconfirmed)
        };
        let lifts: Vec<_> = (0..self.area.lifts.len()).filter(|&f| counts(f)).collect();
        let tops: Vec<_> = lifts.iter().map(|&f| self.area.lifts[f].top()).collect();
        let seconds = if bike || tops.is_empty() { vec![0.; tops.len()] } else { self.times(&tops, to) };
        let mut order: Vec<_> = (0..tops.len()).filter(|&i| seconds[i].is_finite()).collect();
        order.sort_by(|&a, &b| seconds[a].total_cmp(&seconds[b]));
        let sorted: Vec<_> = order.iter().map(|&i| tops[i]).collect();
        // (those near each other are one, after sorting: the quickest of each group stays)
        station_indices(&sorted, max).into_iter().map(|k| (lifts[order[k]], seconds[order[k]])).collect()
    }

    /// The quickest way with nothing harder than `level`.
    #[cfg(test)]
    pub(super) fn route(&self, from: Ll, to: Ll, level: i32) -> Option<Found> {
        let g = self.network(level, To::Way(from, to));
        g.route(&g.costs(), level)
    }
    /// The seconds from each start, infinite without a way.
    pub(super) fn times(&self, starts: &[Ll], to: Ll) -> Vec<f64> {
        self.network(5, To::Times(to)).times(starts, to)
    }
    pub(super) fn reach(&self, starts: &[Ll], hardest: i32) -> Vec<Reach> {
        self.network(hardest, To::Reach).reach(starts)
    }
    /// The quickest way at each difficulty, the easiest first.
    pub(super) fn routes(&self, from: Ll, to: Ll) -> Vec<Found> {
        let goal = To::Way(from, to);
        if self.climb.is_some() {
            let g = self.network(5, goal);
            let costs = g.costs();
            return (1..=5).filter_map(|level| g.route(&costs, level)).collect();
        }
        let ski = |level| {
            let g = self.network(level, goal);
            g.route(&g.costs(), level)
        };
        (1..=5).filter_map(ski).collect()
    }
}

impl Network<'_> {
    fn node(&mut self, point: Ll) -> usize {
        let i = self.points.len();
        self.points.push(point);
        self.out.push(vec![]);
        i
    }

    fn lifts(&mut self, ends: &[Option<[usize; 2]>]) {
        let q = self.q;
        let bike = q.climb.is_some();
        let lengths: Vec<_> =
            q.area.lifts.iter().map(|l| l.line.windows(2).map(|p| distance(p[0], p[1])).sum::<f64>()).collect();
        let mut next = vec![[vec![], vec![]]; ends.len()];
        let mut arrival = vec![[0; 2]; ends.len()];
        for (f, pair) in ends.iter().enumerate() {
            let Some([bottom, top]) = *pair else { continue };
            let l = &q.area.lifts[f];
            for (i, other) in ends.iter().enumerate() {
                let Some([a, b]) = *other else { continue };
                let o = &q.area.lifts[i];
                if i == f || l.name != o.name || l.kind != o.kind {
                    continue;
                }
                if o.joined && a == top {
                    next[f][0].push(i);
                }
                if l.joined && b == bottom {
                    next[f][1].push(i);
                }
            }
            for (dir, end) in [top, bottom].into_iter().enumerate() {
                // Only a passenger already on this lift can continue for free with a bike.
                arrival[f][dir] = if bike && !next[f][dir].is_empty() { self.node(self.points[end]) } else { end };
            }
        }
        for (f, pair) in ends.iter().enumerate() {
            let Some([a, b]) = *pair else { continue };
            let l = &q.area.lifts[f];
            for (dir, (start, end)) in [(a, b), (b, a)].into_iter().enumerate() {
                let reverse = dir == 1;
                if reverse && (q.no_down || !l.down()) {
                    continue;
                }
                let wait = if bike {
                    240.
                } else if (reverse && !next[f][0].is_empty()) || (!reverse && l.joined) {
                    0.
                } else {
                    q.wait(f).unwrap_or(120.)
                };
                let dest = arrival[f][dir];
                let edge = Edge::new(dest, ride(l, lengths[f]) + wait, lengths[f], f as i32);
                self.out[start].push(Edge { reverse, ..edge });
                if dest == end {
                    continue;
                }
                self.out[dest].push(Edge::new(end, 0., 0., f as i32));
                for &other in &next[f][dir] {
                    let m = lengths[other];
                    let edge = Edge::new(arrival[other][dir], ride(&q.area.lifts[other], m), m, other as i32);
                    self.out[dest].push(Edge { reverse, joined: true, ..edge });
                }
            }
        }
    }

    fn along(&mut self, j: usize, a: usize, b: usize, dz: f64) {
        let w = &self.q.area.ways[j];
        let grade = w.counted(self.q.sport());
        let m = distance(self.points[a], self.points[b]);
        if a == b || m <= 0. {
            return;
        }
        for (from, to, rise) in [(a, b, dz), (b, a, -dz)] {
            if from == b && !w.two {
                break;
            }
            let s = match self.q.climb {
                Some(climb) => bike_seconds([m, rise, f64::from(grade)], self.q.kmh, climb),
                None => m / (self.q.kmh / 3.6 * SKI_PACE[grade as usize]),
            };
            let edge = Edge::new(to, s, m, (self.q.area.lifts.len() + j) as i32);
            self.out[from].push(Edge { grade, dz: rise, ..edge });
        }
    }

    fn walk(&mut self, from: usize, to: usize, m: f64, dz: f64) {
        let s = self
            .q
            .climb
            .map_or(m, |climb| bike_seconds([m, if dz.is_finite() { dz } else { 0. }, -1.], self.q.kmh, climb));
        self.out[from].push(Edge::new(to, s, m, -1));
    }

    /// Split only the closest segment of each bike trail. Endpoints within a
    /// metre share the existing vertex and its normal transfer rules.
    fn snaps(&mut self, lines: &[Option<Line>], p: Ll) -> Vec<Snap> {
        let mut snaps = Vec::new();
        let kx = p[1].to_radians().cos() * 111_195.;
        for (way, line) in lines.iter().enumerate() {
            let Some(line) = line else {
                continue;
            };
            let mut best = f64::INFINITY;
            let mut segment = 0;
            let mut t = 0.;
            for (i, pair) in line.ids.windows(2).enumerate() {
                let [a, b] = [self.points[pair[0]], self.points[pair[1]]];
                let x = (a[0] - p[0]) * kx;
                let y = (a[1] - p[1]) * 111_195.;
                let dx = (b[0] - p[0]) * kx - x;
                let dy = (b[1] - p[1]) * 111_195. - y;
                let length = dx.hypot(dy);
                let share = if length > 0. { (-(x * dx + y * dy) / (length * length)).clamp(0., 1.) } else { 0. };
                let d = (x + share * dx).hypot(y + share * dy);
                if d < best {
                    best = d;
                    segment = i;
                    t = share;
                }
            }
            if best > REACH {
                continue;
            }
            let (a, b) = (line.ids[segment], line.ids[segment + 1]);
            let (pa, pb) = (self.points[a], self.points[b]);
            let m = distance(pa, pb);
            if t * m < 1. || (1. - t) * m < 1. {
                continue;
            }
            let (lo, hi) = (line.heights[segment], line.heights[segment + 1]);
            let z = lo + (hi - lo) * t;
            let node = self.node(Ll([pa[0] + (pb[0] - pa[0]) * t, pa[1] + (pb[1] - pa[1]) * t]));
            self.along(way, a, node, z - lo);
            self.along(way, node, b, hi - z);
            snaps.push(Snap { node, way, segment, t, z });
        }
        snaps
    }

    fn elevation(&self, p: Ll, snaps: &[Snap], near: &[(usize, f64)]) -> f64 {
        let mut z = f64::NAN;
        let mut best = f64::INFINITY;
        for s in snaps {
            let d = distance(p, self.points[s.node]);
            if d < best {
                best = d;
                z = s.z;
            }
        }
        for &(i, d) in near {
            if d < best && self.height[i].is_finite() {
                best = d;
                z = self.height[i];
            }
        }
        z
    }

    fn connect(&mut self, lines: &[Option<Line>]) {
        let (from, to) = match self.to {
            To::Reach => return,
            To::Times(to) => {
                for (i, m) in self.base.near(to, REACH) {
                    self.walk(i, self.stop, m, 0.);
                }
                return;
            }
            To::Way(from, to) => (from, to),
        };
        let dest = self.base.near(to, REACH);
        let origin = self.base.near(from, REACH);
        let bike = self.q.climb.is_some();
        let (mut start_z, mut stop_z) = (0., 0.);
        if bike {
            let starts = self.snaps(lines, from);
            let stops = self.snaps(lines, to);
            start_z = self.elevation(from, &starts, &origin);
            stop_z = self.elevation(to, &stops, &dest);
            let mut ends = stops.iter().peekable();
            for s in starts {
                self.walk(self.src, s.node, distance(from, self.points[s.node]), s.z - start_z);
                // Both snaps on one segment need a direct edge in its legal direction.
                while ends.peek().is_some_and(|e| e.way < s.way) {
                    ends.next();
                }
                if let Some(e) = ends.peek().filter(|e| {
                    e.way == s.way && e.segment == s.segment && distance(self.points[s.node], self.points[e.node]) >= 1.
                }) {
                    if s.t < e.t {
                        self.along(s.way, s.node, e.node, e.z - s.z);
                    } else {
                        self.along(s.way, e.node, s.node, s.z - e.z);
                    }
                }
            }
            for e in stops {
                self.walk(e.node, self.stop, distance(self.points[e.node], to), stop_z - e.z);
            }
        }
        for (i, m) in origin {
            self.walk(self.src, if bike { self.foot + i } else { i }, m, self.height[i] - start_z);
        }
        for (i, m) in dest {
            self.walk(i, self.stop, m, stop_z - self.height[i]);
        }
        let direct = distance(from, to);
        if direct <= REACH {
            self.walk(self.src, self.stop, direct, stop_z - start_z);
        }
    }

    fn costs(&self) -> Graph {
        self.out.iter().map(|row| row.iter().map(|e| (e.to, Some(e.s), e.grade)).collect()).collect()
    }

    fn route(&self, costs: &Graph, max: i32) -> Option<Found> {
        let (best, steps) = shortest(costs, self.src, Some(self.stop), max);
        if !best[self.stop].is_finite() {
            return None;
        }
        let edges: Vec<_> = steps
            .into_iter()
            .filter_map(|[i, slot]| {
                let e = self.out[i][slot];
                if e.f >= 0 && e.m == 0. && e.s == 0. {
                    return None;
                } // leaving a through lift
                Some(Step {
                    a: self.points[i],
                    b: self.points[e.to],
                    f: e.f,
                    s: e.s,
                    m: e.m,
                    dz: e.dz,
                    rev: e.reverse,
                    j: e.joined,
                })
            })
            .collect();
        if self.q.climb.is_some()
            && distance(self.points[self.src], self.points[self.stop]) > REACH
            && !edges.iter().any(|e| e.f >= 0 && e.m > 0.)
        {
            return None;
        }
        Some(Found { seconds: best[self.stop], edges })
    }

    fn times(&self, starts: &[Ll], to: Ll) -> Vec<f64> {
        let best = travel_times(self.costs(), self.stop);
        starts
            .iter()
            .map(|&p| {
                let direct = distance(p, to);
                let walk = if direct <= REACH { direct } else { f64::INFINITY };
                self.base.near(p, REACH).into_iter().fold(walk, |s, (i, m)| s.min(best[i] + m))
            })
            .collect()
    }

    fn reach(&self, starts: &[Ll]) -> Vec<Reach> {
        let mut out: ReachGraph =
            self.out.iter().map(|row| row.iter().map(|e| (e.to, e.f, e.m)).collect()).collect();
        // An arrival at a valley lift's upper station can include a walk across the village.
        for (f, l) in self.q.area.lifts.iter().enumerate() {
            if !l.down() || l.retired() || self.q.wait(f).is_none() {
                continue;
            }
            let top = l.top();
            for (i, _) in self.base.near(top, 1.) {
                for (j, m) in self.base.near(top, REACH) {
                    out[i].push((self.foot + j, -1, m));
                }
            }
        }
        let starts =
            starts.iter().map(|&p| self.base.near(p, 100.).into_iter().map(|(v, _)| v).collect()).collect();
        reach(&out, starts, self.q.area.lifts.len() as i32, self.foot)
    }
}

pub(super) struct Found {
    pub seconds: f64,
    pub edges: Vec<Step>,
}
/// On foot: `f` is negative. `rev`: a lift ridden down, `j`: without getting off the one before.
pub(super) struct Step {
    pub a: Ll,
    pub b: Ll,
    pub f: i32,
    pub s: f64,
    pub m: f64,
    pub dz: f64,
    pub rev: bool,
    pub j: bool,
}
