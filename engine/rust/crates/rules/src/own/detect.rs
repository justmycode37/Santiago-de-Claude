//! Which of the vehicles around someone is in. One number says how well each of them explains what the phone has seen since they go along its way, against their being in none of them (the logarithm of how many times likelier it is): its place, its times,
//! and its stops, each weighed by how wrong it may be. The one that explains it clearly better than all others is theirs. Beside a railway there are roads, on the next track goes another train, and at the other edge of the platform stands a third one.
// (the root of 2 as the iPhone has it: both are to come to the same)
#![allow(clippy::approx_constant)]

use super::motion::{erfc, Mode, Motion};
use super::start::{self, STANDS};
use super::way::{Halt, Hit, Mark, Way, ANYWHERE};
use super::Fix;
use crate::geo::{dist_m, turn};
use std::collections::{BTreeMap, BTreeSet};
use std::ops::RangeInclusive;
use std::sync::Arc;

/// Seconds of fixes that are kept, and how accurate they have to be (m).
const BACK_S: f64 = 240.0;
const GOOD: f64 = 50.0;
/// So long after the last good fix they may still go as fast as they did (s).
const FRESH_S: f64 = 60.0;
/// So much has to speak for one, more than for the next one, and for so long (s).
const LEAST: f64 = 4.0;
const MARGIN: f64 = 2.0;
const HOLDS_S: f64 = 5.5;
const HOLDS_PLANNED_S: f64 = 1.0;
/// By so much another one has to be better before they are taken out of the ride of their journey for it, unless it left the stop where that one stood last.
const MARGIN_PLANNED: f64 = 5.0;
/// …and one that has not stood at a stop with them on their way yet, if it is not one of the street's.
const LEAST_BEFORE: f64 = 5.0;
/// By so much more than any other that may be late without anybody knowing it has to explain it before they are put into it: from the second stop on, and until then.
const CLEAR_STOOD: f64 = 3.5;
const CLEAR_BEFORE: f64 = 5.0;
/// Until it has stood at two stops with them it may be drawn so far beside them (m).
const ASIDE: f64 = 12.0;
/// Seconds after which half and more of what was seen of the place is forgotten.
const KEEPS_S: f64 = 250.0;
/// What it counts that it is the ride of their journey, and that they are in it already.
pub const PLANNED: f64 = 3.0;
pub const STAYS: f64 = 2.0;
/// Somebody on foot (m/s), and for how long that has to be seen (s).
pub const WALKS: RangeInclusive<f64> = 0.5..=2.3;
pub const WALKS_S: f64 = 8.0;
pub const WALKS_UNSURE_S: f64 = 16.0;
/// So long (s), and so much further beside its way (m), goes who has got off where they were not to.
const AWAY_S: f64 = 8.0;
const AWAY_M: f64 = 15.0;
/// How late one may be (s) to be looked at.
const LATE: RangeInclusive<f64> = -150.0..=900.0;
const LATE_PLANNED: RangeInclusive<f64> = -200.0..=1800.0;
/// Later than this nothing speaks for the ride of a journey but that no other one does.
pub const DOUBTFUL: f64 = 300.0;
/// So late one may be without anybody knowing (s).
const UNHEARD: RangeInclusive<f64> = 0.0..=420.0;

#[derive(Clone)]
pub struct Candidate {
    pub id: String,
    pub way: Arc<Way>,
    pub length: f64,
    /// Its times are measured ones, not the timetable's.
    pub is_live: bool,
    /// It is the ride of the journey they follow.
    pub is_planned: bool,
    /// It has been seen at a stop of late: its times are right to some minutes.
    pub is_sure: bool,
}

impl Candidate {
    fn in_traffic(&self) -> bool {
        self.way.mode.is_in_traffic()
    }
    /// So near a stop (m) somebody in it stands while it stands there. How long a train is nobody knows for sure.
    fn reach(&self) -> f64 {
        match self.way.mode {
            Mode::Rail => (self.length / 2.0 + 40.0).max(230.0),
            Mode::Tram => self.length / 2.0 + 25.0,
            _ => self.length / 2.0 + 40.0,
        }
    }
    fn wide(&self, f: &Fix) -> f64 {
        (2.5 * f.accuracy).max(if self.way.mode == Mode::Boat { 100.0 } else { 25.0 })
    }
}

#[derive(Clone)]
pub struct Found {
    pub id: String,
    pub run: usize,
    pub place: f64,
    pub score: f64,
    pub late: f64,
    /// How far beside its way they are on average (m).
    beside: f64,
    /// It goes: who has just got off is not to be put into it.
    is_going: bool,
    /// The score if it were late and nobody had heard of it.
    if_late: f64,
    /// What of it is of the stops before the last one, and since when it stood there; since when they go along with it.
    past: f64,
    stood_from: Option<f64>,
    began: f64,
}

/// What its stops have told: where they stood when it was at one (metres ahead of its middle, by the stop's number), and those they went through.
/// Where they got on tells little: others set off there too.
#[derive(Clone, Default)]
struct Stops {
    stood: BTreeMap<i64, f64>,
    on: Option<i64>,
    rough: f64,
    through: BTreeSet<i64>,
    elsewhere: f64,
    t: f64,
}

/// How late it was at the last stop or as it was seen first, for how long it has gone since, and whether that was a stop.
#[derive(Clone, Copy)]
struct Since {
    late: f64,
    moving: f64,
    is_stop: bool,
}

#[derive(Clone, Copy)]
struct Stand {
    from: f64,
    s: f64,
    count: f64,
    late: f64,
}

/// The slowest near the stop that is next (m/s).
#[derive(Clone, Copy)]
struct Slowest {
    seq: i64,
    v: f64,
    from: f64,
}

/// Going along the way of one: what has been seen since.
#[derive(Clone)]
struct Trace {
    /// The run it is on, by its last stop.
    run: i64,
    mark: Mark,
    t: f64,
    /// How far along the way, how fast at most, by how many fixes, and by how many of them faster than anybody walks.
    began: f64,
    metres: f64,
    fastest: f64,
    count: u32,
    fast_count: u32,
    /// When it went for certain, and not only they on foot.
    goes: f64,
    /// When, where, and how accurate.
    recent: Vec<(f64, f64, f64)>,
    /// The last speeds the phone said, those of late, and how much harder than such a vehicle does it sped up or braked (m/s² for some seconds).
    said: Vec<(f64, f64)>,
    speeds: Vec<(f64, f64)>,
    hard: f64,
    /// Metres it is behind the farthest place it has been at: none goes back.
    back: f64,
    /// Beside it: the mean, how sure that is, how much the fixes go to and fro more than they should, and for how many metres it has been so.
    right: f64,
    weight: f64,
    seconds: f64,
    error: f64,
    wild: f64,
    along: f64,
    turn: f64,
    /// How late it is, and how much of that came while it stood.
    late: f64,
    held: f64,
    since: Option<Since>,
    uneven: f64,
    /// What the engine said last of when it is at the next stop: that it has it later now is no news of the train.
    told: Option<(i64, f64)>,
    stand: Option<Stand>,
    slowest: Option<Slowest>,
    /// The fixes that were not on it: how many, and since when.
    off: Option<(u32, f64)>,
    /// When it came to the last stop at which it stood for long enough to change there.
    stood_from: Option<f64>,
}

#[derive(Clone, Default)]
pub struct Detect {
    /// The fixes of the last while, the newest last.
    pub fixes: Vec<Fix>,
    traces: BTreeMap<String, Trace>,
    stops: BTreeMap<String, Stops>,
    first: Option<(String, f64)>,
    /// The one they were in before: they may go on in it.
    pub last: Option<(String, f64)>,
}

impl Detect {
    pub fn take(&mut self, f: &Fix) {
        if f.accuracy > GOOD || f.time <= self.fixes.last().map_or(0.0, |z| z.time) {
            return;
        }
        self.fixes.push(*f);
        self.fixes.retain(|a| a.time >= f.time - (BACK_S + 20.0) * 1000.0);
        self.stops.retain(|_, x| f.t() - x.t < 1200.0);
        self.traces.retain(|_, x| f.t() - x.t < 60.0);
    }

    /// They are out of one: what is to come tells more than what was.
    pub fn reset(&mut self, id: &str) {
        self.fixes.clear();
        self.traces.clear();
        self.first = None;
        self.stops.remove(id);
    }

    /// The phone says how fast they go, and that is no faster than on foot: its places may wander as they like.
    fn stands_by_speed(&self) -> bool {
        let Some(now) = self.fixes.last() else { return false };
        let speeds: Vec<_> =
            self.fixes.iter().rev().take_while(|f| now.time - f.time < 15_000.0).filter_map(|f| f.speed).collect();
        speeds.len() >= 2 && speeds.iter().all(|v| *v < 2.2)
    }

    /// They have gone clearly faster than on foot of late: only then the vehicles around are looked at.
    pub fn is_moving(&self) -> bool {
        self.has_gone(60.0, 3.0, 60.0, 0.0, 0.0)
    }

    /// They go off: with the ride of their journey around less is enough.
    fn is_departing(&self) -> bool {
        if self.is_moving() {
            return true;
        }
        if self.stands_by_speed() {
            return false;
        }
        let recent = &self.fixes[self.fixes.len().saturating_sub(3)..];
        let is_fast = |f: &&Fix| f.speed.unwrap_or(0.0) >= 2.8 && f.accuracy <= 25.0;
        if recent.iter().filter(is_fast).count() >= 2 && self.has_gone(20.0, 2.8, 25.0, 1.5, 12.0) {
            return true;
        }
        // (without a speed only places say so, and those wander)
        recent.iter().all(|f| f.speed.is_none()) && self.has_gone(35.0, 3.0, 25.0, 1.5, 0.0)
    }

    /// …and faster than a bicycle: such a vehicle may be far from where the engine has it.
    /// Not for long after the last good fix: who came into a house with it does not go on.
    pub fn is_fast(&self, now: f64) -> bool {
        self.has_gone(100.0, 8.0, 90.0, 0.0, 0.0) && self.fixes.last().is_some_and(|f| (now - f.t()).abs() < FRESH_S)
    }

    /// How hard they have set off at most (m/s²).
    fn pull(&self, since: f64) -> f64 {
        let (mut out, mut stood, mut last) = (0.0_f64, f64::INFINITY, None::<&Fix>);
        for f in self.fixes.iter().filter(|f| f.t() > since) {
            // (a phone at rest may say no speed at all: then it is where it was)
            let rests = f.speed.map_or_else(
                || {
                    let is_where_it_was = |a: &Fix| f.time - a.time < 5000.0 && dist_m(a.at, f.at) < 0.3 * f.accuracy;
                    f.accuracy < 25.0 && last.is_some_and(is_where_it_was)
                },
                |v| v < STANDS,
            );
            if rests {
                stood = f.t();
            } else if let Some(p) = start::pull(f, stood) {
                out = out.max(p);
            }
            last = Some(f);
        }
        out
    }

    /// They have gone at a walk since `t` (s), for some seconds and to another place: not once has it been faster.
    pub fn is_walking(&self, t: f64, seconds: f64) -> bool {
        let walks = |f: &&Fix| f.t() > t && f.accuracy < 40.0 && f.speed.is_some_and(|v| WALKS.contains(&v));
        let mut on = self.fixes.iter().rev().take_while(walks);
        let Some(z) = on.next() else { return false };
        on.last()
            .is_some_and(|a| z.time - a.time >= seconds * 1000.0 && dist_m(a.at, z.at) > (z.accuracy / 2.0).max(6.0))
    }
    /// It has gone along this way for twenty seconds, faster than anybody walks and no further beside it than the fixes hop.
    pub fn is_riding(&self, way: &Way, run: usize) -> bool {
        let Some(last) = self.fixes.last() else { return false };
        self.fixes
            .iter()
            .rev()
            .take_while(|f| {
                f.accuracy <= 20.0
                    && f.speed.is_some_and(|v| v > 3.0)
                    && way.project(f.at, run, super::way::ANYWHERE).is_some_and(|h| h.right.abs() < f.accuracy)
            })
            .any(|f| last.t() - f.t() >= 20.0)
    }

    /// …and away from this way, further beside it than they were by more than the fixes hop: through a carriage nobody gets there.
    pub fn is_walking_away(&self, way: &Way, t: f64) -> bool {
        let walks = |f: &&Fix| f.t() > t && f.accuracy <= 20.0 && f.speed.is_some_and(|v| WALKS.contains(&v));
        let mut on = self.fixes.iter().rev().take_while(walks);
        let Some(z) = on.next() else { return false };
        let Some(a) = on.last().filter(|a| z.time - a.time >= AWAY_S * 1000.0) else { return false };
        let beside = |f: &Fix| {
            let all = (0..way.run_count()).filter_map(|run| way.project(f.at, run, ANYWHERE));
            all.map(|h| h.right.abs()).min_by(f64::total_cmp)
        };
        beside(a).zip(beside(z)).is_some_and(|(from, to)| to - from > (1.2 * z.accuracy).max(AWAY_M))
    }

    /// So far, faster than this (m/s), within so many seconds; and as far as their accuracy makes it certain (times that, less so many metres).
    fn has_gone(&self, metres: f64, faster: f64, within: f64, scale: f64, less: f64) -> bool {
        let Some((z, before)) = self.fixes.split_last() else { return false };
        before.iter().rev().take_while(|f| f.time > z.time - within * 1000.0).any(|f| {
            let d = dist_m(f.at, z.at);
            d > metres.max(scale * (f.accuracy + z.accuracy) - less) && d > faster * (z.time - f.time) / 1000.0
        })
    }

    /// The one they are in, once that is clear. `all`: those near them; `own`: the one they are in now.
    pub fn look(&mut self, all: &[Candidate], own: Option<&str>) -> Option<Found> {
        let now = self.fixes.last()?.t();
        let is_active = self.is_moving() || all.iter().any(|c| c.is_planned) && self.is_departing();
        for c in all {
            self.follow(c, is_active);
        }
        let found = if is_active { self.clearest(all, own, now) } else { None };
        let Some((is_planned, found)) = found else {
            self.first = None;
            return None;
        };
        let since = match &self.first {
            Some((id, since)) if *id == found.id => *since,
            _ => now,
        };
        self.first = Some((found.id.clone(), since));
        (now - since >= if is_planned { HOLDS_PLANNED_S } else { HOLDS_S }).then_some(found)
    }

    fn was_in(&self, id: &str, now: f64) -> bool {
        self.last.as_ref().is_some_and(|(last, t)| last == id && now - t < 600.0)
    }

    /// The one that explains it clearly better than all others, and whether it is their journey's.
    fn clearest(&self, all: &[Candidate], own: Option<&str>, now: f64) -> Option<(bool, Found)> {
        let is_own = |id: &str| own == Some(id);
        let mut some: Vec<(&Candidate, Found)> = vec![];
        for c in all {
            let Some(mut f) = self.found(c, false) else { continue };
            if is_own(&c.id) {
                f.score += STAYS;
            } else if self.was_in(&c.id, now) {
                f.score += STAYS / 2.0;
            }
            // (two coupled ones are one until they part: nearly as good is as good, and then the name says which. No order in the strict sense, so none of the standard sorts)
            let is_before = |o: &(&Candidate, Found)| {
                if (f.score - o.1.score).abs() > 0.01 {
                    f.score > o.1.score
                } else {
                    c.id < o.0.id
                }
            };
            let k = some.iter().rposition(|o| !is_before(o)).map_or(0, |k| k + 1);
            some.insert(k, (c, f));
        }
        let (mut c, mut best) = some.first().cloned()?;
        // (another one that began at the stop where theirs stood last: they may have changed there. That they were in theirs until then says nothing)
        if let Some(from) = best.stood_from.filter(|_| is_own(&c.id)) {
            let next = some
                .iter()
                .find(|(o, f)| !is_own(&o.id) && f.began > from - 60.0 && f.is_going && !is_same(o, c, now))
                .filter(|(_, f)| f.score - best.score + best.past >= MARGIN);
            if let Some(k) = next {
                (c, best) = k.clone();
            }
        }
        let first = c;
        let same: Vec<_> = some.iter().filter(|(o, _)| o.id != first.id && is_same(o, first, now)).collect();
        let theirs = same.iter().find(|(o, _)| is_own(&o.id)).or_else(|| same.iter().find(|(o, _)| o.is_planned));
        if let Some(k) = theirs.filter(|_| !is_own(&first.id)) {
            (c, best) = (**k).clone();
        }
        let is_other = |o: &Candidate| o.id != c.id && !is_same(o, c, now);
        let mut others: Vec<_> = some
            .iter()
            .filter(|(o, _)| is_other(o) && !same.iter().any(|(s, _)| s.id == o.id))
            .map(|(_, f)| f.clone())
            .collect();
        // (before they are put into theirs the others count too that they have not gone far with yet)
        if c.is_planned && !is_own(&c.id) {
            let new = all.iter().filter(|o| is_other(o) && !some.iter().any(|(s, _)| s.id == o.id));
            others.extend(new.filter_map(|o| self.found(o, true)));
        }

        let (is_in, stood) = (is_own(&c.id), self.stops.get(&c.id).map_or(0, |x| x.stood.len()));
        // (one that has not stood at a stop with them on their way yet has to go along with them all the better)
        let least = if is_in || c.is_planned || self.has_stood(&c.id) || c.in_traffic() { LEAST } else { LEAST_BEFORE };
        if !is_in && !best.is_going || best.score < least {
            return None;
        }
        // (out of the ride of their journey, which they chose, into the one on the next track only where that is far clearer; and into it not only because it is theirs, where another one fits as well)
        let own_planned = all.iter().any(|o| is_own(&o.id) && o.is_planned);
        let is_clear = |o: &Found| {
            let changed = is_own(&o.id) && o.stood_from.is_some_and(|from| best.began > from - 60.0);
            // (that they were in theirs until the last stop says nothing against another one that they got into there)
            let ahead = best.score - o.score + if changed { o.past } else { 0.0 };
            let need = if is_own(&o.id) && own_planned && !changed {
                MARGIN_PLANNED
            } else if c.is_planned && !is_in && o.score >= 3.0 {
                PLANNED + 1.0
            } else {
                MARGIN
            };
            ahead >= need
        };
        if !others.iter().all(is_clear) {
            return None;
        }
        // (rather in none than in the wrong one: while it has not stood at a stop with them on their way yet, they may be on the road beside it, or in another one that is late)
        if !is_in && !c.is_planned {
            let clear = if stood > 1 { CLEAR_STOOD } else { CLEAR_BEFORE };
            let is_near = stood > 1 || c.way.mode == Mode::Boat || best.beside.abs() < ASIDE;
            if !is_near || others.iter().any(|o| !is_own(&o.id) && best.score - o.if_late < clear) {
                return None;
            }
        }
        Some((c.is_planned, best))
    }

    /// It has stood at a stop with them, after the one where they got on.
    fn has_stood(&self, id: &str) -> bool {
        self.stops.get(id).is_some_and(|x| x.stood.keys().any(|k| Some(*k) != x.on))
    }

    // Going along with one

    fn follow(&mut self, c: &Candidate, is_active: bool) {
        let Some(z) = self.fixes.last().copied().filter(|_| !c.way.is_empty()) else { return };
        let by_speed = self.stands_by_speed();
        let mut stops = self.stops.remove(&c.id);
        let known = self.traces.remove(&c.id);
        let at = known.as_ref().and_then(|x| Some((c.way.metres(x.mark)?, c.way.run_to(x.run)?)));
        let trace = if let (Some(trace), Some(at)) = (&known, at) {
            self.go_on(c, trace.clone(), &mut stops, at, by_speed)
        } else if let Some((run, hits)) = self.along(c, &z).filter(|_| is_active) {
            let began = hits[0].0.t();
            c.way.mark(hits[0].1.s).map(|mark| {
                let mut trace = Trace::new(c.way.stop_of_run(run), mark, began);
                for (f, h) in &hits {
                    trace.step(c, f, *h, by_speed, stops.get_or_insert_default());
                }
                trace
            })
        } else {
            known
        };
        if let Some(x) = stops {
            self.stops.insert(c.id.clone(), x);
        }
        if let Some(x) = trace {
            self.traces.insert(c.id.clone(), x);
        }
    }

    /// None: they do not go along with it any more.
    fn go_on(
        &self,
        c: &Candidate,
        mut trace: Trace,
        stops: &mut Option<Stops>,
        (mut at, run): (f64, usize),
        by_speed: bool,
    ) -> Option<Trace> {
        trace.heard(&c.way);
        let new = self.fixes.iter().rposition(|f| f.t() <= trace.t).map_or(0, |k| k + 1);
        for f in &self.fixes[new..] {
            let dt = f.t() - trace.t;
            if dt < 0.9 {
                continue;
            }
            let fastest = if trace.recent.is_empty() { 0.0 } else { trace.fastest };
            let far = 1.4 * f.speed.unwrap_or(0.0).max(fastest).max(4.0) * dt + 2.0 * f.accuracy + 25.0;
            let hit = c.way.project(f.at, run, (at - f.accuracy - 20.0, at + far));
            let is_on = |h: &Hit| h.right.abs() < c.wide(f) && trace.back - (h.s - at) < 60.0 + 2.0 * f.accuracy;
            let Some(h) = hit.filter(is_on) else {
                let (count, from) = trace.off.map_or((1, f.t()), |(n, from)| (n + 1, from));
                if count > 2 && f.t() - from > 12.0 {
                    return None;
                }
                trace.off = Some((count, from));
                continue;
            };
            trace.off = None;
            trace.step(c, f, h, by_speed, stops.get_or_insert_default());
            at = h.s;
        }
        Some(trace)
    }

    /// Since when they go along with one: the last while, but not what was before they came to it.
    fn along(&self, c: &Candidate, z: &Fix) -> Option<(usize, Vec<(Fix, Hit)>)> {
        let allowed = if c.is_planned { LATE_PLANNED } else { LATE };
        let due = c.way.timed(z.t())?;
        let reach = allowed.end() * 30.0;
        // (a line may come by twice: then the times and the direction say which it is)
        let mut at: Option<(usize, Hit, f64)> = None;
        for n in 0..c.way.run_count() {
            for h in c.way.passes(z.at, n, (due - reach, due + reach), c.wide(z)) {
                if turned(&h, z).unwrap_or(0.0) >= 60.0 {
                    continue;
                }
                let Some(late) = late_at(&c.way, h.s, z.t()).filter(|l| allowed.contains(l)) else { continue };
                let odd = -odds(late, c) + (h.right / (4.0 + z.accuracy)).powi(2) / 2.0;
                if at.is_none_or(|a| odd < a.2) {
                    at = Some((n, h, odd));
                }
            }
        }
        let (run, hit, _) = at?;
        let (mut on, mut s, mut off, mut was) = (vec![(*z, hit)], hit.s, 0, *z);
        for f in self.fixes.iter().rev().skip(1) {
            let dt = (was.time - f.time) / 1000.0;
            if dt < 0.9 {
                continue;
            }
            if dt >= 60.0 {
                break;
            }
            let by_speed = 1.4 * f.speed.unwrap_or(0.0).max(was.speed.unwrap_or(0.0)).max(4.0) * dt;
            let by_place = if f.speed.is_none() || dt > 10.0 { 1.3 * dist_m(f.at, was.at) } else { 0.0 };
            let far = by_speed.max(by_place) + 2.0 * f.accuracy + 25.0;
            let hit = c.way.project(f.at, run, (s - far, s + f.accuracy + 20.0));
            match hit.filter(|h| h.right.abs() < c.wide(f) && turned(h, f).unwrap_or(0.0) < 75.0) {
                Some(h) => {
                    (off, s, was) = (0, h.s, *f);
                    on.push((*f, h));
                }
                None => {
                    off += 1;
                    if off > 2 {
                        break;
                    }
                }
            }
        }
        on.reverse();
        (on.len() >= 3).then_some((run, on))
    }

    // How well it explains that

    /// None: nothing can be said, or they cannot be in it.
    pub fn found(&self, c: &Candidate, as_rival: bool) -> Option<Found> {
        let (r, z) = (self.traces.get(&c.id)?, self.fixes.last()?);
        let (now, s, run) = (z.t(), c.way.metres(r.mark)?, c.way.run_to(r.run)?);
        let (long, is_rail) = (r.t - r.began, c.way.mode == Mode::Rail);
        if now - r.t >= 20.0 || r.count < 4 && !(r.count >= 3 && long >= 40.0) {
            return None;
        }
        // How far and how long they have to have gone with one, and how fast at some time: with the ride of their journey or the one they were in, and with any other.
        let is_known = as_rival || c.is_planned && r.late < DOUBTFUL || self.was_in(&c.id, now);
        let (metres, seconds, speed) = if is_known {
            (20.0_f64.max(1.5 * z.accuracy - 6.0), 4.0, 3.0)
        } else {
            (200.0, 18.0, if is_rail { 9.0 } else { 5.0 })
        };
        let is_last = self.last.as_ref().is_some_and(|l| l.0 == c.id);
        let fits = r.metres >= metres
            && long >= seconds
            // (it was seen elsewhere of late: somebody so far behind it is in another one)
            && (!c.is_sure || is_last || r.late < DOUBTFUL * 2.0)
            && r.fastest >= speed
            && (r.fast_count >= 2 || r.metres >= 60.0)
            && r.fastest < Motion::of(c.way.mode).fastest * if is_rail { 1.3 } else { 1.2 } + 2.0
            && r.turn < 45.0;
        if !fits {
            return None;
        }
        let stood = self.stops.get(&c.id).map_or(0, |x| x.stood.len());
        Some(Found {
            id: c.id.clone(),
            run,
            place: s,
            score: self.score(c, r, false),
            late: r.late,
            beside: r.right,
            is_going: now - r.goes < if r.metres < 60.0 { 3.0 } else { 8.0 },
            if_late: if r.late > DOUBTFUL * 2.0 { f64::NEG_INFINITY } else { self.score(c, r, true) },
            past: (1.5 * stood.saturating_sub(1) as f64).min(2.5),
            stood_from: r.stood_from,
            began: r.began,
        })
    }

    /// How many times likelier it is that they are in this one than in none, as a logarithm.
    fn score(&self, c: &Candidate, r: &Trace, is_late: bool) -> f64 {
        let (mode, in_traffic) = (c.way.mode, c.in_traffic());
        // Its place. A line may be drawn some metres beside its track; a road goes beside a railway for a while, but not for long exactly where that goes.
        let many = (r.seconds / 25.0).max(1.0);
        let (e, m) = (r.error / r.seconds.max(0.1) / many.sqrt(), r.right.abs());
        let bell = |s: f64| (-m * m / (2.0 * s * s)).exp() / (s * 2.5066);
        let under = |x: f64| erfc(-x / (e * 1.41421)) / 2.0;
        let is_boat = mode == Mode::Boat;
        let (near, wide) = if is_boat { (12.0_f64, 40.0_f64) } else { (2.5, 8.0) };
        let in_it = 0.75 * bell(near.hypot(e)) + 0.25 * bell(wide.hypot(e));
        let road =
            if is_boat { 0.0 } else { (under(60.0 - m) - under(6.0 - m) + under(60.0 + m) - under(6.0 + m)) / 108.0 };
        let elsewhere = (-r.along / 3000.0).exp() / 120.0;
        let mut out = ((in_it + 1e-9) / (road + elsewhere + 1e-9)).ln();
        // (in the street a car is where the bus is)
        if in_traffic {
            out = out.min(0.5);
        }
        out -= (1.5 * (r.wild - 2.5).max(0.0)).min(3.0);
        out -= ((r.turn - 8.0).max(0.0) / 10.0).powi(2);

        // Its times. (what it was held for on its way is seen, and the engine may know of it or not)
        // (between two stops far from each other it may go faster and slower than anybody thinks; but it leaves none before its time)
        let since = r.since.filter(|x| x.is_stop && r.late > x.late.min(0.0) - 20.0 - 0.15 * x.moving);
        out += (if is_late && UNHEARD.contains(&r.late) { odds(100.0, c) } else { -9.0 })
            .max(odds(r.late, c))
            .max(odds(r.late - r.held, c) - 0.3)
            .max(since.map_or(-9.0, |x| odds(x.late, c) - 0.3));
        out -= if in_traffic { r.uneven.min(2.0) } else { r.uneven };
        // (it goes as evenly as a train does by its times: on the road nobody does for long)
        if let Some(x) = r.since.filter(|_| !in_traffic) {
            out += 2.0 * ((4.0 + 0.3 * x.moving) / (10.0 + 0.12 * x.moving)).ln().max(0.0) * (-r.uneven).exp();
        }

        // (on the road they start and brake harder than a train can)
        out -=
            if start::is_too_hard(self.pull(r.began - 15.0), mode) { 3.0 } else { (10.0 * r.hard.max(0.0)).min(3.0) };

        // Its stops.
        if let Some(x) = self.stops.get(&c.id) {
            // (where they sit, each time the same: that is in it, and not behind it; few sit in the last metres)
            let mut sat: Vec<_> = x.stood.values().copied().collect();
            sat.sort_by(f64::total_cmp);
            let on = x.on.is_some_and(|on| x.stood.contains_key(&on));
            let many = sat.len() as f64
                - match (on, in_traffic) {
                    (false, _) => 0.0,
                    (true, true) => 0.7,
                    (true, false) => 0.4,
                };
            let mid = if sat.is_empty() { 0.0 } else { sat[(sat.len() - 1) / 2] };
            let beyond = mid.max(3.0 - mid) - c.length / 2.0;
            let each = if in_traffic {
                1.5 + (erfc((beyond - 1.0) / (x.rough / many.sqrt() + 1.5) / 1.41421) / 2.0 + 0.02).ln()
            } else if beyond < 50.0 {
                2.0
            } else {
                1.0
            };
            // (none yet: in the street that speaks against it as much as a stop can, as anybody may go behind it to the first one)
            let none = if in_traffic { -4.0 } else { 0.0 };
            let mut said = if sat.is_empty() { none } else { (many * each).max(-4.0) };
            said -= x.through.len() as f64
                * match mode {
                    Mode::Bus | Mode::OnDemand => 0.8,
                    Mode::Tram => 1.7,
                    _ => 2.5,
                };
            said -= if in_traffic { 0.0 } else { x.elsewhere.min(2.0) };
            out += said.clamp(-9.0, 4.0);
        }
        out + if !c.is_planned {
            0.0
        } else if r.late < DOUBTFUL * 2.0 {
            PLANNED
        } else if c.is_sure {
            0.0
        } else {
            PLANNED / 2.0
        }
    }
}

impl Trace {
    fn new(run: i64, mark: Mark, began: f64) -> Self {
        Self {
            run,
            mark,
            t: began - 1.0,
            began,
            metres: 0.0,
            fastest: 0.0,
            count: 0,
            fast_count: 0,
            goes: f64::NEG_INFINITY,
            recent: vec![],
            said: vec![],
            speeds: vec![],
            hard: 0.0,
            back: 0.0,
            right: 0.0,
            weight: 0.0,
            seconds: 0.0,
            error: 0.0,
            wild: 1.0,
            along: 0.0,
            turn: 0.0,
            late: 0.0,
            held: 0.0,
            since: None,
            uneven: 0.0,
            told: None,
            stand: None,
            slowest: None,
            off: None,
            stood_from: None,
        }
    }

    /// The engine may have heard that it is later: what was measured already is not added to that.
    fn heard(&mut self, way: &Way) {
        let s = way.metres(self.mark);
        let is_news = |(seq, arr): (i64, f64)| {
            way.pieces.iter().any(|p| p.seq == seq && p.times.is_some_and(|t| (t.1 - arr).abs() > 1.0))
        };
        if let Some(new) = s.filter(|_| self.told.is_some_and(is_news)).and_then(|s| late_at(way, s, self.t)) {
            let more = self.late - new;
            self.late -= more;
            self.held = (self.held - more).max(0.0);
            if let Some(x) = &mut self.since {
                x.late -= more;
            }
            if let Some(x) = &mut self.stand {
                x.late -= more;
            }
        }
        if let Some(p) = s.map(|s| way.piece(s)) {
            self.told = p.times.map(|t| (p.seq, t.1));
        }
    }

    /// One more fix on its way.
    fn step(&mut self, c: &Candidate, f: &Fix, h: Hit, by_speed: bool, seen: &mut Stops) {
        let t = f.t();
        let dt = (t - self.t).clamp(0.5, 30.0);
        let s0 = c.way.metres(self.mark).unwrap_or(h.s);
        self.recent.push((t, h.s, f.accuracy));
        self.recent.drain(..self.recent.len().saturating_sub(12));
        self.recent.retain(|a| t - a.0 < 40.0);
        // How fast: what the phone says, else by the places of the last seconds (as far as those go beyond what they may be off, and the phone does not say that it stands).
        let before = self.recent.iter().rev().find(|a| t - a.0 >= 8.0).copied();
        let gone = before.map(|a| (h.s - a.1).abs() / (t - a.0));
        let v = f.speed.unwrap_or(if by_speed { 0.0 } else { gone.unwrap_or(2.0) });
        let is_sure = f.speed.is_some() || before.is_some_and(|a| (h.s - a.1).abs() > 1.2 * (f.accuracy + a.2));
        let stands = v < if f.speed.is_none() { (f.accuracy / 12.0).max(1.0) } else { 0.7 };
        self.count += 1;
        self.metres += h.s - s0;
        self.back = (self.back - (h.s - s0)).max(0.0);
        self.fastest = self.fastest.max(v);
        if is_sure && v > if f.accuracy <= 25.0 { 2.8 } else { 3.0 } {
            self.goes = t;
            self.fast_count += 1;
        }
        self.brakes(c, f, t);
        self.t = t;
        self.mark = c.way.mark(h.s).unwrap_or(self.mark);
        self.heard(&c.way);

        // Beside it. (fixes that follow each other are off by the same: a minute of them says about as much as three)
        let sigma = 0.55 * f.accuracy + 1.0;
        let (keeps, w) = ((-dt / KEEPS_S).exp(), dt / (sigma * sigma));
        self.weight = self.weight * keeps + w;
        self.seconds = self.seconds * keeps + dt;
        self.error = self.error * keeps + dt * sigma;
        let (miss, most) = (h.right - self.right, 3.5 * sigma);
        self.right += w / self.weight * miss.clamp(-most, most);
        if self.count > 5 {
            self.wild += (dt / 40.0).min(0.3) * ((miss / sigma).powi(2).min(16.0) - self.wild);
        }
        if v > 3.0 {
            self.along += (h.s - s0).max(0.0);
        }
        if let Some(x) = turned(&h, f) {
            self.turn += (dt / 20.0).min(0.2) * (x - self.turn);
        }
        self.stops(c, h.s, v, stands, (f.speed.is_some() && dt <= 6.0, dt, sigma), seen);
    }

    /// (a speed that may be wrong by more than a train changes it in some seconds says nothing of that)
    fn brakes(&mut self, c: &Candidate, f: &Fix, t: f64) {
        let Some(v) = f.speed.filter(|_| f.accuracy < 25.0 && f.speed_accuracy.unwrap_or(0.0) < 2.0) else { return };
        // (one that is wrong all alone is none: of three that follow each other the middle one counts. In the street each counts: a car behind the tram is told from it by little else)
        self.said.push((t, v));
        self.said.drain(..self.said.len().saturating_sub(if c.in_traffic() { 1 } else { 3 }));
        let half = self.said.len() / 2;
        let mut speeds: Vec<_> = self.said.iter().map(|x| x.1).collect();
        speeds.sort_by(f64::total_cmp);
        let (at, mid) = (self.said[half].0, speeds[half]);
        self.speeds.retain(|x| at - x.0 < 7.0);
        self.speeds.push((at, mid));
        if let Some(a) = self.speeds.iter().find(|x| at - x.0 <= 6.0).filter(|x| at - x.0 >= 4.0) {
            self.hard = self.hard.max((mid - a.1).abs() / (at - a.0) - Motion::of(c.way.mode).hardest());
        }
    }

    /// Its stops. `is_watched`: the phone says a speed, and often.
    fn stops(
        &mut self,
        c: &Candidate,
        s: f64,
        v: f64,
        stands: bool,
        (is_watched, dt, sigma): (bool, f64, f64),
        seen: &mut Stops,
    ) {
        let (t, reach) = (self.t, c.reach());
        let nearest = |s: f64| {
            let near = |a: &Halt, b: &Halt| (a.at - s).abs().total_cmp(&(b.at - s).abs());
            c.way.halts().min_by(near).expect("its way has a piece")
        };
        let stop = nearest(s);
        let is_there = (stop.at - s).abs() < reach;
        seen.t = t;
        if stands {
            // (at a stop it is in time for as long as it may stand there)
            let late = late_at(&c.way, if is_there { stop.at } else { s }, t).unwrap_or(self.late);
            let a = self.stand.get_or_insert(Stand { from: t, s, count: 0.0, late });
            a.count += 1.0;
            a.s += (s - a.s) / a.count;
            self.late = late;
        } else {
            if let Some(a) = self.stand.take() {
                let at = nearest(a.s);
                self.stood(&a, t - a.from, at, (at.at - a.s).abs() < reach, sigma, seen);
            }
            // (near a stop nobody can tell: they may sit far ahead of its middle or behind it)
            if !is_there || self.since.is_none() && v > 3.0 {
                self.late = late_at(&c.way, s, t).unwrap_or(self.late);
            }
            if v > 3.0 {
                let since = self.since.get_or_insert(Since { late: self.late, moving: 0.0, is_stop: false });
                since.moving += dt;
                let odd = ((self.late - since.late).abs() - 8.0 - reach / 15.0).max(0.0) / (8.0 + 0.2 * since.moving);
                if !is_there {
                    self.uneven = (odd * odd / 2.0).min(5.0);
                }
            }
        }
        // (it goes through one it should stand at: seen all along there)
        if (stop.at - s).abs() < reach.max(60.0) {
            let x = self.slowest.filter(|x| x.seq == stop.seq).unwrap_or(Slowest { seq: stop.seq, v: 99.0, from: s });
            self.slowest = Some(Slowest { v: if is_watched { x.v.min(v) } else { 0.0 }, ..x });
        } else if let Some(x) = self.slowest.take() {
            let first = c.way.halts().next().map(|h| h.seq);
            let is_through = |at: &Halt| {
                !at.on_request
                    && x.from < at.at - 25.0
                    && s > at.at + 25.0
                    && x.v > if c.in_traffic() { 3.0 } else { 5.0 }
                    && !seen.stood.contains_key(&x.seq)
                    && Some(at.seq) != first
            };
            if c.way.halts().find(|h| h.seq == x.seq).as_ref().is_some_and(is_through) {
                seen.through.insert(x.seq);
            }
        }
    }

    /// It goes on, having stood for so long: at a stop, or elsewhere.
    fn stood(&mut self, a: &Stand, long: f64, at: Halt, is_stop: bool, sigma: f64, seen: &mut Stops) {
        if long < 5.0 {
            return;
        }
        if is_stop {
            if seen.stood.is_empty() && a.s - self.recent.first().map_or(a.s, |r| r.1) < 50.0 && self.metres < 150.0 {
                seen.on = Some(at.seq);
            }
            seen.stood.insert(at.seq, a.s - at.at);
            seen.rough += (sigma - seen.rough) / seen.stood.len() as f64;
            seen.through.remove(&at.seq);
        } else {
            if long >= 8.0 {
                seen.elsewhere += 1.0;
            }
            // (one is held on the open line now and then: how much later it has become there, nobody holds against it)
            self.held += (self.late - a.late).max(0.0);
        }
        self.since = is_stop.then_some(Since { late: self.late, moving: 0.0, is_stop: true });
        if is_stop && long > 15.0 {
            // (somebody may have changed to another one here, on the next track)
            self.stood_from = Some(a.from);
            (self.weight, self.seconds, self.error) = (self.weight * 0.15, self.seconds * 0.15, self.error * 0.15);
            self.along = 0.0;
        }
    }
}

/// Two that go the same way at the same time: parts of one train with a number each.
pub fn is_same(a: &Candidate, b: &Candidate, now: f64) -> bool {
    let (Some(s), Some(t)) = (a.way.timed(now), b.way.timed(now)) else { return false };
    let (p, q) = (a.way.piece(s + 1.0), b.way.piece(t + 1.0));
    a.way.mode == b.way.mode
        && (p.dep() - q.dep()).abs() < 30.0
        && (p.arr() - q.arr()).abs() < 30.0
        && dist_m(p.from, q.from) < 80.0
        && dist_m(p.to, q.to) < 80.0
}

/// How likely one is so late, against a vehicle nobody knows of that comes at any time (as a logarithm): most are nearly in time, some are late, few are early.
pub fn odds(late: f64, c: &Candidate) -> f64 {
    let t = |x: f64, s: f64| {
        let u = if x < 0.0 { 1.6 } else { 1.0 } * x / s;
        0.3675 / s / (1.0 + u * u / 3.0).powi(2)
    };
    let p = if c.is_planned && !c.is_sure {
        0.45 * t(late, 60.0) + 0.45 * t(late, 300.0) + if late > 0.0 { 0.2 / 1800.0 } else { 0.0 }
    } else if c.is_live || c.is_sure {
        0.75 * t(late - 5.0, 30.0) + 0.25 * t(late - 30.0, 150.0)
    } else {
        0.6 * t(late - 10.0, 60.0) + 0.4 * t(late - 60.0, 250.0)
    };
    (p * 1800.0).ln().max(-4.0)
}

/// How late it is at a place; at its last stop, too, where it may stay for ever.
fn late_at(way: &Way, s: f64, t: f64) -> Option<f64> {
    if let Some((from, _)) = way.when(s).filter(|w| w.1 == f64::INFINITY && w.0 > f64::NEG_INFINITY && t > w.0) {
        return Some((t - from - 60.0).max(0.0));
    }
    way.late(s, t)
}

/// Degrees between the way and where the phone goes, where it says so.
fn turned(h: &Hit, f: &Fix) -> Option<f64> {
    f.course.filter(|_| f.speed.unwrap_or(0.0) > 2.5).map(|course| turn(course, h.course))
}
