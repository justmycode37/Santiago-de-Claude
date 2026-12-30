//! Directions and live progress for a local graph walk. Only public landmarks
//! share the graph cache. Neither queries nor fixes are retained here.
mod follow;
mod places;
mod runs;
mod words;

use super::ways;
use kante_ways::{Kind, Kind::*, Prefs, Route, Segment};
pub(super) use places::Landmarks;
use places::Place;
use serde::Deserialize;
use serde_json::{json, Value};

type Point = [f64; 3];

fn dist_xy(a: Point, b: Point) -> f64 {
    (a[0] - b[0]).hypot(a[1] - b[1])
}
fn round(x: f64) -> f64 {
    (x + 0.5).floor()
}
fn rd(x: f64) -> f64 {
    round(x * 100.) / 100.
}
fn key(s: &Value) -> String {
    kante_ways::platform_key(&places::label(&s["ref"]))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    Ask(Ask),
    Follow(Box<follow::Fix>),
    Level { levels: Vec<places::Level>, at: f64 },
    Metres(f64),
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Ask {
    id: u64,
    what: String,
    #[serde(default)]
    from: Value,
    #[serde(default)]
    to: Value,
    #[serde(default)]
    prefs: Prefs,
    /// Short distances spoken to the metre where the UI also lists exact metres.
    #[serde(default)]
    exact: bool,
    /// Include localization arguments alongside the English sentences.
    #[serde(default)]
    localize: bool,
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::Ask(q) => q.route(),
            Self::Level { levels, at } => json!(places::level_name(&levels, at)),
            Self::Metres(m) => json!(words::distance(m, true)),
            Self::Follow(f) => f.answer(),
        }
    }
}

impl Ask {
    fn route(&self) -> Value {
        let Some(model) = ways::get(self.id) else { return json!({"expired":true}) };
        let graph = &model.graph;
        let route = if self.what == "walk" {
            graph.walk(&self.from, &self.to, &self.prefs)
        } else {
            graph.route(&self.from, &self.to, &self.prefs)
        };
        let r = match route {
            Ok(r) => r,
            Err(reason) => return json!({"fail":reason}),
        };
        let mut result = json!(r);
        result["steps"] = json!(words::steps(&model.names, &r, self.exact, self.localize));
        let (notice, said) = words::notices(&r, &self.prefs);
        if let Some(text) = notice {
            result["notice"] = json!(text)
        }
        if self.localize {
            result["said"] = json!(said)
        }
        if let Some(start) = words::assumed(&model, &r, self, true) {
            result["fromAssumed"] = start
        }
        if let Some(end) = words::assumed(&model, &r, self, false) {
            result["toAssumed"] = end
        }
        json!({"route":result})
    }
}

#[cfg(test)]
mod tests;
