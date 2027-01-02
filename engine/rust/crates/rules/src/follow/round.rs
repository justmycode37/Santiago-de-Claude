//! When the live times of a journey under way are asked for, how closely it is watched, when it is over, and what becomes of it after the app was ended.
use super::wire::{Back, Care, Now, Precision, Return};
use crate::geo::{dist_m, off_segment};
use crate::live::{self, Notice, POLL_S, STILL_S};
use crate::motion::Fix;
use crate::sessions::ticket;
use crate::tracking::follow::{Live, Memory, Track, View};
use crate::tracking::projection::Step as Line;

const SECOND: f64 = 1000.;
const WINDOW: f64 = live::WINDOW * SECOND;
/// It is over so long after they arrived.
const ARRIVED: f64 = 600. * SECOND;
/// So long without a network is said: in and out of tunnels it comes and goes.
const OFFLINE: f64 = 10. * SECOND;
/// Once it is back the live times are asked for at once, but not at every flicker.
const FLICKER: f64 = 5. * SECOND;
/// Before the live times matter a rough position is enough, and before that none is.
const AHEAD: f64 = 3600. * SECOND;
/// A ride counts as long while there is more than this left of it.
const RIDE: f64 = 180. * SECOND;
const RIDE_KM: f64 = 1.5;
/// The screen stays on from so long before the start until so long after the end.
const AWAKE: f64 = 300. * SECOND;
const ENDED: f64 = 120. * SECOND;
/// So far from all of the way they are somewhere else (m), by fixes so good (m) and so new, and so far apart.
const AWAY_M: f64 = 3000.;
const GOOD_M: f64 = 50.;
const NEW: f64 = 30. * SECOND;
const APART: f64 = 5. * SECOND;
/// Nobody is faster than this (m/s).
const FASTEST: f64 = 60.;

#[derive(Clone, Default)]
pub(super) struct Round {
    /// The question that is out, and when it was asked.
    out: Option<(u32, f64)>,
    /// The vehicles it was about.
    vehicles: Vec<String>,
    /// When the last one was asked, and the last one of which it is known what came.
    last: Option<f64>,
    asked: Option<f64>,
    /// From when on the next one is waited for. None: it is asked at once.
    since: Option<f64>,
    failed: bool,
    /// Since when there is no network. Or it is back, and nothing was asked since.
    gone: Option<f64>,
    back: bool,
    hidden: bool,
    arrived: Option<f64>,
    notice: Notice,
    /// They are on the journey, or the first fix that had them elsewhere.
    is_on: bool,
    away: Option<Fix>,
    elsewhere: bool,
    /// When the engine last had live times of all of it.
    pub(super) checked: Option<f64>,
}
impl Round {
    /// Another plan: it is asked for at once. What is known of the network stays.
    pub(super) fn anew(&mut self) {
        *self = Self { last: self.last, gone: self.gone, back: self.back, hidden: self.hidden, ..Self::default() };
    }
    pub(super) fn clock_moved(&mut self, by: f64) {
        let moments =
            [&mut self.last, &mut self.asked, &mut self.since, &mut self.gone, &mut self.arrived, &mut self.checked];
        for t in moments.into_iter().flatten() {
            *t += by;
        }
        if let Some(out) = &mut self.out {
            out.1 += by;
        }
    }
    /// Only the answer to the question that is out counts, and only for the vehicles it was about. When that was asked.
    pub(super) fn heard(&mut self, id: u32, ok: bool, vehicles: Option<Vec<String>>) -> Option<f64> {
        if vehicles.is_some_and(|v| v != self.vehicles) {
            return None;
        }
        let (_, at) = self.out.take_if(|o| o.0 == id)?;
        // (by when it was asked for: the phone may have slept until the answer came, and then it asks again at once)
        (self.asked, self.since, self.failed) = (Some(at), Some(at), !ok);
        self.back &= !ok;
        Some(at)
    }

    /// A single fix may be wrong: only two that agree, some seconds apart, say that they are somewhere else. One on the way says that they are on it.
    /// - `once`: nobody waits for a second one
    pub(super) fn check(&mut self, fixes: &[Fix], device: f64, lines: &[Line], once: bool) {
        for f in fixes.iter().filter(|f| (0. ..=GOOD_M).contains(&f.acc) && (f.t - device).abs() <= NEW) {
            if self.is_on || self.elsewhere {
                return;
            }
            if !is_away(f, lines) {
                self.is_on = true;
                return;
            }
            let Some(first) = self.away.filter(|_| !once) else {
                (self.away, self.elsewhere) = (Some(*f), once);
                continue;
            };
            let t = f.t - first.t;
            if t >= APART {
                // (they may be on the move there)
                self.elsewhere = dist_m(f.ll, first.ll) <= first.acc + f.acc + FASTEST * t / SECOND;
                self.away = Some(*f);
            }
        }
    }

    /// What is asked for now, and how it is watched from here on.
    pub(super) fn goes_on(
        &mut self,
        q: &Now,
        steps: &[Live],
        lines: &[Line],
        view: &View,
        m: &Memory,
    ) -> (Care, Option<u32>) {
        let now = q.now;
        match (q.online, self.gone) {
            (false, None) => (self.gone, self.back) = (Some(now), false),
            (true, Some(_)) => (self.gone, self.back) = (None, true),
            _ => {}
        }
        if std::mem::replace(&mut self.hidden, q.hidden) && !q.hidden {
            self.since = None;
        }
        self.arrived = m.permanent.then(|| self.arrived.unwrap_or(now));
        let vehicles = || steps.iter().flat_map(|s| &s.legs).map(|l| &l.key);
        if !vehicles().eq(&self.vehicles) {
            (self.vehicles, self.out, self.since) = (vehicles().cloned().collect(), None, None);
        }
        let trip = Journey::of(q, steps);
        let hear = if self.is_due(q, &trip) { self.ask(now, trip.is_due(self, q, view)) } else { None };
        // (while it is asked for the app waits with saying so, but what it says stays until the answer has come)
        self.notice = trip.poll(self, q, view).schedule().notice;
        let mut care =
            Care { notice: self.notice, elsewhere: self.elsewhere, checked: self.checked, ..Care::default() };
        if q.browsing {
            return (care, hear);
        }
        // (before it was asked for until then the clock alone does not end it: the train may have become later while the app was closed or asleep)
        let is_long_over = trip
            .end
            .map(|t| t + WINDOW)
            .is_some_and(|by| now > by && self.asked.is_some_and(|t| t > by - 2. * f64::from(POLL_S) * SECOND));
        care.over = is_long_over || self.arrived.is_some_and(|t| now - t > ARRIVED);
        let watch = Watch { now, trip: &trip, steps, lines, view, track: m.track };
        care.awake = watch.awake(q.low_power);
        care.precision = match watch.precision(q.hidden) {
            _ if m.permanent || is_long_over => Precision::Off,
            // (rough ones say nothing of the way, but keep the app running: the timetable does the rest)
            p if q.rough && p != Precision::Off => Precision::Coarse,
            p => p,
        };
        (care, hear)
    }
    fn is_due(&self, q: &Now, trip: &Journey) -> bool {
        if self.out.is_some() || q.browsing && !q.seen {
            return false;
        }
        let wait = |t: f64| {
            let poll = live::Poll { failed: self.failed, low_power: q.low_power, ..trip.times(q, t) };
            poll.schedule().delay_s * SECOND
        };
        self.since.is_none_or(|t| q.now >= t + wait(t)) || self.back && self.last.is_none_or(|t| q.now - t >= FLICKER)
    }
    /// The number of the question.
    fn ask(&mut self, now: f64, is_due: bool) -> Option<u32> {
        (self.last, self.back) = (Some(now), false);
        if !is_due {
            (self.asked, self.since, self.failed) = (Some(now), Some(now), false);
            return None;
        }
        let id = ticket();
        self.out = Some((id, now));
        Some(id)
    }
}

/// Its rides, leg by leg, as their live times are asked for (in seconds).
pub(crate) fn rides_asked(steps: &[Live]) -> Vec<live::Leg> {
    let legs = steps.iter().enumerate().flat_map(|(step, s)| {
        s.legs.iter().map(move |l| {
            let end = l.end.or(s.t1).unwrap_or_default() / SECOND;
            // (a train that goes on with them under another number has the end of that)
            let on = steps[step + 1..].iter().take_while(|s| s.through).last().unwrap_or(s);
            let at = l.heard.map(|t| t / SECOND);
            let ride_end = on.t1.map(|t| t / SECOND);
            live::Leg { end, at, ride_end, live: l.live, planned_live: l.planned_live }
        })
    });
    legs.collect()
}
/// The journey as its live times are asked for. (Those rules go by seconds.)
struct Journey {
    start: Option<f64>,
    end: Option<f64>,
    legs: Vec<live::Leg>,
}
impl Journey {
    fn of(q: &Now, steps: &[Live]) -> Self {
        let start = steps.iter().find_map(|s| s.t0).map(|a| a.min(q.planned.unwrap_or(a))).or(q.planned);
        let end = q.end.or_else(|| steps.iter().rev().find_map(|s| s.t1));
        Self { start, end, legs: rides_asked(steps) }
    }
    fn times(&self, q: &Now, now: f64) -> live::Poll {
        let start = self.start.unwrap_or(now);
        live::Poll {
            now: now / SECOND,
            start: start / SECOND,
            end: self.end.unwrap_or(start) / SECOND,
            followed: !q.browsing,
            ..live::Poll::default()
        }
    }
    fn poll(&self, r: &Round, q: &Now, view: &View) -> live::Poll {
        live::Poll {
            legs: self.legs.clone(),
            offline: r.gone.is_some_and(|t| q.now - t >= OFFLINE),
            asking: r.notice == Notice::None && r.out.is_some(),
            arrived: view.arrived,
            timetable_only: q.timetable_only,
            ..self.times(q, q.now)
        }
    }
    fn is_due(&self, r: &Round, q: &Now, view: &View) -> bool {
        !self.poll(r, q, view).schedule().due.is_empty()
    }
}

struct Watch<'a> {
    now: f64,
    trip: &'a Journey,
    steps: &'a [Live],
    lines: &'a [Line],
    view: &'a View,
    track: Option<Track>,
}
impl Watch<'_> {
    fn precision(&self, hidden: bool) -> Precision {
        let unseen = if hidden { Precision::Coarse } else { Precision::Off };
        // (it is kept running until it has been asked for once more)
        if self.trip.end.is_some_and(|t| self.now > t + WINDOW) {
            return unseen;
        }
        if !self.view.live {
            let soon = self.trip.start.is_some_and(|t| t - self.now <= AHEAD);
            return if !soon {
                Precision::Off
            } else if hidden {
                unseen
            } else {
                Precision::Precise
            };
        }
        if hidden && self.view.gps && self.has_long_to_ride() {
            Precision::Ride
        } else {
            Precision::Precise
        }
    }
    /// On board, with a while to go before they get off.
    fn has_long_to_ride(&self) -> bool {
        let Some(s) = self.track.map(|t| t.snap).filter(|_| self.view.boarded) else { return false };
        self.steps[s.i].t1.is_some_and(|t| t - self.now > RIDE) && self.lines[s.i].length() - s.km_in > RIDE_KM
    }
    /// While they walk, wait, change and are soon to get off. On a ride with a while to go the phone locks as it always does: it is in a pocket or on the
    /// table, and the alarm for their stop comes there too.
    fn awake(&self, low_power: bool) -> bool {
        let is_time = self.trip.start.is_some_and(|t| self.now >= t - AWAKE)
            && self.trip.end.is_some_and(|t| self.now <= t + ENDED);
        if !is_time || !self.view.live || self.view.arrived || low_power && self.waits() {
            return false;
        }
        if self.view.usable && self.track.is_some() {
            return !self.has_long_to_ride();
        }
        let ride = self.view.clock.filter(|c| self.lines[c.i].ride()).and_then(|c| self.steps[c.i].t1);
        ride.is_none_or(|t| t - self.now <= RIDE)
    }
    /// They have yet to set off, or stand where they board next.
    fn waits(&self) -> bool {
        let left = |i: usize, km: f64| self.lines[i].length() - km;
        if let Some(t) = self.track.filter(|_| self.view.gps) {
            let (i, km) = (t.snap.i, t.snap.km_in);
            if self.lines[i].ride() {
                return t.missed.is_none() && !self.view.boarded;
            }
            return self.trip.start.is_some_and(|t| self.now < t) && self.lines[i].start + km <= 0.05
                || self.steps[i].next.is_some() && left(i, km) < 0.03;
        }
        let Some(c) = self.view.clock else { return true };
        if self.lines[c.i].ride() {
            return self.steps[c.i].t1.is_some_and(|t| self.now >= t);
        }
        self.steps[c.i].next.is_some() && left(c.i, c.km_in) < 0.001
    }
}

fn is_away(f: &Fix, lines: &[Line]) -> bool {
    let place = |p: &[f64; 3]| crate::geo::Place { lat: p[0], lon: p[1] };
    let mut all = lines.iter().flat_map(|l| l.points.windows(2)).peekable();
    all.peek().is_some()
        && all.all(|p| {
            let (a, b) = (place(&p[0]), place(&p[1]));
            off_segment(f.ll, a, b).map_or_else(|| dist_m(f.ll, a), |o| o.d) > AWAY_M
        })
}

/// Under way still, it goes on by itself. One that should be over is heard first: the train may have become later while the app was closed.
/// An app that cannot ask goes on with it as long as that would go on.
pub(super) fn back(b: &Back) -> Return {
    let Some(end) = b.end else {
        let is_old = b.since.is_some_and(|t| b.now > t + f64::from(STILL_S) * SECOND);
        return if is_old { Return::Over } else { Return::Go };
    };
    if !b.asks {
        return if b.now > end + WINDOW { Return::Over } else { Return::Go };
    }
    if b.now >= end {
        let is_old = b.now > end + f64::from(STILL_S) * SECOND;
        return if b.partial || b.heard || is_old { Return::Over } else { Return::Hear };
    }
    if b.wanted || !(b.partial || b.heard || b.elsewhere || b.busy) {
        Return::Go
    } else {
        Return::Offer
    }
}
