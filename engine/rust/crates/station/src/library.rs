//! The stations a host has opened. It keeps their public files packed, and the last few ready. So a handle never expires,
//! and no host has to send a station twice.
use crate::architecture::viewer;
use flate2::{read::DeflateDecoder, write::DeflateEncoder, Compression};
use kante_ways::{file, Station};
use serde::Deserialize;
use serde_json::Value;
use std::collections::VecDeque;
use std::io::{Read, Write};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};

/// So many are kept ready.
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

/// An open station: the graph of its ways, and its files as they were read.
pub struct Opened {
    pub graph: Station,
    source: Arc<Source>,
    drawn: OnceLock<Result<Arc<viewer::Station>, String>>,
}
impl Opened {
    fn new(source: Arc<Source>) -> Result<Self, String> {
        let graph = Station::new(&unpack(&source.model)?)?;
        Ok(Self { graph, source, drawn: OnceLock::new() })
    }

    /// The model and its solid as the file reader answers them, with all that is only drawn.
    pub fn records(&self) -> (Value, Option<Value>) {
        (self.source.model(), self.source.solid())
    }
    pub fn model(&self) -> Value {
        self.source.model()
    }

    /// What the 3D viewer needs of the station, read once.
    pub fn drawn(&self) -> Result<Arc<viewer::Station>, String> {
        self.drawn.get_or_init(|| viewer::Station::new(self.records()).map(Arc::new)).clone()
    }
}

struct Library {
    sources: Vec<Arc<Source>>,
    ready: VecDeque<(u64, Arc<Opened>)>,
}
static LIBRARY: Mutex<Library> = Mutex::new(Library { sources: vec![], ready: VecDeque::new() });
impl Library {
    fn keep(&mut self, id: u64, station: Arc<Opened>) {
        self.ready.retain(|(other, _)| *other != id);
        self.ready.push_front((id, station));
        self.ready.truncate(READY);
    }
}
fn library() -> std::sync::MutexGuard<'static, Library> {
    LIBRARY.lock().unwrap_or_else(PoisonError::into_inner)
}

pub fn get(id: u64) -> Option<Arc<Opened>> {
    let source = {
        let mut all = library();
        let source = all.sources.get(usize::try_from(id).ok()?.checked_sub(1)?)?.clone();
        if let Some((_, station)) = all.ready.iter().find(|(other, _)| *other == id) {
            let station = station.clone();
            all.keep(id, station.clone());
            return Some(station);
        }
        source
    };
    // (it could be read when it was opened)
    let station = Arc::new(Opened::new(source).ok()?);
    library().keep(id, station.clone());
    Some(station)
}

impl Load {
    fn read(self) -> Result<Arc<Source>, String> {
        let (model, solid) = match self {
            Self::Station { model, solid } => {
                (model.read(file::model)?, solid.map(|s| s.read(file::solid)).transpose()?)
            }
            Self::Layout { layout, key } => {
                let mut plan = file::layout(file::payload(&layout)?, &key)?;
                (plan["model"].take(), Some(plan["solid"].take()))
            }
        };
        Ok(Arc::new(Source { model: pack(&model), solid: solid.as_ref().map(pack) }))
    }
    /// Its handle.
    pub fn open(self) -> Result<u64, String> {
        let source = self.read()?;
        if let Some(i) = library().sources.iter().position(|s| *s == source) {
            return Ok(i as u64 + 1);
        }
        let station = Arc::new(Opened::new(source.clone())?);
        let mut all = library();
        // (another thread may have opened it meanwhile)
        let at = all.sources.iter().position(|s| *s == source).unwrap_or(all.sources.len());
        if at == all.sources.len() {
            all.sources.push(source);
        }
        let id = at as u64 + 1;
        all.keep(id, station);
        Ok(id)
    }
}
