//! The vehicles of a map: when they are asked for, for which box and how often, which of an answer are on the map and which stay although an
//! answer lacks them, and where each is from frame to frame. An app says what has happened (`Live::hear`): that they are wanted, that the map
//! is seen, what is open or followed, what the engine says of a trip. The map steps this with every frame, fetches what it names, and draws
//! its rows. All questions go to the engine on the device, retries too.
use super::answer::{request, Line, Trip, Vehicle, Vehicles};
use super::fleet::{
    Answer, Cover, Fleet, Known, Laying, Look, Onward, Own, Pace, Picture, Put, Record, Seat, Sees, Step,
};
use super::lines::{Found, Lines, Plan};
use super::{roads, visibility::Bounds};
use crate::formation::fleet as makes;
use crate::geo::{dist_km, Place};
use crate::own::hop::Hop;
use crate::own::motion;
use crate::railway::{Drawn, Going};
use crate::vehicle_feed::next;
use base64::{
    engine::general_purpose::STANDARD as BASE64, engine::general_purpose::URL_SAFE_NO_PAD as IN_ADDRESS, Engine,
};
use prost::Message;
use serde::{de::DeserializeOwned, Deserialize};
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::Arc;

/// From this zoom on all of them are shown.
pub const NEAR: f64 = 14.;
/// What a question for the engine on the device begins with; the rest is a `VehiclesRequest` in base64.
pub const CALL: &str = "kante:vehicles/";
/// What its parts look like, and which line has which of them.
const ROSTER: [&str; 2] = ["app:vehicles3d/vehicles.json", "app:vehicles3d/fleet.json"];
/// A train is not drawn beside its tracks for so long (s), if they may still be found.
const PATIENCE: f64 = 2.5;
/// Points round the view in which a badge or its label still shows something.
const PAD: f64 = 60.;
/// Points one may go without being laid anew, while the camera rests.
const SLACK: f64 = 0.25;
/// Seconds between two steps at least, while the battery is to last.
const SPARING: f64 = 0.1;
/// Degrees round who looks for the vehicle they are in.
const ROUND: f64 = 0.04;
/// Degrees round one that is followed while the map shows more than the engine answers for.
const ALONE: [f64; 2] = [0.035, 0.05];

/// Whether somebody sees the map.
#[derive(Clone, Copy, Default, PartialEq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Seen {
    Yes,
    /// It is under another page: nothing begins, what is under way goes on.
    Away,
    #[default]
    No,
}
/// Those of the journey that is followed, and the boxes its rides go through, the one under way first: south, west, north, east.
#[derive(Clone, Default, PartialEq, Deserialize)]
struct Trips {
    ids: BTreeSet<String>,
    #[serde(default)]
    ways: Vec<Bounds>,
}
/// The only line that is shown, and where it was found.
#[derive(Clone, PartialEq, Deserialize)]
struct Alone {
    key: String,
    #[serde(rename = "box")]
    within: Option<Bounds>,
}
/// The vehicle the traveller is in, where their phone has it (`own`, op `draw`). `hop` comes with each other way.
#[derive(Deserialize)]
struct Ridden {
    id: String,
    share: f64,
    speed: f64,
    #[serde(default)]
    jumped: bool,
    #[serde(default)]
    entry: bool,
    hop: Option<Hop>,
    /// Where in it they are, metres ahead of its middle.
    #[serde(default)]
    seat: f64,
    /// Where their dot is while the two come together; none: they are somewhere else.
    dot: Option<Place>,
}

/// What a frame has in view.
pub struct View {
    /// The device's clock (s), which every frame has.
    pub now: f64,
    /// South, west, north, east.
    pub bounds: Bounds,
    /// What of the land beyond it one may come to see soon: those in there are moved with every frame.
    pub wide: Bounds,
    pub middle: [f64; 2],
    pub zoom: f64,
    pub tilted: bool,
    /// Points a metre.
    pub scale: f64,
    pub rests: bool,
    pub calm: bool,
    /// The vehicle the camera goes along with.
    pub follows: Option<String>,
    /// The map itself is there: nothing large is loaded before.
    pub is_whole: bool,
}

/// One of them as it is drawn in a frame.
pub struct Row<'a> {
    pub id: &'a str,
    pub mode: i32,
    pub at: [f64; 2],
    pub look: &'a Arc<Look>,
    pub stale: bool,
    pub strength: f64,
    pub cars: Vec<[[f64; 2]; 2]>,
    pub seen: Option<[usize; 2]>,
    pub tunnel: Vec<bool>,
    /// The stop it goes to or stands at.
    pub to: [f64; 2],
}

/// The engine's clock as the device's shows it. It never goes back.
#[derive(Default)]
struct Clock {
    offset: Option<f64>,
    last: f64,
}
impl Clock {
    /// An answer tells the second that has begun: up to one behind. The latest of them all is the nearest; a hundredth less with each, as a
    /// device's clock goes a little wrong.
    fn note(&mut self, engine: f64, device: f64) {
        let new = engine - device;
        self.offset = Some(match self.offset.map(|o| o - 0.01) {
            Some(was) if new < was && new > was - 1.5 => was,
            _ => new,
        })
    }
    fn now(&mut self, device: f64) -> Option<f64> {
        self.last = self.last.max(device + self.offset?);
        Some(self.last)
    }
}

/// What the map shows now.
#[derive(Clone, Default, PartialEq)]
enum Mode {
    #[default]
    Nothing,
    All,
    /// Only those of the journey.
    Trips(BTreeSet<String>),
    Line(String),
    One(String),
}
/// One of an answer.
struct Member {
    bytes: Vec<u8>,
    of: Vehicle,
    /// When that was right (s, the engine's clock).
    t: f64,
    /// A trip told of it, not an answer: when.
    look: Arc<Look>,
    /// It goes by the times as they were told: one of the journey.
    is_ours: bool,
}
/// A question to the engine.
struct Call {
    address: String,
    mode: Mode,
}

#[derive(Default)]
pub struct Live {
    // What it was told.
    on: bool,
    seen: Seen,
    open: Option<String>,
    trips: Option<Trips>,
    mine: Option<String>,
    line: Option<Alone>,
    told: Vec<(Trip, f64)>,
    own: Option<Ridden>,
    /// The hop it is on, as a record.
    own_record: Option<Record>,
    goes: bool,
    aside: bool,
    strong: bool,
    spares: bool,
    halts: Halts,

    // What is asked for.
    mode: Mode,
    within: Option<(Bounds, f64)>,
    call: Option<Call>,
    due: Option<f64>,
    failures: u32,
    /// Counts how often it was all begun anew: an answer from before is nothing to go by.
    starts: u32,
    came: Vec<(Mode, Option<Vehicles>)>,

    // What is known.
    clock: Clock,
    members: HashMap<String, Member>,
    /// All of the last answer, whether they are on the map or not.
    around: Vec<(Vehicle, f64)>,
    has_answer: bool,
    /// Trains without tracks yet, and since when.
    waits: HashMap<String, f64>,
    lines: Lines,
    drawn: Drawn,
    roster: [Option<Option<String>>; 2],
    makes: Option<usize>,
    has_changed: bool,

    // What is drawn.
    fleet: Fleet,
    laying: Option<Laying>,
    at: f64,
    follows: Option<String>,
    /// The map was there once.
    is_whole: bool,
}

/// Where the trams of each line halt at a platform, and the sectors of platforms, by the place of the stop (1e-5 degrees).
#[derive(Default)]
pub struct Halts {
    pub marks: HashMap<[i32; 2], HashMap<String, [f64; 2]>>,
    pub sectors: HashMap<[i32; 2], Vec<(String, [f64; 2])>>,
}
impl Halts {
    /// Where a tram of that line halts at a stop.
    fn mark(&self, line: &str, stop: Place) -> Option<Place> {
        self.marks.get(&spot([stop.lat, stop.lon]))?.get(line).copied().map(Into::into)
    }
}
/// The name of a stop's place, longitude first.
pub fn spot([lat, lon]: [f64; 2]) -> [i32; 2] {
    [lon, lat].map(|v| (v * 1e5).round() as i32)
}

fn set<T: DeserializeOwned>(to: &mut T, value: Value) -> bool {
    match serde_json::from_value(value) {
        Ok(v) => {
            *to = v;
            true
        }
        Err(_) => false,
    }
}
fn size([s, w, n, e]: Bounds) -> f64 {
    dist_km([s, w].into(), [n, e].into())
}
fn joined(a: Bounds, b: Bounds) -> Bounds {
    [a[0].min(b[0]), a[1].min(b[1]), a[2].max(b[2]), a[3].max(b[3])]
}

impl Live {
    /// - `json`: of what has happened, each by its name (docs/map-engine.md, "The vehicles").
    /// - Returns: whether all of it could be taken. What was not is to be said again.
    pub fn hear(&mut self, json: &str) -> bool {
        let Ok(Value::Object(said)) = serde_json::from_str(json) else { return false };
        said.into_iter().fold(true, |all, (name, value)| self.take(&name, value) && all)
    }
    fn take(&mut self, name: &str, value: Value) -> bool {
        match name {
            "on" => set(&mut self.on, value),
            "seen" => {
                let is_known = set(&mut self.seen, value);
                // (there may be no more frames until somebody sees it again, and by then they are elsewhere)
                if self.seen == Seen::No {
                    self.stop();
                    self.lines.leave()
                }
                is_known
            }
            "open" => set(&mut self.open, value),
            "trips" => set(&mut self.trips, value),
            "mine" => set(&mut self.mine, value),
            "line" => {
                let was = self.line.as_ref().map(|l| l.key.clone());
                let is_known = set(&mut self.line, value);
                self.has_answer &= was == self.line.as_ref().map(|l| l.key.clone());
                is_known
            }
            "goes" => set(&mut self.goes, value),
            "aside" => set(&mut self.aside, value),
            "strong" => set(&mut self.strong, value),
            "spares" => set(&mut self.spares, value),
            "dear" => set(&mut self.lines.dear, value),
            "told" => {
                let mut files = Vec::<String>::new();
                let is_read = set(&mut files, value);
                let trips = files.iter().filter_map(|f| Trip::read(&BASE64.decode(f).ok()?));
                // (one that is told again just as it was is as old as before)
                let mut was = std::mem::take(&mut self.told);
                self.told = trips
                    .map(|t| {
                        let had = was.iter().position(|(w, _)| *w == t).map(|k| was.swap_remove(k).1);
                        (t, had.unwrap_or(f64::NAN))
                    })
                    .collect();
                is_read
            }
            "plan" => {
                let mut plan: Option<Plan> = None;
                let is_known = set(&mut plan, value);
                for hop in plan.iter_mut().flat_map(|p| &mut p.hops).filter(|h| h.mode == motion::Mode::Tram) {
                    let line = hop.name.clone().unwrap_or_default();
                    let mark = |stop| self.halts.mark(&line, stop);
                    (hop.marks.from, hop.marks.to) = (mark(hop.from), mark(hop.to));
                    hop.marks.onward = hop.onward.as_ref().and_then(|o| mark(o.to))
                }
                self.lines.follow(plan);
                is_known
            }
            "own" => self.ride(value),
            "anew" => {
                self.stop();
                self.clock = Clock::default();
                true
            }
            _ => false,
        }
    }
    fn ride(&mut self, value: Value) -> bool {
        let mut new: Option<Ridden> = None;
        if !set(&mut new, value) {
            return false;
        }
        let Some(ride) = &mut new else {
            (self.own, self.own_record) = (None, None);
            return true;
        };
        if let Some(hop) = ride.hop.take() {
            let look = self.members.get(&ride.id).map(|m| m.look.clone());
            let going = Going { id: ride.id.clone(), mode: hop.mode.number(), hop, t: None, point: None };
            let look = look.unwrap_or_else(|| Arc::new(plain()));
            let is_laid = going.hop.way.survey.is_some();
            self.own_record = Some(self.record(&going, is_laid, None, look));
        } else if self.own_record.as_ref().is_none_or(|r| r.id != ride.id) {
            (self.own, self.own_record) = (None, None);
            return false;
        }
        self.own = new;
        true
    }

    // ---- What is wanted

    fn shows_all(&self, view: &View) -> bool {
        self.on && view.zoom >= NEAR
    }
    /// What is to be on the map now.
    fn wanted(&self, view: &View) -> Mode {
        let is_seen = match self.seen {
            Seen::Yes => true,
            Seen::Away => self.within.is_some(),
            Seen::No => false,
        };
        match &view.follows {
            _ if !is_seen => Mode::Nothing,
            _ if self.line.is_some() => Mode::Line(self.line.as_ref().map(|l| l.key.clone()).unwrap_or_default()),
            _ if self.shows_all(view) => Mode::All,
            follows if self.trips.as_ref().is_some_and(|t| !t.ids.is_empty()) => {
                let ids = self.trips.iter().flat_map(|t| &t.ids).chain(follows);
                Mode::Trips(ids.cloned().collect())
            }
            Some(id) => Mode::One(id.clone()),
            None => Mode::Nothing,
        }
    }
    /// The part of the country that is asked for.
    fn area(&self, view: &View) -> Bounds {
        // (the engine answers for no more, corner to corner; something is added round it)
        let fits = |b: Bounds| size(b) * 1.6 <= Cover::MOST * 0.95;
        match &self.mode {
            Mode::Line(_) => self.line.as_ref().and_then(|l| l.within).unwrap_or(view.bounds),
            Mode::Trips(_) => {
                let ways = self.trips.iter().flat_map(|t| &t.ways).copied();
                let all = ways.fold(None, |all: Option<Bounds>, b| match all {
                    None => Some(b),
                    Some(all) => Some(joined(all, b)).filter(|b| fits(*b)).or(Some(all)),
                });
                all.unwrap_or(view.bounds)
            }
            Mode::One(id) if size(view.bounds) > Cover::MOST => {
                let at = self.place(id).unwrap_or(view.middle);
                [at[0] - ALONE[0], at[1] - ALONE[1], at[0] + ALONE[0], at[1] + ALONE[1]]
            }
            _ => view.bounds,
        }
    }
    /// Never left out, however many there are: 0; those of the journey: 1.
    fn tier(&self, id: &str) -> u8 {
        let is = |o: &Option<String>| o.as_deref() == Some(id);
        match () {
            _ if is(&self.follows) || is(&self.open) || is(&self.mine) || self.is_own(id) => 0,
            _ if self.trips.as_ref().is_some_and(|t| t.ids.contains(id)) => 1,
            _ => 2,
        }
    }
    fn is_own(&self, id: &str) -> bool {
        self.own.as_ref().is_some_and(|o| o.id == id)
    }
    fn is_told(&self, id: &str) -> bool {
        self.told.iter().any(|(t, _)| t.id() == id)
    }
    fn is_wanted(&self, id: &str, line: impl Fn() -> Option<String>) -> bool {
        if self.tier(id) == 0 {
            return true;
        }
        match &self.mode {
            Mode::Nothing => false,
            Mode::All => true,
            Mode::Trips(ids) => ids.contains(id),
            Mode::Line(key) => line().as_ref() == Some(key),
            Mode::One(one) => one == id,
        }
    }

    /// Nothing is asked for any more, and nobody is on the map.
    fn stop(&mut self) {
        self.rest();
        self.starts += 1;
        (self.mode, self.within, self.has_answer) = (Mode::Nothing, None, false);
        self.members.clear();
        self.waits.clear();
        self.around.clear();
        self.came.clear();
        self.fleet.retain(|_| false);
        self.laying = None;
        self.lines.want(vec![]);
        self.has_changed = true
    }
    fn rest(&mut self) {
        (self.call, self.due, self.failures) = (None, None, 0)
    }
    /// Asks where that is due, and lets go of who is not wanted any more.
    fn seek(&mut self, view: &View) {
        let mode = self.wanted(view);
        if mode == Mode::Nothing {
            let is_shown = self.fleet.ids().next().is_some();
            if self.mode != mode || self.seen == Seen::No && is_shown {
                self.stop();
            }
            if self.seen == Seen::No {
                self.lines.leave()
            }
            return;
        }
        let is_other = mode != self.mode;
        self.mode = mode;
        if is_other {
            // (those that are wanted either way go on from where they are)
            let line = |id: &str| self.members.get(id).map(|m| m.of.line().key());
            let stay: HashSet<String> = (self.fleet.ids())
                .filter(|id| self.is_told(id) || self.is_wanted(id, || line(id)))
                .map(Into::into)
                .collect();
            self.fleet.retain(|id| stay.contains(id));
            self.members.retain(|id, _| stay.contains(id));
            self.waits.retain(|id, _| stay.contains(id));
            self.has_changed = true
        }
        let had = self.within.filter(|_| !is_other);
        let goes = self.goes && self.mode == Mode::All;
        let Some((within, is_same)) = (Cover { view: self.area(view), had, goes }).cover() else {
            // (too much of the country at once: what there is goes on for a while)
            self.rest();
            self.within = None;
            return;
        };
        if !is_same || is_other || self.within.is_none() {
            self.rest();
            self.within = Some(within);
            self.due = Some(view.now)
        }
        if self.call.is_none() && self.due.is_some_and(|at| view.now >= at) {
            let address = format!("{CALL}{}", IN_ADDRESS.encode(request(within.0)));
            (self.call, self.due) = (Some(Call { address, mode: self.mode.clone() }), None)
        }
    }
    /// What the engine on the device is asked now: for as long as this is the answer, the same question.
    pub fn call(&self) -> Option<&str> {
        self.call.as_ref().map(|c| c.address.as_str())
    }
    /// Its answer; nothing: it could not be asked. The next frame takes it, as its clock is that of an answer.
    pub fn called(&mut self, address: &str, answer: Option<&[u8]>) {
        let Some(call) = self.call.take_if(|c| c.address == address) else { return };
        self.came.push((call.mode, answer.and_then(|a| Vehicles::decode(a).ok())))
    }
    fn took(&mut self, view: &View) {
        for (mode, answer) in std::mem::take(&mut self.came) {
            let is_empty = answer.as_ref().is_some_and(|a| a.vehicles.is_empty());
            let wait = next(&mut self.failures, answer.is_some(), is_empty);
            self.due = Some(view.now + wait as f64 / 1000.);
            if let Some(a) = answer.filter(|_| mode == self.mode) {
                self.know(a, view)
            }
        }
    }

    // ---- What is known

    fn know(&mut self, answer: Vehicles, view: &View) {
        let t = f64::from(answer.t);
        if t > 0. {
            self.clock.note(t, view.now)
        }
        let all: Vec<(Vec<u8>, Vehicle)> =
            answer.vehicles.into_iter().filter_map(|b| Vehicle::decode(&b[..]).ok().map(|v| (b, v))).collect();
        self.around = all.iter().map(|(_, v)| (v.clone(), t)).collect();
        let hold = self.hold();
        // (an unnamed one is another one in every answer)
        let name = |(k, (_, v)): (usize, &(Vec<u8>, Vehicle))| v.id().unwrap_or_else(|| format!("#{t}:{k}"));
        let names: Vec<String> = all.iter().enumerate().map(name).collect();
        let list: Vec<usize> =
            (0..all.len()).filter(|&k| self.is_wanted(&names[k], || Some(all[k].1.line().key()))).collect();
        let list: Vec<(usize, Place)> = list.into_iter().filter_map(|k| Some((k, all[k].1.at()?))).collect();
        let rows = list.iter().map(|&(k, at)| Known { at, tier: Some(self.tier(&names[k])), id: names[k].clone() });
        let question = Answer {
            scope: format!("{}#{}", self.scope(), self.starts),
            time: Some(t).filter(|&t| t > 0.),
            clock: view.now,
            at: view.middle.into(),
            rows: rows.collect(),
            hold: hold.into_iter().collect(),
            again: false,
            guest: None,
            limit: None,
        };
        let Some(took) = self.fleet.take(question) else { return };
        self.has_answer = true;
        self.drawn.turn();
        let mut all: Vec<Option<(Vec<u8>, Vehicle)>> = all.into_iter().map(Some).collect();
        let show: Vec<String> = took.show.iter().map(|&i| names[list[i].0].clone()).collect();
        for (&i, id) in took.show.iter().zip(&show) {
            let Some((bytes, of)) = all[list[i].0].take() else { continue };
            self.meet(id.clone(), bytes, of, t)
        }
        let here: HashSet<&str> = self.fleet.ids().collect();
        self.members.retain(|id, _| here.contains(id.as_str()));
        self.waits.retain(|id, _| here.contains(id.as_str()));
        self.lines.keep(|id| here.contains(id));
        self.lay(show, view.now);
        self.has_changed = true
    }
    fn scope(&self) -> &'static str {
        match self.mode {
            Mode::Nothing => "",
            Mode::Line(_) => "line",
            Mode::One(_) => "one",
            // (from the journey's vehicles to all and back nobody is lost)
            Mode::All | Mode::Trips(_) => "map",
        }
    }
    /// These are on the map whether an answer has them or not.
    fn hold(&self) -> HashSet<String> {
        let own = self.own.as_ref().map(|o| o.id.clone());
        own.into_iter().chain(self.told.iter().map(|(t, _)| t.id())).collect()
    }
    fn meet(&mut self, id: String, bytes: Vec<u8>, of: Vehicle, t: f64) {
        let is_live = of.is_live();
        let same = self.members.get(&id).filter(|m| {
            let was = (&m.of.line(), &m.of.headsign, m.of.extra, m.look.live);
            was == (&of.line(), &of.headsign, of.extra, is_live) && !m.look.make.parts.is_empty()
        });
        let look = same.map(|m| m.look.clone()).unwrap_or_else(|| {
            let (label, colors) = of.line().show(&of.headsign);
            let make = self.make(&of.line(), of.at(), &id);
            Arc::new(Look { label, colors, headsign: of.headsign.clone(), live: is_live, extra: of.extra, make })
        });
        let is_ours = self.is_own(&id)
            || self.mine.as_ref() == Some(&id)
            || self.trips.as_ref().is_some_and(|t| t.ids.contains(&id))
            || self.is_told(&id);
        self.members.insert(id, Member { bytes, of, t, look, is_ours });
    }
    fn make(&self, line: &Line, at: Option<Place>, trip: &str) -> kante_coach::Make {
        line.named().runs(self.makes, at, trip)
    }
    fn going(&self, id: &str) -> Option<Going> {
        let m = self.members.get(id)?;
        let hop = m.of.hop(|stop| self.halts.mark(&m.of.line().name, stop))?;
        Some(Going { id: id.into(), mode: m.of.mode(), hop, t: Some(m.t), point: m.of.point() })
    }
    /// These have news. What runs on rails is on its own tracks from the first moment it is seen.
    fn lay(&mut self, ids: Vec<String>, clock: f64) {
        let (mut ready, mut asks) = (vec![], vec![]);
        for id in ids {
            let Some(going) = self.going(&id) else {
                ready.extend(self.bare(&id));
                continue;
            };
            let m = &self.members[&id];
            if !m.of.is_railed() {
                ready.extend(self.recorded(&going, false));
                continue;
            }
            match self.lines.known(&going) {
                Some(laid) => ready.extend(self.recorded(&laid, true)),
                // (one that is on the map goes on as it does until its tracks are found)
                None if self.fleet.has(&id) => _ = self.waits.insert(id, clock),
                None => _ = self.waits.entry(id).or_insert(clock),
            }
            asks.push(going)
        }
        // (the one they are in and those of their journey do not wait for the tracks of all that go by)
        asks.sort_by_key(|g| self.tier(&g.id));
        self.lines.want(asks);
        self.put(ready, clock)
    }
    fn put(&mut self, rows: Vec<Record>, clock: f64) {
        if !rows.is_empty() {
            self.fleet.put(Put { rows, clock, since: None, hold: self.hold() })
        }
    }
    /// One that has a place and no way.
    fn bare(&mut self, id: &str) -> Option<Record> {
        let m = self.members.get(id)?;
        let at = m.of.at()?;
        let hop = Hop::at(at);
        let going = Going { id: id.into(), mode: m.of.mode(), hop, t: Some(m.t), point: Some(at) };
        let mut record = self.recorded(&going, false)?;
        (record.from, record.to) = (None, None);
        Some(record)
    }
    fn recorded(&mut self, going: &Going, is_laid: bool) -> Option<Record> {
        self.waits.remove(&going.id);
        let m = self.members.get(&going.id)?;
        let look = m.look.clone();
        Some(self.record(going, is_laid, Some(&going.id), look))
    }
    /// - `of`: whose answer says the rest
    fn record(&mut self, going: &Going, is_laid: bool, of: Option<&str>, shown: Arc<Look>) -> Record {
        let [behind, way, next] = self.drawn.ways(&going.hop);
        let (hop, m) = (&going.hop, of.and_then(|id| self.members.get(id)));
        Record {
            id: going.id.clone(),
            mode: going.mode,
            raw: !is_laid,
            bearing: m.and_then(|m| m.of.bearing()),
            from: Some(hop.from),
            to: Some(hop.to),
            point: going.point,
            seq: hop.seq,
            dep: hop.dep,
            arr: hop.arr,
            anchor: m.map(|m| m.of.anchor(m.t)),
            motion: hop.way.motion,
            likely: m.filter(|m| !m.is_ours).and_then(|m| m.of.forecast()),
            measured: false,
            told: None,
            run: None,
            way,
            behind,
            onward: hop.onward.as_ref().map(|o| Onward {
                to: o.to,
                seq: o.seq,
                dep: o.dep,
                arr: o.arr,
                motion: o.way.motion,
                run: None,
                way: next,
            }),
            goes_on: of.is_none() && hop.onward.is_some(),
            marks: [hop.marks.from, hop.marks.to, hop.marks.onward],
            make: shown.make.clone(),
            look: Default::default(),
            shown: Some(shown),
        }
    }
    /// Those of trips that were told of, where no answer has them.
    fn guests(&mut self, clock: f64) {
        let told = std::mem::take(&mut self.told);
        let mut news = vec![];
        for (trip, at) in told {
            if at.is_nan() {
                let t = trip.t();
                if t > 0. && self.clock.offset.is_none() {
                    self.clock.note(t, clock)
                }
                news.push(self.told.len())
            }
            self.told.push((trip, if at.is_nan() { clock } else { at }))
        }
        if self.seen == Seen::No {
            return;
        }
        let new: Vec<usize> = (0..self.told.len())
            .filter(|k| {
                let id = self.told[*k].0.id();
                // (an answer that has it says more)
                let is_answered = self.members.get(&id).is_some_and(|m| !m.bytes.is_empty()) && self.fleet.has(&id);
                !is_answered && (news.contains(k) || !self.fleet.has(&id) && !self.waits.contains_key(&id))
            })
            .collect();
        let mut ids = vec![];
        for k in new {
            let trip = &self.told[k].0;
            let (id, t) = (trip.id(), trip.t());
            let Some(of) = trip.vehicle() else { continue };
            self.fleet.meet(&id, clock);
            self.meet(id.clone(), vec![], of, t);
            ids.push(id)
        }
        if !ids.is_empty() {
            let waiting: Vec<String> = self.lines.waiting().map(Into::into).collect();
            self.lay(ids.into_iter().chain(waiting).collect(), clock);
            self.has_changed = true
        }
        // One nobody tells of any more goes, unless an answer has it.
        let gone: HashSet<String> = (self.members.iter())
            .filter(|(id, m)| m.bytes.is_empty() && !self.is_told(id) && !self.is_own(id))
            .map(|(id, _)| id.clone())
            .collect();
        if !gone.is_empty() {
            self.fleet.retain(|id| !gone.contains(id));
            self.members.retain(|id, _| !gone.contains(id));
            self.has_changed = true
        }
    }

    // ---- Files and jobs

    /// What is to be fetched now: files of the app.
    pub fn files(&mut self) -> Vec<String> {
        if !self.is_whole {
            return vec![];
        }
        let mut out = self.lines.files(self.at);
        if self.mode != Mode::Nothing || !self.told.is_empty() {
            let missing = ROSTER.iter().zip(&self.roster).filter(|(_, r)| r.is_none());
            out.extend(missing.map(|(address, _)| (*address).to_owned()))
        }
        out
    }
    pub fn file(&mut self, address: &str, file: Option<&[u8]>) {
        if self.lines.file(address, file, self.at) {
            return;
        }
        let Some(n) = ROSTER.iter().position(|r| *r == address) else { return };
        self.roster[n] = Some(file.and_then(|f| String::from_utf8(f.into()).ok()));
        let [Some(Some(vehicles)), Some(Some(fleet))] = &self.roster else { return };
        self.makes = makes::open(vehicles, fleet);
        // (they have been plain until now)
        self.roster = [Some(None), Some(None)];
        let ids: Vec<String> = self.members.keys().cloned().collect();
        for id in &ids {
            let Some(m) = self.members.get(id) else { continue };
            let make = self.make(&m.of.line(), m.of.at(), id);
            let old = &m.look;
            let look = Look {
                label: old.label.clone(),
                headsign: old.headsign.clone(),
                colors: old.colors,
                live: old.live,
                extra: old.extra,
                make,
            };
            if let Some(m) = self.members.get_mut(id) {
                m.look = Arc::new(look)
            }
        }
        self.lay(ids, self.at)
    }
    /// The tiles of the map's ground (the deepest there are, x and y) whose roads buses drive on, as they came.
    pub fn tiles(&self) -> Vec<[u32; 2]> {
        self.lines.tiles().collect()
    }
    /// One of them; nothing: the map has none there now.
    pub fn tile(&mut self, tile: [u32; 2], file: Option<&[u8]>) {
        self.lines.tile(tile, file, self.at, &mut self.fleet.roads())
    }
    /// What is to be worked out away from the frames (`lines::run`), one after another.
    pub fn job(&mut self) -> Option<Vec<Option<Vec<u8>>>> {
        self.lines.job(self.at, &mut self.fleet.roads())
    }
    pub fn made(&mut self, bytes: Option<&[u8]>) {
        let (mut ready, lay) = (vec![], self.lines.followed().is_some());
        for (id, found) in self.lines.made(bytes, self.at, &mut self.fleet.roads()) {
            match found {
                Found::On(laid) => ready.extend(self.recorded(&laid, true)),
                Found::Nowhere => ready.extend(self.going(&id).and_then(|g| self.recorded(&g, false))),
            }
        }
        self.has_changed |= !lay && self.lines.followed().is_some();
        if !ready.is_empty() {
            self.has_changed |= ready.iter().any(|r| self.tier(&r.id) < 2) || self.goes;
            self.put(ready, self.at)
        }
    }
    /// The map was lost, and what was on its way for it: all of that is asked for again.
    pub fn resume(&mut self) {
        self.lines.again(self.at, &mut self.fleet.roads())
    }
    /// Who has waited long enough for tracks goes as it was sent.
    fn hurry(&mut self, clock: f64) {
        let may_come = self.lines.may_come(clock);
        let late = |id: &str, since: f64| !may_come || clock - since > PATIENCE && !self.fleet.has(id);
        let late: Vec<String> = self.waits.iter().filter(|(id, s)| late(id, **s)).map(|(id, _)| id.clone()).collect();
        let ready = late.iter().filter_map(|id| self.going(id).and_then(|g| self.recorded(&g, false))).collect();
        self.put(ready, clock)
    }

    // ---- A frame

    /// Goes on to the next frame: what is wanted now, and where each is. Before the camera of that frame is known.
    pub fn step(&mut self, view: &View) {
        self.at = view.now;
        self.follows.clone_from(&view.follows);
        self.is_whole |= view.is_whole;
        self.took(view);
        self.seek(view);
        self.guests(view.now);
        self.hurry(view.now);
        if self.fleet.ids().next().is_none() {
            return;
        }
        let own = self.own.as_ref().zip(self.own_record.as_ref()).map(|(o, record)| Own {
            record: record.clone(),
            f: o.share,
            speed: o.speed,
            jumped: o.jumped,
            entry: o.entry,
            reduced: view.calm,
        });
        let now = self.clock.now(view.now);
        let step =
            Step { now, clock: view.now, view: Some(view.wide), focus: self.focus().cloned(), own, reduced: view.calm };
        let gone = self.fleet.step(&step);
        if !gone.is_empty() {
            gone.iter().for_each(|id| _ = self.members.remove(id));
            self.has_changed = true
        }
    }
    /// How those in view lie, for `rows`. - `sees`: what the map shows of a place and the metres round it: 0 nothing, 1 it is near, 2 something
    pub fn lie(&mut self, view: &View, sees: &dyn Fn([f64; 2], f64) -> u8) {
        self.laying = None;
        if self.fleet.ids().next().is_none() {
            return;
        }
        let pad = PAD / view.scale;
        let sees: Sees = &|p: Place, round: f64| sees([p.lat, p.lon], round + pad);
        let pace = Pace {
            running: true,
            follow: view.follows.is_some(),
            scale: view.scale,
            edge: view.rests.then_some(pad),
            open: None,
        };
        let picture = Picture {
            clock: view.now,
            zoom: view.zoom,
            view: Some(view.bounds),
            pad,
            roads: true,
            slack: if view.rests { SLACK / view.scale } else { 0. },
            focus: self.focus().cloned(),
            reduced: view.calm,
            pace: Some(pace),
            ..Default::default()
        };
        self.laying = self.fleet.picture(&picture, Some(sees)).ok();
        let look = roads::View {
            zoom: view.zoom,
            tilted: view.tilted,
            view: view.bounds,
            at: view.middle.into(),
            clock: view.now,
            dear: self.lines.dear,
            loads: true,
            all: false,
        };
        self.lines.look(&look, &mut self.fleet.roads())
    }
    pub fn rows(&self) -> impl Iterator<Item = Row<'_>> {
        let place = |p: Place| [p.lat, p.lon];
        self.laying.iter().flat_map(|l| self.fleet.rows(l, self.at)).filter_map(move |r| {
            Some(Row {
                id: r.id,
                mode: r.mode,
                at: place(r.mark.at),
                look: r.shown?,
                stale: r.mark.stale,
                strength: r.mark.strength,
                cars: r.cars.into_iter().map(|c| c.map(place)).collect(),
                seen: r.seen,
                tunnel: r.tunnel,
                to: place(r.mark.to),
            })
        })
    }
    /// When the next frame is worth it: the time now for the very next one. None: when something else happens.
    pub fn due(&self) -> Option<f64> {
        let least = if self.spares { SPARING } else { 0. };
        let moves = self.laying.as_ref().and_then(|l| l.wait).filter(|w| *w >= 0);
        let moves = moves.map(|w| self.at + (w as f64 / 1000.).max(least));
        let asks = self.due.filter(|_| self.mode != Mode::Nothing);
        let waits = self.waits.values().map(|s| s + PATIENCE).filter(|at| *at > self.at);
        let now = (!self.came.is_empty() || self.told.iter().any(|t| t.1.is_nan())).then_some(self.at);
        moves.into_iter().chain(asks).chain(waits).chain(now).min_by(f64::total_cmp)
    }

    // ---- What a frame is told

    /// The signs of its platform are shown: it is looked at, or, where none is, one of the journey.
    pub fn is_looked_at(&self, id: &str) -> bool {
        match self.focus().or(self.open.as_ref()) {
            Some(one) => one == id,
            None => self.trips.as_ref().is_some_and(|t| t.ids.contains(id)),
        }
    }
    /// The one that is looked at: it stands out.
    pub fn focus(&self) -> Option<&String> {
        self.follows.as_ref().or(self.mine.as_ref())
    }
    pub fn open(&self) -> Option<&String> {
        self.open.as_ref()
    }
    /// The one the traveller is in, as it is drawn.
    pub fn carries(&self) -> Option<&String> {
        self.own.as_ref().map(|o| &o.id).filter(|id| self.fleet.has(id))
    }
    /// The others step back.
    pub fn is_aside(&self) -> bool {
        self.aside || self.follows.is_some()
    }
    pub fn is_strong(&self) -> bool {
        self.strong
    }
    /// They are drawn however far off the map is.
    pub fn is_any_zoom(&self) -> bool {
        !matches!(self.mode, Mode::All)
    }
    pub fn halts(&mut self) -> &mut Halts {
        &mut self.halts
    }
    /// The signs of a platform's sectors, for a train that is looked at.
    pub fn sectors(&self, stop: [f64; 2]) -> &[(String, [f64; 2])] {
        self.halts.sectors.get(&spot(stop)).map_or(&[], Vec::as_slice)
    }
    /// Where a camera looks that goes along with one: where it is drawn, or by what is told of its trip.
    pub fn place(&self, id: &str) -> Option<[f64; 2]> {
        let seated = self.fleet.seat(&Seat { id: id.into(), metres: 0. }).map(|s| s.at);
        let told = || self.told.iter().find(|(t, _)| t.id() == id).and_then(|(t, _)| t.stands());
        seated.or_else(told).map(|p| [p.lat, p.lon])
    }
    /// Where the traveller is in the vehicle that carries them.
    pub fn seat(&self) -> Option<[f64; 2]> {
        let own = self.own.as_ref()?;
        let (dot, mark) = (own.dot?, self.fleet.mark(&own.id)?);
        // (it still comes to them, or goes over to where it is)
        let at = if own.entry || mark.leaving {
            dot
        } else {
            self.fleet.seat(&Seat { id: own.id.clone(), metres: own.seat })?.at
        };
        Some([at.lat, at.lon])
    }
    /// The vehicles an app may ask for have changed since this was asked last.
    pub fn has_changed(&mut self) -> bool {
        std::mem::take(&mut self.has_changed)
    }

    // ---- What an app asks for

    /// `line`: those of the only line that is shown; `shown`: how far along which hop each is drawn; `plan`: the ride that is followed, once it is
    /// on its tracks; else the one of that name.
    pub fn tell(&self, part: &str) -> Option<String> {
        let sent = |m: &Member| {
            if m.bytes.is_empty() {
                m.of.encode_to_vec()
            } else {
                m.bytes.clone()
            }
        };
        let all = match part {
            "line" => {
                let all: Vec<_> = self.members.values().map(|m| BASE64.encode(sent(m))).collect();
                json!({"answered":self.has_answer,"vehicles":all})
            }
            "shown" => {
                let share = |m: &super::fleet::Mark| if m.stands { 1. } else { m.f };
                self.fleet.marks().map(|(id, m)| json!({"id":id,"seq":m.seq,"share":share(&m)})).collect()
            }
            // (the ride that is followed, on its tracks)
            "plan" => json!(self.lines.followed()?),
            id => {
                let (m, mark) = (self.members.get(id)?, self.fleet.mark(id)?);
                json!({
                    "vehicle":BASE64.encode(sent(m)),"stale":mark.stale,"at":[mark.at.lat, mark.at.lon],
                    "length":m.look.make.length()
                })
            }
        };
        Some(all.to_string())
    }
    /// The vehicles round a place, for who looks for the one they are in (`own`, op `know`), and that one: on their tracks, as far as these are
    /// known. No number: only that one.
    pub fn near(&self, [lat, lon]: [f64; 2]) -> Option<String> {
        let wide = ROUND / lat.to_radians().cos().max(0.2);
        let is_near = |h: &Hop| {
            let between = |a: f64, b: f64, at: f64, d: f64| a.min(b) - d < at && at < a.max(b) + d;
            between(h.from.lat, h.to.lat, lat, ROUND) && between(h.from.lon, h.to.lon, lon, wide)
        };
        let near = self.around.iter().filter_map(|(v, t)| {
            let id = v.id()?;
            let hop = v.hop(|stop| self.halts.mark(&v.line().name, stop))?;
            if !is_near(&hop) && !self.is_own(&id) {
                return None;
            }
            let going = Going { id: id.clone(), mode: v.mode(), hop, t: Some(*t), point: v.point() };
            let hop = self.lines.known(&going).unwrap_or(going).hop;
            let make = match self.members.get(&id) {
                Some(m) => m.look.make.length(),
                None => self.make(&v.line(), v.at(), &id).length(),
            };
            Some(v.near(id, hop, make))
        });
        serde_json::to_string(&near.collect::<Vec<_>>()).ok()
    }
}
fn plain() -> Look {
    Look {
        label: String::new(),
        headsign: String::new(),
        colors: [0x66_70_80, 0xff_ff_ff, 0x66_70_80, 0x8a_94_a4],
        live: true,
        extra: false,
        make: Default::default(),
    }
}
#[cfg(test)]
mod tests;
