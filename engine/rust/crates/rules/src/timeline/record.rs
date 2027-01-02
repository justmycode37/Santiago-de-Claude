//! A journey as an app keeps it, shows it and hands it back: the engine's own `Journey`, by what is known now. How it was planned and what was heard of its
//! vehicles since is in it too (`known`), and it is laid out by that alone. An app reads what it shows out of it and writes nothing in it.
//! docs/shared-logic.md#a-journey-and-its-live-times
use super::pb::{self, Held, HeldJourney, HeldLeg, HeldRide, HeldWalk, Kind as LegKind, StopCall};
use super::raw;
use super::trip::Ride;
use super::vehicles::{same_stops, Cut};
use crate::geo::{bearing, decode_at, encode_at, FINE};
use crate::own::times::Time;
use base64::{engine::general_purpose::STANDARD, Engine};
use prost::Message;
use std::collections::HashMap;
use std::sync::OnceLock;

/// `Journey`
const OUTSIDE: u32 = 10;
pub(super) const SAID: u32 = 11;
const VIA: u32 = 1001;
pub(super) const HELD: u32 = 1002;
pub(super) const KNOWN: u32 = 1003;
/// `Journey` and `Known`
pub(super) const LEGS: u32 = 8;
pub(super) const PLAN: u32 = 1;
pub(super) const HEARD: u32 = 2;
/// Of a `JourneySaid`
pub(super) const RIDES: u32 = 6;

/// The live times of one of its vehicles.
#[derive(Clone)]
pub(super) struct Heard {
    /// `Trip`. One without calls says only that the engine had nothing more of it then.
    pub(super) words: Vec<u8>,
    pub(super) trip: pb::Trip,
    /// When it was asked for (Unix s). 0: not with live times.
    pub(super) at: f64,
    /// How often it was asked for since without an answer.
    pub(super) fails: u32,
}
impl Heard {
    fn read(words: &[u8]) -> Result<Self, String> {
        let trip = raw::of(words, 1).last().unwrap_or_default();
        let at = raw::of(words, 2).last().and_then(|at| at.try_into().ok()).map_or(0., f64::from_le_bytes);
        let fails = raw::of(words, 3).last().map_or(0, raw::number) as u32;
        Ok(Self { trip: pb::Trip::decode(trip).map_err(|_| NOT_ONE)?, words: trip.into(), at, fails })
    }
    pub(super) fn write(&self) -> Vec<u8> {
        let mut out = Vec::new();
        raw::put(&mut out, 1, &self.words);
        raw::put_double(&mut out, 2, self.at);
        if self.fails > 0 {
            raw::put_number(&mut out, 3, self.fails.into());
        }
        out
    }
}
const NOT_ONE: &str = "not the engine's message";

/// The times that the place of the vehicle they are in makes.
#[derive(Clone)]
pub(crate) struct OwnTimes {
    pub(crate) id: String,
    /// The phone has it now. Else it is as late as it was when it was seen last, and nobody observes that.
    pub(crate) is_seen: bool,
    pub(crate) times: Vec<Time>,
}
/// A time is another one by more than what is worth drawing all anew for (s).
const NEWS_S: f64 = 15.;
impl OwnTimes {
    /// The engine's times stay where the place says nothing of a stop.
    fn write(&self, trip: &mut pb::Trip) {
        for c in trip.calls.iter_mut().filter(|c| !c.skipped) {
            let Some(t) = self.times.iter().find(|t| t.seq == i64::from(c.seq)) else { continue };
            let dep = c.dep.and(t.dep).map(|d| d as u32);
            (c.aimed_arr, c.aimed_dep) = (c.aimed_arr.or(c.arr), c.aimed_dep.or(dep.and(c.dep)));
            (c.arr, c.dep) = (c.arr.map(|_| t.arr as u32), dep.or(c.dep));
            c.live = true;
        }
        if let Some(info) = &mut trip.live_info {
            info.state = if self.is_seen || info.state == SEEN { SEEN } else { FORETOLD };
            trip.live = info.state;
        }
        // (the engine has it elsewhere)
        trip.position = None;
    }
    /// They are worth another look at a journey that is shown by these calls.
    pub(super) fn is_news(&self, calls: &[StopCall]) -> bool {
        calls.iter().filter(|c| !c.skipped).any(|c| {
            let t = self.times.iter().find(|t| t.seq == i64::from(c.seq));
            t.zip(c.arr).is_some_and(|(t, arr)| (f64::from(arr) - t.arr).abs() >= NEWS_S)
        })
    }
}
/// `LiveState`
const SEEN: i32 = 1;
const FORETOLD: i32 = 2;

/// What a journey (`HeldJourney`) says when its vehicles run as in these trips (`RefreshResponse`): in an app with the engine in it that is
/// `said::by_own` of crates/answer. None: nobody can say it here, and it stays as the engine said it last.
pub static BY_OWN: OnceLock<ByOwn> = OnceLock::new();
type ByOwn = fn(&[u8], &[u8]) -> Option<Vec<u8>>;

/// What the engine answered to a question for live times.
pub(crate) struct Answer {
    trips: HashMap<String, (Vec<u8>, pb::Trip)>,
    said: Vec<Vec<u8>>,
    pub(crate) realtime: bool,
}
impl Answer {
    /// None: that is no answer.
    pub(crate) fn read(words: &str) -> Option<Self> {
        let all = pb::RefreshResponse::decode(&*STANDARD.decode(words).ok()?).ok()?;
        let trips =
            all.trips.into_iter().filter_map(|t| pb::Trip::decode(&*t).ok().map(|trip| (trip.key(), (t, trip))));
        Some(Self { trips: trips.collect(), said: all.said, realtime: all.realtime })
    }
    /// What journey `n` of the question says now. None: nobody knows.
    pub(super) fn said(&self, n: usize) -> Option<&Vec<u8>> {
        self.said.get(n).filter(|s| pb::Said::decode(&***s).is_ok_and(|s| s.leave > 0))
    }
    /// Of how many rides of it something is said.
    pub(super) fn says_of(&self, n: usize) -> usize {
        self.said(n).map_or(0, |s| raw::of(s, RIDES).count())
    }
    pub(super) fn has(&self, key: &str) -> bool {
        self.trips.contains_key(key)
    }
    /// Nothing of them is missing: a live feed may leave out a vehicle under way whose last live times still stand.
    pub(super) fn is_whole(&self, rides: &[Ride], now: f64) -> bool {
        let is_missing = |r: &Ride, n: usize, l: &super::trip::RideLeg| {
            let is_over = r.leaves(n).is_some_and(|t| t < now);
            !is_over && !self.has(&l.plan.key()) && (r.cancelled || r.stops.iter().any(|c| c.live))
        };
        self.realtime && !rides.iter().any(|r| r.legs.iter().enumerate().any(|(n, l)| is_missing(r, n, l)))
    }
}

#[derive(Clone)]
pub(crate) struct Record {
    /// It was told with its legs as they ran last. Else it is as it was kept (`Keep`), and an app needs them anew.
    pub(super) has_legs: bool,
    /// What is around its legs, and what an app wrote beside what was heard.
    pub(super) around: Vec<u8>,
    pub(super) beside: Vec<u8>,
    /// `Journey` as it was planned. Of a ride by another vehicle than planned: that one's leg, in the same place.
    pub(super) plan: Vec<u8>,
    pub(super) journey: pb::Journey,
    /// `JourneySaid`, as the engine said it last.
    pub(super) said: Option<Vec<u8>>,
    /// What the engine is asked with, where that is no longer to be seen in the plan.
    pub(super) held: Option<Vec<u8>>,
    pub(super) heard: Vec<Heard>,
}
impl Record {
    pub(crate) fn read(words: &str) -> Result<Self, String> {
        Self::of(&STANDARD.decode(words).map_err(|_| NOT_ONE)?)
    }
    fn of(all: &[u8]) -> Result<Self, String> {
        let known = raw::of(all, KNOWN).last().unwrap_or_default();
        let was = raw::of(known, PLAN).last();
        let plan = raw::without(was.unwrap_or(all), &[OUTSIDE, SAID, VIA, HELD, KNOWN]);
        let said = was.and_then(|p| raw::of(p, SAID).last()).or_else(|| raw::of(all, SAID).last());
        Ok(Self {
            has_legs: was.is_none() || raw::of(all, LEGS).next().is_some(),
            around: raw::without(all, &[LEGS, SAID, HELD, KNOWN]),
            beside: raw::without(known, &[PLAN, HEARD]),
            journey: planned(&plan)?,
            plan,
            said: said.map(Into::into),
            held: raw::of(all, HELD).last().map(Into::into),
            heard: raw::of(known, HEARD).map(Heard::read).collect::<Result<_, _>>()?,
        })
    }
    /// It with these rides, which were read of it. `by_own`: what it says by the place of the vehicle they are in, which is no more than shown.
    pub(super) fn write(&self, rides: &[Ride], by_own: Option<&Vec<u8>>) -> String {
        let mut out = self.around.clone();
        let mut legs: Vec<_> = raw::of(&self.plan, LEGS).map(Vec::from).collect();
        for r in rides {
            r.write(&mut legs[r.first..], self);
        }
        legs.iter().for_each(|l| raw::put(&mut out, LEGS, l));
        let mut plan = self.plan.clone();
        match (by_own, &self.said) {
            (Some(own), Some(said)) => {
                raw::put(&mut out, SAID, own);
                raw::put(&mut plan, SAID, said);
            }
            (_, said) => said.iter().for_each(|s| raw::put(&mut out, SAID, s)),
        }
        self.held.iter().for_each(|h| raw::put(&mut out, HELD, h));
        let mut known = self.beside.clone();
        raw::put(&mut known, PLAN, plan);
        self.heard.iter().for_each(|h| raw::put(&mut known, HEARD, h.write()));
        raw::put(&mut out, KNOWN, known);
        STANDARD.encode(out)
    }
    pub(super) fn of_trip(&self, key: &str) -> Option<&Heard> {
        self.heard.iter().find(|h| h.trip.key() == key)
    }
    fn put(&mut self, new: Heard) {
        let key = new.trip.key();
        match self.heard.iter_mut().find(|h| h.trip.key() == key) {
            Some(h) => *h = new,
            None => self.heard.push(new),
        }
    }

    // ---- What was heard

    /// What came of asking for it at this time (Unix s), as journey `n` of the question. None: nothing did.
    pub(crate) fn hear(&mut self, answer: Option<&Answer>, n: usize, now: f64) {
        let is_live = answer.is_some_and(|a| a.realtime);
        let rides: Vec<_> = self.journey.legs.iter().filter_map(pb::Leg::ride).cloned().collect();
        for r in rides {
            let was = self.of_trip(&r.key()).cloned().unwrap_or_else(|| {
                let trip =
                    pb::Trip { trip_id: r.trip_id.clone(), service_date: r.service_date.clone(), ..Default::default() };
                Heard { words: trip.encode_to_vec(), trip, at: 0., fails: 0 }
            });
            let to = r.to.as_ref().map_or(0, |c| c.seq);
            let end = was.trip.calls.iter().find(|c| c.seq == to).or(r.to.as_ref()).and_then(|c| c.arr);
            self.put(match answer.and_then(|a| a.trips.get(&r.key())) {
                // (without live data an arrival by the timetable says nothing of when it is over)
                Some((words, trip)) => {
                    let at = if is_live { now } else { was.at };
                    Heard { words: words.clone(), trip: trip.clone(), at, fails: 0 }
                }
                // (there already, and the engine has nothing more of it)
                None if is_live && f64::from(end.unwrap_or(0)) < now => Heard { at: now, ..was },
                None => Heard { fails: was.fails + 1, ..was },
            });
        }
        if let Some(said) = answer.and_then(|a| a.said(n)) {
            self.said = Some(said.clone());
        }
    }
    /// Its clock was put right.
    pub(crate) fn clock_moved(&mut self, by: f64) {
        self.heard.iter_mut().filter(|h| h.at > 0.).for_each(|h| h.at += by);
    }

    // ---- The times of the vehicle they are in

    /// The engine has heard of the vehicle that goes by its place.
    pub(crate) fn hears(&self, own: &OwnTimes) -> bool {
        !own.times.is_empty() && self.of_trip(&own.id).is_some_and(|h| !h.trip.calls.is_empty())
    }
    /// The trip `id` by them, as it is read and in the engine's words.
    pub(super) fn corrected(&self, own: &OwnTimes) -> Option<(pb::Trip, Vec<u8>)> {
        let heard = self.of_trip(&own.id).filter(|_| self.hears(own))?;
        let mut trip = heard.trip.clone();
        own.write(&mut trip);
        let mut words = raw::without(&heard.words, &[6]);
        for (c, was) in trip.calls.iter().zip(raw::of(&heard.words, 6)) {
            raw::put(&mut words, 6, call(was, c, c.seq));
        }
        Some((trip, words))
    }
    /// What it says by them.
    pub(super) fn said_by(&self, trip: Vec<u8>) -> Option<Vec<u8>> {
        self.said.as_ref()?;
        let trips = pb::RefreshResponse { trips: vec![trip], ..Default::default() };
        BY_OWN.get()?(&self.held().encode_to_vec(), &trips.encode_to_vec())
    }

    // ---- What the engine is asked with

    /// Which trips, from which stop to which, with the times it came with and those the engine has told since. No place and nothing measured on the phone is in it.
    pub(super) fn held(&self) -> HeldJourney {
        let was = self.held.as_ref().and_then(|h| HeldJourney::decode(&**h).ok());
        let mut out = was.unwrap_or_else(|| held(&self.journey));
        for (h, l) in out.legs.iter_mut().zip(&self.journey.legs) {
            let (Some(Held::Ride(h)), Some(LegKind::Ride(r))) = (&mut h.kind, &l.kind) else { continue };
            let [mut from, mut to] = [&r.from, &r.to].map(|c| c.clone().unwrap_or_default());
            (h.trip_id, h.service_date) = (r.trip_id.clone(), r.service_date.clone());
            (h.from_seq, h.to_seq, h.cancelled) = (from.seq, to.seq, r.cancelled);
            let Some(heard) = self.of_trip(&r.key()).filter(|h| h.at > 0. || !h.trip.calls.is_empty()) else {
                // (an older version kept its rides as they ran then, and nothing else of what it had heard)
                if self.held.is_some() {
                    (h.last_dep, h.last_arr) = (from.dep, to.arr);
                }
                continue;
            };
            if !heard.trip.calls.is_empty() {
                h.cancelled = heard.trip.cancelled;
            }
            for c in [&mut from, &mut to] {
                if let Some(now) = heard.trip.calls.iter().find(|n| n.seq == c.seq) {
                    *c = now.clone();
                }
            }
            (h.last_dep, h.last_arr, h.last_at) = (from.dep, to.arr, Some(heard.at as u32));
        }
        out.said.clone_from(&self.said);
        out
    }

    // ---- Another vehicle

    /// They are on `words`, a `Trip` asked for at this time, in place of the vehicle planned for this ride: another one of its line, with the same stops from where
    /// they board to where they get off. It has that one's calls, times and way from now on, and nothing is said of it until the engine is asked again.
    /// False: it is none, or the same one, or they stay seated while it goes on as another trip.
    pub(super) fn swap(&mut self, ride: &Ride, words: &[u8], at: f64) -> bool {
        let Ok(trip) = pb::Trip::decode(words) else { return false };
        let [leg] = &ride.legs[..] else { return false };
        let station = |c: &&StopCall| c.quay.as_ref().map_or_else(String::new, |q| q.station_id.clone());
        let line =
            |l: &Option<pb::Line>| l.as_ref().map(|l| (l.mode, l.category.clone(), l.name.clone())).unwrap_or_default();
        if trip.cancelled || trip.key() == leg.plan.key() || line(&trip.line) != line(&leg.plan.line) {
            return false;
        }
        let serves: Vec<_> = trip.calls.iter().filter(|c| !c.skipped).collect();
        let want: Vec<_> = ride.stops.iter().filter(|c| !c.skipped).map(|c| station(&c)).collect();
        let stops: Vec<_> = serves.iter().map(station).collect();
        let Some(k) = same_stops(&want.iter().collect::<Vec<_>>(), &stops.iter().collect::<Vec<_>>()) else {
            return false;
        };
        let ends = (serves[k].seq, serves[k + want.len() - 1].seq);
        let mut legs: Vec<_> = raw::of(&self.plan, LEGS).map(Vec::from).collect();
        let was = raw::of(&legs[ride.first], 1).last().unwrap_or_default();
        // (the other ways and changes are of the vehicle they are not on)
        let mut new = raw::without(was, &[1, 2, 3, 4, 5, 16, 17, 18, 20, 21]);
        for (from, to) in [(3, 1), (4, 2), (5, 3), (1, 4), (2, 5)] {
            raw::of(words, from).for_each(|v| raw::put(&mut new, to, v));
        }
        raw::put_number(&mut new, 17, trip.live as u64);
        let Some(new) = along(&new, words, &trip, ends) else { return false };
        self.held.get_or_insert_with(|| held(&self.journey).encode_to_vec());
        legs[ride.first] = raw::message(1, &new);
        let old = self.journey.clone();
        self.replan(&legs);
        if let Some(said) = &mut self.said {
            let of = |r: &&[u8]| raw::of(r, 1).last().map_or(0, raw::number) as usize == ride.first;
            let rides: Vec<_> = raw::of(said, RIDES).filter(|r| !of(r)).map(Vec::from).collect();
            *said = raw::without(said, &[RIDES]);
            rides.iter().for_each(|r| raw::put(said, RIDES, r));
        }
        let is_in =
            |j: &pb::Journey, h: &Heard| j.legs.iter().filter_map(pb::Leg::ride).any(|r| r.key() == h.trip.key());
        let now = &self.journey;
        self.heard.retain(|h| is_in(now, h) || !is_in(&old, h));
        self.put(Heard { words: words.into(), trip, at, fails: 0 });
        true
    }
    fn replan(&mut self, legs: &[Vec<u8>]) {
        self.plan = raw::without(&self.plan, &[LEGS]);
        legs.iter().for_each(|l| raw::put(&mut self.plan, LEGS, l));
        self.journey = planned(&self.plan).unwrap_or_default();
    }

    /// A plan from on board `words`, a `Trip` asked for at this time: the engine lets its first ride begin at a stop still to come, and they are in it from the
    /// call `from` on, which it has passed last.
    pub(crate) fn aboard(&mut self, words: &[u8], at: f64, from: u32) -> Option<()> {
        let trip = pb::Trip::decode(words).ok()?;
        let mut legs: Vec<_> = raw::of(&self.plan, LEGS).map(Vec::from).collect();
        let ride = self.journey.legs.first()?.ride()?;
        let (board, to) = (ride.from.as_ref()?.seq, ride.to.as_ref()?.seq);
        // (it begins there already, or the trip does not have that part: the plan is good as it is)
        let leg = raw::of(legs.first()?, 1).last()?;
        if let Some(new) = (from < board).then(|| along(leg, words, &trip, (from, to))).flatten() {
            legs[0] = raw::message(1, &new);
            let at = trip.calls.iter().find(|c| c.seq == from).and_then(|c| c.dep.or(c.arr));
            let dep = at.map_or(self.journey.dep, |t| t.min(self.journey.dep));
            let took = self.journey.arr.saturating_sub(dep).into();
            for m in [&mut self.around, &mut self.plan] {
                *m = raw::without(m, &[2, 4]);
                raw::put_number(m, 2, dep.into());
                raw::put_number(m, 4, took);
            }
            self.replan(&legs);
            if let Some(said) = &mut self.said {
                *said = raw::without(said, &[1]);
                raw::put_number(said, 1, dep.into());
            }
        }
        self.put(Heard { words: words.into(), trip, at, fails: 0 });
        Some(())
    }
}

fn planned(words: &[u8]) -> Result<pb::Journey, String> {
    let mut journey = pb::Journey::decode(words).map_err(|_| NOT_ONE)?;
    // (a stop that is missing is one nothing is known of)
    for l in &mut journey.legs {
        if let Some(LegKind::Ride(r)) = &mut l.kind {
            r.from.get_or_insert_default();
            r.to.get_or_insert_default();
        }
    }
    Ok(journey)
}
/// A journey as it was planned.
fn held(j: &pb::Journey) -> HeldJourney {
    let leg = |l: &pb::Leg| HeldLeg {
        kind: l.kind.as_ref().map(|kind| match kind {
            LegKind::Ride(r) => Held::Ride(HeldRide {
                dep: r.from.as_ref().and_then(|c| c.dep),
                arr: r.to.as_ref().and_then(|c| c.arr),
                stay_on_board: r.stay_on_board,
                onboard: r.onboard,
                ..Default::default()
            }),
            LegKind::Walk(w) => Held::Walk(HeldWalk {
                kind: w.kind,
                dep: w.dep,
                duration_s: w.duration_s,
                distance_m: w.distance_m,
                door: w.door.is_some(),
            }),
        }),
    };
    HeldJourney { legs: j.legs.iter().map(leg).collect(), said: None }
}

// ---- The legs of a ride

/// The calls of a `RideLeg`, in the order of `pb::RideLeg::calls`.
fn calls(leg: &[u8]) -> Vec<&[u8]> {
    let end = |tag| raw::of(leg, tag).last().unwrap_or_default();
    std::iter::once(end(6)).chain(raw::of(leg, 8)).chain([end(7)]).collect()
}
/// The call as it is now, where `words` are what else there is to say of it.
fn call(words: &[u8], c: &StopCall, seq: u32) -> Vec<u8> {
    let mut out = raw::without(words, &[1, 3, 4, 5, 6, 8, 10]);
    raw::put_number(&mut out, 1, seq.into());
    for (tag, t) in [(3, c.arr), (4, c.dep), (5, c.aimed_arr), (6, c.aimed_dep)] {
        t.iter().for_each(|&t| raw::put_number(&mut out, tag, t.into()));
    }
    for (tag, is) in [(8, c.skipped), (10, c.live)] {
        if is {
            raw::put_number(&mut out, tag, 1);
        }
    }
    out
}
fn put_calls(out: &mut Vec<u8>, calls: &[Vec<u8>]) {
    let last = calls.len() - 1;
    calls.iter().enumerate().for_each(|(k, c)| {
        raw::put(
            out,
            if k == 0 {
                6
            } else if k == last {
                7
            } else {
                8
            },
            c,
        )
    });
}
/// From stop to stop, as it is drawn where no way is known.
fn straight(calls: &[&StopCall]) -> String {
    encode_at(&calls.iter().filter_map(|c| super::trip::stands(c)).collect::<Vec<_>>(), FINE)
}
/// The ride `leg` along that part of a trip (by `seq`), with its way where it has a usable one. None: the trip does not have it.
pub(super) fn along(leg: &[u8], words: &[u8], trip: &pb::Trip, ends: (u32, u32)) -> Option<Vec<u8>> {
    let way = decode_at(&trip.path, FINE);
    let seqs = trip.calls.iter().map(|c| c.seq).collect();
    let (path_at, straight_hops, points) = (trip.path_at.clone(), trip.straight_hops.clone(), way.len());
    let cut = Cut { calls: seqs, from: ends.0, to: ends.1, path_at, straight_hops, points, stops: vec![] }.cut()?;
    let part = cut.first..=cut.last;
    let mut out = raw::without(leg, &[6, 7, 8, 9, 10, 11, 12, 19]);
    put_calls(&mut out, &raw::of(words, 6).take(cut.last + 1).skip(cut.first).map(Vec::from).collect::<Vec<_>>());
    let calls: Vec<_> = trip.calls[part].iter().collect();
    raw::put(&mut out, 9, straight(&calls));
    if let Some(t) = cut.track {
        raw::put(&mut out, 10, encode_at(&way[t.first..=t.last], FINE));
        raw::put_packed(&mut out, 11, &t.path_at);
        raw::put_packed(&mut out, 12, &t.straight_hops);
    }
    // (which way it leaves. The one of a ride from another stop says nothing here)
    let mut places = calls.iter().filter_map(|c| super::trip::stands(c));
    if let Some((a, b)) = places.next().zip(places.next()) {
        raw::put_float(&mut out, 19, (bearing(a, b).round() % 360.) as f32);
    }
    Some(out)
}
impl Ride {
    /// It is shown as its leg has it.
    pub(super) fn is_planned(&self) -> bool {
        self.legs.len() == 1 && self.legs[0].heard.is_none() && self.stops.len() == self.legs[0].plan.calls().count()
    }
    /// When leg `n` is over, by what was heard last.
    pub(super) fn leaves(&self, n: usize) -> Option<f64> {
        let to = self.legs[n].plan.to.as_ref().map_or(0, |c| c.seq);
        let at = self.indices.iter().find(|x| x.leg == n && x.seq == to)?.stop;
        self.stops[at].arr.map(f64::from)
    }
    /// Its legs as it runs, in place of the planned ones (`Leg`): with the stops it makes now, and those it was to make and leaves out.
    fn write(&self, legs: &mut [Vec<u8>], record: &Record) {
        if self.is_planned() {
            return;
        }
        let plans: Vec<_> =
            (0..self.legs.len()).map(|n| raw::of(&legs[n], 1).last().unwrap_or_default().to_vec()).collect();
        let trips: Vec<_> = self.legs.iter().map(|l| record.of_trip(&l.plan.key())).collect();
        let known: Vec<[Vec<&[u8]>; 2]> = (0..plans.len())
            .map(|n| [calls(&plans[n]), trips[n].map_or_else(Vec::new, |h| raw::of(&h.words, 6).collect())])
            .collect();
        for (n, l) in self.legs.iter().enumerate() {
            let mut on: Vec<_> = self.indices.iter().filter(|x| x.leg == n).collect();
            on.sort_by_key(|x| x.stop);
            let words = |x: &&super::Index| {
                let (heard, leg, k) = self.sources[x.stop];
                call(known[leg][usize::from(heard)].get(k).copied().unwrap_or_default(), &self.stops[x.stop], x.seq)
            };
            let is_same = l.plan.calls().map(|c| c.seq).eq(on.iter().map(|x| x.seq));
            let mut out = raw::without(&plans[n], if is_same { &[6, 7, 8] } else { &[6, 7, 8, 9, 10, 11, 12] });
            put_calls(&mut out, &on.iter().map(words).collect::<Vec<_>>());
            if !is_same && !on.is_empty() {
                raw::put(&mut out, 9, straight(&on.iter().map(|x| &self.stops[x.stop]).collect::<Vec<_>>()));
                if let Some(way) = self.leg_way(n) {
                    let at: Option<Vec<_>> = on.iter().map(|x| way.at.get(&x.seq).copied()).collect();
                    raw::put(&mut out, 10, encode_at(&way.points, FINE));
                    raw::put_packed(&mut out, 11, &at.unwrap_or_default());
                    let hop = |k: &usize| way.straight.iter().any(|s| (on[*k].seq..on[k + 1].seq).contains(s));
                    raw::put_packed(&mut out, 12, &(0..on.len() - 1).filter(hop).collect::<Vec<_>>());
                }
            }
            if let Some((trip, _)) = &l.heard {
                out = raw::without(&out, &[16, 17]);
                if trip.cancelled {
                    raw::put_number(&mut out, 16, 1);
                }
                raw::put_number(&mut out, 17, trip.live as u64);
            }
            legs[n] = raw::message(1, &out);
        }
    }
}
