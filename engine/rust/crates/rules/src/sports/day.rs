//! "Ski day": which valley station of an area to go to, when to leave, which lifts are open and the last way home.
//! One plan for each station that is compared, one for the way home of the one that is looked at.
use super::area::{distance, Area, Lift};
use super::wire::*;
use super::{lifts, way, Session, Want, PATIENCE_MS};
use crate::sessions::ticket;
use chrono::{Days, NaiveDate, NaiveTime, TimeDelta, Timelike};
use kante_fares::day;
use std::collections::{BTreeMap, HashMap};

/// So many stations are compared, no two of them nearer to each other than this (m).
const STATIONS: usize = 5;
const APART_M: f64 = 300.;
/// One that they walk to is always among them (m).
const WALK_M: f64 = 1500.;
/// Where they start from, they still are (m).
const START_M: f64 = 1000.;
/// A lift with no stop this near is none to begin at, where others have one (m).
const STOP_M: f64 = 800.;
const HOUR: u32 = 9;
/// The wheels tell of each time that goes by (ms).
const SETTLE_MS: f64 = 600.;
/// Times this close to each other are as good, and then more runs count (ms).
const CLOSE_MS: f64 = 600_000.;

/// The moment of a time in Switzerland.
pub(super) fn moment(day: NaiveDate, hour: u32) -> f64 {
    let local = day.and_time(NaiveTime::MIN) + TimeDelta::hours(hour.into());
    let winter = (local - TimeDelta::hours(1)).and_utc().timestamp_millis();
    let is_winter = day::swiss_time(winter) == Some(local);
    (winter - if is_winter { 0 } else { 3_600_000 }) as f64
}

#[derive(Default)]
pub(super) struct Planning {
    day: Option<Day>,
    state: DayState,
    stage: Stage,
    /// When to be at the lift, and the time the journeys are planned with.
    at: f64,
    time: f64,
    /// When the journeys were asked for.
    since: f64,
    /// The stops near its lifts, once it is known whether any are, and the question for them.
    stops: Option<Option<Vec<Near>>>,
    asks_stops: Option<u64>,
    /// The runs that one gets to from the lifts one can begin at.
    reach: Option<Vec<Station>>,
    start: Option<End>,
    asked: HashMap<u64, usize>,
    offers: Vec<Going>,
    /// How many stations got no answer, and whether that day has no timetable.
    failed: usize,
    outside: bool,
    homes: BTreeMap<usize, (Home, Option<u64>)>,
    asks_home: Option<(u64, usize)>,
    /// The app is in front again: does it still say how they get there?
    recheck: bool,
}
#[derive(Clone, Copy, Default, PartialEq)]
enum Stage {
    #[default]
    Idle,
    /// From then on.
    Begin(f64),
    /// The journeys are being planned.
    Plans,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct Station {
    pub lift: usize,
    pub km: f64,
    pub down: f64,
}
struct Going {
    lift: usize,
    km: f64,
    plan: u64,
    plans: Journeys,
}
pub(super) struct Pick {
    pub lift: usize,
    pub plan: u64,
    pub index: Option<usize>,
    pub dep: f64,
    pub arr: f64,
    pub changes: u32,
    pub shut: bool,
    km: f64,
    far: bool,
}

impl Planning {
    pub(super) fn held(&self) -> impl Iterator<Item = u64> + '_ {
        let homes = self.homes.values().filter_map(|h| h.1);
        self.asked.keys().copied().chain(self.offers.iter().map(|o| o.plan)).chain(homes).chain(self.asks_home.map(|h| h.0))
    }
    pub(super) fn area(&self) -> Option<&str> {
        self.day.as_ref().map(|d| d.area.as_str())
    }
    /// When something is to be done if nothing happens before (ms).
    pub(super) fn next(&self) -> Option<f64> {
        match self.stage {
            Stage::Idle => None,
            Stage::Begin(t) => Some(t),
            Stage::Plans => self.asked.is_empty().then_some(self.since + PATIENCE_MS),
        }
    }
    fn compare(&mut self, from: f64) {
        let day = self.day.take();
        let (stops, asks_stops, reach) = (self.stops.take().filter(Option::is_some), self.asks_stops, self.reach.take());
        *self = Self { day, stops, asks_stops, reach, stage: Stage::Begin(from), ..Self::default() };
    }
    fn end(&mut self, state: DayState) {
        (self.state, self.stage) = (state, Stage::Idle);
    }
}

fn rank(l: &Lift) -> i32 {
    match l.kind.as_str() {
        "gondola" | "cable_car" | "mixed_lift" | "funicular" => 0,
        "drag_lift" | "t-bar" | "j-bar" | "platter" => 2,
        _ => 1,
    }
}
/// The lifts that one can begin a day at, one that is no part of another.
pub(super) fn feet(area: &Area, stops: Option<&[Near]>) -> Vec<usize> {
    let can = |l: &Lift| !l.retired() && !l.joined && !matches!(l.kind.as_str(), "rope_tow" | "magic_carpet");
    let feet: Vec<_> = (0..area.lifts.len()).filter(|&i| can(&area.lifts[i])).collect();
    let near = |i: &usize| stops.is_none_or(|s| s.get(*i).and_then(|s| s.m).is_some_and(|m| m <= STOP_M));
    if feet.iter().any(near) { feet.into_iter().filter(|i| near(i)).collect() } else { feet }
}
/// Those of them worth going to, the best first.
pub(super) fn valleys(area: &Area, reach: &[Station], stops: Option<&[Near]>, start: Option<Ll>, max: usize) -> Vec<Station> {
    let most = reach.iter().map(|r| r.km).fold(0., f64::max);
    let mut reach: Vec<_> = reach.iter().filter(|r| r.km > 0. && r.km >= most / 4.).copied().collect();
    if reach.iter().any(|r| r.down <= 1.5) {
        reach.retain(|r| r.down <= 1.5);
    }
    let lift = |r: &Station| &area.lifts[r.lift];
    let length = |r: &Station| lift(r).line.windows(2).map(|p| distance(p[0], p[1])).sum::<f64>();
    let train = |r: &Station| stops.and_then(|s| s.get(r.lift)).is_some_and(|s| s.train);
    reach.sort_by(|a, b| {
        let order = (rank(lift(a)), !train(a)).cmp(&(rank(lift(b)), !train(b)));
        order.then_with(|| length(b).total_cmp(&length(a))).then(a.lift.cmp(&b.lift))
    });
    let mut out: Vec<Station> = vec![];
    for r in reach {
        if out.iter().all(|a| distance(lift(a).bottom(), lift(&r).bottom()) >= APART_M) {
            out.push(r);
        }
    }
    let on_foot = start.and_then(|p| out.iter().position(|r| distance(lift(r).bottom(), p) <= WALK_M));
    if let Some(i) = on_foot.filter(|i| *i >= max && max > 0) {
        out[max - 1] = out[i];
    }
    out.truncate(max);
    out
}

/// What the ways are compared by (ms).
pub(super) struct Times {
    pub from: f64,
    pub by: f64,
    /// So long they walk at most.
    pub longest: f64,
    pub soonest: bool,
}
impl Times {
    fn best(&self, o: &Going) -> Option<Pick> {
        let ride = |(i, j): (usize, &Journey)| (Some(i), j.dep, j.arr, j.changes, false);
        let rides: Vec<_> = o.plans.list.iter().enumerate().filter(|(_, j)| !j.broken && j.has_ride()).map(ride).collect();
        let walk = o.plans.walk.iter().map(|j| j.arr - j.dep).filter(|s| *s > 0. && (*s <= self.longest || rides.is_empty()));
        let walk = walk.map(|s| {
            let dep = if self.soonest { self.from } else { self.by - s };
            (None, dep, dep + s, 0, s > self.longest)
        });
        let in_time = |x: &(Option<usize>, f64, f64, u32, bool)| x.1 >= self.from && x.2 <= self.by && x.2 >= x.1;
        // (there first, or else away last)
        let key = |dep: f64, arr: f64| if self.soonest { (arr, -dep) } else { (-dep, arr) };
        let all = rides.iter().copied().chain(walk).filter(in_time);
        let (index, dep, arr, changes, far) = all.min_by(|a, b| key(a.1, a.2).partial_cmp(&key(b.1, b.2)).unwrap_or(std::cmp::Ordering::Equal))?;
        Some(Pick { lift: o.lift, plan: o.plan, index, dep, arr, changes, shut: false, km: o.km, far })
    }
    /// Of those about as good, the one with the most runs, then with the fewest changes, comes first.
    fn order(&self, list: &mut [Pick]) {
        let time = |c: &Pick| if self.soonest { c.arr } else { -c.dep };
        list.sort_by(|a, b| time(a).total_cmp(&time(b)).then(a.arr.total_cmp(&b.arr)));
        let Some(first) = list.first().map(time) else { return };
        let close = &list[..list.partition_point(|c| time(c) <= first + CLOSE_MS)];
        let most = close.iter().map(|c| c.km).fold(0., f64::max);
        if let Some((i, _)) = close.iter().enumerate().min_by_key(|(_, c)| (c.km < most * 0.9, c.changes)) {
            list[..=i].rotate_right(1);
        }
    }
    /// The best first, those whose lift is closed last, unless another as good begins beside it.
    fn compare(&self, lifts: &[Lift], offers: &[Going], open: &[Option<bool>]) -> Vec<Pick> {
        let state = |i: usize| open.get(i).copied().flatten();
        let is_shut = |lift: usize| {
            let l = &lifts[lift];
            let replaces = |(i, x): (usize, &Lift)| {
                state(i) == Some(true) && !x.joined && rank(x) <= rank(l) && distance(x.bottom(), l.bottom()) <= APART_M
            };
            state(lift) == Some(false) && !lifts.iter().enumerate().any(replaces)
        };
        let mut all: Vec<_> = offers.iter().filter_map(|o| Some(Pick { shut: is_shut(o.lift), ..self.best(o)? })).collect();
        if all.iter().any(|c| !c.far) {
            all.retain(|c| !c.far);
        }
        all.sort_by_key(|c| c.shut);
        let first_shut = all.partition_point(|c| !c.shut);
        let (available, shut) = all.split_at_mut(first_shut);
        self.order(available);
        self.order(shut);
        all
    }
}
impl Journey {
    fn has_ride(&self) -> bool {
        self.parts.iter().any(|p| p.ride.is_some())
    }
}

impl Session {
    fn usual(&self) -> f64 {
        let Some(t) = day::swiss_time(self.now as i64) else { return self.now };
        moment(t.date() + Days::new(u64::from(t.hour() >= 8)), HOUR)
    }
    fn is_past(&self, t: f64) -> bool {
        day::swiss(t as i64) < day::swiss(self.now as i64)
    }

    pub(super) fn plan_day(&mut self, q: &Now, r: &mut Reply) {
        let mut d = std::mem::take(&mut self.day);
        let wanted = q.day.as_ref().map(|d| Day { pick: None, ..d.clone() });
        if d.day != wanted {
            let only_time = d.day.as_ref().zip(wanted.as_ref()).is_some_and(|(a, b)| a.at != b.at && *a == Day { at: a.at, soonest: a.soonest, ..b.clone() });
            if d.area() != wanted.as_ref().map(|d| d.area.as_str()) {
                d = Planning::default();
            }
            d.day = wanted;
            d.compare(self.now + if only_time { SETTLE_MS } else { 0. });
        }
        if d.day.is_some() {
            self.answers(q, &mut d);
            self.look_again(q, &mut d);
            match d.stage {
                Stage::Begin(from) if self.now >= from => self.begin_day(q, &mut d, r),
                Stage::Plans if d.asked.is_empty() => self.rank_day(&mut d),
                _ => {}
            }
            self.way_home(q, &mut d, r);
        }
        self.day = d;
    }

    fn answers(&self, q: &Now, d: &mut Planning) {
        if let Some(s) = q.did.stops.as_ref().filter(|s| d.asks_stops == Some(s.id)) {
            (d.stops, d.asks_stops, d.reach) = (Some(s.near.clone()), None, None);
        }
        let Some(p) = &q.did.plan else { return };
        if let Some(i) = d.asked.remove(&p.id) {
            match (&p.plans, d.reach.as_ref().and_then(|r| r.iter().find(|s| s.lift == i))) {
                (Some(plans), Some(s)) => d.offers.push(Going { lift: s.lift, km: s.km, plan: p.id, plans: plans.clone() }),
                _ => (d.failed, d.outside) = (d.failed + 1, d.outside || p.outside),
            }
        }
        if let Some((_, lift)) = d.asks_home.take_if(|h| h.0 == p.id) {
            let there = self.picks(d).into_iter().find(|c| c.lift == lift).map_or(f64::INFINITY, |c| c.arr);
            let home = match &p.plans {
                None => (Home::Failed, None),
                // (one that leaves before they are there is none)
                Some(o) if o.list.first().is_some_and(|j| j.dep > there) => (Home::Known, Some(p.id)),
                Some(o) => (if o.walk.is_some() { Home::Walk } else { Home::None }, None),
            };
            d.homes.insert(lift, home);
        }
    }

    /// The app is in front again, or where they are has become known.
    fn look_again(&self, q: &Now, d: &mut Planning) {
        if q.did.tap == Some(Tap::Front) {
            if d.at > 0. && self.is_past(d.at) || matches!(d.state, DayState::Lost | DayState::Failed) {
                return d.compare(self.now);
            }
            d.homes.retain(|_, h| h.0 != Home::Failed);
            d.recheck = true;
        }
        if d.state == DayState::NoStart && q.you.is_some() {
            return d.compare(self.now);
        }
        if !d.recheck || q.locating {
            return;
        }
        d.recheck = false;
        let (Some(you), Some(start), DayState::Ready) = (q.you, &d.start, d.state) else { return };
        let Some(leaves) = self.chosen(q, d).map(|c| c.dep) else { return };
        let is_at_start = distance(you, start.ll) < START_M;
        let is_from_here = d.day.as_ref().is_some_and(|d| d.from.is_none());
        // Before it leaves: it goes from where they are, and they are somewhere else now. Later on the same day: they are still where it
        // starts, so it left without them. (Elsewhere they are on their way, or there: it stays, and with it the way home to where they came from.)
        let is_outdated = if self.now < leaves {
            is_from_here && !is_at_start
        } else {
            is_at_start && day::swiss(leaves as i64) == day::swiss(self.now as i64)
        };
        if is_outdated {
            d.compare(self.now);
        }
    }

    fn begin_day(&self, q: &Now, d: &mut Planning, r: &mut Reply) {
        let Some(day) = d.day.clone() else { return };
        d.at = day.at.filter(|t| !self.is_past(*t)).unwrap_or_else(|| self.usual());
        let Some(area) = self.areas.get(&day.area) else {
            let known = self.list.as_ref().map(|l| l.iter().any(|a| a.id == day.area));
            let want = if known.is_some() { Want::Area(day.area.clone()) } else { Want::Areas };
            if known == Some(false) || !(self.is_asked(&want) || self.may_ask(&want)) {
                d.end(DayState::Lost);
            }
            return;
        };
        if d.stops.is_none() {
            if d.asks_stops.is_none() {
                let id = ticket();
                d.asks_stops = Some(id);
                r.stops = Some(StopsAsk { id, at: area.lifts.iter().map(Lift::bottom).collect() });
            }
            return;
        }
        if day.from.is_none() && q.locating {
            return;
        }
        let stops = d.stops.as_ref().and_then(Option::as_deref);
        let reach = d.reach.get_or_insert_with(|| {
            let feet = feet(area, stops);
            let starts: Vec<_> = feet.iter().map(|&i| area.lifts[i].bottom()).collect();
            let routing = way::Routing { sport: self.sport, area, pace: self.pace, waits: &[] };
            let reach = routing.request(false).reach(&starts, 3);
            feet.into_iter().zip(reach).map(|(lift, r)| Station { lift, km: r.km, down: r.down }).collect()
        });
        d.start = day.from.clone().or(q.you.map(|ll| End { ll, ..End::default() }));
        let stations = valleys(area, reach, stops, d.start.as_ref().map(|s| s.ll), STATIONS);
        if stations.is_empty() {
            return d.end(DayState::NoStation);
        }
        let Some(start) = d.start.clone() else { return d.end(DayState::NoStart) };
        (d.time, d.since) = (if day.soonest { self.now } else { d.at }, self.now);
        if self.until(&day, d.at) > self.now {
            for s in stations {
                let (id, l) = (ticket(), &area.lifts[s.lift]);
                d.asked.insert(id, s.lift);
                let to = End { name: l.name.clone(), ll: l.bottom(), id: None };
                let plan = Plan { id, from: start.clone(), to, at: Some(d.time), arrive: !day.soonest, vias: false, evening: None };
                r.plans.push(plan);
            }
        }
        d.stage = Stage::Plans;
        if d.asked.is_empty() {
            self.rank_day(d);
        }
    }
    /// The latest that they want to be there.
    fn until(&self, day: &Day, at: f64) -> f64 {
        let midnight = || day::swiss(self.now as i64).map_or(at, |d| moment(d + Days::new(1), 0));
        if day.soonest { midnight() } else { at }
    }

    /// All answers are there. The lifts' states may take a little longer.
    fn rank_day(&self, d: &mut Planning) {
        let Some(day) = d.day.clone() else { return };
        let asks = self.busy || self.allowed.contains(&day.area);
        if !d.offers.is_empty() && asks && !self.radar.is_answered(&day.area) && self.now < d.since + PATIENCE_MS {
            return;
        }
        let is_today = day::swiss(d.at as i64) == day::swiss(self.now as i64);
        let state = if !self.picks(d).is_empty() {
            DayState::Ready
        } else if d.outside {
            DayState::NoTimetable
        } else if d.failed > 0 {
            DayState::Failed
        } else if day.soonest {
            DayState::NoWay
        } else if is_today {
            DayState::LateToday
        } else {
            DayState::Late
        };
        d.end(state);
    }
    /// Ranked with what is known of the lifts on that day.
    fn picks(&self, d: &Planning) -> Vec<Pick> {
        let Some((day, area)) = d.day.as_ref().and_then(|day| Some((day, self.areas.get(&day.area)?))) else { return vec![] };
        let morning = day::swiss(d.time as i64).map_or(0., |t| moment(t, 3));
        let times = Times { from: morning.max(d.since), by: self.until(day, d.at), longest: day.walk * 1000., soonest: day.soonest };
        times.compare(&area.lifts, &d.offers, &self.open_then(d, &day.area))
    }
    fn open_then(&self, d: &Planning, area: &str) -> Vec<Option<bool>> {
        let (then, today) = (day::swiss(d.time as i64), day::swiss(self.now as i64));
        let known = self.radar.known(area, self.now).filter(|_| then == today);
        known.map(|s| lifts::on_day(s, today, self.now)).unwrap_or_default()
    }
    fn chosen(&self, q: &Now, d: &Planning) -> Option<Pick> {
        let mut all = self.picks(d);
        let pick = q.day.as_ref().and_then(|d| d.pick);
        let i = all.iter().position(|c| Some(c.lift) == pick).unwrap_or(0);
        (i < all.len()).then(|| all.swap_remove(i))
    }

    /// The last way home from the one that is looked at, once for each. That of another is not waited for any more.
    fn way_home(&self, q: &Now, d: &mut Planning, r: &mut Reply) {
        if d.state != DayState::Ready {
            return;
        }
        let Some((c, start)) = self.chosen(q, d).zip(d.start.clone()) else { return };
        if d.asks_home.is_some_and(|h| h.1 != c.lift) {
            d.asks_home = None;
        }
        if d.asks_home.is_some() || d.homes.contains_key(&c.lift) {
            return;
        }
        let Some((l, evening)) = d.area().and_then(|a| self.areas.get(a)?.lifts.get(c.lift)).zip(day::swiss(d.time as i64)) else { return };
        let id = ticket();
        d.asks_home = Some((id, c.lift));
        let from = End { name: l.name.clone(), ll: l.bottom(), id: None };
        r.plans.push(Plan { id, from, to: start, at: None, arrive: false, vias: false, evening: Some(day::written(evening)) });
    }

    // MARK: What is shown

    pub(super) fn show_day(&self, q: &Now) -> Option<DayShown> {
        let d = &self.day;
        let day = d.day.as_ref()?;
        let known = self.radar.known(&day.area, self.now);
        let chosen = if d.state == DayState::Ready { self.picks(d) } else { vec![] };
        let choice = |c: &Pick| {
            let asking = d.asks_home.is_some_and(|h| h.1 == c.lift);
            let (home, back) = d.homes.get(&c.lift).copied().unwrap_or((if asking { Home::Asking } else { Home::Unasked }, None));
            let shut = known.filter(|_| c.shut).and_then(|s| s.told[c.lift]);
            Choice { lift: c.lift, plan: c.plan, index: c.index, dep: c.dep, arr: c.arr, changes: c.changes, shut, home, back }
        };
        Some(DayShown {
            state: d.state,
            at: if d.at > 0. { d.at } else { day.at.unwrap_or_else(|| self.usual()) },
            start: d.start.clone(),
            time: d.time,
            picked: chosen.iter().position(|c| Some(c.lift) == q.day.as_ref().and_then(|d| d.pick)).unwrap_or(0),
            choices: chosen.iter().map(choice).collect(),
            missing: d.failed > 0,
            lifts: (d.state == DayState::Ready).then(|| self.day_lifts(d, &day.area)),
        })
    }
    fn day_lifts(&self, d: &Planning, id: &str) -> DayLifts {
        let today = day::swiss(self.now as i64);
        let mut l = DayLifts { state: LiftsState::MayAsk, open: vec![], closed: vec![], today: day::swiss(d.time as i64) == today, told: None };
        if !self.busy && !self.allowed.contains(id) {
            return l;
        }
        let known = self.radar.known(id, self.now).filter(|s| s.open.iter().any(Option::is_some));
        let (Some(s), Some(area)) = (known, self.areas.get(id)) else {
            l.state = if self.radar.is_answered(id) { LiftsState::Unknown } else { LiftsState::Asking };
            return l;
        };
        let open = lifts::on_day(s, today, self.now);
        let used: Vec<_> = open.iter().zip(&s.told).filter_map(|(o, t)| t.filter(|_| o.is_some())).collect();
        let Some(oldest) = used.iter().map(|t| t.at).min_by(f64::total_cmp) else {
            return DayLifts { state: LiftsState::NotYet, told: Some(s.oldest), ..l };
        };
        let names = |is: bool| {
            let lifts = area.lifts.iter().zip(&open).filter(|(l, o)| **o == Some(is) && !l.joined && !l.name.is_empty());
            lifts.map(|(l, _)| l.name.clone()).collect()
        };
        let told = Told { at: oldest, read: used.iter().any(|t| t.at == oldest && t.read) };
        DayLifts { state: LiftsState::Known, open: names(true), closed: names(false), told: Some(told), ..l }
    }

    // MARK: Looking for an area

    /// Also by a village in or beside it, such as Davos for Parsenn.
    pub(super) fn find(&self, q: &Find) -> Vec<String> {
        // (accents, spaces and punctuation do not count)
        let plain = |s: &str| crate::search_intent::fold(s).chars().filter(char::is_ascii_alphanumeric).collect::<String>();
        let text = plain(&q.text);
        if text.is_empty() {
            return vec![];
        }
        let stops: Vec<_> = q.stops.iter().filter(|s| text.len() >= 3 && plain(&s.name).starts_with(&text)).collect();
        let also = |id: &str| match id {
            "diavolezza-lagalb" => "engadin engadine engadina pontresina",
            "corviglia-corvatsch-furtschellas" | "scuol-motta-naluns" | "st-moritz-zuoz" => "engadin engadine engadina",
            _ => "",
        };
        let all = self.list.iter().flatten();
        let (named, others): (Vec<_>, Vec<_>) = all.partition(|a| plain(&a.name).contains(&text) || also(&a.id).contains(&text));
        // (a hundredth of a degree)
        let nearby = others.into_iter().filter(|a| stops.iter().any(|s| a.bounds.holds(s.ll, 1111.95)));
        named.into_iter().chain(nearby).map(|a| a.id.clone()).collect()
    }
}

#[cfg(test)]
pub(super) mod probe {
    //! For tests of the ranking alone.
    use super::*;
    pub fn compare(times: &Times, lifts: &[Lift], offers: Vec<(usize, f64, Journeys)>, open: &[Option<bool>]) -> Vec<Pick> {
        let going: Vec<_> = offers.into_iter().enumerate().map(|(i, (lift, km, plans))| Going { lift, km, plan: i as u64, plans }).collect();
        times.compare(lifts, &going, open)
    }
}
