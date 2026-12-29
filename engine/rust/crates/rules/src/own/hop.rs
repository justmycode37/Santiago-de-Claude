//! What an app tells of a vehicle: the hop it is on between two stops, as the engine's answer for the map has it.
use super::motion::{HopMotion, Mode};
use crate::geo::{decode, encode, Line, Place};
use serde::{Deserialize, Deserializer};
use std::sync::{Arc, OnceLock};

/// A way as it is encoded, and its line once somebody needs that: most vehicles are far away.
#[derive(Debug)]
pub struct Path {
    text: String,
    line: OnceLock<Arc<Line>>,
}

fn read_path<'a, D: Deserializer<'a>>(d: D) -> Result<Option<Arc<Path>>, D::Error> {
    let text = Option::<String>::deserialize(d)?;
    Ok(text.map(|text| Arc::new(Path { text, line: OnceLock::new() })))
}

impl Path {
    pub fn laid(points: Vec<Place>) -> Self {
        Self { text: encode(&points), line: OnceLock::from(Arc::new(Line::new(points))) }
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
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(default)]
pub struct HopWay {
    #[serde(deserialize_with = "read_path")]
    pub path: Option<Arc<Path>>,
    pub start: f64,
    pub end: f64,
    pub motion: Option<HopMotion>,
}

impl Default for HopWay {
    fn default() -> Self {
        Self { path: None, start: 0.0, end: 1.0, motion: None }
    }
}

/// The hop after the one it is on.
#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Onward {
    pub seq: i64,
    pub to: Place,
    pub dep: f64,
    pub arr: f64,
    #[serde(default)]
    pub way: HopWay,
}

/// Times are Unix seconds on the engine's clock. One that stands at a stop goes from there to there.
#[derive(Clone, Debug, PartialEq, Deserialize)]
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
    #[serde(default)]
    pub mode: Mode,
    /// It halts at the stop it goes to only where somebody wants it.
    #[serde(default)]
    pub on_request: bool,
}

impl Hop {
    pub fn stands(&self) -> bool {
        self.from == self.to
    }
}

/// One of the vehicles around, as the newest answer has it.
#[derive(Clone, Deserialize)]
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
#[derive(Clone, Deserialize)]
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
