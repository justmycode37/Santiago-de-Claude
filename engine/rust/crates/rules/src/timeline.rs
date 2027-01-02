//! A journey is an ordered list of engine legs, a list of display parts, and
//! a timeline. Indexes refer to the input of each operation. Keep payloads
//! (protobuf messages, geometry, translations) on the caller's side.
use crate::geo::{dist_km, Place};
use serde::{Deserialize, Serialize};
mod ends;
mod followed;
mod itinerary;
mod moved;
mod times;
mod vehicles;
use ends::*;
pub(crate) use followed::{At, Followed, Passed};
use itinerary::*;
use moved::*;
pub(crate) use times::Asking;
use times::*;
pub(crate) use vehicles::same_stops;
use vehicles::*;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Assemble(Plan),
    Update(Update),
    Layout(Layout),
    Retime(Clock),
    Locate(Visit),
    Connection(Box<Connection>),
    WalkTime(WalkTime),
    Itinerary(Box<Itinerary>),
    Moved(Moved),
    Late(Box<Late>),
    Aboard(Box<Aboard>),
    Observed(Observation),
    Distinct(Distinct),
    Turns(Turns),
    Swap(Swap),
    Cut(Cut),
}

impl Question {
    pub fn answer(self) -> serde_json::Value {
        match self {
            Self::Assemble(q) => crate::json(q.parts()),
            Self::Update(q) => crate::json(q.update()),
            Self::Layout(q) => crate::json(q.build()),
            Self::Retime(q) => crate::json(q.retime()),
            Self::Locate(q) => crate::json(q.locate()),
            Self::Connection(q) => crate::json(q.timing()),
            Self::WalkTime(q) => crate::json(q.shown()),
            Self::Itinerary(q) => crate::json(q.course()),
            Self::Moved(q) => crate::json(q.moves()),
            Self::Late(q) => crate::json(q.fit()),
            Self::Aboard(q) => crate::json(q.along()),
            Self::Observed(q) => crate::json(q.end()),
            Self::Distinct(q) => crate::json(q.distinct()),
            Self::Turns(q) => crate::json(q.turns()),
            Self::Swap(q) => crate::json(q.swap()),
            Self::Cut(q) => crate::json(q.cut()),
        }
    }
}

#[cfg(feature = "bindings")]
pub fn schema() -> serde_json::Value {
    use schemars::schema_for;
    serde_json::json!({"intent":schema_for!(Question),"actions":{
        "assemble":schema_for!(Assembly), "update":schema_for!(Merge),
        "layout":schema_for!(Vec<Step>), "retime":schema_for!(Vec<Time>),
        "locate":schema_for!(Option<Spot>), "connection":schema_for!(Option<Margin>),
        "walkTime":schema_for!(f64), "itinerary":schema_for!(Course), "moved":schema_for!(Moves), "late":schema_for!(Fit),
        "aboard":schema_for!(Option<Underway>),
        "observed":schema_for!(Option<f64>),
        "distinct":schema_for!(Vec<usize>), "turns":schema_for!(Vec<usize>),
        "swap":schema_for!(Option<Span>), "cut":schema_for!(Option<Piece>)
    }})
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Plan {
    arr: f64,
    legs: Vec<Leg>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Leg {
    calls: Vec<Call>,
    through: bool,
    cancelled: bool,
    walk: Option<Foot>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Call {
    seq: u32,
    arr: Option<u32>,
    aimed_arr: Option<u32>,
    dep: Option<u32>,
    aimed_dep: Option<u32>,
    skipped: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Assembly {
    parts: Vec<Part>,
    arrival: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Part {
    first: usize,
    last: usize,
    ride: Option<usize>,
    wait_s: f64,
    stops: Vec<Stop>,
    indices: Vec<Index>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
struct Index {
    leg: usize,
    seq: u32,
    stop: usize,
}

/// Opaque fields come from (leg, call). For updates, 'old' indexes the
/// previous stops, 'call' the incoming trip. Both trip ids at a through
/// stop refer to a single row, but own different halves of its clock.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Stop {
    leg: usize,
    call: usize,
    old: Option<usize>,
    arr: Option<u32>,
    aimed_arr: Option<u32>,
    dep: Option<u32>,
    aimed_dep: Option<u32>,
    skipped: bool,
}

impl Stop {
    fn new(leg: usize, call: usize, c: &Call) -> Self {
        Self {
            leg,
            call,
            arr: c.arr,
            aimed_arr: c.aimed_arr,
            dep: c.dep,
            aimed_dep: c.aimed_dep,
            skipped: c.skipped,
            old: None,
        }
    }
    fn take_arrival(&mut self, previous: &Self) {
        self.arr = previous.arr;
        self.aimed_arr = previous.aimed_arr;
    }
}

impl Plan {
    fn parts(self) -> Assembly {
        let mut parts = Vec::<Part>::new();
        let mut ride = 0;
        let mut arrival = self.arr;
        let mut previous = None;
        let mut i = 0;
        while i < self.legs.len() {
            let first = i;
            let l = &self.legs[i];
            i += 1;
            let mut part = Part { first, last: first, ..Default::default() };
            if let Some(w) = &l.walk {
                if w.kind == TRANSFER && w.distance_m <= 0. && w.duration_s <= 0. && !w.directions && !w.unavailable {
                    continue;
                }
                if ride > 0 {
                    part.wait_s = previous.map_or(0., |t: f64| (w.dep - t).max(0.));
                    arrival += part.wait_s + w.time().shown();
                    previous = Some(w.arr);
                }
            } else if !l.calls.is_empty() {
                while i < self.legs.len() && self.legs[i].through && !self.legs[i].calls.is_empty() {
                    i += 1;
                }
                part.last = i - 1;
                part.ride = Some(ride);
                ride += 1;
                let legs = &self.legs[first..i];
                let cancelled = legs.iter().any(|l| l.cancelled);
                for (leg, l) in legs.iter().enumerate() {
                    for (call, c) in l.calls.iter().enumerate() {
                        if c.skipped && !cancelled && call > 0 && call + 1 < l.calls.len() {
                            continue;
                        }
                        let mut stop = Stop::new(leg, call, c);
                        if leg > 0 && call == 0 {
                            if let Some(prev) = part.stops.pop() {
                                stop.take_arrival(&prev);
                            }
                        }
                        part.indices.push(Index { leg, seq: c.seq, stop: part.stops.len() });
                        part.stops.push(stop);
                    }
                }
                let end = part.stops.last().unwrap();
                arrival = end.aimed_arr.or(end.arr).map_or(self.arr, f64::from);
                previous = end.arr.map(f64::from);
            } else {
                continue;
            }
            parts.push(part);
        }
        Assembly { parts, arrival: if ride == 0 { arrival } else { minute(arrival) } }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Update {
    stops: Vec<Call>,
    indices: Vec<Index>,
    leg: usize,
    count: usize,
    first: u32,
    last: u32,
    calls: Vec<Call>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Merge {
    stops: Vec<Stop>,
    indices: Vec<Index>,
    inserted: Vec<usize>,
}

impl Update {
    fn update(self) -> Merge {
        let mut indices = self.indices;
        let mut stops: Vec<_> =
            self.stops.iter().enumerate().map(|(i, c)| Stop { old: Some(i), ..Stop::new(0, i, c) }).collect();
        let mut inserted = Vec::new();
        for (i, c) in self.calls.iter().enumerate() {
            let mut stop = Stop::new(self.leg, i, c);
            if let Some(k) = indices.iter().rev().find(|x| x.leg == self.leg && x.seq == c.seq).map(|x| x.stop) {
                let Some(old) = stops.get(k) else { continue };
                if self.leg > 0 && c.seq == self.first {
                    stop.take_arrival(old)
                }
                if self.leg + 1 < self.count && c.seq == self.last {
                    stop.dep = old.dep;
                    stop.aimed_dep = old.aimed_dep;
                }
                stops[k] = stop;
            } else if !c.skipped && c.seq > self.first && c.seq < self.last {
                let Some(prev) = indices
                    .iter()
                    .filter(|x| x.leg == self.leg && x.seq < c.seq && x.stop < stops.len())
                    .max_by_key(|x| x.seq)
                else {
                    continue;
                };
                let k = prev.stop + 1;
                for x in &mut indices {
                    if x.stop >= k {
                        x.stop += 1;
                    }
                }
                indices.push(Index { leg: self.leg, seq: c.seq, stop: k });
                stops.insert(k, stop);
                inserted.push(k);
            }
        }
        let mut last = 0;
        for s in stops.iter_mut().filter(|s| !s.skipped) {
            for t in [&mut s.arr, &mut s.dep].into_iter().flatten() {
                last = last.max(*t);
                *t = last;
            }
        }
        Merge { stops, indices, inserted }
    }
}

const TRANSFER: i32 = 2;
const TO_VIA: i32 = 5;
const FROM_VIA: i32 = 6;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct WalkTime {
    distance_m: f64,
    duration_s: f64,
}
impl WalkTime {
    fn shown(&self) -> f64 {
        if self.distance_m >= 10. {
            self.duration_s.max(30.)
        } else {
            self.duration_s
        }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Foot {
    kind: i32,
    dep: f64,
    arr: f64,
    duration_s: f64,
    distance_m: f64,
    wait_s: f64,
    door: bool,
    directions: bool,
    unavailable: bool,
    from: Option<Point>,
    to: Option<Point>,
    station: String,
}
impl Foot {
    fn time(&self) -> WalkTime {
        WalkTime { distance_m: self.distance_m, duration_s: self.duration_s }
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Deserialize, Default, Clone, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Point {
    lat: f64,
    lon: f64,
}
impl Point {
    fn distance(&self, other: &Self) -> f64 {
        dist_km(Place { lat: self.lat, lon: self.lon }, Place { lat: other.lat, lon: other.lon })
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Via {
    station: String,
    pub(crate) stay_s: f64,
    point: Option<Point>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Station {
    id: String,
    skipped: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Section {
    walk: Option<Foot>,
    stops: Vec<Station>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Layout {
    parts: Vec<Section>,
    vias: Vec<Via>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
#[derive(Default)]
enum Kind {
    #[default]
    Ride,
    Walk,
    Change,
    Arrive,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Side {
    To,
    From,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
struct Anchor {
    n: usize,
    stop: Option<usize>,
    walk: Option<Side>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Step {
    kind: Kind,
    ride: Option<usize>,
    from: Option<usize>,
    next: Option<usize>,
    prev_ride: Option<usize>,
    next_ride: Option<usize>,
    walks: Vec<usize>,
    minutes: i32,
    via: Option<Side>,
    final_walk: bool,
    vias: Vec<Anchor>,
}

impl Layout {
    fn build(self) -> Vec<Step> {
        let mut steps = Vec::new();
        let mut rides = Vec::new();
        let mut pending = Vec::new();
        let mut via = None;
        let mut at_via = false;
        let foot = |i: usize| self.parts[i].walk.as_ref().unwrap();
        let make = |kind, walks: Vec<usize>, via, from, next| {
            let minutes = walks.iter().map(|&i| (foot(i).time().shown() / 60.).round()).sum::<f64>() as i32;
            Step { kind, walks, minutes, via, from, next, ..Default::default() }
        };
        for (i, part) in self.parts.iter().enumerate() {
            let last = rides.len().checked_sub(1);
            if let Some(w) = &part.walk {
                if w.kind == FROM_VIA {
                    if !pending.is_empty() {
                        steps.push(make(Kind::Walk, std::mem::take(&mut pending), Some(Side::To), last, None));
                        at_via = true;
                    }
                    via = Some(Side::From);
                }
                pending.push(i);
                if w.kind == TO_VIA {
                    steps.push(make(Kind::Walk, std::mem::take(&mut pending), Some(Side::To), last, None));
                    via = None;
                    at_via = true;
                }
                continue;
            }
            let n = rides.len();
            let change = last.is_some() && !at_via && via.is_none();
            let st = make(
                if change { Kind::Change } else { Kind::Walk },
                std::mem::take(&mut pending),
                via.take(),
                last.filter(|_| change),
                Some(n),
            );
            if change || st.minutes > 0 || st.via.is_some() {
                steps.push(st);
            }
            steps.push(Step { kind: Kind::Ride, ride: Some(n), ..Default::default() });
            rides.push(&part.stops);
            at_via = false;
        }
        let last = rides.len().checked_sub(1);
        let mut tail = make(Kind::Walk, pending, via, last.filter(|_| via.is_none()), None);
        if tail.minutes > 0
            || last.is_none()
            || via.is_some()
            || tail.walks.last().is_some_and(|&i| foot(i).door)
            || tail.walks.first().is_some_and(|&i| foot(i).wait_s > 0.)
        {
            tail.final_walk = true;
            steps.push(tail);
        }
        steps.push(Step { kind: Kind::Arrive, from: last, ..Default::default() });
        let mut prev = None;
        for st in &mut steps {
            st.prev_ride = prev.filter(|_| st.via != Some(Side::From));
            if st.ride.is_some() {
                prev = st.ride
            }
        }
        let mut next = None;
        for st in steps.iter_mut().rev() {
            st.next_ride = next.filter(|_| st.via != Some(Side::To));
            if st.ride.is_some() {
                next = st.ride
            }
        }
        if self.vias.is_empty() {
            return steps;
        }
        let frames: Vec<_> = steps
            .iter()
            .map(|s| Frame {
                kind: s.kind,
                via: s.via,
                minutes: s.minutes,
                stops: s.ride.map(|r| rides[r].clone()).unwrap_or_default(),
                off: s.from.and_then(|r| rides[r].last().cloned()),
                on: s.next.and_then(|r| rides[r].first().cloned()),
                stations: s.walks.iter().map(|&i| foot(i).station.clone()).collect(),
                ..Default::default()
            })
            .collect();
        let ends: Vec<_> = steps
            .iter()
            .map(|s| {
                let [first, last] = [s.walks.first(), s.walks.last()].map(|k| k.map(|&k| foot(k)));
                [first.and_then(|w| w.from.clone()), last.and_then(|w| w.to.clone())]
            })
            .collect();
        let placements = anchors(&frames, &ends, &self.vias);
        for (s, anchors) in steps.iter_mut().zip(placements) {
            s.vias = anchors;
        }
        steps
    }
}

/// Where each via is: on a walk to or from it, at a change, or at a stop of a ride. `ends`: where each step on foot begins and ends.
fn anchors(steps: &[Frame], ends: &[[Option<Point>; 2]], vias: &[Via]) -> Vec<Vec<Anchor>> {
    let nearest = |i: usize, j: usize| {
        let p = match steps.get(i).and_then(|st| st.via) {
            Some(Side::To) => ends[i][1].as_ref(),
            Some(Side::From) => ends[i][0].as_ref(),
            None => None,
        };
        let Some((p, v)) = p.zip(vias[j].point.as_ref()) else { return false };
        vias.iter().filter_map(|x| x.point.as_ref()).all(|x| p.distance(v) <= p.distance(x))
    };
    let mut placements = vec![Vec::new(); steps.len()];
    let (mut from, mut past) = (0, None);
    for (j, v) in vias.iter().enumerate() {
        let n = vias.len() - j;
        let pos = if vias.len() == 1 {
            single(steps, &v.station)
        } else {
            let w = (from..steps.len()).find(|&i| nearest(i, j));
            let station = (from..steps.len()).find_map(|i| {
                let f = &steps[i];
                if !v.station.starts_with("st:") {
                    return None;
                }
                if f.change_at(&v.station) {
                    return Some((i, None));
                }
                let k = f
                    .stops
                    .iter()
                    .enumerate()
                    .find(|(k, c)| (i > from || past.is_none_or(|p| *k > p)) && c.id == v.station)?
                    .0;
                let last = k + 1 == f.stops.len();
                if v.stay_s > 0. && k > 0 && !last || last && steps.get(i + 1).is_some_and(|s| s.kind == Kind::Change) {
                    return None;
                }
                Some((i, Some(k)))
            });
            w.filter(|&w| station.is_none_or(|(i, _)| i + 1 >= w)).map(|i| (i, None)).or(station)
        };
        let Some((i, stop)) = pos else { continue };
        let walk = steps[i].via;
        placements[i].push(Anchor { n, stop, walk });
        (from, past) = (i, stop);
        if walk.is_some() {
            from += 1;
            if walk == Some(Side::To)
                && steps.get(from).is_some_and(|s| s.via == Some(Side::From))
                && (vias.len() == 1 || nearest(from, j))
            {
                placements[from].push(Anchor { n, stop: None, walk: Some(Side::From) });
                from += 1;
            }
        }
    }
    placements
}

#[cfg(test)]
mod tests;
