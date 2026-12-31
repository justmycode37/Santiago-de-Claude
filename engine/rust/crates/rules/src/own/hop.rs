//! What an app tells of a vehicle: the hop it is on between two stops, as the engine's answer for the map has it.
use super::motion::{HopMotion, Mode};
use crate::geo::{decode, decode_at, encode, encode_at, Line, Place, FINE};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::sync::{Arc, OnceLock};

/// A way as it is encoded, and its line once somebody needs that: most vehicles are far away.
#[derive(Debug)]
pub struct Path {
    text: String,
    line: OnceLock<Arc<Line>>,
}

fn write_path<S: Serializer>(p: &Option<Arc<Path>>, s: S) -> Result<S::Ok, S::Error> {
    p.as_ref().map(|p| &p.text).serialize(s)
}

fn read_path<'a, D: Deserializer<'a>>(d: D) -> Result<Option<Arc<Path>>, D::Error> {
    let text = Option::<String>::deserialize(d)?;
    Ok(text.map(|text| Arc::new(Path { text, line: OnceLock::new() })))
}

impl Path {
    pub fn laid(points: Vec<Place>) -> Self {
        Self { text: encode(&points), line: OnceLock::from(Arc::new(Line::new(points))) }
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
    pub run: Option<Vec<Vec<f64>>>,
}

impl HopWay {
    pub fn share(&self, span: f64, f: f64) -> f64 {
        self.run
            .as_ref()
            .and_then(|r| r.as_slice().try_into().ok())
            .and_then(|table| crate::vehicle_map::run::sample(table, f))
            .unwrap_or_else(|| super::motion::way_share(self.motion, span, f))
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
pub struct Survey {
    #[cfg_attr(feature = "bindings", schemars(with = "String"))]
    pub points: Laid,
    /// Kilometres up to each point, where they are not the line's own.
    pub cum: Option<Vec<f64>>,
    /// The loop of a cable railway: from, to, its middle and its length.
    pub rope: Option<Vec<f64>>,
    /// The tracks before its start and beyond its end, and how many metres of them there are up to a buffer.
    #[cfg_attr(feature = "bindings", schemars(with = "Option<String>"))]
    pub tail: Option<Laid>,
    #[cfg_attr(feature = "bindings", schemars(with = "Option<String>"))]
    pub lead: Option<Laid>,
    pub before: Option<f64>,
    pub after: Option<f64>,
    /// On which side of the line it is driven: kept as the app says it, and given back.
    pub side: Option<Vec<f64>>,
    pub passes: bool,
}

impl Default for HopWay {
    fn default() -> Self {
        Self { path: None, start: 0.0, end: 1.0, motion: None, survey: None, run: None }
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
}

impl Hop {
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
