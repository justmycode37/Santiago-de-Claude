//! The journeys of a trip: what the engine is asked for, what of its answer is on show, and when it is asked again.
//! One session for each planner, by a number the app chose: the page's own, and one for each that plans beside it. The app tells what the traveller did
//! and what came of the questions (`Now`), and gets what to show and what to do (`Reply`). docs/shared-logic.md
mod recovery;
mod request;
mod rows;
#[cfg(test)]
mod tests;
pub(super) mod wire;

use crate::geo::{dist_m, Place};
use crate::now::{last, Last, Way, DAY_END, NIGHT_END};
use crate::sessions::{lock, ticket, Sessions};
use crate::swiss;
use request::{request, With};
use rows::{Batch, Results};
use serde_json::{json, Value};
use wire::*;

/// The times of a list are old after this (s).
const OLD_S: f64 = 180.;
/// A start and an end as near as this (m) are the same place.
const SAME_M: f64 = 25.;

static SESSIONS: Sessions<Session> = Sessions::new();

/// Read by itself, as serde's own words may quote what they could not read (`answer`).
pub(super) type Question = Box<serde_json::value::RawValue>;

/// An error never quotes a place or a trip.
pub(super) fn answer(input: &str) -> Result<Value, String> {
    let action: Action = serde_json::from_str(input).map_err(|e| format!("cannot be read, column {}", e.column()))?;
    Ok(match action {
        Action::Step(q) => json!(lock(&SESSIONS.get(q.id)).step(*q)?),
        // (what is still asked for is the app's to end)
        Action::Stop(q) => json!(SESSIONS.end(q.id).and_then(|s| lock(&s).work.take()).map(|w| w.id)),
        Action::Context(q) => json!(q.resolve()),
        Action::Recover(q) => json!(q.resolve()),
    })
}

/// A plan that is asked for.
#[derive(Clone, Default)]
struct Spec {
    trip: Trip,
    /// The chosen journey stays.
    keep: bool,
    stays: Stays,
    auto: bool,
    /// Nothing is said where it comes to nothing: nobody asked for it.
    quiet: bool,
    /// Only the chosen journey with live data counts.
    live: bool,
    join: bool,
    night: Option<(i64, i64)>,
}
#[derive(Clone)]
struct Work {
    id: u32,
    spec: Spec,
    /// A page beside the results on show, else a whole plan.
    page: Option<Direction>,
    pages: u8,
    omits_via: bool,
    needs_rank: bool,
    /// What to go back to.
    before: Option<Box<Page>>,
}
/// The journey that is looked for, and the trip it was for.
#[derive(Clone)]
struct Looked {
    link: Link,
    trip: Trip,
}
/// All that is on show.
#[derive(Clone, Default)]
struct Page {
    phase: Phase,
    why: Option<Why>,
    retry: bool,
    /// The last trip that was asked for, and how.
    spec: Option<Spec>,
    results: Option<Results>,
    selected: Option<Row>,
    aboard: Option<Row>,
    link: Option<Looked>,
}
#[derive(Default)]
struct Session {
    page: Page,
    work: Option<Work>,
    trips: u32,
    /// They wait for the plan under way.
    tells: bool,
    /// They came back while it was under way: where it fails it is made again.
    again: bool,
}

fn place(e: &End) -> Option<Place> {
    Some(Place { lat: e.lat?, lon: e.lon? })
}
/// The same end for a new plan. Where they are is the same one wherever that is.
fn same_end(a: Option<&End>, b: Option<&End>) -> bool {
    match (a, b) {
        (Some(a), Some(b)) if a.here && b.here => true,
        (Some(a), Some(b)) => (a.here, a.lat, a.lon, &a.station) == (b.here, b.lat, b.lon, &b.station),
        (a, b) => a.is_none() && b.is_none(),
    }
}
impl Trip {
    fn is_rough(&self) -> bool {
        self.aboard.is_none() && self.from.as_ref().is_some_and(|f| f.rough)
    }
    /// The same way at the same time, whatever they prefer.
    fn goes_like(&self, o: &Self) -> bool {
        let vehicle = |t: &Self| t.aboard.as_ref().map(|a| (a.trip.clone(), a.date.clone()));
        let time = |t: &Self| (t.time, t.time.is_some() && t.arrive_by, t.time.map(|_| t.window_s));
        vehicle(self) == vehicle(o)
            && (self.aboard.is_some() || same_end(self.from.as_ref(), o.from.as_ref()))
            && same_end(self.to.as_ref(), o.to.as_ref())
            && self.via.len() == o.via.len()
            && self
                .via
                .iter()
                .zip(&o.via)
                .all(|(a, b)| a.stay_s == b.stay_s && same_end(Some(&a.place), Some(&b.place)))
            && time(self) == time(o)
    }
    fn is_same(&self, o: &Self) -> bool {
        self.goes_like(o) && self.prefer == o.prefer && self.options == o.options
    }
    fn ends_where_it_starts(&self) -> bool {
        let (None, Some(a), Some(b)) = (&self.aboard, &self.from, &self.to) else { return false };
        // (a round trip goes through a via)
        if a.here || !self.via.is_empty() {
            return false;
        }
        match (&a.station, &b.station) {
            (Some(a), Some(b)) => a == b,
            _ => place(a).zip(place(b)).is_some_and(|(a, b)| dist_m(a, b) < SAME_M),
        }
    }
}

impl Session {
    fn step(&mut self, q: Now) -> Result<Reply, String> {
        if !q.now.is_finite() {
            return Err("a time that is none".into());
        }
        let mut r = Reply::default();
        let Now { now, trip, days, did, .. } = q;
        if let Some(p) = did.plan {
            self.plan(now, trip, p, &mut r);
        } else if let Some(dir) = did.more {
            self.more(now, trip, dir, &mut r);
        } else if let Some(a) = did.answer {
            self.answered(now, trip, days.as_ref(), a, &mut r);
        } else if let Some(f) = did.failed {
            self.failed(now, trip, days.as_ref(), f, &mut r);
        } else if let Some(key) = did.choose {
            self.choose(key);
        } else if let Some(t) = did.take {
            self.take(now, trip, t);
        } else if let Some(l) = did.look {
            self.look(now, trip, l, &mut r);
        } else if did.walks {
            self.walks(now, &mut r);
        } else if let Some(a) = did.restore {
            self.restore(now, trip, a, &mut r);
        } else if did.clear {
            self.clear(&mut r);
        }
        r.show = self.show();
        Ok(r)
    }

    fn show(&self) -> Show {
        let p = &self.page;
        let key = |row: &Row| row.key;
        let mut show = Show {
            phase: p.phase,
            why: p.why,
            retry: p.retry,
            selected: p.selected.as_ref().map(key),
            aboard: p.aboard.as_ref().map(key),
            link: p.link.is_some(),
            more: self.work.as_ref().and_then(|w| w.page).filter(|_| p.phase == Phase::Loaded),
            refreshing: self.work.as_ref().is_some_and(|w| w.spec.quiet),
            trip: self.trips,
            auto: p.spec.as_ref().is_some_and(|s| s.auto),
            ..Show::default()
        };
        if let Some(a) = &p.results {
            show.list = a.list.iter().map(key).collect();
            show.walk = a.walk.as_ref().map(key);
            (show.best, show.wanted) = (a.best, a.wanted);
            show.missing = p.phase == Phase::Loaded && p.link.is_some() && a.wanted.is_none();
            (show.earlier, show.later) = (a.earlier.is_some(), a.later.is_some());
            show.at = Some(a.at);
            show.old_at = Some(if a.is_kept { a.at } else { a.at + OLD_S });
            show.deadline = a.trip.time.filter(|_| a.trip.arrive_by);
            show.aliases.clone_from(&a.aliases);
        }
        show
    }

    fn end_work(&mut self, r: &mut Reply) -> Option<Work> {
        let work = self.work.take();
        r.cancel |= work.is_some();
        work
    }
    fn clear(&mut self, r: &mut Reply) {
        self.end_work(r);
        self.page = Page::default();
        self.trips += 1;
        (self.tells, self.again) = (false, false);
    }

    // What is asked for

    fn plan(&mut self, now: f64, trip: Option<Trip>, p: Plan, r: &mut Reply) {
        let Some(mut trip) = trip.or_else(|| self.page.spec.as_ref().map(|s| s.trip.clone())) else {
            return self.clear(r);
        };
        let has_start = trip.from.is_some() || trip.aboard.is_some();
        if p.if_new {
            if let Some(was) = self.page.spec.as_ref().map(|s| &s.trip) {
                let is_better = was.is_rough() && !trip.is_rough();
                // (they are only not known to be anywhere for the moment)
                let is_lost = !has_start && was.from.as_ref().is_some_and(|f| f.here) && {
                    trip.from.clone_from(&was.from);
                    true
                };
                let is_open = !matches!(self.page.phase, Phase::Idle | Phase::Failed);
                if is_open && trip.is_same(was) && (is_lost || !is_better) {
                    return;
                }
                if is_lost {
                    trip.from = None;
                }
            }
        }
        if !has_start || trip.to.is_none() {
            return self.clear(r);
        }
        let night =
            p.last.as_deref().and_then(|d| chrono::NaiveDate::parse_from_str(d, "%Y-%m-%d").ok()).and_then(|d| {
                let next = d.succ_opt()?;
                let (from, to) = (swiss::moment(d, DAY_END.into())?, swiss::moment(next, DAY_END.into())?);
                (trip.time, trip.arrive_by) = (u32::try_from(swiss::moment(next, NIGHT_END.into())?).ok(), true);
                Some((from, to))
            });
        let has_failed = self.page.phase == Phase::Failed;
        self.tells = !p.auto || has_failed || (self.page.phase == Phase::Loading && self.tells);
        let before = self.before(p.stays, r);
        if !p.keep {
            self.trips += 1;
            self.page.aboard = None;
        }
        if let Some(link) = p.link {
            self.page.link = Some(Looked { link, trip: trip.clone() });
        } else if self.page.link.as_ref().is_some_and(|l| !l.trip.goes_like(&trip)) {
            self.page.link = None;
        }
        let spec = Spec { trip, keep: p.keep, stays: p.stays, auto: p.auto, join: p.join, night, ..Spec::default() };
        if spec.trip.ends_where_it_starts() {
            self.page.spec = Some(spec.clone());
            if before.is_some() && p.stays == Stays::Always {
                return self.go_back(now, spec.quiet, before, None, r);
            }
            (self.page.results, self.page.selected) = (None, None);
            return self.fail(Why::SameEnds, false, r);
        }
        self.begin(now, spec, before, r);
    }

    /// Ends what is under way, and gives what to go back to. A plan that could itself go back leaves that to this one.
    fn before(&mut self, stays: Stays, r: &mut Reply) -> Option<Box<Page>> {
        let was = self.end_work(r).and_then(|w| w.before);
        let has = match stays {
            Stays::No => return None,
            Stays::Unanswered => self.page.phase == Phase::Loaded,
            Stays::Always => true,
        };
        was.or_else(|| has.then(|| Box::new(self.page.clone())))
    }

    fn begin(&mut self, now: f64, spec: Spec, before: Option<Box<Page>>, r: &mut Reply) {
        (self.page.phase, self.page.why, self.page.retry) = (Phase::Loading, None, false);
        self.page.spec = Some(spec.clone());
        let work = Work { id: 0, spec, page: None, pages: 0, omits_via: false, needs_rank: false, before };
        self.ask(now, work, r);
    }

    fn ask(&mut self, now: f64, mut work: Work, r: &mut Reply) {
        let s = &work.spec;
        let results = self.page.results.as_ref().filter(|_| work.page.is_some());
        let wanted = match (results, &self.page.link) {
            (Some(a), _) => a.looked.clone(),
            (None, Some(l)) => Some(l.link.rides.clone()),
            (None, None) => self.page.selected.as_ref().filter(|_| s.live).map(|j| j.rides.clone()),
        };
        let page = results.zip(work.page).and_then(|(a, dir)| {
            let cursor = if dir == Direction::Earlier { &a.earlier } else { &a.later };
            Some((cursor.as_deref()?, a.chosen.as_ref()))
        });
        let with = With {
            now,
            wanted: wanted.as_deref(),
            insists: s.trip.prefer.own,
            lenient: s.night.is_some(),
            omits_via: work.omits_via,
            page,
        };
        let Some((question, needs_rank)) = request(&s.trip, &with) else {
            return self.settle_empty(now, work, Why::NoWay, false, r);
        };
        (work.id, work.needs_rank) = (ticket(), needs_rank && !s.join);
        r.ask = Some(Ask { id: work.id, request: question, join: s.join, omits_via: work.omits_via });
        self.work = Some(work);
    }

    fn more(&mut self, now: f64, trip: Option<Trip>, dir: Direction, r: &mut Reply) {
        let Some(a) = self.page.results.as_mut().filter(|_| self.page.phase == Phase::Loaded) else { return };
        let cursor = if dir == Direction::Earlier { &a.earlier } else { &a.later };
        if self.work.is_some() || cursor.is_none() {
            return;
        }
        if let Some(trip) = trip {
            a.trip.via = trip.via;
        }
        let spec = Spec { trip: a.trip.clone(), ..Spec::default() };
        let work =
            Work { id: 0, spec, page: Some(dir), pages: 0, omits_via: a.omits_via, needs_rank: false, before: None };
        self.ask(now, work, r);
    }

    // What came of it

    fn answered(&mut self, now: f64, trip: Option<Trip>, days: Option<&Period>, a: Answer, r: &mut Reply) {
        let Some(mut work) = self.work.take_if(|w| w.id == a.id) else { return };
        if let Some(trip) = trip.filter(|_| work.spec.join) {
            self.retime(&mut work, trip);
        }
        let batch = Batch::read(a);
        if work.needs_rank && !batch.chosen.as_ref().is_some_and(|c| c.ranked) {
            return self.refuse(now, work, Why::Unsupported, r);
        }
        self.take_batch(now, days, work, batch, r);
    }

    /// Onto a friend's trains they leave at another time than they asked for.
    fn retime(&mut self, work: &mut Work, trip: Trip) {
        if let Some(l) = &mut self.page.link {
            l.trip = trip.clone();
        }
        work.spec.trip = trip;
        self.page.spec = Some(work.spec.clone());
    }

    fn failed(&mut self, now: f64, trip: Option<Trip>, days: Option<&Period>, f: Failed, r: &mut Reply) {
        let Some(mut work) = self.work.take_if(|w| w.id == f.id) else { return };
        if f.fault == Fault::NoMeeting {
            if let Some(trip) = trip {
                self.retime(&mut work, trip);
            }
            work.spec.join = false;
            self.page.spec = Some(work.spec.clone());
            return self.ask(now, work, r);
        }
        if f.message.contains("a via station or place is an end of the journey") {
            if work.spec.trip.via.len() == 1 && !work.omits_via {
                work.omits_via = true;
                return self.ask(now, work, r);
            }
            return self.refuse(now, work, Why::ViaAtEnd, r);
        }
        if f.message.contains("two via places in a row") {
            return self.refuse(now, work, Why::AdjacentVias, r);
        }
        match f.fault {
            Fault::Refused => self.take_batch(now, days, work, Batch::default(), r),
            Fault::Outside => self.refuse(now, work, Why::Outside, r),
            _ => self.refuse(now, work, Why::Engine, r),
        }
    }

    fn refuse(&mut self, now: f64, work: Work, why: Why, r: &mut Reply) {
        if let Some(direction) = work.page {
            r.paged = Some(Paged { direction, failed: true, added: 0, end: None });
            return;
        }
        // (the engine of the web is there only after a while, or not at all)
        let may_help = why == Why::Engine;
        if work.before.is_some() && why != Why::Outside {
            let say = match why {
                Why::ViaAtEnd => Some(Say::ViaAtEnd),
                Why::AdjacentVias => Some(Say::AdjacentVias),
                Why::Unsupported => Some(Say::Unsupported),
                _ => None,
            };
            return self.go_back(now, work.spec.quiet, work.before, say, r);
        }
        if std::mem::take(&mut self.again) && may_help {
            let spec = Spec { auto: true, stays: Stays::No, ..work.spec };
            return self.begin(now, spec, None, r);
        }
        self.fail(why, may_help, r);
    }

    fn fail(&mut self, why: Why, retry: bool, r: &mut Reply) {
        (self.page.phase, self.page.why, self.page.retry) = (Phase::Failed, Some(why), retry);
        self.come_out(r);
    }

    fn come_out(&mut self, r: &mut Reply) {
        r.done = true;
        r.tell = std::mem::take(&mut self.tells);
        self.again = false;
    }

    fn go_back(&mut self, now: f64, quiet: bool, before: Option<Box<Page>>, say: Option<Say>, r: &mut Reply) {
        let Some(before) = before else { return };
        self.page = *before;
        r.back = true;
        if !quiet {
            r.say.push(say.unwrap_or(Say::Stays));
        }
        self.come_out(r);
        // (what was being planned there is asked for again)
        if self.page.phase == Phase::Loading {
            let spec = self.page.spec.clone().unwrap_or_default();
            self.begin(now, spec, None, r);
        }
    }

    /// There is no way, or none of those that they asked for.
    fn settle_empty(&mut self, now: f64, work: Work, why: Why, is_outside: bool, r: &mut Reply) {
        let goes_back = work.spec.stays == Stays::Always || work.spec.live;
        if work.before.is_some() && goes_back && !is_outside {
            return self.go_back(now, work.spec.quiet, work.before, None, r);
        }
        (self.page.results, self.page.selected) = (None, None);
        if self.page.link.as_ref().is_some_and(|l| l.link.saved) {
            self.page.link = None;
        }
        if is_outside {
            return self.fail(Why::Outside, false, r);
        }
        (self.page.phase, self.page.why, self.page.retry) = (Phase::NoRoute, Some(why), false);
        self.come_out(r);
    }

    fn take_batch(&mut self, now: f64, days: Option<&Period>, work: Work, batch: Batch, r: &mut Reply) {
        if let Some(dir) = work.page {
            return self.take_page(now, days, dir, work, batch, r);
        }
        let s = &work.spec;
        let link = self.page.link.as_ref().map(|l| &l.link);
        let keep = self.page.selected.as_ref().filter(|_| s.keep);
        let is_aboard = keep.is_some() && keep.map(|j| j.key) == self.page.aboard.as_ref().map(|j| j.key);
        let is_refresh = keep.is_some();
        let is_changed = batch.chosen.as_ref().is_some_and(|c| c.changed);
        let looked = link.map(|l| l.rides.clone()).or_else(|| keep.filter(|_| s.live).map(|j| j.rides.clone()));
        let follows = looked.is_some() && keep.is_none_or(|j| looked.as_ref() == Some(&j.rides));
        let realtime = batch.realtime;
        let next = rows::take(self.page.results.as_ref(), batch, keep, is_aboard, follows, s.trip.arrive_by);
        let found = next.as_ref().and_then(|(a, _)| a.find(a.wanted?)).cloned();
        if s.live && !(realtime && found.is_some()) {
            return self.go_back(now, s.quiet, work.before, None, r);
        }
        let Some((mut results, selected)) = next else {
            let at = s.trip.time.map_or(now as i64, i64::from);
            let day = swiss::day(at).map(|d| d.to_string());
            let is_outside = days
                .zip(day)
                .is_some_and(|(p, day)| (!p.from.is_empty() && day < p.from) || (!p.to.is_empty() && day > p.to));
            let why = if s.trip.time.is_some() && s.trip.window_s > 0 { Why::NoneInRange } else { Why::NoWay };
            return self.settle_empty(now, work, why, is_outside, r);
        };
        let was_missing = self.page.link.is_some() && self.page.results.as_ref().is_some_and(|a| a.wanted.is_none());
        (results.trip, results.at, results.omits_via) = (s.trip.clone(), now, work.omits_via);
        results.looked = looked;
        self.page.results = Some(results);
        self.page.selected = selected;
        if s.night.is_some() {
            return self.night(now, work, r);
        }
        (self.page.phase, self.page.why, self.page.retry) = (Phase::Loaded, None, false);
        if work.omits_via {
            r.say.push(Say::ViaLeftOut);
        }
        if let Some(l) = &mut self.page.link {
            let (saved, shown) = (l.link.saved, l.link.shown);
            if !is_refresh {
                r.open = found.as_ref().map(|j| j.key);
                r.renew = saved && found.as_ref().is_some_and(|j| j.rides != l.link.rides);
            }
            let tells = if is_refresh { found.is_some() || !was_missing } else { found.is_some() || !saved || !shown };
            if tells && is_changed {
                r.say.push(Say::Changed);
            }
            if tells && !is_refresh && found.is_none() && saved {
                r.say.push(Say::Gone);
            }
            if let Some(j) = &found {
                l.link.rides.clone_from(&j.rides);
            }
            if saved {
                self.page.link = None;
            }
        }
        self.come_out(r);
    }

    fn take_page(&mut self, now: f64, days: Option<&Period>, dir: Direction, work: Work, batch: Batch, r: &mut Reply) {
        let Some(old) = &self.page.results else { return };
        let follows = self.page.link.is_some() && old.wanted.is_none();
        let limit = days.map(|p| if dir == Direction::Earlier { p.from.as_str() } else { p.to.as_str() });
        let omitted = work.omits_via && !old.omits_via;
        let paged = rows::add(old, batch, dir, self.page.selected.as_ref(), self.page.aboard.as_ref(), follows, limit);
        let (mut results, selected, added, end) = paged;
        results.omits_via |= work.omits_via;
        if let Some((l, j)) = self.page.link.as_mut().zip(results.wanted.and_then(|k| results.find(k))) {
            l.link.rides.clone_from(&j.rides);
        }
        self.page.results = Some(results);
        self.page.selected = selected;
        if work.spec.night.is_some() {
            return self.night(now, work, r);
        }
        if omitted {
            r.say.push(Say::ViaLeftOut);
        }
        r.paged = Some(Paged { direction: dir, failed: false, added, end });
    }

    /// The last connection of the night, or the journeys before these where there is none yet.
    fn night(&mut self, now: f64, mut work: Work, r: &mut Reply) {
        let (Some(a), Some((from, to))) = (&self.page.results, work.spec.night) else { return };
        let going: Vec<_> = a.list.iter().filter(|j| !j.missed && !j.cancelled).collect();
        let ways: Vec<_> = going
            .iter()
            .map(|j| Way { leave: j.dep, arrive: j.arr, ride: j.ride, changes: j.transfers.max(0) as u32 })
            .collect();
        let found = match last(&ways, from..to, work.pages) {
            Last::Is(i) => Some(going[i].clone()),
            Last::Earlier(true) if a.earlier.is_some() && !a.list.is_empty() => {
                (work.page, work.pages) = (Some(Direction::Earlier), work.pages + 1);
                return self.ask(now, work, r);
            }
            Last::Earlier(_) => None,
        };
        self.page.selected = found;
        (self.page.phase, self.page.why, self.page.retry) = (Phase::Loaded, None, false);
        self.come_out(r);
    }

    // What they do with them

    fn choose(&mut self, key: u32) {
        let pages = [Some(&mut self.page), self.work.as_mut().and_then(|w| w.before.as_deref_mut())];
        for p in pages.into_iter().flatten() {
            let Some(row) = p.find(key).cloned() else { continue };
            // Another journey than the link's: from now on it is a trip like any other. (A saved one is still looked for, and so are a friend's trains.)
            let is_left = |l: &Looked| !l.link.saved && l.link.rides != row.rides;
            if !p.spec.as_ref().is_some_and(|s| s.join) && p.link.as_ref().is_some_and(is_left) {
                p.link = None;
            }
            p.selected = Some(row);
        }
    }

    fn take(&mut self, now: f64, trip: Option<Trip>, t: Take) {
        let p = &mut self.page;
        if t.aboard {
            p.aboard = Some(t.row.clone());
        } else {
            let spec = Spec { trip: trip.unwrap_or_default(), ..Spec::default() };
            let a = p.results.get_or_insert_with(|| Results {
                trip: spec.trip.clone(),
                at: now,
                is_kept: true,
                ..Results::default()
            });
            a.put(t.row.clone());
            if p.phase != Phase::Loaded && self.work.is_none() {
                (p.phase, p.why, p.retry, p.spec) = (Phase::Loaded, None, false, Some(spec));
            }
        }
        p.selected = Some(t.row);
    }

    fn look(&mut self, now: f64, trip: Option<Trip>, l: Look, r: &mut Reply) {
        if !l.online {
            return;
        }
        if self.work.is_some() {
            // (one that was under way as the app was left often fails only now)
            self.again |= self.page.phase == Phase::Loading;
            return;
        }
        let p = &self.page;
        let Some(spec) = p.spec.clone() else { return };
        let spec = Spec { trip: trip.unwrap_or(spec.trip), auto: true, join: spec.join, ..Spec::default() };
        if p.phase == Phase::Failed {
            if p.retry {
                self.tells = true;
                self.begin(now, spec, None, r);
            }
            return;
        }
        let Some(a) = p.results.as_ref().filter(|_| p.phase == Phase::Loaded && p.aboard.is_none()) else { return };
        let is_plain = p.link.is_none() && !spec.join && !l.follows && !l.page;
        let has_left = !l.leave.is_empty() && l.leave.iter().all(|t| *t < now);
        if is_plain && has_left && spec.trip.time.is_none() && !p.selected.as_ref().is_some_and(|j| j.walk) {
            // (where they were when it was locked is not where they leave from now: without a new position the list stays)
            if spec.trip.from.as_ref().is_some_and(|f| f.here) && !l.here {
                r.locate = true;
                return;
            }
            let before = self.before(Stays::Unanswered, r);
            self.trips += 1;
            return self.begin(now, Spec { stays: Stays::Unanswered, ..spec }, before, r);
        }
        // (pages that were added by hand are not taken away again)
        let is_old = a.is_kept || now - a.at > OLD_S;
        if l.list && is_old && !a.is_paged && !spec.join {
            let before = self.before(Stays::Unanswered, r);
            let spec = Spec { stays: Stays::Unanswered, quiet: true, keep: true, ..spec };
            self.begin(now, spec, before, r);
        }
    }

    /// A journey known by its rides may have been told without the map, its walks guessed (docs/shared-trips.md#without-the-map). It is asked for again,
    /// quietly.
    fn walks(&mut self, now: f64, r: &mut Reply) {
        let p = &self.page;
        let (Some(a), Some(j), Some(spec)) = (&p.results, &p.selected, &p.spec) else { return };
        let is_wanted = a.looked.is_some() && a.wanted == Some(j.key);
        let is_busy = self.work.is_some() || p.phase != Phase::Loaded || p.aboard.is_some() || spec.join;
        if is_busy || !is_wanted || !j.guess || a.realtime {
            return;
        }
        let spec = Spec {
            trip: a.trip.clone(),
            keep: true,
            stays: Stays::Unanswered,
            auto: true,
            quiet: true,
            live: true,
            ..Spec::default()
        };
        let before = self.before(Stays::Unanswered, r);
        self.begin(now, spec, before, r);
    }

    fn restore(&mut self, now: f64, trip: Option<Trip>, a: Answer, r: &mut Reply) {
        self.clear(r);
        let trip = trip.unwrap_or_default();
        let (at, selected, link) = (a.at.unwrap_or(now), a.selected, a.link.clone());
        let looked = link.as_ref().map(|l| l.rides.clone());
        let taken = rows::take(None, Batch::read(a), None, false, looked.is_some(), trip.arrive_by);
        let Some((mut results, best)) = taken else { return };
        (results.at, results.is_kept, results.trip) = (at, true, trip.clone());
        results.looked = looked;
        self.page = Page {
            phase: Phase::Loaded,
            selected: selected.and_then(|k| results.find(k).cloned()).or(best),
            link: link.map(|link| Looked { link, trip: trip.clone() }),
            results: Some(results),
            spec: Some(Spec { trip, ..Spec::default() }),
            ..Page::default()
        };
    }
}

impl Page {
    fn find(&self, key: u32) -> Option<&Row> {
        let aboard = self.aboard.as_ref().filter(|j| j.key == key);
        aboard.or_else(|| self.results.as_ref()?.find(key))
    }
}
