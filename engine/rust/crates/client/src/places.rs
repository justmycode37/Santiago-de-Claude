//! Places in a browser: what is at a point as the server says it, and a search by name over the parts of the index the
//! words need, which knows a little less than the server's (`kante_search::shards`).
use kante_answer::{file, places::Places};
use kante_core::{BBox, Ground, LatLon};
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
    suggestions: crate::suggest::Cache,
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
        let text = text.map(|catalog| Text {
            catalog,
            parts: HashMap::new(),
            now: None,
            release,
            suggestions: Default::default(),
        });
        Local { parts: Arc::new(RwLock::new(Parts { near, text })), sources: Arc::new(sources), ground }
    }
    pub fn suggest(&self, req: kante_answer::pb::SearchRequest) -> anyhow::Result<crate::Answer> {
        let parts = self.parts.read().unwrap();
        let Some(text) = &parts.text else { return Ok(crate::suggest::miss()) };
        text.suggestions.answer(&text.catalog, req)
    }
    /// Collect unloaded `near/` shard names covering `b` without marking them wanted on `ground`.
    pub fn predict_near(&self, b: &BBox, out: &mut Vec<String>) {
        if let Some(near) = &self.parts.read().unwrap().near {
            near.missing_in(b, out);
        }
    }
    pub fn add(&self, file: &str, data: &[u8], release: u64) -> anyhow::Result<()> {
        let mut p = self.parts.write().unwrap();
        if file.starts_with("suggest/") {
            let text = p.text.as_mut().ok_or_else(|| anyhow::anyhow!("no text catalog"))?;
            return text.suggestions.add(file, file::read_one(data, release)?, &text.catalog);
        }
        match (file.strip_prefix("search/").and_then(|k| k.parse().ok()), p.near.as_mut()) {
            (None, Some(near)) if file.starts_with("kinds/") => near.add_kinds(file, file::read_one(data, release)?)?,
            (None, Some(near)) => {
                file::check_v4_header(data, release)?;
                near.add_raw(file, data.into(), decode_near_v4);
            }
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
        let mut parts = self.parts.write().unwrap();
        if let Some(near) = &mut parts.near {
            near.rest_kinds();
        }
        if let Some(t) = &mut parts.text {
            t.now = None;
            t.suggestions = Default::default();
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
                self.ground.want(kante_search::near::OUTSIDE_COVERAGE.into());
            }
        }
        t.now.as_ref().map(|n| n.1.search(q, near, within, limit)).unwrap_or_default()
    }
    fn search_tags_named(
        &self,
        tags: &[&str],
        q: &str,
        near: LatLon,
        within: Option<BBox>,
        radius_m: f32,
        limit: usize,
        named: usize,
    ) -> Vec<Hit> {
        let parts = self.parts.read().unwrap();
        let Some(index) = &parts.near else {
            self.ground.want(kante_search::near::OUTSIDE_COVERAGE.into());
            return Vec::new();
        };
        index.search_tags_named(tags, q, near, within, radius_m, limit, named)
    }
    fn resolve(&self, id: &str, near: Option<LatLon>) -> Option<Hit> {
        self.parts.read().unwrap().near.as_ref()?.resolve(id, near)
    }
    fn reverse(&self, pos: LatLon) -> Option<Hit> {
        self.parts.read().unwrap().near.as_ref()?.reverse(pos)
    }
    fn has_tags(&self) -> bool {
        // A missing optional tile is a miss. Never return a partial list.
        true
    }
    fn sources(&self) -> &[String] {
        &self.sources
    }
}

fn decode_near_v4(data: &[u8]) -> anyhow::Result<kante_search::near::Near> {
    let raw = file::inflate_v4(data, 0)?.1;
    kante_search::near::Near::decode_compact(&raw)
}
