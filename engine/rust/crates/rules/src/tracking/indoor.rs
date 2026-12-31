//! Indoor fixes use station-local metres and seconds. Cache only the station
//! graph, including the service day's closures. The guesses and history stay
//! with the caller, just as for the outdoor follower.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::{Arc, Mutex};

type XY = [f64; 2];
type Point = [f64; 4]; // graph: x,y,level,z. Line: x,y,z,distance. Guess: x,y,z,weight.
fn distance(p: &[f64], q: &[f64]) -> f64 {
    (p[0] - q[0]).hypot(p[1] - q[1])
}
fn mix(x: f64, y: f64, t: f64) -> f64 {
    x + t * (y - x)
}
fn projection(a: &[f64], b: &[f64], p: &[f64], vertical: Option<(f64, f64, f64)>) -> f64 {
    let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
    let d = dx * dx + dy * dy;
    if let Some((u, v, z)) = vertical.filter(|_| d <= 1e-6) {
        return if u == v { 0. } else { ((z - u) / (v - u)).clamp(0., 1.) };
    }
    (((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / d.max(if vertical.is_some() { 1e-6 } else { 0.001 })).clamp(0., 1.)
}

#[derive(Deserialize)]
struct Graph {
    levels: Vec<XY>,
    edges: Vec<Edge>,
}
#[derive(Deserialize)]
struct Edge {
    i: usize,
    a: Point,
    b: Point,
    flat: i64,
    main: bool,
    lift: bool,
}
#[derive(Clone, Copy, Deserialize, Serialize)]
struct Hit {
    edge: usize,
    point: [f64; 3],
    share: f64,
}
impl Edge {
    fn level(&self) -> bool {
        self.a[2] == self.b[2]
    }
    fn hit(&self, t: f64) -> Hit {
        Hit { edge: self.i, point: std::array::from_fn(|i| mix(self.a[i], self.b[i], t)), share: t }
    }
    fn project(&self, p: XY) -> Hit {
        self.hit(projection(&self.a, &self.b, &p, None))
    }
}

#[derive(Default)]
struct Cache {
    serial: u64,
    models: Vec<(u64, Arc<Graph>)>,
}
impl Graph {
    fn load(id: Option<u64>, g: Option<Self>) -> Option<(u64, Arc<Self>)> {
        static CACHE: Mutex<Option<Cache>> = Mutex::new(None);
        let mut lock = CACHE.lock().unwrap_or_else(|e| e.into_inner());
        let c = lock.get_or_insert_default();
        if let Some(mut model) = g {
            model.levels.sort_by(|a, b| a[0].total_cmp(&b[0]));
            c.serial += 1;
            let entry = (c.serial, Arc::new(model));
            c.models.insert(0, entry.clone());
            c.models.truncate(4);
            return Some(entry);
        }
        c.models.iter().find(|(k, _)| Some(*k) == id).cloned()
    }
    fn floor(&self, level: f64) -> f64 {
        self.levels
            .iter()
            .min_by(|a, b| {
                (level - a[0]).abs().total_cmp(&(level - b[0]).abs()).then_with(|| b[0].abs().total_cmp(&a[0].abs()))
            })
            .map_or(level.round(), |l| l[0])
    }
    fn z(&self, level: f64) -> f64 {
        let Some(a) = self.levels.first() else { return level * 4.5 };
        let Some(pair) =
            self.levels.windows(2).find(|l| l[1][0] >= level).or_else(|| self.levels.windows(2).next_back())
        else {
            return a[1] + (level - a[0]) * 4.5;
        };
        mix(pair[0][1], pair[1][1], (level - pair[0][0]) / (pair[1][0] - pair[0][0]))
    }
    fn away(&self, z: f64, d: f64) -> bool {
        self.levels.iter().all(|l| (l[1] - z).abs() >= d)
    }
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Line {
    route: Vec<Point>,
    under: Vec<Point>,
    theirs: bool,
    goal: bool,
}
impl Line {
    fn place(&self, p: &[f64], z: f64, near: f64, high: f64, along: f64) -> Option<f64> {
        [&self.route, &self.under]
            .into_iter()
            .flat_map(|points| points.windows(2).enumerate())
            .filter_map(|(i, pair)| {
                let (a, b) = (pair[0], pair[1]);
                // (each of a thousand guesses is held against each piece of the way: most are far from it)
                let apart = |k: usize| p[k] < a[k].min(b[k]) - near - 1e-6 || p[k] > a[k].max(b[k]) + near + 1e-6;
                if apart(0) || apart(1) {
                    return None;
                }
                let t = projection(&a, &b, p, Some((a[2], b[2], z)));
                let d = distance(&[mix(a[0], b[0], t), mix(a[1], b[1], t)], p);
                let v = (mix(a[2], b[2], t) - z).abs();
                let s = mix(a[3], b[3], t);
                (v <= high && d <= if self.theirs && i == 0 && t == 0. { near.min(2.5) } else { near })
                    .then_some((d + v + 0.1 * (s - along).abs(), s))
            })
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|(_, s)| s)
    }
    fn high(&self, h: f64, s: f64) -> f64 {
        // A small pressure error along a gentle ramp spans many metres.
        if let Some(w) = self.route.windows(2).find(|w| w[0][3] <= s && w[1][3] >= s && w[1][3] > w[0][3]) {
            let (run, up) = (w[1][3] - w[0][3], w[1][2] - w[0][2]);
            if up != 0. && up.abs() < 0.15 * run && (w[0][2] + (s - w[0][3]) / run * up - h).abs() < 0.7 {
                return s;
            }
        }
        let mut best = (f64::INFINITY, s);
        for w in self.route.windows(2).filter(|w| w[1][3] >= s - 14. && w[0][3] <= s + 14.) {
            let n = (((w[1][3] - w[0][3]) / 0.5) as usize).clamp(1, 20000);
            for i in 0..=n {
                let t = i as f64 / n as f64;
                let at = mix(w[0][3], w[1][3], t);
                let cost = (at - s).abs() / 5. + ((mix(w[0][2], w[1][2], t) - h) / 0.5).powi(2);
                if cost < best.0 - 1e-9 {
                    best = (cost, at)
                }
            }
        }
        best.1
    }
    fn flight(&self, h: f64, s: f64) -> Option<f64> {
        self.route
            .windows(2)
            .filter_map(|w| {
                let (a, b) = (w[0], w[1]);
                let t = (h - a[2]) / (b[2] - a[2]);
                let at = mix(a[3], b[3], t);
                ((0.0..=1.).contains(&t) && (at - s).abs() < 80.).then_some(at)
            })
            .min_by(|a, b| (a - s).abs().total_cmp(&(b - s).abs()))
    }
}

#[derive(Deserialize, Serialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct State {
    floor: Option<f64>,
    left: Option<f64>,
    holds: Option<f64>,
    zero: Option<f64>,
    coming: Option<XY>,
    other: Option<XY>,
    elsewhere: Option<f64>,
    is_on: bool,
    told_at: Option<f64>,
}
#[derive(Deserialize)]
struct Sensor {
    xy: XY,
    sigma: f64,
    level: f64,
    prob: f64,
    steps: i64,
    counts: bool,
    pressure: bool,
    height: Option<f64>,
    /// The session that has the guesses (`indoor::guesses`); without one they are given here.
    filter: Option<u32>,
    #[serde(default)]
    guesses: Vec<Point>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Query {
    graph: Option<Graph>,
    id: Option<u64>,
    state: State,
    #[serde(default)]
    line: Line,
    last: Option<Hit>,
    level: f64,
    fix: XY,
    acc: f64,
    z: Option<f64>,
    sensor: Option<Sensor>,
    along: f64,
    steps_then: Option<i64>,
    stepped_at: Option<f64>,
    seen_at: Option<f64>,
    now: f64,
    #[serde(default)]
    heard: bool,
    #[serde(default)]
    there: bool,
    told: Option<XY>,
}
#[derive(Default, Serialize)]
struct Result {
    at: Option<f64>,
    hit: Option<Hit>,
    stairs: Option<XY>,
}
impl Query {
    pub(super) fn answer(mut self) -> Value {
        let Some((id, g)) = Graph::load(self.id, self.graph.take()) else { return Value::Null };
        let mut result = Result::default();
        if let Some(p) = self.told {
            result.hit = g
                .edges
                .iter()
                .filter(|e| e.main && e.level() && Some(g.floor(e.a[2])) == self.state.floor)
                .map(|e| e.project(p))
                .filter(|h| distance(&h.point, &p) <= 100.)
                .min_by(|a, b| distance(&a.point, &p).total_cmp(&distance(&b.point, &p)));
            result.at = result.hit.and_then(|h| self.line.place(&h.point, g.z(h.point[2]), 3.5, 1.2, self.along));
        } else {
            self.locate(&g, &mut result)
        }
        json!({"id":id,"state":self.state,"result":result})
    }
    fn reach(&self, least: f64) -> f64 {
        self.sensor.as_ref().filter(|s| s.counts && s.sigma > 10.).map_or(least, |s| least.max((3. * s.sigma).min(60.)))
    }
    fn rise(&mut self, g: &Graph, p: XY, off: f64) {
        let state = &mut self.state;
        let walking =
            self.sensor.as_ref().is_some_and(|s| s.counts) && self.now - self.stepped_at.unwrap_or(self.now) < 2.5;
        let Some(z) = self.z else {
            if let Some(s) = self.sensor.as_ref().filter(|s| s.pressure) {
                if s.prob > 0.8 && walking {
                    state.floor = Some(s.level)
                }
            } else if !self.heard && (state.holds.is_none() || state.holds == Some(self.level)) {
                state.holds = None;
                state.floor = Some(self.level);
            }
            return;
        };
        if state.floor.is_some_and(|l| (z - g.z(l)).abs() < 0.7) {
            state.left = None
        }
        for _ in &g.levels {
            let Some(l) = state.floor else { break };
            let d = z - g.z(l);
            let Some(next) = g
                .levels
                .iter()
                .position(|x| x[0] == l)
                .and_then(|i| i.checked_add_signed(if d > 0. { 1 } else { -1 }))
                .and_then(|i| g.levels.get(i))
                .filter(|_| d.abs() > 0.8)
                .map(|x| x[0])
            else {
                state.coming = None;
                break;
            };
            let mut near = false;
            let mut target = None::<f64>;
            for e in &g.edges {
                let (a, b) = (e.a[2].min(e.b[2]), e.a[2].max(e.b[2]));
                if a == b
                    || b <= l.min(next)
                    || a >= l.max(next)
                    || distance(&e.project(p).point, &p) >= (off + 4.).max(8.)
                {
                    continue;
                }
                near = true;
                let end = if d > 0. { b } else { a };
                if !g.levels.iter().any(|v| v[0] == end) {
                    continue;
                }
                if self.last.is_some_and(|h| h.edge == e.i) {
                    target = Some(end);
                    break;
                }
                if target.is_none_or(|n| (end - l).abs() < (n - l).abs()) {
                    target = Some(end)
                }
            }
            let to = target.unwrap_or(next);
            let share = if state.left == Some(to) { 0.7 } else { 0.4 };
            if d.abs() <= 0.8_f64.max(share * (g.z(to) - g.z(l)).abs()) {
                state.coming = None;
                break;
            }
            let since = when(&mut state.coming, to, self.now);
            if !(near || self.now - since > 4. && self.sensor.as_ref().is_some_and(|s| s.level == to)) {
                break;
            }
            state.left = Some(l);
            state.floor = Some(to);
        }
        let Some(s) = self.sensor.as_ref().filter(|s| {
            Some(s.level) != state.floor && s.prob > 0.9 && s.sigma < 10. && state.coming.is_none() && walking
        }) else {
            state.other = None;
            return;
        };
        if self.now - when(&mut state.other, s.level, self.now) > 6. {
            state.floor = Some(s.level);
            state.zero = Some(g.z(s.level) - s.height.unwrap_or_default());
            state.other = None
        }
    }
    fn climb(&self, g: &Graph, z: f64, c: XY) -> Option<Hit> {
        let last = self.last?;
        if !g.away(z, 0.7) {
            return None;
        }
        let sigma = self.sensor.as_ref().map_or(0., |s| s.sigma);
        let standing =
            self.sensor.as_ref().filter(|r| r.counts).map(|_| self.now - self.stepped_at.unwrap_or(self.now) > 2.5);
        g.edges
            .iter()
            .filter(|e| e.main && !e.level())
            .filter_map(|e| {
                let (a, b) = (e.a[3], e.b[3]);
                if (b - a).abs() <= 0.2 || z <= a.min(b) - 0.3 || z >= a.max(b) + 0.3 {
                    return None;
                }
                let hit = e.hit(((z - a) / (b - a)).clamp(0., 1.));
                let d = distance(&hit.point, &last.point);
                let cloud = distance(&hit.point, &c);
                let own = self.state.is_on && self.line.place(&hit.point, z, 0.7, 0.5, self.along).is_some();
                if d.min(cloud) >= self.reach(if own { 25. } else { 14. }) || cloud >= self.reach(25. + sigma) {
                    return None;
                }
                let mut cost = 0.5 * d + 0.7 * cloud;
                if last.edge == e.i {
                    cost -= 3.
                }
                if own {
                    cost -= 4. + (sigma - 6.).max(0.)
                }
                if e.lift {
                    cost += standing.map_or(0., |s| if s { -6. } else { 6. })
                }
                Some((cost, hit))
            })
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|(_, h)| h)
    }
    fn locate(&mut self, g: &Graph, out: &mut Result) {
        let r = self.sensor.as_ref().filter(|s| s.counts);
        let last = self.last.map(|h| [h.point[0], h.point[1]]);
        let floor = if self.z.is_some() {
            self.state.floor.unwrap_or(self.level)
        } else {
            self.state.holds.unwrap_or(self.level)
        };
        if r.is_none() && (!(0.0..=12.).contains(&self.acc) || floor < 0.) {
            let Some(z) = self.z else { return };
            self.rise(g, last.unwrap_or(self.fix), 14.);
            if g.away(z, 0.7) {
                out.at = self.line.flight(z, self.along);
                if out.at.is_some() {
                    self.state.is_on = true
                }
            }
            return;
        }
        let xy = r.map_or(self.fix, |s| s.xy);
        let off = r.map_or(self.acc, |s| self.reach(s.sigma.min(20.)));
        self.rise(g, last.filter(|p| distance(p, &xy) < 15.).unwrap_or(xy), off);
        let Some(floor) = self.state.floor else { return };
        let h = self.z.unwrap_or_else(|| g.z(floor));
        let r = self.sensor.as_ref().filter(|s| s.counts);
        let near = if r.is_none() { 3.5_f64.max(self.acc) } else { 3.5 };
        let past = self.state.is_on
            && r.zip(self.steps_then).is_some_and(|(s, n)| s.steps - n >= 14)
            && self
                .line
                .route
                .windows(2)
                .find(|w| w[0][2] != w[1][2] && w[1][3] > self.along - 1.)
                .is_some_and(|w| w[0][3] - self.along < 4.);
        let mut gs = match r {
            None => vec![[xy[0], xy[1], h, 1.]],
            Some(r) => r.filter.map_or_else(|| r.guesses.clone(), crate::indoor::guesses),
        };
        let use_height = self.z.is_some()
            && gs.iter().filter(|p| (p[2] - h).abs() < 1.6).map(|p| p[3]).sum::<f64>()
                > 0.1 * gs.iter().map(|p| p[3]).sum::<f64>();
        for p in &mut gs {
            if use_height {
                p[3] *= (-0.5 * ((p[2] - h) / 0.8).powi(2)).exp().max(0.02)
            } else if self.z.is_none() && (p[2] - h).abs() > 1.2 {
                p[3] *= 0.1
            }
            if past && last.is_some_and(|l| distance(&l, p) < 5.) {
                p[3] *= 0.1
            }
        }
        let total = gs.iter().map(|p| p[3]).sum::<f64>();
        if total <= 0. {
            return;
        }
        let (mut c, mut inside) = (xy, 0.);
        for mut at in last.filter(|_| !past && self.now - self.seen_at.unwrap_or(0.) <= 5.).into_iter().chain([xy]) {
            if inside >= 0.45 * total {
                break;
            }
            let mut here = 0.;
            for _ in 0..6 {
                let mut sum = [0., 0.];
                here = 0.;
                for p in gs.iter().filter(|p| distance(&at, *p) < 12.) {
                    sum[0] += p[0] * p[3];
                    sum[1] += p[1] * p[3];
                    here += p[3];
                }
                if here > 0. {
                    at = [sum[0] / here, sum[1] / here]
                }
            }
            if here > inside {
                (c, inside) = (at, here)
            }
        }
        if let Some(hit) = self.z.and_then(|z| self.climb(g, z, c)) {
            if self.state.told_at.is_none_or(|at| self.now - at >= 1.5)
                && distance(&hit.point, &c) < 12.
                && g.away(h, 1.2)
            {
                out.stairs = Some([hit.point[0], hit.point[1]]);
                self.state.told_at = Some(self.now)
            }
            out.at = self.line.place(&hit.point, h, 2.5, 1.2, self.along);
            self.state.is_on = out.at.is_some();
            if !self.state.is_on {
                out.hit = Some(hit)
            }
            return;
        }
        if !past && !self.line.route.is_empty() {
            let mut on: Vec<_> = gs
                .iter()
                .filter(|p| p[3] > 0.)
                .filter_map(|p| self.line.place(p, self.z.unwrap_or(p[2]), near, 1.2, self.along).map(|at| (at, p[3])))
                .collect();
            let sum = on.iter().map(|p| p.1).sum::<f64>();
            if sum >= total * if self.state.is_on { 0.25 } else { 0.5 } {
                on.sort_by(|a, b| a.0.total_cmp(&b.0));
                let mut weight = 0.;
                if let Some((mid, _)) = on.into_iter().find(|p| {
                    weight += p.1;
                    weight >= sum / 2.
                }) {
                    self.state.is_on = true;
                    out.at = Some(self.z.map_or(mid, |z| self.line.high(z, mid)));
                    return;
                }
            }
        }
        if inside < total * if self.state.is_on { 0.6 } else { 0.45 } {
            return;
        }
        self.beside(g, out, c, h, floor);
    }
    fn beside(&mut self, g: &Graph, out: &mut Result, c: XY, h: f64, floor: f64) {
        let theirs = self
            .last
            .filter(|hit| self.z.is_some() && g.floor(hit.point[2]) == floor)
            .and_then(|hit| g.edges.iter().find(|e| e.i == hit.edge && e.level()))
            .map(|e| e.flat);
        let mut best = None::<(f64, Hit, Option<i64>)>;
        let mut own = None::<(f64, Hit, Option<i64>)>;
        for e in g.edges.iter().filter(|e| e.main) {
            let hit = if !e.level() && self.z.is_some() && (e.b[3] - e.a[3]).abs() > 0.2 {
                e.hit(((h - e.a[3]) / (e.b[3] - e.a[3])).clamp(0., 1.))
            } else {
                e.project(c)
            };
            let high = (g.z(hit.point[2]) - h).abs();
            let d = distance(&hit.point, &c);
            let flat = e.level().then_some(e.flat);
            let same = flat.is_some() && flat == theirs;
            if d > if same { 25. } else { 10. } {
                continue;
            }
            if if e.level() || self.z.is_none() { g.floor(hit.point[2]) != floor } else { high >= 0.8 } {
                continue;
            }
            let mut score = d + if self.z.is_some() {
                4. * high.min(4.)
            } else if e.level() {
                0.
            } else {
                1.
            };
            if let Some(last) = self.last {
                score += 0.1 * distance(&last.point, &hit.point) - if last.edge == e.i { 0.6 } else { 0. }
            }
            if d <= 10. && best.is_none_or(|b| score < b.0) {
                best = Some((score, hit, flat))
            }
            if same && own.is_none_or(|b| score < b.0) {
                own = Some((score, hit, flat))
            }
        }
        if own.is_some() && best.is_some_and(|b| b.2.is_some() && b.2 != theirs) {
            let since = *self.state.elsewhere.get_or_insert(self.now);
            if self.now - since < 20. || self.sensor.as_ref().is_some_and(|s| s.counts && s.sigma > 8.) {
                best = own
            }
        } else {
            self.state.elsewhere = None;
            best = best.or(own)
        }
        let Some((_, hit, _)) = best else { return };
        if own.is_some_and(|o| o.1.edge == hit.edge) && (self.line.goal || !self.there) {
            out.at = self.line.place(&hit.point, h, 1., 1.2, self.along).filter(|at| (at - self.along).abs() < 25.);
            if out.at.is_some() {
                return;
            }
        }
        self.state.is_on = false;
        out.hit = Some(hit)
    }
}
fn when(p: &mut Option<XY>, level: f64, now: f64) -> f64 {
    let at = p.filter(|a| a[0] == level).map_or(now, |a| a[1]);
    *p = Some([level, at]);
    at
}
