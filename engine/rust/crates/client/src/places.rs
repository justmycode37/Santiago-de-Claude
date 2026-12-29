//! Places in a browser: what is at a point as the server says it, and a search by name over the parts of the index the
//! words need, which knows a little less than the server's (`kante_search::shards`).
use kante_answer::{file, places::Places};
use kante_core::{flat::Aside, BBox, Ground, LatLon};
use kante_search::{
    near::{NearCatalog, NearPlaces},
    shards::{Catalog, LocalIndex, Shard},
    Hit,
};
use std::collections::HashMap;
use std::sync::{Arc, RwLock};

pub struct Text {
    catalog: Catalog,
    parts: HashMap<u32, Vec<u8>>,
    now: Option<(Vec<u32>, LocalIndex)>,
    release: u64,
}
#[derive(Default)]
pub struct Parts {
    pub near: Option<NearPlaces>,
    pub text: Option<Text>,
}
#[derive(Clone)]
pub struct Local {
    parts: Arc<RwLock<Parts>>,
    sources: Arc<Vec<String>>,
    ground: Arc<Ground>,
}

impl Local {
    pub fn new(near: Option<NearCatalog>, text: Option<Catalog>, ground: Arc<Ground>, release: u64) -> Local {
        let near = near.map(|c| NearPlaces::new(c, ground.clone()));
        let sources = near.as_ref().map(|n| n.sources().to_vec()).unwrap_or_default();
        let text = text.map(|catalog| Text { catalog, parts: HashMap::new(), now: None, release });
        Local { parts: Arc::new(RwLock::new(Parts { near, text })), sources: Arc::new(sources), ground }
    }
    pub fn add(&self, file: &str, data: &[u8], release: u64, aside: &Aside) -> anyhow::Result<()> {
        let mut p = self.parts.write().unwrap();
        match (file.strip_prefix("search/").and_then(|k| k.parse().ok()), p.near.as_mut()) {
            (None, Some(near)) => near.add(file, file::read_one(data, release)?, aside),
            (Some(key), _) => {
                if let Some(t) = &mut p.text {
                    file::read_one::<Shard>(data, release)?; // (kept as it came, which is smaller, but only if it is whole)
                    t.parts.insert(key, data.to_vec());
                }
            }
            _ => {}
        }
        Ok(())
    }
    /// The names of the last search, put together: quickly done again.
    pub fn rest(&self) {
        if let Some(t) = &mut self.parts.write().unwrap().text {
            t.now = None;
        }
    }
    /// Between two questions.
    pub fn trim(&self) {
        let mut p = self.parts.write().unwrap();
        if let Some(n) = &mut p.near {
            n.trim();
        }
        if let Some(t) = p.text.as_mut().filter(|t| t.parts.len() > 60) {
            t.parts.clear();
        }
    }
}

impl Places for Local {
    fn search_within(&self, q: &str, near: Option<LatLon>, within: Option<BBox>, limit: usize) -> Vec<Hit> {
        let mut p = self.parts.write().unwrap();
        let Some(t) = &mut p.text else { return Vec::new() };
        let keys = t.catalog.keys(q);
        if t.now.as_ref().is_none_or(|n| n.0 != keys) {
            let missing: Vec<_> = keys.iter().filter(|k| !t.parts.contains_key(k)).collect();
            if !missing.is_empty() {
                for k in missing {
                    self.ground.want(format!("search/{k}"));
                }
                return Vec::new();
            }
            let parts = keys
                .iter()
                .map(|k| Ok((*k, file::read_one(&t.parts[k], t.release)?)))
                .collect::<anyhow::Result<Vec<_>>>();
            t.now = parts.and_then(|parts| t.catalog.assemble(parts)).ok().map(|ix| (keys, ix));
            if t.now.is_none() {
                self.ground.want(kante_search::near::ELSEWHERE.into());
            }
        }
        t.now.as_ref().map(|n| n.1.search(q, near, within, limit)).unwrap_or_default()
    }
    fn search_tags_named(
        &self,
        _: &[&str],
        _: &str,
        _: LatLon,
        _: Option<BBox>,
        _: f32,
        _: usize,
        _: usize,
    ) -> Vec<Hit> {
        Vec::new()
    }
    fn resolve(&self, id: &str, near: Option<LatLon>) -> Option<Hit> {
        self.parts.read().unwrap().near.as_ref()?.resolve(id, near)
    }
    fn reverse(&self, pos: LatLon) -> Option<Hit> {
        self.parts.read().unwrap().near.as_ref()?.reverse(pos)
    }
    fn has_tags(&self) -> bool {
        false
    }
    fn sources(&self) -> &[String] {
        &self.sources
    }
}
