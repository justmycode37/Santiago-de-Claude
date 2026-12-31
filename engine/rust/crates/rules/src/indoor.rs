//! Indoor positioning in station-local metres. A session keeps its station graph,
//! particles, sensor history and random stream on this device until closed.
//! Hosts translate geographic coordinates at the boundary and own the sensors.
mod evidence;
mod model;
mod motion;
pub(crate) mod steps;
mod survey;

use model::{Graph, Model, Place, Position};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex, PoisonError};
pub(crate) use survey::Survey;

/// A parked station may be resumed only during the same short visit.
/// Timers reclaim resources, but suspension can delay a callback past this deadline.
pub(super) const RETENTION_MS: u32 = 600_000;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub(crate) enum Question {
    Open(Box<Open>),
    Close(u32),
    Retain { elapsed_ms: f64, same_station: bool, limit_ms: Option<f64> },
    Event(Box<Event>),
    Cloud { id: u32, max: Option<usize> },
    Guesses(u32),
    Snapshot(u32),
}

#[derive(Deserialize)]
pub(crate) struct Open {
    station: u64,
    day: String,
    #[serde(default)]
    options: Options,
}

#[derive(Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Options {
    particles: usize,
    seed: i64,
    step_length: f64,
    step_sigma: f64,
    heading_sigma: f64,
    stairs_step: Option<f64>,
    escalator_speed: f64,
    lift_speed: f64,
    lift_rate: f64,
    baro_sigma: f64,
    baro_outlier: f64,
    baro_jump: f64,
    gps_min_sigma: f64,
    gps_outlier: f64,
    resample_ess: f64,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            particles: 1500,
            seed: 0,
            step_length: 0.7,
            step_sigma: 0.12,
            heading_sigma: 30.,
            // One stair tread per step. Full strides reach a landing long before the walker does.
            stairs_step: Some(0.36),
            escalator_speed: 0.5,
            lift_speed: 1.,
            lift_rate: 0.08,
            baro_sigma: 0.7,
            baro_outlier: 0.05,
            baro_jump: 2.5,
            gps_min_sigma: 12.,
            gps_outlier: 0.15,
            resample_ess: 0.5,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Event {
    id: u32,
    kind: Kind,
    t: Option<f64>,
    x: Option<f64>,
    y: Option<f64>,
    li: Option<usize>,
    /// A level in the place of `li`.
    level: Option<f64>,
    levels: Option<Vec<usize>>,
    /// Anywhere on the platform that place is on.
    #[serde(default)]
    along: bool,
    r: Option<f64>,
    places: Option<Vec<Place>>,
    length: Option<f64>,
    heading: Option<f64>,
    heading_sigma: Option<f64>,
    stairs: Option<bool>,
    #[serde(rename = "hPa")]
    hpa: Option<f64>,
    z: Option<f64>,
    acc: Option<f64>,
    dir: Option<Direction>,
    candidates: Option<Vec<Candidate>>,
    strength: Option<f64>,
    dt: Option<f64>,
}

#[derive(Deserialize, Clone, Copy, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Start,
    Prior,
    Step,
    Tick,
    Pressure,
    Gps,
    Motion,
    Landmark,
    Gap,
    Estimate,
}

#[derive(Deserialize, Clone, Copy, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Direction {
    Up,
    Down,
}

#[derive(Deserialize)]
struct Candidate {
    x: f64,
    y: f64,
    li: Option<usize>,
    sigma: Option<f64>,
    w: Option<f64>,
}

// A station can have several independent views or replays. Release the registry
// lock before processing observations so different sessions can run concurrently.
const MAX_SESSIONS: usize = 32;
type Session = Arc<Mutex<Filter>>;

struct Sessions {
    next: u32,
    live: VecDeque<(u32, Session)>,
}
static SESSIONS: Mutex<Sessions> = Mutex::new(Sessions { next: 0, live: VecDeque::new() });

impl Sessions {
    fn insert(&mut self, filter: Filter) -> u32 {
        loop {
            self.next = self.next.wrapping_add(1).max(1);
            if !self.live.iter().any(|(id, _)| *id == self.next) {
                break;
            }
        }
        if self.live.len() >= MAX_SESSIONS {
            self.live.pop_front();
        }
        self.live.push_back((self.next, Arc::new(Mutex::new(filter))));
        self.next
    }

    fn remove(&mut self, id: u32) -> Option<Session> {
        let i = self.live.iter().position(|(key, _)| *key == id)?;
        self.live.remove(i).map(|(_, s)| s)
    }

    fn get(&mut self, id: u32) -> Option<Session> {
        let s = self.remove(id)?;
        self.live.push_back((id, s.clone()));
        Some(s)
    }
}

impl Question {
    pub(super) fn answer(self) -> Value {
        let sessions = || SESSIONS.lock().unwrap_or_else(PoisonError::into_inner);
        let apply = |id, run: &dyn Fn(&Filter) -> Value| {
            let Some(session) = sessions().get(id) else {
                return Value::Null;
            };
            let filter = session.lock().unwrap_or_else(PoisonError::into_inner);
            run(&filter)
        };
        match self {
            Self::Open(open) => {
                let Some(station) = crate::ways::get(open.station) else { return Value::Null };
                let graph = station.survey(&open.day).graph.clone();
                let Some(filter) = Filter::new(graph, open.options) else { return Value::Null };
                json!(sessions().insert(filter))
            }
            Self::Retain { elapsed_ms, same_station, limit_ms } => {
                let max = f64::from(RETENTION_MS);
                let limit = limit_ms.unwrap_or(max).min(max);
                json!(same_station && (0.0..limit).contains(&elapsed_ms))
            }
            Self::Close(id) => json!(sessions().remove(id).is_some()),
            Self::Event(event) => {
                let Some(session) = sessions().get(event.id) else {
                    return Value::Null;
                };
                let mut filter = session.lock().unwrap_or_else(PoisonError::into_inner);
                filter.process(*event)
            }
            Self::Cloud { id, max } => apply(id, &|f| f.cloud(max.unwrap_or(400))),
            Self::Guesses(id) => json!(guesses(id)),
            Self::Snapshot(id) => apply(id, &Filter::snapshot),
        }
    }
}

/// Where a session may have them: x, y, metres over the street, how likely. The walk on the station's ways asks for them here: so many numbers are slow as text.
pub(crate) fn guesses(id: u32) -> Vec<[f64; 4]> {
    let Some(session) = SESSIONS.lock().unwrap_or_else(PoisonError::into_inner).get(id) else { return vec![] };
    let f = session.lock().unwrap_or_else(PoisonError::into_inner);
    if !f.active {
        return vec![];
    }
    let place = |p: &Particle| {
        let at = f.model.at(p);
        [at.x, at.y, at.z, p.weight]
    };
    f.particles.iter().map(place).collect()
}

#[derive(Clone, Copy, Default)]
struct Particle {
    e: usize,
    s: f64,
    d: i8,
    stride: f64,
    bias: f64,
    offset: f64,
    riding: bool,
    weight: f64,
}

#[derive(Default)]
struct Barometer {
    z: Option<f64>,
    last_t: Option<f64>,
    hold_until: Option<f64>,
    history: Vec<(f64, f64)>,
}

struct Filter {
    model: Model,
    options: Options,
    random: motion::Random,
    particles: Vec<Particle>,
    baro: Barometer,
    still: f64,
    gps_miss: usize,
    last_gps: Option<f64>,
    likelihood: Option<(f64, f64)>,
    t: Option<f64>,
    last: Option<Position>,
    active: bool,
    ess: f64,
    evidence: Value,
}

impl Filter {
    fn new(graph: Graph, options: Options) -> Option<Self> {
        let model = Model::new(graph)?;
        let n = options.particles;
        if !(1..=20_000).contains(&n) {
            return None;
        }
        Some(Self {
            model,
            random: motion::Random::new(options.seed as u32),
            options,
            particles: vec![Particle { weight: 1. / n as f64, ..Particle::default() }; n],
            baro: Barometer::default(),
            still: 0.,
            gps_miss: 0,
            last_gps: None,
            likelihood: None,
            t: None,
            last: None,
            active: false,
            ess: n as f64,
            evidence: json!({}),
        })
    }

    fn process(&mut self, event: Event) -> Value {
        let t = event.t.or(self.t).unwrap_or_default();
        match event.kind {
            Kind::Start | Kind::Prior => self.initialise(event),
            Kind::Estimate => (),
            Kind::Gap => {
                if self.active {
                    let distance = event.dt.unwrap_or_default().clamp(0., 120.) * 1.2;
                    for p in &mut self.particles {
                        p.walk(&self.model, self.random.next() * distance, None, 60., &mut self.random);
                    }
                    self.t = Some(t);
                }
            }
            kind => {
                if !self.active && matches!(kind, Kind::Landmark | Kind::Motion) {
                    self.start(&[]);
                    self.estimate();
                }
                if !self.active {
                    if kind == Kind::Tick {
                        self.t = Some(t);
                    }
                    if kind == Kind::Gps {
                        self.gps(t, &event);
                    }
                } else {
                    if let Some(now) = event.t {
                        if let Some(prev) = self.t.filter(|&prev| now > prev) {
                            self.pass((now - prev).min(30.));
                        }
                        self.t = Some(self.t.map_or(now, |v| v.max(now)));
                    }
                    match kind {
                        Kind::Step => self.step(&event),
                        Kind::Motion => self.motion(event.dir),
                        Kind::Pressure => self.pressure(t, &event),
                        Kind::Gps => self.gps(t, &event),
                        Kind::Landmark => self.landmark(event),
                        _ => (),
                    }
                }
            }
        }
        self.estimate()
    }

    fn cloud(&self, max: usize) -> Value {
        if !self.active || max == 0 {
            return json!([]);
        }
        let n = self.particles.len();
        let stride = (n / max).max(1);
        Value::Array(
            self.particles
                .iter()
                .step_by(stride)
                .map(|p| {
                    let at = self.model.at(p);
                    json!([at.x, at.y, at.li, p.weight * n as f64])
                })
                .collect(),
        )
    }

    fn snapshot(&self) -> Value {
        let p = &self.particles;
        json!({
            "e":p.iter().map(|v|v.e).collect::<Vec<_>>(),
            "s":p.iter().map(|v|v.s).collect::<Vec<_>>(),
            "d":p.iter().map(|v|v.d).collect::<Vec<_>>(),
            "k":p.iter().map(|v|v.stride).collect::<Vec<_>>(),
            "hb":p.iter().map(|v|v.bias).collect::<Vec<_>>(),
            "bo":p.iter().map(|v|v.offset).collect::<Vec<_>>(),
            "ride":p.iter().map(|v|u8::from(v.riding)).collect::<Vec<_>>(),
            "w":p.iter().map(|v|v.weight).collect::<Vec<_>>()
        })
    }

    fn estimate(&mut self) -> Value {
        if !self.active {
            return json!({"state":"unknown","confident":false,"initialised":false,"knowsHeight":false,"ess":self.ess,"t":self.t});
        }
        let mut by_level = vec![[0.; 4]; self.model.levels.len()];
        for p in &self.particles {
            let at = self.model.at(p);
            let row = &mut by_level[at.li];
            row[0] += p.weight;
            row[1] += at.x * p.weight;
            row[2] += at.y * p.weight;
            row[3] += (at.x * at.x + at.y * at.y) * p.weight;
        }
        let mut li = 0;
        let mut probs = json!({});
        for (j, row) in by_level.iter().enumerate() {
            if row[0] > by_level[li][0] {
                li = j;
            }
            if row[0] > 0.005 {
                probs[self.model.levels[j][0].to_string()] = json!((row[0] * 1000.).round() / 1000.);
            }
        }
        let [prob, sx, sy, squares] = by_level[li];
        let (x, y) = (sx / prob, sy / prob);
        let sigma = (squares / prob - x * x - y * y).max(0.).sqrt();
        let [level, z, _] = self.model.levels[li];
        let snap = self.model.near(x, y, Some(li), 40.).first().map(|&(e, s)| self.model.position(e, s));
        let at = Position { x: snap.map_or(x, |p| p.x), y: snap.map_or(y, |p| p.y), z, li };
        self.last = Some(at);
        json!({
            "state":"tracking","x":at.x,"y":at.y,"li":li,"level":level,"levelProb":prob,
            "levelProbs":probs,"sigma":sigma,"confident":prob>0.8 && sigma<15.,"z":z,
            "t":self.t,"evidence":self.evidence,"initialised":true,"knowsHeight":self.baro.last_t.is_some(),"ess":self.ess
        })
    }
}

#[cfg(test)]
mod tests;
