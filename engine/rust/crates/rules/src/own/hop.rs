//! What an app tells of a vehicle: the hop it is on between two stops, as the engine's answer for the map has it.
use super::motion::{HopMotion, Mode};
use crate::geo::{decode, decode_at, encode, encode_at, Line, Place, FINE};
use crate::vehicle_map::likely::{Forecast, Times};
use crate::vehicle_map::run::{self, Table};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::sync::{Arc, OnceLock};

/// A way as it is encoded, and its line once somebody needs that: most vehicles are far away.
#[derive(Debug)]
pub struct Path {
    text: String,
    line: OnceLock<Arc<Line>>,
    /// Nobody knows a way: it goes straight.
    is_guess: bool,
}

fn write_path<S: Serializer>(p: &Option<Arc<Path>>, s: S) -> Result<S::Ok, S::Error> {
    p.as_ref().map(|p| &p.text).serialize(s)
}

fn read_path<'a, D: Deserializer<'a>>(d: D) -> Result<Option<Arc<Path>>, D::Error> {
    let text = Option::<String>::deserialize(d)?;
    Ok(text.map(|text| Arc::new(Path::told(text))))
}

impl Path {
    pub fn told(text: String) -> Self {
        Self { text, line: OnceLock::new(), is_guess: false }
    }
    pub fn laid(points: Vec<Place>) -> Self {
        Self { text: encode(&points), line: OnceLock::from(Arc::new(Line::new(points))), is_guess: false }
    }
    pub fn guessed(points: Vec<Place>) -> Self {
        Self { is_guess: true, ..Self::laid(points) }
    }
    pub fn is_guessed(&self) -> bool {
        self.is_guess
    }
    pub fn text(&self) -> &str {
        &self.text
    }
    pub fn line(&self) -> Arc<Line> {
        self.line.get_or_init(|| Arc::new(Line::new(decode(&self.text)))).clone()
    }
}

impl PartialEq for Path {
    fn eq(&self, b: &Self) -> bool {
        self.text == b.text
    }
}

/// A vehicle's way between two stops: a polyline that may be only part of the whole way (`start`…`end` are the shares of the whole way's length it starts and ends at), and how the vehicle moves on it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Deserialize, Serialize)]
#[serde(default)]
pub struct HopWay {
    #[cfg_attr(feature = "bindings", schemars(with = "Option<String>"))]
    #[serde(deserialize_with = "read_path", serialize_with = "write_path")]
    pub path: Option<Arc<Path>>,
    pub start: f64,
    pub end: f64,
    pub motion: Option<HopMotion>,
    pub survey: Option<Survey>,
    /// Only of a recording: how it was taken to run then. Else that follows from the rest (`vehicle_map::run`).
    pub run: Option<Vec<Vec<f64>>>,
    #[serde(skip)]
    pub table: Option<Arc<Table>>,
}

impl HopWay {
    pub fn share(&self, span: f64, f: f64) -> f64 {
        let run = self.table.as_ref().and_then(|table| run::sample(table, f));
        run.unwrap_or_else(|| super::motion::way_share(self.motion, span, f))
    }
    /// Works out how one of a mode runs on it in so many seconds.
    pub fn timed(&mut self, mode: Mode, seconds: f64) {
        self.table = match self.run.take() {
            Some(told) => told.try_into().ok().map(Arc::new),
            None => {
                let limits = self.survey.as_ref().and_then(|s| s.limits.as_ref());
                let known = limits.map(|limits| run::Known { start: self.start, end: self.end, limits });
                run::of(mode.number(), self.motion, seconds, known)
            }
        }
    }
}

/// A measured line. An app that measures tells of hundreds of them with each answer: as text they are a tenth of what they are as numbers.
#[derive(Clone, Debug, PartialEq, Deserialize, Serialize)]
#[serde(from = "String", into = "String")]
pub struct Laid(pub Vec<Place>);
impl From<String> for Laid {
    fn from(text: String) -> Self {
        Self(decode_at(&text, FINE))
    }
}
impl From<Laid> for String {
    fn from(l: Laid) -> Self {
        encode_at(&l.0, FINE)
    }
}

/// What an app has measured of a way, or a recording kept of that: where the tracks lie. The values themselves, as a renderer's own handles may be of another way later in the ride.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Survey {
    #[cfg_attr(feature = "bindings", schemars(with = "String"))]
    pub points: Laid,
    /// Kilometres up to each point, where they are not the line's own.
    pub cum: Option<Vec<f64>>,
    /// For each point whether what leads to it is in a tunnel (1), on a bridge (2) or neither (0), where the survey knows it.
    pub levels: Option<Vec<u8>>,
    /// The loop of a cable railway: from, to, its middle and its length.
    pub rope: Option<Vec<f64>>,
    /// The tracks before its start and beyond its end, and how many metres of them there are up to a buffer.
    #[cfg_attr(feature = "bindings", schemars(with = "Option<String>"))]
    pub tail: Option<Laid>,
    #[cfg_attr(feature = "bindings", schemars(with = "Option<String>"))]
    pub lead: Option<Laid>,
    /// The levels of those two.
    pub tail_levels: Option<Vec<u8>>,
    pub lead_levels: Option<Vec<u8>>,
    pub before: Option<f64>,
    pub after: Option<f64>,
    /// On which side of the line it is driven: kept as the app says it, and given back.
    pub side: Option<Vec<f64>>,
    pub passes: bool,
    /// How fast trains may go from its first point to its last: each 40 m in steps of 5 km/h; 0: not known.
    #[serde(default)]
    pub limits: Option<Arc<Vec<u8>>>,
}

impl Default for HopWay {
    fn default() -> Self {
        Self { path: None, start: 0.0, end: 1.0, motion: None, survey: None, run: None, table: None }
    }
}

/// The hop after the one it is on.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Deserialize, Serialize)]
pub struct Onward {
    pub seq: i64,
    pub to: Place,
    pub dep: f64,
    pub arr: f64,
    #[serde(default)]
    pub way: HopWay,
}

/// Times are Unix seconds on the engine's clock. One that stands at a stop goes from there to there.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Hop {
    pub from: Place,
    pub to: Place,
    pub dep: f64,
    pub arr: f64,
    /// The number of the stop it goes to, or stands at.
    pub seq: i64,
    #[serde(default)]
    pub way: HopWay,
    pub onward: Option<Onward>,
    /// The way it came to the stop it stands at or leaves.
    pub behind: Option<HopWay>,
    pub mode: Mode,
    /// It halts at the stop it goes to only where somebody wants it.
    #[serde(default)]
    pub on_request: bool,
    pub name: Option<String>,
    #[serde(default)]
    pub marks: Marks,
}

/// Where the cab of a tram of its line halts, at `from`, `to` and the stop after it: from there it is reckoned where the middle stands.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Deserialize, Serialize)]
#[serde(default)]
pub struct Marks {
    pub from: Option<Place>,
    pub to: Option<Place>,
    pub onward: Option<Place>,
}

impl Hop {
    /// Of one of which only its place is known.
    pub fn at(place: Place) -> Self {
        Self {
            from: place,
            to: place,
            dep: 0.,
            arr: 0.,
            seq: 0,
            way: HopWay::default(),
            onward: None,
            behind: None,
            mode: Mode::default(),
            on_request: false,
            name: None,
            marks: Marks::default(),
        }
    }
    pub fn stands(&self) -> bool {
        self.from == self.to
    }
}

/// One of the vehicles around, as the newest answer has it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Near {
    /// `tripID|serviceDate`
    pub id: String,
    pub hop: Hop,
    /// Metres.
    pub length: f64,
    /// Its times are measured ones, not the timetable's.
    #[serde(default = "yes")]
    pub is_live: bool,
    /// Of a train: how the engine found its times. It counts for those that are not their own.
    pub likely: Option<Forecast>,
}
impl Near {
    /// The times it most likely runs at.
    pub fn most_likely(mut self) -> Self {
        let Some(f) = self.likely.take().filter(|_| self.hop.mode == Mode::Rail) else { return self };
        let h = &mut self.hop;
        let now = Times { dep: h.dep, arr: h.arr, motion: h.way.motion };
        let next = h.onward.as_ref().map(|o| Times { dep: o.dep, arr: o.arr, motion: o.way.motion });
        let (now, next, _) = f.times(h.stands(), h.seq, now, next);
        (h.dep, h.arr) = (now.dep, now.arr);
        if let Some((o, next)) = h.onward.as_mut().zip(next) {
            (o.dep, o.arr) = (next.dep, next.arr)
        }
        self
    }
}

/// The ride of the journey that is followed: all of its hops.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Plan {
    pub id: String,
    pub hops: Vec<Hop>,
    pub length: f64,
    #[serde(default = "yes")]
    pub is_live: bool,
    /// The one that goes on as this one, with them on board.
    pub follows: Option<String>,
    /// It has been seen at a stop of late: somebody a quarter of an hour behind it is in another one.
    #[serde(default)]
    pub is_sure: bool,
    /// The numbers of the stops where they get on and off.
    pub from: Option<i64>,
    pub to: Option<i64>,
}

impl Plan {
    pub fn mode(&self) -> Mode {
        self.hops.first().map_or(Mode::Other, |h| h.mode)
    }
}

fn yes() -> bool {
    true
}
