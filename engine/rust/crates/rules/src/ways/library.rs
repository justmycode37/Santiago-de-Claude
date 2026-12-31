//! The stations a host has opened. It keeps their public files packed, and the
//! graphs of the last few ready. So a handle never expires, and no host has to
//! send a station twice.
use crate::architecture::viewer;
use crate::formation::berth::Berths;
use crate::indoor::Survey;
use crate::station_steps::Landmarks;
use flate2::{read::DeflateDecoder, write::DeflateEncoder, Compression};
use kante_ways::{active, file, Prefs, Route, Station};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::io::{Read, Write};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};

/// Parsed graphs that are kept.
const READY: usize = 4;

/// A published file as it is, or a record the reader has made of one.
#[derive(Deserialize)]
#[serde(untagged)]
pub enum Record {
    Text(String),
    Read(Value),
}
impl Record {
    fn read(self, kind: fn(Value, &str) -> Result<Value, &'static str>) -> Result<Value, &'static str> {
        match self {
            Self::Read(v) => Ok(v),
            Self::Text(text) => {
                let v = file::payload(&text)?;
                let key = v["key"].as_str().unwrap_or_default().to_owned();
                kind(v, &key)
            }
        }
    }
}

#[derive(Deserialize)]
#[serde(untagged)]
pub enum Load {
    /// One plan of a pack of compact layouts.
    Layout {
        layout: String,
        key: String,
    },
    Station {
        model: Record,
        solid: Option<Record>,
    },
}

#[derive(PartialEq)]
struct Source {
    model: Vec<u8>,
    solid: Option<Vec<u8>>,
}
impl Source {
    fn model(&self) -> Value {
        unpack(&self.model).unwrap_or_default()
    }
    fn solid(&self) -> Option<Value> {
        unpack(self.solid.as_ref()?).ok()
    }
}
fn pack(v: &Value) -> Vec<u8> {
    let mut out = DeflateEncoder::new(vec![], Compression::fast());
    // (into memory: neither can fail)
    let _ = out.write_all(v.to_string().as_bytes());
    out.finish().unwrap_or_default()
}
fn unpack(bytes: &[u8]) -> Result<Value, String> {
    let mut text = String::new();
    DeflateDecoder::new(bytes).read_to_string(&mut text).map_err(|e| e.to_string())?;
    serde_json::from_str(&text).map_err(|e| e.to_string())
}

pub(crate) struct Model {
    pub graph: Station,
    pub names: Landmarks,
    pub berths: Berths,
    source: Arc<Source>,
    bounds: Option<[f64; 4]>,
    /// How the station is on the day asked for last.
    survey: Mutex<Option<Arc<Survey>>>,
    drawn: OnceLock<Result<Arc<viewer::Station>, String>>,
}
impl Model {
    fn new(source: Arc<Source>) -> Result<Self, String> {
        let model = unpack(&source.model)?;
        let graph = Station::new(&model)?;
        let names = Landmarks::new(&model, &graph.stop_nodes);
        let bounds = Deserialize::deserialize(&model["bbox"]).ok();
        let berths = Berths::new(&model);
        Ok(Self { graph, names, berths, source, bounds, survey: Mutex::default(), drawn: OnceLock::new() })
    }

    /// The model and its solid as the file reader answers them, with all that is only drawn.
    pub fn records(&self) -> (Value, Option<Value>) {
        (self.source.model(), self.source.solid())
    }

    /// What the 3D viewer needs of the station, read once.
    pub fn drawn(&self) -> Result<Arc<viewer::Station>, String> {
        self.drawn.get_or_init(|| viewer::Station::new(self.records()).map(Arc::new)).clone()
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
        let s = Arc::new(Survey::new(&self.source.model(), &self.graph, day));
        *last = Some(s.clone());
        s
    }

    /// What is closed on a day, by its place in the model, and what is announced.
    pub fn closures(&self, day: &str) -> Value {
        let model = self.source.model();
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

struct Library {
    sources: Vec<Arc<Source>>,
    ready: VecDeque<(u64, Arc<Model>)>,
}
static LIBRARY: Mutex<Library> = Mutex::new(Library { sources: vec![], ready: VecDeque::new() });
impl Library {
    fn keep(&mut self, id: u64, model: Arc<Model>) {
        self.ready.retain(|(other, _)| *other != id);
        self.ready.push_front((id, model));
        self.ready.truncate(READY);
    }
}
fn library() -> std::sync::MutexGuard<'static, Library> {
    LIBRARY.lock().unwrap_or_else(PoisonError::into_inner)
}

pub(crate) fn get(id: u64) -> Option<Arc<Model>> {
    let source = {
        let mut all = library();
        let source = all.sources.get(usize::try_from(id).ok()?.checked_sub(1)?)?.clone();
        if let Some((_, model)) = all.ready.iter().find(|(other, _)| *other == id) {
            let model = model.clone();
            all.keep(id, model.clone());
            return Some(model);
        }
        source
    };
    // (it could be read when it was opened)
    let model = Arc::new(Model::new(source).ok()?);
    library().keep(id, model.clone());
    Some(model)
}

impl Load {
    pub fn open(self) -> Result<Value, String> {
        let (model, solid) = match self {
            Self::Station { model, solid } => {
                (model.read(file::model)?, solid.map(|s| s.read(file::solid)).transpose()?)
            }
            Self::Layout { layout, key } => {
                let mut plan = file::layout(file::payload(&layout)?, &key)?;
                (plan["model"].take(), Some(plan["solid"].take()))
            }
        };
        let source = Arc::new(Source { model: pack(&model), solid: solid.as_ref().map(pack) });
        let known = library().sources.iter().position(|s| *s == source);
        let id = match known {
            Some(i) => i as u64 + 1,
            None => {
                let model = Arc::new(Model::new(source.clone())?);
                let mut all = library();
                // (another thread may have opened it meanwhile)
                let at = all.sources.iter().position(|s| *s == source).unwrap_or(all.sources.len());
                if at == all.sources.len() {
                    all.sources.push(source);
                }
                let id = at as u64 + 1;
                all.keep(id, model);
                id
            }
        };
        let stops = get(id).ok_or("unreadable station")?.graph.stop_nodes.clone();
        Ok(json!({"id":id,"stopNodes":stops}))
    }
}
