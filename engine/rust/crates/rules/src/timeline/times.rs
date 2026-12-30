use super::*;

pub(super) fn minute(t: f64) -> f64 {
    (t / 60.).round() * 60.
}

/// A current step. Seconds throughout. Hosts sample GPS and clocks and
/// supply the last known ride times, including for a detached list row.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase")]
pub(super) struct Frame {
    pub(super) kind: Kind,
    pub(super) via: Option<Side>,
    #[serde(default)]
    pub(super) stops: Vec<Station>,
    pub(super) off: Option<Station>,
    pub(super) on: Option<Station>,
    #[serde(default)]
    pub(super) stations: Vec<String>,
    #[serde(default)]
    pub(super) minutes: i32,
    pub(super) anchors: Option<Vec<Anchor>>,
    pub(super) t0: Option<f64>,
    pub(super) t1: Option<f64>,
    pub(super) arrival: Option<f64>,
    pub(super) departure: Option<f64>,
    pub(super) walk_s: Option<f64>,
    #[serde(default)]
    pub(super) wait_s: f64,
    #[serde(default)]
    pub(super) final_walk: bool,
    pub(super) planned_end: Option<f64>,
    pub(super) free_at: Option<f64>,
    #[serde(default)]
    pub(super) shift: f64,
    #[serde(default)]
    pub(super) previous_shift: f64,
    pub(super) eta: Option<f64>,
    pub(super) got: Option<f64>,
    pub(super) point: Option<Point>,
    #[serde(default)]
    pub(super) stop_km: Vec<f64>,
    #[serde(default)]
    pub(super) moved: bool,
    pub(super) seen: Option<f64>,
    /// The ends of a ride, where the row of a via is asked for.
    pub(super) board: Option<End>,
    pub(super) alight: Option<End>,
}

impl Frame {
    pub(super) fn change_at(&self, id: &str) -> bool {
        self.kind == Kind::Change
            && !id.is_empty()
            && (self.off.iter().chain(&self.on).any(|c| !c.skipped && c.id == id)
                || self.stations.iter().any(|s| s == id))
    }
    fn before(&self, id: &str) -> bool {
        self.minutes == 0 || self.off.as_ref().is_some_and(|s| s.id == id)
    }
    fn duration(&self) -> f64 {
        self.walk_s.unwrap_or(f64::from(self.minutes) * 60.)
    }
    fn visits<'a>(&'a self, vias: &'a [Via]) -> impl Iterator<Item = (&'a Via, Option<usize>)> + 'a {
        vias.iter().enumerate().filter_map(move |(i, v)| match &self.anchors {
            None => (i == 0).then_some((v, None)),
            Some(a) => a.iter().find(|x| x.n == vias.len() - i).map(|x| (v, x.stop)),
        })
    }
    fn stop_stay(&self, vias: &[Via], k: usize) -> f64 {
        self.visits(vias).filter(|(_, s)| *s == Some(k)).map(|(v, _)| v.stay_s).sum()
    }
    fn stay(&self, vias: &[Via]) -> f64 {
        self.visits(vias).next().map_or(0., |(v, _)| v.stay_s)
    }
    fn change_stay(&self, vias: &[Via]) -> (f64, f64, bool) {
        let (mut stay, mut before, mut after) = (0., 0., false);
        for (v, _) in self.visits(vias) {
            if self.change_at(&v.station) {
                stay += v.stay_s;
                after = !self.before(&v.station);
                if !after {
                    before += v.stay_s;
                }
            }
        }
        (stay, before, after && stay > 0.)
    }
    fn walked_to(&self, before: f64, off: f64, end: f64) -> f64 {
        if before > 0. && self.got.is_none() {
            end.max(off + before + self.duration())
        } else {
            end
        }
    }
    fn end(&self, i: usize, place: Option<usize>, now: f64) -> Option<f64> {
        if !self.moved && self.got.is_some() {
            return self.got;
        }
        let still = if self.got.is_some() || place.is_some_and(|p| p <= i) { Some(now) } else { self.seen };
        self.t1.map(|t| still.map_or(t, |s| t.max(s)))
    }
}

pub(super) fn single(frames: &[Frame], station: &str) -> Option<(usize, Option<usize>)> {
    for side in [Side::To, Side::From] {
        if let Some(i) = frames.iter().position(|s| s.via == Some(side)) {
            return Some((i, None));
        }
    }
    if !station.starts_with("st:") {
        return None;
    }
    if let Some(i) = frames.iter().position(|s| s.change_at(station)) {
        return Some((i, None));
    }
    frames
        .iter()
        .enumerate()
        .find_map(|(i, s)| s.stops.iter().position(|c| !c.skipped && c.id == station).map(|k| (i, Some(k))))
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Clock {
    steps: Vec<Frame>,
    vias: Vec<Via>,
    place: Option<usize>,
    now: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Time {
    t0: Option<f64>,
    t1: Option<f64>,
    shift: f64,
    end: Option<f64>,
    onward: Option<usize>,
    via_spare: Option<f64>,
}

impl Clock {
    pub(super) fn retime(mut self) -> Vec<Time> {
        let mut out = Vec::new();
        let mut end = None;
        let mut there = None;
        for i in 0..self.steps.len() {
            let (previous, rest) = self.steps.split_at_mut(i);
            let s = &mut rest[0];
            let prev = previous.last().filter(|s| s.kind == Kind::Ride);
            let mut shift = s.previous_shift;
            match s.kind {
                Kind::Ride => {
                    s.t0 = s.departure;
                    s.t1 = s.arrival;
                    end = s.t1;
                }
                Kind::Change => {
                    s.t0 = s.arrival;
                    s.t1 = s.eta.or_else(|| {
                        if s.minutes > 0 {
                            s.t0.map(|t| t + 60. * f64::from(s.minutes))
                        } else {
                            s.departure
                        }
                    });
                }
                Kind::Walk => {
                    let off = if prev.is_some() { there.or(s.arrival) } else { s.arrival };
                    let from_ride = (s.final_walk || s.via == Some(Side::To)) && s.arrival.is_some();
                    let wait = if s.wait_s == 0. && s.via == Some(Side::To) {
                        prev.map_or(0., |p| p.stop_stay(&self.vias, p.stops.len().saturating_sub(1)))
                    } else {
                        s.wait_s
                    };
                    if let Some(eta) = s.eta {
                        if from_ride {
                            s.t0 = off.map(|t| t + wait)
                        }
                        s.t1 = Some(eta);
                    } else if let Some(t) = there.filter(|_| s.via == Some(Side::From)) {
                        let free = t + s.stay(&self.vias);
                        let finish = free + s.duration();
                        if s.final_walk {
                            s.t0 = Some(free);
                            s.t1 = Some(minute(finish));
                        } else {
                            let t1 = finish.max(s.planned_end.or(s.t1).unwrap_or(0.));
                            s.t0 = Some(t1 - s.duration());
                            s.t1 = Some(t1);
                        }
                    } else if from_ride {
                        let seen = prev.is_some() && there != s.arrival;
                        s.t0 = s.free_at.filter(|_| s.final_walk && !seen).or_else(|| off.map(|t| t + wait));
                        s.t1 = s.t0.map(|t| if s.final_walk { minute(t + s.duration()) } else { t + s.duration() });
                    } else if !s.final_walk && s.via.is_none() && s.t0.is_some() && s.t1.is_some() {
                        let by = s.shift - shift;
                        s.t0 = s.t0.map(|t| t + by);
                        s.t1 = s.t1.map(|t| t + by);
                        shift = s.shift;
                    }
                    if s.final_walk {
                        end = s.t1;
                    }
                }
                Kind::Arrive => s.t1 = end.or(s.t1),
            }
            there = s.end(i, self.place, self.now);
            out.push(Time { t0: s.t0, t1: s.t1, shift, end: there, ..Default::default() });
        }
        for (i, s) in self.steps.iter().enumerate().filter(|(_, s)| s.kind == Kind::Walk && s.via.is_some()) {
            let Some((j, r)) = self.steps.iter().enumerate().skip(i + 1).find(|(_, r)| r.kind == Kind::Ride) else {
                continue;
            };
            let to = s.via == Some(Side::To);
            if to && j != i + 1 {
                continue;
            }
            out[i].onward = Some(j);
            let at = if to { Some(i) } else { i.checked_sub(1) }.and_then(|k| out[k].end);
            if let Some((at, dep)) = at.zip(r.departure) {
                let free = at + s.stay(&self.vias);
                let ready =
                    if to { free } else { s.eta.map_or(free + s.duration(), |eta| eta + (free - self.now).max(0.)) };
                out[i].via_spare = Some(dep - ready - r.stop_stay(&self.vias, 0));
            }
        }
        out
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Visit {
    steps: Vec<Frame>,
    vias: Vec<Via>,
    station: String,
    n: usize,
    stay_s: f64,
    place: Option<usize>,
    now: f64,
    here: Option<Point>,
    km_in: f64,
    moved_off: bool,
    /// The via, to find whose row says it. The trip's ends are known by their names only.
    about: Option<End>,
    origin: Option<String>,
    destination: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Spot {
    i: usize,
    stop: Option<usize>,
    walk: Option<Side>,
    seated: bool,
    after: bool,
    arrival: Option<f64>,
    step: usize,
    ends: bool,
    by: Option<usize>,
    behind: bool,
    since: Option<f64>,
    remaining: f64,
    row_after: Option<bool>,
    host: Option<Host>,
}

impl Visit {
    pub(super) fn locate(self) -> Option<Spot> {
        let (i, stop) = if self.steps.first()?.anchors.is_some() {
            let (i, s, a) = self
                .steps
                .iter()
                .enumerate()
                .find_map(|(i, s)| s.anchors.as_ref()?.iter().find(|a| a.n == self.n).map(|a| (i, s, a)))?;
            if a.walk.is_none()
                && !self.station.is_empty()
                && !s.change_at(&self.station)
                && !a.stop.and_then(|k| s.stops.get(k)).is_some_and(|c| !c.skipped && c.id == self.station)
            {
                return None;
            }
            (i, a.stop)
        } else {
            single(&self.steps, &self.station)?
        };
        let s = &self.steps[i];
        if stop.is_some_and(|k| k >= s.stops.len()) {
            return None;
        }
        let last = stop.is_some_and(|k| k + 1 == s.stops.len());
        let seated = stop.is_some_and(|k| k > 0 && !last);
        let end = |i: usize| self.steps[i].got.or_else(|| self.steps[i].end(i, self.place, self.now));
        let prev = i.checked_sub(1);
        let (step, arrival, ends) = match (s.via, s.kind) {
            (Some(Side::To), _) => (i, end(i), true),
            (Some(Side::From), _) | (None, Kind::Ride) if i == 0 && !last && !seated => {
                (i, s.t0.map(|t| t - self.stay_s), false)
            }
            (Some(Side::From), _) => (prev?, end(prev?), true),
            (_, Kind::Change) => {
                let off = prev.and_then(end).or(s.t0);
                if s.before(&self.station) {
                    (i, off, false)
                } else {
                    (i, end(i).map(|t| off.map_or(t, |a| s.walked_to(s.change_stay(&self.vias).1, a, t))), true)
                }
            }
            (_, Kind::Ride) if last => (i, end(i), true),
            (_, Kind::Ride) if stop == Some(0) && i > 0 && self.steps[i - 1].kind == Kind::Walk => {
                (i - 1, end(i - 1), true)
            }
            _ => (i, None, false),
        };
        let by = arrival.and_then(|_| if ends { Some(step) } else { step.checked_sub(1) });
        let since = arrival.filter(|&t| t < self.now);
        let after = seated || last || s.via == Some(Side::To);
        let row_after =
            if s.kind == Kind::Change { Some(!s.before(&self.station)) } else { (!seated).then_some(after) };
        let remaining = since.map_or(self.stay_s, |t| (self.stay_s + t - self.now).max(0.));
        let behind = since.is_some() && remaining == 0.
            || self.place.is_some_and(|p| {
                if seated {
                    return p > i
                        || p == i && stop.and_then(|k| s.stop_km.get(k)).is_some_and(|km| *km <= self.km_in + 0.03);
                }
                let on = if s.via == Some(Side::From) || stop == Some(0) { i } else { i + 1 };
                if p < on || on >= self.steps.len() {
                    return false;
                }
                if self.steps[on..p.min(self.steps.len())].iter().any(|s| s.kind == Kind::Ride) || self.moved_off {
                    return true;
                }
                let far = if self.station.starts_with("st:") { 0.3 } else { 0.1 };
                let left = by
                    .and_then(|k| self.steps[k].point.as_ref())
                    .zip(self.here.as_ref())
                    .is_some_and(|(a, b)| a.distance(b) >= far);
                since.is_some() && self.steps[on].kind != Kind::Ride && (p > on || left)
            });
        let host = self
            .about
            .as_ref()
            .and_then(|v| host(&self.steps, (i, stop), v, self.origin.as_deref(), self.destination.as_deref()));
        Some(Spot {
            by,
            since,
            behind,
            remaining,
            row_after,
            host,
            i,
            stop,
            walk: s.via,
            seated,
            after,
            arrival,
            step,
            ends,
        })
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase")]
pub struct Connection {
    step: Frame,
    #[serde(default)]
    vias: Vec<Via>,
    previous_end: Option<f64>,
    end: Option<f64>,
    #[serde(default)]
    now: f64,
    #[serde(default)]
    extra_s: f64,
    engine_s: Option<f64>,
    said: Option<Assessment>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Assessment {
    spare_s: Option<f64>,
    tight_over_s: Option<f64>,
    missed_over_s: Option<f64>,
    station_spare: Option<f64>,
    station_walk: Option<f64>,
    level: i32,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Margin {
    stay_s: f64,
    room: Option<f64>,
    spare: Option<f64>,
    level: String,
    stands: bool,
}

impl Connection {
    pub(super) fn timing(self) -> Option<Margin> {
        let s = self.step;
        let (stay, before, after) = s.change_stay(&self.vias);
        let mut out = Margin { stay_s: stay, ..Default::default() };
        let Some((dep, live)) = s.departure.zip(s.arrival) else { return Some(out) };
        out.room = Some((dep - live - stay - self.extra_s).max(0.));
        let arr = self.previous_end.filter(|_| stay > 0.).unwrap_or(live);
        let later = arr - live;
        let end = self.end.filter(|_| after);
        let there = end.map(|t| s.walked_to(before, arr, t.min(s.got.unwrap_or(f64::INFINITY))));
        let by_times = s.eta.is_none() && (!after || end == s.t1 && there == end);
        // (nothing measured in place of what the engine went by, also where it has no walk)
        let planned = by_times && s.walk_s == self.engine_s;
        if let Some(c) = self.said.as_ref().filter(|c| planned && later == 0. && c.spare_s.is_some()) {
            out.spare = c.station_spare.or(c.spare_s);
            out.level = match c.level {
                3 => "missed",
                2 => "tight",
                _ => "ok",
            }
            .into();
            out.stands = c.level != 3;
            return Some(out);
        }
        let room_s = dep - arr - stay;
        let walk_s = if by_times {
            self.said.as_ref().filter(|_| planned).and_then(|c| c.station_walk).unwrap_or(s.duration())
        } else if let Some((on, t)) = there.zip(end) {
            (on + stay - before).max(t) - arr - stay
        } else if let Some(eta) = s.eta {
            eta + (arr + stay - self.now).max(0.) - arr - stay
        } else {
            return Some(out);
        };
        let seen = s.eta.is_some() || !by_times && (s.got.is_some() || end.zip(s.t1).is_some_and(|(e, t)| e > t));
        let timing = kante_ways::Change {
            room_s,
            walk_s,
            stay_s: stay,
            later_s: later,
            seen,
            said: self.said.map(|c| kante_ways::Limits {
                spare_s: c.spare_s,
                tight_over_s: c.tight_over_s,
                missed_over_s: c.missed_over_s,
            }),
            ..Default::default()
        }
        .timing();
        out.spare = Some(timing.spare);
        out.level = timing.level.into();
        out.stands = timing.stands;
        Some(out)
    }
}

/// Leg-indexed projection for hosts keeping their tracking and refreshed
/// protobuf records together. Waiting on a platform extends tracking only.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Schedule {
    legs: Vec<Segment>,
    leave: Option<f64>,
    be_there: Option<f64>,
    free_at: Option<f64>,
    margin: f64,
    /// Under way. The first walk keeps the leave time of the plan, and nothing is written back: a delay can
    /// shrink again.
    tracking: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Segment {
    dep: Option<f64>,
    arr: Option<f64>,
    walk: Option<Foot>,
    eta: Option<f64>,
    original_s: Option<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Window {
    start: f64,
    finish: f64,
    until: f64,
    eta: Option<f64>,
    next: Option<usize>,
    final_walk: bool,
    slack: Option<f64>,
    move_first: bool,
    retime: bool,
}
impl Schedule {
    pub(super) fn schedule(self) -> Vec<Window> {
        let legs = &self.legs;
        legs.iter()
            .enumerate()
            .map(|(i, l)| {
                let Some(w) = &l.walk else { return Window::default() };
                let prev = legs[..i].iter().rev().find(|x| x.walk.is_none());
                let next = (i + 1..legs.len()).find(|&k| legs[k].walk.is_none());
                let before = i.checked_sub(1).and_then(|k| legs[k].arr);
                let after = legs.get(i + 1).and_then(|n| n.dep);
                let free = self.free_at.filter(|_| i + 1 == legs.len());
                let leave = self.leave.filter(|&t| i == 0 && t > 0. && w.dep > 0. && w.kind != TO_VIA);
                let moved = leave
                    .filter(|_| !self.tracking)
                    .map(|t| self.be_there.unwrap_or(t + l.original_s.unwrap_or(w.duration_s)) - w.duration_s);
                let there = prev.and_then(|p| p.arr);
                let start = if !self.tracking {
                    free.or(before).or(moved).unwrap_or(w.dep)
                } else if w.kind == FROM_VIA {
                    // (on from a place on the way: after the stay there)
                    free.unwrap_or(w.dep).max(there.unwrap_or(0.))
                } else {
                    there.unwrap_or(w.dep)
                };
                let on_foot = self.tracking && prev.is_none() && next.is_none() && w.arr > 0.;
                let finish = if on_foot { w.arr } else { start + w.duration_s };
                let slack = after
                    .filter(|_| !w.unavailable)
                    .map(|d| d - finish - if w.kind == TRANSFER { self.margin } else { 0. });
                let eta = l.eta.filter(|_| !w.unavailable);
                let mut until = eta.unwrap_or(finish).max(start);
                if prev.is_some() {
                    if let Some(t) = next.and_then(|n| legs[n].dep) {
                        until = until.max(t);
                    }
                }
                Window {
                    start,
                    finish,
                    until,
                    eta,
                    next,
                    final_walk: next.is_none() && (matches!(w.kind, 3 | 4) || prev.is_some()),
                    slack,
                    move_first: moved.is_some(),
                    retime: (before.or(after).or(free).is_some() || moved.is_some()) && start > 0. && finish >= start,
                }
            })
            .collect()
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Transfers {
    parts: Vec<Element>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Element {
    arr: Option<f64>,
    dep: Option<f64>,
    duration_s: Option<f64>,
    measured: bool,
    station_walk: Option<f64>,
    stay_s: f64,
    via_s: f64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Transfer {
    before: usize,
    after: usize,
    gap: f64,
    spare: f64,
    stay_s: f64,
}
impl Transfers {
    pub(super) fn transfers(self) -> Vec<Transfer> {
        let mut out = Vec::new();
        let mut previous: Option<usize> = None;
        for (i, p) in self.parts.iter().enumerate().filter(|(_, p)| p.duration_s.is_none()) {
            if let Some(k) = previous {
                let last = &self.parts[k];
                if let Some((arr, dep)) = last.arr.zip(p.dep) {
                    let walks = &self.parts[k + 1..i];
                    let stay_s = if p.stay_s > 0. { p.stay_s } else { last.via_s };
                    let gap = dep - arr - stay_s;
                    let duration = p
                        .station_walk
                        .filter(|_| !walks.iter().any(|w| w.measured))
                        .unwrap_or_else(|| walks.iter().filter_map(|w| w.duration_s).sum());
                    out.push(Transfer { before: k, after: i, gap, spare: gap - duration, stay_s });
                }
            }
            previous = Some(i);
        }
        out
    }
}

/// End of a step in a row that has already been timed. A moved endpoint
/// invalidates a previous observation, even if the step number is unchanged.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Observation {
    got: Option<f64>,
    moved: bool,
    seen: Option<f64>,
    t1: Option<f64>,
    step: Option<usize>,
    place: Option<usize>,
    now: f64,
}
impl Observation {
    pub(super) fn end(self) -> Option<f64> {
        Frame { got: self.got, moved: self.moved, seen: self.seen, t1: self.t1, ..Default::default() }.end(
            self.step.unwrap_or_default(),
            self.place.filter(|_| self.step.is_some()),
            self.now,
        )
    }
}
