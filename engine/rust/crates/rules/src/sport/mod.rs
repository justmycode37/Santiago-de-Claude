//! Local ski and mountain bike routing. An area enters once per request, even for all
//! five alternatives or a whole table of starting stations. Feature indices in the
//! result address the caller's lifts followed by its runs/trails.
mod bike;
mod graph;
mod ski;

use graph::{dist, Graph, Point};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Route(Plan),
    Options(Plan),
    Times(Plan),
    SkiStations(Plan),
    BikeStations(Vec<Point>),
    Reach(Plan),
    Profile {
        #[serde(flatten)]
        way: Way,
        #[serde(default)]
        android: bool,
    },
    SkiSpeed(Vec<ski::Run>),
    Waits(ski::Waits),
    Speed {
        level: Vec<bike::Sample>,
        up: Vec<bike::Sample>,
    },
    Climb {
        kmh: f64,
        up: Vec<bike::Sample>,
    },
    Segment {
        m: f64,
        dz: f64,
        grade: usize,
        kmh: f64,
        climb: f64,
    },
    Push {
        m: f64,
        dz: f64,
        climb: f64,
    },
}

#[derive(Deserialize)]
pub struct Lift {
    name: Option<String>,
    kind: String,
    path: Vec<Point>,
    seconds: Option<f64>,
    joined: bool,
    down: bool,
    #[serde(default)]
    closed: bool,
    wait: Option<f64>,
}

impl Lift {
    fn ride(&self, metres: f64, bike_only: bool) -> f64 {
        if let Some(s) = self.seconds.filter(|&s| s > 0.0) {
            return s;
        }
        // Android's bike add-on only assigns speeds to lifts that carry bikes.
        let speed = match self.kind.as_str() {
            "gondola" => 5.5,
            "cable_car" => 8.0,
            "mixed_lift" => 5.0,
            "funicular" => 6.0,
            "drag_lift" | "t-bar" | "j-bar" | "platter" if !bike_only => 2.8,
            "rope_tow" if !bike_only => 2.0,
            "magic_carpet" if !bike_only => 0.6,
            _ => 4.0,
        };
        metres / speed
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Way {
    name: String,
    path: Vec<Point>,
    #[serde(default)]
    heights: Vec<f64>,
    grade: Option<usize>,
    difficulty: usize,
    two_way: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Plan {
    lifts: Vec<Lift>,
    ways: Vec<Way>,
    kmh: f64,
    // Only mountain bikes have a climbing rate.
    climb: Option<f64>,
    limit: usize,
    no_lift_down: bool,
    #[serde(default)]
    from: Point,
    #[serde(default)]
    to: Point,
    #[serde(default)]
    starts: Vec<Point>,
    // Android has always joined unnamed tracks and suppressed sub-metre walks.
    #[serde(default)]
    android: bool,
}

#[derive(Serialize)]
struct Route {
    s: f64,
    m: f64,
    up: f64,
    down: f64,
    hardest: i32,
    legs: Vec<Leg>,
}

#[derive(Serialize)]
struct Leg {
    f: Option<usize>,
    s: f64,
    m: f64,
    up: f64,
    down: f64,
    c: Vec<Point>,
}

impl Question {
    pub fn answer(&self) -> Value {
        match self {
            Self::Route(p) => json!(p.routes(false).pop()),
            Self::Options(p) => json!(p.routes(true)),
            Self::SkiStations(p) => {
                let times = p.ski(p.limit).times(p);
                let mut order: Vec<_> = (0..times.len()).filter(|&i| times[i].is_finite()).collect();
                order.sort_by(|&a, &b| times[a].total_cmp(&times[b]));
                let keep = stations(&p.starts, order, p.android);
                Value::Array(keep.into_iter().map(|i| json!({"i":i,"s":times[i]})).collect())
            }
            Self::BikeStations(tops) => json!(stations(tops, 0..tops.len(), false)),
            Self::Times(p) => json!(p.ski(p.limit).times(p)),
            Self::Reach(p) => json!(p.ski(p.limit).reach(p)),
            Self::Profile { way, android } => json!(way.profile(*android)),
            Self::SkiSpeed(samples) => json!(ski::speed(samples)),
            Self::Waits(q) => json!(q.minutes()),
            Self::Speed { level, up } => json!(bike::speed(level, up)),
            Self::Climb { kmh, up } => json!(bike::climb(*kmh, up)),
            &Self::Segment { m, dz, grade, kmh, climb } => json!(bike::seconds(m, dz, grade, kmh, climb)),
            &Self::Push { m, dz, climb } => json!(bike::push(m, dz, climb)),
        }
    }
}

// Multiple lifts can end at the same transit stop. Keep the first in the
// caller's order for bikes and the quickest reachable one for skiers.
fn stations(tops: &[Point], order: impl IntoIterator<Item = usize>, android: bool) -> Vec<usize> {
    let mut keep = vec![];
    for i in order {
        if !keep.iter().any(|&j| dist(tops[i], tops[j], android) < 100.0) {
            keep.push(i);
        }
    }
    keep
}

impl Plan {
    fn distance(&self, a: Point, b: Point) -> f64 {
        dist(a, b, self.android)
    }

    fn routes(&self, options: bool) -> Vec<Route> {
        // A ski difficulty changes the set of vertices one may walk to. Bike
        // alternatives share the graph and only restrict the edges they ride.
        let bike = self.climb.map(|climb| self.bike(climb));
        let mut routes: Vec<Route> = Vec::new();
        for limit in if options { 1..=5 } else { self.limit..=self.limit } {
            let ski;
            let g = match &bike {
                Some(g) => g,
                None => {
                    ski = self.ski(limit);
                    &ski
                }
            };
            if let Some(r) = self.route(g, limit) {
                if routes.last().is_none_or(|last| {
                    r.s < last.s - 60.0
                        && (if bike.is_some() { r.hardest > last.hardest } else { r.hardest != last.hardest })
                }) {
                    routes.push(r);
                }
            }
        }
        routes
    }

    fn same_leg(&self, a: Option<usize>, b: Option<usize>) -> bool {
        let (Some(a), Some(b)) = (a, b) else { return false };
        let n = self.lifts.len();
        if a < n && b < n {
            let (x, y) = (&self.lifts[a], &self.lifts[b]);
            return x.name.as_ref().is_some_and(|s| !s.is_empty()) && x.name == y.name && x.kind == y.kind;
        }
        if a < n || b < n {
            return false;
        }
        let (x, y) = (&self.ways[a - n], &self.ways[b - n]);
        (self.android || !x.name.is_empty()) && x.name == y.name && x.grade == y.grade
    }

    fn route(&self, g: &Graph, limit: usize) -> Option<Route> {
        let (s, path) = g.path(limit)?;
        let mut hardest = if self.android {
            -1
        } else if self.climb.is_some() {
            0
        } else {
            1
        };
        let mut legs: Vec<Leg> = Vec::new();
        let mut last = None;
        for (v, e) in path {
            let a = g.points[v];
            let b = g.points[e.to];
            let c = match e.f {
                Some(f) if f < self.lifts.len() && !e.exit => {
                    let mut line = self.lifts[f].path.clone();
                    if e.reverse {
                        line.reverse()
                    }
                    line
                }
                _ if e.exit || (self.android && a == b) => vec![b],
                _ => vec![a, b],
            };
            if let Some(f) = e.f.filter(|&f| f >= self.lifts.len()) {
                hardest = hardest.max(self.ways[f - self.lifts.len()].difficulty as i32);
            }
            let leg = Leg { f: e.f, s: e.s, m: e.m, up: e.dz.max(0.0), down: (-e.dz).max(0.0), c };
            if let Some(prev) = legs.last_mut().filter(|_| last == e.f || e.joined) {
                prev.join(leg)
            } else {
                legs.push(leg)
            }
            last = e.f;
        }
        let mut merged: Vec<Leg> = Vec::new();
        for leg in legs {
            if let Some(prev) = merged.last_mut().filter(|p| self.same_leg(p.f, leg.f)) {
                prev.join(leg)
            } else {
                merged.push(leg)
            }
        }
        if self.android {
            merged.retain(|l| l.f.is_some() || l.m >= 1.0)
        }
        if self.climb.is_some()
            && self.distance(self.from, self.to) > graph::REACH
            && !merged.iter().any(|l| l.f.is_some() && l.m > 0.0)
        {
            return None;
        }
        Some(Route {
            s,
            m: merged.iter().map(|l| l.m).sum(),
            up: merged.iter().map(|l| l.up).sum(),
            down: merged.iter().map(|l| l.down).sum(),
            hardest,
            legs: merged,
        })
    }
}

impl Leg {
    fn join(&mut self, next: Leg) {
        self.s += next.s;
        self.m += next.m;
        self.up += next.up;
        self.down += next.down;
        self.c.extend(next.c.into_iter().skip(1));
    }
}

#[cfg(test)]
mod tests;
