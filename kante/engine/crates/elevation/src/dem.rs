//! A terrain model in a tiled GeoTIFF in Swiss LV95 (swisstopo's swissALTIRegio: 10 m, float32,
//! 256 × 256 tiles), read a band of tiles at a time, from a file or over HTTP (ranges of it: [`crate::http`]).

use anyhow::{bail, Context, Result};
use kante_core::LatLon;
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{BufReader, Read, Seek};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use tiff::decoder::{Decoder, DecodingResult};
use tiff::tags::Tag;

/// Heights in metres at points (WGS84), NaN where there is none.
pub trait Terrain: Sync {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32>;
    /// Lets the pages of the mapped files read so far go (heights kept: [`crate::store::Store::release`]).
    fn release(&self) {}
}

/// WGS84 → Swiss LV95 (east, north), swisstopo's approximate formulas (about 1 m).
pub fn wgs84_to_lv95(p: &LatLon) -> (f64, f64) {
    let phi = (p.lat_deg() * 3600.0 - 169_028.66) / 10_000.0;
    let lam = (p.lon_deg() * 3600.0 - 26_782.5) / 10_000.0;
    let e = 2_600_072.37 + 211_455.93 * lam - 10_938.51 * lam * phi - 0.36 * lam * phi * phi - 44.54 * lam * lam * lam;
    let n = 1_200_147.07 + 308_807.95 * phi + 3_745.25 * lam * lam + 76.63 * phi * phi - 194.56 * lam * lam * phi + 119.79 * phi * phi * phi;
    (e, n)
}

/// Where the pixels of a terrain model are, and how a height between them is read.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Grid {
    /// LV95 of the top-left corner of the top-left pixel.
    pub e0: f64,
    pub n0: f64,
    /// Metres per pixel.
    pub px: f64,
    pub width: u32,
    pub height: u32,
    pub tile_w: u32,
    pub tile_h: u32,
}

impl Grid {
    /// (column, row) of pixel centres: point (e, n) lies between pixels `floor` and `floor + 1`.
    #[inline]
    pub(crate) fn pixel(&self, e: f64, n: f64) -> (f64, f64) {
        ((e - self.e0) / self.px - 0.5, (self.n0 - n) / self.px - 0.5)
    }

    /// The pixel position of (e, n), when the model has a height there.
    #[inline]
    fn inside(&self, (e, n): (f64, f64)) -> Option<(f64, f64)> {
        let (x, y) = self.pixel(e, n);
        (x > -1.0 && y > -1.0 && x < self.width as f64 && y < self.height as f64).then_some((x, y))
    }

    fn tiles_across(&self) -> u32 {
        self.width.div_ceil(self.tile_w)
    }

    /// How many tiles the image has.
    pub fn tiles(&self) -> u32 {
        self.tiles_across() * self.height.div_ceil(self.tile_h)
    }

    pub(crate) fn tile_of(&self, col: u32, row: u32) -> u32 {
        (row / self.tile_h) * self.tiles_across() + col / self.tile_w
    }

    /// The four pixels around pixel position (x, y), clamped to the image.
    fn corners(&self, x: f64, y: f64) -> [(u32, u32); 4] {
        let cl = |v: f64, max: u32| (v.max(0.0) as u32).min(max - 1);
        let (c0, r0) = (cl(x.floor(), self.width), cl(y.floor(), self.height));
        let (c1, r1) = (cl(x.floor() + 1.0, self.width), cl(y.floor() + 1.0, self.height));
        [(c0, r0), (c1, r0), (c0, r1), (c1, r1)]
    }

    /// The pixels the height at `p` reads (none outside the model).
    pub fn pixels_at(&self, p: (f64, f64)) -> Option<[(u32, u32); 4]> {
        self.inside(p).map(|(x, y)| self.corners(x, y))
    }

    /// The height at `p`: bilinear between the four nearest pixel centres (the nearest valid ones where some are
    /// missing), `value` giving a pixel's value.
    pub fn height(&self, p: (f64, f64), value: impl Fn(u32, u32) -> f32) -> f32 {
        let Some((x, y)) = self.inside(p) else { return f32::NAN };
        let [p00, p10, p01, p11] = self.corners(x, y);
        let (fx, fy) = ((x - x.floor()).clamp(0.0, 1.0) as f32, (y - y.floor()).clamp(0.0, 1.0) as f32);
        let w = [(1.0 - fx) * (1.0 - fy), fx * (1.0 - fy), (1.0 - fx) * fy, fx * fy];
        let (mut s, mut ws) = (0f32, 0f32);
        for (p, w) in [p00, p10, p01, p11].into_iter().zip(w) {
            let h = value(p.0, p.1);
            if valid(h) {
                s += h * w;
                ws += w;
            }
        }
        if ws > 1e-6 {
            s / ws
        } else {
            f32::NAN
        }
    }
}

/// Where a terrain model is read from.
#[derive(Clone, Debug)]
pub enum Source {
    File(PathBuf),
    /// Over HTTP, in ranges ([`crate::http`]); the file's length.
    Url(String, u64),
}

trait ReadSeek: Read + Seek + Send {}
impl<T: Read + Seek + Send> ReadSeek for T {}

pub struct Dem {
    src: Source,
    pub grid: Grid,
    len: u64,
    /// Tiles that could not be read (a file cut short, a compression this reader does not know).
    failed: AtomicUsize,
}

/// A value that is no height: GDAL's nodata (3.4e38) or anything off the scale.
#[inline]
pub(crate) fn valid(h: f32) -> bool {
    h.is_finite() && (-500.0..9000.0).contains(&h)
}

/// One decoded tile: its values, row by row, `w` wide.
pub struct Tile {
    pub w: u32,
    pub v: Vec<f32>,
}

impl Dem {
    pub fn open(path: &Path) -> Result<Dem> {
        let len = std::fs::metadata(path).with_context(|| format!("{}", path.display()))?.len();
        Dem::open_source(Source::File(path.to_path_buf()), len)
    }

    /// The model at `url`, read in ranges as tiles are needed.
    pub fn open_url(url: &str) -> Result<Dem> {
        let r = crate::http::Ranges::open(url)?;
        let len = r.len();
        Dem::open_source(Source::Url(url.to_string(), len), len)
    }

    fn open_source(src: Source, len: u64) -> Result<Dem> {
        let mut d = decoder(&src)?;
        let (width, height) = d.dimensions()?;
        let scale = d.get_tag_f64_vec(Tag::ModelPixelScaleTag).context("no pixel scale (not a GeoTIFF)")?;
        let tie = d.get_tag_f64_vec(Tag::ModelTiepointTag).context("no tie point (not a GeoTIFF)")?;
        if scale.len() < 2 || tie.len() < 6 || scale[0] <= 0.0 || (scale[0] - scale[1]).abs() > 1e-9 {
            bail!("unexpected georeferencing: scale {scale:?}, tie point {tie:?}");
        }
        if tie[0] != 0.0 || tie[1] != 0.0 {
            bail!("tie point not at the corner pixel: {tie:?}");
        }
        // LV95 easting / northing ranges: anything else is another projection
        if !(2_000_000.0..3_000_000.0).contains(&tie[3]) || !(1_000_000.0..2_000_000.0).contains(&tie[4]) {
            bail!("not in Swiss LV95: tie point {tie:?}");
        }
        let (tile_w, tile_h) = d.chunk_dimensions();
        if width == 0 || height == 0 || tile_w == 0 || tile_h == 0 {
            bail!("an empty image");
        }
        if tile_w == width && height > tile_h {
            bail!("a striped TIFF: tiles needed");
        }
        match d.colortype()? {
            tiff::ColorType::Gray(32) => {}
            c => bail!("heights as {c:?}, not 32-bit floats"),
        }
        let grid = Grid { e0: tie[3], n0: tie[4], px: scale[0], width, height, tile_w, tile_h };
        let dem = Dem { src, grid, len, failed: AtomicUsize::new(0) };
        // the last tile: a file cut short fails here, not halfway through the build
        match d.read_chunk(grid.tiles() - 1) {
            Ok(DecodingResult::F32(_)) => Ok(dem),
            Ok(_) => bail!("heights not as 32-bit floats"),
            Err(e) => bail!("its last tile cannot be read ({e}): cut short?"),
        }
    }

    /// What the model is, wherever it is read from: the same file at another path or URL has the same identity.
    pub fn identity(&self) -> String {
        let g = &self.grid;
        format!("{} × {} pixels of {} m from LV95 {} {}, {} bytes", g.width, g.height, g.px, g.e0, g.n0, self.len)
    }

    pub fn source(&self) -> &Source {
        &self.src
    }

    /// Tiles that could not be read so far.
    pub fn failed_tiles(&self) -> usize {
        self.failed.load(Ordering::Relaxed)
    }

    /// Tiles `tiles`, read in parallel (each reader thread with its own decoder); `None` for one that cannot be read
    /// (counted in [`Dem::failed_tiles`]).
    pub fn read_tiles(&self, tiles: &[u32]) -> Vec<(u32, Option<Tile>)> {
        let src = &self.src;
        let out: Vec<(u32, Option<Tile>)> = tiles
            .par_iter()
            .with_min_len(8)
            .map_init(
                || decoder(src).ok(),
                |d, &t| {
                    let tile = d.as_mut().and_then(|d| {
                        let (w, _) = d.chunk_data_dimensions(t);
                        match d.read_chunk(t) {
                            Ok(DecodingResult::F32(v)) => Some(Tile { w, v }),
                            _ => None,
                        }
                    });
                    (t, tile)
                },
            )
            .collect();
        self.failed.fetch_add(out.iter().filter(|t| t.1.is_none()).count(), Ordering::Relaxed);
        out
    }
}

fn decoder(src: &Source) -> Result<Decoder<Box<dyn ReadSeek>>> {
    let r: Box<dyn ReadSeek> = match src {
        Source::File(path) => Box::new(BufReader::new(File::open(path).with_context(|| format!("{}", path.display()))?)),
        Source::Url(url, _) => Box::new(crate::http::Ranges::open(url)?),
    };
    Decoder::new(r).context("not a TIFF")
}

impl Terrain for Dem {
    /// Bilinear between the four nearest pixel centres (the nearest valid ones where some are missing).
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let pts: Vec<(f64, f64)> = pts.par_iter().map(wgs84_to_lv95).collect();
        let g = &self.grid;
        let mut out = vec![f32::NAN; pts.len()];
        // the points by the band of tiles of their upper-left pixel; a band needs its own tiles and the next one's
        let mut by_band: Vec<(u32, u32)> = Vec::with_capacity(pts.len());
        for (i, &p) in pts.iter().enumerate() {
            if let Some((_, y)) = g.inside(p) {
                let row = (y.floor().max(0.0) as u32).min(g.height - 1);
                by_band.push((row / g.tile_h, i as u32));
            }
        }
        by_band.sort_unstable();
        let mut cache: FxHashMap<u32, Tile> = FxHashMap::default();
        let mut k = 0;
        while k < by_band.len() {
            let band = by_band[k].0;
            let end = by_band[k..].iter().position(|b| b.0 != band).map_or(by_band.len(), |p| k + p);
            let idx: Vec<u32> = by_band[k..end].iter().map(|b| b.1).collect();
            // the tiles this band's points read
            let mut need: Vec<u32> = idx.iter().filter_map(|&i| g.pixels_at(pts[i as usize])).flatten().map(|(c, r)| g.tile_of(c, r)).collect();
            need.sort_unstable();
            need.dedup();
            need.retain(|t| !cache.contains_key(t));
            for (t, tile) in self.read_tiles(&need) {
                cache.insert(t, tile.unwrap_or(Tile { w: 0, v: Vec::new() }));
            }
            let value = |col: u32, row: u32| {
                let Some(t) = cache.get(&g.tile_of(col, row)) else { return f32::NAN };
                let (c, r) = (col % g.tile_w, row % g.tile_h);
                t.v.get((r * t.w + c) as usize).copied().unwrap_or(f32::NAN)
            };
            let hs: Vec<f32> = idx.par_iter().map(|&i| g.height(pts[i as usize], value)).collect();
            for (&i, h) in idx.iter().zip(hs) {
                out[i as usize] = h;
            }
            // tiles of this band are not read again: the next band reads its own and the one after
            cache.retain(|t, _| t / g.tiles_across() > band);
            k = end;
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lv95_reference_point() {
        // swisstopo's worked example: 46° 2' 38.87" N, 8° 43' 49.79" E → E 2 699 999.76, N 1 099 999.97
        let p = LatLon::from_deg(46.0 + 2.0 / 60.0 + 38.87 / 3600.0, 8.0 + 43.0 / 60.0 + 49.79 / 3600.0);
        let (e, n) = wgs84_to_lv95(&p);
        assert!((e - 2_699_999.76).abs() < 1.5 && (n - 1_099_999.97).abs() < 1.5, "{e} {n}");
    }
}
