//! On-device trail matching. Carry only the hypotheses of this walk between fixes.
//! Distances along a trail are in km, GPS errors and heights in m, times in ms.
//! At a crossing keep both directions on each pass until one leads by SURE.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

// longitude, latitude, cumulative km
type Point = [f64; 3];
const END: f64 = 0.05;
const SAME: f64 = 0.15;
const SURE: f64 = 3.;
const UNSEEN: f64 = 90_000.;

#[derive(Deserialize, Serialize, Clone, Copy)]
struct Fix {
    ll: [f64; 2],
    acc: f64,
    t: f64, // elapsed milliseconds
}

#[derive(Deserialize, Serialize, Clone, Copy)]
struct Place {
    km: f64,
    dir: i8,
    cost: f64,
}

impl Place {
    fn left(self, total: f64) -> f64 {
        if self.dir > 0 {
            total - self.km
        } else {
            self.km
        }
    }
    fn same(self, other: Self, total: f64) -> bool {
        (self.left(total) - other.left(total)).abs() < SAME
            && (self.dir == other.dir || (self.km - other.km).abs() >= SAME)
    }
}

#[derive(Deserialize, Serialize)]
struct Walk {
    places: Vec<Place>,
    dir: i8,
    at: Fix,
    seen: f64,
    on: f64,
    off: Option<f64>,
    unseen: f64,
}

fn best(places: &[Place], dir: i8) -> Option<Place> {
    places.iter().filter(|p| dir == 0 || p.dir == dir).min_by(|a, b| a.cost.total_cmp(&b.cost)).copied()
}

fn xy(a: &[f64], b: &[f64]) -> (f64, f64) {
    ((a[0] - b[0]) * 111_195. * b[1].to_radians().cos(), (a[1] - b[1]) * 111_195.)
}
fn distance(a: &[f64], b: &[f64]) -> f64 {
    let (x, y) = xy(a, b);
    x.hypot(y)
}

fn point(line: &[Point], km: f64) -> [f64; 2] {
    let i = line.partition_point(|p| p[2] < km).clamp(1, line.len() - 1);
    let (a, b) = (line[i - 1], line[i]);
    let t = ((km - a[2]) / (b[2] - a[2]).max(f64::EPSILON)).clamp(0., 1.);
    [a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])]
}

// Adjacent parts of a GPX file meet at the same walked km, even kilometres apart on the map.
// Either side is a possible place to have left the trail.
fn away(line: &[Point], km: f64, fix: Fix) -> f64 {
    let i = line.partition_point(|p| p[2] < km - 1e-9);
    line[i..]
        .iter()
        .take_while(|p| p[2] <= km + 1e-9)
        .map(|p| distance(p, &fix.ll))
        .fold(distance(&point(line, km), &fix.ll), f64::min)
}

// One minimum per pass, including a second pass just across a hairpin.
fn nearby(line: &[Point], fix: Fix, total: f64) -> Vec<(f64, f64)> {
    let tol = (fix.acc + 25.).max(40.);
    let mut found: Vec<(f64, f64)> = vec![];
    let mut peak = f64::INFINITY;
    for pair in line.windows(2) {
        let (a, b) = (pair[0], pair[1]);
        if b[2] - a[2] <= 1e-9 {
            peak = f64::INFINITY;
            continue;
        }
        let (x, y) = xy(&a, &fix.ll);
        let (u, v) = xy(&b, &fix.ll);
        let (dx, dy) = (u - x, v - y);
        peak = peak.max(x.hypot(y));
        let t = (-(x * dx + y * dy) / (dx * dx + dy * dy).max(f64::EPSILON)).clamp(0., 1.);
        let d = (x + dx * t).hypot(y + dy * t);
        if d > tol {
            peak = f64::INFINITY;
            continue;
        }
        let km = a[2] + t * (b[2] - a[2]);
        match found.last_mut() {
            Some(last) if peak <= tol && peak - last.1.max(d) <= 1. => {
                if d >= last.1 {
                    continue;
                }
                *last = (km, d);
            }
            _ => found.push((km, d)),
        }
        peak = d;
    }
    if distance(&line[0], &line[line.len() - 1]) < 100. {
        let start = found.iter().position(|p| p.0 < END);
        let end = found.iter().position(|p| total - p.0 < END);
        match (start, end) {
            (Some(i), None) => found.push((total, found[i].1)),
            (None, Some(i)) => found.insert(0, (0., found[i].1)),
            (Some(i), Some(j)) => {
                let d = found[i].1.min(found[j].1);
                found[i].1 = d;
                found[j].1 = d;
            }
            _ => {}
        }
    }
    found
}

fn follow(line: &[Point], total: f64, mut old: Option<Walk>, fix: Fix) -> Option<Walk> {
    if !(0.0..=60.0).contains(&fix.acc) || old.as_ref().is_some_and(|w| fix.t <= w.seen) {
        return old;
    }
    let gap = old.as_ref().map_or(0., |w| fix.t - w.seen);
    if let Some(w) = &mut old {
        if w.off.is_none() && gap <= UNSEEN && distance(&w.at.ll, &fix.ll) < fix.acc.min(30.) {
            w.seen = fix.t;
            w.on = fix.t;
            return old;
        }
    }
    let found = nearby(line, fix, total);
    if found.is_empty() {
        let w = old.as_mut()?;
        w.off = Some(away(line, best(&w.places, 0)?.km, fix));
        w.seen = fix.t;
        if gap > UNSEEN {
            w.unseen += gap;
        }
        return old;
    }
    let start = found.iter().any(|p| p.0 < END);
    let circuit = start
        && !(0..50).all(|i| {
            let s = total * f64::from(i) / 100.;
            distance(&point(line, s), &point(line, total - s)) < 40.
        });
    let reach = 0.03
        + fix.acc / 1000.
        + old.as_ref().map_or(0., |w| {
            0.0025 * (w.unseen + gap) / 1000. + if w.off.is_some() { distance(&w.at.ll, &fix.ll) / 500. } else { 0. }
        });
    let weight = old.as_ref().map_or(1., |w| ((fix.t - w.at.t) / 10_000.).min(1.));
    let mut places = vec![];
    for (km, d) in found {
        for dir in [1, -1] {
            let back = dir < 0 && total - km < 2. * END;
            let mut cost: f64 = if dir > 0 || (back && !start) {
                0.
            } else if km < END {
                4.
            } else {
                2.
            };
            if start && km >= END && !(back && circuit) {
                cost += 5.;
            }
            if let Some(w) = &old {
                cost += 8.;
                for p in &w.places {
                    let moved = km - p.km;
                    cost = cost.min(
                        p.cost
                            + if dir == p.dir || p.left(total) < END { 0. } else { 6. }
                            + (-moved * f64::from(dir)).max(0.) / (fix.acc / 1000.).max(0.02)
                            + (moved.abs() - reach).max(0.) / 0.05,
                    );
                }
            }
            cost += weight * ((d / fix.acc.max(10.)).powi(2) / 2.).min(2.);
            places.push(Place { km, dir, cost });
        }
    }
    let top = best(&places, 0)?;
    for p in &mut places {
        p.cost -= top.cost;
    }
    places.retain(|p| p.cost < 16.);
    let score = |dir| best(&places, dir).map_or(16., |p| p.cost);
    let lead = score(-1) - score(1);
    let was = old.as_ref().filter(|w| w.dir != 0).and_then(|w| best(&w.places, w.dir));
    let pair = was.and_then(|p| Some((p, best(&places, p.dir)?)));
    let turned = pair.is_some_and(|(a, b)| a.left(total) < 2. * END && b.left(total) >= 2. * END);
    let switching = old.as_ref().is_some_and(|w| f64::from(w.dir) * lead < 0.);
    let dir = if lead.abs() >= if switching && !turned { 2. * SURE } else { SURE } {
        if lead > 0. {
            1
        } else {
            -1
        }
    } else if let Some((p, _)) = pair.filter(|(a, b)| !turned && (a.km - b.km).abs() < SAME) {
        p.dir
    } else if places.iter().all(|p| p.cost >= SURE || p.same(top, total)) {
        top.dir
    } else {
        0
    };
    Some(Walk { places, dir, at: fix, seen: fix.t, on: fix.t, off: None, unseen: 0. })
}

#[derive(Deserialize)]
pub(super) struct Question {
    line: Vec<Point>,
    gap: f64,            // unlocated gaps only
    length: Option<f64>, // original distance when the parts were thinned separately
    fix: Option<Fix>,
    // Replay the phone's recent fixes on opening. An empty list refreshes the clock/profile alone.
    recent: Option<Vec<Fix>>,
    state: Option<Walk>,
    now: f64,
    heights: Vec<[f64; 2]>, // walked km, metres (jumps between known parts already removed)
    speed: f64,
}

fn remaining(profile: &[[f64; 2]], p: Place, km: f64, speed: f64) -> Option<Value> {
    if profile.len() < 2 || speed <= 0. {
        return None;
    }
    let i = profile.partition_point(|a| a[0] < p.km).clamp(1, profile.len() - 1);
    let (a, b) = (profile[i - 1], profile[i]);
    let height = a[1] + (b[1] - a[1]) * ((p.km - a[0]) / (b[0] - a[0]).max(f64::EPSILON)).clamp(0., 1.);
    let mut here = height;
    let (mut up, mut down) = (0., 0.);
    let mut add = |h: f64| {
        let d = h - here;
        if d.abs() >= 3. {
            up += d.max(0.);
            down += (-d).max(0.);
            here = h;
        }
    };
    if p.dir > 0 {
        for h in &profile[i..] {
            add(h[1]);
        }
    } else {
        for h in profile[..i].iter().rev() {
            add(h[1]);
        }
    }
    let flat = km * 15.;
    let steep = (up.round() / 300. + down.round() / 500.) * 60.;
    let minutes = (flat.max(steep) + flat.min(steep) / 2.).round() * 4.7 / speed;
    Some(json!({"height":height,"up":up.round(),"down":down.round(),"minutes":minutes}))
}

impl Question {
    pub(super) fn answer(self) -> Value {
        let total = self.line.last().map_or(0., |p| p[2]);
        if self.line.len() < 2 || total <= 0. || !(0.0..=total * 0.05).contains(&self.gap) {
            return Value::Null;
        }
        let missing = self.fix.is_none() && self.recent.is_none();
        let mut state = self.state;
        for fix in self.recent.unwrap_or_default() {
            state = follow(&self.line, total, state, fix);
        }
        if let Some(fix) = self.fix.filter(|f| self.now - f.t <= UNSEEN) {
            state = follow(&self.line, total, state, fix);
        }
        let Some(w) = state else {
            return Value::Null;
        };
        let away = w.off.unwrap_or(0.);
        let mut result = json!({"state":w});
        if away > 1000. {
            return result;
        }
        if missing || self.now - w.seen > UNSEEN {
            result["waiting"] = json!(true);
            return result;
        }
        let lost = away > 300. || w.unseen > 0.;
        result["off"] = json!(lost || (away > 0. && w.seen - w.on >= 20_000.));
        if lost {
            return result;
        }
        let Some(p) = best(&w.places, w.dir).filter(|_| w.dir != 0) else {
            return result;
        };
        if w.places.iter().any(|q| q.cost < SURE && (q.km - p.km).abs() >= SAME && !q.same(p, total)) {
            return result;
        }
        let length = self.length.unwrap_or(total - self.gap);
        let left = p.left(total) * length / total;
        result["progress"] = json!({"fraction":p.km/total, "reverse":p.dir<0, "arrived":p.left(total)<END,
            "left":left, "gone":length-left, "climb":remaining(&self.heights,p,left,self.speed)});
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn step(state: Value, x: f64, y: f64, t: i32) -> Value {
        let q: Question = serde_json::from_value(json!({
            "line":[[0,0,0],[0.009,0,1],[0.018,0,2]],"gap":0,
            "heights":[[0,100],[1,300],[2,200]], "speed":4.7,
            "state":state["state"], "fix":{"ll":[x,y],"acc":8,"t":t}, "now":t
        }))
        .unwrap();
        q.answer()
    }

    #[test]
    fn replay_a_split_track_then_refresh_without_a_new_fix() {
        // Two km between parts. Each part climbs 100 m, the jump in between is already removed.
        let mut q = json!({
            "line":[[0,0,0],[0.009,0,1],[0.027,0,1],[0.036,0,2]],"gap":0,"length":1.96,
            "heights":[[0,500],[1,600],[1,600],[2,700]],"speed":2.35,"now":500000,
            "fix":{"ll":[0.018,0],"acc":5,"t":500000}
        });
        let read = |q: &Value| serde_json::from_value::<Question>(q.clone()).unwrap().answer();
        assert!(read(&q).is_null(), "the gap is not a match");
        q["recent"] = json!([{"ll":[0.,0],"acc":5,"t":0},{"ll":[0.0045,0],"acc":5,"t":200000}]);
        q["fix"] = json!({"ll":[0.027,0],"acc":5,"t":500000});
        let at_gap = read(&q);
        let p = &at_gap["progress"];
        assert_eq!(p["left"], 0.98);
        assert_eq!(p["gone"], 0.98);
        assert_eq!(p["climb"]["up"], 100.);
        assert_eq!(p["climb"]["minutes"], 54.);
        q["state"] = at_gap["state"].clone();
        q["recent"] = json!([]);
        q["fix"] = Value::Null;
        assert_eq!(read(&q)["progress"], *p);
        q["now"] = json!(525000);
        q["fix"] = json!({"ll":[0.026,0],"acc":5,"t":525000});
        let beside = read(&q);
        assert_eq!(beside["off"], true);
        assert_eq!(beside["progress"], *p, "near the second part");
        q["fix"] = Value::Null;
        q["now"] = json!(591000);
        assert_eq!(read(&q)["waiting"], true);
    }

    #[test]
    fn reverse_from_midway_counts_only_the_slope_ahead() {
        let start = step(Value::Null, 0.009, 0., 1000);
        assert!(start["progress"].is_null());
        let moving = step(start, 0.0045, 0., 201000);
        let p = &moving["progress"];
        assert_eq!(p["reverse"], true);
        assert!((p["left"].as_f64().unwrap() - 0.5).abs() < 0.001);
        assert_eq!(p["climb"]["down"], 100.);
        assert_eq!(p["climb"]["up"], 0.);
        assert_eq!(step(moving, 0., 0., 401000)["progress"]["arrived"], true);
    }

    #[test]
    fn short_detour_keeps_progress_but_a_long_one_hides_it() {
        let start = step(Value::Null, 0., 0., 1000);
        let beside = step(start, 0., 0.001, 25000);
        assert_eq!(beside["off"], true);
        assert_eq!(beside["progress"]["left"], 2.);
        let away = step(beside, 0., 0.004, 26000);
        assert_eq!(away["off"], true);
        assert!(away["progress"].is_null());
        assert_eq!(step(away, 0., 0., 27000)["off"], false);
    }

    #[test]
    fn a_return_along_the_same_path_starts_with_the_whole_walk_ahead() {
        let mut q = json!({"line":[[0,0,0],[0.009,0,1],[0,0,2]],"gap":0,"heights":[],"speed":4.7,
            "fix":{"ll":[0,0],"acc":5,"t":1000},"now":1000});
        for (i, x) in [0., 0.0045, 0.009, 0.0045, 0.].iter().enumerate() {
            q["fix"]["ll"][0] = json!(x);
            q["now"] = json!(1000 + i * 200000);
            q["fix"]["t"] = q["now"].clone();
            let answer = serde_json::from_value::<Question>(q.clone()).unwrap().answer();
            q["state"] = answer["state"].clone();
            let p = &answer["progress"];
            assert!((p["left"].as_f64().unwrap() - (2. - i as f64 / 2.)).abs() < 0.001);
            assert_eq!(p["arrived"], i == 4);
        }
    }

    #[test]
    fn no_stale_or_coarse_fix_or_large_gpx_gap() {
        let mut input = json!({"line":[[0,0,0],[0.009,0,1]],"gap":0,"heights":[],"speed":4.7,
            "fix":{"ll":[0,0],"acc":61,"t":0},"now":0});
        let read = |v: &Value| serde_json::from_value::<Question>(v.clone()).unwrap().answer();
        assert!(read(&input).is_null());
        input["fix"]["acc"] = json!(5);
        let first = read(&input);
        assert_eq!(first["progress"]["left"], 1.);
        assert!(first["progress"]["climb"].is_null());
        input["state"] = first["state"].clone();
        input["now"] = json!(91000);
        assert_eq!(read(&input)["waiting"], true);
        input["gap"] = json!(0.051);
        assert!(read(&input).is_null());
    }
}
