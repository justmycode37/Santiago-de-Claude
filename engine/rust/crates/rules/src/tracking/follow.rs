//! One transition per sensor update, refresh or clock tick. `follow` keeps the memory and the layout.
mod alerts;
mod display;
pub(crate) mod onward;
mod platforms;
mod walking;
pub(crate) use display::View;
pub(crate) use platforms::BoardingAt;

use super::{
    projection::{self, Mode, Snap, Step},
    travel, Counts, Departure, Finish, Reached, Route,
};
use crate::geo::{dist_m, Place};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Default)]
#[cfg_attr(test, derive(Deserialize), serde(default, rename_all = "camelCase"))]
pub(crate) struct Input {
    pub(crate) now: f64,
    pub(crate) version: i64,
    pub(crate) steps: Vec<Live>,
    pub(crate) planned: Option<f64>,
    pub(crate) pace: Option<f64>,
    pub(crate) end: Option<f64>,
    pub(crate) destination: Option<Place>,
    pub(crate) starts_elsewhere: bool,
    pub(crate) fix: Option<Observation>,
    pub(crate) recent: Vec<Reading>,
    pub(crate) vehicle: Vehicle,
    pub(crate) station: Option<Station>,
    pub(crate) restore: Option<Restore>,
    // A station observation or the position on a newly accepted walk.
    pub(crate) anchor: Option<Position>,
    pub(crate) changed_from: Option<usize>,
    // The margin (s) that a walk asked for again has to leave. None: it cannot be asked for.
    pub(crate) reroute: Option<f64>,
}

impl Input {
    /// By when a walk asked for from where they are, in the place of this one, has to be over.
    pub(crate) fn budget(&self, i: usize, margin_s: f64) -> crate::ways::Budget {
        let st = &self.steps[i];
        let departure = st.next.and_then(|n| self.steps.get(n)?.t0);
        crate::ways::budget(self.now, departure, st.change, st.final_walk, margin_s)
    }
}

/// What is known of a step of the journey now. Times in milliseconds.
#[derive(Clone, Default, Deserialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct Live {
    pub(crate) t0: Option<f64>,
    pub(crate) t1: Option<f64>,
    pub(crate) walk_ms: Option<f64>,
    pub(crate) walk_rate: Option<f64>,
    pub(crate) unavailable: bool,
    pub(crate) vehicle_km: Option<f64>,
    pub(crate) measured: bool,
    pub(crate) forecast: bool,
    pub(crate) onboard: bool,
    pub(crate) through: bool,
    /// The vehicles of a ride that goes on under other numbers, in order.
    pub(crate) legs: Vec<Leg>,
    pub(crate) cancelled: bool,
    pub(crate) skip_from: bool,
    pub(crate) skip_to: bool,
    pub(crate) tight: bool,
    pub(crate) routed: bool,
    pub(crate) final_walk: bool,
    pub(crate) change: bool,
    pub(crate) indoor: bool,
    pub(crate) climbs: bool,
    pub(crate) locked: bool,
    pub(crate) next: Option<usize>,
    /// Of a walk to or from a via. Of a change: the stations its walks lead to.
    pub(crate) side: Option<crate::timeline::Side>,
    pub(crate) stations: Vec<String>,
    pub(crate) key: String,
    pub(crate) from: Option<Place>,
    pub(crate) to: Option<Place>,
    pub(crate) own: Option<Place>,
    pub(crate) others: Vec<Place>,
    pub(crate) arrival_key: Option<String>,
    pub(crate) departure_key: Option<String>,
    pub(crate) calls: Vec<Call>,
    /// Of a ride: its line, and that the times of its vehicle are told live.
    pub(crate) line: Option<String>,
    pub(crate) live: bool,
    /// Of a walk that was asked for again from where they were: what is left of it.
    pub(crate) pieces: Vec<crate::tracking::Piece>,
    // What the following itself has found out about the step.
    /// The ride that a walk to or from a via goes on with.
    #[serde(skip)]
    pub(crate) via: Option<usize>,
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub(crate) got: bool,
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub(crate) seen: Option<f64>,
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub(crate) rate: Option<f64>,
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub(crate) eta: Option<f64>,
}
#[derive(Clone, Default, Deserialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct Leg {
    /// "trip|date", and the number of the stop where they get off it.
    pub(crate) key: String,
    pub(crate) to: i32,
    pub(crate) cancelled: bool,
    pub(crate) stops: Vec<LegStop>,
    /// When it gets there by what was heard last, and when that was.
    pub(crate) end: Option<f64>,
    pub(crate) heard: Option<f64>,
    /// Its vehicle is seen or foretold, and its times were live when the journey was planned.
    pub(crate) live: bool,
    pub(crate) planned_live: bool,
}
/// A stop of a vehicle: its number there, and which call of the step it is.
#[derive(Clone, Copy, Deserialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct LegStop {
    pub(crate) seq: i32,
    pub(crate) call: usize,
}
#[derive(Clone, Deserialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct Call {
    pub(crate) at: Option<f64>,
    pub(crate) dep: Option<f64>,
    #[serde(default)]
    pub(crate) skipped: bool,
    pub(crate) station: Option<String>,
}
#[derive(Default)]
#[cfg_attr(test, derive(Deserialize), serde(default, rename_all = "camelCase"))]
pub(crate) struct Vehicle {
    pub(crate) carried_on: Option<usize>,
    pub(crate) under_way: Option<usize>,
    pub(crate) watched: bool,
    pub(crate) got_off: Option<usize>,
    pub(crate) off_at: Option<f64>,
    pub(crate) off_place: Option<Place>,
    pub(crate) early: Option<usize>,
    pub(crate) early_at: Option<f64>,
    pub(crate) standing: Option<usize>,
    pub(crate) detected: bool,
}
#[derive(Clone)]
#[cfg_attr(test, derive(Deserialize), serde(rename_all = "camelCase"))]
pub(crate) struct Station {
    pub(crate) step: usize,
    pub(crate) at: f64,
    pub(crate) goal: Option<String>,
    pub(crate) there: bool,
    pub(crate) elsewhere: bool,
    pub(crate) walked_at: f64,
    pub(crate) advance: Option<StationAdvance>,
}
#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Deserialize), serde(rename_all = "camelCase"))]
pub(crate) struct StationAdvance {
    pub(crate) metres: f64,
    pub(crate) from_km: f64,
    pub(crate) previous: Option<f64>,
}
/// What the app kept over its own end.
#[derive(Clone, Default)]
#[cfg_attr(test, derive(Deserialize), serde(default))]
pub(crate) struct Restore {
    pub(crate) gone: Option<usize>,
    pub(crate) early: Option<usize>,
    /// The ride they got off where they were to.
    pub(crate) passed: Option<usize>,
    pub(crate) riding: BTreeSet<usize>,
    pub(crate) arrived: bool,
}
/// A fix as the phone gave it.
#[derive(Clone, Copy, Debug, Serialize)]
#[cfg_attr(test, derive(Deserialize))]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct Reading {
    pub(crate) ll: Place,
    pub(crate) t: f64,
    pub(crate) acc: f64,
    pub(crate) speed: Option<f64>,
}
#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Deserialize))]
pub(crate) struct Observation {
    pub(crate) point: Place,
    pub(crate) acc: f64,
    pub(crate) raw: Reading,
}
#[derive(Clone, Copy, Debug, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[cfg_attr(test, derive(Deserialize))]
#[serde(rename_all = "camelCase")]
pub(crate) struct Position {
    pub(crate) i: usize,
    pub(crate) km_in: f64,
}
impl From<Snap> for Position {
    fn from(s: Snap) -> Self {
        Self { i: s.i, km_in: s.km_in }
    }
}
#[derive(Clone, Copy, Default)]
#[cfg_attr(test, derive(Serialize), serde(rename_all = "camelCase"))]
pub(crate) struct Track {
    pub(crate) snap: Snap,
    version: i64,
    #[cfg_attr(test, serde(flatten))]
    pub(crate) counts: Counts,
    last_on: Option<Position>,
    pub(crate) arrived: bool,
    pub(crate) missed: Option<usize>,
    pub(crate) aside: f64,
}
#[derive(Clone, Default)]
pub(crate) struct Memory {
    pub(crate) guide: crate::guidance::State,
    strayed: Option<Reading>,
    last_on_way: Option<Reading>,
    pub(crate) track: Option<Track>,
    followed: f64,
    jump: Option<projection::Jump>,
    pub(crate) permanent: bool,
    pub(crate) riding: BTreeSet<usize>,
    pub(crate) rolling: BTreeSet<usize>,
    rode_at: BTreeMap<usize, f64>,
    left_platform: BTreeSet<usize>,
    outside: u32,
    below_since: Option<f64>,
    pub(crate) boarding: platforms::Boarding,
    waiting: Option<String>,
    shown: Option<travel::Shown>,
    pub(crate) early: Option<usize>,
    early_at: Option<f64>,
    pub(crate) gone: Option<usize>,
    left_at: Option<f64>,
    pub(crate) reported: Option<usize>,
    pub(crate) last_seen: Option<(usize, f64, f64)>,
    pub(crate) passed: Option<usize>,
    off_at: Option<f64>,
}
impl Memory {
    /// For fixes that are judged from the start. What the vehicle's tracker said before is no news.
    pub(crate) fn afresh(&self) -> Self {
        Self { last_seen: self.last_seen, early_at: self.early_at, ..Self::default() }
    }
    /// The same by a clock that is `by` (ms) further on. Where a position last had them stays: by the clock alone they would be on the way.
    pub(crate) fn moved(&self, by: f64) -> Self {
        let moved = |r: Option<Reading>| r.map(|r| Reading { t: r.t + by, ..r });
        Self {
            last_seen: self.last_seen.map(|(i, km, t)| (i, km, t + by)),
            strayed: moved(self.strayed),
            last_on_way: moved(self.last_on_way),
            ..self.afresh()
        }
    }
}
/// What a transition found out about the steps, and what it asks for.
#[derive(Default)]
#[cfg_attr(test, derive(Serialize), serde(rename_all = "camelCase"))]
pub(crate) struct Effects {
    pub(crate) seen_from: Option<usize>,
    pub(crate) station_walk: Option<(f64, f64)>,
    pub(crate) reached: Vec<(usize, f64)>,
    pub(crate) last_seen: Option<(usize, f64, f64)>,
    pub(crate) strayed: Option<bool>,
    pub(crate) on_way: bool,
    pub(crate) walk: Option<crate::guidance::Decision>,
    pub(crate) eta: Option<(usize, f64)>,
    pub(crate) walked: Option<usize>,
    pub(crate) unseen: bool,
}

struct Trip<'a> {
    input: &'a Input,
    layout: &'a [Step],
    total: f64,
    end: Option<Place>,
    last_ride: Option<usize>,
    clock: Option<travel::Timed>,
    live: bool,
}
impl Input {
    /// None: the steps are not those of the layout.
    pub(crate) fn advance(&self, layout: &[Step], m: &mut Memory) -> Option<(Effects, View)> {
        if layout.is_empty() || layout.len() != self.steps.len() || m.track.is_some_and(|t| t.snap.i >= layout.len()) {
            return None;
        }
        let trip = Trip::new(self, layout);
        let mut effects = Effects::default();
        let unchanged = self.changed_from.zip(m.track).is_some_and(|(i, t)| t.snap.i < i)
            && self.fix.is_some_and(|f| f.raw.t == m.followed)
            && trip.usable(m);
        trip.observe(m, &mut effects);
        let walks = |s: &&Station| {
            m.track.is_some_and(|t| t.snap.i == s.step && !t.arrived && t.missed.is_none()) && !trip.ride(s.step)
        };
        let station = self.station.as_ref().filter(walks);
        if let Some((station, update)) = station.and_then(|s| Some((s, s.advance?))) {
            let i = station.step;
            let l = &layout[i];
            let km = if station.there && m.boarding.result.ride == Some(i + 1) {
                l.length()
            } else {
                (update.from_km + update.metres / 1000.).clamp(0., l.length())
            };
            m.track = Some(trip.at(i, km));
            m.jump = None;
            effects.last_seen = Some((i, km, trip.now()));
            effects.station_walk = Some(match update.previous.filter(|p| (p - update.metres).abs() < 2.) {
                Some(p) => (p, station.walked_at),
                None => (update.metres, trip.now()),
            });
            effects.eta = self.steps[i].rate.map(|rate| (i, self.now + (l.length() - km) * 1e6 * rate));
        } else if !unchanged {
            trip.follow(m, &mut effects);
        }
        if effects.last_seen.is_some() {
            m.last_seen = effects.last_seen;
        }
        if let Some(i) = self.vehicle.carried_on.filter(|&i| trip.ride(i)) {
            m.riding.insert(i);
        }
        if self.reroute.is_some() {
            let finished = m.permanent || m.track.is_some_and(|t| t.arrived || t.missed.is_some());
            // (a station has them on this walk for a while: what failed isn't asked for again at once)
            let station = m.track.is_some_and(|t| trip.station(t.snap.i).is_some());
            if effects.walk.is_none() || finished {
                let reset = finished || m.track.is_some() && !station;
                let idle = crate::guidance::Event::Idle { reset };
                effects.walk = Some(m.guide.next(0, self.version, self.now, idle));
            }
        }
        if let Some(f) = self.fix {
            if let Some(away) = effects.strayed {
                m.strayed = away.then_some(f.raw);
            }
            if effects.on_way {
                m.last_on_way = Some(f.raw)
            }
        }
        let view = trip.display(m);
        Some((effects, view))
    }
}

impl<'a> Trip<'a> {
    fn new(input: &'a Input, layout: &'a [Step]) -> Self {
        let first = input.steps.iter().find_map(|s| s.t0);
        let end = input.end.or_else(|| input.steps.iter().rev().find_map(|s| s.t1)).or(first);
        let live = first.zip(end).is_some_and(|(a, b)| {
            crate::live::active(input.now / 1000., a.min(input.planned.unwrap_or(a)) / 1000., b / 1000.)
        });
        let clock = travel::Clock {
            now: input.now,
            steps: input
                .steps
                .iter()
                .zip(layout)
                .map(|(s, l)| travel::Step {
                    t0: s.t0,
                    t1: s.t1,
                    walk_ms: s.walk_ms,
                    vehicle_km: s.vehicle_km,
                    length: l.length(),
                })
                .collect(),
        }
        .timed();
        Self {
            input,
            layout,
            clock,
            live,
            total: layout.last().map_or(0., |l| l.start + l.length()),
            end: layout.iter().rev().find_map(Step::end),
            last_ride: layout.iter().rposition(Step::ride),
        }
    }
    fn ride(&self, i: usize) -> bool {
        self.layout.get(i).is_some_and(Step::ride)
    }
    fn now(&self) -> f64 {
        self.input.now
    }
    fn age(&self) -> f64 {
        self.input.fix.map_or(f64::INFINITY, |f| (self.now() - f.raw.t).max(0.))
    }
    fn observed_staying(&self) -> bool {
        self.input.vehicle.watched
            && self.input.vehicle.carried_on.is_none()
            && self.age() <= 10_000.
            && self.input.fix.is_some_and(|f| f.raw.acc <= 30. && f.raw.speed.unwrap_or_default() < 3.5)
    }
    fn station(&self, i: usize) -> Option<&Station> {
        self.input.station.as_ref().filter(|s| {
            s.step == i
                && self.now() - s.at < 3000.
                && s.goal.as_deref() == self.input.steps.get(i + 1).filter(|_| self.ride(i + 1)).map(|s| s.key.as_str())
        })
    }
    fn inside(&self, i: usize) -> bool {
        self.station(i).is_some_and(|s| self.now() - s.walked_at < 30_000.)
    }
    fn departed(&self, i: usize) -> bool {
        self.ride(i + 1)
            && self.input.steps[i + 1]
                .t0
                .is_some_and(|t| self.now() > t + 60_000. || self.now() >= t && self.input.steps[i + 1].measured)
    }
    fn below(&self, t: Track) -> bool {
        let s = t.snap;
        !t.counts.off && !t.arrived && self.input.steps[s.i].indoor && self.layout[s.i].below(s.km_in)
    }
    fn usable(&self, m: &Memory) -> bool {
        self.input.fix.is_some_and(|f| {
            self.age() < f64::from(super::FRESH_FIX_MS) && f.raw.acc < f64::from(super::USABLE_FIX_M)
                || self.age() < 900_000.
                    && m.track.is_some_and(|t| {
                        let i = t.snap.i;
                        (self.below(t) && !self.departed(i) || self.inside(i))
                            && self.input.vehicle.under_way != Some(i + 1)
                            && m.passed.is_none_or(|k| k < i)
                    })
        })
    }
    fn at(&self, i: usize, km: f64) -> Track {
        let snap = Snap { i, km_in: km, km: self.layout[i].start + km, ..Snap::default() };
        Track {
            snap,
            version: self.input.version,
            counts: Counts { on_route: true, ..Counts::default() },
            last_on: Some(snap.into()),
            ..Track::default()
        }
    }
    fn arrival(&self, d: f64, cost: f64) -> Track {
        let i = self.layout.len() - 1;
        let mut t = self.at(i, 0.);
        t.snap.km = self.total;
        t.snap.d = d;
        t.snap.cost = cost;
        t.arrived = true;
        t
    }
    fn observe(&self, m: &mut Memory, e: &mut Effects) {
        if let Some(r) = &self.input.restore {
            m.permanent |= r.arrived;
            m.riding.extend(r.riding.iter().copied().filter(|&i| self.ride(i)));
            m.early = r.early.filter(|&i| self.ride(i));
            m.gone = r.gone.filter(|&i| self.ride(i));
            m.reported = m.gone;
            m.passed = r.passed.filter(|&i| self.ride(i));
            m.left_at = m.gone.and_then(|i| self.input.steps[i].t0);
        }
        if let Some(p) = self.input.anchor.filter(|p| p.i < self.layout.len()) {
            m.track = Some(self.at(p.i, p.km_in.clamp(0., self.layout[p.i].length().max(0.))));
            m.jump = None;
        }
        if let Some(t) = m.track.as_mut().filter(|t| t.version != self.input.version) {
            m.jump = None;
            if self.input.changed_from.is_some_and(|i| t.snap.i < i) {
                t.version = self.input.version;
            }
        }
        let v = &self.input.vehicle;
        if v.detected || v.carried_on.is_some() {
            m.early = None;
        } else if v.early_at.is_some() && v.early_at != m.early_at {
            m.early = v.early.filter(|&i| self.ride(i));
            m.early_at = v.early_at;
        }
        if m.passed.is_some() && m.passed == v.carried_on && v.got_off.is_none() {
            m.passed = None;
            m.off_at = None;
        }
        if let Some(i) = v.got_off.filter(|&i| {
            self.ride(i) && m.passed.is_none_or(|p| p < i) && !m.permanent && m.track.is_none_or(|t| t.snap.i <= i)
        }) {
            m.passed = Some(i);
            m.off_at = v.off_at.or(Some(self.now()));
            if i + 1 < self.layout.len() {
                e.last_seen = Some((i + 1, 0., self.now()));
            }
            let elsewhere = self.age() <= 20_000.
                && self
                    .input
                    .fix
                    .zip(self.end)
                    .is_some_and(|(f, end)| f.raw.acc <= 50. && dist_m(f.raw.ll, end) > 300. + f.raw.acc);
            if !elsewhere
                && self.last_ride == Some(i)
                && self.layout.get(i + 1).is_none_or(|s| self.total - s.start < 0.025)
            {
                m.permanent = true;
                m.track = Some(self.arrival(0., 0.));
            }
        }
    }
    fn follow(&self, m: &mut Memory, e: &mut Effects) {
        let Some(f) = self.input.fix.filter(|_| self.live && self.usable(m)) else {
            if m.permanent && self.live {
                m.track = Some(self.arrival(0., 0.));
                return;
            }
            let next = m.passed.and_then(|i| i.checked_add(1)).filter(|&i| {
                self.live && i < self.layout.len() && !self.ride(i) && self.clock.is_none_or(|c| !c.ended && c.i <= i)
            });
            m.track = next.map(|i| self.at(i, 0.));
            e.unseen = m.track.is_some();
            return;
        };
        let prev = m.track.filter(|t| !t.counts.off && t.version == self.input.version);
        let v = &self.input.vehicle;
        let range = projection::Request {
            first: 0,
            now: self.now(),
            point: f.point,
            departures: self.input.steps.iter().map(|s| s.t0).collect(),
            reference: self.clock.map_or(0., |c| self.layout[c.i].start + c.km_in),
            reach: None,
            fix: Some(projection::Fix {
                at: f.raw.t,
                before: m.followed,
                acc: f.acc,
                raw_acc: f.raw.acc,
                jump: m.jump,
                previous: prev.map(|t| projection::Previous { i: t.snap.i, km: t.snap.km }),
                vehicle: Some(projection::Vehicle {
                    under_way: v.under_way,
                    carried_on: v.carried_on,
                    got_off: m.passed,
                    off_at: m.off_at,
                    speed: f.raw.speed,
                }),
            }),
        }
        .project(self.layout);
        let Some(mut s) = range.best else {
            m.track = None;
            return;
        };
        m.jump = range.jump;
        m.followed = range.at.unwrap_or(m.followed);
        if m.permanent {
            m.track = Some(self.arrival(s.d, s.cost));
            return;
        }
        let raw = f.raw;
        let end_m = self.end.map(|p| dist_m(raw.ll, p));
        let destination_m = self.input.destination.map(|p| dist_m(raw.ll, p));
        if let Some(i) = m.early {
            let moving = raw.speed.unwrap_or_default() >= 3.5;
            if raw.acc <= 30.
                && !moving
                && self.last_ride == Some(i)
                && [end_m, destination_m].into_iter().flatten().any(|d| d < raw.acc.max(25.))
            {
                m.early = None;
                m.permanent = true;
                m.track = Some(self.arrival(0., 0.));
                return;
            }
            if s.i > i && s.d <= 50. || moving && raw.acc <= 30. {
                m.early = None;
            }
        }
        let alight = (!range.carried).then(|| self.alight(m, s, f.point, range.walk_tol)).flatten();
        if let Some(on) = alight.and_then(|a| a.snap) {
            s = on;
        }
        self.station_progress(m, prev, &mut s, f, &range);
        let waiting = m.boarding.result.ride.is_some_and(|r| s.i == r || self.input.steps[s.i].next == Some(r));
        if waiting && !self.ride(s.i) {
            let l = &self.layout[s.i];
            s = l.snap(s.i, l.length(), l.end().map_or(0., |p| dist_m(p, f.point)));
        }
        let below = self.hold_below(m, prev, &mut s, f, &range, waiting);
        let l = &self.layout[s.i];
        let st = &self.input.steps[s.i];
        let tol = if !l.ride() && st.routed && !s.guess { range.walk_tol } else { range.tol };
        let platform = self.to_platform(s, f.point);
        let boarding = waiting || platform <= tol || alight.is_some_and(|a| a.same);
        let on_platform = boarding || alight.is_some();
        let near = if waiting || below {
            0.
        } else {
            s.d.min(range.free_d.unwrap_or(f64::INFINITY)).min(platform).min(alight.map_or(f64::INFINITY, |a| a.d))
        };
        let aside = if !waiting && s.d > 30. && alight.is_some_and(|a| a.snap.is_some() && !(boarding && a.flat)) {
            s.d
        } else {
            0.
        };
        let finish = Finish {
            left_km: self.total - s.km + aside / 1000.,
            final_walk: self.input.steps.iter().any(|s| s.final_walk),
            past_rides: self.last_ride.is_none_or(|i| i < s.i),
            last_ride_left_km: (self.last_ride == Some(s.i)).then_some(l.length() - s.km_in),
            until_arrival: self.last_ride.and_then(|i| self.input.steps[i].t1).map(|at| at - self.now()),
            destination_m,
            end_m,
            ride_speed: raw.speed.filter(|_| l.ride()),
        };
        let (mut counts, track, arrived, permanent) = Route {
            previous: m.track.map(|t| t.counts),
            fresh: range.fresh,
            at: raw.t,
            raw_acc: raw.acc,
            tol,
            near,
            starts_elsewhere: self.input.starts_elsewhere,
            left_early: m.early.is_some(),
            finish,
        }
        .decide();
        if !track {
            m.track = None;
            return;
        }
        if counts.on_route && !boarding && !below && m.early.is_none() && !l.ride() {
            let hold = self.walk(m, e, s, f, range.fresh, tol);
            counts.off &= !hold;
        }
        let last_on = if s.d <= tol || on_platform { Some(s.into()) } else { m.track.and_then(|t| t.last_on) };
        let mut t = Track { snap: s, counts, version: self.input.version, aside, last_on, ..Track::default() };
        if counts.off {
            let first = last_on.map_or(0, |p| p.i);
            if range.fresh {
                e.seen_from = Some(first);
                if raw.acc <= 150. {
                    e.strayed = Some(true)
                }
            }
            if self.age() <= 20_000. && raw.acc <= 150. {
                if let Some(i) = (first..self.layout.len()).find(|&i| self.ride(i) && !m.riding.contains(&i)) {
                    let r = &self.input.steps[i];
                    if v.carried_on != Some(i) && r.measured && r.t0.is_some_and(|at| self.now() >= at + 90_000.) {
                        t.missed = Some(i);
                        m.reported = Some(i);
                        m.gone = Some(i);
                        m.left_at = r.t0;
                    }
                }
            }
            m.track = Some(t);
            return;
        }
        if range.fresh {
            self.rolling(m, s);
            if s.d <= tol && alight.is_none() {
                self.note_arrival(m, s);
            }
            self.reach(e, s, f.point, s.d <= tol || on_platform);
        }
        if arrived {
            t = self.arrival(s.d, s.cost);
            t.counts.off_count = counts.off_count;
            t.counts.on_route = counts.on_route;
            t.last_on = last_on;
            m.permanent = permanent;
        } else {
            t.missed = self.missed(m, s);
        }
        if arrived || self.age() <= 20_000. && raw.acc <= 150. {
            m.reported = t.missed;
            let was = m.gone;
            m.gone = t.missed.filter(|&i| {
                self.input.steps[i].measured
                    || self.still_gone(m, i)
                    || self.input.steps[i].t0.is_some_and(|at| self.now() >= at + 480_000.)
            });
            if m.gone != was || m.left_at.is_none() || !m.gone.is_some_and(|i| self.still_gone(m, i)) {
                m.left_at = m.gone.and_then(|i| self.input.steps[i].t0);
            }
        }
        if raw.acc <= 150. && (range.fresh || t.missed.is_some()) {
            e.strayed = Some(t.missed.is_some());
        }
        if self.age() <= 15_000. && raw.acc <= 50. && (!t.snap.guess || !self.ride(t.snap.i)) {
            e.last_seen = Some((t.snap.i, t.snap.km_in, raw.t));
        }
        if self.age() <= 20_000. {
            e.on_way = t.counts.on_route && raw.acc <= 150.;
            for i in 0..=t.snap.i {
                if self.ride(i)
                    && self.now() >= self.input.steps[i].t0.unwrap_or_default()
                    && (t.snap.i > i || self.moved(m, i, t.snap.km_in))
                {
                    m.riding.insert(i);
                }
            }
        }
        m.track = Some(t);
    }
    fn reach(&self, e: &mut Effects, s: Snap, p: Place, on_it: bool) {
        e.seen_from = Some(s.i);
        let Some(i) = s.i.checked_sub(usize::from(!self.ride(s.i))) else { return };
        let st = &self.input.steps[i];
        if st.got || !self.ride(i) && !on_it {
            return;
        }
        let Some(end) = st.to else { return };
        let q = Reached {
            at: self.now(),
            scheduled: st.t1,
            seen: st.seen,
            along_km: if i == s.i { self.layout[i].length() - s.km_in } else { s.km_in },
            end_km: dist_m(p, end) / 1000.,
            train: self.layout[i].train(),
            walked: !self.ride(i),
        };
        if let Some(at) = q.reached() {
            e.reached.push((i, at));
        }
    }
    fn still_gone(&self, m: &Memory, i: usize) -> bool {
        m.gone == Some(i) && m.left_at.zip(self.input.steps[i].t0).is_some_and(|(was, t)| t <= was + 60_000.)
    }
    fn kept_missed(&self, m: &Memory) -> Option<usize> {
        m.gone.filter(|&i| {
            self.input.vehicle.carried_on != Some(i)
                && self.input.steps.get(i).and_then(|s| s.t0).is_some_and(|t| self.now() >= t + 90_000.)
        })
    }
    fn missed(&self, m: &Memory, s: Snap) -> Option<usize> {
        if self.age() > 20_000. {
            return self.kept_missed(m);
        }
        let st = &self.input.steps[s.i];
        let at_stop = if self.ride(s.i) { Some(s.i) } else { st.next.or(st.via) };
        let i = at_stop.or_else(|| self.input.steps.get(s.i + 1)?.via).filter(|&i| self.ride(i))?;
        let r = &self.input.steps[i];
        let q = Departure {
            age: self.age(),
            late: self.now() - r.t0?,
            aboard: self.input.vehicle.carried_on == Some(i) || r.through || (s.i == i && self.moved(m, i, s.km_in)),
            measured: r.measured || self.still_gone(m, i),
            forecast: r.forecast,
            vehicle_km: r.vehicle_km,
            stop_km: if i == s.i { Some(0.) } else { at_stop.map(|_| self.layout[s.i].length() - s.km_in) },
            reported: m.reported == Some(i),
            watched: self.observed_staying(),
            walking_to_local: s.i < i && !self.layout[i].train(),
            speed: self.input.fix.and_then(|f| f.raw.speed),
        };
        q.missed().then_some(i)
    }
}
