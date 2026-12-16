//! Address register points partitioned into door-build tiles ([`kante_osm::buildings::TileSpec`]) on disk so
//! the doors step holds one tile at a time instead of ~25M addresses (~1.5 GB). Preserves insertion order per tile.
//! Record format (LE): `lat: i32, lon: i32` (1e-7°), `len: u32`, UTF-8 label bytes.

use crate::register::Address;
use anyhow::{Context, Result};
use kante_core::geo::BBox;
use kante_core::LatLon;
use kante_osm::buildings::TileSpec;
use kante_osm::pbf::TempFile;
use rustc_hash::FxHashSet;
use std::collections::BTreeMap;
use std::fs::File;
use std::io::{BufReader, BufWriter, Read, Seek, Write};

struct Tile { tmp: TempFile, w: BufWriter<File>, bytes: u64, count: usize }

pub struct RegisterTiles { spec: TileSpec, keys: FxHashSet<(i32, i32)>, tiles: BTreeMap<(i32, i32), Tile>, added: usize, touched: Vec<(i32, i32)> }

/// Snapshot for [`RegisterTiles::rollback`].
pub struct Mark { added: usize, tiles: Vec<((i32, i32), u64, usize)> }

impl RegisterTiles {
    /// Tiles `keys` (the buildings' tiles) of `spec`; addresses outside all keys are ignored.
    pub fn new(spec: TileSpec, keys: &[(i32, i32)]) -> RegisterTiles {
        RegisterTiles { spec, keys: keys.iter().copied().collect(), tiles: BTreeMap::new(), added: 0, touched: Vec::new() }
    }
    /// Addresses added (each once, however many tiles hold it).
    pub fn len(&self) -> usize { self.added }
    pub fn is_empty(&self) -> bool { self.added == 0 }

    pub fn add(&mut self, pos: LatLon, label: &str) -> Result<()> {
        self.added += 1;
        self.spec.touched_by(&BBox { min: pos, max: pos }, &mut self.touched);
        for &k in &self.touched {
            if !self.keys.contains(&k) { continue; }
            let t = match self.tiles.entry(k) {
                std::collections::btree_map::Entry::Occupied(e) => e.into_mut(),
                std::collections::btree_map::Entry::Vacant(e) => {
                    let (tmp, f) = TempFile::new(&format!("register_{}_{}", k.0, k.1))?;
                    e.insert(Tile { tmp, w: BufWriter::with_capacity(64 << 10, f), bytes: 0, count: 0 })
                }
            };
            let ([a0, a1, a2, a3], [b0, b1, b2, b3], [l0, l1, l2, l3]) = (pos.lat.to_le_bytes(), pos.lon.to_le_bytes(), (label.len() as u32).to_le_bytes());
            t.w.write_all(&[a0, a1, a2, a3, b0, b1, b2, b3, l0, l1, l2, l3])?;
            t.w.write_all(label.as_bytes())?;
            (t.bytes, t.count) = (t.bytes + 12 + label.len() as u64, t.count + 1);
        }
        Ok(())
    }

    pub fn mark(&self) -> Mark { Mark { added: self.added, tiles: self.tiles.iter().map(|(k, t)| (*k, t.bytes, t.count)).collect() } }

    /// Drops what was added after `m` (when a register fails mid-read).
    pub fn rollback(&mut self, m: &Mark) -> Result<()> {
        self.added = m.added;
        let keep: BTreeMap<(i32, i32), (u64, usize)> = m.tiles.iter().map(|(k, b, c)| (*k, (*b, *c))).collect();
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

    /// Tile `key`'s addresses in insertion order; removes its temp file.
    pub fn take(&mut self, key: (i32, i32)) -> Result<Vec<Address>> {
        let Some(Tile { tmp, w, count, .. }) = self.tiles.remove(&key) else { return Ok(Vec::new()) };
        drop(w.into_inner().map_err(|e| e.into_error())?);
        let mut r = BufReader::with_capacity(1 << 20, File::open(tmp.path()).with_context(|| format!("open {}", tmp.path().display()))?);
        let (mut out, mut h) = (Vec::with_capacity(count), [0u8; 12]);
        for _ in 0..count {
            r.read_exact(&mut h)?;
            let mut label = vec![0u8; u32::from_le_bytes(h[8..12].try_into().unwrap()) as usize];
            r.read_exact(&mut label)?;
            out.push(Address { pos: LatLon { lat: i32::from_le_bytes(h[0..4].try_into().unwrap()), lon: i32::from_le_bytes(h[4..8].try_into().unwrap()) }, label: String::from_utf8(label).context("a register label that is not UTF-8")? });
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_come_back_by_tile_in_order_and_a_rollback_drops_the_rest() {
        // 1° × 1° tiles with 0.01° pad: (47.5, 8.5) in (8,47), (47.995, 8.5) in (8,47)&(8,48), (9,47) excluded
        let mut t = RegisterTiles::new(TileSpec { size: Some((10_000_000, 10_000_000)), pad: (100_000, 100_000) }, &[(8, 47), (8, 48)]);
        for (lat, lon, l) in [(47.5, 8.5, "Hauptstrasse 1"), (47.995, 8.5, "Grenzweg 2"), (47.5, 9.5, "Anderswo 3")] { t.add(LatLon::from_deg(lat, lon), l).unwrap(); }
        let m = t.mark();
        for (lat, lon, l) in [(47.6, 8.6, "Später 4"), (48.5, 8.5, "Später 5")] { t.add(LatLon::from_deg(lat, lon), l).unwrap(); }
        assert_eq!(t.len(), 5);
        t.rollback(&m).unwrap();
        assert_eq!(t.len(), 3);
        t.add(LatLon::from_deg(47.7, 8.7), "Danach 6").unwrap();
        let labels = |v: Vec<Address>| v.into_iter().map(|a| a.label).collect::<Vec<_>>();
        assert_eq!(labels(t.take((8, 47)).unwrap()), ["Hauptstrasse 1", "Grenzweg 2", "Danach 6"]);
        assert_eq!(labels(t.take((8, 48)).unwrap()), ["Grenzweg 2"]);
        assert!(t.take((9, 47)).unwrap().is_empty() && t.take((8, 47)).unwrap().is_empty());
        assert!(RegisterTiles::new(TileSpec { size: None, pad: (0, 0) }, &[(0, 0)]).is_empty());
    }
}
