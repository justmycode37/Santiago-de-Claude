//! The heights the walks read, kept, made a band of the model's rows at a time ([`crate::step`]), so that what the
//! elevation step holds does not grow with the map: a kept store's pixels are in the order of their blocks of 8 × 8,
//! row of blocks after row of blocks ([`crate::store`], [`crate::mercator`]), so a band of rows is a run of the store.
//! Per band, the pixels the heights of the nodes and of the edges on the ground in it read are found ([`Bands::keys`]),
//! their heights taken from the store kept or the model's tiles (the bands are whole rows of tiles: each tile is read
//! once), and written on to the store's arrays ([`Parts`]); the store's file is the one made whole, byte for byte.

use crate::dem::Terrain;
use crate::layers::Area;
use anyhow::{bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::{io, LatLon, WalkGraph};
use rayon::prelude::*;
use serde::Serialize;
use std::fs::File;
use std::io::{BufWriter, Write};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// Metres a band is high, about.
const BAND_M: f64 = 5_000.0;
/// Items placed at once.
const ITEMS_AT_ONCE: usize = 1 << 20;
/// Edges whose points are asked at once.
const EDGES_AT_ONCE: usize = 1 << 18;

/// Pixel `(col, row)` packed as `(block_index << 6) | bit_in_8x8_block`.
#[inline]
pub(crate) fn block_key(across: u64, col: u32, row: u32) -> u64 {
    ((row / 8) as u64 * across + (col / 8) as u64) << 6 | ((row % 8) * 8 + col % 8) as u64
}

/// Inverse of [`block_key`].
#[inline]
pub(crate) fn block_unkey(across: u64, k: u64) -> (u32, u32) {
    let b = k >> 6;
    let bit = (k & 63) as u32;
    (((b % across) as u32) * 8 + bit % 8, ((b / across) as u32) * 8 + bit / 8)
}

/// Collects the pixels the heights asked for read (those of them in `within`).
pub(crate) struct Collect<F> {
    pub keys: Mutex<Vec<u64>>,
    pub within: Range<u64>,
    pub map: F,
}

impl<F: Fn(&LatLon) -> Option<[u64; 4]> + Sync> Terrain for Collect<F> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let mut k: Vec<u64> = pts
            .par_iter()
            .filter_map(&self.map)
            .flatten_iter()
            .filter(|k| self.within.contains(k))
            .collect();
        k.par_sort_unstable();
        k.dedup();
        self.keys.lock().unwrap_or_else(|e| e.into_inner()).extend(k);
        vec![f32::NAN; pts.len()]
    }
}

/// Heights resolved for an ascending slice of pixel keys.
pub(crate) struct Filled {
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
        keys.iter()
            .zip(self.values.iter().zip(&self.have))
            .filter(|(_, (_, h))| **h)
            .map(|(&k, (&v, _))| (k, v))
    }
}

/// Resolve ascending pixel `keys` from an optional previous store (`old_get`) and optional tile reader (`read_batch`).
/// Monomorphised over its callbacks so per-pixel lookups and tile decoding pay no dynamic dispatch.
#[allow(clippy::too_many_arguments)]
pub(crate) fn fill_keys<T, Tile, OldGet, TileOf, ReadBatch, Pixel>(
    keys: &[u64],
    across: u64,
    old_get: Option<OldGet>,
    tile_of: TileOf,
    batch_size: usize,
    read_batch: Option<ReadBatch>,
    pixel: Pixel,
) -> Filled
where
    T: Ord + Copy + Send + Sync,
    OldGet: Fn(u64) -> Option<f32> + Sync,
    TileOf: Fn(u32, u32) -> T + Sync,
    ReadBatch: Fn(&[T]) -> Vec<(T, Option<Tile>)>,
    Pixel: Fn(&Tile, u32, u32) -> Option<f32>,
{
    let mut values = vec![f32::NAN; keys.len()];
    let mut have = vec![false; keys.len()];
    if let Some(get) = old_get {
        values.par_iter_mut().zip(have.par_iter_mut()).zip(keys.par_iter()).for_each(|((v, h), &k)| {
            if let Some(x) = get(k) {
                *v = x;
                *h = true;
            }
        });
    }
    let kept = have.iter().filter(|h| **h).count();
    // the others by tile
    let mut by_tile: Vec<(T, u32)> = (0..keys.len() as u32)
        .into_par_iter()
        .filter(|&i| !have[i as usize])
        .map(|i| {
            let (c, r) = block_unkey(across, keys[i as usize]);
            (tile_of(c, r), i)
        })
        .collect();
    by_tile.par_sort_unstable();
    let mut need: Vec<T> = by_tile.iter().map(|x| x.0).collect();
    need.dedup();
    let mut read = 0;
    if let Some(read_batch) = read_batch {
        let mut at = 0;
        for batch in need.chunks(batch_size) {
            for (t, tile) in read_batch(batch) {
                let end = at + by_tile[at..].partition_point(|x| x.0 == t);
                if let Some(tile) = tile {
                    for &(_, i) in &by_tile[at..end] {
                        let (c, r) = block_unkey(across, keys[i as usize]);
                        if let Some(v) = pixel(&tile, c, r) {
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
    Filled { values, have, kept, read, tiles: need.len(), missing }
}

/// A model's grid of pixels, its rows cut into bands.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Rows {
    /// Pixels the grid is wide and high.
    pub cols: u32,
    pub rows: u32,
    /// Rows a band is high: a multiple of 8 (a block's) and of the rows of the model's tiles.
    pub band: u32,
    /// Blocks a row of blocks has: the first key of block row `r` is `r × across << 6`.
    pub across: u64,
}

impl Rows {
    /// Bands of whole rows of tiles `tile_rows` high, some [`BAND_M`] high at `px_m` metres a pixel.
    pub fn new(cols: u32, rows: u32, across: u64, tile_rows: u32, px_m: f64) -> Rows {
        fn gcd(a: u32, b: u32) -> u32 {
            if b == 0 { a } else { gcd(b, a % b) }
        }
        let tile_rows = tile_rows.max(1);
        let unit = 8 / gcd(8, tile_rows) * tile_rows;
        let k = ((BAND_M / (px_m.max(1e-3) * unit as f64)).round() as u32).max(1);
        Rows { cols, rows, band: unit.saturating_mul(k), across }
    }

    pub fn bands(&self) -> u32 {
        self.rows.div_ceil(self.band)
    }

    /// The keys of band `b`.
    pub fn keys(&self, b: u32) -> Range<u64> {
        let first = |b: u32| ((b as u64 * self.band as u64 / 8) * self.across) << 6;
        let end = if b + 1 >= self.bands() { u64::MAX } else { first(b + 1) };
        first(b)..end
    }

    /// The bands the pixels read around the points from pixel position `lo` to `hi` (pixel-centre units, the corners
    /// of their box) may be in; none when they are all outside the grid.
    fn bands_of(&self, lo: (f64, f64), hi: (f64, f64)) -> Option<(u32, u32)> {
        // (a row more on either side: a point's pixels are its row and the next, clamped at the grid's edge; and a
        // straight line in degrees bends a little in the model's projection)
        if !(hi.0 >= -3.0 && hi.1 >= -3.0 && lo.0 <= self.cols as f64 + 2.0 && lo.1 <= self.rows as f64 + 2.0) {
            return None;
        }
        let last = self.rows as u64 - 1;
        let r0 = ((lo.1.floor() - 1.0).max(0.0) as u64).min(last);
        let r1 = ((hi.1.floor() + 2.0).max(0.0) as u64).min(last);
        Some(((r0 / self.band as u64) as u32, (r1 / self.band as u64) as u32))
    }
}

/// The nodes and the edges on the ground of a graph by the bands whose pixels their heights may read.
pub(crate) struct Bands {
    pub rows: Rows,
    /// Band `b`'s are `nodes[node_at[b]..node_at[b + 1]]`, ascending; the same for the edges.
    node_at: Vec<usize>,
    nodes: Vec<u32>,
    edge_at: Vec<usize>,
    edges: Vec<u32>,
}

impl Bands {
    /// `pos`: a point's pixel position in the grid (pixel-centre units); only the points in `area` are asked of the
    /// model (none of an edge wholly outside it); `release` lets the pages of the graph read go.
    pub fn new(
        g: &WalkGraph,
        rows: Rows,
        pos: impl Fn(&LatLon) -> (f64, f64) + Sync,
        area: &Area,
        release: impl Fn(),
    ) -> Bands {
        let (node_at, nodes) = lists(
            g.nodes.len(),
            rows.bands(),
            |v| {
                let p = &g.nodes[v];
                area.contains(p).then(|| pos(p)).and_then(|p| rows.bands_of(p, p))
            },
            &release,
        );
        let (edge_at, edges) = lists(
            g.edges.len(),
            rows.bands(),
            |e| {
                if !crate::on_ground(&g.edges[e]) {
                    return None;
                }
                // (its points are between those of its geometry, in degrees)
                let mut bb = BBox::empty();
                let mut lo = (f64::INFINITY, f64::INFINITY);
                let mut hi = (f64::NEG_INFINITY, f64::NEG_INFINITY);
                for p in g.edge_geom(e as u32) {
                    bb.extend(p);
                    let (x, y) = pos(p);
                    lo = (lo.0.min(x), lo.1.min(y));
                    hi = (hi.0.max(x), hi.1.max(y));
                }
                area.may_hold(&bb).then(|| rows.bands_of(lo, hi)).flatten()
            },
            &release,
        );
        Bands { rows, node_at, nodes, edge_at, edges }
    }

    pub fn len(&self) -> u32 {
        self.rows.bands()
    }

    /// The pixels of band `b` the heights of its nodes and edges on the ground read, ascending: `keys_in(keys, points)`
    /// gives those in `keys` that the heights at `points` read.
    pub fn keys(&self, g: &WalkGraph, b: u32, keys_in: impl Fn(Range<u64>, &[LatLon]) -> Vec<u64>) -> Vec<u64> {
        let range = self.rows.keys(b);
        let nodes = &self.nodes[self.node_at[b as usize]..self.node_at[b as usize + 1]];
        let edges = &self.edges[self.edge_at[b as usize]..self.edge_at[b as usize + 1]];
        let mut keys = Vec::new();
        if !nodes.is_empty() {
            let pts: Vec<LatLon> = nodes.par_iter().map(|&v| g.nodes[v as usize]).collect();
            keys.extend(keys_in(range.clone(), &pts));
        }
        for part in edges.chunks(EDGES_AT_ONCE) {
            let pts: Vec<LatLon> = part
                .par_chunks(256)
                .flat_map_iter(|es| {
                    let mut v = Vec::new();
                    for &e in es {
                        crate::samples(g, e, &mut v);
                    }
                    v
                })
                .collect();
            keys.extend(keys_in(range.clone(), &pts));
        }
        keys.par_sort_unstable();
        keys.dedup();
        keys
    }
}

/// Items `0..n` by the bands `bands_of` gives each (a range of them, or none): per band where its items start in the
/// list, and the list (each band's ascending). `release` after each part of them.
fn lists(
    n: usize,
    bands: u32,
    bands_of: impl Fn(usize) -> Option<(u32, u32)> + Sync,
    release: impl Fn(),
) -> (Vec<usize>, Vec<u32>) {
    let mut at = vec![0usize; bands as usize + 1];
    let mut part = Vec::with_capacity(ITEMS_AT_ONCE);
    let mut place = |at: &mut [usize], mut list: Option<&mut [u32]>| {
        for s in (0..n).step_by(ITEMS_AT_ONCE) {
            (s..(s + ITEMS_AT_ONCE).min(n)).into_par_iter().map(&bands_of).collect_into_vec(&mut part);
            release();
            for (i, r) in part.iter().enumerate() {
                let Some((lo, hi)) = *r else { continue };
                for b in lo as usize..=hi as usize {
                    match list.as_deref_mut() {
                        // (counted first, at the next band's place, then summed)
                        None => at[b + 1] += 1,
                        Some(list) => {
                            list[at[b]] = (s + i) as u32;
                            at[b] += 1;
                        }
                    }
                }
            }
        }
    };
    place(&mut at, None);
    for b in 0..bands as usize {
        at[b + 1] += at[b];
    }
    let mut list = vec![0u32; at[bands as usize]];
    let mut pos = at.clone();
    place(&mut pos, Some(&mut list));
    (at, list)
}

/// A kept store's arrays (`blocks`, `masks`, `first`, `values`) written a pixel at a time in the order of their keys,
/// each to a file of its own beside the store, until the store's file is written from them ([`Parts::save_store`]): the
/// bytes [`kante_core::io::save`] writes for the store made whole. The files are removed when it is dropped.
pub(crate) struct Parts {
    paths: [PathBuf; 4],
    w: Option<[BufWriter<File>; 4]>,
    /// Bytes of a block's number: 4 (the Swiss store's are `u32`) or 8.
    block_bytes: usize,
    /// When true, heights are written as `i16` half-metres (2 bytes); otherwise `f32` metres (4 bytes).
    half_metres: bool,
    /// The block being written: its number and which of its pixels are kept.
    block: Option<(u64, u64)>,
    values: u64,
}

impl Parts {
    pub fn new(store: &Path, block_bytes: usize, half_metres: bool) -> Result<Parts> {
        if let Some(dir) = store.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let paths = ["blocks", "masks", "first", "values"].map(|n| {
            let mut s = store.as_os_str().to_owned();
            s.push(format!(".{n}.part"));
            PathBuf::from(s)
        });
        let open = |p: &Path| -> Result<BufWriter<File>> {
            let f = File::create(p).with_context(|| format!("create {}", p.display()))?;
            Ok(BufWriter::with_capacity(1 << 20, f))
        };
        let w = [open(&paths[0])?, open(&paths[1])?, open(&paths[2])?, open(&paths[3])?];
        Ok(Parts { paths, w: Some(w), block_bytes, half_metres, block: None, values: 0 })
    }

    /// Pixel `k` (after those written before) and its height.
    pub fn push(&mut self, k: u64, v: f32) -> Result<()> {
        let b = k >> 6;
        if self.block.map(|x| x.0) != Some(b) {
            debug_assert!(self.block.is_none_or(|x| x.0 < b), "pixels out of order");
            self.end_block()?;
            let Ok(first) = u32::try_from(self.values) else {
                bail!("more heights than a store holds");
            };
            self.w.as_mut().expect("open")[2].write_all(&first.to_ne_bytes())?;
            self.block = Some((b, 0));
        }
        self.block.as_mut().expect("begun").1 |= 1 << (k & 63);
        let vw = &mut self.w.as_mut().expect("open")[3];
        if self.half_metres {
            vw.write_all(&<i16 as crate::store::StoredHeight>::encode(v).to_ne_bytes())?;
        } else {
            vw.write_all(&v.to_ne_bytes())?;
        }
        self.values += 1;
        Ok(())
    }

    fn end_block(&mut self) -> Result<()> {
        if let Some((b, m)) = self.block.take() {
            let w = self.w.as_mut().expect("open");
            if self.block_bytes == 4 {
                w[0].write_all(&(b as u32).to_ne_bytes())?;
            } else {
                w[0].write_all(&b.to_ne_bytes())?;
            }
            w[1].write_all(&m.to_ne_bytes())?;
        }
        Ok(())
    }

    /// The store's file at `path`, written from its parts, as [`kante_core::io::save`] writes it.
    pub fn save_store<G: Serialize>(mut self, path: &Path, schema: &str, source: &str, grid: G) -> Result<()> {
        #[derive(Serialize)]
        struct Head<'a, G> {
            source: &'a str,
            grid: G,
            blocks: (u64, u64),
            masks: (u64, u64),
            first: (u64, u64),
            values: (u64, u64),
        }
        self.end_block()?;
        for mut w in self.w.take().expect("open") {
            w.flush()?;
        }
        let p = &self.paths;
        let value_bytes = if self.half_metres { 2 } else { 4 };
        io::save_from_files(path, schema, &[(&p[0], self.block_bytes), (&p[1], 8), (&p[2], 4), (&p[3], value_bytes)], |at| {
            Head { source, grid, blocks: at[0], masks: at[1], first: at[2], values: at[3] }
        })
    }
}

impl Drop for Parts {
    fn drop(&mut self) {
        self.w.take();
        for p in &self.paths {
            let _ = std::fs::remove_file(p);
        }
    }
}
