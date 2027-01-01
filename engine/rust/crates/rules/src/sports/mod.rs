//! The ski and the bike add-on: which areas are read and shown, whether a day is measured and what of it is kept, the ways to a place and which lifts are open.
//! One session for each add-on, by a number the app chose. The app tells how things stand (`Now`), does what the answer says (`Reply`) and draws. docs/shared-logic.md
pub(super) mod area;
mod day;
mod lifts;
mod network;
mod piste;
mod speed;
#[cfg(test)]
mod tests;
mod trip;
mod watch;
mod way;
pub(super) mod wire;

use crate::sessions::{lock, ticket, Sessions};
use area::{distance, ranked, Area, Info, Sight, REACH_M};
use chrono::Timelike;
use kante_fares::day as calendar;
use lifts::{Page, Radar};
use serde_json::{json, Value};
use speed::{History, Stretch, Tracker};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use watch::{Seen, Watch};
use wire::*;

/// Further out the map shows no runs and trails.
const MIN_ZOOM: f64 = 9.5;
/// An older fix says where they were (s).
const OLD_S: f64 = 60.;
/// What was measured is stored at most this often (s).
const SAVE_MS: f64 = 30_000.;
/// What could not be read is asked for again after so long (ms).
const RETRY_MS: f64 = 60_000.;
/// So long a way waits for the lifts' states (ms).
const PATIENCE_MS: f64 = 3000.;
/// So many areas are kept in memory.
const MAX_AREAS: usize = 12;
/// A line of the kept text that is no day: on which one they stopped the measuring.
const STOPPED: &str = "stopped";

static SESSIONS: Sessions<Session> = Sessions::new();

/// Read by itself, as serde's own words may quote what they could not read.
pub(super) type Question = Box<serde_json::value::RawValue>;

/// An error never quotes a position.
pub(super) fn answer(input: &str) -> Result<Value, String> {
    let action: Action = serde_json::from_str(input).map_err(|e| format!("cannot be read, column {}", e.column()))?;
    Ok(match action {
        Action::Step(q) => json!(lock(&SESSIONS.get(q.id)).step(&q)?),
        Action::At(q) => json!(SESSIONS.peek(q.id).map_or_else(Here::default, |s| lock(&s).at(&q))),
        Action::Lifts(q) => json!(SESSIONS.peek(q.id).and_then(|s| {
            let closed = q.ski.and_then(|id| SESSIONS.peek(id)).map(|ski| lock(&ski).closed(q.now));
            lock(&s).lifts(&q, closed)
        })),
        Action::Find(q) => json!(SESSIONS.peek(q.id).map_or_else(Vec::new, |s| lock(&s).find(&q))),
        Action::Stop(q) => json!(SESSIONS.end(q.id).and_then(|s| {
            let mut s = lock(&s);
            (!s.unsaved.is_empty()).then(|| s.text())
        })),
    })
}

#[derive(Clone, Debug, PartialEq)]
enum Want {
    Areas,
    Maps,
    Area(String),
    Lifts(Page),
}

#[derive(Default)]
struct Session {
    sport: Sport,
    /// The app's clock and the device's (ms).
    now: f64,
    device: f64,

    list: Option<Vec<Info>>,
    maps: Option<Vec<piste::Map>>,
    areas: BTreeMap<String, Area>,
    /// What is being read, and when something last could not be.
    asked: HashMap<u64, Want>,
    failed: Vec<(Want, f64)>,

    busy: bool,
    radar: Radar,
    /// The areas whose lifts they asked about.
    allowed: BTreeSet<String>,
    lifts: (u32, Option<f64>),

    /// The last fix, by the app's clock, and the last one that was looked at.
    here: Option<(f64, Ll)>,
    seen: Option<(f64, Ll)>,
    welcomed: BTreeSet<String>,

    track: bool,
    stopped: Option<String>,
    watch: Watch,
    ends: Option<f64>,
    tracker: Tracker,
    history: History,
    /// The text last stored, or told to be.
    kept: Option<String>,
    damaged: bool,
    /// What was measured since, and since when.
    unsaved: Vec<(String, Stretch)>,
    since: f64,
    told: Option<Measured>,

    pace: Pace,
    goal: Option<Goal>,
    /// Since when the way is being looked for.
    finding: Option<f64>,
    ways: Option<Ways>,
    /// It could not be looked for as an area was not there: done again from then on.
    again: f64,

    offers: trip::Offers,
    day: day::Planning,
    /// The plans whose answers the app keeps.
    held: BTreeSet<u64>,
}

/// The way down that is shown, as a part of a trip (s).
fn counted(w: &Ways) -> Option<f64> {
    w.routes.get(w.chosen).map(|r| r.counted)
}
/// When the journeys begin where it ends. It stays while the way takes as long as before.
fn then(w: &mut Ways, goal: &Goal, now: f64) {
    let leave = goal.leave.map_or(now, |t| t.max(now));
    w.then = counted(w).filter(|_| goal.down).map(|s| trip::up(leave + s * 1000.));
}

/// What of the areas is around a place.
struct Around {
    /// The nearest first.
    areas: Vec<(Info, Option<Sight>)>,
    p: Ll,
}
impl Around {
    fn within(&self, metres: f64) -> impl Iterator<Item = &(Info, Option<Sight>)> {
        self.areas.iter().filter(move |a| a.0.bounds.holds(self.p, metres))
    }
    fn is_near(&self, metres: f64) -> bool {
        self.within(metres).any(|a| a.1.is_some_and(|s| s.nearest <= metres))
    }
}

impl Session {
    fn step(&mut self, q: &Now) -> Result<Reply, String> {
        if !q.now.is_finite() || !q.offset.is_finite() {
            return Err("a clock that says nothing".into());
        }
        let mut r = Reply::default();
        (self.sport, self.now, self.device) = (q.sport, q.now, q.now - q.offset);
        self.history(q.kept.as_deref());
        let was = self.watch.level;
        self.settings(q, &mut r);
        if let Some(f) = &q.did.file {
            self.read(f, &mut r);
        }
        self.look(q, &mut r);
        self.read_what_is_missing(q, &mut r);
        self.find_way(q, &mut r);
        self.offers(q, &mut r);
        self.plan_day(q, &mut r);
        let held: BTreeSet<u64> = self.offers.held().chain(self.day.held()).collect();
        let answered = q.did.plan.iter().map(|p| p.id).filter(|id| !self.held.contains(id));
        r.done = self.held.iter().copied().chain(answered).filter(|id| !held.contains(id)).collect();
        self.held = held;
        let asks_to_save = q.did.tap == Some(Tap::Leave) || (was != Level::Off && self.watch.level == Level::Off) || !self.track;
        if !self.unsaved.is_empty() && (asks_to_save || self.now >= self.since + SAVE_MS) {
            r.keep = Some(self.text());
        }
        r.damaged = r.keep.is_some() && std::mem::take(&mut self.damaged);
        self.show(q, &mut r);
        Ok(r)
    }

    // MARK: What is kept

    fn history(&mut self, kept: Option<&str>) {
        let Some(text) = kept.filter(|t| self.kept.as_deref() != Some(*t)) else { return };
        self.kept = Some(text.into());
        let read = if text.trim().is_empty() { None } else { History::read(text, self.sport) };
        self.damaged = read.is_none() && !text.trim().is_empty();
        if text.is_empty() {
            self.unsaved.clear(); // (deleted elsewhere)
        }
        let stopped = serde_json::from_str::<Value>(text).ok().and_then(|v| Some(v.get(STOPPED)?.as_str()?.to_string()));
        (self.history, self.stopped) = (read.unwrap_or_default(), stopped);
        for (day, x) in &self.unsaved {
            self.history.add(day, x, self.sport);
        }
    }
    /// What to store now.
    fn text(&mut self) -> String {
        self.unsaved.clear();
        let mut all = json!(self.history.0);
        if let Some(day) = self.stopped.as_ref().filter(|d| Some(*d) == self.today().as_ref()) {
            all[STOPPED] = json!(day);
        }
        let is_empty = all.as_object().is_some_and(serde_json::Map::is_empty);
        let text = if is_empty { String::new() } else { all.to_string() };
        self.kept = Some(text.clone());
        text
    }
    fn today(&self) -> Option<String> {
        calendar::swiss(self.now as i64).map(calendar::written)
    }
    fn is_stopped(&self) -> bool {
        self.stopped.is_some() && self.stopped == self.today()
    }

    fn settings(&mut self, q: &Now, r: &mut Reply) {
        let tap = q.did.tap;
        if q.track != self.track {
            (self.track, self.tracker) = (q.track, Tracker::default());
            // (switched on again, it is wanted; but not as the app starts with it on)
            if self.told.is_some() && std::mem::take(&mut self.stopped).is_some() {
                r.keep = Some(self.text());
            }
            self.begin();
        }
        match tap {
            Some(Tap::Front) => {
                self.failed.clear();
                self.begin();
            }
            Some(Tap::Pause) => {
                (self.stopped, self.tracker) = (self.today(), Tracker::default());
                r.keep = Some(self.text());
            }
            Some(Tap::Resume) => {
                self.stopped = None;
                r.keep = Some(self.text());
                self.begin();
            }
            Some(Tap::Delete) => {
                (self.history, self.tracker, self.damaged) = (History::default(), Tracker::default(), false);
                self.unsaved.clear();
                self.kept = Some(String::new());
                r.keep = self.kept.clone();
            }
            Some(Tap::Leave) | None => {}
        }
        if let Some(area) = q.did.lifts.clone().filter(|_| !q.busy) {
            self.allowed.insert(area);
        }
        if self.busy && !q.busy {
            self.allowed.clear();
            self.radar = Radar::default();
            self.asked.retain(|_, w| !matches!(w, Want::Lifts(_)));
        }
        let own = self.history.pace(self.sport);
        let presets = speed::presets(self.sport);
        let near = |kmh: f64| (0..3).min_by(|&a, &b| (presets[a].kmh - kmh).abs().total_cmp(&(presets[b].kmh - kmh).abs()));
        let most = if self.sport == Sport::Ski { 80. } else { 50. };
        let kmh = q.kmh.filter(|v| (5.0..=most).contains(v));
        let preset = kmh.and_then(near).unwrap_or(1);
        let (pace, picked) = match own.filter(|_| q.mine) {
            Some(own) => (own, 3),
            None => (Pace { kmh: kmh.unwrap_or(presets[1].kmh), ..presets[preset] }, preset),
        };
        // (their own speed changes as they ride: a way on show stays)
        if (pace != self.pace && (picked < 3 || tap == Some(Tap::Delete))) || self.busy != q.busy {
            self.finding = self.goal.is_some().then_some(self.now);
        }
        (self.pace, self.busy) = (pace, q.busy);
        let told = Measured { paces: presets.into_iter().chain(own).collect(), picked, stats: self.history.stats(self.sport) };
        if self.told.as_ref() != Some(&told) {
            r.stats = Some(told.clone());
            self.told = Some(told);
        }
    }

    // MARK: Files

    fn ask(&mut self, want: Want, file: String, r: &mut Reply) {
        let id = ticket();
        self.asked.insert(id, want);
        r.ask.push(Ask { id, file });
    }
    fn is_asked(&self, want: &Want) -> bool {
        self.asked.values().any(|w| w == want)
    }
    /// It is neither there nor on its way, and did not fail just now.
    fn may_ask(&self, want: &Want) -> bool {
        !self.is_asked(want) && !self.failed.iter().any(|(w, t)| w == want && self.now < t + RETRY_MS)
    }

    fn read(&mut self, f: &File, r: &mut Reply) {
        let Some(want) = self.asked.remove(&f.id) else { return };
        let text = f.text.as_deref();
        let folder = self.sport;
        let is_read = match &want {
            Want::Areas => {
                self.list = text.and_then(area::index);
                r.areas.clone_from(&self.list);
                self.list.is_some()
            }
            Want::Maps => {
                self.maps = text.and_then(piste::read);
                r.maps = self.maps.as_ref().map(|m| m.iter().map(|m| m.shown.clone()).collect());
                self.maps.is_some()
            }
            Want::Area(id) => {
                let area = text.and_then(|t| area::read(t, id, folder));
                let is_read = area.is_some();
                if let Some(a) = area {
                    r.read.push(a.clone());
                    self.areas.insert(id.clone(), a);
                }
                is_read
            }
            Want::Lifts(page) => {
                let id = match page {
                    Page::Index => None,
                    Page::Resort(a, _) | Page::Report(a, _) => self.areas.get(a),
                };
                if let Some((page, url)) = self.radar.read(page.clone(), text, id, self.now) {
                    self.ask(Want::Lifts(page), url, r);
                }
                return;
            }
        };
        self.failed.retain(|(w, _)| *w != want);
        if !is_read {
            self.failed.push((want, self.now));
        }
    }

    /// The areas in or beside which a place is, the one it was tapped in first.
    fn areas_of(&self, p: Ll, tapped: Option<&str>) -> Vec<Info> {
        let near = self.around(p, REACH_M).areas.into_iter().map(|a| a.0);
        let tapped = self.list.iter().flatten().find(|a| Some(a.id.as_str()) == tapped).cloned();
        let others: Vec<_> = near.filter(|a| tapped.as_ref().is_none_or(|t| t.id != a.id)).collect();
        tapped.into_iter().chain(others).collect()
    }
    fn goal_areas(&self) -> Vec<Info> {
        self.goal.as_ref().map(|g| self.areas_of(g.to, g.area.as_deref())).unwrap_or_default()
    }

    fn read_what_is_missing(&mut self, q: &Now, r: &mut Reply) {
        let folder = if self.sport == Sport::Ski { "ski" } else { "mtb" };
        if self.list.is_none() && self.may_ask(&Want::Areas) {
            self.ask(Want::Areas, format!("{folder}/areas.json"), r);
        }
        if self.sport == Sport::Ski && self.maps.is_none() && self.may_ask(&Want::Maps) {
            self.ask(Want::Maps, "ski/maps.json".into(), r);
        }
        let view = self.in_view(q);
        let here = self.place(q).map(|p| self.areas_of(p, None)).unwrap_or_default();
        let goal = self.goal_areas();
        let open = self.list.iter().flatten().filter(|a| q.open.contains(&a.id)).cloned();
        let day = self.list.iter().flatten().filter(|a| q.day.as_ref().is_some_and(|d| d.area == a.id)).cloned();
        let shown: BTreeSet<String> = view.into_iter().chain(open).chain(day).map(|a| a.id).collect();
        let trip = self.trip_areas(&self.offers);
        let others: BTreeSet<String> = here.into_iter().chain(goal.iter().cloned()).chain(trip).map(|a| a.id).collect();
        for id in shown.union(&others) {
            if !self.areas.contains_key(id) && self.may_ask(&Want::Area(id.clone())) {
                self.ask(Want::Area(id.clone()), format!("{folder}/{id}.json"), r);
            }
        }
        // (nobody knows which was looked at last, but there is no harm in reading one again)
        while self.areas.len() > MAX_AREAS {
            let Some(id) = self.areas.keys().find(|id| !shown.contains(*id) && !others.contains(*id)).cloned() else { break };
            self.areas.remove(&id);
            r.gone.push(id);
        }
        if self.sport == Sport::Ski {
            let begin = self.begins(q).into_iter().map(|a| a.id);
            let known = shown.into_iter().filter(|a| self.busy || self.allowed.contains(a));
            for id in known.chain(begin.filter(|_| self.busy)).collect::<BTreeSet<_>>() {
                let Some(area) = self.areas.get(&id) else { continue };
                for (page, url) in self.radar.want(area, self.now) {
                    self.ask(Want::Lifts(page), url, r);
                }
            }
        }
    }
    /// The areas in which the way may begin.
    fn begins(&self, q: &Now) -> Vec<Info> {
        let Some(p) = self.goal.as_ref().and_then(|g| g.from.or(q.you)) else { return vec![] };
        self.goal_areas().into_iter().filter(|a| a.bounds.holds(p, REACH_M)).collect()
    }
    fn in_view(&self, q: &Now) -> Vec<Info> {
        let Some(v) = q.view.as_ref().filter(|v| v.zoom >= MIN_ZOOM) else { return vec![] };
        self.list.iter().flatten().filter(|a| a.bounds.meets(&v.bounds)).cloned().collect()
    }

    // MARK: Where they are

    /// Where they are, also while only this session has heard of it.
    fn place(&self, q: &Now) -> Option<Ll> {
        q.you.or(self.here.filter(|h| (self.now - h.0).abs() <= OLD_S * 1000.).map(|h| h.1))
    }
    fn around(&self, p: Ll, metres: f64) -> Around {
        let list = self.list.as_deref().unwrap_or_default();
        let sights: HashMap<&str, Sight> = list
            .iter()
            .filter(|a| a.bounds.holds(p, metres))
            .filter_map(|a| Some((a.id.as_str(), self.areas.get(&a.id)?.sight(p, self.sport))))
            .collect();
        let near = ranked(list, p, metres, |id| sights.get(id).map(|s| s.nearest));
        Around { areas: near.into_iter().map(|a| (a.clone(), sights.get(a.id.as_str()).copied())).collect(), p }
    }
    fn is_settled(&self, areas: &[&(Info, Option<Sight>)]) -> bool {
        self.list.is_some() && areas.iter().all(|a| a.1.is_some() || self.failed.iter().any(|f| f.0 == Want::Area(a.0.id.clone())))
    }

    /// The app is opened, or the measuring switched on: its time counts anew.
    fn begin(&mut self) {
        self.watch.begin();
        self.settle();
    }
    /// It ends by its time, also while no fix comes.
    fn settle(&mut self) {
        self.ends = self.watch.left_s().map(|s| self.now + s * 1000.);
    }

    fn look(&mut self, q: &Now, r: &mut Reply) {
        if self.ends.is_some_and(|t| self.now >= t) {
            self.watch.end();
            self.settle();
        }
        let measures = self.track && !self.is_stopped();
        if !measures {
            (self.watch, self.ends) = (Watch::default(), None);
        }
        let age = |f: &Fix| (self.device - f.t) / 1000.;
        let fix = q.did.fix.as_ref().filter(|f| age(f) <= OLD_S && area::is_place(f.ll) && f.t.is_finite());
        if let Some(f) = fix {
            self.here = Some((f.t + q.offset, f.ll));
        }
        let Some(p) = fix.map(|f| f.ll).or(self.place(q)) else { return };
        if fix.is_some_and(|f| !self.is_news(f, measures && self.watch.level != Level::Rest)) {
            return;
        }
        let acc = fix.map_or(0., |f| f.acc);
        let reach = self.watch.reach_m(acc).filter(|_| measures);
        let around = self.around(p, REACH_M.max(reach.unwrap_or(0.)));
        let at: Vec<_> = around.within(0.).collect();
        if let Some(a) = at.first().filter(|a| self.is_settled(&at) && !self.welcomed.contains(&a.0.id)) {
            self.welcomed.insert(a.0.id.clone());
            r.show.welcome = Some(a.0.name.clone());
        }
        let Some(f) = fix else {
            if measures {
                self.watch_over(q, &around, reach, None, false);
            }
            return;
        };
        self.seen = Some((f.t, f.ll));
        if measures {
            let measured = self.measure(f, &around);
            self.watch_over(q, &around, reach, Some(f), measured);
        }
    }
    /// Whether a fix is worth looking at: each while their speed is measured, else once they moved or a while has passed.
    fn is_news(&self, f: &Fix, measures: bool) -> bool {
        let Some((t, p)) = self.seen.filter(|_| !measures || f.acc > watch::VAGUE_M) else { return true };
        !(0.0..watch::REST_S * 1000.).contains(&(f.t - t)) || distance(p, f.ll) > watch::REST_M
    }
    fn measure(&mut self, f: &Fix, around: &Around) -> bool {
        let snap: Vec<_> = around.within(self.sport.snap_m()).collect();
        let area = snap.first().filter(|_| self.is_settled(&snap)).and_then(|a| Some((self.areas.get(&a.0.id)?, a.1?)));
        let Some((area, sight)) = area else {
            self.tracker = Tracker::default();
            return false;
        };
        let Some(x) = self.tracker.step(self.sport, area, f, &sight) else { return false };
        let Some(day) = calendar::swiss(f.t as i64).map(calendar::written) else { return false };
        if self.unsaved.is_empty() {
            self.since = self.now;
        }
        self.history.add(&day, &x, self.sport);
        self.unsaved.push((day, x));
        true
    }
    fn watch_over(&mut self, q: &Now, around: &Around, reach: Option<f64>, fix: Option<&Fix>, measured: bool) {
        let acc = fix.map_or(0., |f| f.acc);
        let hour = calendar::swiss_time(self.now as i64).map_or(12, |t| t.hour());
        let is_asked = matches!(q.did.tap, Some(Tap::Resume));
        let was = self.watch.level;
        let seen = Seen {
            near: reach.map(|m| around.is_near(m)),
            inside: around.within(0.).next().is_some(),
            home: q.home.is_some_and(|h| distance(h, around.p) <= watch::HOME_M + acc),
            measured,
            // (not at night, when they sleep beside a run, nor on a train that passes one. What goes on goes on: some ski and sledge at night.)
            may_begin: is_asked || was != Level::Off || ((6..23).contains(&hour) && !q.aboard),
        };
        self.watch.step(&seen, fix);
        if fix.is_some() || was != self.watch.level {
            self.settle();
        }
    }

    // MARK: A way

    fn find_way(&mut self, q: &Now, r: &mut Reply) {
        let is_same = match (&self.goal, &q.way) {
            (Some(a), Some(b)) => a.n == b.n,
            _ => false,
        };
        if !is_same {
            self.ways = None;
        }
        if self.goal != q.way {
            self.goal.clone_from(&q.way);
            self.finding = self.goal.is_some().then_some(self.now);
            if self.finding.is_some() {
                self.read_what_is_missing(q, r);
            }
        }
        let Some(goal) = self.goal.clone() else { return };
        if self.finding.is_none() {
            self.again(q, &goal);
        }
        if let (Some(i), Some(w)) = (q.did.choose, &mut self.ways) {
            if i < w.routes.len() && i != w.chosen {
                let was = counted(w);
                w.chosen = i;
                if counted(w) != was {
                    then(w, &goal, self.now);
                }
                r.way = Some(w.clone());
            }
        }
        let Some(since) = self.finding else { return };
        let named = self.goal_areas();
        let is_coming = |a: &Info| self.is_asked(&Want::Area(a.id.clone()));
        if self.is_asked(&Want::Areas) || named.iter().any(is_coming) {
            return;
        }
        let begins = self.begins(q);
        let unknown = |a: &Info| self.areas.contains_key(&a.id) && !self.radar.is_answered(&a.id);
        if self.busy && self.now < since + PATIENCE_MS && begins.iter().any(unknown) {
            return;
        }
        self.finding = None;
        let mut ways = self.ways(q, &goal, &named);
        ways.then = self.ways.as_ref().and_then(|w| w.then.filter(|_| counted(w) == counted(&ways)));
        if ways.then.is_none() {
            then(&mut ways, &goal, self.now);
        }
        self.again = if ways.why == Some(Why::Lost) { self.now + RETRY_MS } else { 0. };
        r.way = Some(ways.clone());
        self.ways = Some(ways);
    }
    /// A way without a start waits for them to be known, or to come to its area.
    fn again(&mut self, q: &Now, goal: &Goal) {
        let Some(w) = self.ways.as_ref().filter(|w| w.from.is_none() && self.now >= self.again) else { return };
        let is_there = self.place(q).is_some_and(|p| self.goal_areas().iter().any(|a| a.bounds.holds(p, REACH_M)));
        if w.why == Some(Why::Lost) || (goal.from.is_none() && is_there) {
            self.finding = Some(self.now);
        }
    }
    fn ways(&self, q: &Now, goal: &Goal, named: &[Info]) -> Ways {
        let mut w =
            Ways { n: goal.n, area: String::new(), id: String::new(), from: None, routes: vec![], chosen: 0, why: Some(Why::Lost), then: None };
        if named.is_empty() {
            w.why = Some(if self.list.is_some() { Why::Outside } else { Why::Lost });
            return w;
        }
        let near: Vec<_> = named.iter().filter_map(|a| self.areas.get(&a.id)).collect();
        let lost: Vec<_> = named.iter().filter(|a| !self.areas.contains_key(&a.id)).map(|a| a.bounds).collect();
        let route = |area: &Area, from: Ll| self.routes(area, from, goal.to, goal.down);
        let Some(p) = way::pick(&near, &lost, goal.from, self.place(q), route) else { return w };
        let before = self.ways.as_ref().and_then(|w| w.routes.get(w.chosen)).map(|r| r.hardest);
        let chosen = p.routes.iter().position(|r| Some(r.hardest) == before).unwrap_or(p.routes.len().saturating_sub(1));
        w.why = p.routes.is_empty().then_some(if p.from.is_none() { Why::Start } else { Why::None });
        Ways { area: p.area.name.clone(), id: p.area.id.clone(), from: p.from, routes: p.routes, chosen, ..w }
    }
    fn routes(&self, area: &Area, from: Ll, to: Ll, down: bool) -> Vec<Route> {
        way::Routing { sport: self.sport, area, pace: self.pace, waits: &self.waits(area) }.options(from, to, down)
    }
    fn waits(&self, area: &Area) -> Vec<Option<f64>> {
        match calendar::swiss_time(self.now as i64) {
            Some(at) if self.busy => lifts::waits(&area.lifts, self.radar.known(&area.id, self.now), at),
            _ => vec![],
        }
    }

    // MARK: What is shown

    fn show(&mut self, q: &Now, r: &mut Reply) {
        let place = self.place(q);
        let near: Vec<String> = place.map(|p| self.areas_of(p, None)).unwrap_or_default().into_iter().map(|a| a.id).collect();
        let in_view = |p: Ll| q.view.as_ref().is_some_and(|v| v.zoom >= MIN_ZOOM && v.bounds.holds(p, 0.));
        let ends = self.radar.ends(self.now);
        let is_news = matches!(&q.did.file, Some(f) if f.text.is_none() || self.sport == Sport::Ski) || ends != self.lifts.1;
        self.lifts = (self.lifts.0.wrapping_add(u32::from(is_news)), ends);
        let piste = place.and_then(|p| piste::pick(self.maps.as_deref()?, &near, p));
        r.show = Show {
            level: self.watch.level,
            ended: self.watch.tired,
            stopped: self.track && self.is_stopped(),
            you: !near.is_empty() && place.is_some_and(in_view),
            view: self.in_view(q).into_iter().map(|a| a.id).filter(|id| self.areas.contains_key(id)).collect(),
            welcome: r.show.welcome.take(),
            piste: piste.map(|m| m.shown.url.clone()),
            lost: self.list.is_none() && !self.is_asked(&Want::Areas),
            finding: self.finding.is_some(),
            lifts: self.lifts.0,
            offer: self.offer(),
            day: self.show_day(q),
        };
        let save = (!self.unsaved.is_empty()).then_some(self.since + SAVE_MS);
        let patience = self.finding.map(|t| t + PATIENCE_MS).filter(|t| self.busy && *t > self.now);
        let again = (self.goal.is_some() && self.again > self.now).then_some(self.again);
        // (an offer names the first journey that they still get)
        let minute = self.offers.is_shown().then(|| trip::up(self.now + 1.));
        let next = [self.ends, save, patience, again, ends, minute, self.day.next()].into_iter().flatten().min_by(f64::total_cmp);
        r.wait = if self.offers.is_busy() { Some(0.) } else { next.map(|t| ((t - self.now) / 1000.).max(0.1)) };
    }

    /// What one can do at a place.
    fn at(&self, q: &At) -> Here {
        let near = self.areas_of(q.p, q.area.as_deref());
        let loaded = |a: &Info| self.areas.get(&a.id);
        let on = match self.sport {
            Sport::Ski => near.first().filter(|a| loaded(a).is_some_and(|a| a.on_ways(q.p, self.sport).is_some())).cloned(),
            Sport::Mtb => {
                let trails = near.iter().filter_map(|a| Some((loaded(a)?.on_ways(q.p, self.sport)?, a)));
                trails.min_by(|a, b| a.0.total_cmp(&b.0)).map(|a| a.1.clone())
            }
        };
        let held = |p: Ll| near.iter().any(|a| a.bounds.holds(p, REACH_M));
        let outside = q.start.or(q.trip).or(q.you).is_some_and(|p| !held(p));
        let maps = self.maps.iter().flatten().filter(|m| near.iter().any(|a| a.id == m.shown.area));
        Here {
            on: on.map(|a| a.id),
            begins: !outside && q.start.or(q.you).is_some_and(held),
            outside,
            pictures: maps.filter_map(|m| Some(Picture { url: m.shown.url.clone(), xy: m.spot(q.p)? })).collect(),
            areas: near.into_iter().map(|a| a.id).collect(),
        }
    }

    /// The lines of the lifts that are closed.
    fn closed(&self, now: f64) -> Vec<Vec<Ll>> {
        let all = self.areas.values().filter(|_| self.busy);
        let known = all.filter_map(|a| Some((a, self.radar.known(&a.id, now)?)));
        known.flat_map(|(a, s)| a.lifts.iter().zip(&s.open).filter(|(_, o)| **o == Some(false)).map(|(l, _)| l.line.clone())).collect()
    }
    fn lifts(&self, q: &Lifts, closed: Option<Vec<Vec<Ll>>>) -> Option<LiftsNow> {
        let area = self.areas.get(&q.area)?;
        let at = calendar::swiss_time(q.now as i64)?;
        if let Some(closed) = closed {
            let mut lifts = lifts::now_at(area, None, q.now, at);
            for (is, l) in lifts.iter_mut().zip(&area.lifts) {
                is.open = closed.contains(&l.line).then_some(false);
            }
            return Some(LiftsNow { asking: false, lifts, told: None });
        }
        if !self.busy && !self.allowed.contains(&q.area) {
            return None;
        }
        let known = self.radar.known(&q.area, q.now);
        Some(LiftsNow {
            asking: !self.radar.is_answered(&q.area),
            lifts: lifts::now_at(area, known, q.now, at),
            told: known.map(|s| s.oldest),
        })
    }
}
