use super::graph::{search, Edge, Graph, Point, Vertices, REACH};
use super::Plan;
use serde::Serialize;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reach {
    km: f64,
    down_km: f64,
    lifts: Vec<usize>,
}

impl Plan {
    pub fn ski(&self, limit: usize) -> Graph {
        let mut v = Vertices::default();
        let mut edges = vec![];
        for (f, l) in self.lifts.iter().enumerate() {
            if l.closed || l.path.len() < 2 {
                continue;
            }
            let bottom = l.path[0];
            let top = l.path[l.path.len() - 1];
            let a = v.at(bottom, f, self.android);
            let b = v.at(top, f, self.android);
            let m = l.path.windows(2).map(|w| self.distance(w[0], w[1])).sum();
            let wait = l.wait.unwrap_or(120.0);
            let ride = Edge { f: Some(f), m, s: l.ride(m, false), ..Edge::default() };
            edges.push((a, Edge { to: b, s: ride.s + if l.joined { 0.0 } else { wait }, ..ride }));
            if l.down && !self.no_lift_down {
                let through = self
                    .lifts
                    .iter()
                    .any(|g| g.joined && g.name == l.name && g.kind == l.kind && g.path.first() == Some(&top));
                edges.push((b, Edge { to: a, reverse: true, s: ride.s + if through { 0.0 } else { wait }, ..ride }));
            }
        }
        for (j, w) in self.ways.iter().enumerate() {
            if w.difficulty > limit || w.difficulty >= PACE.len() {
                continue;
            }
            let f = self.lifts.len() + j;
            let speed = self.kmh / 3.6 * PACE[w.difficulty];
            for pair in w.path.windows(2) {
                let a = v.at(pair[0], f, self.android);
                let b = v.at(pair[1], f, self.android);
                let m = self.distance(pair[0], pair[1]);
                let edge = Edge { to: b, f: Some(f), s: m / speed, m, ..Edge::default() };
                edges.push((a, edge));
                if w.two_way {
                    edges.push((b, Edge { to: a, ..edge }))
                }
            }
        }
        let mut g = Graph::new(v, self);
        for (i, e) in edges {
            g.out[i].push(e)
        }
        let foot = g.foot;
        g.joins(|_, j, m| Edge::walk(foot + j, m));
        for (i, m) in g.near(self.to, REACH) {
            g.out[i].push(Edge::walk(g.end, m))
        }
        for i in 0..g.start {
            g.out[foot + i] = g.out[i].iter().copied().filter(|e| e.f.is_some() || e.to == g.end).collect();
        }
        for (i, m) in g.near(self.from, REACH) {
            g.out[g.start].push(Edge::walk(i, m))
        }
        let m = self.distance(self.from, self.to);
        if m <= REACH {
            g.out[g.start].push(Edge::walk(g.end, m))
        }
        g
    }
}

impl Graph {
    // One reverse search gives all station times. Unreachable is null over JSON.
    pub fn times(&self, p: &Plan) -> Vec<f64> {
        let mut back = vec![vec![]; self.out.len()];
        for (i, edges) in self.out.iter().enumerate() {
            for e in edges {
                back[e.to].push(Edge { to: i, ..*e })
            }
        }
        let best = search(&back, self.end, None, usize::MAX, |_, _| {});
        p.starts
            .iter()
            .map(|&start| {
                let m = p.distance(start, p.to);
                self.near(start, REACH)
                    .into_iter()
                    .map(|(i, d)| d + best[i])
                    .fold(if m <= REACH { m } else { f64::INFINITY }, f64::min)
            })
            .collect()
    }

    pub fn reach(&mut self, p: &Plan) -> Vec<Reach> {
        // A second lift can be a walk across a village from the top station.
        for l in &p.lifts {
            if !l.down || l.path.len() < 2 || (p.android && l.closed) {
                continue;
            }
            let top = l.path[l.path.len() - 1];
            for (i, _) in self.near(top, 1.0) {
                for (j, m) in self.near(top, REACH) {
                    self.out[i].push(Edge::walk(self.foot + j, m))
                }
            }
        }
        p.starts
            .iter()
            .map(|&start| {
                let (km, lifts) = self.measure(start, p.lifts.len(), true);
                Reach { km, lifts, down_km: self.measure(start, p.lifts.len(), false).0 }
            })
            .collect()
    }

    fn measure(&self, start: Point, n: usize, board: bool) -> (f64, Vec<usize>) {
        let mut seen = vec![false; self.out.len()];
        let mut queue = vec![];
        for (i, _) in self.near(start, 100.0) {
            seen[i] = true;
            queue.push(i)
        }
        while let Some(i) = queue.pop() {
            for e in &self.out[i] {
                if !seen[e.to] && (board || !e.f.is_some_and(|f| f < n)) {
                    seen[e.to] = true;
                    queue.push(e.to);
                }
            }
        }
        let mut metres = 0.0;
        let mut lifts = vec![];
        let mut counted = vec![false; n];
        for i in 0..self.start {
            if seen[i] || seen[self.foot + i] {
                for e in &self.out[i] {
                    if let Some(f) = e.f {
                        if f >= n {
                            metres += e.m
                        } else if !counted[f] {
                            counted[f] = true;
                            lifts.push(f)
                        }
                    }
                }
            }
        }
        (metres / 1000.0, lifts)
    }
}

const PACE: [f64; 6] = [1.0, 1.0, 0.9, 0.75, 0.65, 0.6];

#[derive(serde::Deserialize)]
pub struct Run {
    d: usize,
    s: f64,
    m: f64,
}

pub fn speed(runs: &[Run]) -> Option<f64> {
    let seconds: f64 = runs.iter().map(|x| x.s).sum();
    let easy: f64 = runs.iter().map(|x| x.m / PACE.get(x.d).unwrap_or(&1.0)).sum();
    (seconds >= 600.0).then(|| (easy / seconds * 3.6).round().clamp(5.0, 80.0))
}

#[derive(serde::Deserialize)]
pub struct Waits {
    kinds: Vec<String>,
    month: u8,
    day: u8,
    weekend: bool,
    hour: u8,
    minute: u8,
}

impl Waits {
    // Swiss wall time. Zero means outside opening hours. The apps have
    // different policies for whether to charge a default wait then.
    pub fn minutes(&self) -> Vec<u8> {
        const DAY: [(f64, f64); 10] = [
            (8.25, 0.3),
            (9.0, 0.9),
            (10.0, 1.0),
            (10.5, 0.8),
            (11.5, 0.4),
            (12.5, 0.2),
            (13.5, 0.5),
            (14.0, 0.55),
            (15.0, 0.3),
            (16.5, 0.1),
        ];
        let h = self.hour as f64 + self.minute as f64 / 60.0;
        let Some(pair) = DAY.windows(2).find(|w| h >= w[0].0 && h <= w[1].0) else { return vec![0; self.kinds.len()] };
        let ((a, x), (b, y)) = (pair[0], pair[1]);
        let share = x + (y - x) * (h - a) / (b - a);
        let peak = self.month == 2 || (self.month == 12 && self.day >= 24) || (self.month == 1 && self.day <= 6);
        self.kinds
            .iter()
            .map(|k| {
                let minutes = match k.as_str() {
                    "cable_car" => 12.0,
                    "gondola" | "mixed_lift" | "funicular" => 10.0,
                    "chair_lift" => 7.0,
                    "drag_lift" | "t-bar" | "j-bar" | "platter" => 4.0,
                    "rope_tow" | "magic_carpet" => 1.0,
                    _ => 5.0,
                };
                let wait = minutes * share * if self.weekend { 1.6 } else { 1.0 } * if peak { 1.4 } else { 1.0 };
                wait.round().clamp(1.0, 25.0) as u8
            })
            .collect()
    }
}
