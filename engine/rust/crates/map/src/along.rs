//! The camera along with somebody: with a trip that is followed, a vehicle, or the traveller's own place. An app says what happened (`Told`): where the
//! traveller is, which way the phone points, that a button was pressed. What is followed, from how near, which way up, and when a hand ends it, is
//! decided here, for every app. `Touch::step` asks in each frame where the camera belongs (`Along::shot`) and takes it there.
use crate::camera::{mercator, Camera};
use crate::touch::Spring;
use glam::DVec2;
use serde::Deserialize;
use std::f64::consts::PI;

/// On foot, on a ride, and inside a station one of whose levels is shown, no further than this.
const WALK: f64 = 17.6;
const RIDE: f64 = 14.;
const LEVEL: f64 = 18.2;
/// Steeper there, so that one sees over the walls: the map lies no flatter than this (degrees).
pub(crate) const LEVEL_PITCH: f64 = 40.;
/// A vehicle, and the traveller's own place, are looked at from no further than this.
const NEAR: f64 = 16.;
/// How far down the free part of the map who follows a trip is seen: most of it is what lies ahead.
const DOWN: f64 = 0.7;
/// …and this much of it at the top shows no way.
const TOP: f64 = 0.08;
/// Degrees the phone has to turn before the map does, where only that turns it.
const STILL: f64 = 2.;
/// Another zoom has to be wanted for so long: at a stop, or in a poor fix, it is to and fro.
const LASTS: f64 = 1.2;
/// Seconds a sheet has to have been at rest before what it leaves free says how near a walk is, and points more that have to be free later for that to be said anew.
const SETTLED: f64 = 0.6;
const MORE: f64 = 40.;
/// Seconds after which the same place counts as said again.
const AGAIN: f64 = 6.;
/// Seconds what stands has stood for before no more frames are asked for.
const STANDS: f64 = 1.;
/// Seconds until the camera is with what it follows, and with a sheet that moves.
const OVER: f64 = 0.9;
const SHEET: f64 = 0.5;
/// Metres what is followed may be off from one frame to the next without being taken for a correction; metres a second nothing on the ground is faster than.
const SLACK: f64 = 0.7;
const FASTEST: f64 = 100.;

/// `[latitude, longitude]`.
type Place = [f64; 2];

/// Metres a unit of Mercator's is long there.
fn metres(at: DVec2) -> f64 {
    40_075_016.686 / (PI * (1. - 2. * at.y)).cosh()
}
fn short(degrees: f64) -> f64 {
    (degrees + 180.).rem_euclid(360.) - 180.
}

// ---- What an app says ----

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Told {
    /// The button that brings the map to the traveller was pressed.
    Press,
    Follow(Whom),
    /// Where they are; null: nobody knows.
    Here(Option<Dot>),
    /// Where the phone points; null: it does not say.
    Compass(Option<Facing>),
    /// The trip that is followed, in the words of the rules (`follow`, `Show::lead`); null: none is any more. The first one takes the camera.
    Trip(Option<Box<Trip>>),
    /// Where the followed vehicle is while the map has none such; null: nobody knows.
    At(Option<Place>),
}
#[derive(Clone, Copy, Debug, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Who {
    Nobody,
    Here,
    /// …and the map turns as the phone does.
    Facing,
    Trip,
    Vehicle,
}
#[derive(Deserialize)]
pub(crate) struct Whom {
    who: Who,
    /// The vehicle's.
    id: Option<String>,
    /// It was chosen in a list, not on the map: the map goes near it.
    #[serde(default)]
    near: bool,
}
#[derive(Clone, Copy, Deserialize)]
pub(crate) struct Dot {
    at: Place,
    /// Metres it may be off; metres a second.
    acc: Option<f64>,
    speed: Option<f64>,
}
/// A direction, and half the angle it may be off.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq)]
pub(crate) struct Facing {
    pub deg: f64,
    pub spread: f64,
}
#[derive(Clone, Deserialize)]
pub(crate) struct Trip {
    /// Where they are on it. None: a ride goes on where no fix comes, or nobody has known yet.
    here: Option<Spot>,
    /// Where it goes on by the clock, for as long as nobody knows.
    clock: Option<Spot>,
    /// Which way the fixes say they go.
    course: Option<Facing>,
}
#[derive(Clone, Copy, Deserialize)]
pub(crate) struct Spot {
    at: Place,
    #[serde(default)]
    ride: bool,
    /// Nothing newer has come for a while: good enough to stay at, not to go to.
    #[serde(default)]
    old: bool,
    /// Which way the trip goes there.
    bearing: Option<f64>,
    /// On foot, metres to the next bend of the way.
    bend: Option<f64>,
    /// Of a ride: metres from boarding to getting off, and its stops.
    span: Option<(f64, usize)>,
    /// When its fix was taken, metres it may be off, metres a second.
    fix: Option<f64>,
    acc: Option<f64>,
    speed: Option<f64>,
}

// ---- Values on their way ----

/// Where somebody is in each frame, from fixes that come about once a second, neither evenly nor exactly: on at the pace they have, never with a jump of
/// the place or of the pace. In metres from `zero`.
struct Fixes {
    zero: DVec2,
    /// Metres a unit.
    unit: f64,
    /// Where the fixes have them at `t`, and how they go.
    at: DVec2,
    pace: DVec2,
    t: f64,
    /// What is shown is still so far from that, and takes so long to get there.
    off: [Spring; 2],
    takes: f64,
    shown: f64,
    /// Fixes so far: the first ones have more to say.
    n: usize,
}
impl Fixes {
    /// Seconds what is shown takes over to what a fix says: longer where it is far off, as after a tunnel, or the map would be torn along.
    const OVER: f64 = 2.2;
    const LONGEST: f64 = 6.;
    /// Without another fix it goes on for so long at that pace, and comes to a stand within about as long again.
    const HOLDS: f64 = 2.;
    const FADES: f64 = 1.;
    /// How much of what a fix says otherwise is believed, of the place and of the pace.
    const TRUST: [f64; 3] = [1., 0.7, 0.5];
    const TRUST_PACE: [f64; 4] = [1., 0.6, 0.4, 0.2];
    /// Further off than this (m), or after so long (s), it is another place, not the next fix.
    const FAR: f64 = 250.;
    const LONG: f64 = 20.;
    /// Who stands is where they were, unless a fix has them further off than it may be wrong, and than this (m): else the camera would never rest.
    const TREMBLES: f64 = 15.;

    fn new(at: DVec2, t: f64) -> Self {
        let (off, takes) = Default::default();
        Self { zero: at, unit: metres(at), at: DVec2::ZERO, pace: DVec2::ZERO, t, off, takes, shown: t, n: 0 }
    }
    fn goal(&self, now: f64) -> (DVec2, DVec2) {
        let dt = now - self.t;
        let (seconds, left) = if dt > Self::HOLDS {
            let e = (-(dt - Self::HOLDS) / Self::FADES).exp();
            (Self::HOLDS + Self::FADES * (1. - e), e)
        } else {
            (dt.max(0.), 1.)
        };
        (self.at + self.pace * seconds, self.pace * left)
    }
    /// So slow by the phone's own measure is standing.
    fn stands(speed: Option<f64>) -> bool {
        speed.is_some_and(|v| v < 0.4)
    }
    /// - Returns: false: it came as good as with the last one, and is not taken
    fn note(&mut self, place: DVec2, now: f64, speed: Option<f64>, acc: Option<f64>) -> bool {
        let dt = now - self.t;
        if dt <= 0.05 {
            return false;
        }
        // (from here on it goes over: what was left until now is gone by then)
        self.place(now);
        let (z, (was, pace)) = ((place - self.zero) * self.unit, self.goal(now));
        let miss = z - was;
        if miss.length() > Self::FAR || dt > Self::LONG {
            // (how they go is known with the next one; the camera goes over by itself)
            *self = Self::new(place, now);
            return true;
        }
        let trust = |of: &[f64]| of[self.n.min(of.len() - 1)];
        let is_standing = Self::stands(speed);
        let trembles = is_standing && self.n > 0 && miss.length() <= acc.unwrap_or(0.).clamp(5., Self::TREMBLES);
        let much = match () {
            _ if trembles => 0.,
            _ if dt < 6. => trust(&Self::TRUST),
            _ => 1.,
        };
        self.pace = match () {
            _ if is_standing => DVec2::ZERO,
            _ if dt < 6. => {
                let new = pace + miss * (trust(&Self::TRUST_PACE) / dt.max(0.5));
                // (the phone measures how fast it goes far better than two places a second apart say it)
                match (new.length(), speed) {
                    (v, Some(speed)) if v > 1. && speed > 1. => new * (1. + (speed / v - 1.) * 0.5),
                    _ => new,
                }
            }
            _ => (z - self.at) / dt,
        };
        (self.at, self.t, self.n) = (was + miss * much, now, self.n + 1);
        let new = self.goal(now);
        for (k, s) in self.off.iter_mut().enumerate() {
            s.left += was[k] - new.0[k];
            s.pace += pace[k] - new.1[k];
        }
        let left = self.off[0].left.hypot(self.off[1].left);
        self.takes = (Self::OVER * (left / 15.).sqrt().max(1.)).min(Self::LONGEST);
        // (exact enough only near the point it is counted from)
        if self.at.length() > 3000. {
            self.zero += self.at / self.unit;
            (self.unit, self.at) = (metres(self.zero), DVec2::ZERO);
        }
        true
    }
    /// Where they are shown now.
    fn place(&mut self, now: f64) -> DVec2 {
        let dt = (now - self.shown).max(0.);
        self.shown = self.shown.max(now);
        self.off.iter_mut().for_each(|s| s.step(dt, self.takes));
        self.zero + (self.goal(now).0 + DVec2::new(self.off[0].left, self.off[1].left)) / self.unit
    }
    fn leap(&mut self) {
        self.off = Default::default();
    }
    /// Nothing of it moves any more.
    fn is_still(&self, now: f64) -> bool {
        let rests = |s: &Spring| s.left.abs() < 0.015 && s.pace.abs() < 0.015;
        self.goal(now).1.length() < 0.02 && self.off.iter().all(rests)
    }
}

/// One value of the camera on its way to another: softly, and never faster than `most` a second.
#[derive(Clone, Copy)]
struct Value {
    goal: f64,
    /// What it is to be in the end.
    wanted: f64,
    off: Spring,
    takes: f64,
    most: f64,
}
impl Value {
    fn new(x: f64, takes: f64, most: f64) -> Self {
        Self { goal: x, wanted: x, off: Spring::default(), takes, most }
    }
    /// The map's bearing. On foot it turns as fast as the phone does.
    fn bearing(x: f64, rides: bool) -> Self {
        let (takes, most) = if rides { (2., 25.) } else { (1.1, 150.) };
        Self::new(x, takes, most)
    }
    fn shown(&self) -> f64 {
        self.goal + self.off.left
    }
    fn is_there(&self) -> bool {
        self.goal == self.wanted && self.off.left.abs() < 1e-4
    }
    fn step(&mut self, seconds: f64) {
        let d = (self.wanted - self.goal).clamp(-self.most * seconds, self.most * seconds);
        self.goal += d;
        self.off.left -= d;
        self.off.step(seconds, self.takes);
    }
    fn leap(&mut self, x: f64) {
        (self.goal, self.wanted, self.off) = (x, x, Spring::default());
    }
}

/// How the map lies, frame by frame.
struct Glide {
    place: Option<Fixes>,
    bearing: Value,
    zoom: Value,
    turns: bool,
    rides: bool,
    /// Another zoom than the one it goes to, and since when.
    other: Option<(f64, f64)>,
}
impl Glide {
    fn new(place: Option<Fixes>, bearing: f64, zoom: f64, rides: bool) -> Self {
        let bearing = Value::bearing(bearing, rides);
        Self { place, bearing, zoom: Value::new(zoom, 1.8, 2.), turns: false, rides, other: None }
    }
    /// Which way up is to be. Once it has clearly changed the map goes with it, all through a curve, until it lies right again.
    fn turn(&mut self, to: f64, slack: f64, rides: bool) {
        if rides != self.rides && !self.turns {
            (self.rides, self.bearing) = (rides, Value::bearing(self.bearing.shown(), rides));
        }
        let by = short(to - self.bearing.goal);
        self.turns |= by.abs() >= slack;
        if self.turns {
            self.bearing.wanted = self.bearing.goal + by;
        }
    }
    /// How near. - `at_once`: chosen by hand, or nobody saw it
    fn lie(&mut self, zoom: f64, now: f64, at_once: bool) {
        let is = |a: f64, b: f64| (a - b).abs() <= 0.02;
        if is(zoom, self.zoom.wanted) {
            self.other = None;
            return;
        }
        let since = self.other.filter(|o| is(o.0, zoom)).map_or(now, |o| o.1);
        self.other = Some((zoom, since));
        if at_once || now - since >= LASTS {
            (self.zoom.wanted, self.other) = (zoom, None);
        }
    }
    fn step(&mut self, seconds: f64) {
        self.bearing.step(seconds);
        self.zoom.step(seconds);
        if self.turns && (self.bearing.wanted - self.bearing.shown()).abs() < 0.4 {
            self.turns = false;
        }
    }
    fn leap(&mut self) {
        self.place.iter_mut().for_each(Fixes::leap);
        self.bearing.leap(self.bearing.wanted);
        self.zoom.leap(self.zoom.wanted);
    }
    fn is_still(&self, now: f64) -> bool {
        self.place.as_ref().is_none_or(|p| p.is_still(now)) && self.bearing.is_there() && self.zoom.is_there()
    }
}

// ---- The camera with it ----

/// How the camera belongs in a frame.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Shot {
    pub place: DVec2,
    pub zoom: f64,
    pub bearing: f64,
    pub covered: [f64; 4],
}
impl Shot {
    fn numbers(&self) -> [f64; 8] {
        let [l, t, r, b] = self.covered;
        [self.place.x, self.place.y, self.zoom, self.bearing, l, t, r, b]
    }
}

/// The camera on its way to what moves, and then with it in the same frame. It never jumps and never changes its pace at once, whatever comes in
/// between: a sheet that moves, or a vehicle that is somewhere else than thought.
struct With {
    shot: Shot,
    /// How fast that goes; known once it was seen twice.
    pace: Option<DVec2>,
    off: [Spring; 8],
}
impl With {
    fn new(camera: &Camera, shot: Shot, paces: [f64; 8]) -> Self {
        let from = Shot { place: camera.middle, zoom: camera.zoom, bearing: camera.bearing, covered: camera.covered };
        let (from, to) = (from.numbers(), shot.numbers());
        let mut off = [0, 1, 2, 3, 4, 5, 6, 7].map(|i| Spring { left: from[i] - to[i], pace: paces[i] });
        off[3].left = short(off[3].left);
        Self { shot, pace: None, off }
    }
    /// - `dt`: since the frame before. `seconds`: as much of it as glides go on by: a frame that took long is not made up for
    fn go(&mut self, to: Shot, dt: f64, seconds: f64) {
        let was = std::mem::replace(&mut self.shot, to);
        for i in 0..4 {
            self.off[4 + i].left += was.covered[i] - to.covered[i];
        }
        for (i, s) in self.off.iter_mut().enumerate() {
            s.step(seconds, if i < 4 { OVER } else { SHEET });
        }
        if dt < 1e-4 {
            return;
        }
        let (unit, seen) = (1. / metres(to.place), (to.place - was.place) / dt);
        let miss = to.place - was.place - self.pace.unwrap_or_default() * dt;
        let fast = self.pace.map_or(FASTEST * unit, DVec2::length) * dt;
        if miss.length() <= SLACK * unit + fast {
            if self.pace.is_none() {
                // (the camera had no part of its pace yet)
                self.off[0].pace -= seen.x;
                self.off[1].pace -= seen.y;
            }
            self.pace = Some(seen);
        } else {
            // It is somewhere else than it was thought to be: the camera goes on as it went, and over to it.
            self.off[0].left -= miss.x;
            self.off[1].left -= miss.y;
        }
    }
    fn lay(&self, camera: &mut Camera) {
        let to = self.shot.numbers();
        let is = |i: usize| to[i] + self.off[i].left;
        (camera.middle, camera.zoom, camera.bearing) = (DVec2::new(is(0), is(1)), is(2), short(is(3)));
        camera.covered = [4, 5, 6, 7].map(is);
    }
    /// Less than a fifth of a point is missing.
    fn is_there(&self, camera: &Camera) -> bool {
        let [x, y, zoom, bearing, covered @ ..] = self.off.map(|s| s.left);
        x.hypot(y) * camera.world() < 0.2
            && zoom.abs() < 0.0004
            && bearing.abs() < 0.02
            && covered.iter().all(|c| c.abs() < 0.2)
    }
    /// How fast the camera goes now, all in all.
    fn paces(&self) -> [f64; 8] {
        let mut out = self.off.map(|s| s.pace);
        let pace = self.pace.unwrap_or_default();
        (out[0], out[1]) = (out[0] + pace.x, out[1] + pace.y);
        out
    }
}

/// What the map draws of a vehicle, which not every app moves on in each frame: between two steps it goes on as it went, for as long as the last one took.
struct Steps {
    at: DVec2,
    pace: DVec2,
    t: f64,
    took: f64,
}
impl Steps {
    /// Seconds between two steps of something that is seen to move; one that is moved on more seldom leaps on purpose.
    const SELDOM: f64 = 0.3;
    fn place(was: &mut Option<Self>, at: DVec2, now: f64) -> DVec2 {
        match was {
            Some(s) if s.at == at => at + s.pace * (now - s.t).clamp(0., s.took),
            _ => {
                let (from, t) = was.as_ref().map_or((at, now), |s| (s.at, s.t));
                let (took, by) = (now - t, at - from);
                let goes_on = took > 1e-4 && took < Self::SELDOM && by.length() < FASTEST * took / metres(at);
                let (pace, took) = if goes_on { (by / took, took) } else { Default::default() };
                *was = Some(Self { at, pace, t: now, took });
                at
            }
        }
    }
}

pub struct Along {
    who: Who,
    trip: Option<Box<Trip>>,
    here: Option<Dot>,
    compass: Option<Facing>,
    /// The vehicle, from how near at least it is looked at, and where it is while the map has none such.
    id: Option<String>,
    near: f64,
    at: Option<Place>,
    /// Where the map draws it in this frame, or the seat of the traveller in the vehicle that carries them; and whether one looks into a station there.
    pub drawn: Option<DVec2>,
    pub is_deep: bool,
    /// Where who is followed was in the last frame that the camera went along.
    there: Option<DVec2>,

    steps: Option<Steps>,
    glide: Option<Glide>,
    with: Option<With>,
    /// Something was told that the glide does not know yet.
    is_news: bool,
    /// How near a trip is looked at without them, and how much nearer they chose.
    usual: f64,
    nearer: f64,
    /// Fingers, or a button, have laid the map since: so it stays.
    is_theirs: bool,
    /// The trip has begun, and nobody has known since where they are.
    waits: bool,
    trusts: bool,
    /// How near this walk is looked at, and how much was free of the map then; and how much is, since when.
    walk: Option<(f64, f64)>,
    free: (f64, f64),
    /// The fix that was noted last: when it was taken, where, and when it came.
    noted: Option<(Option<f64>, Place, f64)>,
    /// The frame before, and the last in which the camera moved.
    last: f64,
    moved: f64,
    /// When it has to look again though nothing comes.
    pub due: Option<f64>,
}
impl Default for Along {
    fn default() -> Self {
        Self {
            who: Who::Nobody,
            trip: None,
            here: None,
            compass: None,
            id: None,
            near: 0.,
            at: None,
            drawn: None,
            is_deep: false,
            there: None,
            steps: None,
            glide: None,
            with: None,
            is_news: false,
            usual: WALK,
            nearer: 0.,
            is_theirs: false,
            waits: false,
            trusts: true,
            walk: None,
            free: (0., 0.),
            noted: None,
            last: 0.,
            moved: 0.,
            due: None,
        }
    }
}

impl Along {
    /// As an app hears it (`Event::Follows`): 0 nothing, 1 the traveller's place, 2 and turned as they are, 3 a vehicle, 4 the trip, 5 the trip before
    /// anybody knows where they are on it, 6 a trip goes on, and a hand or something else has the map.
    pub(crate) fn state(&self) -> u8 {
        match self.who {
            Who::Nobody if self.trip.is_some() => 6,
            Who::Nobody => 0,
            Who::Here => 1,
            Who::Facing => 2,
            Who::Vehicle => 3,
            Who::Trip if self.waits => 5,
            Who::Trip => 4,
        }
    }
    pub(crate) fn is_on(&self) -> bool {
        self.who != Who::Nobody
    }
    /// The vehicle whose place is wanted; none: that of the traveller's seat is.
    pub(crate) fn vehicle(&self) -> Option<&str> {
        self.id.as_deref().filter(|_| self.who == Who::Vehicle)
    }

    /// - Returns: whether the camera is to follow somebody from here on
    pub(crate) fn hear(&mut self, told: Told) -> bool {
        self.is_news = true;
        match told {
            Told::Press => {
                let who = match self.who {
                    _ if self.trip.is_some() => Who::Trip,
                    Who::Here => Who::Facing,
                    _ => Who::Here,
                };
                return self.take(who);
            }
            Told::Follow(Whom { who: Who::Vehicle, id, near }) => {
                (self.id, self.near, self.at) = (id, if near { NEAR } else { 0. }, None);
                return self.take(if self.id.is_some() { Who::Vehicle } else { Who::Nobody });
            }
            Told::Follow(Whom { who: Who::Trip, .. }) if self.trip.is_none() => {}
            Told::Follow(w) => return self.take(w.who),
            Told::Here(dot) => {
                let is_lost = dot.is_none() && matches!(self.who, Who::Here | Who::Facing);
                self.here = dot;
                if is_lost {
                    return self.take(Who::Nobody);
                }
            }
            Told::Compass(way) => self.compass = way,
            Told::At(at) => self.at = at,
            Told::Trip(None) => {
                let was = self.trip.take();
                if was.is_some() && self.who == Who::Trip {
                    return self.take(Who::Nobody);
                }
            }
            Told::Trip(trip) => {
                let is_first = self.trip.is_none();
                self.trip = trip;
                if is_first {
                    (self.nearer, self.waits) = (0., true);
                    return self.take(Who::Trip);
                }
            }
        }
        false
    }
    fn take(&mut self, who: Who) -> bool {
        // (turned as they are and back: it goes on as it goes)
        let goes_on = matches!((self.who, who), (Who::Here, Who::Facing) | (Who::Facing, Who::Here));
        if !goes_on {
            (self.glide, self.with, self.walk, self.noted, self.is_theirs) = (None, None, None, None, false);
            (self.due, self.steps, self.there) = (None, None, None);
            self.near = if who == Who::Vehicle { self.near } else { NEAR };
        } else if let Some(g) = self.glide.as_mut().filter(|_| who == Who::Here) {
            // (north is up again)
            g.turns = false;
            g.turn(0., 0., false);
        }
        self.who = who;
        who != Who::Nobody && !goes_on
    }
    /// A hand, or something else that moves the map, has taken it.
    pub(crate) fn lose(&mut self) {
        self.take(Who::Nobody);
    }
    /// Fingers, or a button, lay the map otherwise: it waits for them, and goes on from there.
    pub(crate) fn is_laid(&mut self) {
        self.is_theirs = self.glide.is_some();
    }
    /// The map is somebody else's for a moment: fingers', or a flight's.
    pub(crate) fn waits_for_it(&mut self) {
        (self.with, self.there) = (None, None);
    }
    /// Where the camera has the traveller that it goes along with: the mark that an app draws of them belongs there, as one of the two ahead of the other
    /// would be seen as a tremble.
    pub(crate) fn traveller(&self) -> Option<DVec2> {
        self.there.filter(|_| matches!(self.state(), 1 | 2 | 4))
    }
    /// How fast the camera goes, if it is with what it follows.
    pub(crate) fn paces(&self) -> Option<[f64; 8]> {
        self.with.as_ref().map(With::paces)
    }

    /// How the camera belongs in this frame; nothing: it stays as it is.
    /// - `edges`: what lies over the map. `lies`: how far it is tilted at a zoom. `at_once`: nobody has seen it meanwhile
    pub(crate) fn shot(
        &mut self,
        camera: &Camera,
        edges: [f64; 4],
        lies: impl Fn(f64) -> f64,
        now: f64,
        seconds: f64,
        at_once: bool,
    ) -> Option<Shot> {
        let free = (camera.size.y - edges[1] - edges[3]).max(0.);
        if free != self.free.0 {
            (self.free, self.is_news) = ((free, now), true);
        }
        if std::mem::take(&mut self.is_theirs) {
            self.nearer = camera.zoom - self.usual;
            if let Some(g) = &mut self.glide {
                g.zoom.leap(camera.zoom);
                g.other = None;
            }
        }
        if std::mem::take(&mut self.is_news) || self.due.is_some_and(|d| now >= d) {
            self.due = None;
            match self.who {
                Who::Nobody => {}
                Who::Trip => self.look(camera, edges, lies, now, at_once),
                Who::Vehicle => self.look_at(self.at.map(|at| (at, None, None)), camera, now),
                Who::Here | Who::Facing => self.look_at(self.here.map(|d| (d.at, d.speed, d.acc)), camera, now),
            }
        }
        if let (Who::Facing, Some(k), Some(g)) = (self.who, self.compass, &mut self.glide) {
            g.turn(k.deg, STILL, false);
        }
        let g = self.glide.as_mut()?;
        match at_once {
            true => g.leap(),
            false => g.step(seconds),
        }
        let glides = g.place.as_mut().map(|p| p.place(now));
        let drawn = self.drawn.map(|at| Steps::place(&mut self.steps, at, now));
        let place = drawn.or(glides)?;
        self.there = Some(place);
        let mut covered = edges;
        if self.who == Who::Trip {
            covered[1] += free * (2. * DOWN - 1.);
        }
        Some(Shot { place, zoom: g.zoom.shown(), bearing: g.bearing.shown(), covered })
    }

    fn note(&mut self, at: Place, fix: Option<f64>, speed: Option<f64>, acc: Option<f64>, now: f64) {
        let Some(g) = &mut self.glide else { return };
        let is_new = self.noted.is_none_or(|n| n.0 != fix);
        if !is_new && self.noted.is_some_and(|n| n.1 == at && now - n.2 <= AGAIN) {
            return;
        }
        let place = mercator(at[1], at[0]);
        // (who stood when they were last measured still does)
        let speed = speed.filter(|_| is_new || Fixes::stands(speed));
        let is_taken = g.place.as_mut().map(|p| p.note(place, now, speed, acc));
        if is_taken == Some(false) {
            // (it came as good as with the last one: it is taken with the next look)
            self.due = Some(now + 0.1);
            return;
        }
        g.place.get_or_insert_with(|| Fixes::new(place, now));
        self.noted = Some((fix, at, now));
    }

    /// A vehicle, or the traveller's own place.
    fn look_at(&mut self, at: Option<(Place, Option<f64>, Option<f64>)>, camera: &Camera, now: f64) {
        if self.glide.is_none() {
            self.glide = Some(Glide::new(None, camera.bearing, camera.zoom.max(self.near), false));
        }
        match at {
            Some((at, speed, acc)) => self.note(at, None, speed, acc, now),
            None => (self.noted, self.glide.as_mut().unwrap().place) = (None, None),
        }
    }

    /// Where they are on the trip, which way it goes and how near that is to be.
    fn look(&mut self, camera: &Camera, edges: [f64; 4], lies: impl Fn(f64) -> f64, now: f64, at_once: bool) {
        let Some(trip) = &self.trip else { return };
        let (waits, course) = (self.waits, trip.course);
        // (one from before the start may be of another place)
        let known = trip.here.filter(|h| !(waits && h.old));
        let is_seated = self.drawn.is_some();
        let Some(h) = known.or(trip.clock.filter(|_| waits)) else {
            self.waits &= !is_seated;
            return;
        };
        if waits && (known.is_some() || is_seated) {
            // (they are found: the map goes to them as at first)
            (self.waits, self.walk, self.glide, self.with, self.noted) = (false, None, None, None, None);
        }
        let rides = h.ride || is_seated;
        let free = self.free.0;
        let zoom = if rides {
            self.walk = None;
            ride_zoom(h.span, camera.size.x)
        } else {
            let ahead = || seen_ahead(camera, h.at, edges, free, lies(WALK));
            let zoom = self.walk_zoom(h.bend, free, now, ahead);
            if self.is_deep {
                zoom.max(LEVEL)
            } else {
                zoom
            }
        };
        self.usual = zoom;
        let near = (zoom + self.nearer).clamp(crate::touch::LEAST_ZOOM, crate::touch::MOST_ZOOM);
        let compass = self.compass.filter(|k| {
            self.trusts = k.spread <= if self.trusts { 50. } else { 40. };
            self.trusts || h.bearing.is_none() && !h.old
        });
        // (where they are not yet, it does not matter how they hold the phone)
        let way = if self.waits { None } else { heading(rides, course, compass) };
        let turn = target(rides, h.bearing, way);
        let Some(g) = &mut self.glide else {
            let place = Fixes::new(mercator(h.at[1], h.at[0]), now);
            self.glide = Some(Glide::new(Some(place), turn.map_or(camera.bearing, |t| t.0), near, rides));
            self.noted = Some((h.fix, h.at, now));
            return;
        };
        if let Some((deg, slack)) = turn {
            g.turn(deg, slack, rides);
        }
        g.lie(near, now, at_once);
        self.due = self.due.into_iter().chain(g.other.map(|o| o.1 + LASTS)).min_by(f64::total_cmp);
        self.note(h.at, h.fix, h.speed, h.acc, now);
    }

    /// As close as shows the next bend of the way, once: it does not go in and out from bend to bend. Not while the sheet is on its way. Where more is
    /// clearly free later, it is chosen once more, so that a sheet pulled up and let down again changes nothing.
    fn walk_zoom(&mut self, bend: Option<f64>, free: f64, now: f64, ahead: impl Fn() -> f64) -> f64 {
        if let Some((zoom, _)) = self.walk.filter(|w| free <= w.1 + MORE) {
            return zoom;
        }
        let settled = self.free.1 + SETTLED;
        if bend.is_none() || now < settled {
            if bend.is_some() {
                self.due = Some(settled);
            }
            return self.walk.map_or(WALK, |w| w.0);
        }
        let zoom = walk_zoom(bend, ahead());
        self.walk = Some((zoom, free));
        zoom
    }

    /// Takes the camera there. - Returns: whether another frame has to come by itself
    pub(crate) fn go(
        &mut self,
        camera: &mut Camera,
        shot: Shot,
        paces: [f64; 8],
        [now, seconds]: [f64; 2],
        at_once: bool,
    ) -> bool {
        let (dt, was) = (now - self.last, *camera);
        self.last = now;
        match &mut self.with {
            Some(w) if !at_once => w.go(shot, dt, seconds),
            _ => self.with = Some(With::new(camera, shot, paces)),
        }
        let Some(with) = &mut self.with else { return false };
        if at_once {
            with.off = Default::default();
        }
        with.lay(camera);
        let points = (camera.middle - was.middle).length() * camera.world();
        if points > 0.03 || (camera.zoom - was.zoom).abs() > 1e-4 || short(camera.bearing - was.bearing).abs() > 0.005 {
            self.moved = now;
        }
        let stood = now - self.moved > if self.drawn.is_some() { STANDS } else { 0. };
        !(stood && with.is_there(camera) && self.glide.as_ref().is_none_or(|g| g.is_still(now)))
    }
}

/// Which way to turn the map. On a ride, the way the fixes go: the compass says where the phone points, not where the vehicle goes. On foot the
/// compass, drawn towards the direction they walk as much as each is sure; where the two disagree by more than 60°, they look elsewhere than they go, and
/// the map turns with the phone.
fn heading(rides: bool, course: Option<Facing>, compass: Option<Facing>) -> Option<Facing> {
    let (Some(k), Some(c), false) = (course, compass, rides) else { return compass.filter(|_| !rides).or(course) };
    let by = short(k.deg - c.deg);
    if by.abs() > 60. {
        return Some(c);
    }
    let [wc, wk] = [c, k].map(|f| f.spread.max(1.).powi(-2));
    Some(Facing { deg: c.deg + by * wk / (wc + wk), spread: c.spread.min(k.spread) })
}
/// The bearing to turn to, and how far that has to have changed before the map begins to turn: on a ride the way the line goes there (steadier than the
/// fixes); on foot the compass, calmer the less sure it is; else the way the line goes.
fn target(rides: bool, line: Option<f64>, way: Option<Facing>) -> Option<(f64, f64)> {
    match (line, way) {
        (Some(b), _) if rides => Some((b, 3.)),
        (_, Some(w)) => Some((w.deg, (w.spread / 3.).max(6.))),
        (line, None) => line.map(|b| (b, 5.)),
    }
}
/// On a short ride of up to four stops, as close as shows the whole of it.
fn ride_zoom(span: Option<(f64, usize)>, width: f64) -> f64 {
    let span = span.filter(|(m, stops)| *stops <= 4 && (50. ..=1600.).contains(m));
    span.map_or(RIDE, |(m, _)| RIDE + ((width * 2.).min(800.) / m).log2().clamp(-0.55, 1.))
}
/// A little further away than usual, for the next bend to be seen; not so far that the way is no longer one to walk by.
fn walk_zoom(bend: Option<f64>, seen: f64) -> f64 {
    let out = bend.filter(|b| seen > 0. && *b > seen).map_or(0., |b| (b / seen).log2());
    if out <= 1. {
        WALK - out
    } else {
        WALK
    }
}
/// Metres of the way ahead that are seen on foot.
fn seen_ahead(camera: &Camera, at: Place, edges: [f64; 4], free: f64, pitch: f64) -> f64 {
    let middle = mercator(at[1], at[0]);
    let mut covered = edges;
    covered[1] += free * (2. * DOWN - 1.);
    let there = Camera { middle, zoom: WALK, bearing: 0., pitch, covered, ..*camera };
    let top = DVec2::new(there.centre().x, edges[1] + free * TOP);
    there.place(top).map_or(0., |p| (p - middle).length() * metres(middle))
}

#[cfg(test)]
mod tests;
