//! Directions and live progress for a local graph walk. Only public landmarks
//! share the graph cache. Neither queries nor fixes are retained here.
mod cues;
mod follow;
mod journey;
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
    Cues(cues::Cues),
    Beacon(f64),
    Follow(Box<follow::Fix>),
    Journey(Box<journey::Journey>),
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
            Self::Cues(c) => c.answer(),
            Self::Beacon(ahead) => cues::beacon(ahead),
            Self::Level { levels, at } => json!(places::level_name(&levels, at)),
            Self::Metres(m) => json!(words::distance(m, true)),
            Self::Follow(f) => f.answer(),
            Self::Journey(j) => j.route(),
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
        let mut steps = words::steps(&model.names, &r, self.exact, self.localize);
        let mut points: Vec<_> = r.pts.iter().map(|p| p.map(rd)).collect();
        let mut edges: Vec<_> = r.segs.iter().map(|s| s.edge as i64).collect();
        let mut graph = Vec::new();
        let still = r.segs.is_empty();
        let dists = if still {
            points.push(points[0]);
            edges.push(-1);
            vec![0., 0.]
        } else if let Some(shape) = &r.shape {
            // The floor drawing subdivides graph edges. Both boundaries of a
            // step must refer to the same graph metres after subdivision.
            for step in &mut steps {
                for bound in ["from", "to"] {
                    let i = step[bound].as_u64().unwrap() as usize;
                    step[bound] = json!(shape.starts[i]);
                }
            }
            if self.localize {
                graph = points
                    .iter()
                    .zip(&shape.starts)
                    .map(|(point, index)| json!({"point":point,"index":index}))
                    .collect();
            }
            edges = shape.segs.iter().map(|&i| edges[i]).collect();
            points = shape.pts.clone();
            shape.dists.clone()
        } else {
            r.dists.clone()
        };
        let (sc, dc) = (&r.src_cand, &r.dst_cand);
        let to_dist = if r.incomplete { dist_xy(*r.pts.last().unwrap(), dc.point) } else { dc.dist };
        let mut result = json!({
            "points":points, "nodes":r.nodes, "length":r.length, "seconds":r.seconds, "steps":steps,
            "dists":dists, "edges":edges, "fromDist":rd(sc.dist), "toDist":rd(to_dist),
            "same":still && !r.incomplete, "laid":!still && r.shape.is_some(), "graph":graph,
            "fromStop":sc.stop, "toStop":dc.stop, "fromSectors":sc.sectors,
            "toSectors":dc.sectors.as_ref().filter(|_|!r.incomplete), "fromAt":sc.at, "toAt":!r.incomplete && dc.at,
            "incomplete":r.incomplete, "throughClosed":r.through, "blocked":r.blocked, "relaxed":r.relaxed,
            "closed":r.closures
        });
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
        json!({"directions":result})
    }
}

#[cfg(test)]
mod tests;
