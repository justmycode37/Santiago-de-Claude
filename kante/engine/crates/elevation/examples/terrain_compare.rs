//! Compares the heights of a Terrarium tile archive (Mapterhorn's `planet.pmtiles`) with a reference terrain model
//! over a town, and counts the bytes the archive's tiles of the town take:
//!
//! `cargo run --release -p kante-elevation --example terrain_compare -- ARCHIVE_URL TOWN REFERENCE`
//!
//! - TOWN: `south,west,north,east` in degrees.
//! - REFERENCE: `nrw:INDEX.xml` (North Rhine-Westphalia's 1 m model, 1 km GeoTIFFs in EPSG:25832, named in the
//!   index of `https://www.opengeodata.nrw.de/produkte/geobasis/hm/dgm1_tiff/dgm1_tiff/`) or `bev:URL` (BEV's
//!   `DGM_R5.tif`, one GeoTIFF in EPSG:31287), both read in ranges.
//!
//! Heights at a grid of points over the town, and grades over 20 m east and north of each.
use anyhow::{bail, Context, Result};
use kante_core::proj::Crs;
use kante_core::LatLon;
use kante_elevation::http::Ranges;
use kante_elevation::mercator::{MercGrid, Tiles};
use kante_elevation::pmtiles::Bytes;
use std::collections::HashMap;
use tiff::decoder::{Decoder, DecodingResult};
use tiff::tags::Tag;

/// One GeoTIFF read in ranges.
struct Geo {
    d: Decoder<Ranges>,
    e0: f64,
    n0: f64,
    px: f64,
    w: u32,
    h: u32,
    tw: u32,
    th: u32,
    tiles: HashMap<u32, Vec<f32>>,
    nodata: Option<f32>,
}

impl Geo {
    fn open(url: &str, nodata: Option<f32>) -> Result<Geo> {
        let mut d = Decoder::new(Ranges::open(url)?)?;
        let (w, h) = d.dimensions()?;
        let scale = d.get_tag_f64_vec(Tag::ModelPixelScaleTag)?;
        let tie = d.get_tag_f64_vec(Tag::ModelTiepointTag)?;
        let (tw, th) = d.chunk_dimensions();
        Ok(Geo { d, e0: tie[3] - tie[0] * scale[0], n0: tie[4] + tie[1] * scale[1], px: scale[0], w, h, tw, th, tiles: HashMap::new(), nodata })
    }

    fn value(&mut self, c: u32, r: u32) -> f32 {
        if c >= self.w || r >= self.h {
            return f32::NAN;
        }
        let across = self.w.div_ceil(self.tw);
        let t = (r / self.th) * across + c / self.tw;
        if !self.tiles.contains_key(&t) {
            let v = match self.d.read_chunk(t) {
                Ok(DecodingResult::F32(v)) => v,
                _ => Vec::new(),
            };
            self.tiles.insert(t, v);
        }
        let (cw, _) = self.d.chunk_data_dimensions(t);
        let v = self.tiles[&t].get(((r % self.th) * cw + c % self.tw) as usize).copied().unwrap_or(f32::NAN);
        if Some(v) == self.nodata || !(-500.0..9000.0).contains(&v) {
            f32::NAN
        } else {
            v
        }
    }

    /// Bilinear between pixel centres (pixels are areas, the tie point their corner).
    fn height(&mut self, e: f64, n: f64) -> f32 {
        let (x, y) = ((e - self.e0) / self.px - 0.5, (self.n0 - n) / self.px - 0.5);
        if x < 0.0 || y < 0.0 {
            return f32::NAN;
        }
        let (c, r) = (x.floor() as u32, y.floor() as u32);
        let (fx, fy) = ((x - x.floor()) as f32, (y - y.floor()) as f32);
        let v = [self.value(c, r), self.value(c + 1, r), self.value(c, r + 1), self.value(c + 1, r + 1)];
        let w = [(1.0 - fx) * (1.0 - fy), fx * (1.0 - fy), (1.0 - fx) * fy, fx * fy];
        let (s, ws) = v.iter().zip(w).filter(|(h, _)| h.is_finite()).fold((0.0, 0.0), |(s, ws), (h, w)| (s + h * w, ws + w));
        if ws > 0.5 {
            s / ws
        } else {
            f32::NAN
        }
    }
}

enum Reference {
    /// NRW's 1 km tiles by (east km, north km); their file names.
    Nrw(HashMap<(u32, u32), String>, HashMap<(u32, u32), Option<Geo>>),
    Bev(Geo),
}

impl Reference {
    fn height(&mut self, p: &LatLon) -> f32 {
        match self {
            Reference::Nrw(names, open) => {
                let (e, n) = Crs::EtrsUtm(32).from_wgs84(p);
                let k = ((e / 1000.0).floor() as u32, (n / 1000.0).floor() as u32);
                let g = open.entry(k).or_insert_with(|| {
                    let name = names.get(&k)?;
                    Geo::open(&format!("https://www.opengeodata.nrw.de/produkte/geobasis/hm/dgm1_tiff/dgm1_tiff/{name}"), None).map_err(|e| eprintln!("{name}: {e:#}")).ok()
                });
                g.as_mut().map_or(f32::NAN, |g| g.height(e, n))
            }
            Reference::Bev(g) => {
                let (e, n) = Crs::MgiLambert.from_wgs84(p);
                g.height(e, n)
            }
        }
    }
}

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 4 {
        bail!("usage: terrain_compare ARCHIVE_URL south,west,north,east nrw:INDEX.xml|bev:URL");
    }
    let b: Vec<f64> = args[2].split(',').map(|s| s.trim().parse()).collect::<Result<_, _>>().context("TOWN")?;
    let (s, w, n, e) = (b[0], b[1], b[2], b[3]);
    let mut reference = if let Some(index) = args[3].strip_prefix("nrw:") {
        let xml = std::fs::read_to_string(index)?;
        let mut names = HashMap::new();
        for part in xml.split("name=\"").skip(1) {
            let name = part.split('"').next().unwrap_or("");
            let f: Vec<&str> = name.split('_').collect();
            if f.len() >= 4 && f[0] == "dgm1" && f[1] == "32" {
                if let (Ok(ek), Ok(nk)) = (f[2].parse::<u32>(), f[3].parse::<u32>()) {
                    names.insert((ek, nk), name.to_string());
                }
            }
        }
        Reference::Nrw(names, HashMap::new())
    } else if let Some(url) = args[3].strip_prefix("bev:") {
        Reference::Bev(Geo::open(url, Some(0.0))?)
    } else {
        bail!("REFERENCE: nrw:INDEX.xml or bev:URL");
    };

    // ---- the archive's tiles over the town: all of them, to count their bytes
    let tiles = Tiles::open(Bytes::Url(args[1].clone()), 512)?;
    let g: MercGrid = tiles.grid;
    let dir_bytes = tiles.fetched();
    let (x0, y0) = g.pixel(&LatLon::from_deg(n, w));
    let (x1, y1) = g.pixel(&LatLon::from_deg(s, e));
    let t = g.tile as f64;
    let need: Vec<(u32, u32)> = ((x0 / t).floor() as u32..=(x1 / t).floor() as u32).flat_map(|x| ((y0 / t).floor() as u32..=(y1 / t).floor() as u32).map(move |y| (x, y))).collect();
    let t0 = std::time::Instant::now();
    let got: HashMap<(u32, u32), Vec<f32>> = tiles.read_many(&need).into_iter().filter_map(|(k, v)| v.map(|v| (k, v))).collect();
    let secs = t0.elapsed().as_secs_f64();
    let tile_bytes = tiles.fetched() - dir_bytes;
    // the tiles' area: their pixels' sizes at the town's latitude
    let mid = LatLon::from_deg((s + n) / 2.0, (w + e) / 2.0);
    let km2_tiles = need.len() as f64 * (g.pixel_m(&mid) * t / 1000.0).powi(2);
    let km2_town = (n - s) * 111.2 * (e - w) * 111.2 * mid.lat_deg().to_radians().cos();
    println!(
        "{} tiles ({} read, {} failed{}), {:.1} MB, {:.0} kB a tile, {:.0} kB per km² ({:.1} km² of tiles, the town {:.1} km²); directories {:.0} kB; {:.1} s; pixel {:.1} m",
        need.len(),
        got.len(),
        tiles.failed_tiles(),
        tiles.first_error().map(|e| format!(": {e}")).unwrap_or_default(),
        tile_bytes as f64 / 1e6,
        tile_bytes as f64 / 1e3 / need.len() as f64,
        tile_bytes as f64 / 1e3 / km2_tiles,
        km2_tiles,
        km2_town,
        dir_bytes as f64 / 1e3,
        secs,
        g.pixel_m(&mid)
    );
    // heights with the pixels as areas (centres at +½) and, to check, as points
    let value = |c: u32, r: u32| got.get(&(c / g.tile, r / g.tile)).map_or(f32::NAN, |v| v[((r % g.tile) * g.tile + c % g.tile) as usize]);
    let ours = |p: &LatLon, shift: f64| {
        let (x, y) = g.pixel(p);
        let (x, y) = (x + shift, y + shift);
        let (c, r) = (x.floor() as u32, y.floor() as u32);
        let (fx, fy) = ((x - x.floor()) as f32, (y - y.floor()) as f32);
        let v = [value(c, r), value(c + 1, r), value(c, r + 1), value(c + 1, r + 1)];
        let wt = [(1.0 - fx) * (1.0 - fy), fx * (1.0 - fy), (1.0 - fx) * fy, fx * fy];
        let (s, ws) = v.iter().zip(wt).filter(|(h, _)| h.is_finite()).fold((0.0, 0.0), |(s, ws), (h, w)| (s + h * w, ws + w));
        if ws > 0.5 {
            s / ws
        } else {
            f32::NAN
        }
    };
    const K: usize = 8;
    let mut rows: Vec<[f32; 6]> = Vec::new();
    for i in 0..K {
        for j in 0..K {
            let p = LatLon::from_deg(s + (n - s) * (i as f64 + 0.5) / K as f64, w + (e - w) * (j as f64 + 0.5) / K as f64);
            let pe = LatLon::from_deg(p.lat_deg(), p.lon_deg() + 20.0 / (111_320.0 * p.lat_deg().to_radians().cos()));
            let pn = LatLon::from_deg(p.lat_deg() + 20.0 / 111_320.0, p.lon_deg());
            let (r, re, rn) = (reference.height(&p), reference.height(&pe), reference.height(&pn));
            let (m, me, mn) = (ours(&p, 0.0), ours(&pe, 0.0), ours(&pn, 0.0));
            let mp = ours(&p, 0.5);
            if [r, re, rn, m, me, mn].iter().all(|h| h.is_finite()) {
                rows.push([r, m, (re - r) / 20.0 - (me - m) / 20.0, (rn - r) / 20.0 - (mn - m) / 20.0, mp, (re - r).abs().max((rn - r).abs()) / 20.0]);
            }
        }
    }
    if rows.is_empty() {
        bail!("no point with both heights");
    }
    report("all", &rows);
    report("where the reference is under 15 % steep", &rows.iter().copied().filter(|r| r[5] < 0.15).collect::<Vec<_>>());
    Ok(())
}

fn report(what: &str, rows: &[[f32; 6]]) {
    if rows.is_empty() {
        return;
    }
    let stat = |mut v: Vec<f32>| {
        v.sort_by(|a, b| a.total_cmp(b));
        let mean = v.iter().sum::<f32>() / v.len() as f32;
        (mean, v[v.len() / 2], v[v.len() * 9 / 10], *v.last().unwrap())
    };
    let d: Vec<f32> = rows.iter().map(|r| r[1] - r[0]).collect();
    let bias = d.iter().sum::<f32>() / d.len() as f32;
    let (_, med, p90, max) = stat(d.iter().map(|x| x.abs()).collect());
    let rmse = (d.iter().map(|x| x * x).sum::<f32>() / d.len() as f32).sqrt();
    let (_, gmed, gp90, gmax) = stat(rows.iter().flat_map(|r| [r[2].abs() * 100.0, r[3].abs() * 100.0]).collect());
    let dp: Vec<f32> = rows.iter().map(|r| r[4] - r[0]).collect();
    let rmse_p = (dp.iter().map(|x| x * x).sum::<f32>() / dp.len() as f32).sqrt();
    let (steep_mean, ..) = stat(rows.iter().map(|r| r[5] * 100.0).collect());
    println!(
        "{what}: {} points: height − reference: mean {:+.2} m, |·| median {:.2}, p90 {:.2}, max {:.2}, RMSE {:.2} m (pixels as points instead: RMSE {:.2} m); grade over 20 m: |error| median {:.2} %, p90 {:.2} %, max {:.2} % (the reference's steepest grade at a point: mean {:.1} %)",
        rows.len(),
        bias,
        med,
        p90,
        max,
        rmse,
        rmse_p,
        gmed,
        gp90,
        gmax,
        steep_mean
    );
}
