//! Following a journey live: where they are on it, the walk asked for again from there, another vehicle than planned, and the word to get off.
//! One session for each journey followed, by a number the app chose. The app tells how things stand (`Now`) and gets what to show and what to do (`Reply`).
//! Here are the order of the steps, the numbers of what was asked for and which answers still count. docs/shared-logic.md
mod lead;
#[cfg(test)]
mod rides;
mod round;
pub(crate) use round::rides_asked;
#[cfg(test)]
mod rounds;
#[cfg(test)]
pub(crate) mod tests;
mod vias;
#[cfg(test)]
mod vias_tests;
mod walked;
pub(crate) mod wire;

use crate::geo::{dist_m, Place};
use crate::get_off::{self, Order};
use crate::guidance;
use crate::motion::{Filter, Fix};
use crate::own;
use crate::ride::{
    self,
    watch::{self, Which},
    Candidate,
};
use crate::sessions::{lock, Sessions};
use crate::timeline::{self, At, Followed, Found, OwnTimes, Record, Shown, Told, Trip, When};
use crate::tracking::follow::{
    Effects, Input, Live, Memory, Observation, Position, Reading, Restore, Station, StationAdvance, Vehicle, View,
};
use crate::tracking::projection::Step as Line;
use crate::tracking::{Piece, Walk};
use lead::Course;
use round::Round;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeSet;
use std::sync::Arc;
use vias::{For, Talk, Wanted};
use walked::{behind, go_on, without_loops};
use wire::*;

/// Fixes are looked back on for so long (ms).
const RECENT_MS: f64 = 150_000.;
/// A clock put right by less than this (ms) is the same clock.
const SAME_MS: f64 = 2000.;
/// The times by the place of their vehicle are looked at so often (ms).
const OWN_EVERY: f64 = 5_000.;
/// So long a position may take to come (ms), and the first one.
const POSITION: f64 = 5_000.;
const FIRST_POSITION: f64 = 10_000.;

static SESSIONS: Sessions<Session> = Sessions::new();

/// Read by itself, as serde's own words may quote what they could not read (`answer`).
pub(super) type Question = Box<serde_json::value::RawValue>;

/// An error never quotes a fix or a trip.
pub(super) fn answer(input: &str) -> Result<Value, String> {
    let out = answered(input);
    if out.is_err() {
        refused(input);
    }
    out
}
/// What a message that was refused had to say of an offer they took is never said again: that one comes to nothing, as the next reply tells (`lost`).
fn refused(input: &str) {
    #[derive(Deserialize)]
    struct Refused {
        step: Told,
    }
    #[derive(Deserialize)]
    struct Told {
        id: u32,
        #[serde(default)]
        did: Answers,
    }
    #[derive(Default, Deserialize)]
    struct Answers {
        been: Option<serde::de::IgnoredAny>,
        way: Option<serde::de::IgnoredAny>,
    }
    let Ok(Refused { step: Told { id, did } }) = serde_json::from_str(input) else { return };
    if let Some(session) = SESSIONS.peek(id).filter(|_| did.been.is_some() || did.way.is_some()) {
        lock(&session).watch.cancel();
    }
}
fn answered(input: &str) -> Result<Value, String> {
    let action: Action = serde_json::from_str(input).map_err(|e| format!("cannot be read, column {}", e.column()))?;
    Ok(match action {
        Action::Lay(q) => json!(q.laid()),
        Action::Step(q) => {
            let session = SESSIONS.get(q.id);
            let mut s = lock(&session);
            if q.peek {
                let r = s.clone().step(*q)?;
                json!(Reply { needs_trip: r.needs_trip, show: r.show, ..Reply::default() })
            } else {
                json!(s.step(*q)?)
            }
        }
        Action::Stop(q) => {
            let mut book = match SESSIONS.end(q.id) {
                Some(session) => std::mem::take(&mut lock(&session).book),
                None => Kept::read(q.kept.as_deref()).get_off,
            };
            json!(book.stop().into_iter().map(|o| alarm(o, &[])).collect::<Vec<_>>())
        }
        Action::Back(q) => json!(round::back(&q)),
    })
}

/// What is known of the rides whatever the clock says, by the vehicle that each begins with. No place is in it.
#[derive(Default, Deserialize, Serialize)]
#[serde(default, rename_all = "camelCase")]
struct Kept {
    gone: Option<String>,
    early: Option<String>,
    passed: Option<String>,
    riding: BTreeSet<String>,
    arrived: bool,
    get_off: get_off::State,
}
impl Kept {
    fn read(kept: Option<&str>) -> Self {
        kept.and_then(|k| serde_json::from_str(k).ok()).unwrap_or_default()
    }
}

/// They got off the ride of this step.
#[derive(Clone, Copy)]
struct Off {
    step: usize,
    at: f64,
    place: Option<Place>,
}
/// What was found out of a step. `at_end`: when they came to its end, and where that was.
#[derive(Clone, Default)]
struct Past {
    mark: Mark,
    at_end: Option<(f64, Place)>,
    /// Told by the vehicle, not by a fix.
    is_told: bool,
    pieces: Vec<Piece>,
    /// Counts the changes of its line.
    laid: u32,
}
#[derive(Clone)]
struct Asked {
    id: u32,
    step: usize,
    /// The platform that it leads to.
    goal: Option<String>,
    from_km: f64,
    laid: u32,
    at: f64,
}

#[derive(Clone, Default)]
struct Session {
    /// How far the clock was ahead of the device's, and what it said.
    clock: Option<(f64, f64)>,
    journey: Option<i64>,
    version: i64,
    /// The version of the lines as the rules count it.
    revision: i64,
    layout: Arc<Vec<Line>>,
    trip: Option<Arc<Trip>>,
    /// The journey, and what the phone alone knows of it: `trip` is read of these, and of the times that the place of their vehicle makes.
    record: Option<Arc<Record>>,
    told: Arc<Told>,
    own: Option<OwnTimes>,
    own_at: f64,
    /// The journey has to be read again. It is another now, and the app has not been told yet.
    is_unread: bool,
    is_new: bool,
    /// Where they surely were on it last.
    place: At,
    /// The vehicle that the ride of each step begins with.
    keys: Vec<Option<String>>,
    /// The vehicle and the stop where they get off, by step: the ride's key in the book.
    exits: Vec<String>,
    options: Option<String>,
    seen: bool,

    /// By the device's clock.
    filter: Filter,
    recent: Vec<Fix>,
    fix: Option<(Fix, Place, f64)>,
    course: Course,
    heard: f64,
    round: Round,

    m: Memory,
    restore: Option<Restore>,
    found: Vec<Past>,
    asked: Option<Asked>,
    anchor: Option<Position>,
    station: Option<(Station, f64)>,
    off: Option<Off>,

    watch: watch::State,
    near: Arc<Vec<Candidate>>,
    /// Those around in the engine's words (`Trip`), and when that was (Unix s).
    around: Arc<(Vec<Vec<u8>>, f64)>,
    looked_at: f64,
    crowded: bool,
    /// They have taken an offer, and have not been told yet what came of it.
    owes: bool,
    /// What they are asked something for, how many questions there were, and at how many vias they have been who are in another vehicle.
    talk: Option<Talk>,
    questions: u32,
    been: usize,
    /// The other way they want, and since when the app is in front.
    another: Option<Wanted>,
    seen_from: f64,
    /// How the vehicle that a ride goes by now went to the one planned.
    which: Which,

    book: get_off::State,
    /// What is booked is for other moments of the device now.
    rebook: bool,
    /// Those said of which nothing is shown any more.
    hushed: BTreeSet<String>,
    kept: String,
}

impl Session {
    /// What they accept ends in exactly one of `install`, `rejected` and `lost`, whatever ends it. Only `cancel` is theirs, and needs no word.
    fn step(&mut self, mut q: Now) -> Result<Reply, String> {
        let cancels = q.did.cancel;
        let mut out = self.told(&mut q)?;
        let by = self.record.as_ref().and_then(|_| out.replace.take());
        if let Some(by) = by.filter(|by| self.is_replaced(by)) {
            // (what the trip says with that one)
            out = out.then(self.told(&mut q)?);
            out.onto = Some(Onto { step: by.step, which: by.which });
        }
        let owed = std::mem::replace(&mut self.owes, self.watch.is_taken()) || out.accepted;
        out.lost = owed && !(self.owes || out.install || out.rejected || cancels);
        Ok(out)
    }
    fn told(&mut self, q: &mut Now) -> Result<Reply, String> {
        let mut out = Reply::default();
        let is_new = self.journey != Some(q.journey);
        let trip = q.trip.take().map(|t| t.opened()).transpose()?;
        let is_told = trip.is_some();
        #[cfg(test)]
        let layout = q.layout.take().map(laid).transpose()?;
        #[cfg(not(test))]
        let layout = None::<Vec<Line>>;
        if !is_told && layout.is_none() && (is_new || self.version != q.version) {
            out.needs_trip = true;
            return Ok(out);
        }
        let mut did = std::mem::take(&mut q.did);
        if let Some((told, record, trip)) = trip {
            (self.told, self.record, self.trip) = (Arc::new(told), Some(Arc::new(record)), Some(Arc::new(trip)));
            (self.own, self.own_at) = (None, f64::NEG_INFINITY);
        }
        self.clock_moved(q);
        let heard = did.heard.take().filter(|_| !is_new).is_some_and(|h| self.answer(&h));
        let is_other = self.goes_by_place(q, heard, did.forget.is_some()) | std::mem::take(&mut self.is_unread);
        if is_other {
            self.read()?;
        }
        self.is_new |= is_told || is_other;
        let layout = layout.or_else(|| self.trip.as_ref().filter(|_| is_told || is_other).map(|t| t.lines.clone()));
        if is_new {
            (self.found, self.place) = (Vec::new(), At::default());
        }
        self.lay(q);
        if layout.as_ref().is_some_and(|l| l.len() != q.steps.len()) {
            return Err("not one line for each step".into());
        }
        if is_new {
            self.begin(q);
        }
        self.keys = keys(&q.steps);
        self.exits = exits(&q.steps);
        let changed_from = layout.map(|l| self.relay(l, q.version, is_new));
        if self.options.replace(q.options.clone()).is_some_and(|o| o != q.options) {
            self.watch.apply(q.now, watch::Action::Routing, Default::default());
            self.m.guide = Default::default();
            self.asked = None;
        }
        match (std::mem::replace(&mut self.seen, q.seen), q.seen) {
            (true, false) => drop(self.watch.apply(q.now, watch::Action::Suspend, Default::default())),
            (false, true) => self.seen_from = q.now,
            _ => {}
        }
        if let Some(f) = &did.forget {
            self.forget(f.switched);
        }
        let device = q.now - q.offset;
        let fixes = self.hear(&q.fixes, device);
        if q.returned {
            self.round.check(&fixes, device, &self.layout, q.peek);
        }
        if let Some(w) = did.walk {
            out.take = self.walked(w, q);
            if out.take.is_some() {
                return Ok(out);
            }
        }

        if let Some(s) = did.station.as_ref().filter(|s| s.strayed.is_some()) {
            out.take = self.strayed(s, q);
            return Ok(out);
        }

        let vehicle = self.vehicle(q);
        if self.time_walks(q) {
            self.lay(q);
        }
        let mut input = Input {
            now: q.now,
            version: self.revision,
            planned: q.planned,
            pace: Some(q.pace),
            end: q.end,
            destination: q.destination,
            starts_elsewhere: q.starts_elsewhere,
            fix: self.fix.map(|(raw, point, acc)| Observation { point, acc, raw: reading(&raw, q.offset) }),
            recent: self.recent.iter().map(|f| reading(f, q.offset)).collect(),
            vehicle,
            restore: self.restore.take(),
            anchor: self.anchor.take(),
            changed_from,
            reroute: Some(q.margin_s),
            station: None,
            steps: std::mem::take(&mut q.steps),
        };
        #[cfg(test)]
        let mut told = Followed::new(std::mem::take(&mut q.vias), &mut input.steps, &self.layout);
        self.mark(&mut input, q.margin_s);
        input.station = self.station(did.station, &input);
        let (effects, view) =
            input.advance(&self.layout.clone(), &mut self.m).ok_or("the steps do not fit their lines")?;
        self.note(&effects, &input, &mut out);
        self.place = self.stands(&view);
        let mut laid = self.trip.clone().map(|t| (t.lay(when(q), &self.known_steps(), &self.place), t));
        if let Some((l, t)) = &mut laid {
            if let Some(record) = self.record.as_ref().filter(|_| std::mem::take(&mut self.is_new)) {
                (l.lines, l.shown) = (Some(t.shapes()), Some(Shown::of(record, t)));
            }
        }
        let rows = laid.as_ref().map(|(l, t)| Followed::of(t, l, q.now / 1000., self.place));
        #[cfg(test)]
        let rows = rows.or_else(|| {
            told.at(q.now, self.place, self.passed());
            Some(told)
        });
        let rows = rows.unwrap_or_default();
        let vias = (vias::been(&rows, &view), vias::staying(&rows, self.m.track.map(|t| t.snap.i)));
        if let Some((l, t)) = &mut laid {
            l.lost = t.lost(l, self.ahead(&view, vias.1), q.now / 1000.);
        }

        let active = q.offers && view.watch;
        self.answered(did.way, did.trips, active, q, &mut out)?;
        let taps = [
            did.dismiss.then_some(watch::Action::Dismiss),
            did.cancel.then_some(watch::Action::Cancel),
            did.accept.as_ref().map(|t| watch::Action::Take { id: t.id }),
        ];
        for tap in taps.into_iter().flatten() {
            let o = self.watch.apply(q.now, tap, Default::default());
            self.watched(o, &mut out);
        }
        let accepted = did.accept.map(|t| t.id).filter(|_| out.accepted);
        if did.cancel || did.another.is_some() || accepted.is_some() {
            (self.talk, self.another) = (None, did.another.map(|want| Wanted { want, since: q.now }));
        }
        let goes = self.goes_another_way(q, &view).map(|w| For::Way(w.want)).or(accepted.map(For::Offer));
        let begins = input.steps[0].t0.or(q.planned);
        let way = self.converse(&rows, &view, q.now, goes, did.been, &mut out);
        out.another = way.map(|(want, been)| Self::way(&rows, &want, been, q, &view, begins));
        self.observe(active, q, &input.steps, &mut out);
        if let Some(p) = &mut out.plan {
            p.vias = self.stays_on_board(&rows, &view, p.taking);
        }
        let said = self.alarms(&view, did.rebook, q, &mut out);
        let (care, hear) = self.round.goes_on(q, &input.steps, &self.layout, &view, &self.m);
        out.hear = hear.map(|id| Hear { id, question: self.held(q) });
        let offer = self.watch.offer.as_ref().and_then(|o| self.offer(o, q, &input.steps));
        let lead = (!q.browsing).then(|| self.lead(&view, &input.steps, device));
        out.show = Some(self.show(view, said, offer, care, vias, q.offset));
        if let Some(show) = &mut out.show {
            (show.trip, show.lead) = (laid.map(|l| l.0), lead);
        }
        let keep = serde_json::to_string(&self.known()).unwrap();
        if keep != self.kept {
            self.kept.clone_from(&keep);
            out.keep = Some(keep);
        }
        Ok(out)
    }

    // MARK: The journey

    fn read(&mut self) -> Result<(), String> {
        if let Some(record) = &self.record {
            self.trip = Some(Arc::new(Told::clone(&self.told).read(record, self.own.as_ref())?));
        }
        Ok(())
    }
    /// The live times of it that the engine was asked for. False: nobody waits for them any more.
    fn answer(&mut self, h: &Heard) -> bool {
        let answer = h.answer.as_deref().and_then(timeline::Answer::read);
        let vehicles = self.trip.as_ref().map(|t| t.keys().collect());
        let Some(at) = self.round.heard(h.id, answer.is_some(), vehicles) else { return false };
        if self.trip.as_ref().zip(answer.as_ref()).is_some_and(|(t, a)| t.is_whole_by(a, at / 1000.)) {
            self.round.checked = Some(at);
        }
        let record = self.record.as_mut().map(Arc::make_mut);
        record.map(|r| r.hear(answer.as_ref(), 0, at / 1000.)).is_some()
    }
    fn held(&self, q: &Now) -> String {
        let at = q.engine_now.unwrap_or(q.now) / 1000.;
        self.record.as_ref().map_or_else(String::new, |r| timeline::question([&**r], at))
    }
    /// The vehicle they are in goes by its place: that knows better when it is where than what the engine heard last. Whether that makes another journey of it.
    fn goes_by_place(&mut self, q: &Now, heard: bool, is_over: bool) -> bool {
        let looks = heard || is_over || !(0. ..OWN_EVERY).contains(&(q.now - self.own_at));
        let Some((trip, record)) = self.trip.as_ref().zip(self.record.as_ref()).filter(|_| !q.peek && looks) else {
            return heard;
        };
        self.own_at = q.now;
        let own = q.own.and_then(|id| own::times(id, q.now / 1000., (q.now - q.offset) / 1000.));
        let own = own.map(|(id, is_seen, times)| OwnTimes { id, is_seen, times }).filter(|o| record.hears(o));
        // (with the engine's own all of it is written anew)
        let is_news = heard
            || match (&own, &self.own) {
                (Some(own), Some(was)) => own.id != was.id || trip.is_news(own),
                (Some(own), None) => trip.is_news(own),
                (None, was) => was.is_some(),
            };
        if is_news {
            self.own = own;
        }
        is_news
    }
    /// The vehicle that an offer they took is about goes in the place of a ride. False: it is none for it.
    fn is_replaced(&mut self, by: &Replace) -> bool {
        let (Some(record), Some(trip)) = (self.record.as_mut(), self.trip.as_ref()) else { return false };
        let of = |t: &&Vec<u8>| timeline::trip_key(t).as_ref() == Some(&by.key);
        let Some(words) = self.around.0.iter().find(of) else { return false };
        self.is_unread = trip.swap(Arc::make_mut(record), by.step, words, self.around.1);
        self.is_unread
    }
    /// The step from which on a change can still be missed: of who walks to a ride, the next one.
    fn ahead(&self, view: &View, staying: f64) -> usize {
        let Some(t) = self.m.track.filter(|_| view.gps) else { return 0 };
        let walks = !t.arrived && self.trip.as_ref().is_some_and(|trip| trip.walks_to_a_ride(t.snap.i));
        t.snap.i + usize::from(walks && staying <= 0.)
    }
    /// Its steps by now.
    fn lay(&self, q: &mut Now) {
        let Some(trip) = &self.trip else { return };
        let (known, now) = (self.known_steps(), q.now / 1000.);
        let laid = trip.lay(when(q), &known, &self.place);
        (q.planned, q.end) = (Some(trip.dep * 1000.), Some(trip.over(now, &known) * 1000.));
        q.steps = trip.live(&laid, now);
    }
    fn ends(&self, step: usize) -> String {
        self.trip.as_ref().map_or_else(String::new, |t| t.ends(step))
    }
    fn known_steps(&self) -> Vec<Found> {
        let secs = |t: Option<f64>| t.map(|t| t / 1000.);
        let found = self.found.iter().map(|f| Found {
            got: f.at_end.map(|(t, p)| (t / 1000., p)),
            seen: secs(f.mark.seen),
            eta: secs(f.mark.eta),
            walk_s: f.mark.walk_s,
            minutes: f.mark.minutes,
            rate: f.mark.rate,
            limit_s: f.mark.limit_s,
            walked: f.mark.walked,
        });
        found.collect()
    }

    // MARK: What is other than before

    fn known(&self) -> Kept {
        let key = |i: Option<usize>| i.and_then(|i| self.keys.get(i)?.clone());
        // (not yet with those of before the end of the app)
        let r = self.restore.clone().unwrap_or_else(|| self.restoring());
        Kept {
            gone: key(r.gone),
            early: key(r.early),
            passed: key(r.passed),
            riding: r.riding.iter().filter_map(|&i| key(Some(i))).collect(),
            arrived: r.arrived,
            get_off: self.book.clone(),
        }
    }
    fn restoring(&self) -> Restore {
        let m = &self.m;
        Restore { gone: m.gone, early: m.early, passed: m.passed, riding: m.riding.clone(), arrived: m.permanent }
    }
    fn restored(&self, k: &Kept) -> Restore {
        let at = |key: &Option<String>| key.as_ref().and_then(|k| self.keys.iter().position(|x| x.as_ref() == Some(k)));
        Restore {
            gone: at(&k.gone),
            early: at(&k.early),
            passed: at(&k.passed),
            riding: k.riding.iter().filter_map(|k| at(&Some(k.clone()))).collect(),
            arrived: false,
        }
    }
    /// The fixes are judged afresh. What is known of the rides stays.
    fn afresh(&mut self, known: Option<Restore>) {
        self.m = self.m.afresh();
        (self.restore, self.asked, self.anchor, self.station) = (known, None, None, None);
    }
    /// Another plan than before, or the first one.
    fn begin(&mut self, q: &Now) {
        let is_first = self.journey.is_none();
        let known = if is_first { Kept::read(q.kept.as_deref()) } else { self.known() };
        self.journey = Some(q.journey);
        self.keys = keys(&q.steps);
        // (who arrived by another plan goes on now)
        let arrived = is_first && known.arrived;
        self.afresh(Some(Restore { arrived, ..self.restored(&known) }));
        self.book = known.get_off;
        self.m.last_seen = None;
        (self.off, self.found, self.near, self.crowded) = (None, Vec::new(), Arc::default(), false);
        (self.talk, self.another) = (None, None);
        self.round.anew();
        self.watch.apply(q.now, watch::Action::Replan, Default::default());
    }
    /// The clock of the journey was put right, or the device's back: the moments kept move with it.
    fn clock_moved(&mut self, q: &Now) {
        let was = self.clock.replace((q.offset, q.now));
        let by = was.map_or(0., |(offset, now)| jump(q.offset - offset, q.now - now));
        if by.abs() < SAME_MS {
            return;
        }
        if let Some(record) = &mut self.record {
            Arc::make_mut(record).clock_moved(by / 1000.);
            self.is_unread = true;
        }
        for f in &mut self.found {
            let shift = |t: &mut Option<f64>| *t = t.map(|t| t + by);
            shift(&mut f.mark.seen);
            shift(&mut f.mark.eta);
            f.at_end = f.at_end.map(|(t, p)| (t + by, p));
        }
        if let Some(off) = &mut self.off {
            off.at += by;
        }
        if let Some(w) = &mut self.another {
            w.since += by;
        }
        self.seen_from += by;
        self.book.moved(by / 1000.);
        self.round.clock_moved(by);
        self.rebook = true;
        let (known, moved) = (self.restore.take().unwrap_or_else(|| self.restoring()), self.m.moved(by));
        self.afresh(Some(known));
        self.m = moved;
        (self.near, self.crowded) = (Arc::default(), false);
        self.watch.apply(q.now, watch::Action::Clock, Default::default());
    }
    /// Where they were counts no more: the journey goes by its times until there is another fix.
    /// What came of its rides stays, so that nobody is told to get off a ride they have left. Unless none of it was so.
    fn forget(&mut self, switched: bool) {
        (self.filter, self.fix, self.off, self.course) = Default::default();
        self.recent.clear();
        self.hushed.extend(self.book.said().cloned());
        let known = self.restore.take().unwrap_or_else(|| self.restoring());
        self.afresh((!switched).then_some(Restore { early: None, arrived: false, ..known }));
        self.m.last_seen = None;
        for f in &mut self.found {
            if switched || f.is_told {
                (f.at_end, f.is_told) = (None, false);
            }
        }
        if switched {
            self.book = get_off::State::default();
        }
    }
    /// The first step whose line is another one now.
    fn relay(&mut self, layout: Vec<Line>, version: i64, is_new: bool) -> usize {
        self.version = version;
        if !is_new && *self.layout == layout {
            return layout.len();
        }
        self.revision += 1;
        self.found.resize_with(layout.len(), Past::default);
        // (by itself, wherever in the journey it is)
        let is_same = |i: usize| self.layout.get(i).is_some_and(|l| *l == Line { start: l.start, ..layout[i].clone() });
        for (i, f) in self.found.iter_mut().enumerate() {
            if !is_same(i) {
                f.laid += 1;
                f.pieces.clear();
            }
        }
        // (another walk's line is nothing to the one they are on)
        if usize::try_from(self.m.guide.step).is_ok_and(|i| i < layout.len() && is_same(i)) {
            self.m.guide.version = self.revision;
        }
        let changed = (0..layout.len()).find(|&i| self.layout.get(i) != layout.get(i));
        self.layout = Arc::new(layout);
        changed.unwrap_or(self.layout.len())
    }

    // MARK: Fixes and the vehicle

    /// Those that are new.
    fn hear(&mut self, fixes: &[Fix], device: f64) -> Vec<Fix> {
        // (the device's clock was put back: what comes now is new all the same)
        let ahead = device + 5000.;
        if self.heard > ahead {
            self.recent.retain(|f| f.t <= ahead);
            (self.filter, self.heard) = (Filter::default(), self.recent.last().map_or(f64::NEG_INFINITY, |f| f.t));
            self.course = Course::default();
            self.fix = self.fix.filter(|f| f.0.t <= ahead);
        }
        let mut fixes: Vec<_> = fixes.iter().filter(|f| f.t > self.heard && f.t <= ahead).copied().collect();
        fixes.sort_by(|a, b| a.t.total_cmp(&b.t));
        for f in &fixes {
            self.heard = f.t;
            let is = self.filter.update(*f);
            if is.taken {
                self.fix = Some((*f, is.ll, is.acc));
                self.course.note(*f);
            }
            self.recent.push(*f);
        }
        self.recent.retain(|f| f.t > device - RECENT_MS);
        fixes
    }
    fn vehicle(&mut self, q: &Now) -> Vehicle {
        let (steps, now) = (&q.steps, q.now);
        let v = q.own.and_then(|id| own::aboard(id, now / 1000., (now - q.offset) / 1000.));
        let on = |id: &str| steps.iter().position(|s| s.legs.iter().any(|l| l.key == id));
        let to = |id: &str, seq: i64| {
            steps.iter().position(|s| s.legs.last().is_some_and(|l| l.key == id && i64::from(l.to) == seq))
        };
        if let Some((v, off)) = v.as_ref().and_then(|v| Some((v, v.got_off.as_ref()?))) {
            let is_on = v.id.as_ref() == Some(&off.id);
            match to(&off.id, off.seq) {
                // (they are in it again)
                Some(step) if is_on => self.off = self.off.filter(|o| o.step != step),
                // (the train goes on under another number, with them)
                Some(step) if steps.get(step + 1).is_some_and(|s| s.through) => {}
                Some(step) if self.off.is_none_or(|o| o.step < step) => {
                    let at = now - (v.now - off.t) * 1000.;
                    self.off = Some(Off { step, at, place: off.at });
                    if let Some(f) = self.found.get_mut(step).filter(|f| f.at_end.is_none()) {
                        f.at_end = off.at.or(steps[step].to).map(|p| (at, p));
                        f.is_told = true;
                    }
                }
                _ => {}
            }
        }
        let off = self.off;
        let left = Vehicle {
            got_off: off.map(|o| o.step),
            off_at: off.map(|o| o.at),
            off_place: off.and_then(|o| o.place),
            ..Vehicle::default()
        };
        let Some(v) = v else { return left };
        let step = v.id.as_deref().and_then(on);
        Vehicle {
            carried_on: step.filter(|_| v.is_aboard),
            under_way: step.filter(|_| v.is_under_way),
            watched: v.id.is_none() && v.has_plan,
            detected: v.id.is_some(),
            standing: v.id.as_deref().zip(v.stands).and_then(|(id, seq)| to(id, seq)),
            early: v.got_off_early.as_ref().and_then(|e| on(&e.id)),
            early_at: v.got_off_early.as_ref().map(|e| e.t * 1000.),
            ..left
        }
    }

    // MARK: The walk from where they are

    /// What the engine says of the way from where they were. Whether they go by it from now on.
    fn walked(&mut self, w: Walked, q: &Now) -> Option<Take> {
        let asked = self.asked.take_if(|a| a.id == w.id)?;
        let (i, t) = (asked.step, self.m.track);
        let (line, found) = (self.layout.get(i)?, self.found.get(i)?);
        let mut walked = behind(line, asked.from_km);
        let left = walked.last().and_then(|p| p.points.last().copied()).or_else(|| line.first_ahead());
        if let Some((a, b)) = left.zip(w.line.as_ref().and_then(|l| l.first().copied())) {
            go_on(&mut walked, a, b, None);
        }
        let walked = without_loops(walked);
        // (another line since, or it leads elsewhere now)
        let is_same = asked.laid == found.laid && asked.goal == goal(&q.steps, i);
        let answer = guidance::Answer {
            id: w.id,
            current: t.map(|t| t.snap.i as i32),
            superseded: !is_same || self.station.as_ref().is_some_and(|(s, _)| s.step == i && s.at >= asked.at),
            arrived: self.m.permanent || t.is_some_and(|t| t.arrived),
            missed: t.is_some_and(|t| t.missed.is_some()),
            refused: w.refused,
            approximate: w.approximate,
            start: w.start,
            line: w.line,
            point: self.fix.map(|f| f.1),
            at: self.fix.map(|f| f.0.t + q.offset),
            acc: self.fix.map(|f| f.2.max(f.0.acc)),
            done_km: Some(walked.iter().map(WalkedPiece::km).sum()),
        };
        let version = if is_same { self.revision } else { self.m.guide.version };
        let d = self.m.guide.next(i as i32, version, q.now, guidance::Event::Answer(Box::new(answer)));
        self.anchor = d.anchor.filter(|_| d.take).map(|a| Position { i, km_in: a.km_in });
        let ends = self.ends(i);
        self.anchor.map(|_| Take { step: i, ends, walked })
    }
    /// What is behind them on a walk through a station: the street to it, its way as far as they were on that, and from there where they went.
    fn strayed(&self, s: &Matched, q: &Now) -> Option<Take> {
        let new = s.strayed.as_ref()?;
        let t = self.m.track.filter(|t| t.snap.i == s.step && !t.arrived && t.missed.is_none())?;
        let line = self.layout.get(s.step).filter(|l| !l.ride())?;
        let was_matched = self.station.as_ref().is_some_and(|(w, _)| w.step == s.step);
        let km = match (line.walked, new.joined) {
            (0, Some(m)) => s.from_km + m / 1000.,
            (0, None) if q.steps[s.step].indoor && !was_matched => s.from_km.min(t.snap.km_in),
            // (nobody looked for a while, as with the phone locked: as far as they were on the way since)
            (0, None) => t.snap.km_in,
            _ if new.past.is_none() => t.snap.km_in,
            _ => line.done(),
        };
        let mut walked = behind(line, km);
        let reach = |walked: &mut Vec<WalkedPiece>, p: Option<&Place>, level: Option<&f64>| {
            if let Some((&a, &b)) = walked.last().and_then(|w| w.points.last()).zip(p) {
                go_on(walked, a, b, level.copied());
            }
        };
        if let Some(past) = &new.past {
            reach(&mut walked, past.points.first(), past.levels.first());
            walked.push(past.clone());
        }
        reach(&mut walked, Some(&new.to), new.level.as_ref());
        Some(Take { step: s.step, ends: self.ends(s.step), walked: without_loops(walked) })
    }
    /// How long the walks from where they were take. Their new line says how fast they are, and what is walked of them counts too.
    /// Whether anything of them is another now.
    fn time_walks(&mut self, q: &Now) -> bool {
        let mut is_other = false;
        for (i, st) in q.steps.iter().enumerate() {
            let f = &mut self.found[i];
            if f.pieces == st.pieces {
                continue;
            }
            f.pieces.clone_from(&st.pieces);
            is_other = true;
            let line = &self.layout[i];
            let on = match (self.anchor, self.m.track) {
                (Some(a), _) if a.i == i => Some(a.km_in),
                (None, Some(t)) if t.snap.i == i => self.fix.and_then(|f| line.ahead_of(f.1)).map(|(_, km)| km),
                _ => None,
            };
            let times = (!st.pieces.is_empty()).then(|| {
                Walk {
                    pieces: st.pieces.clone(),
                    pace: q.pace,
                    done_km: line.done(),
                    on_km: on.map_or(0., |km| km - line.done()),
                    now: q.now,
                    fix_at: self.fix.map(|f| f.0.t + q.offset),
                    past_eta: f.mark.eta.filter(|_| self.m.track.is_some_and(|t| t.snap.i > i)),
                }
                .times()
            });
            f.mark.eta = times.as_ref().map(|t| t.eta);
            f.mark.rate = times.as_ref().map(|t| t.s_per_m);
            f.mark.walk_s = times.as_ref().map(|t| t.walk_s);
            f.mark.minutes = times.as_ref().map(|t| t.minutes);
        }
        is_other
    }

    // MARK: The steps

    /// Each with what is known of it by now.
    fn mark(&mut self, input: &mut Input, margin_s: f64) {
        for (i, f) in self.found.iter_mut().enumerate() {
            f.mark.limit_s = if f.pieces.is_empty() { None } else { input.budget(i, margin_s).limit_s };
            let st = &mut input.steps[i];
            // (a walk that ends elsewhere now has not come to its end yet)
            let is_there = |p: Place| !st.legs.is_empty() || st.to.is_some_and(|to| dist_m(p, to) < 1.);
            (f.mark.got, f.mark.place) = f.at_end.filter(|e| is_there(e.1)).unzip();
            (st.got, st.seen, st.rate, st.eta) = (f.mark.got.is_some(), f.mark.seen, f.mark.rate, f.mark.eta);
        }
    }
    fn station(&self, did: Option<Matched>, input: &Input) -> Option<Station> {
        let was = self.station.as_ref();
        let on = |s: &Matched| self.m.track.is_some_and(|t| t.snap.i == s.step && !t.arrived && t.missed.is_none());
        let Some(s) = did.filter(|s| on(s) && !self.layout[s.step].ride()) else {
            return was.map(|(s, _)| s.clone());
        };
        let was = was.filter(|(w, _)| w.step == s.step && !s.new_line);
        let ride = input.steps.get(s.step + 1).filter(|_| self.layout[s.step + 1].ride());
        Some(Station {
            step: s.step,
            at: input.now,
            goal: ride.map(|r| r.key.clone()),
            there: s.there,
            elsewhere: s.elsewhere,
            walked_at: was.map_or(input.now, |(w, _)| w.walked_at),
            advance: Some(StationAdvance { metres: s.metres, from_km: s.from_km, previous: was.map(|(_, m)| *m) }),
        })
    }
    fn note(&mut self, e: &Effects, input: &Input, out: &mut Reply) {
        if let Some(((metres, at), s)) = e.station_walk.zip(input.station.as_ref()) {
            self.station = Some((Station { walked_at: at, advance: None, ..s.clone() }, metres));
        }
        for &(i, at) in &e.reached {
            let f = &mut self.found[i];
            f.at_end = input.steps[i].to.map(|p| (at, p));
            (f.mark.got, f.mark.place) = (Some(at), input.steps[i].to);
        }
        if let Some(i) = e.walked {
            self.found[i].mark.walked = true;
        }
        for f in self.found.iter_mut().skip(e.seen_from.unwrap_or(usize::MAX)) {
            if f.mark.got.is_none() {
                f.mark.seen = Some(input.now);
            }
        }
        if let Some((i, at)) = e.eta {
            self.found[i].mark.eta = Some(at);
        }
        let Some(d) = &e.walk else { return };
        if !d.asking {
            self.asked = None;
        }
        if let Some(((from_km, b), fix)) = d.from_km.zip(d.budget).zip(input.fix) {
            let step = self.m.guide.step as usize;
            let laid = self.found[step].laid;
            let heading = self.fix.and_then(|f| self.course.on_foot(f.0.t));
            self.asked = Some(Asked { id: d.id, step, goal: goal(&input.steps, step), from_km, laid, at: input.now });
            out.walk = Some(WalkAsk { id: d.id, step, from: fix.point, heading, time: b.time, limit_s: b.limit_s });
        }
    }

    // MARK: Another vehicle than planned

    fn watched(&self, o: watch::Output, out: &mut Reply) {
        out.accepted |= o.accepted;
        out.install |= o.switch;
        out.rejected |= o.rejected;
        if let Some(p) = self.watch.pending.as_ref().filter(|_| o.plan) {
            let taking = self.watch.taking;
            out.plan =
                Some(Plan { id: p.id, key: p.key.clone(), last_seq: p.last, next_seq: p.next, taking, vias: vec![] });
        }
    }
    fn answered(
        &mut self,
        way: Option<Planned>,
        trips: Option<Trips>,
        active: bool,
        q: &Now,
        out: &mut Reply,
    ) -> Result<(), String> {
        // (an error says nothing of a place)
        fn read<T: serde::de::DeserializeOwned>(words: Option<String>) -> Result<Option<T>, String> {
            words.map(|w| serde_json::from_str(&w)).transpose().map_err(|_| "not the engine's words".into())
        }
        if let Some(w) = way {
            let planned = watch::Action::Planned { id: w.id, active, end: q.end, way: read(w.way)?, down: w.down };
            let o = self.watch.apply(q.now, planned, Default::default());
            self.watched(o, out);
        }
        if let Some(t) = trips {
            let answer = t.answer.as_deref().and_then(timeline::around);
            let around: Option<ride::Around> = read(answer.as_ref().map(|a| a.1.clone()))?;
            let looked = watch::Action::Looked { id: t.id, ok: around.is_some() };
            if self.watch.apply(q.now, looked, Default::default()).accepted {
                let around = around.unwrap_or_default();
                self.around = Arc::new((answer.unwrap_or_default().0, self.looked_at / 1000.));
                self.crowded = around.crowded;
                self.near = Arc::new(around.trips.into_iter().map(Candidate::from).collect());
            }
        }
        Ok(())
    }
    fn observe(&mut self, active: bool, q: &Now, steps: &[Live], out: &mut Reply) {
        let rides: Vec<_> = (0..steps.len()).filter(|&i| active && self.layout[i].ride()).collect();
        let mut around = watch::Around::default();
        if active {
            around.crowded = self.crowded;
            around.fixes.extend(self.recent.iter().filter(|f| q.rides_since.is_none_or(|t| f.t >= t)).map(|f| {
                ride::Fix { ll: [f.ll.lon, f.ll.lat], t: f.t + q.offset, acc: f.acc, speed: f.speed, course: f.course }
            }));
            around.cands.extend(rides.iter().filter_map(|&i| planned(&steps[i], &self.layout[i])));
            around.cands.extend(self.near.iter().cloned());
        }
        let action = watch::Action::Observe {
            active,
            available: q.seen,
            rides: rides.iter().map(|&i| facts(&steps[i], steps.get(i + 1))).collect(),
        };
        let o = self.watch.apply(q.now, action, around);
        if o.look.is_some() {
            self.looked_at = q.now;
        }
        out.look = o.look.as_ref().map(|l| Look {
            id: l.id,
            center: Place { lat: l.center[1], lon: l.center[0] },
            heading: l.heading,
            half: l.half,
        });
        if let Some(((i, _), key)) = o.replace.zip(self.watch.taken.clone()) {
            self.which = self.which(&key, &steps[rides[i]]);
            out.replace = Some(Replace { step: rides[i], key, which: self.which });
        }
        self.watched(o, out);
        if out.plan.as_ref().is_none_or(|p| p.taking) {
            return;
        }
        let Some(p) = &self.watch.pending else { return };
        let mine = rides.iter().map(|&i| &steps[i]).find(|s| ahead(s, q.now));
        let which = match mine {
            _ if self.watch.taken.as_ref() == Some(&p.key) => self.which,
            Some(ride) => self.which(&p.key, ride),
            None => Which::Another,
        };
        self.watch.pending.as_mut().unwrap().which = which;
    }
    /// What there is to say of it.
    fn offer(&self, o: &watch::Request, q: &Now, steps: &[Live]) -> Option<Offer> {
        let way = o.way.as_ref()?;
        let mut rides: Vec<(String, String)> = vec![];
        for s in steps.iter().filter(|s| !s.legs.is_empty() && ahead(s, q.now)) {
            let to = s.calls.last().and_then(|c| c.station.clone()).unwrap_or_default();
            match rides.last_mut().filter(|_| s.through) {
                Some(ride) => ride.1 = to,
                None => rides.push((s.line.clone().unwrap_or_default(), to)),
            }
        }
        let kind = if self.watch.taken.as_ref() == Some(&o.key) {
            OfferKind::Taken
        } else if steps.iter().flat_map(|s| &s.legs).any(|l| l.key == o.key) {
            OfferKind::Still
        } else if !rides.is_empty() && rides == way.rides {
            OfferKind::Times
        } else {
            OfferKind::Vehicle
        };
        let later = q.end.map_or(0., |end| ((way.arrival - end) / 60_000.).round()) as i64;
        Some(Offer {
            id: o.id,
            key: o.key.clone(),
            next_seq: o.next,
            kind,
            which: o.which,
            arrival: way.arrival,
            later,
        })
    }
    /// Whether the other way they want begins where they are known to be now. The phone asks for no position while it is locked: as the app comes to the front the last one is old, and a
    /// new one may be a moment away. Of who has not been seen anywhere yet, as at the start of the app, it is waited for longer.
    fn goes_another_way(&mut self, q: &Now, view: &View) -> Option<Wanted> {
        let since = if q.seen { self.seen_from } else { self.another.as_ref()?.since };
        let known = view.onward.start.is_some() || view.onward.strayed.is_some();
        let wait = if known { POSITION } else { FIRST_POSITION };
        // (who only looks at a journey is not waited for)
        if q.located && !view.usable && q.now < since + wait && (!q.browsing || view.onward.strayed.is_some()) {
            return None;
        }
        self.another.take()
    }
    /// How the vehicle `key` goes to this ride, by when it leaves the stop where they get on.
    fn which(&self, key: &str, ride: &Live) -> Which {
        let from = ride.calls.first().and_then(|c| c.station.as_ref());
        let vehicle = self.near.iter().find(|c| c.key == key);
        let dep = vehicle.and_then(|c| c.stops.iter().find(|s| Some(&s.station) == from)?.dep);
        match dep.zip(ride.t0).map(|(dep, planned)| dep * 1000. - planned) {
            Some(by) if by >= 30_000. => Which::Later,
            Some(by) if by <= -30_000. => Which::Earlier,
            _ => Which::Another,
        }
    }

    // MARK: "Get off now"

    /// The ride of which it is said, if any.
    fn alarms(&mut self, view: &View, rebook: bool, q: &Now, out: &mut Reply) -> Option<usize> {
        let now = q.now / 1000.;
        let alight = q.alight.unwrap_or(true);
        let looks: Vec<_> = view
            .exits
            .iter()
            .map(|e| get_off::Look {
                key: self.exits[e.i].clone(),
                is_ahead: alight && e.look.is_ahead,
                was_on: alight && e.look.was_on,
                seen: None,
                ..e.look.clone()
            })
            .collect();
        self.rebook |= rebook;
        // (nothing is booked, said or taken back before that is known)
        if q.alight.is_some() {
            let mut orders = Vec::new();
            if !q.rings {
                orders.extend(self.book.due(&looks, now).into_iter().map(|key| Order::Book { key, at: None }));
            }
            orders.extend(self.book.sync(looks.clone(), std::mem::take(&mut self.rebook), now));
            out.alarms.extend(orders.into_iter().map(|o| alarm(o, &self.exits)));
        }
        if !alight {
            self.hushed.extend(self.book.said().cloned());
        }
        self.hushed.retain(|key| self.book.is_said(key));
        let is_said = |l: &&get_off::Look| l.is_ahead && self.book.is_said(&l.key) && !self.hushed.contains(&l.key);
        let ahead = looks.iter().rev().find(is_said).and_then(|l| self.exits.iter().position(|k| *k == l.key));
        ahead.or_else(|| out.alarms.iter().rev().find(|a| a.kind == AlarmKind::Now)?.step)
    }

    fn show(
        &self,
        view: View,
        get_off: Option<usize>,
        offer: Option<Offer>,
        care: Care,
        (been, staying): (usize, f64),
        offset: f64,
    ) -> Show {
        let m = &self.m;
        Show {
            view,
            track: m.track.map(|t| On {
                i: t.snap.i,
                km_in: t.snap.km_in,
                km: t.snap.km,
                d: t.snap.d,
                aside: t.aside,
                walked_km_in: t.snap.walked_km_in,
                off: t.counts.off,
                on_route: t.counts.on_route,
                arrived: t.arrived,
                missed: t.missed,
            }),
            settled: m.permanent,
            fix: self.fix.map(|(raw, point, acc)| Reading { ll: point, t: raw.t + offset, acc, speed: raw.speed }),
            riding: m.riding.iter().copied().collect(),
            boarding: m.boarding.result,
            early: m.early,
            gone: m.gone,
            passed: m.passed,
            offer,
            asking: self.asked.is_some(),
            other: self.watch.other,
            been,
            staying,
            question: self.question(),
            get_off,
            trip: None,
            lead: None,
            #[cfg(test)]
            marks: self.found.iter().map(|f| f.mark.clone()).collect(),
            care,
        }
    }
}

fn when(q: &Now) -> When {
    When { now: q.now / 1000., engine: q.engine_now.unwrap_or(q.now) / 1000. }
}
/// By how much a clock was put right, and not only gone on, that is `by` further ahead of the device's now and has moved by `moved`.
fn jump(by: f64, moved: f64) -> f64 {
    if by.abs() < SAME_MS {
        // (the device's was put back; what is left of it is the time between reading the two)
        return if moved < -2000. { moved } else { 0. };
    }
    // (else the device's was put wrong or right with it, and this one goes on)
    let is_moved = if by > 0. { moved >= by - 1000. } else { moved < 0. };
    if is_moved {
        by
    } else {
        0.
    }
}
fn reading(f: &Fix, offset: f64) -> Reading {
    Reading { ll: f.ll, t: f.t + offset, acc: f.acc, speed: f.speed }
}
/// The platform that a walk leads to.
fn goal(steps: &[Live], walk: usize) -> Option<String> {
    Some(steps.get(steps.get(walk)?.next?)?.key.clone())
}
fn keys(steps: &[Live]) -> Vec<Option<String>> {
    steps.iter().map(|s| s.legs.first().map(|l| l.key.clone())).collect()
}
fn exits(steps: &[Live]) -> Vec<String> {
    steps.iter().map(|s| s.legs.last().map_or_else(String::new, |l| format!("{}|{}", l.key, l.to))).collect()
}
fn alarm(o: Order, exits: &[String]) -> Alarm {
    let (key, at, kind) = match o {
        Order::Book { key, at: None } => (key, None, AlarmKind::Now),
        Order::Book { key, at } => (key, at.map(|t| t * 1000.), AlarmKind::Book),
        Order::Cancel { key } => (key, None, AlarmKind::Off),
    };
    Alarm { step: exits.iter().position(|k| *k == key), key, kind, at }
}
/// The lines that a test says itself.
#[cfg(test)]
fn laid(lines: Vec<wire::Line>) -> Result<Vec<Line>, String> {
    let mut start = 0.;
    lines
        .into_iter()
        .map(|l| {
            if l.points.len() != l.km.len() || l.walked > l.points.len() {
                return Err("not one distance for each point".into());
            }
            let line = Line {
                start,
                points: l.points.iter().zip(&l.km).map(|(p, km)| [p.lat, p.lon, *km]).collect(),
                walked: l.walked,
                guesses: l.guesses.iter().map(|g| [g.a, g.b]).collect(),
                mode: l.mode,
                levels: l.levels,
                stops: l.stops,
            };
            start += l.km.last().copied().unwrap_or_default();
            Ok(line)
        })
        .collect()
}

/// The ride of a step as the vehicle planned for it goes, where its way and its times are known.
fn planned(st: &Live, l: &Line) -> Option<Candidate> {
    let first = st.legs.first()?;
    let seq = |k: usize| st.legs.iter().flat_map(|l| &l.stops).find(|s| s.call == k).map(|s| s.seq);
    let secs = |t: Option<f64>| t.map(|t| t / 1000.);
    let stops: Vec<_> = l
        .stops
        .iter()
        .zip(&st.calls)
        .enumerate()
        .filter_map(|(k, (&km, c))| {
            let arr = secs(c.at).filter(|_| k > 0);
            Some(ride::Stop { seq: seq(k)?, km, arr, dep: secs(c.dep), station: String::new() })
        })
        .collect();
    let path: Vec<_> = l.points.iter().map(|p| [p[1], p[0]]).collect();
    (path.len() > 1 && stops.len() > 1).then(|| {
        let it = Candidate { key: first.key.clone(), planned: true, live: st.live, ..Candidate::default() };
        // (nobody sits in one that does not run)
        if first.cancelled {
            it
        } else {
            Candidate { path, stops, ..it }
        }
    })
}
/// It is not over yet.
fn ahead(st: &Live, now: f64) -> bool {
    st.t1.is_some_and(|t| t > now - 60_000.)
}
fn facts(st: &Live, next: Option<&Live>) -> watch::Ride {
    watch::Ride {
        keys: st.legs.iter().map(|l| l.key.clone()).collect(),
        exit: st.legs.first().map_or(0, |l| l.to),
        continues: next.is_some_and(|n| n.through),
        got: st.got,
        line: st.line.clone(),
        stations: st.calls.iter().filter(|c| !c.skipped).map(|c| c.station.clone().unwrap_or_default()).collect(),
    }
}
