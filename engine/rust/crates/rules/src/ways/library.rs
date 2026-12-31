//! What the rules know of an open station besides (`kante_station::library`), ready for the last few.
use crate::formation::berth::Berths;
use crate::indoor::Survey;
use crate::station_steps::Landmarks;
use kante_station::library;
pub use kante_station::library::{Load, Opened, Record};
use kante_ways::{active, Prefs, Route};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex, PoisonError};

/// So many are kept.
const READY: usize = 4;

pub(crate) struct Model {
    station: Arc<Opened>,
    pub names: Landmarks,
    pub berths: Berths,
    bounds: Option<[f64; 4]>,
    /// How the station is on the day asked for last.
    survey: Mutex<Option<Arc<Survey>>>,
}
impl Model {
    fn new(station: Arc<Opened>) -> Self {
        let model = station.model();
        let names = Landmarks::new(&model, &station.graph.stop_nodes);
        let bounds = Deserialize::deserialize(&model["bbox"]).ok();
        let berths = Berths::new(&model);
        Self { station, names, berths, bounds, survey: Mutex::default() }
    }

    /// Metres outside of the station.
    pub fn outside(&self, x: f64, y: f64) -> f64 {
        let Some([l, b, r, t]) = self.bounds else { return 0. };
        (l - x).max(x - r).max(0.).hypot((b - y).max(y - t).max(0.))
    }

    pub fn route(&self, what: &str, from: &Value, to: &Value, p: &Prefs) -> Result<Route, &'static str> {
        if what != "walk" {
            return self.graph.route(from, to, p);
        }
        // Without its floors a walk keeps the line of the graph.
        self.graph.survey(|| {
            let (mut model, solid) = self.records();
            model["solid"] = solid.unwrap_or_default();
            model
        });
        self.graph.walk(from, to, p)
    }

    /// The station as a phone in it finds its way: the open ways, and what signs can name.
    pub fn survey(&self, day: &str) -> Arc<Survey> {
        let mut last = self.survey.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(s) = last.as_ref().filter(|s| s.day == day) {
            return s.clone();
        }
        let s = Arc::new(Survey::new(&self.model(), &self.graph, day));
        *last = Some(s.clone());
        s
    }

    /// What is closed on a day, by its place in the model, and what is announced.
    pub fn closures(&self, day: &str) -> Value {
        let model = self.model();
        let rows = |v: &Value| v.as_array().cloned().unwrap_or_default();
        let closed = |v: &Value| {
            let shut = rows(v).into_iter().enumerate().filter(|(_, r)| active(&r["closed"], day));
            shut.map(|(i, _)| i).collect::<Vec<_>>()
        };
        let notices: Vec<_> = rows(&model["notices"])
            .into_iter()
            .filter(|n| n["text"].as_str().is_some_and(|t| !t.trim().is_empty()) && active(n, day))
            .collect();
        json!({"stops":closed(&model["stops"]),"entrances":closed(&model["entrances"]),
            "areas":closed(&model["areas"]),"connectors":closed(&model["connectors"]),
            "edges":closed(&model["graph"]["edges"]),"notices":notices})
    }
}

impl std::ops::Deref for Model {
    type Target = Opened;
    fn deref(&self) -> &Opened {
        &self.station
    }
}

static KNOWN: Mutex<VecDeque<(u64, Arc<Model>)>> = Mutex::new(VecDeque::new());
pub(crate) fn get(id: u64) -> Option<Arc<Model>> {
    let known = || KNOWN.lock().unwrap_or_else(PoisonError::into_inner);
    let had = known().iter().find(|(other, _)| *other == id).map(|(_, m)| m.clone());
    let model = match had {
        Some(model) => model,
        None => Arc::new(Model::new(library::get(id)?)),
    };
    let mut all = known();
    all.retain(|(other, _)| *other != id);
    all.push_front((id, model.clone()));
    all.truncate(READY);
    Some(model)
}

pub(super) fn open(load: Load) -> Result<Value, String> {
    let id = load.open()?;
    let stops = get(id).ok_or("unreadable station")?.graph.stop_nodes.clone();
    Ok(json!({"id":id,"stopNodes":stops}))
}
