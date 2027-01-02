//! The vehicles of one map, from the answers of the engine to what is drawn: which of them are on it and for how long,
//! which hop each is on, how it glides from one answer to the next, how they keep behind each other, and when it is
//! worth drawing them again. A host sends each vehicle once an answer and then only the time and what it has in view.
//!
//! What stays with the host: fetching, laying a path on the tracks it has (`register`), heights at a metre of those lines,
//! the vehicle a phone is in, and its frames. Buses are laid on the map's roads here (`roads`).
use super::body::{look, Body, Camera, Plan, Reach, Ride, Way};
use super::coaches::{Known as Stands, Stage};
use super::interpolate::Forecast;
use super::likely::{self, Times};
use super::roads;
use super::run::{self, Known as Limits, Table};
use super::traffic::{Arrangement, Item, Level, State};
use super::visibility::{metres_outside, rank, sight, Bounds, Candidate, Delay};
use super::{Fade, Frame, Hop, Phase, Previous, Rear, Replacement, Schedule, Source, Span};
use crate::geo::{dist_m, offset, xy, Place};
use crate::own::motion::HopMotion;
use kante_coach::Make;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashSet};
use std::sync::{Arc, Mutex};

/// As many are on a map as it draws smoothly, the nearest its middle first.
const MOST: usize = 300;
/// An answer sometimes misses one: it goes with the third.
const MISSES: u8 = 2;
/// Seconds without news of one until it is pale, and until it is gone.
const PALE: f64 = 45.;
const GONE: f64 = 120.;
/// Seconds in which one goes over to another track: it fades out where it is and in where it is to be.
pub const CHANGE: f64 = 0.6;
/// From here on they are drawn true to size; before, as a badge.
const BODIES: f64 = 15.;
/// Seconds between two pictures without motion.
const RESTING: f64 = 1.;
/// One that is out of view waits no longer than this for its turn.
const TURN: f64 = 0.5;
/// After so many seconds in which nobody saw one it does not glide on from where it was: it is where its times have it.
const UNSEEN: f64 = 2.;
/// Metres a second that nothing out of view goes faster than: on rails, and else.
const FASTEST: [f64; 2] = [56., 25.];

static FLEETS: Mutex<Vec<Option<Fleet>>> = Mutex::new(Vec::new());

/// A map's fleet by its number, and what is asked of it.
#[derive(Deserialize)]
pub struct Question(usize, Ask);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Ask {
    /// A new one; its number is the answer.
    Open,
    Close,
    /// Who is on the map from now on, by an answer of the engine.
    Answer(Answer),
    /// How some of them go.
    Put(Put),
    /// Only these stay.
    Keep(HashSet<String>),
    /// Moves them on.
    Step(Box<Step>),
    /// How they lie, for those in view: rows for the engine's `vehicles` channel.
    Place(Box<Picture>),
    /// Both, for a host that draws them whenever it moves them.
    Frame(Box<Step>, Box<Picture>),
    /// Where some or all are without what lies between them.
    Shown(Option<Vec<String>>),
    /// The same of all in short, and how many metres from there something of one may lie: for a host that finds out by
    /// itself what it has in view (`Picture::sights`).
    Spots,
    /// A place in one, now or in a moment: for a camera or a dot that goes along with it.
    Seat(Seat),
    /// What one covers of its way.
    Body(Stretch),
    /// The parts of some in space, for a host that draws them in 3D: it says how high the land is under them.
    Coaches(Stage),
}

impl Question {
    pub fn answer(self) -> Value {
        let Self(id, ask) = self;
        let mut fleets = FLEETS.lock().unwrap_or_else(|e| e.into_inner());
        if let Ask::Open = ask {
            let id = fleets.iter().position(Option::is_none).unwrap_or(fleets.len());
            if id == fleets.len() {
                fleets.push(None)
            }
            fleets[id] = Some(Fleet::default());
            return json!(id);
        }
        let Some(slot) = fleets.get_mut(id) else { return Value::Null };
        if let Ask::Close = ask {
            *slot = None;
            return json!(true);
        }
        let Some(fleet) = slot else { return Value::Null };
        match ask {
            Ask::Open | Ask::Close => Value::Null,
            Ask::Answer(q) => fleet.answer(q),
            Ask::Put(q) => {
                fleet.put(q);
                json!(true)
            }
            Ask::Keep(ids) => {
                fleet.vehicles.retain(|v| ids.contains(&v.id));
                json!(true)
            }
            Ask::Step(q) => json!({"gone":fleet.step(&q)}),
            Ask::Place(q) => fleet.place(&q),
            Ask::Frame(step, picture) => {
                let gone = fleet.step(&step);
                let mut out = fleet.place(&picture);
                out["gone"] = json!(gone);
                out
            }
            Ask::Shown(ids) => {
                let wanted = |v: &&Vehicle| ids.as_ref().is_none_or(|ids| ids.contains(&v.id));
                let marks = fleet
                    .vehicles
                    .iter()
                    .filter(wanted)
                    .filter_map(|v| Some((&v.id, v.shown.as_ref()?.mark(fleet.is_stale(v, fleet.clock)))));
                json!(marks.collect::<BTreeMap<_, _>>())
            }
            Ask::Spots => {
                let spot = |v: &Vehicle| {
                    let s = v.shown.as_ref()?;
                    let reach = s.reach(&s.leg.plan(s.f, s.came.as_ref()));
                    Some((v.id.clone(), [s.at.lat, s.at.lon, reach]))
                };
                json!(fleet.vehicles.iter().filter_map(spot).collect::<BTreeMap<_, _>>())
            }
            Ask::Seat(q) => json!(fleet.seat(&q)),
            Ask::Body(q) => json!(fleet.body(&q)),
            Ask::Coaches(q) => q.answer(Some(fleet)),
        }
    }
}

/// One that is on no map: where it is at a time, by its own times.
#[derive(Deserialize)]
pub struct Once {
    row: Box<Record>,
    #[serde(default)]
    now: f64,
    /// So far along the hop it is told to be on, whatever its times say, and so many metres behind that.
    f: Option<f64>,
    #[serde(default)]
    back: f64,
}
impl Once {
    pub fn answer(self) -> Value {
        let mut row = self.row.pin().timed();
        row.dress(&mut roads::shared(), &Kept::default());
        let row = Arc::new(row);
        let Some(leg) = (if self.f.is_some() { row.told() } else { row.at(self.now) }) else { return Value::Null };
        let s = match self.f {
            Some(f) => Shown::put(leg, f, 0.),
            None => Shown::next(None, leg, self.now, 0., false, false),
        };
        let body = s.leg.plan(s.f, None).body(self.back, 0., 0., None, true);
        json!({"mark":s.mark(false),"moving":s.moving,"body":body})
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Answer {
    /// What was asked for, in the host's words. Another one forgives nobody a missing answer.
    #[serde(default)]
    scope: String,
    /// The engine's clock, and the device's when it came.
    time: Option<f64>,
    clock: f64,
    /// The middle of the view.
    at: Place,
    rows: Vec<Known>,
    /// These are never left out, whether an answer has them or not.
    #[serde(default)]
    hold: Vec<String>,
    /// The same answer once more, for another view.
    #[serde(default)]
    again: bool,
    guest: Option<Guest>,
    limit: Option<usize>,
}
#[derive(Deserialize)]
struct Known {
    /// One with a `#` before it is unknown to every other answer.
    id: String,
    at: Place,
    /// 0: whatever happens; 1: before the others.
    tier: Option<u8>,
}
/// One the host knows of from elsewhere, as from the trip that is looked at.
#[derive(Deserialize)]
struct Guest {
    id: String,
    /// Also where the answer has it.
    #[serde(default)]
    over: bool,
}

#[derive(Deserialize)]
struct Put {
    rows: Vec<Record>,
    clock: f64,
    /// Of a guest: when its place was known, on the engine's clock.
    since: Option<f64>,
    /// These stay for as long as the host wants them, though no answer tells of them.
    #[serde(default)]
    hold: HashSet<String>,
}

/// A vehicle as an answer tells of it. Times are seconds on the engine's clock.
#[derive(Clone, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    id: String,
    #[serde(default)]
    mode: i32,
    /// Its paths are those of the timetable, laid on nothing.
    #[serde(default)]
    raw: bool,
    /// Where it heads if no way tells (radians).
    bearing: Option<f64>,
    from: Option<Place>,
    to: Option<Place>,
    point: Option<Place>,
    #[serde(default)]
    seq: i64,
    #[serde(default)]
    dep: f64,
    #[serde(default)]
    arr: f64,
    /// When the answer was right, and how far along it was then by time.
    anchor: Option<[f64; 2]>,
    motion: Option<HopMotion>,
    /// How its times were found: of a train that is not one of the journey under way.
    likely: Option<likely::Forecast>,
    /// Where it is on its way was measured, by a phone in it.
    #[serde(skip)]
    measured: bool,
    #[serde(skip)]
    told: Option<f64>,
    #[serde(skip)]
    run: Option<Arc<Table>>,
    way: Option<Way>,
    behind: Option<Way>,
    onward: Option<Onward>,
    #[serde(default)]
    goes_on: bool,
    /// Where a cab stops, at `from`, `to` and the stop after it.
    #[serde(default)]
    marks: [Option<Place>; 3],
    #[serde(default)]
    make: Make,
    /// What it looks like: put into its row as it is.
    #[serde(default)]
    look: Map<String, Value>,
}
#[derive(Clone, PartialEq, Deserialize)]
struct Onward {
    to: Place,
    #[serde(default)]
    seq: i64,
    dep: f64,
    arr: f64,
    motion: Option<HopMotion>,
    #[serde(skip)]
    run: Option<Arc<Table>>,
    way: Option<Way>,
}
/// The hop one is on.
#[derive(Clone)]
struct Leg {
    of: Arc<Record>,
    from: Place,
    to: Place,
    point: Option<Place>,
    reported: bool,
    seq: i64,
    dep: f64,
    arr: f64,
    anchor: Option<[f64; 2]>,
    motion: Option<HopMotion>,
    run: Option<Arc<Table>>,
    way: Option<Way>,
    behind: Option<Way>,
    onward: Option<Onward>,
    goes_on: bool,
    marks: [Option<Place>; 2],
}

impl Record {
    fn pin(mut self) -> Self {
        self.way = self.way.map(Way::pin);
        self.behind = self.behind.map(Way::pin);
        if let Some(o) = &mut self.onward {
            o.way = o.way.take().map(Way::pin)
        }
        self
    }
    fn road(&self) -> bool {
        matches!(self.mode, 3 | 10)
    }
    fn ways(&self) -> impl Iterator<Item = &Way> {
        let onward = self.onward.as_ref().and_then(|o| o.way.as_ref());
        [self.way.as_ref(), self.behind.as_ref(), onward].into_iter().flatten()
    }
    /// The ways of a bus are to be laid on roads.
    fn note(&self, roads: &mut roads::Shared) {
        self.ways().filter(|_| self.road()).for_each(|w| roads.note(w))
    }
    /// A bus goes over to the roads its ways are laid on, as far as they are; not where it has been seen. From a way on a
    /// road to one without it does not step aside.
    fn dress(&mut self, roads: &mut roads::Shared, kept: &Kept) {
        if !self.road() {
            return;
        }
        let onward = self.onward.as_mut().and_then(|o| o.way.as_mut());
        let mut before: Option<&Way> = None;
        for w in [self.behind.as_mut(), self.way.as_mut(), onward].into_iter().flatten() {
            if let Some(as_seen) = kept.ways.iter().find(|k| k.key == w.key) {
                w.lie_as(as_seen)
            } else {
                if !kept.plain {
                    roads.dress(w)
                }
                if let Some(before) = before {
                    roads.join(before, w)
                }
            }
            before = Some(w)
        }
    }
    /// When it goes, and how it runs: once for each answer that tells of it.
    fn timed(mut self) -> Self {
        self.told = self.anchor.map(|a| a[0]);
        if let Some(f) = self.likely.take().filter(|_| self.mode == 1) {
            let now = Times { dep: self.dep, arr: self.arr, motion: self.motion };
            let next = self.onward.as_ref().map(|o| Times { dep: o.dep, arr: o.arr, motion: o.motion });
            let (now, next, is_other) = f.times(self.from == self.to, self.seq, now, next);
            (self.dep, self.arr) = (now.dep, now.arr);
            if let Some((o, next)) = self.onward.as_mut().zip(next) {
                (o.dep, o.arr) = (next.dep, next.arr)
            }
            if is_other {
                self.anchor = None
            }
        }
        let run = |motion, seconds, way: Option<&Way>| {
            let limits = way.and_then(|w| Some((w.start, w.end, w.limits()?)));
            run::of(
                self.mode,
                motion,
                seconds,
                limits.as_ref().map(|(start, end, limits)| Limits { start: *start, end: *end, limits }),
            )
        };
        let now = run(self.motion, self.arr - self.dep, self.way.as_ref());
        let next = self.onward.as_ref().and_then(|o| run(o.motion, o.arr - o.dep, o.way.as_ref()));
        self.run = now;
        if let Some(o) = &mut self.onward {
            o.run = next
        }
        self
    }
    /// The hop of the answer; none if it has no place at all.
    fn told(self: &Arc<Self>) -> Option<Leg> {
        let ends = self.from.zip(self.to);
        let (from, to) = ends.or_else(|| self.point.or(self.from).or(self.to).map(|p| (p, p)))?;
        Some(Leg {
            of: self.clone(),
            from,
            to,
            point: self.point,
            reported: self.raw && self.point.is_some(),
            seq: self.seq,
            dep: self.dep,
            arr: self.arr,
            anchor: self.anchor,
            motion: self.motion,
            run: self.run.clone(),
            way: self.way.clone().filter(|_| from != to),
            behind: self.behind.clone(),
            onward: self.onward.clone().filter(|_| ends.is_some()),
            goes_on: self.goes_on,
            marks: [self.marks[0], self.marks[1]],
        })
    }
    /// The one it is on by now: past the end of its hop it stands where its way ends, and from the next departure on it
    /// drives that one.
    fn at(self: &Arc<Self>, now: f64) -> Option<Leg> {
        let leg = self.told()?;
        let Some(o) = &leg.onward else { return Some(leg) };
        let phase = Phase { standing: leg.stands(), now, arr: leg.arr, onward: Some(o.dep) }.phase();
        let stop = if leg.stands() { leg.from } else { leg.to };
        Some(match phase {
            0 => leg,
            1 => Leg {
                from: stop,
                to: stop,
                dep: o.dep,
                point: Some(if leg.way.is_some() { leg.marker(1., None) } else { stop }),
                reported: false,
                anchor: None,
                motion: None,
                run: None,
                behind: leg.way.clone(),
                way: None,
                marks: [self.marks[1]; 2],
                ..leg
            },
            _ => leg.next()?,
        })
    }
}

impl Leg {
    fn stands(&self) -> bool {
        self.from == self.to
    }
    /// The one after it, if that is told of.
    fn next(self) -> Option<Self> {
        let next = self.onward.clone()?;
        let from = if self.stands() { self.from } else { self.to };
        Some(Self {
            from,
            to: next.to,
            point: None,
            reported: false,
            seq: if next.seq == 0 && self.seq > 0 { self.seq + 1 } else { next.seq },
            dep: next.dep,
            arr: next.arr,
            anchor: None,
            motion: next.motion,
            run: next.run,
            behind: if self.stands() { self.behind.clone() } else { self.way.clone() },
            way: next.way.filter(|_| from != next.to),
            onward: None,
            goes_on: true,
            marks: [self.of.marks[1], self.of.marks[2]],
            ..self
        })
    }
    fn road(&self) -> bool {
        self.of.road()
    }
    fn ahead(&self) -> Option<&Way> {
        self.onward.as_ref()?.way.as_ref()
    }
    /// Metres of the whole way to the next stop.
    fn metres(&self) -> f64 {
        if let Some(m) = self.motion.filter(|m| m.len_m > 0.) {
            return m.len_m;
        }
        match self.way.as_ref().map(|w| (w.metres(), w.end - w.start)) {
            Some((m, share)) if m > 0. => m / share.max(1e-6),
            _ => dist_m(self.from, self.to).max(1.),
        }
    }
    fn hop(&self) -> Hop {
        Hop { from: self.from, to: self.to, seq: self.seq, len: self.metres(), duration: self.arr - self.dep }
    }
    fn time(&self, now: f64) -> Schedule {
        Schedule { now, dep: self.dep, arr: self.arr, anchor: self.anchor, motion: self.motion, run: self.run.clone() }
    }
    /// `came`: the way it came by, where the hop before is known better than this one tells.
    fn plan(&self, f: f64, came: Option<&Way>) -> Plan {
        let make = &self.of.make;
        Plan {
            mode: self.of.mode,
            from: self.from,
            to: self.to,
            point: self.point,
            reported: self.reported,
            raw: self.of.raw,
            way: self.way.clone(),
            behind: came.filter(|w| w.end >= 1.).or(self.behind.as_ref()).cloned(),
            ahead: self.ahead().cloned(),
            goes_on: self.goes_on,
            start_mark: self.marks[0],
            end_mark: self.marks[1],
            f,
            measured: self.of.measured,
            len: make.length(),
            way_len: self.metres(),
            parts: make.parts.clone(),
            gap: make.gap,
            bearing: self.of.bearing,
        }
    }
    /// Where its badge is at a share of its way. At a stop an unsurveyed way says less than the engine's own point.
    fn marker(&self, f: f64, came: Option<&Way>) -> Place {
        let mut plan = self.plan(f, came);
        if !self.of.raw && !self.road() {
            plan.behind = self.behind.clone().filter(Way::is_laid);
            plan.ahead = plan.ahead.filter(Way::is_laid);
        }
        plan.point()
    }
    /// What an earlier answer laid goes on under this one's times.
    fn keep(mut self, old: &Self, around: bool) -> Self {
        self.way = old.way.clone();
        self.motion = self.motion.or(old.motion);
        if around {
            self.behind = old.behind.clone();
            if let Some(o) = &mut self.onward {
                o.way = old.ahead().cloned()
            }
        }
        self
    }
    fn same_ways(&self, o: &Self) -> bool {
        let is = |a: Option<&Way>, b: Option<&Way>| match (a, b) {
            (Some(a), Some(b)) => a.is(b) && a.start == b.start && a.end == b.end,
            (None, None) => true,
            _ => false,
        };
        self.seq == o.seq
            && self.from == o.from
            && self.to == o.to
            && self.point == o.point
            && self.goes_on == o.goes_on
            && self.marks == o.marks
            && is(self.way.as_ref(), o.way.as_ref())
            && is(self.behind.as_ref(), o.behind.as_ref())
            && is(self.ahead(), o.ahead())
    }
}

/// Where one is shown, by its own times.
#[derive(Clone)]
struct Shown {
    leg: Leg,
    f: f64,
    at: Place,
    speed: f64,
    came: Option<Way>,
    /// Seconds since it began to go over to another track.
    change: Option<f64>,
    /// Where it was before that, if a camera is to glide from there.
    left: Option<Place>,
    /// Metres to the right of its track.
    beside: f64,
    moving: bool,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Mark {
    at: Place,
    /// Where a camera looks that goes with it.
    eye: Place,
    f: f64,
    seq: i64,
    from: Place,
    to: Place,
    stands: bool,
    speed: f64,
    change: Option<f64>,
    strength: f64,
    /// It fades out here and will be elsewhere: who is in it is there already.
    leaving: bool,
    /// Nothing has been heard of it for a while.
    stale: bool,
}
fn strength(change: Option<f64>) -> f64 {
    change.map_or(1., |c| (1. - 2. * c / CHANGE).abs())
}
impl Shown {
    fn put(leg: Leg, f: f64, speed: f64) -> Self {
        let at = leg.marker(f, None);
        Self { f, at, speed, came: None, change: None, left: None, beside: 0., moving: speed > 0.05, leg }
    }
    fn eye(&self) -> Place {
        let Some((c, left)) = self.change.zip(self.left) else { return self.at };
        let u = (2. * c / CHANGE - 1.).clamp(0., 1.);
        let k = u * u * (3. - 2. * u);
        Place { lat: left.lat + (self.at.lat - left.lat) * k, lon: left.lon + (self.at.lon - left.lon) * k }
    }
    /// Where it would be on its own track now that `to` has a better one, some metres beside it (as `next` has it for those that go by their times).
    fn switches(&self, to: &Self) -> Option<Self> {
        let on = self.along(to)?;
        // (the way of the hop it is on now: that may be the next one by now)
        let better = Way::replaced(on.leg.way.as_ref(), to.leg.way.as_ref()).is_some_and(|(force, _)| force);
        (better && dist_m(on.at, to.at) > 2.).then_some(on)
    }
    /// As far on as `to`, on the same hop or the next one, but on its own track, if that goes there.
    fn along(&self, to: &Self) -> Option<Self> {
        let leg = if self.leg.seq == to.leg.seq { self.leg.clone() } else { self.leg.clone().next()? };
        let way = leg.way.as_ref()?;
        let is_on = leg.seq == to.leg.seq && (way.start..=way.end).contains(&to.f);
        is_on.then(|| Self::put(leg, to.f, to.speed).beside(self.beside))
    }
    /// So many metres to the right of its track.
    fn beside(mut self, right: f64) -> Self {
        if let Some((x, y)) = self.course().filter(|_| right != 0.) {
            self.at = offset(self.at, y * right, -x * right);
            self.beside = right
        }
        self
    }
    /// Where it heads: east and north, one metre long.
    fn course(&self) -> Option<(f64, f64)> {
        let b = self.leg.plan(self.f, None).body(0., 0., 0., None, false)?;
        let (x, y) = xy(b.toward, b.middle);
        let far = x.hypot(y);
        (far > 0.01).then(|| (x / far, y / far))
    }
    /// Metres from its place within which it lies.
    fn reach(&self, plan: &Plan) -> f64 {
        let ways = [&plan.way, &plan.behind, &plan.ahead];
        Reach {
            len: plan.len,
            mode: plan.mode,
            limits: ways.into_iter().flatten().flat_map(|w| [w.before, w.after]).collect(),
            raised: self.leg.of.make.hangs,
        }
        .metres()
    }
    fn mark(&self, stale: bool) -> Mark {
        Mark {
            at: self.at,
            eye: self.eye(),
            f: self.f,
            seq: self.leg.seq,
            from: self.leg.from,
            to: self.leg.to,
            stands: self.leg.stands(),
            speed: self.speed,
            change: self.change,
            strength: strength(self.change),
            leaving: self.change.is_some_and(|c| c < CHANGE / 2.),
            stale,
        }
    }
    fn frame(&self, now: f64, dt: f64) -> Frame {
        Frame {
            hop: self.leg.hop(),
            time: self.leg.time(now),
            dt,
            rail: self.leg.of.mode == 1,
            snap: false,
            unseen: false,
            previous: Some(Previous { f: self.f, speed: self.speed, hop: None }),
            replacement: None,
        }
    }
    /// The next picture of one that was `old`, by the hop it is on now.
    /// `unseen`: nobody has seen it for a while.
    fn next(old: Option<Self>, leg: Leg, now: f64, dt: f64, snap: bool, unseen: bool) -> Self {
        let rail = leg.of.mode == 1;
        let changed = old.as_ref().and_then(|s| Way::replaced(s.leg.way.as_ref(), leg.way.as_ref()).map(|r| (s, r)));
        let span = |w: Option<&Way>| w.map_or(Span(0., 1., 0.), |w| Span(w.start, w.end, w.metres()));
        let step = Frame {
            hop: leg.hop(),
            time: leg.time(now),
            dt,
            rail,
            snap,
            unseen,
            previous: old.as_ref().map(|s| Previous { f: s.f, speed: s.speed, hop: Some(s.leg.hop()) }),
            replacement: changed.map(|(s, (force, [from, to]))| Replacement {
                old: span(s.leg.way.as_ref()),
                new: span(leg.way.as_ref()),
                from,
                to,
                force,
                alignment: Some((s.at, leg.plan(s.f, None))),
            }),
        }
        .step(true);
        let came = old.as_ref().and_then(|s| {
            let own = |leg: &Leg| leg.behind.clone().filter(|_| leg.stands());
            match step.rear {
                Rear::None => None,
                Rear::Keep => s.came.clone().or_else(|| own(&s.leg).filter(|_| leg.behind.is_none())),
                Rear::Arrival => s.leg.way.clone().or_else(|| s.came.clone()),
            }
        });
        let leg = match (step.source, &old) {
            (Source::Previous, Some(s)) => s.leg.clone(),
            (Source::Kept, Some(s)) => leg.keep(&s.leg, false),
            (Source::Adjacent, Some(s)) => leg.keep(&s.leg, true),
            _ => leg,
        };
        let at = leg.marker(step.f, came.as_ref());
        let mut new = Self {
            f: step.f,
            at,
            speed: step.speed,
            came,
            change: None,
            left: None,
            beside: 0.,
            moving: step.moving,
            leg,
        };
        let Some(mut s) = old.filter(|s| !snap && (step.check.is_some() || s.change.is_some())) else { return new };
        let test = step.check.map_or(s.at, |f| if f == step.f { at } else { new.leg.marker(f, new.came.as_ref()) });
        if s.change.is_none() && test == s.at {
            return new;
        }
        let fade = Fade { was: s.at, at: test, jump: step.jump, change: s.change, stay: s.frame(now, dt) }.step();
        if let Some([f, speed]) = fade.stay {
            if f != s.f {
                s.at = s.leg.marker(f, s.came.as_ref())
            }
            (s.f, s.speed, s.left, s.change) = (f, speed, None, fade.change);
            return s;
        }
        if fade.switch {
            new.came = None;
            new.left = fade.pan.then_some(s.at)
        } else if fade.change.is_some() {
            new.left = s.left
        }
        new.change = fade.change;
        new
    }
}

/// How one was laid last.
struct Laid {
    stamp: u64,
    shown: Shown,
    back: f64,
    inset: f64,
    aside: f64,
    cut: Option<[f64; 2]>,
    body: Option<Body>,
}
/// Where a bus goes on as it does while it is on screen.
#[derive(Default)]
struct Kept {
    /// The ways it was drawn on.
    ways: Vec<Way>,
    /// One of them as it was sent, though the map may have a road there: it goes over to none.
    plain: bool,
}
struct Vehicle {
    id: String,
    /// As it was sent, and on its roads.
    sent: Option<Arc<Record>>,
    record: Option<Arc<Record>>,
    kept: Kept,
    /// Its roads are to be looked at again.
    undressed: bool,
    /// Answers without it.
    missed: u8,
    /// When it was last told of, on the device's clock.
    heard: f64,
    /// Of a guest: when its place was known, on the engine's.
    since: Option<f64>,
    guest: bool,
    held: bool,
    shown: Option<Shown>,
    moved: Option<f64>,
    /// The record it was moved by.
    by: Option<Arc<Record>>,
    laid: Option<Laid>,
    /// It was in view in the last picture.
    seen: bool,
    /// It is not drawn yet, as its road is looked for: since when, on the device's clock.
    waits: Option<f64>,
    /// Which way a funicular went up when it was last asked.
    up: Option<bool>,
}
impl Vehicle {
    fn new(id: String, heard: f64) -> Self {
        Self {
            id,
            sent: None,
            record: None,
            kept: Kept::default(),
            undressed: false,
            missed: 0,
            heard,
            since: None,
            guest: false,
            held: false,
            shown: None,
            moved: None,
            by: None,
            laid: None,
            seen: false,
            waits: None,
            up: None,
        }
    }
    fn dress(&mut self, roads: &mut roads::Shared) {
        self.undressed = false;
        let Some(sent) = &self.sent else { return };
        let mut new = Record::clone(sent);
        new.dress(roads, &self.kept);
        // (told the same again it lies as it did)
        if self.record.as_deref() != Some(&new) {
            self.record = Some(Arc::new(new))
        }
    }
    /// It is in view: its roads are wanted. Whether it is left out until they are known, for a moment at most. (One that
    /// is drawn already goes on.)
    fn is_waiting(&mut self, clock: f64, own: bool, roads: &mut roads::Shared) -> bool {
        let Some(r) = self.record.as_ref().filter(|r| r.road()) else { return false };
        let is_new = |w: &&Way| !self.kept.plain && !self.kept.ways.iter().any(|k| k.key == w.key);
        r.ways().filter(is_new).for_each(|w| roads.want(w));
        if own || !self.kept.ways.is_empty() || !r.ways().any(|w| roads.waits(w)) {
            self.waits = None;
            return false;
        }
        let since = *self.waits.get_or_insert(clock);
        (0. ..roads::PATIENCE).contains(&(clock - since))
    }
    fn lasts(&self, clock: f64, now: Option<f64>) -> bool {
        let old = |since: Option<f64>, now: Option<f64>| since.zip(now).is_some_and(|(s, t)| t - s >= GONE);
        self.held || !old(Some(self.heard), Some(clock)) && !old(self.since, now)
    }
}

#[derive(Default)]
pub(super) struct Fleet {
    scope: String,
    time: Option<f64>,
    vehicles: Vec<Vehicle>,
    traffic: State,
    frame: usize,
    stamps: u64,
    /// The engine's clock at the last step, and the device's.
    now: Option<f64>,
    clock: f64,
    /// When the next picture is to be made, on the device's clock, if the host asked for that (`Pace`).
    due: Option<f64>,
    /// They were drawn as badges the last time: there each is where its times have it.
    badges: bool,
    /// The one a phone is in, while it is shown where that has it, and where it fades out from.
    own: Option<String>,
    fade: Option<Leaves>,
    /// The roads its buses are laid on (`roads::State::version`).
    roads: u64,
    /// …or how far beside its track it still goes, where nothing may fade or glide.
    comes: Option<Comes>,
    /// The host asked for reduced motion with the last step of them all.
    reduced: bool,
}
/// The one a phone is in fades out here, and in where the phone has it now.
struct Leaves {
    since: f64,
    was: Shown,
    entry: bool,
    /// Only its track is another: it goes on along the one it was on until nobody sees it there.
    goes: bool,
}
/// Its track is another all at once, and it goes over to that as over a switch: only as it drives. Standing it stays where it is.
struct Comes {
    /// Metres to the east and north it is still off by, and where on its track it was last.
    off: (f64, f64),
    last: Place,
}
/// Metres to the side for each that it goes: a switch is no steeper.
pub(super) const SWITCH: f64 = 0.04;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Step {
    /// The engine's clock, if it is known, and the device's.
    now: Option<f64>,
    clock: f64,
    /// South, west, north, east. Those far out of it take turns.
    view: Option<Bounds>,
    /// Looked at in every step wherever it is.
    focus: Option<String>,
    /// Moves with the camera only, by a step of its own.
    led: Option<String>,
    only: Option<String>,
    own: Option<Own>,
    #[serde(default)]
    reduced: bool,
}
#[derive(Deserialize)]
struct Own {
    /// The hop it is on, by the ways the phone goes by.
    record: Record,
    /// How far along that its middle is.
    f: f64,
    speed: f64,
    /// It was put elsewhere.
    #[serde(default)]
    jumped: bool,
    /// It comes to them: a camera is with them already.
    #[serde(default)]
    entry: bool,
    /// Nothing may fade or glide, though the host moves the others as ever.
    #[serde(default)]
    reduced: bool,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Picture {
    clock: f64,
    zoom: f64,
    view: Option<Bounds>,
    /// Metres round the view in which something of one may be seen that is not in it.
    pad: f64,
    /// What the host sees better than by the view: 0 not at all, 1 near, 2 there.
    sights: BTreeMap<String, u8>,
    /// The line one drives that is drawn on a bridge's deck.
    decks: BTreeMap<String, Vec<Place>>,
    levels: Option<Vec<[Level; 2]>>,
    /// The host can tell how high two that cross are.
    check: bool,
    /// The host brings the tiles of the map's roads: a bus that was not drawn yet waits a moment for its own.
    roads: bool,
    /// Also what a badge lies on, for its height.
    rides: bool,
    /// The host draws the camera's frames by itself between two of these: also those near the view, and the bodies a little
    /// before they are seen.
    ahead: bool,
    /// One that has gone less than so many metres lies as it did, but for `focus`.
    slack: f64,
    focus: Option<String>,
    reduced: bool,
    /// Only these, where they have gone since the last time.
    only: Option<HashSet<String>>,
    pace: Option<Pace>,
}
/// For a host that asks when the next step is worth it.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Pace {
    running: bool,
    #[serde(default)]
    follow: bool,
    /// Points a metre.
    scale: f64,
    /// The camera rests: metres a badge reaches over the view's edge.
    edge: Option<f64>,
    /// The part of the view no sheet lies over.
    open: Option<Bounds>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Row<'a> {
    #[serde(flatten)]
    look: &'a Map<String, Value>,
    id: &'a str,
    mode: i32,
    #[serde(flatten)]
    mark: Mark,
    moving: bool,
    /// Another number whenever it was laid anew.
    stamp: u64,
    /// The ways it lies on, by the numbers the host has for them.
    #[serde(skip_serializing_if = "Option::is_none")]
    ride: Option<Ride>,
    #[serde(skip_serializing_if = "Option::is_none")]
    lie: Option<Lie<'a>>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    cars: Vec<[Place; 2]>,
    /// Which of its cars are in a tunnel. None: none of them is.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    tunnel: Vec<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    seen: Option<[usize; 2]>,
}
/// Metres along its ride, for the host's heights.
#[derive(Serialize)]
struct Lie<'a> {
    rear: f64,
    middle: f64,
    along: &'a [[f64; 2]],
    toward: Place,
    back: f64,
    aside: f64,
}

#[derive(Deserialize)]
struct Seat {
    id: String,
    /// Seconds from the last step, and metres to its front from its middle.
    #[serde(default)]
    ahead: f64,
    #[serde(default)]
    metres: f64,
}
#[derive(Serialize)]
struct Seated {
    at: Place,
    /// The same without what the host pulls it by: its middle on its way, how far to the right, and what a camera adds.
    middle: Place,
    toward: Place,
    right: f64,
    pan: Option<[Place; 2]>,
    metres: f64,
    /// Its middle is in a tunnel.
    under: bool,
    ride: Option<Ride>,
}
#[derive(Deserialize)]
struct Stretch {
    id: String,
    /// Elsewhere on its way than it is.
    f: Option<f64>,
    len: Option<f64>,
    /// As far on as it looks for others.
    #[serde(default)]
    look: bool,
}

impl Fleet {
    fn answer(&mut self, q: Answer) -> Value {
        let other = q.scope != self.scope;
        if other {
            (self.scope, self.time) = (q.scope, None)
        }
        if !q.again {
            if let Some(time) = q.time.filter(|&t| t > 0.) {
                // (an earlier one that took longer)
                if self.time.is_some_and(|was| time < was) {
                    return Value::Null;
                }
                self.time = Some(time)
            }
        }
        let present: HashSet<&str> = q.rows.iter().map(|r| r.id.as_str()).collect();
        let mut old: BTreeMap<String, Vehicle> = BTreeMap::new();
        for mut v in std::mem::take(&mut self.vehicles) {
            v.held = q.hold.contains(&v.id);
            if !present.contains(v.id.as_str()) {
                if !q.again {
                    v.missed = v.missed.saturating_add(1);
                    // (the host knows of it from elsewhere: it is old only once nothing is heard at all)
                    if v.held {
                        v.heard = q.clock
                    }
                }
                let forgiven = !other && !v.guest && !v.id.starts_with('#') && (1..=MISSES).contains(&v.missed);
                let is_guest = q.guest.as_ref().is_some_and(|g| g.id == v.id);
                if !(v.held || is_guest || forgiven && v.lasts(q.clock, None)) {
                    continue;
                }
            }
            old.insert(v.id.clone(), v);
        }
        let guest = q.guest.as_ref();
        let over = guest.filter(|g| g.over).map(|g| g.id.as_str());
        let known = |id: &str| old.get(id).and_then(|v| v.shown.as_ref()).map(|s| s.at);
        let mut rows: Vec<Candidate> = vec![];
        for r in q.rows.iter().filter(|r| Some(r.id.as_str()) != over) {
            let shown = known(&r.id);
            let tier = if q.hold.contains(&r.id) { 0 } else { r.tier.unwrap_or(2) };
            rows.push(Candidate { id: &r.id, at: shown.unwrap_or(r.at), tier, retained: shown.is_some() })
        }
        let given = rows.len();
        for v in old.values().filter(|v| !present.contains(v.id.as_str()) && guest.is_none_or(|g| g.id != v.id)) {
            // (one that has no place yet is not drawn: it takes nobody's)
            let Some(at) = known(&v.id).or_else(|| Some(v.record.as_ref()?.told()?.from)) else { continue };
            rows.push(Candidate { id: &v.id, at, tier: if v.held { 0 } else { 2 }, retained: true })
        }
        let has_guest = guest.filter(|g| g.over || !present.contains(g.id.as_str()));
        let limit = q.limit.unwrap_or(MOST).saturating_sub(usize::from(has_guest.is_some()));
        let order = rank(q.at, limit, &rows);
        let show: Vec<usize> = {
            // (rows without the guest's own: back to the host's numbers)
            let numbers: Vec<usize> =
                q.rows.iter().enumerate().filter(|(_, r)| Some(r.id.as_str()) != over).map(|(i, _)| i).collect();
            order.iter().filter(|&&i| i < given).map(|&i| numbers[i]).collect()
        };
        let keep: Vec<String> = order.iter().filter(|&&i| i >= given).map(|&i| rows[i].id.to_owned()).collect();
        let ids: Vec<(String, bool)> = order.iter().map(|&i| (rows[i].id.to_owned(), i < given)).collect();
        for (id, fresh) in ids {
            let mut v = old.remove(&id).unwrap_or_else(|| Vehicle::new(id, q.clock));
            if fresh {
                (v.missed, v.heard, v.guest, v.since) = (0, q.clock, false, None);
                v.held = q.hold.contains(&v.id)
            }
            self.vehicles.push(v)
        }
        if let Some(g) = has_guest {
            let mut v = old.remove(&g.id).unwrap_or_else(|| Vehicle::new(g.id.clone(), q.clock));
            v.guest = true;
            self.vehicles.push(v)
        }
        // (a host that was interrupted between an answer and its records tells of these again)
        let new: Vec<&str> = self.vehicles.iter().filter(|v| v.record.is_none()).map(|v| v.id.as_str()).collect();
        json!({"show":show,"keep":keep,"new":new,"guest":has_guest.is_some()})
    }

    fn put(&mut self, q: Put) {
        let mut roads = roads::shared();
        roads.begin();
        for r in q.rows {
            let r = Arc::new(r.pin().timed());
            r.note(&mut roads);
            let k = self.vehicles.iter().position(|v| v.id == r.id).unwrap_or_else(|| {
                self.vehicles.push(Vehicle::new(r.id.clone(), q.clock));
                self.vehicles.len() - 1
            });
            let v = &mut self.vehicles[k];
            if q.since.is_some() {
                (v.guest, v.since, v.heard) = (true, q.since, q.clock)
            }
            v.held |= q.hold.contains(&r.id);
            v.sent = Some(r);
            v.dress(&mut roads)
        }
    }
    /// The one a phone is in is known to be there.
    fn is_stale(&self, v: &Vehicle, clock: f64) -> bool {
        clock - v.heard >= PALE && self.own.as_ref() != Some(&v.id)
    }

    /// Buses whose road has become known since the last time go on there.
    fn dress(&mut self) {
        let mut roads = roads::shared();
        let is_new = self.roads != roads.version();
        self.roads = roads.version();
        for v in self.vehicles.iter_mut().filter(|v| v.undressed || is_new && v.sent.as_ref().is_some_and(|r| r.road()))
        {
            v.dress(&mut roads)
        }
    }

    /// Moves them on; who has gone since.
    fn step(&mut self, q: &Step) -> Vec<String> {
        self.dress();
        let mut gone = vec![];
        self.vehicles.retain(|v| {
            let lasts = v.lasts(q.clock, q.now);
            if !lasts {
                gone.push(v.id.clone())
            }
            lasts
        });
        if q.only.is_none() {
            self.frame += 1;
            self.reduced = q.reduced
        }
        (self.now, self.clock) = (q.now, q.clock);
        // (the map was covered, or the app was away)
        let paused = self.due.is_none_or(|due| q.clock - due > UNSEEN);
        let own = q.own.as_ref().map(|o| o.record.id.as_str());
        if own != self.own.as_deref() {
            (self.fade, self.comes) = (None, None);
            self.own = None
        }
        for i in 0..self.vehicles.len() {
            let v = &mut self.vehicles[i];
            let is = |id: &Option<String>| id.as_ref() == Some(&v.id);
            if q.only.is_some() && !is(&q.only) || v.shown.is_some() && is(&q.led) && q.only.is_none() {
                continue;
            }
            let is_own = own == Some(&v.id);
            if let Some((s, view)) = v.shown.as_ref().zip(q.view.as_ref()) {
                let turn = (i + self.frame).is_multiple_of(8) || v.moved.is_none_or(|t| q.clock - t >= TURN);
                if !(turn || is_own || is(&q.focus) || is(&q.only) || sight(view, s.at, 0.) > 0) {
                    continue;
                }
            }
            let Some(record) = v.record.clone() else { continue };
            let dt = v.moved.map_or(0., |t| q.clock - t);
            let same = v.by.as_ref().is_some_and(|by| Arc::ptr_eq(by, &record));
            if q.reduced
                && !is_own
                && same
                && v.shown.as_ref().is_some_and(|s| !s.moving)
                && (0. ..RESTING).contains(&dt)
            {
                continue;
            }
            let told = record.told;
            // (an unstamped clock goes on from the answer)
            let now = q.now.or_else(|| Some(told? + (q.clock - v.heard).max(0.))).unwrap_or(record.dep);
            let now = told.map_or(now, |t| now.max(t));
            let old = v.shown.take();
            let shown = if let Some(o) = q.own.as_ref().filter(|_| is_own) {
                let mut record = Record { measured: true, ..o.record.clone().pin() };
                let mut roads = roads::shared();
                record.note(&mut roads);
                record.dress(&mut roads, &v.kept);
                drop(roads);
                let leg = Arc::new(record).told();
                // (one that was not theirs yet has its own way to them)
                let old = old.map(|s| (s, is(&self.own)));
                self.own = Some(v.id.clone());
                leg.map(|leg| {
                    // (one that is on its way over goes on so, whatever is asked for since)
                    if o.reduced || self.reduced || self.comes.is_some() {
                        self.fade = None;
                        Self::calmly(&mut self.comes, o, leg, old)
                    } else {
                        Self::ridden(&mut self.fade, o, leg, old, now)
                    }
                })
            } else {
                let unseen = dt > UNSEEN && (paused || !v.seen);
                record.at(now).map(|leg| Shown::next(old, leg, now, dt, q.reduced, unseen))
            };
            v.shown = shown;
            if q.reduced {
                if let Some(s) = &mut v.shown {
                    s.moving = false
                }
            }
            v.moved = Some(q.clock);
            v.by = Some(record)
        }
        gone
    }

    /// The one a phone is in: where that has it. It makes way for none. `was`: as it was drawn, and whether that was as theirs.
    fn ridden(fade: &mut Option<Leaves>, o: &Own, leg: Leg, was: Option<(Shown, bool)>, now: f64) -> Shown {
        let mut new = Shown::put(leg, o.f, o.speed);
        let at = new.at;
        if let Some((was, theirs)) = was.filter(|_| fade.is_none()) {
            let goes = theirs && !o.jumped && was.switches(&new).is_some();
            if goes || o.jumped && dist_m(was.at, at) > 2. {
                *fade = Some(Leaves { since: now, was, entry: o.entry, goes })
            }
        }
        let Some(from) = fade else { return new };
        let c = now - from.since;
        if !(0. ..CHANGE).contains(&c) {
            *fade = None;
            return new;
        }
        if c < CHANGE / 2. {
            if let Some(on) = from.was.along(&new).filter(|_| from.goes) {
                from.was = on;
                return Shown { change: Some(c), ..from.was.clone() };
            }
            return Shown { change: Some(c), speed: 0., ..from.was.clone() };
        }
        new.change = Some(c);
        new.left = (!from.entry && dist_m(from.was.at, at) <= 300.).then_some(from.was.at);
        new
    }

    /// The same where nothing may fade or glide: put elsewhere it is there, and to a better track it comes as it drives.
    fn calmly(comes: &mut Option<Comes>, o: &Own, leg: Leg, was: Option<(Shown, bool)>) -> Shown {
        let new = Shown::put(leg, o.f, o.speed);
        let at = new.at;
        if o.jumped {
            *comes = None
        } else if let Some(old) = was.filter(|w| w.1).and_then(|(was, _)| was.switches(&new)) {
            *comes = Some(Comes { off: xy(old.at, at), last: at })
        }
        let Some(c) = comes else { return new };
        let ((x, y), gone) = (c.off, dist_m(c.last, at));
        let far = x.hypot(y);
        let left = far - SWITCH * gone;
        if left <= 0. {
            *comes = None;
            return new;
        }
        *c = Comes { off: (x * left / far, y * left / far), last: at };
        let right = new.course().map_or(0., |(east, north)| c.off.0 * north - c.off.1 * east);
        new.beside(right)
    }

    fn place(&mut self, q: &Picture) -> Value {
        let bodies = q.zoom >= if q.ahead { 14.2 } else { BODIES };
        self.badges = !bodies;
        let mut waiting = false;
        let mut roads = (q.roads && bodies).then(roads::shared);
        if let Some(roads) = roads.as_mut().filter(|_| q.only.is_none()) {
            roads.picture()
        }
        let mut in_view = vec![];
        let mut items = vec![];
        let mut pace = q.pace.as_ref().map(|p| Watch::new(p, q));
        for (i, v) in self.vehicles.iter_mut().enumerate() {
            if q.only.as_ref().is_some_and(|ids| !ids.contains(&v.id)) {
                continue;
            }
            v.seen = false;
            let Some(s) = &v.shown else { continue };
            let plan = s.leg.plan(s.f, s.came.as_ref());
            let back = self.traffic.held.get(&v.id).filter(|_| bodies).map_or(0., |h| h.back);
            let pad = q.pad + back + if bodies { s.reach(&plan) } else { 0. };
            let sight = match (q.sights.get(&v.id), &q.view) {
                (Some(&n), _) => n,
                (_, Some(_)) if q.ahead && q.focus.as_ref() == Some(&v.id) => 2,
                (_, Some(view)) => sight(view, s.at, pad),
                _ => 2,
            };
            v.seen = sight == 2;
            if let Some(p) = pace.as_mut().filter(|_| sight < 2) {
                let leaves = s.leg.onward.as_ref().filter(|_| s.leg.stands()).zip(self.now).map(|(o, now)| o.dep - now);
                p.expect(s.at, s.leg.of.mode == 1, pad, leaves.unwrap_or(0.).max(0.))
            }
            if sight == 0 {
                continue;
            }
            if let Some(roads) = &mut roads {
                if v.is_waiting(q.clock, self.own.as_ref() == Some(&v.id), roads) {
                    waiting = true;
                    continue;
                }
            }
            let Some(s) = &v.shown else { continue };
            in_view.push((i, sight));
            if bodies {
                items.push(Item {
                    id: v.id.clone(),
                    at: s.at,
                    speed: s.speed,
                    width: s.leg.of.make.width,
                    dep: s.leg.dep,
                    onward: s.leg.onward.as_ref().map(|o| o.dep),
                    change: s.change,
                    beside: s.beside,
                    own: self.own.as_ref() == Some(&v.id),
                    draw: sight == 2 || q.ahead,
                    deck: q.decks.get(&v.id).cloned(),
                    plan,
                })
            }
        }
        drop(roads);
        let mut positions = vec![];
        if !bodies {
            self.traffic = State::default();
            for v in &mut self.vehicles {
                v.laid = None
            }
        } else if q.only.is_some() {
            // Where they have gone since, as far behind the others and to the side as they were.
            for (item, (i, _)) in items.iter().zip(&in_view) {
                let change = item.change.or(self.vehicles[*i].laid.as_ref().and_then(|l| l.shown.change));
                let h = self.traffic.held.get(&item.id).cloned().unwrap_or_default();
                let cut = h.cut.as_ref().map(|c| [c.rear, c.front]);
                positions.push((change, h.speed > 0., item.plan.body(h.back, 0., h.aside + item.beside, cut, true)))
            }
        } else {
            let solved =
                Arrangement { clock: q.clock, items, levels: q.levels.clone(), check: q.check, snap: q.reduced }
                    .solve(&self.traffic);
            match solved {
                Err(checks) => return json!({"checks":checks}),
                Ok((rows, next)) => {
                    self.traffic = next;
                    positions.extend(rows.into_iter().map(|p| (p.change, p.moving, p.body)))
                }
            }
        }
        // First what was laid anew, then the rows, which borrow it.
        let mut positions = positions.into_iter();
        let mut looks = vec![];
        let mut fastest = 0_f64;
        for &(i, sight) in &in_view {
            let (change, queues, mut body) = positions.next().unwrap_or_default();
            let v = &mut self.vehicles[i];
            let Some(s) = &v.shown else { continue };
            if q.rides && !bodies {
                body = s.leg.plan(s.f, s.came.as_ref()).body(0., 0., 0., None, false)
            }
            let held = self.traffic.held.get(&v.id).filter(|_| bodies);
            let speed = held.map_or(s.speed, |h| h.speed);
            let change = change.or(s.change);
            let moving = !q.reduced && (s.moving || queues);
            if let Some(p) = &mut pace {
                let onward = s.leg.onward.as_ref().map(|o| o.dep);
                let cars = body.as_ref().map_or(&[][..], |b| &b.cars);
                let goes = moving.then(|| if queues { s.speed.max(2.) } else { s.speed });
                let wait = onward.zip(self.now).map(|(dep, now)| dep - now);
                p.note(sight == 2, Some(&v.id) == q.focus.as_ref(), goes, (s.at, cars), wait, q.clock - v.heard)
            }
            if sight < 2 && !q.ahead {
                continue;
            }
            fastest = fastest.max(speed);
            let (back, inset, aside, cut) = held.map_or((0., 0., s.beside, None), |h| {
                (h.back, h.inset, h.aside + s.beside, h.cut.as_ref().map(|c| [c.rear, c.front]))
            });
            let slack = if q.focus.as_ref() == Some(&v.id) { 0. } else { q.slack };
            let lies = v.laid.as_ref().is_some_and(|l| {
                let gone = (l.shown.f - s.f).abs() * s.leg.metres() + (l.back - back).abs() + (l.inset - inset).abs();
                gone <= slack
                    && (l.aside - aside).abs() <= slack
                    && l.cut == cut
                    && l.shown.change.is_none()
                    && change.is_none()
                    && Arc::ptr_eq(&l.shown.leg.of, &s.leg.of)
                    && l.shown.leg.same_ways(&s.leg)
                    && l.body.is_some() == body.is_some()
            });
            if !lies {
                self.stamps += 1;
                let mut shown = s.clone();
                shown.change = change;
                v.laid = Some(Laid { stamp: self.stamps, shown, back, inset, aside, cut, body })
            }
            looks.push((i, speed, moving))
        }
        self.drawn(looks.iter().map(|l| l.0).filter(|_| bodies), q.only.is_some());
        // (they come by themselves, though nothing else moves)
        if let Some(p) = pace.as_mut().filter(|_| waiting) {
            p.event = p.event.min(100)
        }
        let rows: Vec<Row> = looks
            .iter()
            .filter_map(|&(i, speed, moving)| {
                let v = &self.vehicles[i];
                let l = v.laid.as_ref()?;
                let mut mark = l.shown.mark(self.is_stale(v, q.clock));
                mark.speed = speed;
                if let Some(b) = l.body.as_ref().filter(|b| !b.cars.is_empty()) {
                    mark.at = b.centre
                }
                let body = l.body.as_ref();
                Some(Row {
                    look: &l.shown.leg.of.look,
                    id: &v.id,
                    mode: l.shown.leg.of.mode,
                    mark,
                    moving,
                    stamp: l.stamp,
                    ride: body.and_then(|b| b.ride),
                    lie: body.map(|b| Lie {
                        rear: b.rear,
                        middle: b.rear + l.shown.leg.of.make.length() / 2.,
                        along: &b.along,
                        toward: b.toward,
                        back: l.back,
                        aside: l.aside,
                    }),
                    cars: body.map_or(vec![], |b| b.cars.clone()),
                    tunnel: body.map_or(vec![], Body::tunnel),
                    seen: body.filter(|b| !b.cars.is_empty()).map(|b| b.seen),
                })
            })
            .collect();
        let wait = pace.map(|p| p.wait(!self.vehicles.is_empty()));
        let mut said = json!({"rows":rows,"fastest":fastest,"wait":wait});
        if q.only.is_none() {
            self.due = wait.filter(|&ms| ms >= 0).map(|ms| q.clock + ms as f64 / 1000.)
        }
        if q.roads {
            // (the host is to have ways laid on them: `lay` of the roads)
            said["lay"] = json!(bodies && roads::shared().is_due())
        }
        said
    }

    /// These are on screen: the lines under them stay as they are. The others may go over to their roads, unless `some`
    /// are not all there are.
    fn drawn(&mut self, some: impl Iterator<Item = usize>, partly: bool) {
        let on_screen: HashSet<usize> = some.collect();
        let mut roads = None;
        for (i, v) in self.vehicles.iter_mut().enumerate() {
            if !on_screen.contains(&i) {
                if !partly && !v.kept.ways.is_empty() {
                    (v.kept, v.undressed) = (Kept::default(), true)
                }
                continue;
            }
            let Some(l) = v.laid.as_ref().filter(|l| l.shown.leg.road()) else { continue };
            let Some((b, ride)) = l.body.as_ref().and_then(|b| Some((b, b.ride?))) else { continue };
            let front = b.rear + l.shown.leg.of.make.length();
            let under =
                [Some(ride.now), ride.behind.filter(|_| b.rear < 0.), ride.next.filter(|_| front > ride.length)];
            let leg = &l.shown.leg;
            let ways = [leg.way.as_ref(), leg.behind.as_ref(), leg.ahead(), l.shown.came.as_ref()];
            for w in ways.into_iter().flatten().filter(|w| under.contains(&Some(w.number()))) {
                if w.key.is_none() || v.kept.ways.iter().any(|k| k.key == w.key) {
                    continue;
                }
                if !w.on_road && !v.kept.plain && !roads.get_or_insert_with(roads::shared).is_off(w) {
                    (v.kept.plain, v.undressed) = (true, true)
                }
                v.kept.ways.push(w.clone())
            }
        }
    }

    fn seat(&self, q: &Seat) -> Option<Seated> {
        let v = self.vehicles.iter().find(|v| v.id == q.id)?;
        let s = v.shown.as_ref()?;
        let held = self.traffic.held.get(&v.id).cloned().unwrap_or_default();
        let (mut leg, mut f, mut came) = (s.leg.clone(), s.f, s.came.clone());
        if q.ahead > 0. {
            let now = self.now.or_else(|| leg.anchor.map(|a| a[0])).unwrap_or(leg.dep);
            let next = v.record.as_ref().and_then(|r| r.at(now + q.ahead));
            let next = next.filter(|n| !n.stands() && n.from == leg.to && leg.stands());
            let (onward, at) = Forecast {
                shown: Some((s.f, s.speed)),
                ahead: q.ahead,
                len: leg.metres(),
                time: leg.time(now),
                standing: leg.stands(),
                onward: next.as_ref().map(|n| n.time(now)),
            }
            .at();
            f = at;
            if let Some(n) = next.filter(|_| onward) {
                came = came.or_else(|| leg.behind.clone());
                leg = n
            }
        }
        let plan = leg.plan(f, came.as_ref());
        let pan = s.change.map(|_| [s.at, s.eye()]);
        let right = held.aside + s.beside;
        let mark = || match q.ahead > 0. {
            true if s.beside != 0. => Shown::put(leg.clone(), f, 0.).beside(s.beside).at,
            true => leg.marker(f, came.as_ref()),
            false => s.eye(),
        };
        let Some(b) = plan.body(held.back - q.metres, 0., 0., None, false) else {
            let at = mark();
            return Some(Seated {
                at,
                middle: at,
                toward: at,
                right: 0.,
                pan: None,
                metres: 0.,
                under: false,
                ride: None,
            });
        };
        let camera = Camera { at: b.middle, toward: b.toward, right, rope: None, share: 0., pan };
        Some(Seated {
            at: if self.badges && q.metres == 0. { mark() } else { camera.at() },
            middle: b.middle,
            toward: b.toward,
            right,
            pan,
            metres: b.rear + plan.len / 2.,
            under: b.bed.is_under(b.rear + plan.len / 2., [b.middle, b.toward]),
            ride: b.ride,
        })
    }

    /// What is known of one that stands somewhere: as it was laid last.
    pub(super) fn stands(&mut self, id: &str) -> Option<Stands<'_>> {
        let v = self.vehicles.iter_mut().find(|v| v.id == id)?;
        let l = v.laid.as_ref()?;
        let of = &l.shown.leg.of;
        let body = l.body.as_ref().filter(|b| !b.cars.is_empty());
        Some(Stands {
            make: &of.make,
            mode: of.mode,
            at: l.shown.at,
            cars: body.map_or(&[], |b| &b.cars),
            seen: body.map_or([0, 0], |b| b.seen),
            up: &mut v.up,
        })
    }

    fn body(&self, q: &Stretch) -> Option<Body> {
        let v = self.vehicles.iter().find(|v| v.id == q.id)?;
        let s = v.shown.as_ref()?;
        let mut plan = s.leg.plan(q.f.unwrap_or(s.f), s.came.as_ref());
        let held = self.traffic.held.get(&v.id).filter(|_| q.f.is_none());
        if let Some(len) = q.len {
            (plan.len, plan.parts) = (len, vec![])
        }
        let ahead = if q.look { look(held.map_or(s.speed, |h| h.speed)) } else { 0. };
        plan.body(held.map_or(0., |h| h.back), ahead, 0., None, false)
    }
}

/// What a step found, for pacing the next one.
struct Watch<'a> {
    pace: &'a Pace,
    view: Option<&'a Bounds>,
    reduced: bool,
    visible: bool,
    moving: bool,
    speed: f64,
    event: i64,
    arrival: i64,
    far: i64,
}
impl<'a> Watch<'a> {
    fn new(pace: &'a Pace, q: &'a Picture) -> Self {
        let never = i64::MAX;
        let view = q.view.as_ref();
        let (event, arrival, far) = (never, never, never);
        Self { pace, view, reduced: q.reduced, visible: false, moving: false, speed: 0., event, arrival, far }
    }
    /// One that is not in view: the next step is due when it can have come there at the earliest. `leaves`: in so many seconds.
    fn expect(&mut self, at: Place, rail: bool, pad: f64, leaves: f64) {
        if let Some(view) = self.view {
            let away = (metres_outside(view, at, &[]) - pad).max(0.);
            self.far = self.far.min(((leaves + away / FASTEST[usize::from(!rail)]) * 1000.) as i64)
        }
    }
    /// `goes`: metres a second, while it moves; `wait`: seconds until it leaves; `age`: since it was heard of.
    fn note(
        &mut self,
        in_view: bool,
        is_focus: bool,
        goes: Option<f64>,
        (at, cars): (Place, &[[Place; 2]]),
        wait: Option<f64>,
        age: f64,
    ) {
        if !in_view {
            return;
        }
        self.visible = true;
        let Some(speed) = goes else {
            let next =
                [wait.map(|w| w.max(0.)).filter(|&w| w > 0.).map(|w| w.max(0.1)), Some(PALE - age), Some(GONE - age)];
            for s in next.into_iter().flatten().filter(|&s| s > 0.) {
                self.event = self.event.min((s * 1000.).ceil() as i64)
            }
            return;
        };
        // What can be seen while the camera rests: the view and the reach of a badge over its edge.
        let outside = |b: Option<&Bounds>| match (b, self.pace.edge) {
            (Some(b), Some(edge)) if !is_focus => (metres_outside(b, at, cars) - edge).max(0.),
            _ => 0.,
        };
        let out = outside(self.view);
        let away = if self.pace.open.is_some() { outside(self.pace.open.as_ref()) } else { out };
        if away > 0. {
            // It comes by itself: the next step is due when it can have reached the edge.
            let ms = (away / (speed * 1.5).max(4.) * 1000.) as i64;
            self.arrival = self.arrival.min(if out <= 0. { ms.min(500) } else { ms })
        } else {
            self.moving = true;
            self.speed = self.speed.max(speed)
        }
    }
    fn wait(&self, active: bool) -> i64 {
        let or = |x: i64| if x == i64::MAX { -1 } else { x };
        Delay {
            running: self.pace.running,
            reduced: self.reduced,
            active,
            visible: self.visible,
            moving: self.moving,
            speed: self.speed,
            scale: self.pace.scale,
            event: or(self.event),
            follow: self.pace.follow,
            arrival: or(self.arrival),
            far: or(self.far),
        }
        .ms()
    }
}

/// The box to ask the engine for.
#[derive(Deserialize)]
pub struct Cover {
    /// South, west, north, east of what is looked at; `had`: the last answer.
    view: Bounds,
    had: Option<(Bounds, f64)>,
    /// Whoever looks at it goes somewhere: the vehicles round them are needed well before they are seen.
    #[serde(default)]
    goes: bool,
}
impl Cover {
    /// The engine refuses more, corner to corner (km); a little is left for rounding.
    const MOST: f64 = 119.;
    pub fn ask(&self) -> Value {
        let km = |[s, w, n, e]: Bounds| dist_m([s, w].into(), [n, e].into()) / 1000.;
        let grown = |b: Bounds, m: f64| {
            let (a, c) = (offset([b[0], b[1]].into(), -m, -m), offset([b[2], b[3]].into(), m, m));
            [a.lat, a.lon, c.lat, c.lon]
        };
        let holds = |a: &Bounds, b: Bounds| a[0] <= b[0] && a[1] <= b[1] && a[2] >= b[2] && a[3] >= b[3];
        let [s, w, n, e] = self.view;
        let size = km(self.view);
        if !(s < n && w < e && s >= -90. && n <= 90. && w >= -180. && e <= 180.) || size > Self::MOST {
            return Value::Null;
        }
        // (a city's vehicles are not kept coming for a single stop)
        let need = if self.goes { grown(self.view, 1800.) } else { self.view };
        if let Some((had, _)) = self.had.as_ref().filter(|(b, was)| size >= 0.55 * was && holds(b, need)) {
            return json!({"box":had,"size":self.had.as_ref().map(|h| h.1),"same":true});
        }
        let pad = |share: f64| {
            let (y, x) = ((n - s) * share, (e - w) * share);
            [(s - y).max(-90.), (w - x).max(-180.), (n + y).min(90.), (e + x).min(180.)]
        };
        let mut asked = [0.35, 0.175, 0.0875].map(pad).into_iter().find(|&b| km(b) <= Self::MOST).unwrap_or(self.view);
        if self.goes {
            let b = grown(self.view, 3500.);
            let both = [asked[0].min(b[0]), asked[1].min(b[1]), asked[2].max(b[2]), asked[3].max(b[3])];
            if km(both) <= Self::MOST {
                asked = both
            }
        }
        json!({"box":asked,"size":size,"same":false})
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(q: Value) -> Value {
        let reply = crate::answer(&json!({"vehicle-map":q}).to_string());
        let out: Value = serde_json::from_str(&reply).unwrap();
        assert!(out.get("wrong").is_none(), "{reply}");
        out["is"].clone()
    }
    struct Map(Value);
    impl Map {
        fn new() -> Self {
            Self(ask(json!({"fleet":[0,"open"]})))
        }
        fn ask(&self, q: Value) -> Value {
            ask(json!({"fleet":[self.0,q]}))
        }
        fn put(&self, rows: Value) {
            self.ask(json!({"put":{"rows":rows,"clock":0}}));
        }
        fn step(&self, now: f64, clock: f64) -> Value {
            self.ask(json!({"step":{"now":now,"clock":clock}}));
            self.ask(json!({"shown":null}))
        }
        fn place(&self, clock: f64) -> Value {
            self.ask(json!({"place":{"clock":clock,"zoom":17}}))
        }
    }
    impl Drop for Map {
        fn drop(&mut self) {
            self.ask(json!("close"));
        }
    }
    fn way(points: &[[f64; 2]]) -> Value {
        let r = ask(json!({"register":{"points":points}}));
        json!({"id":r[0],"start":0.,"end":1.})
    }
    fn num(v: &Value) -> f64 {
        v.as_f64().unwrap_or_else(|| panic!("{v}"))
    }
    /// One that needs a hundred seconds for a kilometre to the east.
    fn bus(id: &str) -> Value {
        json!({"id":id,"mode":3,"from":[47,7],"to":[47,7.01],"seq":2,"dep":0,"arr":100,
            "motion":{"accel":0,"brake":0,"cruise":0,"lenM":1000}})
    }

    #[test]
    fn a_late_one_slows_down_and_reduced_motion_takes_it_where_it_is() {
        let map = Map::new();
        map.put(json!([bus("a")]));
        assert_eq!(map.step(50., 0.)["a"]["f"], 0.5);
        let was = map.step(50.5, 0.5)["a"].clone();
        let mut late = bus("a");
        (late["dep"], late["arr"]) = (json!(40), json!(140));
        map.put(json!([late]));
        let now = map.step(51., 1.)["a"].clone();
        assert!(num(&now["f"]) > num(&was["f"]), "never back: {now}");
        assert_eq!(num(&was["speed"]) - num(&now["speed"]), 1., "it brakes at 2 m/s2");
        let q = json!({"step":{"now":51,"clock":1.5,"reduced":true}});
        map.ask(q);
        assert!((num(&map.ask(json!({"shown":["a"]}))["a"]["f"]) - 0.11).abs() < 1e-9);
    }

    /// 400 m in degrees to the north.
    const STOP: f64 = 400. / 111_195.;
    /// A tram on a line to the north: every 400 m a stop, a minute to the next one, 15 s there. As the engine tells of it at `t`.
    fn tram(ways: &[Value], t: f64) -> Value {
        let lat = |k: usize| 46. + STOP * k as f64;
        let hop = |k: usize| {
            let dep = k as f64 * 75.;
            json!({"to":[lat(k + 1),7],"seq":k + 1,"dep":dep,"arr":dep + 60.,"way":ways[k],
                "motion":{"lenM":400,"accel":1.2,"brake":1.2,"cruise":7.7}})
        };
        let k = (t / 75.) as usize;
        let mut row = hop(k);
        row["from"] = json!([lat(k), 7]);
        if t % 75. >= 60. {
            let at = json!([lat(k + 1), 7]);
            row = json!({"from":at,"to":at,"seq":k + 1,"arr":k as f64 * 75. + 60.,"dep":(k as f64 + 1.) * 75.})
        }
        (row["id"], row["mode"], row["onward"]) = (json!("a"), json!(2), hop(k + 1));
        row
    }
    /// As a phone asks: an answer every 15 s, a picture when the one before says so, and none while the map is covered.
    /// For each picture when it is, and how many metres north of the first stop the tram is and should be.
    fn watched(view: [f64; 4], covered: std::ops::Range<f64>) -> Vec<[f64; 3]> {
        let lat = |k: usize| 46. + STOP * k as f64;
        let ways: Vec<_> = (0..9).map(|k| way(&[[lat(k), 7.], [lat(k + 1), 7.]])).collect();
        let (map, right) = (Map::new(), Map::new());
        let (mut t, mut answer, mut seen) = (1., 0., vec![]);
        while t < 450. {
            if t >= answer {
                for m in [&map, &right] {
                    let known = json!({"id":"a","at":[46,7]});
                    m.ask(json!({"answer":{"scope":"m","time":t,"clock":t,"at":[46,7],"rows":[known]}}));
                    m.ask(json!({"put":{"rows":[tram(&ways, t)],"clock":t}}));
                }
                answer = t + 15.
            }
            if covered.contains(&t) {
                t = answer.min(covered.end);
                continue;
            }
            let pace = json!({"running":true,"scale":2,"edge":20,"open":view});
            let picture = json!({"clock":t,"zoom":17,"view":view,"pad":120,"ahead":true,"pace":pace});
            let wait = num(&map.ask(json!({"frame":[{"now":t,"clock":t,"view":view}, picture]}))["wait"]);
            // (with reduced motion each is where its times have it)
            right.ask(json!({"step":{"now":t,"clock":t,"reduced":true}}));
            let at = |m: &Map| (num(&m.ask(json!({"shown":null}))["a"]["at"][0]) - 46.) * 111_195.;
            seen.push([t, at(&map), at(&right)]);
            let next = if wait < 0. { answer } else { answer.min(t + wait.max(33.) / 1000.) };
            t = if t < covered.start { next.min(covered.start) } else { next }
        }
        seen
    }

    #[test]
    fn one_comes_into_view_when_it_is_there_though_nothing_else_is_seen() {
        let [south, north] = [5.1, 5.6].map(|k| 46. + STOP * k);
        let seen = watched([south, 6.998, north, 7.002], 0. ..0.);
        let [t, is, should] = *seen.iter().find(|s| s[2] >= 5.1 * 400.).unwrap();
        assert!(should - is < 10., "{:.0} m behind as it comes into view at {t:.0} s", should - is);
        // (it takes some 300 s until it is near: no more than a picture every other second on average)
        let before = seen.iter().filter(|s| s[2] < 4. * 400.).count();
        assert!(before < 150, "{before} pictures of an empty street");
    }

    #[test]
    fn it_is_where_it_should_be_when_the_map_is_seen_again() {
        // Away from the middle of a hop on: until it is further on there, at the stop, on the next hop and the one after.
        for back in [45., 65., 110., 170.] {
            let seen = watched([45.99, 6.99, 46.06, 7.01], 20. ..back);
            let [t, is, should] = *seen.iter().find(|s| s[0] >= back).unwrap();
            assert!((should - is).abs() < 10., "covered from 20 to {t:.0} s: {:.0} m behind", should - is);
        }
    }

    #[test]
    fn it_ends_its_hop_stands_and_leaves_on_the_next_one() {
        let map = Map::new();
        let north = way(&[[47., 7.], [47.01, 7.]]);
        let east = way(&[[47.01, 7.], [47.01, 7.02]]);
        map.put(json!([{"id":"a","mode":2,"from":[47,7],"to":[47.01,7],"seq":2,"dep":0,"arr":100,"way":north,
            "onward":{"to":[47.01,7.02],"seq":3,"dep":120,"arr":220,"way":east},
            "make":{"parts":[20.,20.],"gap":1.,"width":2.3}}]));
        let mut last = 0.;
        let mut hops = vec![];
        for k in 0..600 {
            let t = 90. + 0.1 * f64::from(k);
            let s = map.step(t, t - 90.)["a"].clone();
            let way = num(&s["seq"]) + num(&s["f"]) + if s["stands"] == true { 1. } else { 0. };
            assert!(way >= last - 1e-9, "at {t}: {s}");
            last = way;
            let hop = (s["seq"].clone(), s["stands"].clone());
            if hops.last() != Some(&hop) {
                hops.push(hop)
            }
            // Its rear end comes round the corner after it.
            let row = map.place(t - 90.)["rows"][0].clone();
            assert_eq!(row["cars"].as_array().unwrap().len(), 2, "{row}");
            if t > 121. && t < 122. {
                assert!(num(&row["cars"][0][0][0]) < 47.01 && num(&row["cars"][1][1][1]) > 7., "{row}")
            }
        }
        assert_eq!(hops, [(json!(2), json!(false)), (json!(2), json!(true)), (json!(3), json!(false))]);
    }

    /// A train that is told to come in at another platform.
    fn platforms(f: f64) -> (Value, Value) {
        let map = Map::new();
        let mut a = way(&[[46., 7.], [46.09, 7.]]);
        let mut b = way(&[[46., 7.], [46.0899, 7.0005]]);
        (a["key"], a["laid"], a["sides"]) = (json!(1), json!([1, 1]), json!([null, [46.09, 7.]]));
        (b["key"], b["laid"], b["sides"]) = (json!(1), json!([1, 2]), json!([null, [46.0899, 7.0005]]));
        let train =
            |w: &Value, to: Value| json!({"id":"a","mode":1,"from":[46,7],"to":to,"seq":2,"dep":0,"arr":1000,"way":w});
        map.put(json!([train(&a, json!([46.09, 7.]))]));
        map.step(f * 1000., 0.);
        map.put(json!([train(&b, json!([46.0899, 7.0005]))]));
        let first = map.step(f * 1000. + 0.1, 0.1)["a"].clone();
        // (the other way is shorter: it goes over once it is not further back on that)
        for k in 2..50 {
            map.step(f * 1000. + 0.1 * f64::from(k), 0.1 * f64::from(k));
        }
        (first, map.step(f * 1000. + 5., 5.)["a"].clone())
    }
    #[test]
    fn another_platform_is_taken_well_before_it_and_not_on_its_points() {
        let (_, early) = platforms(0.5);
        assert!(num(&early["at"][1]) > 7.0001, "over there by now: {early}");
        let (first, late) = platforms(0.97);
        assert_eq!(first["change"], Value::Null);
        assert_eq!(late["at"][1], 7., "it keeps to its track: {late}");
    }

    #[test]
    fn a_jump_fades_out_and_in_and_does_not_drag_the_camera() {
        let map = Map::new();
        map.put(json!([bus("a")]));
        map.step(10., 0.);
        let mut far = bus("a");
        (far["dep"], far["arr"]) = (json!(-80), json!(20));
        map.put(json!([far]));
        let out = map.step(10.1, 0.1)["a"].clone();
        assert_eq!((&out["change"], &out["strength"]), (&json!(0.), &json!(1.)));
        assert!(num(&out["f"]) < 0.11);
        let mut strengths = vec![];
        let mut at = vec![];
        for k in 1..8 {
            let s = map.step(10.1 + 0.1 * f64::from(k), 0.1 + 0.1 * f64::from(k))["a"].clone();
            strengths.push(num(&s["strength"]));
            at.push(num(&s["f"]));
            assert_eq!(s["eye"], s["at"], "300 m are too far to glide");
        }
        assert!(strengths[1] < 0.4 && strengths[6] == 1., "{strengths:?}");
        assert!(at[0] < 0.12 && at[6] > 0.9, "{at:?}");
        // Nobody saw it for a while: it is just there.
        let mut back = bus("a");
        (back["dep"], back["arr"]) = (json!(15), json!(115));
        back["seq"] = json!(9);
        map.put(json!([back]));
        assert_eq!(map.step(60., 40.)["a"]["change"], Value::Null);
    }

    fn trams(ids: &[&str]) -> Value {
        let back = way(&[[46., 6.99], [46., 7.]]);
        let next = way(&[[46., 7.], [46., 7.01]]);
        let row = |(i, id): (usize, &&str)| {
            json!({"id":id,"mode":2,"from":[46,7],"to":[46,7],"seq":4,"dep":30 * (i + 1),"behind":back,
                "onward":{"to":[46,7.01],"seq":5,"dep":30 * (i + 1),"arr":30 * (i + 1) + 60,"way":next},
                "make":{"parts":[20.,20.],"width":2.3}})
        };
        json!(ids.iter().enumerate().map(row).collect::<Vec<_>>())
    }
    #[test]
    fn three_trams_queue_in_departure_order_and_respect_levels() {
        let map = Map::new();
        map.put(trams(&["a", "b", "c"]));
        map.step(0., 0.);
        let middle = |row: &Value| (num(&row["cars"][0][0][1]) + num(&row["cars"][1][1][1])) / 2.;
        let placed = map.place(0.);
        let metre = 1. / (111195. * 46_f64.to_radians().cos());
        for i in 1..3 {
            let gap = (middle(&placed["rows"][i - 1]) - middle(&placed["rows"][i])) / metre;
            assert!((gap - 43.).abs() < 0.3, "{gap}");
            assert!((num(&placed["rows"][i]["lie"]["back"]) - 43. * i as f64).abs() < 0.3);
        }
        // The host is asked where two could be over each other, and only then.
        let map = Map::new();
        map.put(trams(&["a", "b"]));
        map.step(0., 0.);
        let mut q = json!({"clock":0,"zoom":17,"check":true});
        let checks = map.ask(json!({"place":q}));
        assert_eq!(checks["checks"][0][0]["id"], "a");
        assert!(checks["rows"].is_null());
        q["levels"] = json!([[{"sea":410.},{"sea":420.}]]);
        assert_eq!(map.ask(json!({"place":q}))["rows"][1]["lie"]["back"], 0.);
    }

    /// One of 100 m that stands `f` of the way along a line of Zürich's, as the engine sent that.
    fn train(id: &str, path: &str, mode: i32, f: f64) -> Value {
        let points = crate::geo::decode(path);
        let [from, to] = [points[0], points[points.len() - 1]];
        let points: Vec<_> = points.iter().map(|p| [p.lat, p.lon]).collect();
        json!({"id":id,"mode":mode,"from":from,"to":to,"seq":1,"dep":0,"arr":1000,"anchor":[0,f],"way":way(&points),
            "make":{"parts":[25.,25.,25.,25.],"width":2.8}})
    }
    /// The S6 comes up out of its tunnel at Stadelhofen, and the S18 runs in the open over it.
    const S6: &str = "}ra`Heffs@_@R_Av@}@fA}@|Ao@~AaB`G]vAaArFgAnHUnA]pA_@hAc@bAc@z@";
    const S18: &str = "sua`Hshfs@q@fAe@dAWx@a@zBSv@mC`J";

    #[test]
    fn a_train_knows_which_of_its_cars_are_in_a_tunnel() {
        let tunnel = |path: &str, mode: i32, f: f64| {
            let map = Map::new();
            map.put(json!([train("a", path, mode, f)]));
            map.step(0., 0.);
            let row = map.place(0.)["rows"][0].clone();
            let seat = map.ask(json!({"seat":{"id":"a"}}));
            let cars: Vec<bool> = row["tunnel"].as_array().map_or(vec![], |t| t.iter().map(|v| v == true).collect());
            assert!(cars.is_empty() || cars.len() == row["cars"].as_array().unwrap().len());
            (cars.iter().filter(|c| **c).count(), seat["under"] == true)
        };
        let all: Vec<_> = (1..20).map(|i| tunnel(S6, 1, f64::from(i) / 20.)).collect();
        assert!(all.contains(&(4, true)) && all.contains(&(0, false)), "{all:?}");
        assert!(all.iter().any(|t| (1..4).contains(&t.0)), "half in and half out: {all:?}");
        for i in 1..20 {
            assert_eq!(tunnel(S18, 1, f64::from(i) / 20.), (0, false), "the one in the open");
            assert_eq!(tunnel(S6, 2, f64::from(i) / 20.), (0, false), "a tram in the street above");
            assert_eq!(tunnel(S6, 3, f64::from(i) / 20.), (0, false), "a bus");
        }
    }
    #[test]
    fn a_surveyed_way_knows_its_own_tunnels() {
        let under = |mode: i32, levels: Value| {
            let line = json!([[46., 7.], [46., 7.01], [46., 7.02], [46., 7.03]]);
            let id = ask(json!({"register":{"points":line,"levels":levels}}))[0].clone();
            let seen = |f: f64| {
                let map = Map::new();
                let mut v = train("a", S6, mode, f);
                v["way"] = json!({"id":id,"start":0.,"end":1.});
                map.put(json!([v]));
                map.step(0., 0.);
                map.place(0.)["rows"][0]["tunnel"].as_array().map_or(0, |t| t.iter().filter(|v| **v == true).count())
            };
            [0.2, 0.5, 0.8].map(seen)
        };
        assert_eq!(under(1, json!([0, 2, 1, 0])), [0, 4, 0]);
        assert_eq!(under(1, json!([1, 1, 1, 1])), [4, 4, 4]);
        assert_eq!(under(1, json!([1, 1])), [0, 0, 0], "of another line");
        assert_eq!(under(1, json!(null)), [0, 0, 0]);
    }
    #[test]
    fn one_in_a_tunnel_does_not_wait_for_one_above_it() {
        let back = |rows: &Value| rows.as_array().unwrap().iter().map(|r| num(&r["lie"]["back"])).sum::<f64>();
        for f in [0.3, 0.35, 0.4] {
            let meet = || {
                let at = crate::geo::Line::new(crate::geo::decode(S6)).at_km(0.731 * f + 0.04).unwrap();
                let over = [(-300., -200.), (300., 200.)].map(|(x, y)| offset(at, x, y));
                let map = Map::new();
                map.put(json!([train("a", S6, 1, f), train("b", &crate::geo::encode(&over), 1, 0.5)]));
                map.step(0., 0.);
                map
            };
            assert_eq!(back(&meet().place(0.)["rows"]), 0.);
            // A host that has them at one height knows better.
            let map = meet();
            let mut q = json!({"clock":0,"zoom":17,"check":true});
            assert_eq!(map.ask(json!({"place":q}))["checks"].as_array().unwrap().len(), 1);
            q["levels"] = json!([[{"sea":410.},{"sea":410.}]]);
            assert!(back(&map.ask(json!({"place":q}))["rows"]) > 0.);
            q["levels"] = json!([[{"sea":410.}, {}]]);
            assert_eq!(back(&meet().ask(json!({"place":q}))["rows"]), 0.);
        }
    }

    #[test]
    fn the_others_wait_for_the_one_a_phone_is_in() {
        let map = Map::new();
        let rows = trams(&["a", "b"]);
        map.put(rows.clone());
        let own = json!({"record":rows[1],"f":0.,"speed":0.});
        map.ask(json!({"step":{"now":0,"clock":0,"own":own}}));
        let placed = map.place(0.);
        assert_eq!(placed["rows"][1]["lie"]["back"], 0.);
        assert!(num(&placed["rows"][0]["lie"]["back"]) > 41.);
        // It is put elsewhere: out where it was, in where the phone is, and the camera glides along.
        let at = |t: f64, jumped: bool| {
            let own = json!({"record":bus("b"),"f":0.5,"speed":10.,"jumped":jumped});
            map.ask(json!({"step":{"now":t,"clock":t,"own":own}}));
            map.ask(json!({"shown":["b"]}))["b"].clone()
        };
        assert_eq!(at(1., true)["seq"], 4);
        let after = at(1.4, false);
        assert_eq!((&after["seq"], &after["f"]), (&json!(2), &json!(0.5)));
        assert!(num(&after["strength"]) < 0.5);
        assert_eq!(at(1.7, false)["change"], Value::Null);
        // It lasts while it is held, however old the answers are.
        let held = json!({"at":[46,7],"clock":2,"rows":[],"hold":["b"]});
        assert_eq!(map.ask(json!({"answer":held}))["keep"], json!(["a", "b"]));
        let gone = map.ask(json!({"step":{"now":500,"clock":500}}));
        assert_eq!(gone["gone"], json!(["a"]));
    }

    #[test]
    fn the_middle_of_the_one_a_phone_is_in_is_where_the_phone_has_it() {
        let map = Map::new();
        let mut tram = bus("a");
        (tram["mode"], tram["make"]) = (json!(2), json!({"parts":[42.],"gap":1.,"width":2.3}));
        (tram["way"], tram["marks"]) = (way(&[[47., 7.], [47., 7.01]]), json!([[47, 7], [47, 7.01], null]));
        map.put(json!([tram]));
        let at = |row: &Value, f: f64| {
            let own = json!({"record":row,"f":f,"speed":5.});
            map.ask(json!({"put":{"rows":[row],"clock":0}}));
            map.ask(json!({"step":{"now":50,"clock":1,"own":own}}));
            let ends = map.place(1.)["rows"][0]["cars"][0].clone();
            let [a, b] = [0, 1].map(|i| serde_json::from_value(ends[i].clone()).unwrap());
            crate::geo::dist_m(crate::geo::between(a, b, 0.5), [47., 7.].into())
        };
        let whole = crate::geo::dist_m([47., 7.].into(), [47., 7.01].into());
        for f in [0.05, 0.5, 0.95] {
            assert!((at(&tram, f) - f * whole).abs() < 0.2, "{f}: {} of {whole}", at(&tram, f))
        }
        // A train's middle can come no nearer to a buffer ten metres beyond the stop than half its length.
        (tram["mode"], tram["make"]) = (json!(1), json!({"parts":[100.],"gap":1.,"width":2.8}));
        tram["way"]["after"] = json!(10);
        for f in [0.5, 0.9, 0.94, 1.] {
            let (there, f) = (at(&tram, f), (f * whole).min(whole - 40.));
            assert!((there - f).abs() < 0.2, "{f}: {there} of {whole}")
        }
    }

    #[test]
    fn a_train_runs_at_its_likely_times() {
        let mut train = bus("a");
        (train["mode"], train["dep"], train["arr"]) = (json!(1), json!(1000), json!(1600));
        train["motion"] = json!({"accel":0.5,"brake":0.6,"cruise":30,"lenM":12_000});
        let mut likely = train.clone();
        likely["id"] = json!("b");
        likely["likely"] = json!({"category":"IC"});
        let mut other = likely.clone();
        (other["id"], other["mode"]) = (json!("c"), json!(3));
        let at = |now: f64| {
            let map = Map::new();
            map.put(json!([train, likely, other]));
            map.step(now, 0.)
        };
        let early = at(1010.);
        assert!(num(&early["a"]["f"]) > 0. && num(&early["b"]["f"]) == 0. && num(&early["c"]["f"]) > 0.);
        assert_eq!(num(&at(1580.)["b"]["f"]), 1.);
    }

    /// A ride in a tram past a stop, 60 pictures a second: it brakes from 10 m/s with 1 m/s2, its cab stands at the mark for three
    /// seconds, and it leaves as fast. Its track is known better from `known` on, nine metres beside. How many pictures of it fade.
    /// `laid`: it is on a track already, and that is known better at `known`.
    fn past_a_stop(known: f64, laid: bool, reduced: bool) -> usize {
        let map = Map::new();
        let half = 21.;
        let mut tram = bus("t");
        (tram["mode"], tram["make"]) = (json!(2), json!({"parts":[42.],"gap":1.,"width":2.3}));
        map.put(json!([tram]));
        let at = |lat: f64, lon: f64| Place { lat, lon };
        let metre = dist_m(at(47., 7.), at(47., 7.01));
        let north = |metres: f64| 47. + metres / 111_195.;
        let sent = if laid { json!([1, 1]) } else { Value::Null };
        let ways = [(0., sent), (9., json!([2, 2]))].map(|(beside, laid)| {
            [7., 7.01].map(|lon| {
                let mut w = way(&[[north(beside), lon], [north(beside), lon + 0.01]]);
                (w["key"], w["laid"]) = (json!(if lon == 7. { 1 } else { 2 }), laid.clone());
                w
            })
        });
        let ride = |t: f64| match t {
            t if t < 10. => (metre - half - (10. - t).powi(2) / 2., 10. - t),
            t if t < 13. => (metre - half, 0.),
            t => (metre - half + (t - 13.).powi(2) / 2., t - 13.),
        };
        let mut fades = 0;
        let mut last: Option<(Place, f64)> = None;
        let mut aside = 0.;
        for k in 0..1380 {
            let t = f64::from(k) / 60.;
            let (on, speed) = ride(t);
            let [first, second] = &ways[usize::from(t >= known)];
            let mut record = tram.clone();
            let f = if on <= metre {
                (record["way"], record["marks"]) = (first.clone(), json!([null, [47, 7.01], null]));
                record["onward"] = json!({"to":[47,7.02],"seq":3,"dep":120,"arr":220,"way":second});
                on / metre
            } else {
                (record["from"], record["to"], record["seq"]) = (json!([47, 7.01]), json!([47, 7.02]), json!(3));
                (record["way"], record["behind"]) = (second.clone(), first.clone());
                record["marks"] = json!([[47, 7.01], null, null]);
                on / metre - 1.
            };
            let own = json!({"record":record,"f":f,"speed":speed});
            map.ask(json!({"step":{"now":t,"clock":t,"own":own,"reduced":reduced}}));
            let shown = map.ask(json!({"shown":["t"]}))["t"].clone();
            let why = format!("known at {known}, now {t}, {on} m, {speed} m/s: {shown}");
            fades += usize::from(shown["change"].is_number());
            assert!((num(&shown["speed"]) - speed).abs() < 1e-9, "its speed. {why}");
            let car = map.place(t)["rows"][0]["cars"][0].clone();
            let drawn = (num(&car[0][1]) + num(&car[1][1])) / 2. - 7.;
            assert!((drawn / 0.01 * metre - on).abs() < 0.3, "drawn at {} m. {why}", drawn / 0.01 * metre);
            let beside = (num(&car[0][0]) - 47.) * 111_195.;
            let eye = at(num(&shown["eye"][0]), num(&shown["eye"][1]));
            if reduced {
                // (over a switch as it drives, and not at all while it stands)
                let gone = last.map_or(0., |(_, before)| on - before);
                assert!(
                    (-0.01..=SWITCH * gone + 0.01).contains(&(beside - aside)),
                    "{aside} m, then {beside} m beside. {why}"
                );
                aside = beside;
                assert_eq!(shown["eye"], shown["at"], "{why}")
            } else if let Some((was, on_before)) = last {
                assert!(dist_m(was, eye) < on - on_before + 1., "a camera leaps {} m. {why}", dist_m(was, eye))
            }
            last = Some((eye, on))
        }
        fades
    }

    #[test]
    fn it_brakes_stands_and_leaves_as_steadily_when_its_track_is_replaced() {
        // (while it brakes, stands, starts, and as it goes over to its next hop: at 19.475 in the same picture)
        for known in [4., 9.8, 11., 12.9, 14., 19.3, 19.475, 19.6] {
            for laid in [false, true] {
                let fades = past_a_stop(known, laid, false);
                assert!((30..=37).contains(&fades), "{fades} pictures of it fade, known at {known}, laid: {laid}");
                assert_eq!(past_a_stop(known, laid, true), 0, "less motion was asked for");
            }
        }
        assert_eq!(past_a_stop(99., false, false), 0);
    }

    #[test]
    fn the_one_a_phone_is_in_goes_over_to_a_better_track_unseen() {
        // Its track was measured since, so many metres beside the line it was sent with.
        let run = |metres: f64, theirs: bool| {
            let map = Map::new();
            let mut row = bus("t");
            row["mode"] = json!(1);
            map.put(json!([row]));
            let line = |lat: f64, laid: Value| {
                let mut w = way(&[[lat, 7.], [lat, 7.01]]);
                (w["key"], w["laid"]) = (json!(1), laid);
                w
            };
            let (sent, better) = (line(47., Value::Null), line(47. + metres / 111_195., json!([1, 2])));
            let mut last: Option<(f64, f64, f64, f64)> = None;
            let (mut changes, mut leap, mut pulled) = (0, 0_f64, 0_f64);
            for k in 0..120 {
                let t = f64::from(k) / 60.;
                let mut record = row.clone();
                record["way"] = if k < 30 { sent.clone() } else { better.clone() };
                // (thirty metres a second)
                let f = 0.2 + t * 30. / 759.;
                let own = json!({"record":record,"f":f,"speed":30.});
                let mut step = json!({"now":t,"clock":t});
                if theirs || k >= 30 {
                    step["own"] = own
                }
                map.ask(json!({"step":step}));
                let s = map.ask(json!({"shown":["t"]}))["t"].clone();
                let (at, eye) = (&s["at"], &s["eye"]);
                let now = (num(&at[0]), num(&at[1]), num(&eye[0]), num(&eye[1]));
                if let Some(was) = last.filter(|_| theirs) {
                    let far = |a: (f64, f64), b: (f64, f64)| {
                        dist_m(Place { lat: a.0, lon: a.1 }, Place { lat: b.0, lon: b.1 })
                    };
                    let seen = num(&s["strength"]);
                    leap = leap.max((far((was.0, was.1), (now.0, now.1)) - 0.6) * seen);
                    pulled = pulled.max(far((was.2, was.3), (now.2, now.3)) - 0.6)
                }
                changes += i32::from(s["change"].is_number());
                last = Some(now)
            }
            let end = last.unwrap();
            assert!((end.0 - 47. - metres / 111_195.).abs() < 1e-7, "it is on it at the end");
            (changes, leap, pulled)
        };
        let (changes, leap, pulled) = run(9., true);
        assert!((30..=37).contains(&changes), "{changes} pictures of it fade");
        assert!(leap < 0.7, "{leap} m to the side while it is seen");
        assert!(pulled < 1., "{pulled} m of the camera's in one picture");
        assert_eq!(run(1., true).0, 0, "a metre is nothing to hide");
        assert_eq!(run(9., false).0, 0, "one they have only just been found in comes to them");
    }

    #[test]
    fn without_motion_it_comes_to_a_better_track_only_as_it_drives() {
        // `led`: moved by itself with the camera, as on the iPhone, where that step says nothing of reduced motion.
        let run = |led: bool, whole: bool| {
            let map = Map::new();
            let mut row = bus("t");
            (row["mode"], row["make"]) = (json!(1), json!({"parts":[20.,20.],"width":2.9}));
            map.put(json!([row]));
            let line = |lat: f64, laid: Value| {
                let mut w = way(&[[lat, 7.], [lat, 7.01]]);
                (w["key"], w["laid"]) = (json!(1), laid);
                w
            };
            let (sent, better) = (line(47., Value::Null), line(47. + 9. / 111_195., json!([1, 2])));
            let far = |m: &Value| (num(&m["at"][0]) - 47.) * 111_195.;
            let (mut metres, mut aside, mut stood) = (100., 0., 0);
            // A picture a second: it stands for eight, and goes off.
            for k in 0..45 {
                let speed = f64::from((k - 8).clamp(0, 12));
                metres += speed;
                let mut record = row.clone();
                record["way"] = if k < 3 { sent.clone() } else { better.clone() };
                let mut own = json!({"record":record,"f":metres / 759.,"speed":speed});
                if whole {
                    own["reduced"] = json!(true)
                }
                let mut step = json!({"now":k,"clock":k,"own":own});
                step["reduced"] = json!(!whole);
                if led {
                    step["led"] = json!("t")
                }
                map.ask(json!({"step":step}));
                if led {
                    let one = json!({"now":k,"clock":k,"only":"t","own":own});
                    map.ask(json!({"step":one}));
                }
                let s = map.ask(json!({"shown":["t"]}))["t"].clone();
                assert!(s["change"].is_null() && s["at"] == s["eye"], "nothing fades or glides: {s}");
                assert_eq!(num(&s["speed"]), speed);
                let to = far(&s);
                assert!(
                    to - aside <= SWITCH * speed + 0.01 && to >= aside - 0.01,
                    "{aside} m, then {to} m at {speed} m/s"
                );
                stood += i32::from(speed == 0. && to.abs() < 0.01);
                // Its body lies where its place is, and a camera looks there.
                let row = map.place(f64::from(k))["rows"][0].clone();
                assert!((far(&row) - to).abs() < 0.05, "{} m, and its body {} m", to, far(&row));
                let seat = map.ask(json!({"seat":{"id":"t"}}));
                assert!((far(&seat) - to).abs() < 0.05, "a camera at {} m", far(&seat));
                aside = to
            }
            assert_eq!(stood, 9, "it stands where it stood");
            assert!((aside - 9.).abs() < 0.01, "it is on its track at the end: {aside} m");
        };
        run(false, false);
        run(true, false);
        run(false, true);
    }

    #[test]
    fn answers_forgive_two_misses_and_late_ones_are_not_heard() {
        let map = Map::new();
        let answer = |time: f64, ids: &[&str], more: Value| {
            let rows: Vec<_> = ids.iter().map(|id| json!({"id":id,"at":[47,7]})).collect();
            let mut q = json!({"scope":"map","time":time,"clock":time,"at":[47,7],"rows":rows});
            for (k, v) in more.as_object().into_iter().flatten() {
                q[k] = v.clone()
            }
            map.ask(json!({"answer":q}))
        };
        let none = Value::Null;
        assert_eq!(answer(10., &["a", "b", "#1"], none.clone())["show"], json!([0, 1, 2]));
        map.ask(json!({"put":{"clock":10,"rows":[bus("a"),bus("b"),bus("#1")]}}));
        assert_eq!(answer(9., &["c"], none.clone()), Value::Null, "an earlier one");
        assert_eq!(answer(20., &["a"], none.clone()), json!({"show":[0],"keep":["b"],"new":[],"guest":false}));
        assert_eq!(answer(20., &["a"], json!({"again":true}))["keep"], json!(["b"]), "that is no other answer");
        assert_eq!(answer(30., &["a"], none.clone())["keep"], json!(["b"]));
        assert_eq!(answer(40., &["a"], none.clone())["keep"], json!([]));
        answer(50., &["a", "b"], none.clone());
        map.ask(json!({"put":{"clock":50,"rows":[bus("b")]}}));
        let other = json!({"scope":"line"});
        assert_eq!(
            answer(45., &["a"], other),
            json!({"show":[0],"keep":[],"new":[],"guest":false}),
            "nobody was missed there"
        );
        let pale = |t: f64| map.ask(json!({"frame":[{"now":t,"clock":t},{"clock":t,"zoom":14}]}));
        assert_eq!(pale(89.)["rows"][0]["stale"], false);
        assert_eq!(pale(90.)["rows"][0]["stale"], true);
        assert_eq!(pale(165.), json!({"rows":[],"fastest":0.,"gone":["a"],"wait":null}));
    }

    #[test]
    fn the_nearest_are_shown_by_where_they_are_and_a_guest_has_its_place() {
        let map = Map::new();
        let row = |id: &str, north: f64, tier: u8| json!({"id":id,"at":[north,7.],"tier":tier});
        let answer = |more: Value| {
            let rows = json!([
                row("a", 47., 2),
                row("b", 47.1, 2),
                row("j", 47.02, 1),
                row("z", 48., 0),
                row("a", 47., 2),
                row("c", 49., 2)
            ]);
            let mut q = json!({"clock":0,"at":[47,7],"rows":rows,"limit":3});
            for (k, v) in more.as_object().into_iter().flatten() {
                q[k] = v.clone()
            }
            map.ask(json!({"answer":q}))
        };
        assert_eq!(answer(Value::Null)["show"], json!([3, 2, 0]));
        // One that is drawn elsewhere than its answer says counts from there.
        map.put(json!([{"id":"b","mode":3,"point":[47.,7.]},{"id":"a","mode":3,"point":[47.05,7.]}]));
        map.step(0., 0.);
        let nearer = answer(json!({"limit":4}));
        assert_eq!(nearer["show"], json!([3, 2, 1, 0]), "b is in the middle, a 5 km away");
        assert_eq!(
            answer(json!({"guest":{"id":"g"}})),
            json!({"show":[3, 2],"keep":[],"new":["z", "j", "g"],"guest":true})
        );
        assert_eq!(answer(json!({"guest":{"id":"z"}}))["guest"], false, "the answer has it");
        let over = answer(json!({"guest":{"id":"z","over":true},"limit":2}));
        assert_eq!(over, json!({"show":[2],"keep":[],"new":["j", "z"],"guest":true}));
        // A guest is as old as its place, whenever it came.
        map.ask(json!({"put":{"rows":[bus("z")],"clock":100,"since":10}}));
        assert_eq!(map.ask(json!({"step":{"now":129,"clock":101}}))["gone"], json!([]));
        assert_eq!(map.ask(json!({"step":{"now":130,"clock":102}}))["gone"], json!(["z"]));
        // One the host holds stays without any answer, though it is seen to be old.
        map.ask(json!({"put":{"rows":[bus("h")],"clock":100,"hold":["h"]}}));
        assert_eq!(map.step(900., 900.)["h"]["stale"], true);
    }

    #[test]
    fn far_ones_take_turns_and_one_at_rest_lies_as_it_did() {
        let map = Map::new();
        let mut near = bus("near");
        near["make"] = json!({"parts":[12.],"width":2.5});
        near["way"] = way(&[[47., 7.], [47., 7.01]]);
        let mut far = near.clone();
        (far["id"], far["from"], far["to"]) = (json!("far"), json!([46, 7]), json!([46, 7.01]));
        far["way"] = way(&[[46., 7.], [46., 7.01]]);
        map.put(json!([near, far]));
        let view = json!([46.995, 7., 47.005, 7.01]);
        let step = |t: f64, focus: Value| {
            map.ask(json!({"step":{"now":t,"clock":t,"view":view,"focus":focus}}));
            map.ask(json!({"shown":null}))
        };
        let was = step(10., Value::Null);
        let moved = |s: &Value, id: &str| s[id]["f"] != was[id]["f"];
        let turns = (0..8).filter(|k| moved(&step(10. + 0.1 * f64::from(*k), Value::Null), "far")).count();
        assert!((1..8).contains(&turns));
        assert!(moved(&step(12., json!("far")), "far"));
        let q = |slack: f64| json!({"place":{"clock":12,"zoom":17,"view":view,"slack":slack,"focus":"x"}});
        let first = map.ask(q(0.));
        assert_eq!(first["rows"].as_array().unwrap().len(), 1, "the far one is not drawn");
        assert_eq!(map.ask(q(0.))["rows"][0]["stamp"], first["rows"][0]["stamp"]);
        step(12.01, Value::Null);
        assert_eq!(map.ask(q(1.))["rows"][0]["cars"], first["rows"][0]["cars"]);
        assert!(map.ask(q(0.))["rows"][0]["stamp"] != first["rows"][0]["stamp"]);
    }

    #[test]
    fn a_camera_sees_where_it_will_be() {
        let map = Map::new();
        let mut a = bus("a");
        a["way"] = way(&[[47., 7.], [47., 7.02]]);
        (a["to"], a["motion"], a["make"]) = (json!([47, 7.02]), Value::Null, json!({"parts":[12.],"width":2.5}));
        map.put(json!([a]));
        let at = num(&map.step(50., 50.)["a"]["at"][1]);
        let seat = |ahead: f64, metres: f64| map.ask(json!({"seat":{"id":"a","ahead":ahead,"metres":metres}}));
        assert!((num(&seat(0., 0.)["at"][1]) - at).abs() < 1e-9);
        assert!((num(&seat(5., 0.)["at"][1]) - at - 0.001).abs() < 1e-6);
        let metre = 1. / (111195. * 47_f64.to_radians().cos());
        assert!((num(&seat(0., 4.)["at"][1]) - at - 4. * metre).abs() < 1e-7);
        assert_eq!(map.ask(json!({"seat":{"id":"b"}})), Value::Null);
        let spot = map.ask(json!("spots"))["a"].clone();
        assert!(num(&spot[1]) == at && (6. ..200.).contains(&num(&spot[2])), "{spot}");
        // From far away it is a badge, which is where its times have it.
        map.ask(json!({"place":{"clock":50,"zoom":14}}));
        assert_eq!(num(&seat(0., 0.)["at"][1]), at);
        let once = ask(json!({"once":{"row":a,"now":50}}));
        assert!((num(&once["mark"]["f"]) - 0.5).abs() < 1e-9 && once["moving"] == true);
        assert_eq!(once["body"]["cars"].as_array().unwrap().len(), 1);
    }

    #[test]
    fn a_box_is_kept_while_it_covers_the_view_and_is_never_too_large() {
        let cover = |view: [f64; 4], had: Value, goes: bool| ask(json!({"cover":{"view":view,"had":had,"goes":goes}}));
        let city = [46.94, 7.42, 46.96, 7.46];
        let first = cover(city, Value::Null, false);
        assert!((num(&first["box"][0]) - 46.933).abs() < 1e-9 && first["same"] == false);
        let had = json!([first["box"], first["size"]]);
        assert_eq!(cover([46.945, 7.425, 46.965, 7.465], had.clone(), false)["same"], true);
        assert_eq!(cover([46.95, 7.43, 46.97, 7.47], had.clone(), false)["same"], false);
        assert_eq!(cover([46.948, 7.435, 46.952, 7.445], had.clone(), false)["same"], false, "much nearer");
        assert_eq!(cover(city, had, true)["same"], false, "somebody who goes needs more round it");
        assert!(num(&cover(city, Value::Null, true)["box"][0]) < 46.91);
        let large = cover([46.5, 7., 47.3, 7.8], Value::Null, false);
        assert!(num(&large["box"][0]) > 46.4, "as much round it as is answered for: {large}");
        assert_eq!(cover([46., 6., 47.5, 9.], Value::Null, false), Value::Null);
        assert_eq!(cover([47., 7., 46., 8.], Value::Null, false), Value::Null);
    }

    #[test]
    fn a_host_is_told_when_the_next_step_is_worth_it() {
        let mut a = bus("a");
        a["onward"] = json!({"to":[47,7.02],"seq":3,"dep":130,"arr":230});
        let wait = |t: f64, view: Value, pace: Value| {
            let map = Map::new();
            map.put(json!([a]));
            let q = json!([{"now":t,"clock":0},{"clock":0,"zoom":15,"view":view,"pad":160,"ahead":true,"pace":pace}]);
            num(&map.ask(json!({"frame":q}))["wait"])
        };
        let (here, resting) = (json!([46.99, 6.99, 47.01, 7.02]), json!({"running":true,"scale":0.5,"edge":0.}));
        assert_eq!(wait(50., here.clone(), resting.clone()), 300., "1.5 points at 10 m/s");
        assert_eq!(wait(50., here.clone(), json!({"running":false,"scale":0.5})), -1.);
        assert_eq!(wait(50., here.clone(), json!({"running":true,"scale":0.5,"follow":true})), 33.);
        // It stands: at its next departure, or when it grows pale.
        assert_eq!(wait(110., here.clone(), resting.clone()), 20000.);
        // Under a sheet, and just beside the view.
        let open = json!({"running":true,"scale":0.5,"edge":0.,"open":[47.002, 6.99, 47.01, 7.02]});
        assert_eq!(wait(50.1, here, open), 500.);
        assert!(wait(50.2, json!([47.001, 6.99, 47.02, 7.02]), resting) > 500.);
    }

    /// The one test with the roads that all maps have.
    #[test]
    fn a_bus_waits_for_its_road_and_keeps_its_line_while_it_is_seen() {
        let told: Value = serde_json::from_str(include_str!("../../tests/roads/laid.json")).unwrap();
        let line = &told["ways"][0]["way"];
        let bus = |id: &str, key: u64| {
            let r = ask(json!({"register":{"points":line}}));
            let way = json!({"id":r[0],"start":0,"end":1,"key":key});
            let row = json!({"id":id,"mode":3,"from":line[0],"to":line[5],"seq":2,"dep":0,"arr":100,"way":way,
                "make":{"parts":[12.],"gap":0.,"width":2.5}});
            (row, r[0].clone())
        };
        // (a question without anything to it is sent as the generated clients send it)
        let roads = |q: Value| {
            let q = q.as_str().map_or(q.clone(), |name| json!({name:null}));
            let reply: Value = serde_json::from_str(&crate::answer(&json!({"roads":q}).to_string())).unwrap();
            reply.get("is").unwrap_or_else(|| panic!("{reply}")).clone()
        };
        let (at, tile) = (&line[1], &told["tile"]);
        let near = json!([num(&at[0]) - 1e-4, num(&at[1]) - 1e-4, num(&at[0]) + 1e-4, num(&at[1]) + 1e-4]);
        let tiles = |clock: f64| roads(json!({"tiles":{"zoom":17,"view":near,"at":at,"clock":clock,"loads":false}}));
        let see = |map: &Map, clock: f64, more: Value| {
            let pace = json!({"running":true,"scale":0.5,"edge":0.});
            let mut q = json!({"clock":clock,"zoom":17,"roads":true,"pace":pace});
            q.as_object_mut().unwrap().extend(more.as_object().cloned().unwrap_or_default());
            map.ask(json!({"place":q}))
        };
        let id = |placed: &Value| placed["rows"][0]["ride"]["now"].clone();
        roads(json!("forget"));

        let map = Map::new();
        let (a, raw) = bus("a", 90_001);
        map.put(json!([a]));
        map.step(50., 0.);
        assert_eq!(tiles(0.)["ask"], json!([]), "nobody sees one");
        let none = see(&map, 0., json!({}));
        assert_eq!(none["lay"], true, "the host is to look for tiles");
        assert_eq!(tiles(0.)["ask"][0]["tile"], *tile);
        assert_eq!(none["rows"], json!([]));
        assert!(num(&none["wait"]) <= 100., "{none}");
        assert_eq!(see(&map, 0., json!({"zoom":14}))["rows"].as_array().unwrap().len(), 1, "its badge is there");
        assert_eq!(id(&see(&map, 0., json!({"roads":false}))), raw, "a host without tiles draws it at once");

        let map = Map::new();
        let (b, raw) = bus("b", 90_002);
        map.put(json!([b.clone()]));
        map.step(50., 0.);
        assert_eq!(see(&map, 0., json!({}))["rows"], json!([]));
        assert_eq!(roads(json!({"file":{"tile":tile,"file":told["file"]}})), true);
        assert_eq!(roads(json!({"file":{"tile":tile,"file":told["file"]}})), false, "it is there");
        assert_eq!(see(&map, 0.1, json!({}))["lay"], true);
        assert_eq!(roads(json!("lay")), false);
        map.step(50.2, 0.2);
        let placed = see(&map, 0.2, json!({}));
        let on = id(&placed);
        assert!(on != raw && placed["lay"] == false, "{placed}");
        let road = roads(json!({"line":on}));
        assert!(road["levels"].as_array().unwrap().contains(&json!(2)), "with its bridge");
        assert_eq!(road["points"].as_array().unwrap().len(), road["cum"].as_array().unwrap().len());
        // The next answer has the same way: nothing changes.
        map.put(json!([b]));
        map.step(50.3, 0.3);
        assert_eq!(id(&see(&map, 0.3, json!({}))), on);

        // None is to be had: it goes as it was sent after a moment, and while it is seen it goes on there when the road is
        // known after all. Another one on the same way, which was not seen before, drives on the road.
        roads(json!("forget"));
        let map = Map::new();
        let (c, raw) = bus("c", 90_003);
        map.put(json!([c]));
        map.step(50., 10.);
        assert_eq!(see(&map, 10., json!({}))["rows"], json!([]));
        assert_eq!(tiles(10.)["ask"].as_array().unwrap().len(), 1);
        assert_eq!(see(&map, 12.4, json!({}))["rows"], json!([]));
        assert_eq!(id(&see(&map, 12.6, json!({}))), raw);
        assert_eq!(roads(json!({"file":{"tile":tile,"file":told["file"]}})), true);
        roads(json!("lay"));
        let (mut d, _) = bus("d", 90_003);
        d["way"]["id"] = raw.clone();
        map.put(json!([c, d]));
        map.step(50.1, 12.7);
        let placed = see(&map, 12.7, json!({}));
        let on = &placed["rows"][1]["ride"]["now"];
        assert!(placed["rows"][0]["ride"]["now"] == raw && *on != raw, "{placed}");
        // Its next way has a road that is known: it does not go over there in front of everybody.
        let (mut next, raw) = bus("c", 90_001);
        (next["dep"], next["arr"], next["seq"]) = (json!(100), json!(200), json!(3));
        map.put(json!([next]));
        map.step(150., 12.8);
        assert_eq!(id(&see(&map, 12.8, json!({}))), raw);
        // Out of sight it does.
        let away = json!({"view":[45., 7., 45.1, 7.1]});
        assert_eq!(see(&map, 12.9, away)["rows"], json!([]));
        map.step(150.2, 13.);
        assert_ne!(id(&see(&map, 13., json!({}))), raw);

        // After the stop there is no road that is known: it goes over to where its way was sent as it drives.
        roads(json!("forget"));
        let map = Map::new();
        let (mut g, _) = bus("g", 90_001);
        let last = |n: usize| [num(&line[n][0]), num(&line[n][1])];
        let (stop, before) = (last(5), last(4));
        // (straight on for 300 m; without a key no road is looked for)
        let kx = 111_195. * stop[0].to_radians().cos();
        let (east, north) = ((stop[1] - before[1]) * kx, (stop[0] - before[0]) * 111_195.);
        let (east, north) = (east / east.hypot(north), north / east.hypot(north));
        let on = |m: f64| [stop[0] + north * m / 111_195., stop[1] + east * m / kx];
        g["onward"] = json!({"to":on(300.),"seq":3,"dep":110,"arr":140,"way":way(&[stop, on(120.), on(300.)])});
        map.put(json!([g]));
        // Each end of it: metres after the stop, and to the right of its way.
        let mut was: [Option<[f64; 2]>; 2] = [None; 2];
        let (mut most, mut rest) = (0_f64, f64::INFINITY);
        for k in 0..225 {
            let now = 95. + f64::from(k) / 5.;
            map.step(now, 40. + f64::from(k) / 5.);
            let placed = see(&map, 40. + f64::from(k) / 5., json!({}));
            let Some(car) = placed["rows"][0]["cars"].get(0) else { panic!("{now}: {placed}") };
            for (end, was) in was.iter_mut().enumerate() {
                let (y, x) = ((num(&car[end][0]) - stop[0]) * 111_195., (num(&car[end][1]) - stop[1]) * kx);
                let at = [x * east + y * north, x * north - y * east];
                if let Some(was) = was.replace(at).filter(|_| at[0] > 0.) {
                    let (gone, aside) = (at[0] - was[0], (at[1] - was[1]).abs());
                    assert!(aside <= SWITCH * gone.max(0.) + 0.1, "{now} s: {was:?}, then {at:?}");
                    most = most.max(at[1].abs());
                    rest = at[1].abs()
                }
            }
        }
        assert!(most > 0.5 && rest < 0.05, "at most {most} m beside it, at the end {rest} m");

        // One that failed is not waited for, nor one that is not in view.
        roads(json!("forget"));
        let map = Map::new();
        let (e, raw) = bus("e", 90_004);
        map.put(json!([e]));
        map.step(50., 20.);
        see(&map, 20., json!({}));
        tiles(20.);
        assert_eq!(roads(json!({"failed":{"tile":tile,"clock":20}})), 20.);
        assert_eq!(see(&map, 20., json!({}))["lay"], true);
        roads(json!("lay"));
        assert_eq!(id(&see(&map, 20.1, json!({}))), raw);
        let map = Map::new();
        let (f, raw) = bus("f", 90_005);
        map.put(json!([f]));
        map.step(50., 30.);
        assert_eq!(see(&map, 30., json!({}))["rows"], json!([]));
        let beside = json!([num(&at[0]) + 0.1, num(&at[1]), num(&at[0]) + 0.101, num(&at[1]) + 0.001]);
        let c = roads(json!({"tiles":{"zoom":17,"view":beside,"at":at,"clock":30,"loads":true}}));
        assert_eq!(c["ask"], json!([]));
        roads(json!("lay"));
        assert_eq!(id(&see(&map, 30., json!({}))), raw, "at once")
    }
}
