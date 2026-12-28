//! The committed data the tests read: the country's stops, their timetable lines, and the recorded cases.
#![allow(dead_code)]

use kante_sight::sign::{Service, Stop};
use kante_sight::{Area, Seen};
use serde_json::Value;
use std::collections::HashMap;
use std::path::PathBuf;

pub fn text(path: &str) -> String {
    let file = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../..").join(path);
    std::fs::read_to_string(&file).unwrap_or_else(|e| panic!("{}: {e}", file.display()))
}
pub fn json(path: &str) -> Value {
    serde_json::from_str(&text(path)).unwrap_or_else(|e| panic!("{path}: {e}"))
}
/// The first `{…}` of a data file the website loads as a script.
fn script(line: &str) -> Value {
    serde_json::Deserializer::from_str(&line[line.find('{').unwrap()..]).into_iter().next().unwrap().unwrap()
}
pub fn list(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], |a| a)
}
pub fn str(v: &Value) -> &str {
    v.as_str().unwrap_or("")
}
pub fn num(v: &Value) -> f64 {
    v.as_f64().unwrap_or(0.0)
}

pub struct Place {
    pub id: String,
    pub name: String,
    pub edges: Vec<((f64, f64), String)>,
}

pub struct Data {
    pub stops: Vec<Place>,
    pub at: HashMap<String, usize>,
    services: HashMap<String, Vec<Service>>,
}

pub fn metres(a: (f64, f64), b: (f64, f64)) -> f64 {
    ((a.0 - b.0) * a.1.to_radians().cos()).hypot(a.1 - b.1) * 111_195.0
}

impl Data {
    pub fn load() -> Self {
        let mut stops = Vec::new();
        for (id, s) in script(&text("data/stops/platforms.js"))["stops"].as_object().unwrap() {
            let edge = |e: &Value| ((num(&e[0]) / 1e5, num(&e[1]) / 1e5), str(&e[2]).to_owned());
            stops.push(Place {
                id: id.clone(),
                name: str(&s[0]).into(),
                edges: list(&s[2]).iter().map(edge).collect(),
            });
        }
        let mut services: HashMap<String, Vec<Service>> = HashMap::new();
        let folder = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stop-images/p");
        for file in std::fs::read_dir(folder).unwrap() {
            for line in std::fs::read_to_string(file.unwrap().path()).unwrap().lines() {
                // (the fingerprints of photos in front of it are most of the file)
                let Some(d) = line.rfind(r#""d":{"#) else { continue };
                let all: Value = script(&line[d + 4..]);
                for (id, rows) in all.as_object().unwrap() {
                    let split =
                        |v: &Value, by: char| str(v).split(by).filter(|s| !s.is_empty()).map(String::from).collect();
                    services.entry(id.clone()).or_default().extend(list(rows).iter().map(|r| Service {
                        edge: r[0].as_u64().map(|e| e as usize),
                        lines: split(&r[1], ' '),
                        destinations: split(&r[2], '|'),
                    }));
                }
            }
        }
        let at = stops.iter().enumerate().map(|(i, s): (usize, &Place)| (s.id.clone(), i)).collect();
        Self { stops, at, services }
    }
    /// The stops within `reach` metres, nearest first: their places in `stops`, and as the crate wants them.
    pub fn around(&self, here: (f64, f64), reach: f64) -> (Vec<usize>, Vec<Stop>) {
        let far = |s: &Place| s.edges.iter().map(|e| metres(here, e.0)).fold(f64::INFINITY, f64::min);
        let is_near =
            |s: &&Place| s.edges.iter().any(|e| (e.0 .1 - here.1).abs() < 0.01 && (e.0 .0 - here.0).abs() < 0.02);
        let near = self.stops.iter().filter(is_near).map(|s| (far(s), self.at[&s.id]));
        let mut near: Vec<(f64, usize)> = near.filter(|(d, _)| *d <= reach).collect();
        near.sort_by(|a, b| a.0.total_cmp(&b.0));
        near.truncate(40);
        let stop = |&(distance, i): &(f64, usize)| {
            let s = &self.stops[i];
            let edges = s.edges.iter().map(|e| e.1.clone()).collect();
            Stop {
                name: s.name.clone(),
                distance,
                edges,
                services: self.services.get(&s.id).cloned().unwrap_or_default(),
            }
        };
        (near.iter().map(|n| n.1).collect(), near.iter().map(stop).collect())
    }
    pub fn services(&self, id: &str) -> &[Service] {
        self.services.get(id).map_or(&[], |s| s)
    }
    pub fn country(&self) -> kante_sight::sign::Country {
        kante_sight::sign::Country::new(self.stops.iter().map(|s| (s.name.as_str(), s.edges[0].0)))
    }
}

/// `[text, score, x, y, w, h]`
pub fn seen(v: &Value) -> Seen {
    Seen { text: str(&v[0]).into(), score: num(&v[1]), at: Area::new(num(&v[2]), num(&v[3]), num(&v[4]), num(&v[5])) }
}
