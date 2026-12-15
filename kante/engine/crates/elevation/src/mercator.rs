//! A terrain model in web-mercator tiles of Terrarium-encoded heights (Mapterhorn's `planet.pmtiles`: zoom 12,
//! 512-pixel lossless WebP tiles, some 13 m a pixel at 48° N), read a tile at a time from a PMTiles archive
//! ([`crate::pmtiles`]), and the pixels of it the walks read, kept ([`MercStore`]), as [`crate::store`] does for
//! the Swiss model.
//!
//! Terrarium: height = R × 256 + G + B / 256 − 32768 metres (exact in an `f32`). Pixels are areas: the centre of
//! pixel (c, r) of the world at zoom z is at ((c + ½) / W, (r + ½) / W) of the world's width W = tile × 2^z.

use crate::bands::{block_get, block_key, block_unkey, fill_keys, Filled};
use crate::dem::Terrain;
use crate::pmtiles::{Archive, Bytes, TILE_PNG, TILE_WEBP};
use anyhow::{bail, Context, Result};
use kante_core::flat::Arr;
use kante_core::LatLon;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Mutex;

pub const MERC_SCHEMA: &str = "terrain-merc-v1";
/// Tiles fetched at once (each a range request of some 200–400 kB).
const FETCH_THREADS: usize = 6;
/// Tiles decoded at once (1 MB each as heights).
const TILES_AT_ONCE: usize = 256;

/// The pixels of the world at one zoom.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MercGrid {
    pub zoom: u8,
    /// Pixels a tile is wide (and high).
    pub tile: u32,
}

impl MercGrid {
    /// Pixels the world is wide.
    pub fn width(&self) -> u64 {
        (self.tile as u64) << self.zoom
    }

    /// The point's position in pixel-centre units: between pixels `floor` and `floor + 1`.
    #[inline]
    pub fn pixel(&self, p: &LatLon) -> (f64, f64) {
        let w = self.width() as f64;
        let lat = p.lat_deg().clamp(-85.05, 85.05).to_radians();
        let x = (p.lon_deg() + 180.0) / 360.0 * w;
        let y = (1.0 - (lat.tan() + 1.0 / lat.cos()).ln() / std::f64::consts::PI) / 2.0 * w;
        (x - 0.5, y - 0.5)
    }

    /// Metres a pixel is wide at `p`.
    pub fn pixel_m(&self, p: &LatLon) -> f64 {
        40_075_016.686 * p.lat_deg().to_radians().cos() / self.width() as f64
    }

    /// The four pixels around position (x, y) (none at the edge of the world, where the map has no tiles).
    #[inline]
    pub fn corners(&self, (x, y): (f64, f64)) -> Option<[(u32, u32); 4]> {
        let w = self.width() as f64;
        if !(x >= 0.0 && y >= 0.0 && x + 1.0 < w && y + 1.0 < w) {
            return None;
        }
        let (c, r) = (x.floor() as u32, y.floor() as u32);
        Some([(c, r), (c + 1, r), (c, r + 1), (c + 1, r + 1)])
    }

    /// Bilinear between the four pixels around `p` (the valid ones where some are missing).
    pub fn height(&self, p: &LatLon, value: impl Fn(u32, u32) -> f32) -> f32 {
        let (x, y) = self.pixel(p);
        let Some(px) = self.corners((x, y)) else {
            return f32::NAN;
        };
        let fx = (x - x.floor()) as f32;
        let fy = (y - y.floor()) as f32;
        let w = [(1.0 - fx) * (1.0 - fy), fx * (1.0 - fy), (1.0 - fx) * fy, fx * fy];
        let mut s = 0f32;
        let mut ws = 0f32;
        for (p, w) in px.into_iter().zip(w) {
            let h = value(p.0, p.1);
            if crate::dem::valid(h) {
                s += h * w;
                ws += w;
            }
        }
        if ws > 1e-6 { s / ws } else { f32::NAN }
    }

    /// Pixels kept in blocks of 8 × 8: a pixel as one number, its block then its bit.
    #[inline]
    pub fn key(&self, col: u32, row: u32) -> u64 {
        block_key(self.width() / 8, col, row)
    }

    #[inline]
    pub fn unkey(&self, k: u64) -> (u32, u32) {
        block_unkey(self.width() / 8, k)
    }
}

/// Terrarium RGB → metres.
#[inline]
pub fn terrarium(r: u8, g: u8, b: u8) -> f32 {
    (r as f32 * 256.0 + g as f32 + b as f32 / 256.0) - 32768.0
}

/// The heights of one tile, row by row; fails for a tile that is not `size` × `size` or not lossless.
pub fn decode_tile(bytes: &[u8], tile_type: u8, size: u32) -> Result<Vec<f32>> {
    match tile_type {
        TILE_WEBP => {
            let mut d = image_webp::WebPDecoder::new(std::io::Cursor::new(bytes)).context("not a WebP image")?;
            if d.is_lossy() {
                bail!("a lossy WebP tile: its heights are not exact");
            }
            let (w, h) = d.dimensions();
            if (w, h) != (size, size) {
                bail!("a tile of {w} × {h} pixels, not {size}");
            }
            let n = if d.has_alpha() { 4 } else { 3 };
            let mut buf = vec![0u8; d.output_buffer_size().context("a tile too large")?];
            d.read_image(&mut buf).context("a WebP tile that does not decode")?;
            let out = buf
                .chunks_exact(n)
                .map(|p| if n == 4 && p[3] == 0 { f32::NAN } else { terrarium(p[0], p[1], p[2]) })
                .collect();
            Ok(out)
        }
        TILE_PNG => bail!("PNG tiles are not read"),
        t => bail!("tiles of type {t}, not WebP"),
    }
}

/// A Terrarium tile archive.
pub struct Tiles {
    pub archive: Archive,
    pub grid: MercGrid,
    /// Tiles that could not be read or decoded.
    failed: AtomicUsize,
    /// The first such error, said once.
    first_error: Mutex<Option<String>>,
}

impl Tiles {
    /// The archive at `src`, read at its highest zoom, its tiles `tile` pixels wide.
    pub fn open(src: Bytes, tile: u32) -> Result<Tiles> {
        let archive = Archive::open(src)?;
        if archive.header.tile_type != TILE_WEBP {
            bail!("tiles of type {}, not WebP", archive.header.tile_type);
        }
        let grid = MercGrid { zoom: archive.header.max_zoom, tile };
        Ok(Tiles { archive, grid, failed: AtomicUsize::new(0), first_error: Mutex::new(None) })
    }

    /// What the model is, wherever it is read from.
    pub fn identity(&self) -> String {
        let h = &self.archive.header;
        format!(
            "Terrarium tiles, zoom {}, {} px, {} bytes, data at {} ({} bytes)",
            self.grid.zoom, self.grid.tile, self.archive.len, h.data_off, h.data_len
        )
    }

    pub fn failed_tiles(&self) -> usize {
        self.failed.load(Ordering::Relaxed)
    }

    pub fn first_error(&self) -> Option<String> {
        self.first_error.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    /// Bytes fetched so far.
    pub fn fetched(&self) -> u64 {
        self.archive.fetched.load(Ordering::Relaxed)
    }

    /// Tile (x, y)'s heights: `Ok(None)` where the archive has none (open sea), `Err` where it cannot be read.
    pub fn read(&self, x: u32, y: u32) -> Result<Option<Vec<f32>>> {
        let z = self.grid.zoom;
        let Some(b) = self.archive.tile(z, x, y)? else {
            return Ok(None);
        };
        let b = if self.archive.header.tile_compression == 2 {
            let mut out = Vec::new();
            std::io::Read::read_to_end(&mut flate2::read::GzDecoder::new(&b[..]), &mut out)?;
            out
        } else {
            b
        };
        decode_tile(&b, self.archive.header.tile_type, self.grid.tile)
            .map(Some)
            .with_context(|| format!("tile {z}/{x}/{y}"))
    }

    /// Tiles `tiles`, read a few at once; `None` for one that cannot be read (counted) or is not there.
    pub fn read_many(&self, tiles: &[(u32, u32)]) -> Vec<((u32, u32), Option<Vec<f32>>)> {
        let pool = rayon::ThreadPoolBuilder::new().num_threads(FETCH_THREADS).build().expect("a thread pool");
        pool.install(|| {
            tiles
                .par_iter()
                .map(|&(x, y)| match self.read(x, y) {
                    Ok(t) => ((x, y), t),
                    Err(e) => {
                        self.failed.fetch_add(1, Ordering::Relaxed);
                        self.first_error
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .get_or_insert_with(|| format!("{e:#}"));
                        ((x, y), None)
                    }
                })
                .collect()
        })
    }
}

/// Heights of some pixels of a [`MercGrid`] model.
#[derive(Default, Serialize, Deserialize)]
pub struct MercStore {
    /// The model's [`Tiles::identity`].
    pub source: String,
    pub grid: MercGrid,
    /// Blocks with pixels kept ([`MercGrid::key`] >> 6), ascending; which of their pixels are kept; where the first
    /// one's value is in `values`.
    blocks: Arr<u64>,
    masks: Arr<u64>,
    first: Arr<u32>,
    values: Arr<f32>,
}

impl MercStore {
    pub fn len(&self) -> usize {
        self.values.len()
    }

    pub fn is_empty(&self) -> bool {
        self.values.is_empty()
    }

    #[inline]
    fn get_key(&self, k: u64) -> Option<f32> {
        block_get(self.blocks.binary_search(&(k >> 6)).ok(), &self.masks, &self.first, &self.values, k)
    }

    #[inline]
    pub fn get(&self, col: u32, row: u32) -> Option<f32> {
        self.get_key(self.grid.key(col, row))
    }

    #[cfg(test)]
    fn from_keys(source: String, grid: MercGrid, keys: impl Iterator<Item = (u64, f32)>) -> MercStore {
        let mut s = MercStore { source, grid, ..Default::default() };
        for (k, v) in keys {
            let b = k >> 6;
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

impl Terrain for MercStore {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        pts.par_iter().map(|p| self.grid.height(p, |c, r| self.get(c, r).unwrap_or(f32::NAN))).collect()
    }

    /// Lets the pages of its file read so far go ([`kante_core::flat::Mapping::release`]).
    fn release(&self) {
        self.values.release();
    }
}

/// The store kept, when it is of the model `tiles` are (or there are none).
pub(crate) fn usable<'a>(old: Option<&'a MercStore>, tiles: Option<&Tiles>) -> Option<&'a MercStore> {
    old.filter(|o| tiles.is_none_or(|t| o.source == t.identity() && o.grid == t.grid))
}

/// The heights of pixels `keys` (ascending): from `old` when it is of the same model, the others read from `tiles`.
pub(crate) fn fill(keys: &[u64], old: Option<&MercStore>, tiles: Option<&Tiles>) -> Result<(String, MercGrid, Filled)> {
    let old = usable(old, tiles);
    let Some(grid) = tiles.map(|t| t.grid).or(old.map(|o| o.grid)) else {
        bail!("no terrain tiles, and no heights kept of them");
    };
    let source = tiles.map(|t| t.identity()).or(old.map(|o| o.source.clone())).unwrap_or_default();
    let t = grid.tile;
    let f = fill_keys(
        keys,
        grid.width() / 8,
        old.map(|o| move |k| o.get_key(k)),
        |c, r| (c / t, r / t),
        TILES_AT_ONCE,
        tiles.map(|src| move |batch: &[(u32, u32)]| src.read_many(batch)),
        |v, c, r| {
            let h = v[((r % t) * t + c % t) as usize];
            h.is_finite().then_some(h)
        },
    );
    Ok((source, grid, f))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::bands::Collect;

    /// A store of exactly the pixels `keys` (ascending): from `old` when it is of the same model, the others read from
    /// `tiles`.
    pub(crate) fn make(keys: &[u64], old: Option<&MercStore>, tiles: Option<&Tiles>) -> Result<(MercStore, Filled, bool)> {
        let (source, grid, f) = fill(keys, old, tiles)?;
        let changed = f.read > 0 || usable(old, tiles).is_none_or(|o| o.len() != f.kept);
        Ok((MercStore::from_keys(source, grid, f.pairs(keys)), f, changed))
    }

    /// A lossless WebP of `h` (Terrarium), `size` wide.
    pub(crate) fn webp(size: u32, h: impl Fn(u32, u32) -> f32) -> Vec<u8> {
        let mut rgb = Vec::with_capacity((size * size * 3) as usize);
        for r in 0..size {
            for c in 0..size {
                let v = ((h(c, r) + 32768.0) * 256.0).round() as u32;
                rgb.extend([(v >> 16) as u8, (v >> 8) as u8, v as u8]);
            }
        }
        let mut out = Vec::new();
        image_webp::WebPEncoder::new(&mut out).encode(&rgb, size, size, image_webp::ColorType::Rgb8).unwrap();
        out
    }

    #[test]
    fn terrarium_is_exact() {
        assert_eq!(terrarium(128, 0, 0), 0.0);
        assert_eq!(terrarium(130, 47, 128), 2.0 * 256.0 + 47.0 + 0.5);
        assert_eq!(terrarium(255, 255, 255), 32767.0 + 255.0 / 256.0);
    }

    #[test]
    fn pixels_and_keys() {
        let g = MercGrid { zoom: 12, tile: 512 };
        // Greenwich on the equator: the corner of four tiles
        let (x, y) = g.pixel(&LatLon::from_deg(0.0, 0.0));
        assert!((x + 0.5 - g.width() as f64 / 2.0).abs() < 1e-6 && (y + 0.5 - g.width() as f64 / 2.0).abs() < 1e-3, "{x} {y}");
        // about 12.8 m at 48° N
        assert!((g.pixel_m(&LatLon::from_deg(48.0, 9.0)) - 12.79).abs() < 0.05);
        for (c, r) in [(0, 0), (7, 7), (8, 0), (1_100_003, 700_001), (2_097_151, 2_097_151)] {
            assert_eq!(g.unkey(g.key(c, r)), (c, r));
        }
    }

    #[test]
    fn heights_from_an_archive_and_from_the_store_agree() {
        let size = 16;
        let f = |tx: u32, ty: u32| move |c: u32, r: u32| 400.0 + (tx * size + c - 16_000) as f32 * 0.25 + (ty * size + r - 11_200) as f32 * 1.5 + 0.0078125;
        let tiles: Vec<_> = [(1000, 700), (1001, 700), (1000, 701)]
            .iter()
            .map(|&(x, y)| ((11u8, x, y), webp(size, f(x, y))))
            .collect();
        let mut t = Tiles::open(Bytes::Mem(std::sync::Arc::new(crate::pmtiles::tests::archive(&tiles, TILE_WEBP, 2))), size).unwrap();
        // (the test archive says zoom 12)
        t.grid.zoom = 11;
        let v = t.read(1000, 700).unwrap().unwrap();
        assert_eq!(v[3 * size as usize + 5], f(1000, 700)(5, 3));
        assert!(t.read(1002, 700).unwrap().is_none());

        // points inside the three tiles, and one over the edge of the one missing
        let g = t.grid;
        let w = g.width() as f64;
        let at = |px: f64, py: f64| {
            let lon = px / w * 360.0 - 180.0;
            let lat = (std::f64::consts::PI * (1.0 - 2.0 * py / w)).sinh().atan().to_degrees();
            LatLon::from_deg(lat, lon)
        };
        let pts = vec![at(16000.3 + 5.5, 11200.7 + 3.5), at(16016.0 + 1.2, 11205.0), at(16008.0, 11216.0 + 4.2), at(16020.0, 11220.0)];
        let c = Collect {
            keys: Mutex::new(Vec::new()),
            within: 0..u64::MAX,
            map: |p: &LatLon| g.corners(g.pixel(p)).map(|px| px.map(|(c, r)| g.key(c, r))),
        };
        c.heights(&pts);
        let mut keys = c.keys.into_inner().unwrap();
        keys.sort_unstable();
        keys.dedup();
        let (store, m, _) = make(&keys, None, Some(&t)).unwrap();
        assert_eq!(m.tiles, 4);
        assert_eq!(m.missing, 4, "the four pixels of the tile that is not there");
        let full = |c: u32, r: u32| {
            let (tx, ty) = (c / size, r / size);
            if (tx, ty) == (1001, 701) { f32::NAN } else { f(tx, ty)(c % size, r % size) }
        };
        let hs = store.heights(&pts);
        for (p, h) in pts.iter().zip(&hs) {
            let want = g.height(p, full);
            assert!(want.to_bits() == h.to_bits(), "{want} {h}");
        }
        assert!(hs[..3].iter().all(|h| h.is_finite()) && hs[3].is_nan(), "{hs:?}");
        // kept again from the store, nothing read
        let (_, m2, ch2) = make(&keys, Some(&store), Some(&t)).unwrap();
        assert_eq!((m2.kept, m2.read, ch2), (store.len(), 0, false));
    }
}
