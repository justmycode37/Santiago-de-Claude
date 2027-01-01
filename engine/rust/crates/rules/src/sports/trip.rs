//! A way on skis or by bike before or after a journey, where that is quicker than the journeys alone: "Ski down to Furi", "Ski there from Blauherd".
//! Down comes first: from an area to outside it, the journeys starting with the lifts down. Else there: to a place on the slopes, from a lift's top.
use super::area::{distance, Info, REACH_M};
use super::wire::*;
use super::{lifts, way, Session};
use crate::sessions::ticket;
use chrono::Datelike;
use kante_fares::day;
use std::collections::{HashMap, VecDeque};
use std::sync::Arc;

/// Only where the walk at the end is longer than this, and where it is this much quicker (ms).
const LONG_WALK_MS: f64 = 300_000.;
const WORTH_MS: f64 = 60_000.;
/// So many tops are planned to, and so many stations of a ski area looked at for them.
const TOPS: usize = 3;
const STATIONS: usize = 6;
const MINUTE_MS: f64 = 60_000.;

/// A way with getting ready, in whole minutes (s).
pub(super) fn counted(sport: Sport, seconds: f64, down: bool) -> f64 {
    let ready = if sport == Sport::Ski && down { 300. } else { 120. };
    ((seconds + ready) / 60.).ceil() * 60.
}
pub(super) fn up(t: f64) -> f64 {
    (t / MINUTE_MS).ceil() * MINUTE_MS
}
/// December to April.
fn is_ski_season(t: f64) -> bool {
    day::swiss(t as i64).is_some_and(|d| matches!(d.month(), 12 | 1..=4))
}

/// Stations by their ids; other places by theirs, or within 25 m.
pub(super) fn is_same(a: &End, b: &End) -> bool {
    let station = |e: &End| e.id.as_ref().is_some_and(|i| i.starts_with("st:"));
    if station(a) && station(b) {
        return a.id == b.id;
    }
    (a.id.is_some() && a.id == b.id) || distance(a.ll, b.ll) < 25.
}

impl Journeys {
    /// The one that arrives first of those that leave at `at` or later, and when. None for its index: on foot, whenever they leave.
    fn first(&self, at: f64, ok: impl Fn(&Journey) -> bool) -> Option<(Option<usize>, f64)> {
        let rides = self.list.iter().enumerate().filter(|(_, j)| j.dep >= at).map(|(i, j)| (Some(i), j, j.arr));
        let walk = self.walk.iter().map(|j| (None, j, at + j.arr - j.dep));
        let sound = rides.chain(walk).filter(|(_, j, _)| !j.broken && ok(j));
        sound.map(|(i, _, arrives)| (i, arrives)).min_by(|a, b| a.1.total_cmp(&b.1))
    }
    fn of(&self, index: Option<usize>) -> Option<&Journey> {
        index.map_or(self.walk.as_ref(), |i| self.list.get(i))
    }
    /// Of the first journey that begins with lifts, the best one first, the last ride on them. It may change between them, on foot only.
    fn lifts(&self) -> Option<(&Journey, usize)> {
        self.list.get(self.best).into_iter().chain(&self.list).find_map(|j| {
            let is_other = |p: &Part| p.ride.as_ref().is_some_and(|r| !r.cable);
            let end = j.parts.iter().take_while(|p| !is_other(p)).enumerate().filter(|(_, p)| p.ride.is_some()).last()?;
            Some((j, end.0))
        })
    }
    fn valley(&self) -> Option<&End> {
        let (j, end) = self.lifts()?;
        j.parts[end].ride.as_ref()?.to.as_ref()
    }
    /// Whether one comes through this stop on the lifts down. (One at the valley itself is still gone to after the way down.)
    fn is_on_lifts(&self, via: &Via) -> bool {
        self.lifts().is_some_and(|(j, end)| {
            let calls = |i: usize, p: &Part| {
                let stops = p.ride.as_ref().map(|r| &r.stops[..]).unwrap_or_default();
                let before = &stops[..stops.len().saturating_sub(usize::from(i == end))];
                via.at.id.as_ref().is_some_and(|id| before.contains(id))
            };
            j.parts[..=end].iter().enumerate().any(|(i, p)| p.via || calls(i, p))
        })
    }
}
impl Journey {
    fn last_stop(&self) -> Option<&End> {
        self.parts.iter().filter_map(|p| p.ride.as_ref()).next_back()?.to.as_ref()
    }
    /// When it is at its last stop, a stay there included: the way on starts there, not at the end of its walk.
    fn ride_end(&self) -> f64 {
        let Some(last) = self.parts.iter().rposition(|p| p.ride.is_some()) else { return self.arr };
        let tail = &self.parts[last + 1..];
        if tail.iter().any(|p| p.via) {
            return self.arr;
        }
        let (mut was, mut stay) = (self.parts[last].arr, 0.);
        for w in tail {
            stay += (w.dep - was).max(0.);
            was = w.arr;
        }
        self.parts[last].arr + stay
    }
}

#[derive(Default)]
pub(super) struct Offers {
    trip: Option<Arc<Trip>>,
    stage: Stage,
    down: Option<Down>,
    there: Vec<There>,
    /// What the search has found so far, and what of it is still to be looked at.
    tops: Vec<Top>,
    found: Vec<There>,
    work: VecDeque<Work>,
    asked: HashMap<u64, Asked>,
    answers: HashMap<u64, Arc<Journeys>>,
    is_busy: bool,
}
#[derive(Clone, Copy, Default, PartialEq)]
enum Stage {
    #[default]
    Done,
    Down,
    Tops,
    There,
}
struct Down {
    stop: End,
    area: String,
    ride: f64,
    plan: u64,
}
/// A stop to go to, and the way from there.
struct There {
    stop: End,
    area: String,
    ride: f64,
    plan: u64,
    /// The journeys end at several stops: only those to this one count.
    only: bool,
    /// They stay at the top, which was left out of the plan (ms).
    stay: f64,
}
#[derive(Clone)]
struct Top {
    at: Ll,
    area: String,
    seconds: f64,
    /// The stop on the way is the top: it is not asked for, and its stay counted after.
    dropped: bool,
    stay: f64,
}
enum Work {
    Top(Ll, String),
    Stop(There),
}
enum Asked {
    Down(Down),
    Top(Top),
    Stop(There),
}

impl Offers {
    pub(super) fn held(&self) -> impl Iterator<Item = u64> + '_ {
        self.asked.keys().chain(self.answers.keys()).copied()
    }
    pub(super) fn is_busy(&self) -> bool {
        self.is_busy
    }
    pub(super) fn is_shown(&self) -> bool {
        self.trip.is_some() && (self.down.is_some() || !self.there.is_empty())
    }
    /// Answers that nothing goes by any more.
    fn tidy(&mut self) {
        let work = self.work.iter().filter_map(|w| if let Work::Stop(t) = w { Some(t.plan) } else { None });
        let there = self.there.iter().chain(&self.found).map(|t| t.plan);
        let used: Vec<u64> = self.down.iter().map(|d| d.plan).chain(there).chain(work).collect();
        self.answers.retain(|id, _| used.contains(id));
    }
    fn plan(&mut self, trip: &Trip, asked: Asked, to: (End, End), at: Option<f64>, vias: bool, r: &mut Reply) {
        let id = ticket();
        self.asked.insert(id, asked);
        r.plans.push(Plan { id, from: to.0, to: to.1, at, arrive: false, vias: vias && !trip.vias.is_empty(), evening: None });
    }
}

fn spot(ll: Ll) -> End {
    End { ll, ..End::default() }
}

impl Session {
    fn asked_at(&self, trip: &Trip) -> f64 {
        trip.at.map_or(self.now, |t| t.max(self.now))
    }
    /// When they are down in the valley.
    fn down_at(&self, trip: &Trip, ride: f64) -> f64 {
        up(self.asked_at(trip) + counted(self.sport, ride, true) * 1000.)
    }
    /// From the start of this minute: a journey that leaves in it still counts.
    fn earliest(&self, trip: &Trip) -> f64 {
        up(trip.at.map_or(self.now - 59_999., |t| t.max(self.now - 59_999.)))
    }
    fn suits(&self, j: &Journey) -> bool {
        self.sport == Sport::Ski || !j.no_bikes
    }
    fn runs_at(&self, t: f64) -> bool {
        self.sport == Sport::Mtb || day::swiss_time(t as i64).is_some_and(lifts::are_open)
    }
    /// Not where they want to arrive by a time, and with both add-ons on, skis in the ski season and bikes out of it.
    fn is_offered(&self, trip: &Trip) -> bool {
        !trip.arrive && !(trip.both && is_ski_season(self.asked_at(trip)) != (self.sport == Sport::Ski))
    }

    /// The areas that the search needs now.
    pub(super) fn trip_areas(&self, o: &Offers) -> Vec<Info> {
        let Some(trip) = o.trip.as_ref().filter(|t| self.is_offered(t)) else { return vec![] };
        let (here, other) = match o.stage {
            Stage::Done => return vec![],
            Stage::Down if !self.may_go_down(trip) => return vec![],
            Stage::Down => (trip.from.ll, trip.to.ll),
            Stage::Tops if !self.may_go_there(trip) => return vec![],
            Stage::Tops | Stage::There => (trip.to.ll, trip.from.ll),
        };
        let near: Vec<_> = self.around(here, REACH_M).areas.into_iter().map(|a| a.0).collect();
        if near.iter().any(|a| a.bounds.holds(other, REACH_M)) { vec![] } else { near }
    }
    fn may_go_down(&self, trip: &Trip) -> bool {
        let valley = trip.plans.valley().is_some_and(|v| !is_same(v, &trip.to));
        valley && self.runs_at(self.asked_at(trip)) && !trip.vias.iter().any(|v| trip.plans.is_on_lifts(v))
    }
    fn may_go_there(&self, trip: &Trip) -> bool {
        let direct = trip.plans.first(self.earliest(trip), |j| self.suits(j)).and_then(|(i, _)| trip.plans.of(i));
        let walk = |j: &Journey| j.parts.last().filter(|p| p.ride.is_none()).map_or(0., |p| p.arr - p.dep);
        let is_station = trip.to.id.as_ref().is_some_and(|i| i.starts_with("st:"));
        !is_station && direct.is_none_or(|j| walk(j) > LONG_WALK_MS)
    }

    pub(super) fn offers(&mut self, q: &Now, r: &mut Reply) {
        let mut o = std::mem::take(&mut self.offers);
        if o.trip.as_ref().map(|t| t.n) != q.trip.as_ref().map(|t| t.n) {
            let is_same = |a: &Trip, b: &Trip| (&a.from, &a.to, a.at, &a.vias) == (&b.from, &b.to, b.at, &b.vias) && a.arrive == b.arrive;
            // (the same trip planned again keeps its offers until the new ones are known)
            let keeps = o.trip.as_ref().zip(q.trip.as_ref()).is_some_and(|(a, b)| is_same(a, b));
            let (down, there, answers) = if keeps { (o.down, o.there, o.answers) } else { Default::default() };
            let stage = if q.trip.is_some() { Stage::Down } else { Stage::Done };
            o = Offers { trip: q.trip.clone().map(Arc::new), stage, down, there, answers, ..Offers::default() };
        }
        if let Some(trip) = o.trip.clone().filter(|t| self.is_offered(t)) {
            if let Some((p, asked)) = q.did.plan.as_ref().and_then(|p| Some((p, o.asked.remove(&p.id)?))) {
                self.planned(&trip, &mut o, p, asked, r);
            }
            o.is_busy = false;
            if self.list.is_some() && o.asked.is_empty() {
                // (one search through an area in a step: nothing waits for long)
                let stage = o.stage;
                self.search(&trip, &mut o, r);
                o.is_busy |= o.stage != stage && o.stage != Stage::Done;
            }
        }
        o.tidy();
        self.offers = o;
        self.read_what_is_missing(q, r);
    }
    /// The areas around a place, the nearest first, once all that can be are read. None: they are still on their way.
    fn read_areas(&self, o: &Offers, at: Ll) -> Option<Vec<&super::Area>> {
        let wanted = self.trip_areas(o);
        let is_there = |a: &Info| self.areas.contains_key(&a.id);
        if wanted.iter().any(|a| !is_there(a) && self.may_ask(&super::Want::Area(a.id.clone())) || self.is_asked(&super::Want::Area(a.id.clone()))) {
            return None;
        }
        // (one that could not be read may be the one that counts)
        let near = if wanted.iter().all(is_there) && !wanted.is_empty() { self.around(at, REACH_M).areas } else { vec![] };
        Some(near.into_iter().filter_map(|a| self.areas.get(&a.0.id)).collect())
    }

    fn search(&self, trip: &Trip, o: &mut Offers, r: &mut Reply) {
        match o.stage {
            Stage::Done => {}
            Stage::Down => {
                let Some(areas) = self.read_areas(o, trip.from.ll) else { return };
                let down = trip.plans.valley().and_then(|stop| {
                    let to = areas.iter().find_map(|a| {
                        let way = self.routes(a, trip.from.ll, stop.ll, true).pop()?;
                        // (not with a lift at its end)
                        let last = way.legs.iter().rfind(|l| l.kind != LegKind::Walk)?;
                        (last.kind == LegKind::Way).then_some((a.id.clone(), way.seconds))
                    })?;
                    Some(Down { stop: stop.clone(), area: to.0, ride: to.1, plan: 0 })
                });
                let Some(d) = down else { return self.no_down(o) };
                let (at, from) = (self.down_at(trip, d.ride), End { id: None, ..d.stop.clone() });
                o.plan(trip, Asked::Down(d), (from, trip.to.clone()), Some(at), true, r);
            }
            Stage::Tops => {
                if o.work.is_empty() && o.tops.is_empty() {
                    let Some(areas) = self.read_areas(o, trip.to.ll) else { return };
                    let on: Vec<_> = areas.into_iter().filter(|a| a.on_ways(trip.to.ll, self.sport).is_some()).collect();
                    // (of the ski areas only the nearest)
                    for a in on.into_iter().take(if self.sport == Sport::Ski { 1 } else { usize::MAX }) {
                        let max = if self.sport == Sport::Ski { STATIONS } else { usize::MAX };
                        for (lift, _) in self.stations(a, trip.to.ll, max) {
                            o.work.push_back(Work::Top(a.lifts[lift].top(), a.id.clone()));
                        }
                    }
                }
                if let Some(Work::Top(at, area)) = o.work.pop_front() {
                    let ways = self.areas.get(&area).map(|a| self.seconds(a, at, trip.to.ll));
                    if let Some(seconds) = ways.flatten() {
                        o.tops.push(Top { at, area, seconds, dropped: false, stay: 0. });
                    }
                    if self.sport == Sport::Ski && o.tops.len() == TOPS {
                        o.work.clear();
                    }
                }
                o.is_busy = !o.work.is_empty();
                if !o.is_busy {
                    o.stage = Stage::There;
                    o.tops.sort_by(|a, b| a.seconds.total_cmp(&b.seconds));
                    for mut top in o.tops.drain(..).take(TOPS).collect::<Vec<_>>() {
                        let last = trip.vias.last().filter(|v| is_same(&v.at, &spot(top.at)));
                        (top.dropped, top.stay) = (last.is_some(), last.map_or(0., |v| v.stay * 1000.));
                        // (the engine leaves a stop on the way out where it is the top itself, but not one of several)
                        if top.dropped && trip.vias.len() > 1 {
                            continue;
                        }
                        let (to, vias) = ((trip.from.clone(), spot(top.at)), !top.dropped);
                        o.plan(trip, Asked::Top(top), to, trip.at, vias, r);
                    }
                }
            }
            Stage::There => {
                if let Some(Work::Stop(mut t)) = o.work.pop_front() {
                    if let Some(s) = self.areas.get(&t.area).and_then(|a| self.seconds(a, t.stop.ll, trip.to.ll)) {
                        t.ride = s;
                        o.found.push(t);
                    }
                }
                o.is_busy = !o.work.is_empty();
                if !o.is_busy {
                    (o.there, o.stage) = (std::mem::take(&mut o.found), Stage::Done);
                }
            }
        }
    }
    fn no_down(&self, o: &mut Offers) {
        (o.down, o.stage) = (None, Stage::Tops);
    }

    fn planned(&self, trip: &Trip, o: &mut Offers, p: &Planned, asked: Asked, r: &mut Reply) {
        let Some(plans) = p.plans.clone().map(Arc::new) else {
            if let Asked::Down(_) = asked {
                self.no_down(o);
            }
            return;
        };
        o.answers.insert(p.id, plans.clone());
        match asked {
            Asked::Down(d) => {
                o.down = Some(Down { plan: p.id, ..d });
                if self.offer_down(trip, o).is_some() {
                    (o.there, o.stage) = (vec![], Stage::Done);
                } else {
                    o.stage = Stage::Tops;
                }
            }
            Asked::Top(top) => {
                let mut seen: Vec<Ll> = vec![];
                for stop in plans.list.iter().chain(&plans.walk).filter_map(Journey::last_stop) {
                    if distance(stop.ll, top.at) > REACH_M || seen.contains(&stop.ll) {
                        continue;
                    }
                    seen.push(stop.ll);
                    let there = There { stop: stop.clone(), area: top.area.clone(), ride: 0., plan: p.id, only: true, stay: top.stay };
                    // (planned without the stop on the way, as if it were the top, it ends somewhere else: once more, through it)
                    if top.dropped && !trip.vias.last().is_some_and(|v| is_same(&v.at, &spot(stop.ll))) {
                        let to = (trip.from.clone(), spot(stop.ll));
                        o.plan(trip, Asked::Stop(There { only: false, stay: 0., ..there }), to, trip.at, true, r);
                    } else {
                        o.work.push_back(Work::Stop(there));
                    }
                }
            }
            Asked::Stop(there) => o.work.push_back(Work::Stop(There { plan: p.id, ..there })),
        }
    }

    fn stations(&self, area: &super::Area, to: Ll, max: usize) -> Vec<(usize, f64)> {
        let waits = self.waits(area);
        way::Routing { sport: self.sport, area, pace: self.pace, waits: &waits }.request(false).stations(to, max)
    }
    /// The quickest way (s). None: without a run or trail on it.
    fn seconds(&self, area: &super::Area, from: Ll, to: Ll) -> Option<f64> {
        let way = self.routes(area, from, to, false).pop()?;
        way.legs.iter().any(|l| l.kind == LegKind::Way).then_some(way.seconds)
    }

    // MARK: What is offered now

    pub(super) fn offer(&self) -> Option<Offer> {
        let o = &self.offers;
        let trip = o.trip.as_ref().filter(|t| self.is_offered(t))?;
        self.offer_down(trip, o).or_else(|| self.offer_there(trip, o))
    }
    fn offer_down(&self, trip: &Trip, o: &Offers) -> Option<Offer> {
        let d = o.down.as_ref().filter(|_| self.runs_at(self.asked_at(trip)))?;
        let then = self.down_at(trip, d.ride);
        let (index, arrive) = o.answers.get(&d.plan)?.first(then, |j| self.suits(j))?;
        Some(Offer {
            down: true,
            stop: d.stop.clone(),
            area: d.area.clone(),
            ride: d.ride,
            counted: counted(self.sport, d.ride, true),
            then: Some(then),
            plan: d.plan,
            index,
            arrive: up(arrive),
        })
    }
    fn offer_there(&self, trip: &Trip, o: &Offers) -> Option<Offer> {
        let at = self.earliest(trip);
        let one = |t: &There| {
            let plans = o.answers.get(&t.plan)?;
            let ends = |j: &Journey| !t.only || j.last_stop().is_some_and(|s| s.ll == t.stop.ll);
            let (index, arrives) = plans.first(at, |j| self.suits(j) && ends(j))?;
            let at_stop = if t.only { plans.of(index)?.ride_end() + t.stay } else { arrives };
            let counted = counted(self.sport, t.ride, false);
            self.runs_at(at_stop).then(|| Offer {
                down: false,
                stop: t.stop.clone(),
                area: t.area.clone(),
                ride: t.ride,
                counted,
                then: None,
                plan: t.plan,
                index,
                arrive: at_stop + counted * 1000.,
            })
        };
        let best = o.there.iter().filter_map(one).min_by(|a, b| a.arrive.total_cmp(&b.arrive))?;
        let direct = trip.plans.first(at, |j| self.suits(j));
        let is_worth = direct.is_none_or(|(_, arrives)| arrives - best.arrive >= WORTH_MS);
        is_worth.then(|| Offer { arrive: up(best.arrive), ..best })
    }
}
