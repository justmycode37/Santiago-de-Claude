//! Web-Mercator Terrarium terrain tiles (Mapterhorn PMTiles: z12, 512 px lossless WebP, ~13 m/px at 48°N)
//! and kept pixel store ([`MercStore`]). Terrarium height = `R*256 + G + B/256 - 32768` m; pixel `(c, r)` centre
//! is at `((c + 0.5) / W, (r + 0.5) / W)` where `W = tile * 2^z`.

use crate::bands::{block_key, block_unkey, fill_keys, Filled};
use crate::pmtiles::{Archive, Bytes, TILE_PNG, TILE_WEBP};
use crate::store::{BlockStore, HeightGrid};
use anyhow::{bail, Context, Result};
use kante_core::LatLon;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Mutex;

pub const MERC_SCHEMA: &str = "terrain-merc-v2";
const FETCH_THREADS: usize = 6; const TILES_AT_ONCE: usize = 256;

/// World pixel grid at one zoom (`tile`: pixels per tile side).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MercGrid { pub zoom: u8, pub tile: u32 }
impl MercGrid {
    pub fn width(&self) -> u64 { (self.tile as u64) << self.zoom }
    /// Point position in pixel-centre units (between `floor` and `floor + 1`).
    #[inline]
    pub fn pixel(&self, p: &LatLon) -> (f64, f64) {
        let (w, lat) = (self.width() as f64, p.lat_deg().clamp(-85.05, 85.05).to_radians());
        ((p.lon_deg() + 180.0) / 360.0 * w - 0.5, (1.0 - (lat.tan() + 1.0 / lat.cos()).ln() / std::f64::consts::PI) / 2.0 * w - 0.5)
    }
    pub fn pixel_m(&self, p: &LatLon) -> f64 { 40_075_016.686 * p.lat_deg().to_radians().cos() / self.width() as f64 }
    /// Four surrounding pixels of `(x, y)` (None at world edge).
    #[inline]
    pub fn corners(&self, (x, y): (f64, f64)) -> Option<[(u32, u32); 4]> {
        let w = self.width() as f64;
        if !(x >= 0.0 && y >= 0.0 && x + 1.0 < w && y + 1.0 < w) { return None; }
        let (c, r) = (x.floor() as u32, y.floor() as u32);
        Some([(c, r), (c + 1, r), (c, r + 1), (c + 1, r + 1)])
    }
    /// Bilinear interpolation over valid surrounding pixels.
    pub fn height(&self, p: &LatLon, value: impl Fn(u32, u32) -> f32) -> f32 {
        let (x, y) = self.pixel(p);
        let Some(px) = self.corners((x, y)) else { return f32::NAN };
        let (fx, fy) = ((x - x.floor()) as f32, (y - y.floor()) as f32);
        let (mut s, mut ws) = (0f32, 0f32);
        for (p, w) in px.into_iter().zip([(1.0 - fx) * (1.0 - fy), fx * (1.0 - fy), (1.0 - fx) * fy, fx * fy]) {
            let h = value(p.0, p.1);
            if crate::dem::valid(h) { s += h * w; ws += w; }
        }
        if ws > 1e-6 { s / ws } else { f32::NAN }
    }
    #[inline] pub fn key(&self, col: u32, row: u32) -> u64 { block_key(self.width() / 8, col, row) }
    #[inline] pub fn unkey(&self, k: u64) -> (u32, u32) { block_unkey(self.width() / 8, k) }
}

/// Terrarium RGB → metres.
#[inline]
pub fn terrarium(r: u8, g: u8, b: u8) -> f32 { (r as f32 * 256.0 + g as f32 + b as f32 / 256.0) - 32768.0 }

/// Decodes one lossless `size`×`size` Terrarium WebP tile into row-major heights.
pub fn decode_tile(bytes: &[u8], tile_type: u8, size: u32) -> Result<Vec<f32>> {
    match tile_type {
        TILE_WEBP => {
            let mut d = image_webp::WebPDecoder::new(std::io::Cursor::new(bytes)).context("not a WebP image")?;
            if d.is_lossy() { bail!("a lossy WebP tile: its heights are not exact"); }
            let (w, h) = d.dimensions();
            if (w, h) != (size, size) { bail!("a tile of {w} × {h} pixels, not {size}"); }
            let n = if d.has_alpha() { 4 } else { 3 };
            let mut buf = vec![0u8; d.output_buffer_size().context("a tile too large")?];
            d.read_image(&mut buf).context("a WebP tile that does not decode")?;
            Ok(buf.chunks_exact(n).map(|p| if n == 4 && p[3] == 0 { f32::NAN } else { terrarium(p[0], p[1], p[2]) }).collect())
        }
        TILE_PNG => bail!("PNG tiles are not read"),
        t => bail!("tiles of type {t}, not WebP"),
    }
}

/// A Terrarium PMTiles archive reader with error tracking.
pub struct Tiles { pub archive: Archive, pub grid: MercGrid, failed: AtomicUsize, first_error: Mutex<Option<String>> }

impl Tiles {
    pub fn open(src: Bytes, tile: u32) -> Result<Tiles> {
        let archive = Archive::open(src)?;
        if archive.header.tile_type != TILE_WEBP { bail!("tiles of type {}, not WebP", archive.header.tile_type); }
        let grid = MercGrid { zoom: archive.header.max_zoom, tile };
        Ok(Tiles { archive, grid, failed: AtomicUsize::new(0), first_error: Mutex::new(None) })
    }
    pub fn identity(&self) -> String {
        let h = &self.archive.header;
        format!("Terrarium tiles, zoom {}, {} px, {} bytes, data at {} ({} bytes)", self.grid.zoom, self.grid.tile, self.archive.len, h.data_off, h.data_len)
    }
    pub fn failed_tiles(&self) -> usize { self.failed.load(Ordering::Relaxed) }
    pub fn first_error(&self) -> Option<String> { self.first_error.lock().unwrap_or_else(|e| e.into_inner()).clone() }
    pub fn fetched(&self) -> u64 { self.archive.fetched.load(Ordering::Relaxed) }

    /// Tile `(x, y)` heights (`Ok(None)` = open sea / missing tile).
    pub fn read(&self, x: u32, y: u32) -> Result<Option<Vec<f32>>> {
        let z = self.grid.zoom;
        let Some(b) = self.archive.tile(z, x, y)? else { return Ok(None) };
        let b = if self.archive.header.tile_compression == 2 {
            let mut out = Vec::new();
            std::io::Read::read_to_end(&mut flate2::read::GzDecoder::new(&b[..]), &mut out)?;
            out
        } else { b };
        decode_tile(&b, self.archive.header.tile_type, self.grid.tile).map(Some).with_context(|| format!("tile {z}/{x}/{y}"))
    }

    /// Reads tiles in parallel on a bounded fetch pool, recording failures.
    pub fn read_many(&self, tiles: &[(u32, u32)]) -> Vec<((u32, u32), Option<Vec<f32>>)> {
        rayon::ThreadPoolBuilder::new().num_threads(FETCH_THREADS).build().expect("a thread pool").install(|| {
            tiles.par_iter().map(|&(x, y)| match self.read(x, y) {
                Ok(t) => ((x, y), t),
                Err(e) => {
                    self.failed.fetch_add(1, Ordering::Relaxed);
                    self.first_error.lock().unwrap_or_else(|e| e.into_inner()).get_or_insert_with(|| format!("{e:#}"));
                    ((x, y), None)
                }
            }).collect()
        })
    }
}

impl HeightGrid for MercGrid {
    #[inline] fn pixel_key(&self, col: u32, row: u32) -> u64 { self.key(col, row) }
    #[inline] fn height_at(&self, p: &LatLon, value: impl Fn(u32, u32) -> f32) -> f32 { self.height(p, value) }
}

/// Kept [`MercGrid`] pixels stored as `i16` half-metres (0.5 m step, `-16383.5..=+16383.5 m`, `i16::MIN` = NaN).
pub type MercStore = BlockStore<MercGrid, u64, i16>;

pub(crate) fn usable<'a>(old: Option<&'a MercStore>, tiles: Option<&Tiles>) -> Option<&'a MercStore> {
    let id = tiles.map(|t| (t.identity(), t.grid));
    BlockStore::usable(old, id.as_ref().map(|(s, g)| (s.as_str(), g)))
}

/// Resolves ascending `keys` from `old` (if same model) and `tiles`.
pub(crate) fn fill(keys: &[u64], old: Option<&MercStore>, tiles: Option<&Tiles>) -> Result<(String, MercGrid, Filled)> {
    let old = usable(old, tiles);
    let Some(grid) = tiles.map(|t| t.grid).or(old.map(|o| o.grid)) else { bail!("no terrain tiles, and no heights kept of them"); };
    let (source, t) = (tiles.map(|t| t.identity()).or(old.map(|o| o.source.clone())).unwrap_or_default(), grid.tile);
    let f = fill_keys(keys, grid.width() / 8, old.map(|o| move |k| o.get_key(k)), |c, r| (c / t, r / t), TILES_AT_ONCE, tiles.map(|src| move |b: &[(u32, u32)]| src.read_many(b)), |v, c, r| {
        let h = v[((r % t) * t + c % t) as usize];
        h.is_finite().then_some(h)
    });
    Ok((source, grid, f))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::bands::Collect;
    use crate::dem::Terrain;

    pub(crate) fn make(keys: &[u64], old: Option<&MercStore>, tiles: Option<&Tiles>) -> Result<(MercStore, Filled, bool)> {
        let (source, grid, f) = fill(keys, old, tiles)?;
        let changed = f.read > 0 || usable(old, tiles).is_none_or(|o| o.len() != f.kept);
        Ok((MercStore::from_keys(source, grid, f.pairs(keys)), f, changed))
    }

    /// Encodes `h(c, r)` into a lossless `size`×`size` Terrarium WebP tile.
    pub(crate) fn webp(size: u32, h: impl Fn(u32, u32) -> f32) -> Vec<u8> {
        let mut rgb = Vec::with_capacity((size * size * 3) as usize);
        for r in 0..size { for c in 0..size { let v = ((h(c, r) + 32768.0) * 256.0).round() as u32; rgb.extend([(v >> 16) as u8, (v >> 8) as u8, v as u8]); } }
        let mut out = Vec::new();
        image_webp::WebPEncoder::new(&mut out).encode(&rgb, size, size, image_webp::ColorType::Rgb8).unwrap();
        out
    }

    #[test]
    fn terrarium_grid_and_archive_store_roundtrip() {
        assert_eq!((terrarium(128, 0, 0), terrarium(130, 47, 128), terrarium(255, 255, 255)), (0.0, 559.5, 32767.0 + 255.0 / 256.0));
        let g12 = MercGrid { zoom: 12, tile: 512 };
        let (x, y) = g12.pixel(&LatLon::from_deg(0.0, 0.0));
        assert!((x + 0.5 - g12.width() as f64 / 2.0).abs() < 1e-6 && (y + 0.5 - g12.width() as f64 / 2.0).abs() < 1e-3, "{x} {y}");
        assert!((g12.pixel_m(&LatLon::from_deg(48.0, 9.0)) - 12.79).abs() < 0.05);
        for (c, r) in [(0, 0), (7, 7), (8, 0), (1_100_003, 700_001), (2_097_151, 2_097_151)] { assert_eq!(g12.unkey(g12.key(c, r)), (c, r)); }
        let size = 16;
        let f = |tx: u32, ty: u32| move |c: u32, r: u32| 400.0 + (tx * size + c - 16_000) as f32 * 0.5 + (ty * size + r - 11_200) as f32 * 1.5;
        let tiles: Vec<_> = [(1000, 700), (1001, 700), (1000, 701)].iter().map(|&(x, y)| ((11u8, x, y), webp(size, f(x, y)))).collect();
        let mut t = Tiles::open(Bytes::Mem(std::sync::Arc::new(crate::pmtiles::tests::archive(&tiles, TILE_WEBP, 2))), size).unwrap();
        t.grid.zoom = 11;
        assert_eq!(t.read(1000, 700).unwrap().unwrap()[3 * size as usize + 5], f(1000, 700)(5, 3));
        assert!(t.read(1002, 700).unwrap().is_none());
        let (g, w) = (t.grid, t.grid.width() as f64);
        let at = |px: f64, py: f64| LatLon::from_deg((std::f64::consts::PI * (1.0 - 2.0 * py / w)).sinh().atan().to_degrees(), px / w * 360.0 - 180.0);
        let pts = vec![at(16000.3 + 5.5, 11200.7 + 3.5), at(16016.0 + 1.2, 11205.0), at(16008.0, 11216.0 + 4.2), at(16020.0, 11220.0)];
        let c = Collect { keys: Mutex::new(Vec::new()), within: 0..u64::MAX, map: |p: &LatLon| g.corners(g.pixel(p)).map(|px| px.map(|(c, r)| g.key(c, r))) };
        c.heights(&pts);
        let mut keys = c.keys.into_inner().unwrap();
        keys.sort_unstable();
        keys.dedup();
        let (store, m, _) = make(&keys, None, Some(&t)).unwrap();
        assert_eq!((m.tiles, m.missing), (4, 4), "the four pixels of the tile that is not there");
        let full = |c: u32, r: u32| if (c / size, r / size) == (1001, 701) { f32::NAN } else { f(c / size, r / size)(c % size, r % size) };
        let hs = store.heights(&pts);
        for (p, h) in pts.iter().zip(&hs) { assert_eq!(g.height(p, full).to_bits(), h.to_bits()); }
        assert!(hs[..3].iter().all(|h| h.is_finite()) && hs[3].is_nan(), "{hs:?}");
        let (_, m2, ch2) = make(&keys, Some(&store), Some(&t)).unwrap();
        assert_eq!((m2.kept, m2.read, ch2), (store.len(), 0, false));
        // Negative heights, high altitudes, sub-half-metre rounding (<= 0.25 m), NaN sentinel, and Terrarium nodata.
        let mut sk: Vec<_> = [(0u32, -430.5f32), (1, 0.0), (2, 8848.5), (3, 512.37), (4, f32::NAN), (5, -32768.0)].iter().map(|&(c, h)| (g.key(c, 0), h)).collect();
        sk.sort_by_key(|x| x.0);
        let s = MercStore::from_keys("test".into(), g, sk.into_iter());
        assert_eq!((s.get(0, 0), s.get(1, 0), s.get(2, 0)), (Some(-430.5), Some(0.0), Some(8848.5)));
        assert!((s.get(3, 0).unwrap() - 512.37).abs() <= 0.25);
        assert!(s.get(4, 0).unwrap().is_nan(), "NaN must round-trip as NaN, not sea-level 0.0");
        assert!(!crate::dem::valid(s.get(5, 0).unwrap()), "Terrarium nodata -32768.0 must stay invalid");
    }
}
