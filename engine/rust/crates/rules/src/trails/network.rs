//! Build, price and search an outdoor network on the device. Only the chosen legs
//! cross back to the host, with feature numbers indexing its own lifts then ways.
use super::{bike_seconds, distance, reach, shortest, smooth, travel_times, Graph, Point};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;

const JOIN: f64 = 40.;
const REACH: f64 = 300.;
const CELL: f64 = JOIN / 111_195.;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Request {
    op: Operation,
    lifts: Vec<Lift>,
    ways: Vec<Way>,
    kmh: f64,
    /// Set only for mountain biking.
    climb: Option<f64>,
    #[serde(default)]
    no_down: bool,
    /// An absent wait is the usual two minutes. A null entry marks a closed lift.
    #[serde(default)]
    waits: Vec<Option<f64>>,
    levels: Vec<i32>,
    max: Option<usize>,
    from: Option<Point>,
    to: Point,
    #[serde(default)]
    starts: Vec<Point>,
}

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Operation {
    Routes,
    Times,
    Reach,
    Stations,
}

#[derive(Deserialize)]
struct Lift {
    name: Option<String>,
    kind: String,
    line: Vec<Point>,
    seconds: Option<f64>,
    joined: bool,
    #[serde(default)]
    unconfirmed: bool,
}

impl Lift {
    fn down(&self) -> bool {
        matches!(self.kind.as_str(), "gondola" | "cable_car" | "mixed_lift" | "funicular")
    }

    fn retired(&self) -> bool {
        let name = self.name.as_deref().unwrap_or_default().to_lowercase();
        [
            "hors service",
            "hors-service",
            "ausser betrieb",
            "außer betrieb",
            "stillgelegt",
            "ehemalig",
            "fuori servizio",
            "dismesso",
            "dismessa",
        ]
        .iter()
        .any(|s| name.contains(s))
    }

    fn ride(&self, m: f64) -> f64 {
        if let Some(seconds) = self.seconds.filter(|s| *s > 0. && *s <= 7200.) {
            return seconds;
        }
        m / match self.kind.as_str() {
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
}

#[derive(Deserialize)]
struct Way {
    line: Vec<[f64; 3]>,
    grade: i32,
    two: bool,
    #[serde(default)]
    path: bool,
}

impl Way {
    fn grade(&self, bike: bool) -> i32 {
        match self.grade {
            0..=5 => self.grade,
            _ if bike => i32::from(self.path),
            _ if self.two => 1,
            _ => 2,
        }
    }
}

fn point([x, y, _]: [f64; 3]) -> Point {
    [x, y]
}

#[derive(Default)]
struct Vertices {
    points: Vec<Point>,
    ids: HashMap<[u64; 2], usize>,
    owner: Vec<i32>,
    cells: HashMap<[i32; 2], Vec<usize>>,
}

fn cell(p: Point) -> [i32; 2] {
    p.map(|x| (x / CELL).floor() as i32)
}

impl Vertices {
    fn vertex(&mut self, p: Point, f: i32) -> usize {
        let key = p.map(|x| if x == 0. { 0 } else { x.to_bits() });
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

    fn near(&self, p: Point, radius: f64) -> Vec<(usize, f64)> {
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
    q: &'a Request,
    base: Vertices,
    points: Vec<Point>,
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

impl Request {
    fn wait(&self, f: usize) -> Option<f64> {
        self.waits.get(f).copied().unwrap_or(Some(120.)).filter(|w| *w >= 0.)
    }

    fn network(&self, max: i32) -> Network<'_> {
        let bike = self.climb.is_some();
        let mut base = Vertices::default();
        let ends: Vec<_> = self
            .lifts
            .iter()
            .enumerate()
            .map(|(f, l)| {
                if l.line.len() < 2 || l.retired() || self.wait(f).is_none() {
                    return None;
                }
                let a = base.vertex(l.line[0], f as i32);
                let b = base.vertex(l.line[l.line.len() - 1], f as i32);
                Some([a, b])
            })
            .collect();
        let mut lines = Vec::with_capacity(self.ways.len());
        for (j, w) in self.ways.iter().enumerate() {
            // Ski routing omits harder runs before joining nearby stations. Bike
            // routing keeps one fixed network and applies the limit while searching.
            if w.line.len() < 2 || (!bike && w.grade(false) > max) {
                lines.push(None);
                continue;
            }
            let f = (self.lifts.len() + j) as i32;
            let ids = w.line.iter().map(|&p| base.vertex(point(p), f)).collect();
            let heights = if bike { smooth(&w.line) } else { vec![0.; w.line.len()] };
            lines.push(Some(Line { ids, heights }));
        }
        let src = base.points.len();
        let stop = src + 1;
        let foot = src + 2;
        let mut points = base.points.clone();
        points.extend([self.from.unwrap_or(self.to), self.to]);
        points.extend_from_slice(&base.points);
        let mut g = Network {
            q: self,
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

    /// Offer upper stations only on lifts that carry passengers in both directions.
    /// Bikes require confirmed carriage. On skis, sort by time from the station
    /// before grouping nearby arrivals, so the fastest of each group survives.
    fn stations(&self, limit: i32) -> Value {
        let bike = self.climb.is_some();
        let mut candidates = Vec::new();
        let mut tops = Vec::new();
        for (f, l) in self.lifts.iter().enumerate() {
            if l.line.len() < 2 || !l.down() || l.retired() || self.wait(f).is_none() || (bike && l.unconfirmed) {
                continue;
            }
            candidates.push(f);
            tops.push(l.line[l.line.len() - 1]);
        }
        if candidates.is_empty() {
            return json!([]);
        }
        let seconds = if bike { vec![0.; tops.len()] } else { self.network(limit).times(&tops) };
        let mut order: Vec<_> = (0..tops.len()).filter(|&i| seconds[i].is_finite()).collect();
        order.sort_by(|&a, &b| seconds[a].total_cmp(&seconds[b]));
        let sorted: Vec<_> = order.iter().map(|&i| tops[i]).collect();
        let chosen = super::station_indices(&sorted, self.max.unwrap_or(sorted.len()));
        Value::Array(
            chosen
                .into_iter()
                .map(|k| {
                    let i = order[k];
                    json!({"f":candidates[i],"seconds":seconds[i]})
                })
                .collect(),
        )
    }

    pub(super) fn answer(&self) -> Value {
        if self.kmh <= 0. || self.climb.is_some_and(|v| v <= 0.) {
            // Times and reach are positional, including when no start can be routed.
            return match self.op {
                Operation::Times => Value::Array(vec![Value::Null; self.starts.len()]),
                Operation::Reach => Value::Array(vec![json!({"km":0., "downKm":0., "lifts":[]}); self.starts.len()]),
                Operation::Routes | Operation::Stations => json!([]),
            };
        }
        let limit = self.levels.first().copied().unwrap_or(5);
        match self.op {
            Operation::Times => json!(self.network(limit).times(&self.starts)),
            Operation::Stations => self.stations(limit),
            Operation::Reach => self.network(limit).reach(),
            Operation::Routes => {
                if self.from.is_none() {
                    return json!([]);
                }
                let mut routes = Vec::new();
                if self.climb.is_some() {
                    let g = self.network(5);
                    let costs = g.costs();
                    for &level in &self.levels {
                        if let Some(route) = g.route(&costs, level) {
                            routes.push(route);
                        }
                    }
                } else {
                    for &level in &self.levels {
                        let g = self.network(level);
                        if let Some(route) = g.route(&g.costs(), level) {
                            routes.push(route);
                        }
                    }
                }
                json!(routes)
            }
        }
    }
}

impl Network<'_> {
    fn node(&mut self, point: Point) -> usize {
        let i = self.points.len();
        self.points.push(point);
        self.out.push(vec![]);
        i
    }

    fn lifts(&mut self, ends: &[Option<[usize; 2]>]) {
        let q = self.q;
        let bike = q.climb.is_some();
        let lengths: Vec<_> =
            q.lifts.iter().map(|l| l.line.windows(2).map(|p| distance(p[0], p[1])).sum::<f64>()).collect();
        let mut next = vec![[vec![], vec![]]; ends.len()];
        let mut arrival = vec![[0; 2]; ends.len()];
        for (f, pair) in ends.iter().enumerate() {
            let Some([bottom, top]) = *pair else { continue };
            let l = &q.lifts[f];
            for (i, other) in ends.iter().enumerate() {
                let Some([a, b]) = *other else { continue };
                let o = &q.lifts[i];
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
            let l = &q.lifts[f];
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
                let edge = Edge::new(dest, l.ride(lengths[f]) + wait, lengths[f], f as i32);
                self.out[start].push(Edge { reverse, ..edge });
                if dest == end {
                    continue;
                }
                self.out[dest].push(Edge::new(end, 0., 0., f as i32));
                for &other in &next[f][dir] {
                    let m = lengths[other];
                    let edge = Edge::new(arrival[other][dir], q.lifts[other].ride(m), m, other as i32);
                    self.out[dest].push(Edge { reverse, joined: true, ..edge });
                }
            }
        }
    }

    fn along(&mut self, j: usize, a: usize, b: usize, dz: f64) {
        let w = &self.q.ways[j];
        let grade = w.grade(self.q.climb.is_some());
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
                None => m / (self.q.kmh / 3.6 * [1., 1., 0.9, 0.75, 0.65, 0.6][grade as usize]),
            };
            let edge = Edge::new(to, s, m, (self.q.lifts.len() + j) as i32);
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
    fn snaps(&mut self, lines: &[Option<Line>], p: Point) -> Vec<Snap> {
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
            let node = self.node([pa[0] + (pb[0] - pa[0]) * t, pa[1] + (pb[1] - pa[1]) * t]);
            self.along(way, a, node, z - lo);
            self.along(way, node, b, hi - z);
            snaps.push(Snap { node, way, segment, t, z });
        }
        snaps
    }

    fn elevation(&self, p: Point, snaps: &[Snap], near: &[(usize, f64)]) -> f64 {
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
        if self.q.op == Operation::Reach {
            return;
        }
        let to = self.q.to;
        let dest = self.base.near(to, REACH);
        if matches!(self.q.op, Operation::Times | Operation::Stations) {
            for (i, m) in dest {
                self.walk(i, self.stop, m, 0.);
            }
            return;
        }
        let from = self.points[self.src];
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

    fn route(&self, costs: &Graph, max: i32) -> Option<Route> {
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
            && distance(self.points[self.src], self.q.to) > REACH
            && !edges.iter().any(|e| e.f >= 0 && e.m > 0.)
        {
            return None;
        }
        Some(Route { seconds: best[self.stop], edges })
    }

    fn times(&self, starts: &[Point]) -> Vec<f64> {
        let best = travel_times(self.costs(), self.stop);
        starts
            .iter()
            .map(|&p| {
                let direct = distance(p, self.q.to);
                let walk = if direct <= REACH { direct } else { f64::INFINITY };
                self.base.near(p, REACH).into_iter().fold(walk, |s, (i, m)| s.min(best[i] + m))
            })
            .collect()
    }

    fn reach(&self) -> Value {
        let mut out: super::ReachGraph =
            self.out.iter().map(|row| row.iter().map(|e| (e.to, e.f, e.m)).collect()).collect();
        // An arrival at a valley lift's upper station can include a walk across the village.
        for (f, l) in self.q.lifts.iter().enumerate() {
            if !l.down() || l.retired() || self.q.wait(f).is_none() || l.line.len() < 2 {
                continue;
            }
            let top = l.line[l.line.len() - 1];
            for (i, _) in self.base.near(top, 1.) {
                for (j, m) in self.base.near(top, REACH) {
                    out[i].push((self.foot + j, -1, m));
                }
            }
        }
        let starts =
            self.q.starts.iter().map(|&p| self.base.near(p, 100.).into_iter().map(|(v, _)| v).collect()).collect();
        reach(&out, starts, self.q.lifts.len() as i32, self.foot)
    }
}

#[derive(Serialize)]
struct Route {
    seconds: f64,
    edges: Vec<Step>,
}

#[derive(Serialize)]
struct Step {
    a: Point,
    b: Point,
    f: i32,
    s: f64,
    m: f64,
    dz: f64,
    rev: bool,
    j: bool,
}
