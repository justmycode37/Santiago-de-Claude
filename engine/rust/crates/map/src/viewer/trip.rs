//! What a host says of a station by itself: the way through it as the rules answer it, vehicles at its platforms, and where
//! the traveller is.
use kante_station::architecture::viewer::way::Route;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;

pub type Point = [f64; 2];

/// The answer of the rules to a question for a way (`stationSteps`, `directions`).
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Trip {
    /// Metres east and north in the station, and the level.
    pub points: Vec<[f64; 3]>,
    /// Metres from its start.
    pub dists: Vec<f64>,
    pub steps: Vec<Step>,
    /// It lies on the floors already as one walks there.
    pub laid: bool,
    /// One is there.
    pub same: bool,
    /// The platform or stop it leads to: which of the station's it is, or that itself.
    pub to_stop: Value,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Step {
    pub kind: String,
    pub from: usize,
    pub to: usize,
    #[serde(default)]
    pub level: f64,
    #[serde(default)]
    pub to_level: f64,
    pub dir: Option<String>,
    pub turn: Option<String>,
    #[serde(default)]
    pub seconds: f64,
}
impl Step {
    pub fn walks(&self) -> bool {
        matches!(&*self.kind, "walk" | "arrive")
    }
}
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Stop {
    #[serde(rename = "ref")]
    platform: Value,
    pub name: Option<String>,
    pub mode: Option<String>,
}
impl Stop {
    pub fn platform(&self) -> String {
        match &self.platform {
            Value::String(s) => s.clone(),
            Value::Number(n) => n.to_string(),
            _ => String::new(),
        }
    }
}
impl Trip {
    /// It can be drawn: each step is on its points.
    pub fn is_sound(&self) -> bool {
        let n = self.points.len();
        n > 0
            && self.dists.len() == n
            && self.points.iter().flatten().chain(&self.dists).all(|v| v.is_finite())
            && self.steps.iter().all(|s| s.from <= s.to && s.to < n)
    }
    /// The same for the crate that lays it on the floors.
    /// - `height`: metres over the street of a level
    pub fn route(&self, height: impl Fn(f64) -> f64) -> Route {
        if self.same {
            return Route::default();
        }
        let row = |(&[x, y, level], &along): (&[f64; 3], &f64)| [x, y, level, height(level), along];
        let step = |s: &Step| kante_station::architecture::viewer::way::Step {
            from: s.from,
            to: s.to,
            seconds: s.seconds,
            kind: s.kind.clone(),
        };
        Route {
            points: self.points.iter().zip(&self.dists).map(row).collect(),
            steps: self.steps.iter().map(step).collect(),
            laid: self.laid,
        }
    }
    /// The point so many metres along; in a lift the later one.
    pub fn at(&self, metres: f64) -> [f64; 3] {
        let i = self.dists.partition_point(|d| *d <= metres).clamp(1, self.points.len().max(2) - 1);
        let (Some(a), Some(b)) = (self.points.get(i - 1), self.points.get(i)) else {
            return self.points.first().copied().unwrap_or_default();
        };
        let (from, to) = (self.dists[i - 1], self.dists[i]);
        let t = if to > from { ((metres - from) / (to - from)).clamp(0., 1.) } else { 1. };
        std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t)
    }
}

/// A train, tram or bus where the rules have put it (`formation`).
#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Vehicle {
    pub role: Role,
    pub layout: Layout,
    /// The coaches to use, by their numbers in it.
    #[serde(default)]
    pub targets: Vec<i32>,
    pub sector: Option<String>,
    pub door: Option<Door>,
    /// That is the nearest door, not one of a coach of the traveller's class.
    #[serde(default)]
    pub nearest: bool,
    #[serde(default)]
    pub title: String,
    /// Degrees from the north, the way it leaves.
    pub heading: Option<f64>,
    /// The timetable's, where its coaches are not known.
    #[serde(default)]
    pub sectors: Vec<String>,
    /// As they are here as a rule: nothing is known of the real one.
    #[serde(default)]
    pub usual: bool,
}
#[derive(Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Role {
    Board,
    Alight,
}
#[derive(Clone, Deserialize)]
pub struct Door {
    pub xy: Point,
    pub inside: Point,
}
#[derive(Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Layout {
    pub kind: String,
    pub level: f64,
    pub cars: Vec<Car>,
    pub side: Point,
    pub narrow: bool,
    /// Only where such trains stand.
    pub approx: bool,
}
#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Car {
    pub a: Point,
    pub b: Point,
    pub idx: i32,
    #[serde(default)]
    pub nose_a: bool,
    #[serde(default)]
    pub nose_b: bool,
    pub coach: Option<Coach>,
}
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Coach {
    pub kind: Option<String>,
    /// 1, 2, or 12 for both.
    #[serde(alias = "classes")]
    pub cls: Option<i32>,
    pub closed: bool,
    pub recommended: bool,
    pub declassed: bool,
    pub sectors: Vec<String>,
    /// What its sign says in place of its class.
    pub sign: Option<String>,
}

/// Where the phone says one is.
#[derive(Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Fix {
    /// Longitude and latitude; or metres in the station.
    pub at: Option<Point>,
    pub xy: Option<Point>,
    pub level: Option<f64>,
    /// The level is certain.
    pub sure: bool,
    pub accuracy: Option<f64>,
    /// Degrees from the north.
    pub heading: Option<f64>,
}

/// What is written there in the traveller's language, by the English words for it.
#[derive(Default)]
pub struct Words(pub HashMap<String, String>);
impl Words {
    pub fn say<'a>(&'a self, english: &'a str) -> &'a str {
        self.0.get(english).map_or(english, |s| s)
    }
    /// The same with what stands in place of its `{}`, one after the other.
    pub fn with(&self, english: &str, parts: &[&str]) -> String {
        parts.iter().fold(self.say(english).to_owned(), |text, p| text.replacen("{}", p, 1))
    }
}
