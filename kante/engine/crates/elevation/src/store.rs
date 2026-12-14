//! The heights the walks read, kept: of the terrain model's 2.4 billion pixels (10 GB) the slopes of Switzerland's
//! walks read some 86 million, so those are kept (exactly, as the model has them: `raw/dem/terrain.bin`, some 400 MB)
//! and the model itself is not needed. A new map reads a few pixels more: [`make`] reads the tiles they are in from
//! the model (a file, or over HTTP in ranges) and keeps exactly the pixels the new map reads.
//!
//! Heights read from a [`Store`] are those read from the model ([`Grid::height`] for both): the slopes are the same.

use crate::dem::{wgs84_to_lv95, Dem, Grid, Terrain};
use kante_core::LatLon;
use anyhow::Result;
use kante_core::flat::Arr;
use kante_core::WalkGraph;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::sync::Mutex;

pub const TERRAIN_SCHEMA: &str = "terrain-v1";

/// Pixels are kept in blocks of `B` × `B`.
const B: u32 = 8;

/// Heights of some pixels of a terrain model.
#[derive(Default, Serialize, Deserialize)]
pub struct Store {
    /// The model's [`Dem::identity`].
    pub source: String,
    pub grid: Grid,
    /// Blocks with pixels kept (`row / B * blocks across + col / B`), ascending; per block which of its pixels are
    /// kept (bit `row % B * B + col % B`) and where the first one's value is in `values`.
    blocks: Arr<u32>,
    masks: Arr<u64>,
    first: Arr<u32>,
    values: Arr<f32>,
}

/// A pixel as one number, in the order of the store: its block, then its bit.
#[inline]
pub(crate) fn key(g: &Grid, col: u32, row: u32) -> u64 {
    let across = g.width.div_ceil(B) as u64;
    ((row / B) as u64 * across + (col / B) as u64) << 6 | ((row % B) * B + col % B) as u64
}

#[inline]
fn unkey(g: &Grid, k: u64) -> (u32, u32) {
    let across = g.width.div_ceil(B) as u64;
    let (b, bit) = (k >> 6, (k & 63) as u32);
    (((b % across) as u32) * B + bit % B, ((b / across) as u32) * B + bit / B)
}

impl Store {
    /// Pixels kept.
    pub fn len(&self) -> usize {
        self.values.len()
    }

    pub fn is_empty(&self) -> bool {
        self.values.is_empty()
    }

    #[inline]
    fn get_key(&self, k: u64) -> Option<f32> {
        let i = self.blocks.binary_search(&((k >> 6) as u32)).ok()?;
        let (m, bit) = (self.masks[i], k & 63);
        (m >> bit & 1 == 1).then(|| self.values[self.first[i] as usize + (m & ((1u64 << bit) - 1)).count_ones() as usize])
    }

    /// The value of pixel (column, row), when kept.
    #[inline]
    pub fn get(&self, col: u32, row: u32) -> Option<f32> {
        self.get_key(key(&self.grid, col, row))
    }

    /// The store's file written from its parts ([`crate::bands::Parts`]), as [`kante_core::io::save`] writes it.
    pub(crate) fn save_parts(path: &std::path::Path, source: &str, grid: Grid, parts: crate::bands::Parts) -> Result<()> {
        #[derive(Serialize)]
        struct Head<'a> {
            source: &'a str,
            grid: Grid,
            blocks: (u64, u64),
            masks: (u64, u64),
            first: (u64, u64),
            values: (u64, u64),
        }
        parts.save(path, TERRAIN_SCHEMA, |at| Head { source, grid, blocks: at[0], masks: at[1], first: at[2], values: at[3] })
    }

    /// From pixels as [`key`]s, ascending, and their values.
    pub(crate) fn from_keys(source: String, grid: Grid, keys: impl Iterator<Item = (u64, f32)>) -> Store {
        let mut s = Store { source, grid, ..Default::default() };
        for (k, v) in keys {
            let b = (k >> 6) as u32;
            if s.blocks.last() != Some(&b) {
                s.blocks.push(b);
                s.masks.push(0);
                s.first.push(s.values.len() as u32);
            }
            *s.masks.last_mut().expect("pushed") |= 1 << (k & 63);
            s.values.push(v);
        }
        s
    }
}

impl Terrain for Store {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        pts.par_iter().map(|p| self.grid.height(wgs84_to_lv95(p),|c, r| self.get(c, r).unwrap_or(f32::NAN))).collect()
    }

    /// Lets the pages of its file read so far go ([`kante_core::flat::Mapping::release`]).
    fn release(&self) {
        self.values.release();
    }
}

/// Collects the pixels the heights asked for read (those of them in `within`).
pub(crate) struct Collect<'a> {
    pub grid: &'a Grid,
    pub keys: Mutex<Vec<u64>>,
    pub within: std::ops::Range<u64>,
}

impl Terrain for Collect<'_> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let g = self.grid;
        let mut k: Vec<u64> = pts
            .par_iter()
            .filter_map(|p| g.pixels_at(wgs84_to_lv95(p)))
            .flat_map_iter(|px| px.map(|(c, r)| key(g, c, r)))
            .filter(|k| self.within.contains(k))
            .collect();
        k.par_sort_unstable();
        k.dedup();
        self.keys.lock().unwrap_or_else(|e| e.into_inner()).extend(k);
        vec![f32::NAN; pts.len()]
    }
}

/// The pixels of a model laid out as `grid` that the slopes of `g`'s edges read ([`crate::build`]), as keys.
pub fn needed(g: &WalkGraph, grid: &Grid) -> Vec<u64> {
    let c = Collect { grid, keys: Mutex::new(Vec::new()), within: 0..u64::MAX };
    crate::build(g, &c);
    let mut k = c.keys.into_inner().unwrap_or_else(|e| e.into_inner());
    k.par_sort_unstable();
    k.dedup();
    k
}

/// What [`make`] made.
pub struct Made {
    pub store: Store,
    /// Pixels taken from the store there was, and read from the model's tiles (how many tiles).
    pub kept: usize,
    pub read: usize,
    pub tiles: usize,
    /// Pixels needed that are not in the store (the model could not be read there, or there was none to read).
    pub missing: usize,
    /// Whether it differs from the store there was (else that one serves as well).
    pub changed: bool,
}

/// Tiles read at once (some 250 kB each, decoded).
const TILES_AT_ONCE: usize = 512;

/// A store of exactly the pixels `keys` (from [`needed`]): their values from `old` when it is of the same model as
/// `dem` (or there is no `dem`), the others read from `dem`.
pub fn make(keys: &[u64], old: Option<&Store>, dem: Option<&Dem>) -> Result<Made> {
    let f = fill(keys, old, dem)?;
    let old = usable(old, dem);
    let changed = f.read > 0 || old.is_none_or(|o| o.len() != f.kept);
    let store = Store::from_keys(f.source.clone(), f.grid, f.pairs(keys));
    Ok(Made { store, kept: f.kept, read: f.read, tiles: f.tiles, missing: f.missing, changed })
}

/// The store kept, when it is of the model `dem` (or there is none).
pub(crate) fn usable<'a>(old: Option<&'a Store>, dem: Option<&Dem>) -> Option<&'a Store> {
    old.filter(|o| dem.is_none_or(|d| o.source == d.identity() && o.grid == d.grid))
}

/// The heights of pixels `keys` (ascending), as [`make`] finds them.
pub(crate) struct Filled {
    pub source: String,
    pub grid: Grid,
    pub values: Vec<f32>,
    pub have: Vec<bool>,
    pub kept: usize,
    pub read: usize,
    pub tiles: usize,
    pub missing: usize,
}

impl Filled {
    /// The pixels found, with their heights.
    pub fn pairs<'a>(&'a self, keys: &'a [u64]) -> impl Iterator<Item = (u64, f32)> + 'a {
        keys.iter().zip(self.values.iter().zip(&self.have)).filter(|(_, (_, h))| **h).map(|(&k, (&v, _))| (k, v))
    }
}

/// The heights of pixels `keys` (ascending): from `old` when it is of the same model as `dem` (or there is no `dem`),
/// the others read from `dem`.
pub(crate) fn fill(keys: &[u64], old: Option<&Store>, dem: Option<&Dem>) -> Result<Filled> {
    let old = usable(old, dem);
    let Some(grid) = dem.map(|d| d.grid).or(old.map(|o| o.grid)) else {
        anyhow::bail!("no terrain model, and no heights kept from one");
    };
    let source = dem.map(|d| d.identity()).or(old.map(|o| o.source.clone())).unwrap_or_default();
    let mut values: Vec<f32> = vec![f32::NAN; keys.len()];
    let mut have: Vec<bool> = vec![false; keys.len()];
    if let Some(o) = old {
        values.par_iter_mut().zip(have.par_iter_mut()).zip(keys.par_iter()).for_each(|((v, h), &k)| {
            if let Some(x) = o.get_key(k) {
                *v = x;
                *h = true;
            }
        });
    }
    let kept = have.iter().filter(|h| **h).count();
    // the others by tile
    let mut by_tile: Vec<(u32, u32)> = (0..keys.len() as u32)
        .into_par_iter()
        .filter(|&i| !have[i as usize])
        .map(|i| {
            let (c, r) = unkey(&grid, keys[i as usize]);
            (grid.tile_of(c, r), i)
        })
        .collect();
    by_tile.par_sort_unstable();
    let mut tiles: Vec<u32> = by_tile.iter().map(|t| t.0).collect();
    tiles.dedup();
    let mut read = 0;
    if let Some(d) = dem {
        let mut at = 0;
        for batch in tiles.chunks(TILES_AT_ONCE) {
            for (t, tile) in d.read_tiles(batch) {
                let end = at + by_tile[at..].partition_point(|x| x.0 == t);
                if let Some(tile) = tile {
                    for &(_, i) in &by_tile[at..end] {
                        let (c, r) = unkey(&grid, keys[i as usize]);
                        if let Some(&v) = tile.v.get(((r % grid.tile_h) * tile.w + c % grid.tile_w) as usize) {
                            values[i as usize] = v;
                            have[i as usize] = true;
                            read += 1;
                        }
                    }
                }
                at = end;
            }
        }
    }
    let missing = keys.len() - kept - read;
    Ok(Filled { source, grid, values, have, kept, read, tiles: tiles.len(), missing })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_what_it_is_given() {
        let grid = Grid { e0: 2_600_000.0, n0: 1_200_000.0, px: 10.0, width: 100, height: 50, tile_w: 16, tile_h: 16 };
        let px = [(0, 0), (7, 0), (8, 0), (0, 7), (99, 49), (63, 20), (64, 20)];
        let mut keys: Vec<(u64, f32)> = px.iter().map(|&(c, r)| (key(&grid, c, r), c as f32 * 1000.0 + r as f32)).collect();
        keys.sort_by_key(|k| k.0);
        let s = Store::from_keys("m".into(), grid, keys.iter().copied());
        assert_eq!(s.len(), px.len());
        for &(c, r) in &px {
            assert_eq!(unkey(&grid, key(&grid, c, r)), (c, r));
            assert_eq!(s.get(c, r), Some(c as f32 * 1000.0 + r as f32), "{c} {r}");
        }
        assert_eq!(s.get(1, 0), None);
        assert_eq!(s.get(9, 49), None);
        // a height between kept pixels is the model's
        let full = |c: u32, r: u32| c as f32 * 1000.0 + r as f32;
        let q = kante_core::swiss::lv95_to_wgs84(2_600_000.0 + 10.0 * 7.6, 1_200_000.0 - 10.0 * 0.4);
        let p = wgs84_to_lv95(&q);
        let want = grid.height(p, full);
        let s2 = Store::from_keys("m".into(), grid, {
            let mut k: Vec<(u64, f32)> = grid.pixels_at(p).unwrap().iter().map(|&(c, r)| (key(&grid, c, r), full(c, r))).collect();
            k.sort_by_key(|k| k.0);
            k.dedup();
            k
        }
        .into_iter());
        assert_eq!(s2.heights(&[q])[0].to_bits(), want.to_bits());
    }
}
