//! Streams register addresses into per-tile temporary files matching [`TileSpec`]
//! so `doors` holds one tile's addresses at a time. Record: lat, lon (i32), len (u32), UTF-8 label.

use crate::register::Address;
use anyhow::{Context, Result};
use kante_core::geo::{BBox, LatLon};
use kante_osm::buildings::TileSpec;
use kante_osm::pbf::TempFile;
use rustc_hash::FxHashSet;
use std::collections::{btree_map::Entry, BTreeMap};
use std::fs::File;
use std::io::{BufReader, BufWriter, Read, Seek, Write};

struct Tile { tmp: TempFile, w: BufWriter<File>, bytes: u64, count: usize }

pub struct RegisterTiles { spec: TileSpec, keys: FxHashSet<(i32, i32)>, tiles: BTreeMap<(i32, i32), Tile>, added: usize, touched: Vec<(i32, i32)> }
pub struct Mark { added: usize, tiles: Vec<((i32, i32), u64, usize)> }

impl RegisterTiles {
    pub fn new(spec: TileSpec, keys: &[(i32, i32)]) -> Self {
        Self { spec, keys: keys.iter().copied().collect(), tiles: BTreeMap::new(), added: 0, touched: Vec::new() }
    }
    pub fn len(&self) -> usize { self.added }
    pub fn is_empty(&self) -> bool { self.added == 0 }

    pub fn add(&mut self, pos: LatLon, label: &str) -> Result<()> {
        self.added += 1;
        self.spec.touched_by(&BBox { min: pos, max: pos }, &mut self.touched);
        for &k in &self.touched {
            if !self.keys.contains(&k) { continue; }
            let t = match self.tiles.entry(k) {
                Entry::Occupied(e) => e.into_mut(),
                Entry::Vacant(e) => {
                    let (tmp, f) = TempFile::new(&format!("register_{}_{}", k.0, k.1))?;
                    e.insert(Tile { tmp, w: BufWriter::with_capacity(64 << 10, f), bytes: 0, count: 0 })
                }
            };
            t.w.write_all(&pos.lat.to_le_bytes())?;
            t.w.write_all(&pos.lon.to_le_bytes())?;
            t.w.write_all(&(label.len() as u32).to_le_bytes())?;
            t.w.write_all(label.as_bytes())?;
            t.bytes += 12 + label.len() as u64;
            t.count += 1;
        }
        Ok(())
    }

    pub fn mark(&self) -> Mark { Mark { added: self.added, tiles: self.tiles.iter().map(|(&k, t)| (k, t.bytes, t.count)).collect() } }

    pub fn rollback(&mut self, m: &Mark) -> Result<()> {
        self.added = m.added;
        let keep: BTreeMap<_, _> = m.tiles.iter().map(|&(k, b, c)| (k, (b, c))).collect();
        self.tiles.retain(|k, _| keep.contains_key(k));
        for (k, t) in &mut self.tiles {
            let (bytes, count) = keep[k];
            t.w.flush()?;
            t.w.get_mut().set_len(bytes)?;
            t.w.get_mut().seek(std::io::SeekFrom::Start(bytes))?;
            (t.bytes, t.count) = (bytes, count);
        }
        Ok(())
    }

    pub fn take(&mut self, key: (i32, i32)) -> Result<Vec<Address>> {
        let Some(Tile { tmp, w, count, .. }) = self.tiles.remove(&key) else { return Ok(Vec::new()) };
        drop(w.into_inner().map_err(|e| e.into_error())?);
        let mut r = BufReader::with_capacity(1 << 20, File::open(tmp.path()).with_context(|| format!("open {}", tmp.path().display()))?);
        let (mut out, mut head) = (Vec::with_capacity(count), [0u8; 12]);
        for _ in 0..count {
            r.read_exact(&mut head)?;
            let pos = LatLon { lat: i32::from_le_bytes(head[0..4].try_into().unwrap()), lon: i32::from_le_bytes(head[4..8].try_into().unwrap()) };
            let mut label = vec![0u8; u32::from_le_bytes(head[8..12].try_into().unwrap()) as usize];
            r.read_exact(&mut label)?;
            out.push(Address { pos, label: String::from_utf8(label).context("a register label that is not UTF-8")? });
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn addresses_come_back_by_tile_in_order_and_a_rollback_drops_the_rest() {
        let mut t = RegisterTiles::new(TileSpec { size: Some((10_000_000, 10_000_000)), pad: (100_000, 100_000) }, &[(8, 47), (8, 48)]);
        let p = LatLon::from_deg;
        t.add(p(47.5, 8.5), "Hauptstrasse 1").unwrap();
        t.add(p(47.995, 8.5), "Grenzweg 2").unwrap();
        t.add(p(47.5, 9.5), "Anderswo 3").unwrap();
        let m = t.mark();
        t.add(p(47.6, 8.6), "Später 4").unwrap();
        t.add(p(48.5, 8.5), "Später 5").unwrap();
        assert_eq!(t.len(), 5);
        t.rollback(&m).unwrap();
        assert_eq!(t.len(), 3);
        t.add(p(47.7, 8.7), "Danach 6").unwrap();
        let labels = |v: Vec<Address>| v.into_iter().map(|a| a.label).collect::<Vec<_>>();
        assert_eq!(labels(t.take((8, 47)).unwrap()), ["Hauptstrasse 1", "Grenzweg 2", "Danach 6"]);
        assert_eq!(labels(t.take((8, 48)).unwrap()), ["Grenzweg 2"]);
        assert!(t.take((9, 47)).unwrap().is_empty() && t.take((8, 47)).unwrap().is_empty());
        assert!(RegisterTiles::new(TileSpec { size: None, pad: (0, 0) }, &[(0, 0)]).is_empty());
    }
}
