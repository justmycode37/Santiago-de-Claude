//! Knows which vehicle someone is in and where that is: it looks at the vehicles around while they move (`detect`), and goes with the one they are in from then on (`ride`), until they have left it.
//! All of it on the device: the vehicles are those that the map has anyway, and nobody is told where the phone is.
use super::detect::{Candidate, Detect, DOUBTFUL, STAYS as SCORE_STAYS, WALKS, WALKS_S, WALKS_UNSURE_S};
use super::hop::{Hop, Near, Plan};
use super::ride::{self, At, Entry, Now, Out, Ride};
use super::start::{is_too_hard, which, Go, Start, Trial};
use super::times::Time;
use super::way::{Mark, Way, ANYWHERE};
use super::Fix;
use crate::geo::{dist_m, off_segment, offset, xy, Place};
use serde::Serialize;
use std::collections::BTreeMap;
use std::sync::Arc;

/// So long without a signal (s) it is as late as it was.
const SURE_S: f64 = 900.0;
const RIVAL_S: f64 = 16.0;
const UNLIKELY_S: f64 = 40.0;
const UNLIKELY_YOUNG_S: f64 = 20.0;
/// So near a vehicle has to be to be looked at (m), and how often is looked (s): while none is known, and in case it is another one.
const NEAR_M: f64 = 4000.0;
const LOOKS_S: f64 = 1.0;
const YOUNG_S: f64 = 90.0;
const CHECKS_S: f64 = 4.0;
/// Who stands at a stop so long after it should have gone is not in it any more (s): on the ride of their journey before they are there, and else.
const STAYS_PLANNED_S: f64 = 600.0;
const STAYS_LONG_S: f64 = 180.0;
const STAYS_S: f64 = 75.0;
/// So long after it came to the stop where they want to get off they have (s).
const GETS_OFF_S: f64 = 60.0;
/// …and in a train that may stand at a signal before it.
const GETS_OFF_UNSURE_S: f64 = 600.0;
/// For so long, and within so far of the place, they are not put back into the one they got out of: at the stop where they wanted to get off, and anywhere else.
const STAYS_OUT_S: f64 = 900.0;
const STAYS_OUT_EXIT_M: f64 = 800.0;
const STAYS_OUT_M: f64 = 300.0;
/// So many steps (the vehicle stands there by the fixes; else only its times have it there), since so long after it came (s).
const STEPS_SEEN: f64 = 10.0;
/// The train may be held at a signal before the stop, and they walk to the door meanwhile.
const STEPS_UNSURE: f64 = 30.0;
const STEPS_BLIND: f64 = 18.0;
const DOORS_S: f64 = 5.0;
/// …and so few where they go up or down by so many metres as well: on the stairs, an escalator or in a lift.
const STEPS_CLIMBING: f64 = 5.0;
const CLIMBS_M: f64 = 2.5;
/// So many steps a second somebody makes who walks slowly.
const PACE_HZ: f64 = 1.5;

#[derive(Clone)]
struct Known {
    way: Arc<Way>,
    length: f64,
    is_live: bool,
    t: f64,
    /// The hop it was told with last: most answers tell the same again.
    told: Option<Hop>,
}

/// The one they got out of last, when and where: while they are about there they are not in it again, though it may go past them.
#[derive(Clone)]
struct GotOut {
    id: String,
    t: f64,
    at: Place,
    is_exit: bool,
    late: f64,
}

/// They have got off where they wanted to: the one moment from which on they walk.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct GotOff {
    /// Which vehicle, which stop of it, and when.
    pub id: String,
    pub seq: i64,
    pub t: f64,
    /// Where they sat, on its track as it stands there, and to how many metres along the platform that is known.
    pub at: Option<Place>,
    pub sigma: f64,
}

/// They have got off the ride of their journey on foot at a stop where they were not to: which vehicle, and when.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct GotOffEarly {
    pub id: String,
    pub t: f64,
}

#[derive(Clone, Copy)]
struct Steps {
    t: f64,
    n: f64,
    up: Option<f64>,
}

/// How the map has things as a fix comes.
#[derive(Default)]
pub struct Drawn {
    /// The app says how the map has a vehicle once it is clear which one it is: that is kept in `pending`.
    pub probe: bool,
    pub pending: std::cell::RefCell<Option<Pending>>,
    /// How far along its hop the map has a vehicle now: the number of the stop it goes to, and the share of the way.
    pub shown: BTreeMap<String, (i64, f64)>,
    /// Where the map has them now.
    pub dot: Option<Place>,
    /// Of a recording: where the middle of the one they are in halts (`Ride::told`).
    pub stands: Option<Vec<super::wire::Stand>>,
}

/// A map can supply the entry animation only after the candidate
/// is known. Replay that short prefix with this evidence, without rescoring.
pub struct Pending {
    ride: Ride,
    fixes: Vec<Fix>,
    run: usize,
    near: f64,
    dot: Option<Place>,
}

#[derive(Clone)]
pub struct Tracker {
    pub ride: Option<Ride>,
    /// Why they are not in the last one any more.
    pub out: Option<Out>,
    pub plan: Option<Plan>,
    /// Where they get off the one their journey was with until now: once they are there, the next one is the journey's.
    before: Option<(String, i64)>,
    got_out: Option<GotOut>,
    pub got_off: Option<GotOff>,
    /// Until they are in one again, or their journey is another one.
    pub got_off_early: Option<GotOffEarly>,
    detect: Detect,
    start: Start,
    pub trial: Option<Trial>,
    /// When they got in.
    began: f64,
    ways: BTreeMap<String, Known>,
    /// The vehicles of the last answer while they sit still: their ways are made once they move, and most answers come to somebody who does not.
    waiting: Option<(Vec<Near>, f64)>,
    looked_at: f64,
    /// Where the last fix was, however rough.
    here: Option<Fix>,
    /// Since when it is likelier that they are in none at all.
    unlikely: Option<f64>,
    /// Another one that they are rather in, and since when: one that goes beside theirs for a while is not taken for it.
    pub rival: Option<(String, f64)>,
    /// It is their journey's, and much later than anybody has said, and nothing is known of the others that run there: it may be the next one of the line.
    pub is_doubtful: bool,
    /// When the vehicles around were told of last.
    known_at: f64,
    /// The steps the phone has counted, as it told of them last: how many in all, and up to when. Somebody may go through the standing train to its door; on and on goes who has left it.
    steps: Vec<Steps>,
    /// The steps counted in the station as it began to speak while their train may be at a signal (`walks`): since when that stands.
    inside: Option<(f64, u32)>,
}

impl Default for Tracker {
    fn default() -> Self {
        Self {
            ride: None,
            out: None,
            plan: None,
            before: None,
            got_out: None,
            got_off: None,
            got_off_early: None,
            detect: Detect::default(),
            start: Start::default(),
            trial: None,
            began: f64::NEG_INFINITY,
            ways: BTreeMap::new(),
            waiting: None,
            looked_at: f64::NEG_INFINITY,
            here: None,
            unlikely: None,
            rival: None,
            is_doubtful: false,
            known_at: f64::NEG_INFINITY,
            steps: vec![],
            inside: None,
        }
    }
}

impl Tracker {
    /// Whether the app is to tell of this vehicle: theirs, or while it looks for theirs one that is near. `record`: also what is not needed now, for a ride that is written down.
    pub fn looks_at(&self, id: &str, from: Place, to: Place, record: bool) -> bool {
        if self.ride.as_ref().is_some_and(|r| r.id == id) {
            return true;
        }
        if !record && !self.is_looking() {
            return false;
        }
        self.here.is_none_or(|f| near(from, to, f.at, NEAR_M * 1.5 + f.accuracy))
    }

    /// A fresh fix has them clearly elsewhere: where they are goes before where the vehicle has them.
    pub fn elsewhere(&self, p: Place, now: f64) -> bool {
        self.here.is_some_and(|f| now - f.t() < 15. && dist_m(p, f.at) > 150_f64.max(3. * f.accuracy))
    }

    /// The ride that has just been found once more, now with what the map says of its vehicle (`Pending`).
    pub fn attach(&mut self, p: Pending, shown: Option<&super::wire::Shown>, stands: Option<Vec<super::wire::Stand>>) {
        let mut r = p.ride;
        if self.ride.as_ref().is_none_or(|old| old.id != r.id) {
            return;
        }
        let body = shown.filter(|s| s.id == r.id).and_then(|s| r.way.metres(Mark { seq: s.seq, share: s.share }));
        let entry = p.dot.and_then(|dot| entry(&r.way, p.run, dot, body, p.near));
        r = r.shown(body, entry);
        r.told = stands;
        for f in p.fixes {
            r.take(&f);
        }
        self.ride = Some(r);
    }

    fn is_planned(&self, id: &str) -> bool {
        self.plan.as_ref().is_some_and(|p| p.id == id)
    }

    /// The train they are in is to go on as the one of their journey, with them in it.
    fn goes_on(&self) -> bool {
        let (Some(ride), Some(p)) = (&self.ride, &self.plan) else { return false };
        p.follows.as_ref() == Some(&ride.id) && p.id != ride.id
    }

    /// The stop where they want to get off the one they are in.
    fn exit(&self) -> Option<i64> {
        let id = &self.ride.as_ref()?.id;
        if self.goes_on() {
            return None;
        }
        if self.is_planned(id) {
            return self.plan.as_ref()?.to;
        }
        self.before.as_ref().filter(|b| b.0 == *id).map(|b| b.1)
    }

    /// They are in one, or move as if they were in one that may be far from where the engine has it.
    pub fn is_going(&self, now: f64) -> bool {
        self.ride.is_some() || self.detect.is_fast(now)
    }

    /// Its times are to be said: they are in it as far as anybody can tell, and it has been seen of late.
    pub fn is_sure(&self, now: f64) -> bool {
        let Some(ride) = &self.ride else { return false };
        // (the train of their journey may be held at a stop, and nobody has said so yet: before they are where they get off they wait in it)
        let is_before = |seq: i64| self.exit().is_none_or(|exit| seq < exit);
        let may_wait = self.is_planned(&ride.id) && ride.waits().is_some_and(|w| is_before(w.seq));
        !self.is_doubtful
            && self.trial.is_none()
            && ride.is_certain(now, may_wait)
            && self.unlikely.is_none()
            && self.rival.is_none()
            && now - ride.fixed_at < SURE_S
    }

    /// When it is at its next stops, as far as that is sure: what is not stays as the engine has it. Where they want to get off is the last one, as nobody knows out of sight whether they did.
    pub fn times(&mut self, now: f64) -> Vec<Time> {
        self.forget_old(now);
        if !self.is_sure(now) {
            return vec![];
        }
        // (out of sight no frame moves it on)
        self.show(now);
        let mut all = self.ride.as_ref().map_or(vec![], |r| r.times(now));
        if let Some(exit) = self.exit() {
            all.retain(|t| t.seq <= exit);
        }
        all
    }

    /// The vehicle leads, and not the ways of a station: it goes. Where it stands at a stop, or has come out of sight to the one where they get off, they may walk about there.
    pub fn is_under_way(&self, now: f64) -> bool {
        let Some(ride) = self.ride.as_ref().filter(|r| r.waits().is_none() && !r.is_aside()) else { return false };
        let exit = self.exit().filter(|_| !ride.is_seen(now));
        exit.and_then(|exit| ride.way.halts().find(|h| h.seq == exit)).is_none_or(|to| ride.middle() < to.at - 60.0)
    }

    /// They walk on the ways of a station: then they are out of it. false: they cannot be, it goes with them.
    /// `steps`: what the phone has counted there; none: it does not say. `is_proven`: it is known that they walk.
    pub fn walks(&mut self, now: f64, steps: Option<u32>, is_proven: bool) -> bool {
        // (nor while nobody but its first metres says that they are in it: the station still has the walk from before)
        if self.trial.is_some() || self.is_under_way(now) {
            return false;
        }
        // (it may be held at a signal: a place on the station's ways is no walk there, only their steps are)
        let held = self
            .ride
            .as_ref()
            .filter(|r| !is_proven && r.is_unsure() && (r.is_at().is_none() || r.is_held(now)))
            .and_then(|r| r.waits());
        if let Some(w) = held {
            let Some(steps) = steps else { return false };
            let (_, from) = *self.inside.insert(self.inside.filter(|i| i.0 == w.since).unwrap_or((w.since, steps)));
            if f64::from(steps) - f64::from(from) < STEPS_UNSURE {
                return false;
            }
        }
        self.inside = None;
        self.leave(now, Out::OnFoot);
        true
    }

    /// The vehicles around are to be told of: it is not clear which one they are in, or it is none that their journey tells of.
    pub fn is_looking(&self) -> bool {
        let Some(ride) = &self.ride else { return true };
        self.is_doubtful || !self.is_planned(&ride.id) || self.trial.is_some() || self.is_young()
    }
    /// They have just got in: that it is another one, on the next track, is still looked at closely.
    fn is_young(&self) -> bool {
        self.ride.is_some() && self.looked_at - self.began < YOUNG_S
    }

    /// The vehicles around, with each answer.
    pub fn know(&mut self, all: Vec<Near>, now: f64) {
        self.known_at = now;
        self.waiting = None;
        if self.ride.is_none() && !self.detect.is_moving() {
            self.waiting = Some((all, now));
        } else {
            self.learn(all, now);
        }
    }

    fn learn(&mut self, all: Vec<Near>, now: f64) {
        let here = self.detect.fixes.last().map(|f| f.at);
        for v in all {
            if let Some(ride) = self.ride.as_mut().filter(|r| r.id == v.id) {
                ride.take_hops(&[v.hop]);
                continue;
            }
            // (without a place nobody is near)
            if self.is_planned(&v.id) || !here.is_some_and(|here| is_near(&v.hop, here)) {
                continue;
            }
            let new = || Known { way: Way::new(v.hop.mode).into(), length: 0.0, is_live: true, t: now, told: None };
            let known = self.ways.entry(v.id).or_insert_with(new);
            (known.length, known.is_live, known.t) = (v.length, v.is_live, now);
            if known.told.as_ref() == Some(&v.hop) {
                continue;
            }
            let way = Arc::make_mut(&mut known.way);
            way.take(std::slice::from_ref(&v.hop));
            if let Some(s) = way.timed(now) {
                way.forget(s);
            }
            known.told = Some(v.hop);
        }
        self.ways.retain(|_, w| now - w.t < 300.0);
    }

    /// Those that waited until they move.
    fn learn_waiting(&mut self, t: f64) {
        if let Some((all, at)) = self.waiting.take() {
            self.learn(all, at.max(t.min(at + 60.0)));
        }
    }

    /// The ride of a followed journey, or none. It is told again whenever its times or its way are others.
    pub fn plan(&mut self, plan: Option<Plan>) {
        let new = plan.as_ref().map(|p| p.id.as_str());
        if let Some(old) = self.plan.as_ref().filter(|old| Some(old.id.as_str()) != new) {
            // (one that was planned is one like the others from now on)
            if let Some(w) = self.ways.get_mut(&old.id) {
                w.t = self.detect.fixes.last().map_or(0.0, Fix::t);
            }
            if let Some(to) = old.to {
                self.before = Some((old.id.clone(), to));
            }
        }
        self.got_off_early = self.got_off_early.take().filter(|g| Some(g.id.as_str()) == new);
        self.plan = plan;
        let Some(p) = &self.plan else {
            // (nobody follows a journey any more: the next one, or the same again, begins anew)
            self.got_off = None;
            return;
        };
        if let Some(ride) = self.ride.as_mut().filter(|r| r.id == p.id) {
            ride.take_hops(&p.hops);
            return;
        }
        let mut way = Way::new(p.mode());
        way.take(&p.hops);
        if way.is_empty() {
            self.ways.remove(&p.id);
        } else {
            let known = Known { way: way.into(), length: p.length, is_live: p.is_live, t: f64::INFINITY, told: None };
            self.ways.insert(p.id.clone(), known);
        }
        self.hand_over();
    }

    /// The same train under another number: they sit where they sat. Only where the one becomes the other, however early the next one is told of: before that its way is elsewhere.
    fn hand_over(&mut self) -> bool {
        let (true, Some(old), Some(p)) = (self.goes_on(), &self.ride, &self.plan) else { return false };
        if let Some((_, to)) = self.before.as_ref().filter(|b| b.0 == old.id) {
            let is_far = |at: f64| old.middle() <= at - 60.0;
            let waits = old.waits().is_some_and(|w| w.seq == *to);
            if !waits && old.way.halts().find(|h| h.seq == *to).is_some_and(|h| is_far(h.at)) {
                return false;
            }
        }
        let (Some(next), Some(f)) = (self.ways.get(&p.id), self.detect.fixes.last()) else { return false };
        let here = old.way.point(old.middle() + old.seat);
        let Some(hit) = here.and_then(|here| next.way.project(here, 0, ANYWHERE)) else { return false };
        let (length, seat) = (old.length, old.seat);
        let ride = Ride::new(&p.id, (*next.way).clone(), length, 0, f, hit.s);
        self.detect.last = Some((p.id.clone(), f.t()));
        self.ways.remove(&ride.id);
        self.ride = Some(ride.seated(seat).shown(Some(hit.s - seat), None));
        true
    }

    fn candidate(&self, id: &str, way: Arc<Way>, length: f64, is_live: bool) -> Candidate {
        let plan = self.plan.as_ref().filter(|p| p.id == id);
        Candidate {
            id: id.into(),
            way,
            length,
            is_live,
            is_planned: plan.is_some(),
            is_sure: plan.is_some_and(|p| p.is_sure),
        }
    }
    fn candidates(&self) -> Vec<Candidate> {
        self.ways.iter().map(|(id, w)| self.candidate(id, w.way.clone(), w.length, w.is_live)).collect()
    }

    pub fn take(&mut self, fix: &Fix, map: &Drawn) {
        // (a phone that was off for hours: nothing is worked out for all that time)
        self.forget_old(fix.t());
        self.detect.take(fix);
        let go = self.start.take(fix);
        self.here = Some(*fix);
        let t = fix.t();
        if self.detect.is_moving() {
            self.learn_waiting(t);
        }
        if self.ride.is_some() {
            self.go_along(fix);
        } else if go.is_some_and(|go| self.begin(&go, t, map)) {
            return;
        }
        let often = self.ride.is_none() || self.trial.is_some() || self.is_young();
        if t - self.looked_at >= if often { LOOKS_S } else { CHECKS_S } {
            self.looked_at = t;
            self.look(fix, map);
        }
    }

    /// A fix in the one they are in, and whether they still are.
    fn go_along(&mut self, fix: &Fix) {
        if self.hand_over() {
            return;
        }
        let (t, exit) = (fix.t(), self.exit());
        let is_theirs = self.goes_on() || self.ride.as_ref().is_some_and(|r| self.is_planned(&r.id));
        let Some(ride) = &mut self.ride else { return };
        // (before they come to where they get off)
        let is_there = |to: i64| {
            let mut halts = ride.way.halts();
            ride.waits().is_some_and(|w| w.seq == to)
                || halts.find(|h| h.seq == to).is_some_and(|h| ride.middle() > h.at - 60.0)
        };
        ride.needs_proof = is_theirs && !exit.is_some_and(is_there);
        ride.take(fix);
        // (where they want to get off they do; on the ride of their journey, before they are there, they rather are in it all the same)
        let there = ride.waits().filter(|w| Some(w.seq) == exit);
        let stays = if there.is_some() {
            STAYS_S
        } else if is_theirs {
            STAYS_PLANNED_S
        } else if ride.waits_long() {
            STAYS_LONG_S
        } else {
            STAYS_S
        };
        let held = ride.is_held(t) || ride.is_guess();
        let walks = if held { WALKS_UNSURE_S } else { WALKS_S };
        let at = ride.is_at().filter(|w| Some(w.seq) == exit);
        let is_over = ride.is_over(t, stays, there.is_some())
            || at.is_some_and(|w| {
                if held {
                    return t - w.since > GETS_OFF_UNSURE_S;
                }
                let expected = if ride.is_unsure() { ride.expected().unwrap_or_default() } else { 0.0 };
                t - w.since.max(expected) > GETS_OFF_S
            });
        let elsewhere =
            ride.waits().filter(|w| self.trial.is_none() && (Some(w.seq) != exit || ride.is_at().is_none()));
        let (out, mode) = (ride.out, ride.way.mode);
        if let Some(why) = out.or(is_over.then_some(Out::Overdue)) {
            self.leave(t, why);
        } else if at.is_some_and(|w| self.detect.is_walking(w.since, walks)) {
            // (no steps are told of, or they come late: where they want to get off, going on at a walk is having got off)
            self.leave(t, Out::OnFoot);
        } else if elsewhere.is_some_and(|w| self.detect.is_walking_away(&ride.way, w.since)) {
            // (at a stop before that too, where they go away from its way: they have got off early)
            self.leave(t, Out::OnFoot);
        } else if let Some(trial) = &mut self.trial {
            // (nobody has left with them: it goes without them, and they may still get into it, or into the next one)
            if !trial.holds(fix) || is_too_hard(self.start.pull, mode) {
                let last = self.got_out.take();
                self.leave(t, Out::Platform);
                self.got_out = last;
            }
        }
    }

    /// Which one is it, or is it another one?
    fn look(&mut self, fix: &Fix, map: &Drawn) {
        let t = fix.t();
        let mut all = self.candidates();
        if let Some(ride) = &self.ride {
            all.push(self.candidate(&ride.id, ride.way.clone().into(), ride.length, true));
            if self.trial.is_none() {
                self.detect.last = Some((ride.id.clone(), t));
            }
            self.is_doubtful &= t - self.known_at > 60.0;
        }
        let own = self.ride.as_ref().map(|r| r.id.clone());
        let found = self.detect.look(&all, own.as_deref().filter(|_| self.trial.is_none()));
        if let Some(own) = &own {
            if found.as_ref().is_some_and(|f| f.id == *own) && self.trial.as_ref().is_none_or(|x| x.is_ride) {
                self.trial = None;
                self.detect.last = Some((own.clone(), t));
            }
            // (none of them, or another one: only what holds for a while counts.)
            if let Some(f) = all.last().and_then(|c| self.detect.found(c, false)) {
                self.unlikely = (f.score + SCORE_STAYS <= 0.0).then(|| self.unlikely.unwrap_or(t));
                let most = if self.is_young() { UNLIKELY_YOUNG_S } else { UNLIKELY_S };
                if self.unlikely.is_some_and(|u| t - u > most) {
                    return self.leave(t, Out::Unlikely);
                }
            }
        }
        let got_out = self.got_out.as_ref().filter(|g| own.is_none() && t - g.t < STAYS_OUT_S);
        if let (Some(g), Some(f), Some(here)) = (got_out, &found, self.detect.fixes.last()) {
            let near = dist_m(here.at, g.at) < if g.is_exit { STAYS_OUT_EXIT_M } else { STAYS_OUT_M };
            // If we let go in a traffic jam, require sustained evidence on this exact run.
            let gone = f.late - g.late > 120.0
                && (g.is_exit || !self.ways.get(&g.id).is_some_and(|w| self.detect.is_riding(&w.way, f.run)));
            if f.id == g.id && (near || gone) {
                return;
            }
        }
        let found = found.filter(|f| own.as_ref() != Some(&f.id));
        let Some((found, c)) = found.and_then(|f| all.iter().find(|c| c.id == f.id).map(|c| (f, c))) else {
            self.rival = None;
            return;
        };
        if own.is_some() {
            let since = self.rival.take().filter(|r| r.0 == found.id).map_or(t, |r| r.1);
            self.rival = Some((found.id.clone(), since));
            if t - since < if self.trial.is_none() { RIVAL_S } else { 0.0 } {
                return;
            }
        }
        self.rival = None;
        // (what it did since it was at its last stop tells where in it they sit)
        let range = (found.place - 6000.0, found.place);
        let near = |f: &Fix| (1.5 * f.accuracy).max(ride::wide(c.way.mode));
        let fixes = self.detect.fixes.iter();
        let young = |f: &Fix| t - f.t() < 90.0;
        let Some(ride) = replay(c, (found.run, range), fixes, near, young, Some(found.place), map) else { return };
        // (a short way says little: whoever ran beside it stands or walks again)
        let fixes = &self.detect.fixes;
        let is_short = fixes.len() > 3 && fixes.iter().all(|f| t - f.t() > 60.0 || dist_m(f.at, fix.at) < 100.0);
        let from = fixes.iter().find(|f| t - f.t() < 25.0).filter(|_| is_short && own.is_none());
        self.trial = from.map(|from| Trial::new(from.at, fix, c.length));
        self.is_doubtful = c.is_planned && !c.is_sure && found.late > DOUBTFUL && t - self.known_at > 60.0;
        self.unlikely = None;
        self.detect.last = Some((ride.id.clone(), t));
        self.began = t;
        self.got_off_early = None;
        self.ways.remove(&ride.id);
        if let Some(old) = self.ride.replace(ride) {
            self.keep(old, t);
        }
    }

    /// The way of one they are not in any more.
    fn keep(&mut self, r: Ride, t: f64) {
        self.ways.insert(r.id, Known { way: r.way.into(), length: r.length, is_live: true, t, told: None });
    }

    /// They have just gone off from a stop, and one of the vehicles around goes off with them. true: which one is clear.
    fn begin(&mut self, go: &Go, t: f64, map: &Drawn) -> bool {
        self.learn_waiting(t);
        let all = self.candidates();
        let Some((c, run)) = which(go, &all, self.plan.as_ref().and_then(|p| p.from)) else { return false };
        // (it goes past where they got out of it)
        let is_out = self.got_out.as_ref().is_some_and(|g| g.id == c.id && t - g.t < STAYS_OUT_S);
        if is_too_hard(self.start.pull, c.way.mode) || is_out {
            return false;
        }
        let near = |f: &Fix| (1.5 * f.accuracy).max(30.0);
        let fixes = self.start.since(go.since);
        let Some(ride) = replay(c, (run, ANYWHERE), fixes, near, |_| true, None, map) else { return false };
        self.ways.remove(&c.id);
        self.trial = Some(Trial::new(go.from, &go.now, c.length));
        self.ride = Some(ride);
        (self.unlikely, self.rival, self.is_doubtful) = (None, None, false);
        (self.began, self.looked_at, self.got_off_early) = (t, t, None);
        true
    }

    /// The phone counts steps: `n` in all up to `t`, and how high it is above where it began to (`up`, m), where it knows that. Below ground, where fixes are rough or none, only they tell that somebody has got off.
    pub fn step(&mut self, n: u32, up: Option<f64>, t: f64) {
        let n = f64::from(n);
        // (the steps are told of a little later than the height)
        let t = self.steps.last().map_or(t, |s| t.max(s.t + 0.01));
        // (the last one of before stays: the steps to come are counted from there)
        let from = self.steps.iter().rev().find(|s| t - s.t >= 120.0).map_or(f64::NEG_INFINITY, |s| s.t);
        self.steps.retain(|s| s.t >= from && s.n <= n);
        self.steps.push(Steps { t, n, up });
        self.show(t);
        if self.has_walked_off(t) {
            self.leave(t, Out::OnFoot);
        }
    }

    /// At the stop where they want to get off, and nowhere else: whoever walks about in the moving vehicle stays in it.
    fn has_walked_off(&self, t: f64) -> bool {
        let (Some(ride), Some(exit)) = (&self.ride, self.exit()) else { return false };
        if let Some(w) = ride.is_at().filter(|w| w.seq == exit) {
            let least = if ride.is_held(t) || ride.is_guess() { STEPS_UNSURE } else { STEPS_SEEN };
            return self.has_gone(w.since, t, least);
        }
        let to = ride.coasted_to().filter(|c| !ride.is_seen(t) && c.seq == exit);
        to.is_some_and(|c| self.has_gone(c.since, t, STEPS_BLIND))
    }
    fn has_gone(&self, since: f64, t: f64, least: f64) -> bool {
        let from = since + DOORS_S;
        let n = if from < t { self.steps_at(t) - self.steps_at(from) } else { 0.0 };
        if n >= least {
            return true;
        }
        let mut ups = self.steps.iter().filter(|s| s.t >= from).filter_map(|s| s.up);
        let last = ups.clone().next_back();
        n >= STEPS_CLIMBING && last.is_some_and(|z| ups.any(|up| (up - z).abs() >= CLIMBS_M))
    }
    fn steps_at(&self, t: f64) -> f64 {
        match self.steps.iter().position(|s| s.t >= t) {
            None => self.steps.last().map_or(0.0, |s| s.n),
            Some(0) => self.steps[0].n,
            Some(k) => {
                let (p, q) = (self.steps[k - 1], self.steps[k]);
                // (they are told of as they are made: after a while of none they are the last ones, and not spread over it)
                let from = p.t.max(q.t - (q.n - p.n) / PACE_HZ);
                if t <= from {
                    p.n
                } else {
                    p.n + (q.n - p.n) * (t - from) / (q.t - from)
                }
            }
        }
    }

    /// The stop where they want to get off is less than two minutes away, or they are there: from then on steps say something.
    pub fn is_near_exit(&self, now: f64) -> bool {
        let (Some(ride), Some(exit)) = (&self.ride, self.exit()) else { return false };
        let Some(p) = ride.way.pieces.iter().find(|p| p.seq == exit) else { return false };
        let is_soon = p.times.is_some_and(|(_, arr)| arr + ride.late.unwrap_or(0.0) - now < 120.0);
        let middle = ride.middle();
        ride.waits().is_some_and(|w| w.seq == exit) || middle > p.start && (p.end() - middle < 600.0 || is_soon)
    }

    /// They are in it, as far as anybody can tell, and it does not stand where they get off, nor has come there out of sight: where they are on their journey is where it is.
    pub fn is_aboard(&self, now: f64) -> bool {
        let Some(ride) = &self.ride else { return false };
        let is_exit = |at: Option<At>| at.is_some_and(|at| Some(at.seq) == self.exit());
        // (held before it they are still in it)
        (!is_exit(ride.waits()) || ride.is_unsure()) && (ride.is_seen(now) || !is_exit(ride.coasted_to()))
    }

    /// The stop at which the vehicle they are in stands, as far as can be told (`Ride::stands_likely`).
    pub fn stands(&self, now: f64) -> Option<i64> {
        self.ride.as_ref()?.stands_likely(now)
    }

    /// They are not in it any more: it goes on by its times.
    pub fn leave(&mut self, t: f64, why: Out) {
        let to = self.exit();
        let Some(r) = self.ride.take() else { return };
        let was_on_trial = self.trial.take().is_some();
        (self.unlikely, self.rival, self.out) = (None, None, Some(why));
        let is_there = |at: Option<At>| at.is_some_and(|at| Some(at.seq) == to);
        let is_exit = is_there(r.waits()) || !r.is_seen(t) && is_there(r.coasted_to());
        self.got_out =
            self.here.map(|f| GotOut { id: r.id.clone(), t, at: f.at, is_exit, late: r.late.unwrap_or_default() });
        // (on foot by the phone's own word: whom a rough fix has beside the way is still in it)
        let is_on_foot = matches!(why, Out::OnFoot | Out::Platform | Out::Beside)
            && self.detect.fixes.last().and_then(|f| f.speed).is_some_and(|v| WALKS.contains(&v));
        if is_on_foot && !is_exit && !was_on_trial && to.is_some() && self.is_planned(&r.id) {
            self.got_off_early = Some(GotOffEarly { id: r.id.clone(), t });
        }
        if let Some(seq) = to.filter(|_| is_exit && self.plan.is_some()) {
            let at = r.way.point(r.middle() + r.seat);
            self.got_off = Some(GotOff { id: r.id.clone(), seq, t, at, sigma: r.seat_sigma() });
        }
        // (who has not left with it may still do so: what is known of the ways stays)
        if why != Out::Platform {
            self.detect.reset(&r.id);
        }
        self.detect.last = None;
        let t = if self.is_planned(&r.id) { f64::INFINITY } else { t };
        self.keep(r, t);
    }

    /// Where the traveller is in it, some metres ahead.
    pub fn place(&self, ahead: f64) -> Option<Place> {
        let r = self.ride.as_ref()?;
        let on = r.way.point(r.middle() + r.seat_drawn + r.ahead + ahead)?;
        Some(offset(on, r.aside.0, r.aside.1))
    }

    /// Moves it on to `now`.
    pub fn show(&mut self, now: f64) -> Option<Now> {
        self.forget_old(now);
        self.ride.as_mut().map(|r| r.show(now, self.trial.is_some()))
    }

    /// Nobody knows for that long whether they are still in it, but for who follows a journey. Also where no map asks where it is.
    pub fn forget_old(&mut self, now: f64) {
        let Some(r) = &self.ride else { return };
        if now - r.fixed_at > if self.is_planned(&r.id) { 3600.0 } else { 1800.0 } {
            self.leave(now, Out::Forgotten);
        }
    }
}

/// (a hop may be long: near is who drives past, too)
fn is_near(v: &Hop, p: Place) -> bool {
    near(v.from, v.to, p, NEAR_M)
}
fn near(a: Place, b: Place, p: Place, limit: f64) -> bool {
    let d = off_segment(p, a, b).map_or_else(|| dist_m(p, a), |off| off.d);
    d < limit + dist_m(a, b) / 4.
}

/// The ride in one from the first fix that is on its way: `near` says how far beside it one may be, `fits` which may be the first.
/// None: there is none, or by all of them they are out of it again.
fn replay<'a>(
    c: &Candidate,
    (run, range): (usize, (f64, f64)),
    mut fixes: impl Iterator<Item = &'a Fix>,
    near: impl Fn(&Fix) -> f64,
    fits: impl Fn(&Fix) -> bool,
    place: Option<f64>,
    map: &Drawn,
) -> Option<Ride> {
    let first = fixes.by_ref().find_map(|f| {
        let hit = c.way.project(f.at, run, range).filter(|h| h.right.abs() < near(f) && fits(f))?;
        Some((f, hit.s))
    });
    let (f, s) = first?;
    let shown = map.shown.get(&c.id).and_then(|&(seq, share)| c.way.metres(Mark { seq, share }));
    let entry = map.dot.and_then(|dot| entry(&c.way, run, dot, shown, place.unwrap_or(s)));
    let mut ride = Ride::new(&c.id, (*c.way).clone(), c.length, run, f, s).shown(shown, entry);
    ride.told.clone_from(&map.stands);
    if map.probe {
        let mut pending = Pending { ride: ride.clone(), fixes: vec![], run, near: place.unwrap_or(s), dot: map.dot };
        for f in fixes {
            pending.fixes.push(*f);
            ride.take(f);
        }
        if ride.out.is_none() {
            map.pending.replace(Some(pending));
        }
    } else {
        fixes.for_each(|f| ride.take(f));
    }
    ride.out.is_none().then_some(ride)
}

fn entry(way: &Way, run: usize, dot: Place, body: Option<f64>, near: f64) -> Option<Entry> {
    let hit = way.project(dot, run, (near - 400.0, near + 400.0)).filter(|h| h.right.abs() < 100.0)?;
    Some(Entry::new(body, hit.s, xy(dot, way.point_on(hit.s, run)?)))
}
