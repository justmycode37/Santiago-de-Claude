//! A journey as the planner answers it, made into the legs of the map: which way each part takes and where it stops,
//! its colour, its platforms, where a walk changes its level and what of it is only a guess. A host hands on the
//! records it has, in the planner's own format (base 64) or as the same fields in JSON.
use super::route::{Call, Change, Leg, Noun};
use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use kante_line::{Line as Named, LineMode, Paint};
use prost::Message;
use serde::de::DeserializeOwned;

// ---- Of engine/proto/kante/v1/engine.proto what the map reads ----

#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Coord {
    #[prost(sfixed32, tag = "1")]
    lat_e7: i32,
    #[prost(sfixed32, tag = "2")]
    lon_e7: i32,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Line {
    #[prost(string, tag = "1")]
    name: String,
    #[prost(string, tag = "2")]
    category: String,
    #[prost(int32, tag = "3")]
    mode: i32,
    #[prost(string, tag = "4")]
    operator: String,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Quay {
    #[prost(string, tag = "3")]
    station_id: String,
    #[prost(string, tag = "4")]
    station_name: String,
    #[prost(string, tag = "5")]
    label: String,
    #[prost(message, optional, tag = "8")]
    pos: Option<Coord>,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct StopCall {
    #[prost(message, optional, tag = "2")]
    quay: Option<Quay>,
    #[prost(bool, tag = "8")]
    skipped: bool,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct RideLeg {
    #[prost(message, optional, tag = "1")]
    line: Option<Line>,
    #[prost(string, tag = "2")]
    headsign: String,
    #[prost(message, optional, tag = "6")]
    from: Option<StopCall>,
    #[prost(message, optional, tag = "7")]
    to: Option<StopCall>,
    #[prost(message, repeated, tag = "8")]
    intermediate: Vec<StopCall>,
    #[prost(string, tag = "9")]
    geometry: String,
    #[prost(string, tag = "10")]
    path: String,
    #[prost(bool, tag = "13")]
    stay_on_board: bool,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Trip {
    #[prost(message, optional, tag = "3")]
    line: Option<Line>,
    #[prost(string, tag = "4")]
    headsign: String,
    #[prost(message, repeated, tag = "6")]
    calls: Vec<StopCall>,
    #[prost(string, tag = "7")]
    geometry: String,
    #[prost(string, tag = "8")]
    path: String,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct End {
    #[prost(message, optional, tag = "2")]
    pos: Option<Coord>,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Floor {
    #[prost(float, optional, tag = "1")]
    level: Option<f32>,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct WalkStep {
    #[prost(int32, tag = "1")]
    kind: i32,
    #[prost(float, optional, tag = "6")]
    level: Option<f32>,
    #[prost(float, optional, tag = "7")]
    to_level: Option<f32>,
    #[prost(uint32, tag = "8")]
    from: u32,
    #[prost(uint32, tag = "9")]
    to: u32,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Door {
    #[prost(message, optional, tag = "1")]
    pos: Option<Coord>,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Covered {
    #[prost(int32, tag = "1")]
    kind: i32,
    #[prost(uint32, tag = "2")]
    from: u32,
    #[prost(uint32, tag = "3")]
    to: u32,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Walk {
    #[prost(int32, tag = "1")]
    kind: i32,
    #[prost(message, optional, tag = "2")]
    from: Option<End>,
    #[prost(message, optional, tag = "3")]
    to: Option<End>,
    #[prost(bool, tag = "20")]
    approximate: bool,
    #[prost(string, tag = "21")]
    geometry: String,
    #[prost(message, repeated, tag = "22")]
    levels: Vec<Floor>,
    #[prost(message, repeated, tag = "23")]
    steps: Vec<WalkStep>,
    #[prost(message, optional, tag = "24")]
    door: Option<Door>,
    #[prost(message, repeated, tag = "26")]
    covered: Vec<Covered>,
    #[prost(uint32, optional, tag = "27")]
    approx_start: Option<u32>,
    #[prost(uint32, optional, tag = "28")]
    approx_end: Option<u32>,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Part {
    #[prost(message, optional, tag = "1")]
    ride: Option<RideLeg>,
    #[prost(message, optional, tag = "2")]
    walk: Option<Walk>,
}
#[derive(Clone, PartialEq, Message, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Journey {
    #[prost(message, repeated, tag = "8")]
    legs: Vec<Part>,
}
/// `Line.mode` of what hangs on a rope.
const CABLEWAY: i32 = 7;
/// `Walk.kind`, `Covered.kind`.
const EGRESS: i32 = 3;
const DIRECT: i32 = 4;
const UNDERPASS: i32 = 3;

/// A record of the planner's, whichever way it came.
pub(super) fn record<'de, T: Message + Default + DeserializeOwned, D: serde::Deserializer<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    use serde::de::Error;
    match serde_json::Value::deserialize(d)? {
        serde_json::Value::Null => Ok(None),
        serde_json::Value::String(s) => {
            let bytes = STANDARD.decode(s).map_err(D::Error::custom)?;
            T::decode(bytes.as_slice()).map(Some).map_err(D::Error::custom)
        }
        other => serde_json::from_value(other).map(Some).map_err(D::Error::custom),
    }
}
#[derive(Deserialize)]
#[serde(bound(deserialize = "T: Message + Default + DeserializeOwned"))]
struct Record<T>(#[serde(deserialize_with = "record")] Option<T>);
fn some<T>(records: Vec<Record<T>>) -> Vec<T> {
    records.into_iter().filter_map(|r| r.0).collect()
}

/// A ride as a host shows it: the legs it goes on as without anyone getting off, and its stops, where the host knows
/// a platform that changed since.
#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Ride {
    legs: Vec<Record<RideLeg>>,
    stops: Vec<Record<StopCall>>,
}

/// What a host sends as `route`: a list or an object.
pub(super) enum Told {
    /// Its own parts, for one that leads a ride over other tracks or a walk another way than was planned.
    Parts(Vec<Leg>),
    Whole(Box<Whole>),
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct Whole {
    #[serde(deserialize_with = "record")]
    journey: Option<Journey>,
    /// That of someone who is joined on the way.
    #[serde(deserialize_with = "record")]
    friend: Option<Journey>,
    /// One vehicle's, from end to end.
    #[serde(deserialize_with = "record")]
    trip: Option<Trip>,
    /// Of some steps: the stretches that a station model draws on their own floors.
    raised: Vec<(usize, Vec<(usize, usize)>)>,
}

impl<'de> Deserialize<'de> for Told {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        use serde::de::value::{MapAccessDeserializer, SeqAccessDeserializer};
        struct Either;
        impl<'de> serde::de::Visitor<'de> for Either {
            type Value = Told;
            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("the parts of a journey, or a whole one")
            }
            fn visit_seq<A: serde::de::SeqAccess<'de>>(self, seq: A) -> Result<Told, A::Error> {
                Vec::deserialize(SeqAccessDeserializer::new(seq)).map(Told::Parts)
            }
            fn visit_map<A: serde::de::MapAccess<'de>>(self, map: A) -> Result<Told, A::Error> {
                Box::deserialize(MapAccessDeserializer::new(map)).map(Told::Whole)
            }
        }
        d.deserialize_any(Either)
    }
}
impl Told {
    /// One vehicle's way, and not a journey.
    pub(super) fn is_trip(&self) -> bool {
        matches!(self, Self::Whole(whole) if whole.trip.is_some())
    }
    /// The legs of the map, and what of them the host may override is left as it is.
    pub(super) fn legs(self) -> Vec<Leg> {
        let mut legs = match self {
            Self::Parts(legs) => legs,
            Self::Whole(whole) => whole.legs(),
        };
        for leg in &mut legs {
            if let Some(ride) = leg.ride.take() {
                fill_ride(leg, some(ride.legs), some(ride.stops));
            }
            if let Some(walk) = leg.walk.take() {
                fill_walk(leg, &walk);
            }
            if let Some(table) = &leg.storeys {
                leg.heights = heights(table, &leg.levels);
            }
        }
        // Whoever stays on board neither changes nor boards again: it is one ride, in the colour it began with.
        for i in 1..legs.len() {
            let goes_on = legs[i].through && legs[i - 1].kind == "ride";
            legs[i].through = goes_on;
            legs[i - 1].goes_on = goes_on;
            if goes_on {
                legs[i].color = legs[i - 1].color;
            }
        }
        legs
    }
}
impl Whole {
    fn legs(self) -> Vec<Leg> {
        let ride = |step, kind: &str, r| Leg {
            step,
            kind: kind.into(),
            ride: Some(Ride { legs: vec![Record(Some(r))], stops: vec![] }),
            ..Leg::default()
        };
        if let Some(t) = self.trip {
            let r = RideLeg {
                line: t.line,
                headsign: t.headsign,
                geometry: t.geometry,
                path: t.path,
                ..RideLeg::default()
            };
            let mut leg = ride(0, "ride", r);
            leg.ride.as_mut().unwrap().stops = t.calls.into_iter().map(|c| Record(Some(c))).collect();
            return vec![leg];
        }
        let Some(journey) = self.journey else { return vec![] };
        let friend = self.friend.into_iter().flat_map(|j| j.legs).filter_map(|l| l.ride);
        let mut out: Vec<_> = friend.map(|r| ride(0, "friend", r)).collect();
        for (step, part) in journey.legs.into_iter().enumerate() {
            if let Some(r) = part.ride {
                out.push(ride(step, "ride", r));
            } else if let Some(w) = part.walk {
                let raised = self.raised.iter().find(|r| r.0 == step).map(|r| r.1.clone()).unwrap_or_default();
                out.push(Leg { step, kind: "walk".into(), walk: Some(w), raised, ..Leg::default() });
            }
        }
        out
    }
}

fn place(c: Option<&Coord>) -> Option<Point> {
    c.map(|c| [f64::from(c.lon_e7) / 1e7, f64::from(c.lat_e7) / 1e7]).filter(|p| valid(*p))
}
/// An encoded polyline, latitude first. What is broken is no way at all, rather than one that ends in the middle.
pub(super) fn decode(text: &str, unit: f64) -> Vec<Point> {
    let mut out = vec![];
    let mut at = [0i64; 2];
    let (mut v, mut shift, mut lon) = (0i64, 0, false);
    for b in text.bytes() {
        let Some(b) = b.checked_sub(63).filter(|b| *b < 64 && shift < 60) else { return vec![] };
        v |= i64::from(b & 31) << shift;
        shift += 5;
        if b & 32 == 0 {
            at[usize::from(lon)] += (v >> 1) ^ -(v & 1);
            if lon {
                out.push([at[1] as f64 / unit, at[0] as f64 / unit]);
            }
            (v, shift, lon) = (0, 0, !lon);
        }
    }
    if shift > 0 || lon {
        return vec![];
    }
    out
}
fn way(encoded: &str) -> Option<Vec<Point>> {
    Some(decode(encoded, 1e7)).filter(|p| p.len() > 1 && p.iter().copied().all(valid))
}

/// "7A" and "7" are one platform. Its sectors are nothing for the map.
fn number(label: &str) -> &str {
    let label = label.trim();
    let digits = label.bytes().take_while(u8::is_ascii_digit).count();
    let rest = &label[digits..];
    if digits > 0 && rest.chars().all(|c| c.is_ascii_alphabetic() || "-–, ".contains(c)) {
        &label[..digits]
    } else {
        label
    }
}

fn fill_ride(leg: &mut Leg, rides: Vec<RideLeg>, stops: Vec<StopCall>) {
    if leg.kind.is_empty() {
        leg.kind = "ride".into();
    }
    let usable = |c: &StopCall| {
        let q = c.quay.as_ref()?;
        Some((place(q.pos.as_ref()).filter(|_| !c.skipped)?, q.clone()))
    };
    let calls = |r: &RideLeg| {
        let all = r.from.iter().chain(&r.intermediate).chain(&r.to);
        all.filter_map(usable).collect::<Vec<_>>()
    };
    let own: Vec<_> = stops.iter().filter_map(usable).collect();
    if leg.path.len() < 2 {
        leg.path.clear();
        // (of a leg without a way the straight one through its stops; nothing of that is on the tracks)
        for r in &rides {
            let part = way(&r.path).or_else(|| way(&r.geometry));
            leg.on_tracks |= part.is_some();
            let part = part.unwrap_or_else(|| {
                let calls = if rides.len() == 1 && !own.is_empty() { own.clone() } else { calls(r) };
                calls.into_iter().map(|c| c.0).collect()
            });
            // A trip the vehicle goes on as starts where the one before ended.
            let same = leg.path.last().is_some_and(|p| part.first() == Some(p));
            leg.path.extend(part.into_iter().skip(usize::from(same)));
        }
    } else {
        leg.on_tracks = true;
    }
    if leg.kind == "friend" {
        return;
    }
    let mut stops = own;
    if stops.is_empty() {
        for c in rides.iter().flat_map(calls) {
            match stops.last_mut() {
                // (the stop where one trip becomes the next)
                Some(last) if last.1.station_id == c.1.station_id && last.0 == c.0 => *last = c,
                _ => stops.push(c),
            }
        }
    }
    let Some(first) = rides.first() else { return };
    leg.through |= first.stay_on_board;
    let line = first.line.clone().unwrap_or_default();
    let named = || Named {
        mode: line.mode,
        category: line.category.clone(),
        name: line.name.clone(),
        operator: line.operator.clone(),
        ..Named::default()
    };
    let mode = named().show().mode;
    let paint = Paint { line: named(), kind: "calm".into(), to: first.headsign.clone(), ..Paint::default() };
    leg.color = leg.color.or(Some(paint.resolve().bg));
    leg.drives = Some(mode);
    leg.roped = line.mode == CABLEWAY;
    leg.mode = (leg.on_tracks && line.mode != CABLEWAY).then_some(mode);
    let noun = match mode {
        LineMode::Train | LineMode::Cable => Noun::Platform,
        LineMode::Boat => Noun::Pier,
        LineMode::Tram | LineMode::Bus => Noun::Bay,
    };
    if leg.calls.is_empty() {
        let call = |(at, q): (Point, Quay)| Call {
            at,
            platform: number(&q.label).into(),
            name: q.station_name,
            id: q.station_id,
            noun,
        };
        leg.calls = stops.into_iter().map(call).collect();
    }
}

/// On stairs and ramps the way is as far between the levels as one has gone along them.
fn climb(leg: &mut Leg, steps: &[WalkStep]) {
    for s in steps {
        let (Some(from), Some(to), first, last) = (s.level, s.to_level, s.from as usize, s.to as usize) else {
            continue;
        };
        if from == to || first > last || last >= leg.path.len() {
            continue;
        }
        leg.levels.resize(leg.path.len(), None);
        let km = route::distances(&leg.path[first..=last], 0.);
        let all = km[km.len() - 1];
        for (level, km) in leg.levels[first..=last].iter_mut().zip(&km) {
            let share = if all > 0. { km / all } else { 0. };
            *level = Some(f64::from(from) + f64::from(to - from) * share);
        }
        leg.levels[last] = Some(to.into());
    }
}
fn fill_walk(leg: &mut Leg, w: &Walk) {
    leg.kind = "walk".into();
    if leg.path.len() < 2 {
        leg.path = way(&w.geometry).unwrap_or_else(|| {
            leg.approx = true;
            let ends = [&w.from, &w.to].into_iter().flatten();
            ends.filter_map(|e| place(e.pos.as_ref())).collect()
        });
    }
    leg.approx |= w.approximate;
    let index = |i: Option<u32>| i.map(|i| i as usize);
    (leg.approx_start, leg.approx_end) = (index(w.approx_start), index(w.approx_end));
    leg.levels = w.levels.iter().map(|l| l.level.map(f64::from)).collect();
    climb(leg, &w.steps);
    leg.covered = w.covered.iter().map(|c| (c.from as usize, c.to as usize, c.kind == UNDERPASS)).collect();
    let change = |s: &WalkStep| {
        let (from, to) = (s.level?, s.to_level?);
        let way = match s.kind {
            4 | 5 => "stairs",
            6 | 7 => "escalator",
            8 => "lift",
            9 | 10 => "ramp",
            _ => return None,
        };
        let at = *leg.path.get(s.from as usize)?;
        (from != to).then(|| Change { at, from: from.into(), to: to.into(), way: way.into(), art: vec![] })
    };
    leg.changes = w.steps.iter().filter_map(change).collect();
    // The door of a house is where the way ends, not where one changes.
    if matches!(w.kind, EGRESS | DIRECT) {
        leg.door = w.door.as_ref().and_then(|d| place(d.pos.as_ref()));
    }
}

/// Metres of a storey where the station's own heights are not known.
const STOREY: f64 = 4.5;
/// How high over the street the points of a walk are. `table`: the station's own levels, from the lowest.
fn heights(table: &[(f64, f64)], levels: &[Option<f64>]) -> Vec<f64> {
    if levels.iter().flatten().all(|l| *l == 0.) {
        return vec![];
    }
    let z = |id: f64| match table {
        [first, .., last] => {
            let beside = if id < first.0 { first } else { last };
            table.iter().find(|l| l.0 == id).map_or(beside.1 + (id - beside.0) * STOREY, |l| l.1)
        }
        _ => id * STOREY,
    };
    let height = |level: &Option<f64>| {
        let at = level.unwrap_or(0.);
        z(at.floor()) + (z(at.ceil()) - z(at.floor())) * (at - at.floor())
    };
    levels.iter().map(height).collect()
}

/// The host's words, in its language.
#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Words {
    platform: String,
    bay: String,
    pier: String,
    stairs: String,
    escalator: String,
    lift: String,
    ramp: String,
    /// What a screen reader says where a walk changes its level: "{way} up to level {level}".
    up: String,
    down: String,
}
impl Words {
    pub(super) fn noun(&self, noun: Noun) -> &str {
        match noun {
            Noun::Platform => &self.platform,
            Noun::Bay => &self.bay,
            Noun::Pier => &self.pier,
        }
    }
    pub(super) fn change(&self, c: &Change) -> String {
        let way = match c.way.as_str() {
            "stairs" => &self.stairs,
            "escalator" => &self.escalator,
            "lift" => &self.lift,
            "ramp" => &self.ramp,
            _ => return String::new(),
        };
        let said = if c.to > c.from { &self.up } else { &self.down };
        said.replace("{way}", way).replace("{level}", &route::level(c.to))
    }
}
