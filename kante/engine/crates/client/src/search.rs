//! Binary transport for on-demand pieces of the Kante text index.
use anyhow::{ensure, Result};
use bincode::Options;
use kante_search::shards::{Catalog, Shard};
const MAGIC: &[u8] = b"KANTE-SEARCH\x02";

#[cfg(not(target_arch = "wasm32"))]
pub fn export(dir: &std::path::Path, out: &std::path::Path) -> Result<()> {
    use flate2::{write::GzEncoder, Compression};
    use std::{
        fs,
        io::{BufWriter, Write},
    };
    fn write(path: std::path::PathBuf, value: &impl serde::Serialize) -> Result<u64> {
        let mut gz = GzEncoder::new(Vec::new(), Compression::default());
        {
            let mut w = BufWriter::new(&mut gz);
            w.write_all(MAGIC)?;
            bincode::DefaultOptions::new().serialize_into(&mut w, value)?;
            w.flush()?;
        }
        let data = gz.finish()?;
        fs::write(path, &data)?;
        Ok(data.len() as u64)
    }
    let ix = kante_search::load(&dir.join("search.bin"))?;
    let tt: kante_core::Timetable =
        kante_core::io::load(&dir.join("timetable.bin"), kante_core::TIMETABLE_SCHEMA)?;
    ensure!(
        ix.feed_version() == tt.feed_version && ix.station_count() as usize == tt.stations.len(),
        "search index does not match timetable"
    );
    fs::create_dir_all(out)?;
    ensure!(
        out.read_dir()?.next().is_none(),
        "export search into an empty directory"
    );
    let mut bytes = 0;
    let mut count = 0;
    let catalog = ix.shards(&tt, |key, shard| {
        bytes += write(out.join(format!("{key}.bin")), shard)?;
        count += 1;
        Ok(())
    })?;
    bytes += write(out.join("index.bin"), &catalog)?;
    eprintln!(
        "{count} search files plus catalog, {bytes} bytes, {:?}",
        ix.stats()
    );
    Ok(())
}

use kante_search::shards::LocalIndex;
use std::io::{BufReader, Read};

fn decode<T: serde::de::DeserializeOwned>(data: &[u8]) -> Result<T> {
    let mut r = BufReader::new(flate2::bufread::GzDecoder::new(data));
    let mut magic = [0; MAGIC.len()];
    r.read_exact(&mut magic)?;
    ensure!(magic == MAGIC, "unsupported search data");
    let value = bincode::DefaultOptions::new()
        .with_limit(64 << 20)
        .deserialize_from(&mut r)?;
    ensure!(
        r.read(&mut [0])? == 0 && r.into_inner().into_inner().is_empty(),
        "trailing search data"
    );
    Ok(value)
}

pub struct Search {
    catalog: Catalog,
    pending: Vec<(u32, Shard)>,
    current: Option<(Vec<u32>, LocalIndex)>,
}

impl Search {
    pub fn load(bytes: &[u8]) -> Result<Self> {
        Ok(Self {
            catalog: decode(bytes)?,
            pending: vec![],
            current: None,
        })
    }

    pub fn select(&mut self, q: &str) -> Vec<u32> {
        self.pending.clear();
        let keys = self.catalog.keys(q);
        if self.current.as_ref().is_some_and(|(old, _)| *old == keys) {
            return vec![];
        }
        self.current = None;
        keys
    }

    pub fn add(&mut self, key: u32, bytes: &[u8]) -> Result<()> {
        self.pending.push((key, decode(bytes)?));
        Ok(())
    }

    pub fn query(
        &mut self,
        q: &str,
        near: Option<kante_core::LatLon>,
        within: Option<kante_core::BBox>,
        limit: usize,
    ) -> Result<Vec<kante_search::Hit>> {
        let keys = self.catalog.keys(q);
        if self.current.is_none() {
            ensure!(
                keys.iter().copied().eq(self.pending.iter().map(|p| p.0)),
                "incomplete search download"
            );
            self.current = Some((
                keys.clone(),
                self.catalog.assemble(std::mem::take(&mut self.pending))?,
            ));
        }
        let (loaded, index) = self.current.as_ref().unwrap();
        ensure!(*loaded == keys, "wrong search selection");
        Ok(index.search(q, near, within, limit))
    }
}

#[cfg(target_arch = "wasm32")]
mod web {
    use super::*;
    use crate::tiles::point;
    use serde_json::json;
    use wasm_bindgen::prelude::*;

    fn js(e: anyhow::Error) -> JsError {
        JsError::new(&e.to_string())
    }

    #[wasm_bindgen]
    pub struct Geocoder(Search);

    #[wasm_bindgen]
    impl Geocoder {
        #[wasm_bindgen(constructor)]
        pub fn new(data: &[u8]) -> Result<Geocoder, JsError> {
            Search::load(data).map(Geocoder).map_err(js)
        }

        pub fn select(&mut self, q: &str) -> Vec<u32> {
            self.0.select(q)
        }
        pub fn add(&mut self, key: u32, data: &[u8]) -> Result<(), JsError> {
            self.0.add(key, data).map_err(js)
        }

        pub fn query(
            &mut self,
            q: &str,
            near: &str,
            sw: &str,
            ne: &str,
            limit: usize,
        ) -> Result<String, JsError> {
            let near = (!near.is_empty())
                .then(|| point(near))
                .transpose()
                .map_err(js)?;
            let within = if sw.is_empty() && ne.is_empty() {
                None
            } else {
                Some(kante_core::BBox {
                    min: point(sw).map_err(js)?,
                    max: point(ne).map_err(js)?,
                })
            };
            let hits = self.0.query(q, near, within, limit).map_err(js)?;
            let results: Vec<_> = hits.into_iter().map(|h| {
                let target = if h.station.is_some() {json!(h.id)} else {json!({"lat":h.pos.lat_deg(),"lon":h.pos.lon_deg()})};
                let modes = h.station.map(|s| self.0.catalog.modes(s)).unwrap_or(0);
                json!({"modes":modes,"id":h.id,"name":h.name,"kind":h.kind,"detail":h.detail,"icon":h.icon,"category":h.category,
                    "tag":h.tag,"prominence":h.prominence,"distM":near.map(|p| p.dist_m(&h.pos) as u32),
                    "pos":{"latE7":h.pos.lat,"lonE7":h.pos.lon},"target":target})
            }).collect();
            Ok(json!({"feed":self.0.catalog.feed(),"results":results}).to_string())
        }
    }
}

#[cfg(not(target_arch = "wasm32"))]
pub fn spatial(dir: &std::path::Path, out: &std::path::Path) -> Result<()> {
    use flate2::{write::GzEncoder, Compression};
    use std::{fs, io::BufWriter};
    let ix = kante_search::load(&dir.join("search.bin"))?;
    fs::create_dir_all(out)?;
    let mut keys = vec![];
    ix.spatial(|key, hits| {
        let rows: Vec<_> = hits
            .iter()
            .map(|h| {
                (
                    h.pos.lat,
                    h.pos.lon,
                    &h.id,
                    &h.name,
                    &h.detail,
                    &h.tag,
                    &h.category,
                    &h.icon,
                    h.prominence,
                    &h.info,
                )
            })
            .collect();
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        let mut writer = BufWriter::new(&mut encoder);
        serde_json::to_writer(&mut writer, &rows)?;
        std::io::Write::flush(&mut writer)?;
        drop(writer);
        fs::write(out.join(format!("{key}.bin")), encoder.finish()?)?;
        keys.push(key.to_owned());
        Ok(())
    })?;
    fs::write(out.join("index.json"), serde_json::to_vec(&keys)?)?;
    eprintln!("{} address and POI cells", keys.len());
    Ok(())
}
