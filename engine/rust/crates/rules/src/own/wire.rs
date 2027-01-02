//! Typed tracker events. Only the caller's handle survives a call on the host.
use super::hop::Hop;
use super::motion::Mode;
use super::plan::*;
use super::ride::{Entry, Out, Ride};
use super::times::Time;
use super::way::{Way, ANYWHERE};
use super::*;
use crate::formation::fleet as makes;
use crate::vehicle_map::answer::{Vehicle, Vehicles};
use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use prost::Message;
use serde::Serialize;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Action {
    Prepare(Prepare),
    Select(Select),
    Track(Box<Track>),
    Geometry(Geometry),
    Nearby(Nearby),
    Around(Around),
    /// The hops of `rides` on the surveyed tracks the map draws them on: for `track`, which then measures along those.
    Lay(Lay),
    /// A piece that `geometry` gave back, as the shared fleet is told of it. Null where it was laid on nothing.
    Ridden(Box<Hop>),
}
#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent":schema_for!(Action),"actions":{
        "prepare":schema_for!(Prepared),"select":schema_for!(Option<usize>),
        "track":schema_for!(Reply),"geometry":schema_for!(Sample),"nearby":schema_for!(Vec<usize>),"around":schema_for!(Vec<Near>),
        "lay":schema_for!(Option<Vec<Hop>>),"ridden":schema_for!(Value)
    }})
}
impl Action {
    pub fn answer(self) -> Result<Value, String> {
        Ok(match self {
            Self::Prepare(q) => json!(q.build()),
            Self::Select(q) => json!(q.index()),
            Self::Track(q) => {
                if matches!(q.op, Op::Forget) {
                    SESSIONS.end(q.tracker);
                    return Ok(Value::Null);
                }
                let session = SESSIONS.get(q.tracker);
                let mut s = lock(&session);
                json!(s.update(*q)?)
            }
            Self::Geometry(q) => {
                let session = SESSIONS.get(q.tracker);
                let mut s = lock(&session);
                json!(s.sample(q))
            }
            Self::Lay(q) => json!(crate::railway::lay(q)),
            Self::Ridden(hop) => json!(crate::railway::ridden(&hop)),
            Self::Nearby(q) => {
                let session = SESSIONS.get(q.tracker);
                let s = lock(&session);
                json!(q
                    .vehicles
                    .iter()
                    .enumerate()
                    .filter(|(_, v)| s.tracker.looks_at(&v.id, v.from, v.to, q.record))
                    .map(|(i, _)| i)
                    .collect::<Vec<_>>())
            }
            Self::Around(q) => {
                let session = SESSIONS.get(q.tracker);
                let s = lock(&session);
                json!(q.near(&s.tracker).ok_or("unreadable vehicles")?)
            }
        })
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Nearby {
    tracker: u32,
    vehicles: Vec<Bounds>,
    #[serde(default)]
    record: bool,
}
/// An answer with the vehicles of a place, while no map asks for them: those that may be the one they are in, on the ways they were sent with.
/// Each has the name of its line, by which trams halt.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Around {
    tracker: u32,
    /// A `VehiclesResponse`, in base64.
    answer: String,
    /// All of them, for a recording.
    #[serde(default)]
    record: bool,
}
impl Around {
    fn near(&self, tracker: &Tracker) -> Option<Vec<Near>> {
        let all = Vehicles::decode(&*BASE64.decode(&self.answer).ok()?).ok()?.vehicles;
        let near = all.iter().filter_map(|v| {
            let v = Vehicle::decode(&**v).ok()?;
            let (id, hop, line) = (v.id()?, v.hop(|_| None)?, v.line().named());
            let length = line.runs(makes::here(), v.at(), &id).length();
            let is_near = tracker.looks_at(&id, hop.from, hop.to, self.record);
            is_near.then(|| v.near(id, Hop { name: Some(line.name), ..hop }, length))
        });
        Some(near.collect())
    }
}
/// The numbers are those of the survey, as `load` of `railway` gave them. `linked`: the hops follow each other, as those
/// of a planned ride do. `berths`: the session of `assign`, where that is another one.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Lay {
    pub id: u32,
    pub session: u32,
    pub berths: Option<u32>,
    pub platforms: Option<u32>,
    pub rides: Vec<Trip>,
    #[serde(default)]
    pub linked: bool,
}
/// Also as `[id, hop]`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Trip {
    pub id: String,
    pub hop: Hop,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Bounds {
    id: String,
    from: Place,
    to: Place,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Op {
    Plan,
    Know,
    Fix,
    Step,
    // What the phone feels (`felt`), where its system counts no steps: they are counted here.
    Motion,
    Walks,
    Status,
    Show,
    // As `show`, and what the map is told of it (`drawn`).
    Draw,
    Times,
    Reset,
    Forget,
    Clock,
    Said,
    Attach,
    Steady,
    Sense,
    // Drive a known vehicle directly for ride simulations.
    Begin,
    Advance,
    Leave,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Shown {
    pub id: String,
    pub seq: i64,
    pub share: f64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize)]
pub struct Stand {
    pub stop: f64,
    pub at: f64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Begin {
    id: String,
    length: f64,
    place: f64,
    seat: Option<f64>,
    body: Option<f64>,
    dot: Option<f64>,
    east: f64,
    north: f64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Track {
    tracker: u32,
    op: Op,
    /// The engine's clock now, as the last answer has it (s).
    engine: f64,
    /// The device's clock now (s). Fixes and steps are told of with the time it had when they were measured, also long after that.
    /// None: `engine` is a moment on the tracker's own clock already (`Op::Clock`, a recording), and so are the times of fixes and steps.
    device: Option<f64>,
    plan: Option<Plan>,
    near: Option<Vec<Near>>,
    /// The same as a map says it (`vehicles.near`).
    known: Option<String>,
    fix: Option<Seen>,
    dot: Option<Place>,
    shown: Option<Vec<Shown>>,
    /// Only of a recording: where the middle of the one they are in halted as it was drawn then. Else that follows from its way.
    stands: Option<Vec<Stand>>,
    probe: Option<bool>,
    /// Of `draw`: the map did not take what it was told last, and needs all of it.
    anew: Option<bool>,
    steps: Option<u32>,
    felt: Option<Vec<Felt>>,
    up: Option<f64>,
    t: Option<f64>,
    is_proven: Option<bool>,
    id: Option<String>,
    times: Option<Vec<Time>>,
    begin: Option<Begin>,
    reason: Option<Out>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reply {
    now: f64,
    id: Option<String>,
    is_trial: bool,
    is_sure: bool,
    is_doubtful: bool,
    is_looking: bool,
    is_going: bool,
    is_seen: bool,
    is_under_way: bool,
    is_near_exit: bool,
    wants_gps: bool,
    waits: Option<ride::At>,
    stands: Option<i64>,
    is_aboard: bool,
    out: Option<Out>,
    got_off: Option<GotOff>,
    got_off_early: Option<GotOffEarly>,
    is_at: Option<ride::At>,
    is_surely_at: Option<ride::At>,
    rival: Option<String>,
    left: bool,
    seq: Option<i64>,
    share: f64,
    at: Option<Place>,
    course: Option<f64>,
    speed: f64,
    seat: f64,
    seat_drawn: f64,
    dot: Option<Place>,
    jumped: bool,
    is_entering: bool,
    middle: f64,
    doubt: f64,
    late: Option<f64>,
    length: f64,
    fixed_at: f64,
    ahead: f64,
    times: Vec<Time>,
    needs_map: bool,
    elsewhere: bool,
    /// The way of the ride as it is laid now: a drawn piece of it (`Geometry`) holds until this is another one. 0: they are in none.
    revision: u32,
    /// Of `draw`: for the map's `live` channel, as it is.
    drawn: Option<String>,
}

/// The vehicle they are in as a map draws it. Its way goes along only where that is another one than before.
#[derive(Serialize)]
struct Ridden<'a> {
    id: &'a str,
    share: f64,
    speed: f64,
    jumped: bool,
    entry: bool,
    hop: Option<Hop>,
    /// Where in it they sit, metres ahead of its middle, and where their dot is as long as it is not there yet; none: they are somewhere else.
    seat: f64,
    dot: Option<Place>,
}

impl Seen {
    fn fix(self, offset: f64) -> Fix {
        Fix {
            at: self.at,
            accuracy: self.accuracy,
            time: (self.t + offset) * 1000.,
            speed: self.speed.filter(|v| *v >= 0.),
            course: self.course.filter(|v| *v >= 0.),
            speed_accuracy: self.speed_accuracy.filter(|v| *v > 0.),
        }
    }
}

impl Session {
    fn update(&mut self, q: Track) -> Result<Reply, String> {
        let mut reply = Reply::default();
        let now = q.device.map_or(q.engine, |device| self.clock.now(q.engine, device));
        let ahead = q.device.map_or(0., |device| now - device);
        reply.now = now;
        self.heard = q.device.map(|device| (now, device)).or(self.heard);
        let fix = q.fix.map(|f| f.fix(ahead)).filter(|f| f.accuracy >= 0.);
        reply.revision = self.revision();
        let tracker = &mut self.tracker;
        let mut on = None;
        match q.op {
            Op::Clock => return Ok(reply),
            Op::Sense => {
                if let Some(f) = fix {
                    self.sense.take(&f);
                }
                reply.wants_gps = self.sense.wants(q.is_proven.unwrap_or_default(), now);
                return Ok(reply);
            }
            Op::Steady => {
                reply.times = self.said.take(&q.times.unwrap_or_default(), q.id.as_deref().unwrap_or_default());
                return Ok(reply);
            }
            Op::Reset => {
                let plan = tracker.plan.take();
                *self = Self::default();
                self.tracker.plan(plan);
            }
            Op::Know => {
                // (the one they are in and the one of their journey keep the times that everything else says of them)
                let own = [tracker.ride.as_ref().map(|r| r.id.clone()), tracker.plan.as_ref().map(|p| p.id.clone())];
                let known = q.known.and_then(|all| serde_json::from_str(&all).ok());
                let near: Vec<Near> = q.near.or(known).ok_or("missing vehicles")?;
                let is_own = |v: &Near| own.iter().flatten().any(|id| *id == v.id);
                let near = near.into_iter().map(|v| if is_own(&v) { v } else { v.most_likely() });
                tracker.know(near.collect(), now)
            }
            Op::Plan => tracker.plan(q.plan),
            Op::Fix => {
                // (one without an accuracy is none)
                if let Some(f) = fix {
                    self.sense.take(&f);
                    let map = Drawn {
                        shown: q.shown.unwrap_or_default().into_iter().map(|s| (s.id, (s.seq, s.share))).collect(),
                        dot: q.dot,
                        probe: q.probe.unwrap_or_default(),
                        stands: q.stands,
                        ..Default::default()
                    };
                    if let Some(r) = &mut tracker.ride {
                        r.told.clone_from(&map.stands);
                    }
                    tracker.take(&f, &map);
                    self.pending = map.pending.into_inner();
                    reply.needs_map = self.pending.is_some();
                }
            }
            Op::Attach => {
                if let Some(p) = self.pending.take() {
                    tracker.attach(p, q.shown.unwrap_or_default().first(), q.stands);
                }
            }
            Op::Step => {
                let t = q.t.map_or(now, |t| (t + ahead).min(now));
                tracker.step(q.steps.ok_or("missing steps")?, q.up, t)
            }
            Op::Motion => {
                let felt = q.felt.ok_or("missing motion")?;
                self.walk.take(&felt, |n, t| tracker.step(n, q.up, (t + ahead).min(now)));
            }
            Op::Walks => reply.left = tracker.walks(now, q.steps, q.is_proven.unwrap_or_default()),
            Op::Show | Op::Draw => on = tracker.show(now),
            Op::Times => reply.times = tracker.times(now),
            Op::Said => {
                // Recording must never advance the visible vehicle or smooth the timetable.
                let mut copy = tracker.clone();
                on = copy.show(now);
                reply.times = copy.times(now);
                reply.describe(&copy, now, on);
                return Ok(reply);
            }
            Op::Status => tracker.forget_old(now),
            Op::Begin => {
                let b = q.begin.ok_or("missing ride")?;
                let way = self.way.take().filter(|w| !w.is_empty()).ok_or("missing way")?;
                let mut ride = Ride::new(&b.id, way, b.length, 0, &fix.ok_or("missing fix")?, b.place);
                ride.told = q.stands;
                if let Some(seat) = b.seat {
                    ride = ride.seated(seat);
                }
                tracker.ride = Some(ride.shown(b.body, b.dot.map(|d| Entry::new(b.body, d, (b.east, b.north)))));
            }
            Op::Advance => {
                if let Some(r) = &mut tracker.ride {
                    if let Some(f) = fix {
                        r.take(&f);
                    }
                    if let Some(p) = q.plan {
                        r.take_hops(&p.hops);
                    }
                }
            }
            Op::Leave => tracker.leave(now, q.reason.ok_or("missing reason")?),
            Op::Forget => unreachable!(),
        }
        let t = &self.tracker;
        reply.describe(t, now, on);
        reply.wants_gps = self.sense.wants(reply.is_going, now);
        reply.revision = self.revision();
        if matches!(q.op, Op::Draw) {
            reply.drawn = Some(json!({"own":self.ridden(&reply, q.anew.unwrap_or_default())}).to_string())
        }
        Ok(reply)
    }
    fn ridden<'a>(&mut self, on: &'a Reply, anew: bool) -> Option<Ridden<'a>> {
        let was = self.drew.take().filter(|_| !anew);
        let (id, seq) = (on.id.as_deref()?, on.seq?);
        let way = &self.tracker.ride.as_ref()?.way;
        let is_on = |p: &way::Piece| (p.way.start - 0.01..=p.way.end + 0.01).contains(&on.share);
        Some(way.piece(on.middle)).filter(|p| p.way.path.is_some() && is_on(p))?;
        let now = (on.revision, seq);
        let hop = if was == Some(now) { None } else { Some(way.hop(way.index(on.middle))) };
        self.drew = Some(now);
        let (seat, dot) = (on.seat_drawn, on.dot.filter(|_| !on.elsewhere));
        Some(Ridden { id, share: on.share, speed: on.speed, jumped: on.jumped, entry: on.is_entering, hop, seat, dot })
    }
    fn revision(&self) -> u32 {
        self.tracker.ride.as_ref().map_or(0, |r| r.way.revision)
    }
}
impl Reply {
    fn describe(&mut self, t: &Tracker, now: f64, on: Option<ride::Now>) {
        self.is_trial = t.trial.is_some();
        self.is_sure = t.is_sure(now);
        self.is_doubtful = t.is_doubtful;
        self.is_looking = t.is_looking();
        self.is_going = t.is_going(now);
        self.is_under_way = t.is_under_way(now);
        self.is_near_exit = t.is_near_exit(now);
        self.is_aboard = t.is_aboard(now);
        self.stands = t.stands(now);
        self.out = t.out;
        self.got_off.clone_from(&t.got_off);
        self.got_off_early.clone_from(&t.got_off_early);
        self.rival = t.rival.as_ref().map(|v| v.0.clone());
        let Some(r) = &t.ride else { return };
        self.id = Some(r.id.clone());
        self.out = r.out.or(t.out);
        self.is_seen = r.is_seen(now);
        self.waits = r.waits();
        self.is_at = r.is_at();
        self.is_surely_at = r.is_surely_at();
        self.length = r.length;
        self.fixed_at = r.fixed_at;
        self.seat = r.seat;
        self.seat_drawn = r.seat_drawn;
        self.is_entering = r.is_entering();
        self.late = r.late;
        self.ahead = r.ahead;
        self.doubt = r.doubt;
        self.middle = r.middle();
        if let Some(on) = on {
            self.middle = on.s;
            self.seat_drawn = on.seat;
            self.speed = on.v;
            self.jumped = on.jumped;
            self.dot = t.place();
            self.elsewhere = self.dot.is_some_and(|dot| t.elsewhere(dot, now));
            self.at = r.way.point(on.s);
            self.course = r.way.point(on.s - 5.).zip(r.way.point(on.s + 5.)).map(|(a, b)| bearing(a, b));
            if let Some(m) = r.way.mark(on.s) {
                self.seq = Some(m.seq);
                self.share = m.share.clamp(0., 1.);
            }
        }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Geometry {
    tracker: u32,
    hops: Option<Vec<Hop>>,
    mode: Option<Mode>,
    metres: Option<f64>,
    point: Option<Place>,
    run: Option<usize>,
    low: Option<f64>,
    high: Option<f64>,
    timed: Option<f64>,
    piece: Option<bool>,
    times: Option<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Sample {
    runs: usize,
    end: f64,
    stops: Vec<f64>,
    point: Option<Place>,
    run: usize,
    s: Option<f64>,
    seq: Option<i64>,
    share: f64,
    start: f64,
    length: f64,
    hop: Option<Hop>,
    before: Option<Hop>,
    times: Vec<Time>,
}
impl Session {
    fn sample(&mut self, q: Geometry) -> Option<Sample> {
        if let Some(hops) = q.hops {
            self.way.get_or_insert_with(|| Way::new(q.mode.unwrap_or_default())).take(&hops);
        }
        let way = self.way.as_ref().or_else(|| self.tracker.ride.as_ref().map(|r| &r.way))?;
        let mut out = Sample { runs: way.run_count(), end: way.end(), ..Sample::default() };
        if let Some(t) = q.times {
            out.times = self.tracker.ride.as_ref()?.times(t);
        }
        if let Some(t) = q.timed {
            out.s = way.timed(t);
        }
        if let Some(p) = q.point {
            out.s = way
                .project(p, q.run.unwrap_or(0), (q.low.unwrap_or(ANYWHERE.0), q.high.unwrap_or(ANYWHERE.1)))
                .map(|h| h.s);
        }
        let Some(s) = q.metres else {
            if q.timed.is_none() && q.point.is_none() {
                out.stops = way.halts().map(|h| h.at).collect();
            }
            return Some(out);
        };
        out.run = way.run_at(s);
        out.point = way.point_on(s, q.run.unwrap_or(out.run));
        let m = way.mark(s)?;
        out.seq = Some(m.seq);
        out.share = m.share;
        if q.piece.unwrap_or_default() {
            let i = way.index(s);
            let p = &way.pieces[i];
            out.start = p.start;
            out.length = p.length;
            out.before = i.checked_sub(1).map(|i| way.plain(i));
            out.hop = Some(way.hop(i));
        }
        Some(out)
    }
}
