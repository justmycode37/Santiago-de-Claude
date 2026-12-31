//! One transition per sensor update, refresh or clock tick. The caller keeps the
//! opaque state in RAM. Only geometry has a cache token. Repeating an input after
//! eviction therefore cannot count a fix twice or consume an outstanding request.
mod alerts;
mod display;
mod onward;
mod platforms;
mod walking;

use super::{
    projection::{self, Layouts, Mode, Snap, Step},
    travel, Counts, Departure, Finish, Reached, Route,
};
use crate::geo::{dist_m, Place};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Input {
    id: Option<u64>,
    layout: Option<Vec<Step>>,
    state: Option<String>,
    now: f64,
    version: i64,
    steps: Vec<Live>,
    planned: Option<f64>,
    pace: Option<f64>,
    end: Option<f64>,
    destination: Option<Place>,
    #[serde(default)]
    starts_elsewhere: bool,
    fix: Option<Observation>,
    #[serde(default)]
    recent: Vec<Reading>,
    #[serde(default)]
    vehicle: Vehicle,
    station: Option<Station>,
    restore: Option<Restore>,
    // A station observation or the position on a newly accepted walk.
    anchor: Option<Position>,
    probe: Option<Position>,
    changed_from: Option<usize>,
    // Only enabled by a host with a local walking engine.
    reroute: Option<Walk>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Live {
    t0: Option<f64>,
    t1: Option<f64>,
    walk_ms: Option<f64>,
    walk_rate: Option<f64>,
    unavailable: bool,
    vehicle_km: Option<f64>,
    measured: bool,
    forecast: bool,
    onboard: bool,
    through: bool,
    sequences: Vec<Vec<(i64, usize)>>,
    cancelled: bool,
    skip_from: bool,
    skip_to: bool,
    tight: bool,
    routed: bool,
    final_walk: bool,
    change: bool,
    indoor: bool,
    climbs: bool,
    locked: bool,
    next: Option<usize>,
    via: Option<usize>,
    key: String,
    from: Option<Place>,
    to: Option<Place>,
    own: Option<Place>,
    others: Vec<Place>,
    arrival_key: Option<String>,
    departure_key: Option<String>,
    got: bool,
    seen: Option<f64>,
    rate: Option<f64>,
    eta: Option<f64>,
    calls: Vec<Call>,
}
#[derive(Deserialize)]
struct Call {
    at: Option<f64>,
    dep: Option<f64>,
    #[serde(default)]
    skipped: bool,
}
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Vehicle {
    carried_on: Option<usize>,
    under_way: Option<usize>,
    watched: bool,
    got_off: Option<usize>,
    off_at: Option<f64>,
    off_place: Option<Place>,
    early: Option<usize>,
    early_at: Option<f64>,
    standing: Option<usize>,
    detected: bool,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Station {
    step: usize,
    at: f64,
    goal: Option<String>,
    there: bool,
    elsewhere: bool,
    walked_at: f64,
    advance: Option<StationAdvance>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StationAdvance {
    metres: f64,
    from_km: f64,
    previous: Option<f64>,
}
#[derive(Default, Deserialize)]
#[serde(default)]
struct Restore {
    gone: Option<usize>,
    early: Option<usize>,
    /// The ride they got off where they were to.
    passed: Option<usize>,
    riding: BTreeSet<usize>,
    arrived: bool,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Walk {
    state: Option<String>,
    #[serde(default)]
    margin_s: f64,
}

#[derive(Deserialize, Serialize, Clone, Copy)]
struct Reading {
    ll: Place,
    t: f64,
    acc: f64,
    speed: Option<f64>,
}
#[derive(Deserialize, Clone, Copy)]
struct Observation {
    point: Place,
    acc: f64,
    raw: Reading,
}
#[derive(Serialize, Deserialize, Clone, Copy)]
#[serde(rename_all = "camelCase")]
struct Position {
    i: usize,
    km_in: f64,
}
impl From<Snap> for Position {
    fn from(s: Snap) -> Self {
        Self { i: s.i, km_in: s.km_in }
    }
}
#[derive(Serialize, Deserialize, Clone, Copy, Default)]
#[serde(rename_all = "camelCase")]
struct Track {
    snap: Snap,
    version: i64,
    #[serde(flatten)]
    counts: Counts,
    last_on: Option<Position>,
    arrived: bool,
    missed: Option<usize>,
    aside: f64,
}
#[derive(Default, Deserialize, Serialize)]
struct Memory {
    strayed: Option<Reading>,
    last_on_way: Option<Reading>,
    track: Option<Track>,
    followed: f64,
    jump: Option<projection::Jump>,
    permanent: bool,
    riding: BTreeSet<usize>,
    rolling: BTreeSet<usize>,
    rode_at: BTreeMap<usize, f64>,
    left_platform: BTreeSet<usize>,
    outside: u32,
    below_since: Option<f64>,
    boarding: platforms::Boarding,
    waiting: Option<String>,
    shown: Option<travel::Shown>,
    early: Option<usize>,
    early_at: Option<f64>,
    gone: Option<usize>,
    left_at: Option<f64>,
    reported: Option<usize>,
    last_seen: Option<(usize, f64, f64)>,
    passed: Option<usize>,
    off_at: Option<f64>,
}
#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Effects {
    seen_from: Option<usize>,
    station_walk: Option<(f64, f64)>,
    reached: Vec<(usize, f64)>,
    last_seen: Option<(usize, f64, f64)>,
    strayed: Option<bool>,
    on_way: bool,
    walk: Option<crate::guidance::Decision>,
    eta: Option<Value>,
    walked: Option<usize>,
    unseen: bool,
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
    pub(super) fn advance(mut self) -> Value {
        let Some((id, layout)) = Layouts::get(self.id, self.layout.take()) else { return Value::Null };
        if layout.is_empty() || layout.len() != self.steps.len() {
            return Value::Null;
        }
        let mut m: Memory = match self.state.as_deref() {
            Some(encoded) => match serde_json::from_str(encoded) {
                Ok(s) => s,
                Err(_) => return Value::Null,
            },
            None => Memory::default(),
        };
        let trip = Trip::new(&self, &layout);
        if m.track.is_some_and(|t| t.snap.i >= layout.len()) {
            return Value::Null;
        }
        let mut effects = Effects::default();
        let unchanged = self.changed_from.zip(m.track).is_some_and(|(i, t)| t.snap.i < i)
            && self.fix.is_some_and(|f| f.raw.t == m.followed)
            && trip.usable(&m);
        trip.observe(&mut m, &mut effects);
        if let Some((station, update)) = self.station.as_ref().and_then(|s| s.advance.as_ref().map(|a| (s, a))) {
            let i = station.step;
            if !m.track.is_some_and(|t| t.snap.i == i && !t.arrived && t.missed.is_none()) || trip.ride(i) {
                return Value::Null;
            }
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
            effects.eta = self.steps[i].rate.map(|rate| json!({"step":i,"at":self.now+(l.length()-km)*1e6*rate}));
        } else if let Some(p) = self.probe.filter(|p| p.i < layout.len()) {
            let mut t = trip.at(p.i, p.km_in);
            t.missed = trip.missed(&m, t.snap);
            m.track = Some(t);
        } else if !unchanged {
            trip.follow(&mut m, &mut effects);
        }
        if effects.last_seen.is_some() {
            m.last_seen = effects.last_seen;
        }
        if let Some(i) = self.vehicle.carried_on.filter(|&i| trip.ride(i)) {
            m.riding.insert(i);
        }
        if let Some(w) = &self.reroute {
            let finished = m.permanent || m.track.is_some_and(|t| t.arrived || t.missed.is_some());
            // (a station has them on this walk for a while: what failed isn't asked for again at once)
            let station = m.track.is_some_and(|t| trip.station(t.snap.i).is_some());
            if effects.walk.is_none() || finished {
                effects.walk = Some(
                    crate::guidance::Question {
                        state: w.state.clone(),
                        step: 0,
                        version: self.version,
                        now: self.now,
                        event: crate::guidance::Event::Idle { reset: finished || m.track.is_some() && !station },
                    }
                    .next(),
                );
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
        let view = trip.display(&mut m);
        json!({"id":id, "state":serde_json::to_string(&m).unwrap(), "track":m.track, "permanent":m.permanent,
            "riding":m.riding,"rolling":m.rolling,"early":m.early,"gone":m.gone,"reported":m.reported,
            "passed":m.passed,"boarding":m.boarding.result, "effects":effects, "view":view})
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
            id: None,
            layout: None,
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
