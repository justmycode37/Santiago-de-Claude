//! The heights the walks read, kept: of the terrain model's 2.4 billion pixels (10 GB) the slopes of Switzerland's
//! walks read some 86 million, so those are kept (exactly, as the model has them: `raw/dem/terrain.bin`, some 400 MB)
//! and the model itself is not needed. A new map reads a few pixels more: [`make`] reads the tiles they are in from
//! the model (a file, or over HTTP in ranges) and keeps exactly the pixels the new map reads.
//!
//! Heights read from a [`Store`] are those read from the model ([`Grid::height`] for both): the slopes are the same.

use crate::bands::{block_key, fill_keys, Filled};
use crate::dem::{wgs84_to_lv95, Dem, Grid, Terrain};
use anyhow::Result;
use kante_core::flat::{Arr, Flat};
use kante_core::{LatLon, WalkGraph};
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::sync::Mutex;

pub const TERRAIN_SCHEMA: &str = "terrain-v1";

/// Pixels are kept in blocks of `B` × `B`.
const B: u32 = 8;

/// Block index type stored in [`BlockStore::blocks`] (`u32` for LV95, `u64` for web-mercator).
pub trait BlockId: Flat + Ord {
    fn from_block(b: u64) -> Self;
}
impl BlockId for u32 {
    #[inline] fn from_block(b: u64) -> Self { b as u32 }
}
impl BlockId for u64 {
    #[inline] fn from_block(b: u64) -> Self { b }
}

/// How pixel heights in metres are encoded in [`BlockStore::values`].
pub trait StoredHeight: Flat {
    fn encode(v: f32) -> Self;
    fn decode(self) -> f32;
}
impl StoredHeight for f32 {
    #[inline] fn encode(v: f32) -> Self { v }
    #[inline] fn decode(self) -> f32 { self }
}
/// Half-metres (0.5 m resolution, covering `-16,383.5 m..=+16,383.5 m`, lossless on 0.5 m DEMs; `i16::MIN` = NaN).
impl StoredHeight for i16 {
    #[inline]
    fn encode(v: f32) -> Self {
        if !v.is_finite() { i16::MIN } else { (v * 2.0).round().clamp((i16::MIN + 1) as f32, i16::MAX as f32) as i16 }
    }
    #[inline]
    fn decode(self) -> f32 {
        if self == i16::MIN { f32::NAN } else { self as f32 * 0.5 }
    }
}

/// Pixel grid stored in a [`BlockStore`].
pub trait HeightGrid: Copy + Sync {
    fn pixel_key(&self, col: u32, row: u32) -> u64;
    fn height_at(&self, p: &LatLon, value: impl Fn(u32, u32) -> f32) -> f32;
}
impl HeightGrid for Grid {
    #[inline] fn pixel_key(&self, col: u32, row: u32) -> u64 { key(self, col, row) }
    #[inline] fn height_at(&self, p: &LatLon, value: impl Fn(u32, u32) -> f32) -> f32 { self.height(wgs84_to_lv95(p), value) }
}

/// Heights of some pixels of a terrain model, packed in sparse 8 × 8 blocks.
#[derive(Default, Serialize, Deserialize)]
#[serde(bound(
    serialize = "G: Serialize, B: Serialize, V: Serialize",
    deserialize = "G: serde::de::DeserializeOwned, B: serde::de::DeserializeOwned, V: serde::de::DeserializeOwned"
))]
pub struct BlockStore<G, B: Flat, V: Flat> {
    /// The model's identity (`Dem::identity` or `Tiles::identity`).
    pub source: String,
    pub grid: G,
    /// Blocks with pixels kept (`row / B * blocks across + col / B`), ascending; per block which of its pixels are
    /// kept (bit `row % B * B + col % B`) and where the first one's value is in `values`.
    blocks: Arr<B>,
    masks: Arr<u64>,
    first: Arr<u32>,
    values: Arr<V>,
}

/// Heights of some pixels of the Swiss LV95 terrain model (exact `f32` metres).
pub type Store = BlockStore<Grid, u32, f32>;

/// A pixel as one number, in the order of the store: its block, then its bit.
#[inline]
pub(crate) fn key(g: &Grid, col: u32, row: u32) -> u64 {
    block_key(g.width.div_ceil(B) as u64, col, row)
}

impl<G, B: BlockId, V: StoredHeight> BlockStore<G, B, V> {
    /// Pixels kept.
    pub fn len(&self) -> usize {
        self.values.len()
    }

    pub fn is_empty(&self) -> bool {
        self.values.is_empty()
    }

    #[inline]
    pub(crate) fn get_key(&self, k: u64) -> Option<f32> {
        let i = self.blocks.binary_search(&B::from_block(k >> 6)).ok()?;
        let (m, bit) = (self.masks[i], k & 63);
        (m >> bit & 1 == 1).then(|| self.values[self.first[i] as usize + (m & ((1u64 << bit) - 1)).count_ones() as usize].decode())
    }

    /// The value of pixel (column, row), when kept.
    #[inline]
    pub fn get(&self, col: u32, row: u32) -> Option<f32>
    where
        G: HeightGrid,
    {
        self.get_key(self.grid.pixel_key(col, row))
    }

    /// From pixels as ascending keys and their heights in metres.
    pub(crate) fn from_keys(source: String, grid: G, keys: impl Iterator<Item = (u64, f32)>) -> Self {
        let mut s = BlockStore { source, grid, blocks: Arr::new(), masks: Arr::new(), first: Arr::new(), values: Arr::new() };
        for (k, v) in keys {
            let b = B::from_block(k >> 6);
            if s.blocks.last() != Some(&b) {
                s.blocks.push(b);
                s.masks.push(0);
                s.first.push(s.values.len() as u32);
            }
            *s.masks.last_mut().expect("pushed") |= 1 << (k & 63);
            s.values.push(V::encode(v));
        }
        s
    }

    /// The store kept, when it is of the model `(source, grid)` (or none is given).
    pub(crate) fn usable<'a>(old: Option<&'a Self>, model: Option<(&str, &G)>) -> Option<&'a Self>
    where
        G: PartialEq,
    {
        old.filter(|o| model.is_none_or(|(id, g)| o.source == id && &o.grid == g))
    }
}

impl<G: HeightGrid, B: BlockId, V: StoredHeight> Terrain for BlockStore<G, B, V> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        pts.par_iter().map(|p| self.grid.height_at(p, |c, r| self.get(c, r).unwrap_or(f32::NAN))).collect()
    }

    /// Lets the pages of its file read so far go ([`kante_core::flat::Mapping::release`]).
    fn release(&self) {
        self.values.release();
    }
}

/// The pixels of a model laid out as `grid` that the slopes of `g`'s edges read ([`crate::build`]), as keys.
pub fn needed(g: &WalkGraph, grid: &Grid) -> Vec<u64> {
    let c = crate::bands::Collect { keys: Mutex::new(Vec::new()), within: 0..u64::MAX, map: |p: &LatLon| grid.pixels_at(wgs84_to_lv95(p)).map(|px| px.map(|(c, r)| key(grid, c, r))) };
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
    let (source, grid, f) = fill(keys, old, dem)?;
    let changed = f.read > 0 || usable(old, dem).is_none_or(|o| o.len() != f.kept);
    let store = Store::from_keys(source, grid, f.pairs(keys));
    Ok(Made { store, kept: f.kept, read: f.read, tiles: f.tiles, missing: f.missing, changed })
}

/// The store kept, when it is of the model `dem` (or there is none).
pub(crate) fn usable<'a>(old: Option<&'a Store>, dem: Option<&Dem>) -> Option<&'a Store> {
    let id = dem.map(|d| (d.identity(), d.grid));
    BlockStore::usable(old, id.as_ref().map(|(s, g)| (s.as_str(), g)))
}

/// The heights of pixels `keys` (ascending): from `old` when it is of the same model as `dem` (or there is no `dem`),
/// the others read from `dem`.
pub(crate) fn fill(keys: &[u64], old: Option<&Store>, dem: Option<&Dem>) -> Result<(String, Grid, Filled)> {
    let old = usable(old, dem);
    let Some(grid) = dem.map(|d| d.grid).or(old.map(|o| o.grid)) else {
        anyhow::bail!("no terrain model, and no heights kept from one");
    };
    let source = dem.map(|d| d.identity()).or(old.map(|o| o.source.clone())).unwrap_or_default();
    let f = fill_keys(
        keys,
        grid.width.div_ceil(B) as u64,
        old.map(|o| move |k| o.get_key(k)),
        |c, r| grid.tile_of(c, r),
        TILES_AT_ONCE,
        dem.map(|d| move |batch: &[u32]| d.read_tiles(batch)),
        |tile, c, r| tile.v.get(((r % grid.tile_h) * tile.w + c % grid.tile_w) as usize).copied(),
    );
    Ok((source, grid, f))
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
            assert_eq!(crate::bands::block_unkey(grid.width.div_ceil(B) as u64, key(&grid, c, r)), (c, r));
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
