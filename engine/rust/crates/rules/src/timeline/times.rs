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
    pub(super) steps: Vec<Frame>,
    pub(super) vias: Vec<Via>,
    pub(super) place: Option<usize>,
    pub(super) now: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Time {
    pub(super) t0: Option<f64>,
    pub(super) t1: Option<f64>,
    pub(super) shift: f64,
    pub(super) end: Option<f64>,
    pub(super) onward: Option<usize>,
    pub(super) via_spare: Option<f64>,
    pub(super) via_level: Option<String>,
}

/// How the way on from a place stands with so much time to spare. The stay there was asked for: they do not leave
/// sooner to catch the ride, so without the time for it the ride is missed.
pub(super) fn by_way(spare: f64) -> &'static str {
    kante_ways::Change { room_s: spare, seen: true, ..Default::default() }.timing().level
}

/// The ride that a walk to or from a via goes on with. One to it says so only where no walk on from there does.
pub(super) fn onward(steps: &[Frame], i: usize) -> Option<usize> {
    let side = steps[i].via.filter(|_| steps[i].kind == Kind::Walk)?;
    let ride = (i + 1..steps.len()).find(|&j| steps[j].kind == Kind::Ride)?;
    (side == Side::From || ride == i + 1).then_some(ride)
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
            let Some(j) = onward(&self.steps, i) else { continue };
            let (r, to) = (&self.steps[j], s.via == Some(Side::To));
            out[i].onward = Some(j);
            let at = if to { Some(i) } else { i.checked_sub(1) }.and_then(|k| out[k].end);
            if let Some((at, dep)) = at.zip(r.departure) {
                let free = at + s.stay(&self.vias);
                let ready =
                    if to { free } else { s.eta.map_or(free + s.duration(), |eta| eta + (free - self.now).max(0.)) };
                let spare = dep - ready - r.stop_stay(&self.vias, 0);
                out[i].via_spare = Some(spare);
                out[i].via_level = Some(by_way(spare).into());
            }
        }
        out
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Visit {
    pub(super) steps: Vec<Frame>,
    pub(super) vias: Vec<Via>,
    pub(super) station: String,
    pub(super) n: usize,
    pub(super) stay_s: f64,
    pub(super) place: Option<usize>,
    pub(super) now: f64,
    pub(super) here: Option<Point>,
    pub(super) km_in: f64,
    pub(super) moved_off: bool,
    /// The via, to find whose row says it. The trip's ends are known by their names only.
    pub(super) about: Option<End>,
    pub(super) origin: Option<String>,
    pub(super) destination: Option<String>,
    pub(super) asking: Asking,
}

/// What a new plan is for, as far as it matters to whether they are asked if they have been at a via.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone, Copy)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Asking {
    /// It goes on from the vehicle they are on.
    pub(crate) on_board: bool,
    /// It goes on from where they stand: the engine plans nothing through one of several places from so near.
    pub(crate) from_here: bool,
    /// The via will be one of several.
    pub(crate) among: bool,
}
const AT_VIA_KM: f64 = 0.03;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Spot {
    pub(super) i: usize,
    pub(super) stop: Option<usize>,
    pub(super) walk: Option<Side>,
    pub(super) seated: bool,
    pub(super) after: bool,
    pub(super) arrival: Option<f64>,
    pub(super) step: usize,
    pub(super) ends: bool,
    pub(super) by: Option<usize>,
    pub(super) behind: bool,
    pub(super) since: Option<f64>,
    pub(super) remaining: f64,
    /// They may have been there: only they can tell, before a new plan leaves it out.
    pub(super) ask: bool,
    pub(super) row_after: Option<bool>,
    pub(super) host: Option<Host>,
}

impl Visit {
    pub(super) fn locate(self) -> Option<Spot> {
        let (near, stay_s) = (self.stands_at(), self.stay_s);
        // Since it changed, the journey may not lead to where they stand any more.
        let spot = self.find().or_else(|| near.then(|| Spot { remaining: stay_s, ..Default::default() }))?;
        Some(Spot { ask: spot.ask || near, ..spot })
    }

    /// They stand at the via, a place among several, and a new plan would start there.
    fn stands_at(&self) -> bool {
        let at = |v: &Via| v.point.as_ref().zip(self.here.as_ref()).is_some_and(|(a, b)| a.distance(b) < AT_VIA_KM);
        self.asking.from_here
            && !self.steps.is_empty()
            && !self.station.starts_with("st:")
            && (self.asking.among || self.vias.len() > 1)
            && self.vias.len().checked_sub(self.n).and_then(|j| self.vias.get(j)).is_some_and(at)
    }

    fn find(self) -> Option<Spot> {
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
        let ask = behind || self.asking.on_board && since.is_some() && !self.station.starts_with("st:");
        let host = self
            .about
            .as_ref()
            .and_then(|v| host(&self.steps, (i, stop), v, self.origin.as_deref(), self.destination.as_deref()));
        Some(Spot {
            by,
            since,
            behind,
            remaining,
            ask,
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
    pub(super) step: Frame,
    #[serde(default)]
    pub(super) vias: Vec<Via>,
    pub(super) previous_end: Option<f64>,
    pub(super) end: Option<f64>,
    #[serde(default)]
    pub(super) now: f64,
    #[serde(default)]
    pub(super) extra_s: f64,
    pub(super) engine_s: Option<f64>,
    pub(super) said: Option<Assessment>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub(super) struct Assessment {
    pub(super) spare_s: Option<f64>,
    pub(super) tight_over_s: Option<f64>,
    pub(super) missed_over_s: Option<f64>,
    pub(super) station_spare: Option<f64>,
    pub(super) station_walk: Option<f64>,
    pub(super) level: i32,
    pub(super) stay_s: f64,
}
impl Assessment {
    pub(super) fn word(&self) -> &'static str {
        match self.level {
            3 => "missed",
            2 => "tight",
            _ => "ok",
        }
    }
    pub(super) fn limits(&self) -> kante_ways::Limits {
        kante_ways::Limits { spare_s: self.spare_s, tight_over_s: self.tight_over_s, missed_over_s: self.missed_over_s }
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Margin {
    pub(super) stay_s: f64,
    pub(super) room: Option<f64>,
    pub(super) spare: Option<f64>,
    pub(super) level: String,
    pub(super) stands: bool,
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
        if let Some(c) = self.said.as_ref().filter(|c| planned && later == 0. && c.spare_s.is_some() && c.level != 0) {
            out.spare = c.station_spare.or(c.spare_s);
            out.level = c.word().into();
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
            said: self.said.as_ref().map(Assessment::limits),
            ..Default::default()
        }
        .timing();
        out.spare = Some(timing.spare);
        out.level = timing.level.into();
        out.stands = timing.stands;
        Some(out)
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
