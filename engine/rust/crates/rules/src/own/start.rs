//! The first seconds of a ride: whoever stood at a stop where a vehicle is due, and goes off along its way faster than anybody walks, is in it. `detect` needs a minute of the way to tell one vehicle from the next with nothing else to go by; here the stop and the time say most of it.
//! It may be wrong all the same (somebody runs along the platform): until `detect` says so too the ride is on trial, and is given up at once where they stand or walk again (`Trial`).
use super::detect::{is_same, odds, Candidate, PLANNED};
use super::motion::Mode;
use super::Fix;
use crate::geo::{dist_m, turn, Place};
use std::ops::RangeInclusive;

/// Seconds of fixes that are kept, and how accurate they have to be (m).
const BACK_S: f64 = 60.0;
const GOOD: f64 = 65.0;
/// Slower than this they stand, and for so long they have to have stood (m/s, s).
pub const STANDS: f64 = 0.9;
const STANDS_S: f64 = 3.5;
const WAITED_S: f64 = 15.0;
/// Two speeds one after the other that nobody on foot has without a run-up, and how far they are by then (m).
const GOES_FIRST: f64 = 2.7;
const GOES_THEN: f64 = 3.3;
const GOES_M: f64 = 8.0;
/// No tram and no bus sets off harder than this for some seconds, as people stand in it (m/s²; real ones have been seen at 1.1).
const HARDEST: f64 = 1.45;
/// Without a speed: so many fixes, each further on at such a pace (m/s), and so far (m, or times the accuracy).
const ROUGH_COUNT: usize = 4;
const ROUGH_PACE: f64 = 3.5;
const ROUGH_M: f64 = 40.0;
const ROUGH_ACCURACY: f64 = 1.6;
/// So long before and after its time a vehicle may leave (s): the ride of their journey, and any other.
const DUE_PLANNED: RangeInclusive<f64> = -120.0..=600.0;
const DUE_OTHER: RangeInclusive<f64> = -60.0..=180.0;
/// So much has to speak for it, and more than for any other (`odds`).
const LEAST: f64 = 1.0;
const MARGIN: f64 = 2.0;
/// So far beyond a stop (m) one may have stood once more, at a light.
const BEYOND: f64 = 120.0;

/// They went off: since when, from where, and where they are now.
pub struct Go {
    pub since: f64,
    pub from: Place,
    pub now: Fix,
    rough: f64,
    /// They had come there on foot, and stood for a while.
    has_waited: bool,
}

#[derive(Clone)]
pub struct Start {
    /// With how fast they went by each of them (m/s). A phone at rest says no speed at all, and one below ground never does: only beside others that have one does that mean something.
    fixes: Vec<(Fix, Option<f64>)>,
    /// When they last went on foot for some seconds, and when faster than that.
    walked: f64,
    rode: f64,
    /// Since when they go on foot, and when that was seen last.
    pace: Option<(f64, f64)>,
    /// When the phone said a speed last (ms).
    speaks_at: f64,
    /// When they stood last.
    stood: f64,
    /// How hard they have set off since then (m/s²).
    pub pull: f64,
}

impl Default for Start {
    fn default() -> Self {
        let never = f64::NEG_INFINITY;
        Self { fixes: vec![], walked: never, rode: never, pace: None, speaks_at: never, stood: never, pull: 0.0 }
    }
}

impl Start {
    /// Some: they have just gone off.
    pub fn take(&mut self, f: &Fix) -> Option<Go> {
        if f.accuracy > GOOD || f.time <= self.fixes.last().map_or(0.0, |z| z.0.time) {
            return None;
        }
        if f.speed.is_some() {
            self.speaks_at = f.time;
        }
        let v = f.speed.or_else(|| self.pace_to(f));
        self.fixes.push((*f, v));
        let old = self.fixes.iter().take_while(|z| z.0.time < f.time - BACK_S * 1000.0).count();
        self.fixes.drain(..old);
        let t = f.t();
        if v.is_some_and(|v| v < STANDS) {
            (self.stood, self.pull) = (t, 0.0);
        } else if let Some(p) = pull(f, self.stood) {
            self.pull = self.pull.max(p);
        }
        let Some(v) = f.speed else { return self.by_places() };
        let go = self.by_speeds();
        if v > 0.7 && v < 2.3 {
            let since = self.pace.filter(|p| t - p.1 < 5.0).map_or(t, |p| p.0);
            self.pace = Some((since, t));
            if t - since >= 4.0 {
                self.walked = t;
            }
        } else {
            self.pace = None;
        }
        if v > 3.5 && t - self.stood > 15.0 {
            self.rode = t;
        }
        go
    }

    /// The fixes since they stood there: they begin a ride with where they sit in it.
    pub fn since(&self, t: f64) -> impl Iterator<Item = &Fix> {
        self.fixes.iter().map(|z| &z.0).filter(move |f| f.t() > t - 20.0)
    }

    /// By the places of the last seconds, where a fix says nothing itself.
    fn pace_to(&self, f: &Fix) -> Option<f64> {
        let (a, _) = self.fixes.iter().rev().find(|a| a.0.time <= f.time - 2500.0)?;
        if f.time - a.time >= 8000.0 {
            return None;
        }
        let d = dist_m(a.at, f.at);
        // (who has a speed as they go and none now rests, however the fixes wander)
        let wanders = if self.speaks_at > f.time - 600_000.0 { 0.8 } else { 0.3 };
        Some(if d < wanders * f.accuracy { 0.0 } else { d / (f.time - a.time) * 1000.0 })
    }

    fn by_speeds(&self) -> Option<Go> {
        let n = self.fixes.len();
        let z = &self.fixes.last()?.0;
        if n < 4 || z.speed? < GOES_THEN || self.fixes[n - 2].0.speed.unwrap_or(0.0) < GOES_FIRST {
            return None;
        }
        let k = self.fixes.iter().rposition(|f| f.1.unwrap_or(9.0) < STANDS)?;
        let last = &self.fixes[k].0;
        let since = last.t();
        if z.t() - since >= 15.0 {
            return None;
        }
        // (the newest first)
        let stood: Vec<_> =
            self.fixes[..=k].iter().rev().take_while(|f| f.1.unwrap_or(0.0) < STANDS).map(|f| f.0).collect();
        let long = since - stood.last()?.t();
        if long < STANDS_S {
            return None;
        }
        let of_late = stood.iter().take_while(|f| f.t() > since - 8.0).count();
        let from = mean(&stood[..of_late]);
        if dist_m(from, z.at) <= GOES_M.max(0.6 * z.accuracy) {
            return None;
        }
        let has_waited = self.walked > self.rode && long >= WAITED_S;
        Some(Go { since, from, now: *z, rough: last.accuracy, has_waited })
    }

    /// Below ground most phones say no speed, and one place may be a hundred metres off: only what goes on and on counts.
    fn by_places(&self) -> Option<Go> {
        let count = self.fixes.len();
        if count <= ROUGH_COUNT + 3 {
            return None;
        }
        (ROUGH_COUNT..=(count - 3).min(8)).find_map(|n| {
            let fix = |k: usize| self.fixes[k].0;
            let on: Vec<_> = (count - n..count).map(fix).collect();
            let t = on[0].t();
            let stood: Vec<_> = (0..count - n).map(fix).filter(|f| f.t() > t - 25.0).collect();
            let (a, b, z) = (stood.first()?, stood.last()?, on[n - 1]);
            if stood.len() < 3 || b.time - a.time <= 6000.0 || t - b.t() >= 12.0 {
                return None;
            }
            let (from, rough) = (mean(&stood), stood.iter().map(|f| f.accuracy).sum::<f64>() / stood.len() as f64);
            let far: Vec<_> = on.iter().map(|f| dist_m(from, f.at)).collect();
            let goes = stood.iter().all(|f| dist_m(from, f.at) < (0.8 * rough).max(12.0))
                && far[n - 1] > (ROUGH_ACCURACY * z.accuracy.max(rough)).max(ROUGH_M)
                && (1..n).all(|k| far[k] - far[k - 1] > 0.6 * ROUGH_PACE * (on[k].time - on[k - 1].time) / 1000.0)
                && far[n - 1] - far[0] > ROUGH_PACE * (z.time - on[0].time) / 1000.0;
            goes.then_some(Go { since: b.t(), from, now: z, rough, has_waited: false })
        })
    }
}

fn mean(all: &[Fix]) -> Place {
    let n = all.len().max(1) as f64;
    Place { lat: all.iter().map(|f| f.at.lat).sum::<f64>() / n, lon: all.iter().map(|f| f.at.lon).sum::<f64>() / n }
}

/// How hard they have set off by this fix (m/s²): by the speed that the phone says, some seconds after they stood.
pub fn pull(f: &Fix, stood: f64) -> Option<f64> {
    let v = f.speed.filter(|_| f.accuracy < 25.0 && f.speed_accuracy.unwrap_or(0.0) < 2.0)?;
    let dt = f.t() - stood;
    (4.0..7.0).contains(&dt).then_some((v - 0.5) / dt)
}

/// So a car sets off, and nothing of the street's that people stand in.
pub fn is_too_hard(pull: f64, mode: Mode) -> bool {
    mode.is_in_traffic() && pull > HARDEST
}

// Which one it is

/// The one that they went off with, and the run of its way: it was due at the stop where they stood, and goes where they go. None: none, or it may be another one as well.
/// `from`: the stop where they get on, on the ride of their journey.
pub fn which<'a>(go: &Go, all: &'a [Candidate], from: Option<i64>) -> Option<(&'a Candidate, usize)> {
    let mut some: Vec<_> = all
        .iter()
        .filter_map(|c| fits(go, c, from.filter(|_| c.is_planned)).map(|(run, odds)| (c, run, odds)))
        .collect();
    some.sort_by(|a, b| b.2.total_cmp(&a.2).then_with(|| a.0.id.cmp(&b.0.id)));
    let best = *some.first()?;
    // (theirs is it where another one is hardly likelier: it is only on trial, and the others are still looked at)
    if let Some(theirs) = some.iter().find(|x| x.0.is_planned) {
        if theirs.2 >= LEAST && best.2 - theirs.2 < MARGIN {
            return Some((theirs.0, theirs.1));
        }
    }
    // (two coupled ones are one until they part)
    let as_one = |x: &(&Candidate, usize, f64)| is_same(x.0, best.0, go.since);
    if best.2 < LEAST || !go.has_waited || !some[1..].iter().all(|x| best.2 - x.2 >= MARGIN || as_one(x)) {
        return None;
    }
    let same = some.iter().find(|x| x.0.is_planned && as_one(x)).unwrap_or(&best);
    Some((same.0, same.1))
}

fn fits(go: &Go, c: &Candidate, from: Option<i64>) -> Option<(usize, f64)> {
    let (reach, wide) = (c.length / 2.0 + 25.0 + go.rough, (1.5 * go.rough).max(30.0));
    let gone = dist_m(go.from, go.now.at);
    let due = if c.is_planned { DUE_PLANNED } else { DUE_OTHER };
    let mut best: Option<(usize, f64)> = None;
    for h in c.way.halts().filter(|h| from.is_none_or(|from| h.seq >= from)) {
        let Some((_, dep)) = c.way.when(h.at).filter(|w| w.1 < f64::INFINITY) else { continue };
        let late = go.since - dep;
        if !due.contains(&late) {
            continue;
        }
        // (where it turns round at a stop it goes on in the next run)
        for n in 0..c.way.run_count() {
            let (first, last) = c.way.bounds(n);
            if last <= h.at + 1.0 || first >= h.at + 1.0 {
                continue;
            }
            let beside = |p, range| c.way.project(p, n, range).filter(|x| x.right.abs() < wide);
            let Some(a) = beside(go.from, (h.at - reach, h.at + reach + BEYOND)) else { continue };
            let Some(b) = beside(go.now.at, (a.s, a.s + 2.0 * gone + 40.0)) else { continue };
            if b.s - a.s <= 0.75 * gone || go.now.course.is_some_and(|course| turn(course, b.course) >= 50.0) {
                continue;
            }
            // (the train on the next track goes at the same time: beside which one they stood and go now)
            let off = (a.right + b.right) / 2.0 / (3.0 + 0.4 * (go.rough + go.now.accuracy) / 2.0);
            let odds = odds(late, c) + if c.is_planned { PLANNED } else { 0.0 } - (off * off / 2.0).min(4.0);
            if best.is_none_or(|b| odds > b.1) {
                best = Some((n, odds));
            }
        }
    }
    best
}

// Whether it is so

/// A ride that nothing but its first metres speak for.
#[derive(Clone)]
pub struct Trial {
    from: Place,
    length: f64,
    fastest: f64,
    slow: Option<f64>,
    last: f64,
    mark: Fix,
    /// Nobody runs so fast, nor so far: a tram that halts at the first light is one.
    pub is_ride: bool,
    speaks: bool,
}

impl Trial {
    pub fn new(from: Place, now: &Fix, length: f64) -> Self {
        let speaks = now.speed.is_some();
        Self { from, length, fastest: 0.0, slow: None, last: now.time, mark: *now, is_ride: false, speaks }
    }

    /// false: they stand or walk again, and nobody has left with them.
    pub fn holds(&mut self, f: &Fix) -> bool {
        if f.accuracy > GOOD || f.time <= self.last {
            return true;
        }
        self.last = f.time;
        // (without a speed by the places, some seconds apart)
        let (t, dt, d) = (f.t(), f.t() - self.mark.t(), dist_m(self.mark.at, f.at));
        self.speaks |= f.speed.is_some();
        let by_places = || {
            let is_far = d > f.accuracy * if self.speaks { 1.5 } else { 0.5 };
            (dt >= 2.5).then_some(if is_far { d / dt } else { 0.0 })
        };
        let Some(v) = f.speed.or_else(by_places) else { return true };
        self.mark = *f;
        // (fixes that wander go as fast as a train)
        if f.speed.is_some() || !self.speaks {
            self.fastest = self.fastest.max(v);
        }
        self.slow = (v < 2.3).then(|| self.slow.unwrap_or(t));
        let far = (self.length / 2.0 + 40.0).max(80.0) + f.accuracy;
        self.is_ride |= self.fastest > 7.0 || dist_m(self.from, f.at) > far;
        self.is_ride || self.slow.is_none_or(|since| t - since < if f.accuracy > 25.0 { 8.0 } else { 2.0 })
    }
}
