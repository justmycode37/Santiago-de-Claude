//! One value per sensor source. The caller holds the opaque state in memory
//! and drops it on reset. Only Walk (day, seconds, metres) goes to storage.
use crate::geo::{bearing, between, dist_m, norm, xy, Place};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize, Serialize)]
pub(super) struct Fix {
    pub ll: Place,
    pub t: f64, // milliseconds
    pub acc: f64,
    pub speed: Option<f64>, // m/s
    pub course: Option<f64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Need {
    pub within_ms: f64,
    pub max_acc: f64,
    pub min_m: f64,
    pub course_min_v: f64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    Filter {
        state: Option<String>,
        fix: Fix,
    },
    Speed(Vec<Fix>),
    Course {
        fixes: Vec<Fix>,
        need: Need,
    },
    Measure {
        state: Option<String>,
        fix: Option<Fix>,
    },
    Record {
        walks: Vec<Walk>,
        day: i64,
        stretch: Stretch,
    },
    Usual {
        walks: Vec<Walk>,
        #[serde(default)]
        dev: bool,
    },
    Preset {
        stops: Vec<f64>,
        kmh: f64,
        current: Option<usize>,
    },
    Limits {},
}

const MAX_SECONDS: f64 = 180.;
const NEED_SECONDS: f64 = 480.;
const NEED_WALKS: usize = 3;
const KEEP: usize = 40;

impl Question {
    pub(super) fn answer(self) -> Result<Value, serde_json::Error> {
        Ok(match self {
            Self::Filter { state, fix } => {
                let mut filter: Filter = state.as_deref().map(serde_json::from_str).transpose()?.unwrap_or_default();
                let estimate = filter.update(fix);
                json!({"state":serde_json::to_string(&filter)?, "estimate":estimate})
            }
            Self::Speed(fixes) => json!(speed(&fixes)),
            Self::Course { fixes, need } => json!(course(fixes.into_iter(), need)),
            Self::Measure { state, fix } => {
                let mut meter: Meter = state.as_deref().map(serde_json::from_str).transpose()?.unwrap_or_default();
                let stretch = if let Some(f) = fix { meter.update(f) } else { meter.finish() };
                json!({"state":if fix.is_some() {Some(serde_json::to_string(&meter)?)} else {None}, "stretch":stretch})
            }
            Self::Record { mut walks, day, stretch } => {
                walks.push(Walk { d: day, s: stretch.s.round(), m: stretch.m.round() });
                walks.retain(|w| w.valid() && w.d > day.saturating_sub(60) && w.d <= day);
                json!(&walks[walks.len().saturating_sub(KEEP)..])
            }
            Self::Usual { walks, dev } => json!(usual(walks, dev)),
            Self::Preset { stops, kmh, current } => json!(preset(&stops, kmh, current)),
            Self::Limits {} => json!({"maxSeconds":MAX_SECONDS,"needSeconds":NEED_SECONDS,"needWalks":NEED_WALKS}),
        })
    }
}

/// Fit a line in local metres and subtract the apparent speed due to noise.
/// With too few points, skip near-simultaneous readings from other providers.
fn speed(fixes: &[Fix]) -> Option<f64> {
    let (z, previous) = fixes.split_last()?;
    if let Some(v) = z.speed.filter(|&v| v >= 0.) {
        return Some(v);
    }
    let a = fixes[0];
    if fixes.len() >= 4 && z.t - a.t >= 3000. {
        let n = fixes.len() as f64;
        let seconds = |f: &Fix| (f.t - a.t) / 1000.;
        let mean = fixes.iter().map(seconds).sum::<f64>() / n;
        let (mut ss, mut east, mut north, mut acc) = (0., 0., 0., 0.);
        for f in fixes {
            let dt = seconds(f) - mean;
            let (x, y) = xy(f.ll, a.ll);
            ss += dt * dt;
            east += dt * x;
            north += dt * y;
            acc += f.acc;
        }
        return Some((east.hypot(north) / ss - 0.8 * acc / n / ss.sqrt()).max(0.));
    }
    let a = previous.iter().rev().find(|a| z.t - a.t >= 1000.)?;
    Some((dist_m(a.ll, z.ll) - a.acc - z.acc).max(0.) * 1000. / (z.t - a.t))
}

#[derive(Serialize, Clone, Copy)]
pub(super) struct Course {
    pub deg: f64,
    pub spread: f64,
    pub at: f64,
}

pub(super) fn course(mut fixes: impl DoubleEndedIterator<Item = Fix>, need: Need) -> Option<Course> {
    let z = fixes.next_back()?;
    if let Some(c) = z.course.filter(|&c| c >= 0. && z.speed.is_some_and(|v| v >= need.course_min_v)) {
        return Some(Course { deg: norm(c), spread: 25., at: z.t });
    }
    if z.acc > need.max_acc {
        return None;
    }
    for f in fixes.rev().take_while(|f| z.t - f.t <= need.within_ms) {
        let d = dist_m(f.ll, z.ll);
        let noise = f.acc + z.acc;
        if f.t < z.t && f.acc <= need.max_acc && d >= noise.max(need.min_m) {
            let spread = noise.atan2(d).to_degrees().clamp(12., 45.);
            return Some(Course { deg: bearing(f.ll, z.ll), spread, at: z.t });
        }
    }
    None
}

#[derive(Clone, Default, Deserialize, Serialize)]
pub(super) struct Filter {
    last: Option<Fix>,
    anchor: Option<(f64, f64)>,
    velocity: f64,
    recent: Vec<Fix>,
    outliers: Vec<Fix>,
}

/// Where a fix leaves them. `taken`: it counts. `raw`: just as the phone gave it.
#[derive(Serialize)]
pub(super) struct Estimate {
    pub ll: Place,
    pub t: f64,
    pub acc: f64,
    pub taken: bool,
    raw: bool,
}

impl Filter {
    pub(super) fn update(&mut self, mut f: Fix) -> Estimate {
        f.acc = f.acc.max(1.);
        let mut estimate = f;
        let mut raw = true;
        if let Some(p) = self.last.filter(|p| (0.0..=30_000.0).contains(&(f.t - p.t))) {
            if f.acc > 20. {
                let drift = 3. + 2. * self.velocity;
                let prior = p.acc.hypot(drift * (f.t - p.t) / 1000.);
                if dist_m(p.ll, f.ll) > 3. * prior.hypot(f.acc) + 30. {
                    self.outliers.retain(|a| a.t < f.t && dist_m(a.ll, f.ll) <= a.acc + f.acc + 30.);
                    self.outliers.push(f);
                    let first = self.outliers[0];
                    let agreed =
                        self.outliers.len() >= 3 || (f.t - first.t >= 2000. && first.acc <= 150. && f.acc <= 150.);
                    if !agreed {
                        return Estimate { ll: p.ll, t: p.t, acc: p.acc, taken: false, raw: false };
                    }
                } else {
                    let w = prior.powi(2) / (prior.powi(2) + f.acc.powi(2));
                    let anchored = self.anchor.map_or(f64::INFINITY, |(t, acc)| acc + drift * (f.t - t) / 1000.);
                    estimate.ll = between(p.ll, f.ll, w);
                    estimate.acc = (w.sqrt() * f.acc).max((0.6 * f.acc).min(anchored)).max(8.);
                    raw = false;
                }
            }
        } else {
            *self = Self::default();
        }
        if raw {
            self.anchor = (f.acc <= 20.).then_some((f.t, f.acc));
        }
        self.outliers.clear();
        self.last = Some(estimate);
        self.recent.retain(|a| a.t > f.t - 12_000. && a.t < f.t);
        self.recent.push(f);
        // Bound memory even for a source delivering fixes at an unusual rate.
        self.recent.drain(..self.recent.len().saturating_sub(128));
        if let Some(v) = speed(&self.recent) {
            self.velocity = (self.velocity + v.min(70.)) * 0.5;
        }
        Estimate { ll: estimate.ll, t: estimate.t, acc: estimate.acc, taken: true, raw }
    }
}

#[derive(Deserialize, Serialize)]
pub(super) struct Stretch {
    s: f64,
    m: f64,
}

#[derive(Deserialize, Serialize)]
struct Bout {
    a: Place,
    b: Place,
    stretch: Stretch,
}

#[derive(Default, Deserialize, Serialize)]
struct Meter {
    start: Option<Fix>,
    sum: f64,
    count: u32,
    bout: Option<Bout>,
    riding: bool,
}

impl Meter {
    fn finish(&mut self) -> Option<Stretch> {
        let Bout { a, b, stretch } = self.bout.take()?;
        (stretch.s >= 45. && stretch.m >= 50. && dist_m(a, b) >= stretch.m * 0.5).then_some(stretch)
    }

    fn update(&mut self, f: Fix) -> Option<Stretch> {
        if !(0.0..=25.0).contains(&f.acc) {
            self.start = None;
            return self.finish();
        }
        let Some(a) = self.start.filter(|a| (0.0..=45_000.0).contains(&(f.t - a.t))) else {
            let done = self.finish();
            *self = Self { start: Some(f), ..Self::default() };
            return done;
        };
        if let Some(v) = f.speed.filter(|&v| v >= 0.) {
            self.sum += v;
            self.count = self.count.saturating_add(1);
        }
        let dt = (f.t - a.t) / 1000.;
        if dt < 12. {
            return None;
        }
        let v = if self.count >= 3 { self.sum / f64::from(self.count) } else { dist_m(a.ll, f.ll) / dt };
        (self.start, self.sum, self.count) = (Some(f), 0., 0);
        if v > 2.3 {
            // A vehicle may crawl before picking up speed. Discard the whole bout.
            self.bout = None;
            self.riding = true;
            return None;
        }
        if v < 0.5 {
            self.riding = false;
            return self.finish();
        }
        if self.riding {
            return None;
        }
        let bout = self.bout.get_or_insert(Bout { a: a.ll, b: f.ll, stretch: Stretch { s: 0., m: 0. } });
        bout.b = f.ll;
        bout.stretch.s += dt;
        bout.stretch.m += dt * v;
        if bout.stretch.s >= MAX_SECONDS {
            self.finish()
        } else {
            None
        }
    }
}

#[derive(Deserialize, Serialize)]
pub(super) struct Walk {
    d: i64,
    s: f64,
    m: f64,
}

impl Walk {
    fn valid(&self) -> bool {
        self.s > 0. && self.m > 0.
    }
    fn kmh(&self) -> f64 {
        self.m / self.s * 3.6
    }
}

fn usual(mut walks: Vec<Walk>, dev: bool) -> Option<f64> {
    walks.retain(Walk::valid);
    let total = walks.iter().map(|w| w.s).sum::<f64>();
    if !dev && (total < NEED_SECONDS || walks.len() < NEED_WALKS) {
        return None;
    }
    walks.sort_by(|a, b| a.kmh().total_cmp(&b.kmh()));
    let mut seen = 0.;
    walks
        .into_iter()
        .find(|w| {
            seen += w.s;
            seen >= total / 2.
        })
        .map(|w| w.kmh())
}

pub(super) fn preset(stops: &[f64], kmh: f64, current: Option<usize>) -> usize {
    let Some(last) = stops.len().checked_sub(1) else { return 0 };
    let Some(current) = current else {
        let distance = |i: usize| (stops[i] - kmh).abs();
        return (0..=last).min_by(|&a, &b| distance(a).total_cmp(&distance(b))).unwrap_or(0);
    };
    // Hysteresis prevents an automatic adjustment oscillating near the midpoint.
    let mut i = current.min(last);
    while i < last && kmh > (stops[i] + stops[i + 1]) / 2. + 0.15 {
        i += 1;
    }
    while i > 0 && kmh < (stops[i] + stops[i - 1]) / 2. - 0.15 {
        i -= 1;
    }
    i
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(q: Value) -> Value {
        let response: Value = serde_json::from_str(&crate::answer(&json!({"motion":q}).to_string())).unwrap();
        assert!(response["wrong"].is_null(), "{response}");
        response["is"].clone()
    }

    fn fix(north: f64, ms: i32, accuracy: i32) -> Value {
        json!({"ll":[47.0 + (north / 6371000.).to_degrees(), 8.0],"t":ms,"acc":accuracy})
    }

    #[test]
    fn speed_ignores_a_second_provider_reporting_ten_ms_earlier() {
        let a = fix(0., 0, 1);
        let b = fix(60., 1990, 1);
        let c = fix(12., 2000, 1);
        assert!(ask(json!({"speed":[b,c]})).is_null());
        let speed = ask(json!({"speed":[a,b,c]})).as_f64().unwrap();
        assert!((speed - 5.).abs() < 0.001);
    }

    #[test]
    fn direction_needs_movement_or_a_reliable_sensor() {
        let need = json!({"withinMs":5000,"maxAcc":20,"minM":10,"courseMinV":2});
        let direction = |fixes: Value| ask(json!({"course":{"fixes":fixes,"need":need}}));
        let mut z = fix(20., 6000, 2);
        z["course"] = json!(379);
        z["speed"] = json!(1);
        assert!(direction(json!([fix(0., 0, 2), z])).is_null());
        assert_eq!(direction(json!([fix(0., 3000, 2), z]))["deg"], 0.);
        z["speed"] = json!(3);
        assert_eq!(direction(json!([z]))["deg"], 19.);
    }

    #[test]
    fn outliers_require_corroboration_and_clock_discontinuities_reset_history() {
        let mut state = Value::Null;
        let mut update = |f: Value| {
            let result = ask(json!({"filter":{"state":state,"fix":f}}));
            state = result["state"].clone();
            result["estimate"].clone()
        };
        assert_eq!(update(fix(0., 0, 5))["raw"], true);
        for t in [1000, 1000, 2000] {
            assert_eq!(update(fix(2000., t, 60))["taken"], false);
        }
        assert_eq!(update(fix(2000., 3000, 60))["taken"], true);
        assert_eq!(update(fix(0., 40000, 200))["raw"], true);
        assert_eq!(update(fix(2000., 0, 200))["raw"], true);
        assert!(crate::answer(&json!({"motion":{"filter":{"state":"broken","fix":fix(0.,0,1)}}}).to_string())
            .contains("wrong"));
    }

    #[test]
    fn only_summary_data_survives_a_walk_and_a_ride_discards_the_bout() {
        let mut state = Value::Null;
        for i in 0..=4 {
            let reply = ask(json!({"measure":{"state":state,"fix":fix(18.*i as f64,i*12000,5)}}));
            state = reply["state"].clone();
            assert!(reply["stretch"].is_null());
        }
        let ride = ask(json!({"measure":{"state":state,"fix":fix(200.,60000,5)}}));
        assert!(ride["stretch"].is_null());
        assert!(ask(json!({"measure":{"state":ride["state"]}}))["stretch"].is_null());
        let end = ask(json!({"measure":{"state":state}}));
        assert!(end["state"].is_null());
        let records = ask(json!({"record":{"walks":[],"day":10,"stretch":end["stretch"]}}));
        assert_eq!(records, json!([{"d":10,"s":48.0,"m":72.0}]));
    }

    #[test]
    fn recent_walks_are_bounded_and_weighted_by_duration() {
        let record = |walks: Value| ask(json!({"record":{"walks":walks,"day":80,"stretch":{"s":60,"m":60}}}));
        let walk = |d| json!({"d":d,"s":60,"m":60});
        assert_eq!(record(json!([walk(20), walk(21), walk(81)])).as_array().unwrap().len(), 2);
        assert_eq!(record(json!(vec![walk(80); 50])).as_array().unwrap().len(), KEEP);
        let usual = |walks: Value| ask(json!({"usual":{"walks":walks}}));
        let fast = json!({"d":80,"s":180,"m":270});
        assert!(usual(json!([fast, fast, walk(80)])).is_null());
        assert_eq!(usual(json!([fast, fast, walk(80), walk(80), walk(80)])), 5.4);
        let set = |kmh: f64| ask(json!({"preset":{"stops":[3,4,4.7,5.5,6.5],"kmh":kmh,"current":2}}));
        assert_eq!(set(5.2), 2);
        assert_eq!(set(5.3), 3);
    }
}
