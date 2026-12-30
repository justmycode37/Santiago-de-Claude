//! Display, placement and interpolation of public vehicles on a map.
pub(super) mod body;
mod contact;
mod interpolate;
pub(super) mod run;
mod traffic;
mod visibility;
use crate::geo::{dist_km, dist_m, Place};
use crate::own::motion::{way_share, HopMotion};
use serde::{Deserialize, Serialize};
use serde_json::Value;
#[derive(Deserialize)]
pub struct Phase {
    standing: bool,
    now: f64,
    arr: f64,
    onward: Option<f64>,
}
impl Phase {
    fn phase(&self) -> u8 {
        match self.onward {
            None => 0,
            Some(_) if !self.standing && self.now < self.arr => 0,
            Some(dep) if self.now >= dep => 2,
            Some(_) if self.standing => 0,
            _ => 1,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Reach(Vec<body::Reach>),
    Missed(visibility::Missed),
    Rank(visibility::Rank),
    Delay(visibility::Delay),
    Glide(interpolate::Glide),
    Advance(interpolate::Advance),
    Progress(interpolate::Progress),
    TripPoint(interpolate::TripPoint),
    Forecast(interpolate::Forecast),
    Viewport(visibility::Viewport),
    Repaint(visibility::Repaint),
    Seat(body::Seat),
    Adjust(body::Adjust),
    Deck(body::Deck),
    Camera(body::Camera),
    Phase(Vec<Phase>),
    Run(run::Query),
    Arrange(traffic::Arrangement),
    Meeting([contact::Track; 2]),
    Close(Vec<contact::Track>),
    Register(body::Register),
    Bodies(Vec<body::Request>),
    Points(Vec<body::Plan>),
    Inset(body::Plan),
    Rope([f64; 7]),
    Display(Vec<Frame>),
    Sample(Schedule),
    Fade(Vec<Fade>),
    Nearby { at: Place, known: bool, vehicles: Vec<Vehicle> },
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Missed(q) => crate::json(q.kept()),
            Self::Delay(q) => crate::json(q.ms()),
            Self::Advance(q) => q.update(),
            Self::Progress(q) => crate::json(q.at()),
            Self::Glide(q) => crate::json(q.next()),
            Self::TripPoint(q) => crate::json(q.at()),
            Self::Forecast(q) => crate::json(q.at()),
            Self::Rank(q) => crate::json(q.order()),
            Self::Viewport(q) => crate::json(q.sight()),
            Self::Repaint(q) => crate::json(q.due()),
            Self::Reach(rows) => crate::json(rows.iter().map(body::Reach::metres).collect::<Vec<_>>()),
            Self::Adjust(q) => q.answer(),
            Self::Deck(q) => q.answer(),
            Self::Camera(q) => crate::json(q.at()),
            Self::Seat(s) => crate::json(s.at()),
            Self::Run(q) => q.answer(),
            Self::Phase(rows) => crate::json(rows.iter().map(Phase::phase).collect::<Vec<_>>()),
            Self::Arrange(batch) => batch.answer(),
            Self::Meeting(rows) => contact::Track::meeting(rows),
            Self::Close(rows) => contact::Track::close(rows),
            Self::Register(line) => line.open(),
            Self::Bodies(rows) => crate::json(rows.iter().map(body::Request::body).collect::<Vec<_>>()),
            Self::Points(rows) => crate::json(rows.iter().map(body::Plan::point).collect::<Vec<_>>()),
            Self::Inset(plan) => crate::json(plan.inset()),
            Self::Rope([f, a, b, x, y, z, t]) => crate::json(body::rope(f, a, b, Some([x, y, z, t]))),
            Self::Nearby { at, known, vehicles } => nearby(at, known, &vehicles),
            Self::Display(rows) => crate::json(rows.iter().map(|row| row.step(true)).collect::<Vec<_>>()),
            Self::Sample(s) => crate::json([s.fraction(s.now), s.share(s.now), s.rate()]),
            Self::Fade(rows) => crate::json(rows.iter().map(Fade::step).collect::<Vec<_>>()),
        }
    }
}

#[derive(Deserialize)]
pub struct Vehicle {
    point: Option<Place>,
    from: Option<Place>,
    to: Option<Place>,
    onward: Option<Place>,
}

/// The nearest vehicles on a line and the one to follow. Prefer an approaching
/// vehicle only for a known location, never when looking at the map centre.
fn nearby(at: Place, known: bool, vehicles: &[Vehicle]) -> Value {
    #[derive(Serialize)]
    struct Near {
        index: usize,
        metres: f64,
    }
    let mut near: Vec<_> = vehicles
        .iter()
        .enumerate()
        .filter_map(|(index, v)| Some(Near { index, metres: dist_km(at, v.point.or(v.from)?) * 1000.0 }))
        .collect();
    near.sort_by(|a, b| a.metres.total_cmp(&b.metres));
    let coming = known
        .then(|| {
            near.iter().find(|n| {
                let v = &vehicles[n.index];
                let (Some(from), Some(mut to)) = (v.from, v.to) else { return false };
                if from == to {
                    to = v.onward.unwrap_or(to)
                }
                let left = dist_km(at, to);
                left < 2.0 && left + 0.02 < dist_km(at, from)
            })
        })
        .flatten();
    let pick = coming.or_else(|| near.first()).map(|n| n.index);
    serde_json::json!({"near":near,"pick":pick,"coming":coming.is_some()})
}

#[derive(Deserialize)]
pub struct Schedule {
    now: f64,
    dep: f64,
    arr: f64,
    /// Answer time and time fraction at that instant.
    anchor: Option<[f64; 2]>,
    motion: Option<HopMotion>,
    /// Optional handle to the speed profile of a surveyed train.
    run: Option<usize>,
}

impl Schedule {
    fn fraction(&self, t: f64) -> f64 {
        let duration = self.arr - self.dep;
        let [at, f] = self.anchor.unwrap_or([self.dep, 0.0]);
        if duration > 0.0 {
            (f + (t - at) / duration).clamp(0.0, 1.0)
        } else if self.anchor.is_some() {
            f.clamp(0.0, 1.0)
        } else {
            f64::from(t >= self.arr)
        }
    }

    fn share(&self, t: f64) -> f64 {
        if let Some(share) = self.run.and_then(|id| run::share(id, self.fraction(t))) {
            return share;
        }
        way_share(self.motion.filter(|m| m.cruise > 0.0), self.arr - self.dep, self.fraction(t))
    }

    fn rate(&self) -> f64 {
        (self.share(self.now + 1.0) - self.share(self.now)).max(0.0)
    }
}

#[derive(Deserialize)]
struct Hop {
    from: Place,
    to: Place,
    seq: i64,
    len: f64,
    duration: f64,
}

impl Hop {
    fn standing(&self) -> bool {
        self.from == self.to
    }

    fn same(&self, other: &Self, rail: bool) -> bool {
        let near = |a, b| a == b || rail && dist_m(a, b) < 1000.0;
        self.seq == other.seq
            && self.standing() == other.standing()
            && near(self.from, other.from)
            && near(self.to, other.to)
    }

    fn follows(&self, old: &Self, rail: bool) -> bool {
        self.from == old.to
            || rail
                && old.seq.checked_add(i64::from(!self.standing())) == Some(self.seq)
                && dist_m(old.to, self.from) < 1000.0
    }

    fn behind(&self, f: f64, old: &Self, was: f64, rail: bool) -> bool {
        if self.seq > 0 && old.seq > 0 {
            let progress = |h: &Self, x| h.seq as f64 - if h.standing() { 0.0 } else { 0.5 * (1.0 - x) };
            return progress(self, f) < progress(old, was) - 1e-9;
        }
        if self.same(old, rail) {
            return !self.standing() && f < was - 1e-9;
        }
        self.to == old.from && !(self.standing() && old.standing())
    }
}

#[derive(Deserialize)]
struct Previous {
    f: f64,
    speed: f64,
    /// Omitted if the renderer still has the very same hop.
    hop: Option<Hop>,
}

/// Start and end fractions of the whole way, and metres of path actually sent.
#[derive(Deserialize)]
struct Span(f64, f64, f64);

impl Span {
    fn left(&self, f: f64) -> f64 {
        if f < self.0 || self.2 <= 0.0 || self.1 <= self.0 {
            return 0.0;
        }
        if self.1 >= 1.0 {
            return f64::INFINITY;
        }
        (self.1 - f) * self.2 / (self.1 - self.0)
    }

    // TrackNet may lead a train onto another platform near either end, but
    // the two approaches never overlap on a short hop.
    fn approach(&self, len: f64, from: bool) -> f64 {
        let (a, b) = (self.0 * len, (1.0 - self.1) * len);
        let room = if a < 1200.0 && b < 1200.0 { len / 2.0 } else { (if from { a } else { b }) + (len - a - b) * 0.85 };
        room.min(1950.0)
    }
}

#[derive(Deserialize)]
struct Replacement {
    old: Span,
    new: Span,
    from: bool,
    to: bool,
    /// A new survey supersedes the old track even when the encoded path is identical.
    force: bool,
    /// Previous shown position and the replacement's measured way.
    alignment: Option<(Place, body::Plan)>,
}

impl Replacement {
    fn align(&self, f: f64) -> f64 {
        let Some((was, plan)) = &self.alignment else { return f };
        let Span(a, b, x) = self.old;
        let Span(c, d, y) = self.new;
        if x <= 0. || y <= 0. || b <= a || d <= c {
            return f;
        }
        let k = x * (d - c) / (y * (b - a));
        if (k - 1.).abs() <= 1e-6 {
            return f;
        }
        let mut p = plan.clone();
        let mut best = (f, f64::INFINITY);
        for value in [f, f * k, 1. - (1. - f) * k] {
            p.f = value.clamp(0., 1.);
            let off = dist_m(p.point(), *was);
            if off < best.1 {
                best = (p.f, off)
            }
        }
        best.0
    }

    fn keep(&self, f: f64, len: f64) -> bool {
        if self.force || self.old.left(f) <= 400.0 || (f >= 1.0 && self.new.1 >= 1.0) {
            return false;
        }
        if !self.from && !self.to {
            return true;
        }
        let clear = |from| self.old.approach(len, from).max(self.new.approach(len, from)) + 200.0;
        (self.new.0 > self.old.0 && (f - self.new.0) * len <= 400.0)
            || (self.new.1 < self.old.1 && self.new.left(f) <= 400.0)
            || (self.from && f * len <= clear(true))
            || (self.to && (1.0 - f) * len <= clear(false))
    }
}

#[derive(Deserialize)]
pub struct Frame {
    hop: Hop,
    time: Schedule,
    dt: f64,
    rail: bool,
    snap: bool,
    previous: Option<Previous>,
    replacement: Option<Replacement>,
}

#[derive(Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
enum Source {
    Answer,
    Previous,
    Kept,
    Adjacent,
}

#[derive(Serialize)]
#[serde(rename_all = "lowercase")]
enum Rear {
    None,
    Keep,
    Arrival,
}

#[derive(Serialize)]
struct Step {
    source: Source,
    rear: Rear,
    f: f64,
    speed: f64,
    moving: bool,
    /// Test the distance from the previous picture at this share, on a
    /// platform change or a large jump. Most pictures need no second pass.
    check: Option<f64>,
    jump: bool,
}

impl Frame {
    fn step(&self, leaps: bool) -> Step {
        let v = &self.hop;
        let target = if v.standing() { 0.0 } else { self.time.share(self.time.now) };
        let mut rate = if v.standing() { 0.0 } else { self.time.rate() };
        let mut goal = target;
        let mut from = 0.0;
        let mut speed = 0.0;
        let mut source = Source::Answer;
        let mut jump = self.snap || self.previous.is_none();
        let mut through = false;
        let mut len = v.len;
        let mut rec = v;
        let mut rear = Rear::None;
        let mut check_track = false;
        if let Some(s) = &self.previous {
            let old = s.hop.as_ref().unwrap_or(v);
            let same = old.same(v, self.rail);
            if !self.snap {
                from = s.f;
                speed = s.speed;
                if same {
                    if let Some(path) = &self.replacement {
                        if path.keep(s.f, len) {
                            source = if self.rail && (path.from || path.to) { Source::Adjacent } else { Source::Kept };
                            if !self.time.motion.is_some_and(|m| m.len_m > 0.0) {
                                len = old.len
                            }
                        } else if self.rail {
                            from = path.align(from);
                        }
                    }
                } else if !old.standing()
                    && s.f < 1.0
                    && (if !v.standing() {
                        v.follows(old, self.rail)
                    } else if v.seq > 0 && old.seq > 0 {
                        old.seq == v.seq
                    } else {
                        old.to == v.to
                    })
                {
                    // Finish the old hop before starting the next, even across a late answer.
                    source = Source::Previous;
                    goal = 1.0;
                    rate = 0.0;
                    through = !v.standing();
                } else if !v.standing() && (old.standing() || s.f >= 1.0) && v.follows(old, self.rail) {
                    from = 0.0;
                } else if v.standing() && !old.standing() && old.follows(v, self.rail) {
                    source = Source::Previous;
                    goal = s.f;
                    rate = 0.0;
                } else if !(v.standing() && !old.standing() && s.f >= 1.0 && old.seq == v.seq) {
                    jump = true;
                }
                if source != Source::Previous && v.behind(goal, old, if same { from } else { s.f }, self.rail) {
                    source = Source::Previous;
                    (from, goal, rate, jump) = (s.f, s.f, 0.0, false);
                }
                if source == Source::Previous {
                    rec = old;
                    len = old.len;
                }
            }
            rear = if source == Source::Previous || same {
                Rear::Keep
            } else if !rec.follows(old, self.rail) {
                Rear::None
            } else if old.standing() {
                Rear::Keep
            } else {
                Rear::Arrival
            };
            check_track = self.rail
                && (rec.standing()
                    || old.standing() != rec.standing()
                    || source == Source::Answer && (self.replacement.is_some() || !same));
        }

        let dt = self.dt.clamp(0.0, 1.0);
        let mut f = 0.0;
        let mut moving = false;
        if rec.standing() {
            speed = 0.0;
        } else {
            let (at, r) = (from * len, rate * len);
            let err = goal * len - at;
            let pace = len / rec.duration.max(len / 25.0).max(1.0);
            if jump || leaps && err > 60.0 * r.max(pace) {
                jump = true;
                (f, speed) = (goal, r);
                moving = !self.snap && f < 1.0 && (speed > 0.005 || self.time.arr > self.time.now);
            } else {
                // Close small gaps in three seconds, braking into the stop.
                let mut cap = (2.0 * r.max(pace)).max(1.0);
                if self.rail {
                    cap = cap.min(r.max(55.6))
                }
                let want =
                    (r + err / 3.0).max((2.4 * err.max(0.0)).sqrt()).min(cap).min((2.4 * (len - at).max(0.0)).sqrt());
                speed = (speed + (want - speed).clamp(-2.0 * dt, 2.0 * dt)).max(0.0);
                let m = at + speed * dt;
                if m >= len - 0.02 {
                    (f, speed) = (1.0, 0.0)
                } else {
                    f = (m / len).clamp(0.0, 1.0)
                }
                moving = through || f < 1.0 && (speed > 0.005 || want > 0.005 || rate > 0.0);
            }
        }
        let check = if self.previous.is_none() || self.snap {
            None
        } else if jump {
            (self.dt < 2.0).then_some(f)
        } else {
            check_track.then_some(if rec.standing() { f } else { from })
        };
        Step { source, rear, f, speed, moving, check, jump }
    }
}

#[derive(Deserialize)]
pub struct Fade {
    was: Place,
    at: Place,
    jump: bool,
    change: Option<f64>,
    /// The previous track without an onward hop. Keep moving along it until invisible.
    stay: Frame,
}

#[derive(Serialize)]
struct Transition {
    change: Option<f64>,
    switch: bool,
    pan: bool,
    stay: Option<[f64; 2]>,
}

impl Fade {
    fn step(&self) -> Transition {
        let dt = self.stay.dt.clamp(0.0, 1.0);
        let off = dist_m(self.was, self.at);
        let mut c = self.change.unwrap_or(0.0);
        if off <= if self.jump { 25.0 } else { 2.0 } {
            c = c.max(0.6 - c) + dt;
            return Transition { change: (c < 0.6).then_some(c), switch: false, pan: false, stay: None };
        }
        c = c.min(0.6 - c);
        if self.change.is_some() {
            c += dt
        }
        if c >= 0.3 {
            return Transition { change: Some(0.3), switch: true, pan: off <= 300.0, stay: None };
        }
        let stay = match &self.stay.previous {
            Some(p) if self.stay.hop.standing() || p.f >= 1.0 => [p.f, 0.0],
            _ => {
                let step = self.stay.step(false);
                [step.f, step.speed]
            }
        };
        Transition { change: Some(c), switch: false, pan: false, stay: Some(stay) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn ask(request: Value) -> Value {
        let response = crate::answer(&json!({"vehicle-map": request}).to_string());
        let value: Value = serde_json::from_str(&response).unwrap();
        assert!(value.get("wrong").is_none(), "{response}");
        value["is"].clone()
    }

    #[test]
    fn schedule_uses_the_observation_or_the_timetable_and_never_extrapolates() {
        let sample =
            |now, dep, arr, anchor: Value| ask(json!({"sample": { "now":now, "dep":dep, "arr":arr, "anchor":anchor }}));
        assert_eq!(sample(115, 0, 100, json!([90, 0.25]))[0], 0.5);
        assert_eq!(sample(10, 10, 10, Value::Null)[1], 1.0);
        assert_eq!(sample(9, 10, 10, Value::Null)[1], 0.0);
        assert_eq!(sample(100, 10, 10, json!([2, 0.6]))[1], 0.6);
        assert_eq!(sample(300, 10, 100, Value::Null), json!([1.0, 1.0, 0.0]));
        let measured = ask(json!({"sample":[1,0,10,null,[1,1,2,16],null]}));
        assert_eq!(measured, json!([0.1, 0.03125, 0.09375]));
        let restored = ask(json!({"run":{"restore":[[0,1],[0,1],[1,1]]}}));
        let survey = ask(json!({"sample":{"now":1,"dep":0,"arr":4,"run":restored["id"]}}));
        assert_eq!(survey, json!([0.25, 0.25, 0.25]));
        ask(json!({"run":{"close":restored["id"]}}));
    }

    #[test]
    fn nearest_uses_onward_only_for_a_stopped_vehicle_and_preserves_ties() {
        let vehicles = json!([
            [null, null, null, null],
            [null, [47, 7.001], [47, 7.004], null],
            [null, [47, 7.001], [47, 7.0009], null],
            [null, [47, 7.01], [47, 7.01], [47, 7.002]],
            [[47, 7], [47, 7.1], [47, 7.08], null]
        ]);
        let rank = |known| ask(json!({"nearby":{"at":[47,7],"known":known,"vehicles":vehicles}}));
        let at = rank(true);
        assert_eq!(at["pick"], 3);
        assert_eq!(at["coming"], true);
        assert_eq!(at["near"][1]["index"], 1);
        assert_eq!(at["near"][2]["index"], 2);
        assert_eq!(rank(false)["pick"], 4);
    }

    fn row(now: f64) -> Value {
        json!({"hop":{"from":[47,7],"to":[47,7.01],"seq":2,"len":1000,"duration":100},
               "time":{"now":now,"dep":0,"arr":100},"dt":0.5,"rail":false,"snap":false})
    }

    #[test]
    fn compact_android_rows_and_named_rows_can_mix_without_sharing_state() {
        let mut late = row(10.0);
        late["previous"] = json!({"f":0.5,"speed":10});
        let mut reduced = late.clone();
        reduced["snap"] = json!(true);
        let compact = json!([
            [[47, 7], [47, 7.01], 2, 1000, 100],
            [10, 0, 100, null, null, null],
            0.5,
            false,
            false,
            [0.5, 10, null],
            null
        ]);
        let out = ask(json!({"display":[late,compact,reduced,row(50.0)]}));
        assert_eq!(out[0], out[1]);
        assert_eq!(out[0]["source"], "previous");
        assert_eq!(out[0]["speed"], 9.0);
        assert_eq!(out[0]["f"], 0.5045);
        assert_eq!(out[2]["f"], 0.1);
        assert_eq!(out[2]["moving"], false);
        assert_eq!(out[3]["f"], 0.5);
        assert_eq!(out[3]["source"], "answer");
    }

    #[test]
    fn finish_the_arrival_before_turning_and_keep_the_incoming_track() {
        let mut next = row(2.0);
        next["previous"] = json!({"hop":[[47,6.99],[47,7],1,1000,100],"f":0.999,"speed":6});
        let into = ask(json!({"display":[next]}));
        assert_eq!(into[0]["source"], "previous");
        assert_eq!(into[0]["f"], 1.0);
        assert_eq!(into[0]["speed"], 0.0);
        assert_eq!(into[0]["moving"], true);
        next["previous"]["f"] = json!(1.0);
        next["previous"]["speed"] = json!(0.0);
        let away = ask(json!({"display":[next]}));
        assert_eq!(away[0]["rear"], "arrival");
        assert_eq!(away[0]["speed"], 1.0);
        assert_eq!(away[0]["f"], 0.0005);
    }

    #[test]
    fn another_platform_is_the_same_hop_but_only_change_before_the_approach() {
        let mut train = row(80.0);
        train["rail"] = json!(true);
        train["hop"]["len"] = json!(10000);
        train["previous"] = json!({"hop":[[47,7],[47,7.0101],2,10000,100],"f":0.79,"speed":10});
        train["replacement"] = json!([[0, 1, 10000], [0, 1, 10000], false, true, false, null]);
        let mut early = train.clone();
        early["previous"]["f"] = json!(0.76);
        let mut clipped = early.clone();
        clipped["replacement"][1] = json!([0.3, 0.78, 4800]);
        let out = ask(json!({"display":[train,early,clipped]}));
        assert_eq!(out[0]["source"], "adjacent");
        assert_eq!(out[1]["source"], "answer");
        assert_eq!(out[2]["source"], "adjacent");
        assert_eq!(out[1]["check"], 0.76);
    }

    #[test]
    fn a_long_jump_fades_out_before_switching_and_does_not_drag_the_camera() {
        let mut r = row(95.0);
        r["previous"] = json!({"f":0.1,"speed":8});
        let step = ask(json!({"display":[r]}));
        assert_eq!(step[0]["check"], 0.95);
        let fade = |change: Value| json!({"was":[47,7],"at":[47,7.01],"jump":true,"change":change,"stay":r});
        let out = ask(json!({"fade":[fade(Value::Null),fade(json!(0.2))]}));
        assert_eq!(out[0]["change"], 0.0);
        assert!(out[0]["stay"][0].as_f64().unwrap() < 0.11);
        assert_eq!(out[1]["switch"], true);
        assert_eq!(out[1]["pan"], false);
        r["dt"] = json!(9);
        assert!(ask(json!({"display":[r]}))[0]["check"].is_null());
    }
    fn way(points: [[f64; 2]; 2]) -> Value {
        let r = ask(json!({"register":{"points":points}}));
        json!({"id":r[0],"start":0.,"end":1.})
    }

    #[test]
    fn phase_and_station_geometry_are_continuous_at_departure() {
        let row = |now| json!({"now":now,"arr":110,"standing":false,"onward":115});
        assert_eq!(ask(json!({"phase":[row(109),row(110),row(115)]})), json!([0, 1, 2]));
        let north = way([[46., 7.], [46.01, 7.]]);
        let east = way([[46.01, 7.], [46.01, 7.02]]);
        let mut plan = json!({"mode":1,"from":[46.01,7.],"to":[46.01,7.],"behind":north,"ahead":east,
            "len":41.,"parts":[20.,20.],"gap":1.});
        let sample = |plan: &Value| ask(json!({"bodies":[{"plan":plan}]}))[0].clone();
        let dwell = sample(&plan);
        assert_eq!(dwell["middle"], json!([46.01, 7.]));
        assert!(dwell["joints"][0][1].as_f64().unwrap() > 7.);
        assert!(dwell["joints"][2][0].as_f64().unwrap() < 46.01);
        plan["mode"] = json!(2);
        plan["raw"] = json!(true);
        plan["startMark"] = json!([46.01001, 7.]);
        plan["endMark"] = plan["startMark"].clone();
        let arrived = sample(&plan);
        plan["to"] = json!([46.01, 7.02]);
        plan["way"] = east;
        plan["ahead"] = Value::Null;
        plan["endMark"] = Value::Null;
        plan["wayLen"] = json!(1500.);
        let leaving = sample(&plan);
        assert_eq!(arrived["middle"], leaving["middle"]);
        assert!((leaving["joints"][0][0].as_f64().unwrap() - 46.01001).abs() < 1e-8);
    }

    #[test]
    fn clipped_lines_buffers_and_rope_loops_use_measured_distances() {
        let mut w = way([[46., 7.], [46.01, 7.]]);
        w["start"] = json!(0.25);
        w["end"] = json!(0.75);
        let mut p = json!({"mode":1,"from":[46.,7.],"to":[46.01,7.],"way":w,"len":40.,"f":0.8});
        p["parts"] = json!([10., 10., 10., 10.]);
        let b = |p: &Value| ask(json!({"bodies":[{"plan":p,"cut":[10.,20.]}]}))[0].clone();
        assert_eq!(b(&p)["middle"], p["to"]);
        assert_eq!(b(&p)["seen"], json!([1, 3]));
        p["way"]["start"] = json!(0.);
        p["way"]["end"] = json!(1.);
        p["way"]["after"] = json!(0.);
        p["f"] = json!(1.);
        assert!(b(&p)["middle"][0].as_f64().unwrap() < 46.00985);
        assert_eq!(ask(json!({"rope":[0.5,0.,1.,0.,1000.,550.,1000.]})), 0.55);
    }

    #[test]
    fn three_trams_queue_in_departure_order_and_respect_levels() {
        let back = way([[46., 6.99], [46., 7.]]);
        let next = way([[46., 7.], [46., 7.01]]);
        let tram = |id: &str, dep| {
            json!({"id":id,"dep":dep,"speed":0.,"width":2.3,"at":[46.,7.],
            "plan":{"mode":2,"from":[46.,7.],"to":[46.,7.],"behind":back,"ahead":next,"len":40.,"parts":[20.,20.]}})
        };
        let mut batch = json!({"clock":0.,"items":[tram("a",30),tram("b",60),tram("c",90)],"clearance":2.,"draw":true});
        let arrange = |q: &Value| ask(json!({"arrange":q}));
        let placed = arrange(&batch);
        for i in 0..3 {
            assert!((placed["rows"][i]["back"].as_f64().unwrap() - 42. * i as f64).abs() < 0.2, "{placed}");
        }
        batch["items"].as_array_mut().unwrap().pop();
        batch["check"] = json!(true);
        assert_eq!(arrange(&batch)["checks"][0][0]["i"], 0);
        batch["levels"] = json!([[{"under":false,"sea":410.},{"under":false,"sea":420.}]]);
        assert_eq!(arrange(&batch)["rows"][1]["back"], 0.);
        batch["check"] = json!(false);
        batch["items"][1]["own"] = json!(true);
        let own = arrange(&batch);
        assert_eq!(own["rows"][1]["back"], 0.);
        assert!(own["rows"][0]["back"].as_f64().unwrap() > 41.);
    }

    #[test]
    fn grace_order_and_viewport_are_stable_across_refreshes() {
        assert_eq!(
            ask(json!({"missed":{"limit":2,"present":["a"],"previous":[
                {"id":"a","missed":0},{"id":"b","missed":1},{"id":"c","missed":2},
                {"id":"d","missed":1,"remaining":0},{"id":null,"missed":0}
            ]}})),
            json!([[1, 2]])
        );
        let candidate = |id: &str, north: f64, retained: bool| json!({"id":id,"at":[north,7.],"retained":retained});
        assert_eq!(
            ask(json!({"rank":{"limit":3,"at":[46.,7.],"selected":"z","journey":["j"],"rows":[
                candidate("a",46.,false),candidate("b",46.,true),candidate("j",46.02,false),
                candidate("z",48.,false),candidate("b",46.,true)
            ]}})),
            json!([3, 2, 1])
        );
        assert_eq!(
            ask(json!({"rank":{"limit":3,"at":[46.,7.],"rows":[
                {"at":[46.02,7.]},{"at":[48.,7.],"priority":true},{"at":[46.,7.]},
                {"at":[46.1,7.],"priority":true}
            ]}})),
            json!([1, 3, 2])
        );
        assert_eq!(
            ask(json!({"viewport":{"bounds":[46.,7.,46.01,7.01],"rows":[
                [[46.,7.],0,false],[[46.012,7.],0,false],[[46.012,7.],100,false],
                [[46.2,7.],0,false],[[46.2,7.],0,true]
            ]}})),
            json!([2, 1, 2, 0, 2])
        );
    }

    #[test]
    fn replacement_projects_equal_distance_from_either_end() {
        let path = way([[46., 7.], [46.02, 7.]]);
        let alignment = |lat: f64| {
            let model: Replacement = serde_json::from_value(json!({"old":[0,1,1000],"new":[0,1,2000],"force":true,
                "from":true,"to":true,"alignment":[[lat,7.],{"way":path}]}))
            .unwrap();
            model.align(0.5)
        };
        assert_eq!(alignment(46.005), 0.25);
        assert_eq!(alignment(46.01), 0.5);
        assert_eq!(alignment(46.015), 0.75);
    }
    #[test]
    fn flat_mesh_hinges_preserve_the_native_projection() {
        let points = [[46., 7.], [46.01, 7.], [46.01, 7.01]];
        let raw = ask(json!({"register":{"points":points,"raw":true}}));
        let length = 111195. * 0.01 * (1. + 46.01_f64.to_radians().cos());
        assert!((raw[2].as_f64().unwrap() - length).abs() < 1e-7);
        let p = json!({"raw":true,"mode":1,"from":points[0],"to":points[2],"way":{"start":0,"end":1,"id":raw[0]},
            "f":0.5,"len":51.,"gap":1.,"parts":[25.,25.]});
        let body = ask(json!({"bodies":[{"plan":p}]}))[0].clone();
        assert_eq!(body["trim"], json!([[0., 0.5], [0.5, 0.]]));
        assert_eq!(body["anchor"], body["joints"][1]);
        let lat = 46. + length / 2. / 111195.;
        assert!((body["anchor"][0].as_f64().unwrap() - lat).abs() < 1e-12);
        let mut farther = body["joints"][0][0].as_f64().unwrap();
        for point in body["joints"].as_array().unwrap() {
            assert!(point[0].as_f64().unwrap() <= farther);
            farther = point[0].as_f64().unwrap()
        }
    }

    #[test]
    fn a_stopped_train_keeps_the_central_joint_on_the_incoming_track() {
        let stop = [46.94799, 7.43817];
        let incoming = way([[46.944, 7.439], stop]);
        let outgoing = way([[46.94799, 7.43819], [46.951, 7.437]]);
        let plan = json!({"mode":1,"raw":true,"from":stop,"to":stop,"behind":incoming,"ahead":outgoing,
            "parts":vec![25.;12],"gap":0.9,"len":309.9});
        let body = ask(json!({"bodies":[{"plan":plan}]}))[0].clone();
        assert_eq!(body["joints"][6], json!(stop));
        assert_eq!(body["anchor"], json!(stop));
        assert!(body["joints"][5][0].as_f64().unwrap() > stop[0]);
    }

    #[test]
    fn a_car_overhanging_a_measured_track_continues_at_its_distance_scale() {
        let line = ask(json!({"register":{"points":[[46.,7.],[46.01,7.]],"cum":[0.,1.]}}));
        let plan = json!({"mode":1,"raw":true,"from":[46.,7.],"to":[46.01,7.],"way":{"id":line[0],"start":0.,"end":1.},
            "parts":[20.],"len":20.,"f":1.});
        let body = ask(json!({"bodies":[{"plan":plan}]}))[0].clone();
        assert!((body["joints"][0][0].as_f64().unwrap() - 46.0101).abs() < 1e-12);
    }

    #[test]
    fn cable_and_bridge_samples_adjust_the_car_and_camera_together() {
        let row = json!({"cars":[[[46.,7.],[46.001,7.]]],"rope":[{"at":[46.0005,7.001],"direction":[1.,0.],"len":10.,"share":1.}]});
        let held = ask(json!({"adjust":row}));
        let camera = ask(
            json!({"camera":{"at":[46.0005,7.],"toward":[46.001,7.],"right":1.,"rope":[46.0005,7.001],"share":1.}}),
        );
        assert_eq!(held["centre"], camera);
        let deck = ask(json!({"adjust":{"cars":row["cars"],"pull":[[2.,2.]]}}));
        assert!(deck["cars"][0][0][1].as_f64().unwrap() > 7.);
        assert!(deck["cars"][0][1][1].as_f64().unwrap() > 7.);
    }

    #[test]
    fn between_stops_progress_and_follow_share_the_same_clock() {
        let out = ask(json!({"advance":{"state":2,"now":125,"f":0.,"dep":100,"arr":200,"next":2}}));
        assert_eq!(out["stepped"], true);
        assert_eq!(out["frac"], 0.25);
        let time = json!({"now":125,"dep":100,"arr":200});
        assert_eq!(
            ask(json!({"progress":{"state":3,"from":[3,1.],"to":[6,21.],"time":time}})),
            json!({"km":6.,"from":3,"to":6})
        );
        assert_eq!(
            ask(json!({"forecast":{"shown":[0.25,10.],"len":1000,"ahead":5,"standing":false,"time":time}})),
            json!([false, 0.3])
        );
        assert_eq!(ask(json!({"glide":{"shown":0.8,"target":0.1,"rate":0.01,"dt":0.1}})), 0.8);
        assert_eq!(
            ask(json!({"tripPoint":{"state":3,"from":[46.,7.],"to":[47.,7.],"f":0.25,"path":[]}})),
            json!([46.25, 7.])
        );
    }
}
