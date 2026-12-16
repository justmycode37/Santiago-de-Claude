//! Build elevation step: walk-graph slopes from layered terrain models ([`crate::layers`]) with kept height stores
//! ([`crate::store`], [`crate::mercator`]).
//! - **Swiss LV95** GeoTIFF: read identically to standalone mode (byte-for-byte identical slopes alone).
//! - **Terrarium tiles** (Mapterhorn PMTiles) for areas unanswered by earlier models.
//! - **Per-region missing terrain**: a region with >50% missing node heights is timed flat and reported in [`Report`];
//!   unreadable models are skipped so later models answer; only if all regions lack heights are slopes omitted.

use crate::bands::{Bands, Collect, Filled, Parts, Rows};
use crate::dem::{Dem, Grid, Terrain};
use crate::layers::{Area, Layer, Layered};
use crate::{mercator, store};
use anyhow::Result;
use kante_core::{io, EdgeSlope, LatLon, WalkGraph};
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// One terrain model in query priority order.
#[derive(Clone, Debug)]
pub enum Model {
    /// swisstopo LV95 GeoTIFF (optional local file, optional URL file, kept store).
    Lv95 { dem: PathBuf, url: PathBuf, kept: PathBuf },
    /// Terrarium PMTiles archive (URL file, kept store, coverage area).
    Terrarium { url: PathBuf, kept: PathBuf, area: Area },
}

/// Region whose missing-terrain threshold is judged independently.
#[derive(Clone, Debug)]
pub struct Region { pub id: String, pub area: Area }

/// Per-region terrain coverage report (`flat`: >50% nodes have `no_height`), per-model report, full report, and outcome.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct RegionReport { pub id: String, pub nodes: usize, pub no_height: usize, pub flat: bool }
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct ModelReport { pub name: String, pub source: String, pub needed: usize, pub kept: usize, pub read: usize, pub tiles: usize, pub missing: usize, pub skipped: Option<String> }
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Report { pub models: Vec<ModelReport>, pub regions: Vec<RegionReport> }
pub struct Outcome { pub edges: Vec<EdgeSlope>, pub stats: crate::SlopeStats, pub source: String }

/// An opened model with its kept heights.
enum Ready { Lv95(store::Store), Merc(mercator::MercStore, Area) }
impl Ready {
    fn layer(&self) -> Layer<'_> {
        match self {
            Ready::Lv95(s) => { let g = &s.grid; Layer { area: Area::Lv95([g.e0, g.n0 - g.px * g.height as f64], [g.e0 + g.px * g.width as f64, g.n0]), terrain: s, off: false } }
            Ready::Merc(s, area) => Layer { area: area.clone(), terrain: s, off: false },
        }
    }
    fn source(&self) -> &str { match self { Ready::Lv95(s) => &s.source, Ready::Merc(s, _) => &s.source } }
}

/// The layers `before` followed by `last`.
fn with<'a>(before: &[Layer<'a>], last: Layer<'a>) -> Layered<'a> { let mut layers = before.to_vec(); layers.push(last); Layered { layers } }
fn read_url(path: &Path) -> Option<String> { std::fs::read_to_string(path).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) }
fn load_old<T: serde::de::DeserializeOwned>(path: &Path, schema: &str, log: &mut dyn FnMut(String)) -> Option<T> {
    path.exists().then(|| io::load(path, schema)).transpose().unwrap_or_else(|e| { log(format!("warning: {e:#}: the heights kept are not used")); None })
}

/// Slopes of `graph` from `models`; `None` (with reason) if no model/region has heights.
pub fn run(graph: &WalkGraph, models: &[Model], regions: &[Region], log: &mut dyn FnMut(String)) -> Result<(Option<Outcome>, Report, Option<String>)> {
    let (mut report, mut ready) = (Report::default(), Vec::<Ready>::new());
    for m in models {
        let before: Vec<Layer> = ready.iter().map(Ready::layer).collect();
        let (rep, got) = match m {
            Model::Lv95 { dem, url, kept } => lv95(graph, &before, dem, url, kept, log)?,
            Model::Terrarium { url, kept, area } => terrarium(graph, &before, url, kept, area, &mut |log| open_tiles(url, log), log)?,
        };
        report.models.push(rep);
        if let Some(s) = got { ready.push(s); }
    }
    if ready.is_empty() {
        let why = report.models.iter().filter_map(|m| m.skipped.clone()).collect::<Vec<_>>().join("; ");
        return Ok((None, report, Some(if why.is_empty() { "no terrain model".into() } else { why })));
    }
    for m in report.models.iter().filter(|m| m.skipped.is_some()) { log(format!("{}: not used: {}", m.name, m.skipped.as_deref().unwrap_or_default())); }
    let source = ready.iter().map(Ready::source).collect::<Vec<_>>().join(" + ");
    let layered = Layered { layers: ready.iter().map(Ready::layer).collect() };
    let terrain: &dyn Terrain = if ready.len() == 1 { layered.layers[0].terrain } else { &layered };

    // Per-region coverage: default to one region per model (whole map if single model).
    let own: Vec<Region> = if ready.len() == 1 {
        vec![Region { id: "all".into(), area: Area::Everywhere }]
    } else {
        ready.iter().enumerate().map(|(i, r)| Region { id: r.source().to_string(), area: if i + 1 == ready.len() { Area::Everywhere } else { r.layer().area } }).collect()
    };
    let regions = if regions.is_empty() { &own[..] } else { regions };
    let release = || { graph.nodes.release(); terrain.release(); };
    let hn = crate::heights_in_parts(terrain, &graph.nodes, &release);
    let mut flat = vec![false; regions.len()];
    for (i, r) in regions.iter().enumerate() {
        let (mut nodes, mut no_height) = (0, 0);
        for (part, h) in graph.nodes.chunks(1 << 22).zip(hn.chunks(1 << 22)) {
            let (n, m) = part.par_iter().zip(h).filter(|(p, _)| r.area.contains(p))
                .fold(|| (0usize, 0usize), |a, (_, h)| (a.0 + 1, a.1 + !h.is_finite() as usize))
                .reduce(|| (0, 0), |a, b| (a.0 + b.0, a.1 + b.1));
            (nodes, no_height) = (nodes + n, no_height + m);
            release();
        }
        flat[i] = no_height * 2 > nodes;
        if flat[i] && nodes > 0 { log(format!("{}: {no_height} of its {nodes} nodes have no height: timed flat", r.id)); }
        report.regions.push(RegionReport { id: r.id.clone(), nodes, no_height, flat: flat[i] });
    }
    drop(hn);
    if report.regions.iter().all(|r| r.flat || r.nodes == 0) {
        let why = format!("{} of the {} nodes have no height", report.regions.iter().map(|r| r.no_height).sum::<usize>(), graph.nodes.len());
        return Ok((None, report, Some(why)));
    }
    let (edges, stats) = if flat.iter().any(|f| *f) { crate::build_with(graph, &Masked { inner: terrain, regions, flat: &flat }, &release) } else { crate::build_with(graph, terrain, &release) };
    Ok((Some(Outcome { edges, stats, source }), report, None))
}

/// Masks heights to NaN only where every region containing the point is flat.
struct Masked<'a> { inner: &'a dyn Terrain, regions: &'a [Region], flat: &'a [bool] }

impl Terrain for Masked<'_> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let mut h = self.inner.heights(pts);
        h.par_iter_mut().zip(pts).for_each(|(h, p)| {
            let mut holding = self.regions.iter().zip(self.flat).filter(|(r, _)| r.area.contains(p)).peekable();
            if holding.peek().is_some() && holding.all(|(_, flat)| *flat) { *h = f32::NAN; }
        });
        h
    }
    fn release(&self) { self.inner.release(); }
}

trait BandSource: Sized {
    type Grid: Copy + Sync + Serialize;
    type Store: serde::de::DeserializeOwned;
    const NAME: &'static str; const SCHEMA: &'static str; const BLOCK_BYTES: usize; const HALF_METRES: bool;
    fn grid(&self) -> Self::Grid;
    fn rows(g: Self::Grid) -> Rows;
    fn pos(g: Self::Grid, p: &LatLon) -> (f64, f64);
    fn keys_in(&self, g: Self::Grid, within: Range<u64>, pts: &[LatLon]) -> Vec<u64>;
    fn fill(&self, keys: &[u64]) -> Result<Filled>;
    fn try_open(&mut self, log: &mut dyn FnMut(String)) -> Option<bool>;
    fn release(&self);
    fn source_id(&self) -> String;
    fn usable_len(&self) -> Option<usize>;
    /// Returns `(reason, save_before_skip)` when too many tiles/heights failed.
    fn check_fail(&self, rep: &ModelReport) -> Option<(String, bool)>;
    fn summary(&self, rep: &ModelReport) -> String;
    fn into_old(self) -> Option<Self::Store>;
}

/// Runs one terrain model band by band ([`crate::bands`]), persists its kept store when changed, and wraps it in [`Ready`].
fn run_model<S: BandSource>(mut src: S, graph: &WalkGraph, kept_path: &Path, area: &Area, wrap: impl FnOnce(S::Store) -> Ready, log: &mut dyn FnMut(String)) -> Result<(ModelReport, Option<Ready>)> {
    // Open remote model lazily on first missing pixel; restart from band 0 if kept store belongs to a different model.
    let mut tried = false;
    let (mut rep, parts, grid) = 'model: loop {
        let grid = src.grid();
        let bands = Bands::new(graph, S::rows(grid), |p| S::pos(grid, p), area, || graph.nodes.release());
        let (mut parts, mut rep) = (Parts::new(kept_path, S::BLOCK_BYTES, S::HALF_METRES)?, ModelReport { name: S::NAME.into(), ..Default::default() });
        for b in 0..bands.len() {
            let keys = bands.keys(graph, b, |within, pts| src.keys_in(grid, within, pts));
            if !keys.is_empty() {
                let mut f = src.fill(&keys)?;
                if f.missing > 0 && !tried {
                    tried = true;
                    if let Some(usable) = src.try_open(log) {
                        if !usable { continue 'model; }
                        f = src.fill(&keys)?;
                    }
                }
                (rep.needed, rep.kept, rep.read, rep.tiles, rep.missing) = (rep.needed + keys.len(), rep.kept + f.kept, rep.read + f.read, rep.tiles + f.tiles, rep.missing + f.missing);
                for (k, v) in f.pairs(&keys) { parts.push(k, v)?; }
            }
            graph.nodes.release();
            src.release();
        }
        break (rep, parts, grid);
    };
    rep.source = src.source_id();
    log(src.summary(&rep));
    let (fail, changed, old) = (src.check_fail(&rep), rep.read > 0 || src.usable_len() != Some(rep.kept), src.into_old());
    if let Some((why, false)) = fail { rep.skipped = Some(why); return Ok((rep, None)); }
    let kept = if changed {
        drop(old); // release mmap before replacing file
        parts.save_store(kept_path, S::SCHEMA, &rep.source, grid)?;
        if fail.is_some() { None } else { Some(io::load(kept_path, S::SCHEMA)?) }
    } else { old };
    if let Some((why, true)) = fail { rep.skipped = Some(why); return Ok((rep, None)); }
    Ok((rep, Some(wrap(kept.expect("unchanged: the store kept")))))
}

fn open_lv95_url(url: &Option<String>, log: &mut dyn FnMut(String)) -> Option<Dem> {
    let u = url.as_deref()?;
    log(format!("reading the terrain model at {u}"));
    Dem::open_url(u).map_err(|e| log(format!("warning: the terrain model at {u} cannot be read ({e:#})"))).ok()
}

struct Lv95Src { old: Option<store::Store>, local: Option<Dem>, remote: Option<Dem>, url: Option<String>, init_grid: Grid }
impl Lv95Src { fn dem(&self) -> Option<&Dem> { self.local.as_ref().or(self.remote.as_ref()) } }

impl BandSource for Lv95Src {
    type Grid = Grid; type Store = store::Store;
    const NAME: &'static str = "swisstopo LV95"; const SCHEMA: &'static str = store::TERRAIN_SCHEMA; const BLOCK_BYTES: usize = 4; const HALF_METRES: bool = false;
    fn grid(&self) -> Grid { let d = self.dem(); d.map(|d| d.grid).or(store::usable(self.old.as_ref(), d).map(|o| o.grid)).unwrap_or(self.init_grid) }
    fn rows(g: Grid) -> Rows { Rows::new(g.width, g.height, g.width.div_ceil(8) as u64, g.tile_h, g.px) }
    fn pos(g: Grid, p: &LatLon) -> (f64, f64) { let (e, n) = crate::dem::wgs84_to_lv95(p); g.pixel(e, n) }
    fn keys_in(&self, g: Grid, within: Range<u64>, pts: &[LatLon]) -> Vec<u64> {
        let c = Collect { keys: Mutex::new(Vec::new()), within, map: |p: &LatLon| g.pixels_at(crate::dem::wgs84_to_lv95(p)).map(|px| px.map(|(c, r)| store::key(&g, c, r))) };
        c.heights(pts);
        c.keys.into_inner().unwrap_or_else(|e| e.into_inner())
    }
    fn fill(&self, keys: &[u64]) -> Result<Filled> { store::fill(keys, self.old.as_ref(), self.dem()).map(|(_, _, f)| f) }
    fn try_open(&mut self, log: &mut dyn FnMut(String)) -> Option<bool> {
        if self.dem().is_some() { return None; }
        let d = open_lv95_url(&self.url, log)?;
        Some(store::usable(self.old.as_ref(), Some(self.remote.insert(d))).is_some())
    }
    fn release(&self) { if let Some(o) = &self.old { o.release(); } }
    fn source_id(&self) -> String { let d = self.dem(); d.map(|d| d.identity()).or(store::usable(self.old.as_ref(), d).map(|o| o.source.clone())).unwrap_or_default() }
    fn usable_len(&self) -> Option<usize> { store::usable(self.old.as_ref(), self.dem()).map(|o| o.len()) }
    fn check_fail(&self, rep: &ModelReport) -> Option<(String, bool)> {
        if let Some(d) = self.dem().filter(|d| d.failed_tiles() > 0) { Some((format!("{} tiles of the terrain model cannot be read", d.failed_tiles()), false)) }
        else if rep.missing * 2 > rep.needed { Some((format!("{} of the {} heights the walks read are missing", rep.missing, rep.needed), false)) }
        else { None }
    }
    fn summary(&self, r: &ModelReport) -> String { format!("the walks read {} heights of the terrain model: {} kept, {} read from {} of its tiles, {} missing", r.needed, r.kept, r.read, r.tiles, r.missing) }
    fn into_old(self) -> Option<Self::Store> { self.old }
}

/// The Swiss model, as the build always read it.
fn lv95(graph: &WalkGraph, before: &[Layer], dem_path: &Path, url_path: &Path, terrain_path: &Path, log: &mut dyn FnMut(String)) -> Result<(ModelReport, Option<Ready>)> {
    if !before.is_empty() { return Ok((ModelReport { name: Lv95Src::NAME.into(), skipped: Some("the Swiss model must come first".into()), ..Default::default() }, None)); }
    let old: Option<store::Store> = load_old(terrain_path, store::TERRAIN_SCHEMA, log);
    let local = dem_path.exists().then(|| Dem::open(dem_path)).transpose().unwrap_or_else(|e| { log(format!("warning: the terrain model {} cannot be read ({e:#})", dem_path.display())); None });
    let (url, mut remote) = (read_url(url_path), None);
    let Some(init_grid) = local.as_ref().map(|d| d.grid).or(old.as_ref().map(|o| o.grid)).or_else(|| open_lv95_url(&url, log).map(|d| remote.insert(d).grid)) else {
        return Ok((ModelReport { name: Lv95Src::NAME.into(), skipped: Some(format!("no terrain model at {} and no heights kept of one (scripts/fetch-data.sh --elevation)", dem_path.display())), ..Default::default() }, None));
    };
    run_model(Lv95Src { old, local, remote, url, init_grid }, graph, terrain_path, &Area::Everywhere, Ready::Lv95, log)
}

/// The Terrarium tiles at the URL in `url_path`.
fn open_tiles(url_path: &Path, log: &mut dyn FnMut(String)) -> Option<mercator::Tiles> {
    let u = read_url(url_path)?;
    log(format!("reading the terrain tiles at {u}"));
    mercator::Tiles::open(crate::pmtiles::Bytes::Url(u.to_string()), 512).map_err(|e| log(format!("warning: the terrain tiles at {u} cannot be read ({e:#})"))).ok()
}

type TileOpener<'a> = &'a mut dyn FnMut(&mut dyn FnMut(String)) -> Option<mercator::Tiles>;

struct MercSrc<'a> { old: Option<mercator::MercStore>, tiles: Option<mercator::Tiles>, before: &'a [Layer<'a>], area: &'a Area, open: TileOpener<'a> }

impl BandSource for MercSrc<'_> {
    type Grid = mercator::MercGrid; type Store = mercator::MercStore;
    const NAME: &'static str = "Terrarium tiles"; const SCHEMA: &'static str = mercator::MERC_SCHEMA; const BLOCK_BYTES: usize = 8; const HALF_METRES: bool = true;
    fn grid(&self) -> mercator::MercGrid { mercator::usable(self.old.as_ref(), self.tiles.as_ref()).map(|o| o.grid).or(self.tiles.as_ref().map(|t| t.grid)).expect("tiles or heights kept") }
    fn rows(g: mercator::MercGrid) -> Rows { let w = g.width().min(u32::MAX as u64) as u32; Rows::new(w, w, g.width() / 8, g.tile, g.pixel_m(&LatLon::from_deg(45.0, 0.0))) }
    fn pos(g: mercator::MercGrid, p: &LatLon) -> (f64, f64) { g.pixel(p) }
    fn keys_in(&self, g: mercator::MercGrid, within: Range<u64>, pts: &[LatLon]) -> Vec<u64> {
        let c = Collect { keys: Mutex::new(Vec::new()), within, map: |p: &LatLon| g.corners(g.pixel(p)).map(|px| px.map(|(c, r)| g.key(c, r))) };
        with(self.before, Layer { area: self.area.clone(), terrain: &c, off: false }).heights(pts);
        c.keys.into_inner().unwrap_or_else(|e| e.into_inner())
    }
    fn fill(&self, keys: &[u64]) -> Result<Filled> { mercator::fill(keys, self.old.as_ref(), self.tiles.as_ref()).map(|(_, _, f)| f) }
    fn try_open(&mut self, log: &mut dyn FnMut(String)) -> Option<bool> {
        if self.tiles.is_some() { return None; }
        let t = (self.open)(log)?;
        Some(mercator::usable(self.old.as_ref(), Some(self.tiles.insert(t))).is_some())
    }
    fn release(&self) { self.before.iter().for_each(|l| l.terrain.release()); if let Some(o) = &self.old { o.release(); } }
    fn source_id(&self) -> String { self.tiles.as_ref().map(|t| t.identity()).or(mercator::usable(self.old.as_ref(), self.tiles.as_ref()).map(|o| o.source.clone())).unwrap_or_default() }
    fn usable_len(&self) -> Option<usize> { mercator::usable(self.old.as_ref(), self.tiles.as_ref()).map(|o| o.len()) }
    fn check_fail(&self, rep: &ModelReport) -> Option<(String, bool)> {
        // >1% failed tiles skips the model after saving fetched heights so retries only fetch failed tiles.
        self.tiles.as_ref().filter(|t| t.failed_tiles() * 100 > rep.tiles.max(1))
            .map(|t| (format!("{} terrain tiles cannot be read ({})", t.failed_tiles(), t.first_error().unwrap_or_default()), true))
    }
    fn summary(&self, r: &ModelReport) -> String { format!("the walks read {} heights of the terrain tiles: {} kept, {} read from {} tiles ({:.0} MB fetched), {} missing", r.needed, r.kept, r.read, r.tiles, self.tiles.as_ref().map_or(0, |t| t.fetched()) as f64 / 1e6, r.missing) }
    fn into_old(self) -> Option<Self::Store> { self.old }
}

/// Terrarium tiles for what earlier models do not answer; `open` opens them.
fn terrarium(graph: &WalkGraph, before: &[Layer], url_path: &Path, kept_path: &Path, area: &Area, open: TileOpener<'_>, log: &mut dyn FnMut(String)) -> Result<(ModelReport, Option<Ready>)> {
    let old: Option<mercator::MercStore> = load_old(kept_path, mercator::MERC_SCHEMA, log);
    let tiles = if old.is_none() {
        let Some(t) = open(log) else {
            return Ok((ModelReport { name: MercSrc::NAME.into(), skipped: Some(format!("no terrain tiles named in {} and no heights kept of them (KANTE_REGIONS=… scripts/fetch-data.sh --elevation)", url_path.display())), ..Default::default() }, None));
        };
        Some(t)
    } else { None };
    run_model(MercSrc { old, tiles, before, area, open }, graph, kept_path, area, |s| Ready::Merc(s, area.clone()), log)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{pt, Gb};
    use kante_core::geo::BBox;
    use kante_core::EdgeKind;

    struct Dir(PathBuf);
    impl Dir {
        fn new(tag: &str) -> Self { let p = std::env::temp_dir().join(format!("kante-bands-{tag}-{}", std::process::id())); let _ = std::fs::remove_dir_all(&p); std::fs::create_dir_all(&p).unwrap(); Dir(p) }
    }
    impl Drop for Dir { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }

    /// Lattice of `n`×`n` roads spaced by `step` m plus one long diagonal and one bridge.
    fn lattice(n: i32, step: f32) -> WalkGraph {
        let (mut b, mut id) = (Gb::new(), std::collections::HashMap::new());
        for i in -n..=n { for j in -n..=n { id.insert((i, j), b.node(i as f32 * step + (j as f32 * 37.0) % 90.0, j as f32 * step)); } }
        for i in -n..=n { for j in -n..=n {
            if i < n { b.edge(id[&(i, j)], id[&(i + 1, j)], EdgeKind::Road, 0); }
            if j < n { b.edge(id[&(i, j)], id[&(i, j + 1)], EdgeKind::Footway, 0); }
        } }
        b.edge(id[&(-n, -n)], id[&(n, n)], EdgeKind::Path, 0);
        b.edge(id[&(-n, n)], id[&(0, 0)], EdgeKind::Road, kante_core::EF_BRIDGE);
        b.done()
    }

    #[test]
    fn the_swiss_store_made_in_bands_is_the_one_made_whole() {
        let (d, g) = (Dir::new("lv95"), lattice(12, 1_000.0));
        let (e0, n0) = crate::dem::wgs84_to_lv95(&pt(-15_000.0, 15_000.0));
        let grid = Grid { e0, n0, px: 500.0, width: 64, height: 60, tile_w: 16, tile_h: 16 };
        let f = |c: u32, r: u32| 500.0 + c as f32 * 3.25 + (r as f32 * 0.7).sin() * 40.0 + 0.125;
        let mut all: Vec<_> = (0..grid.height).flat_map(|r| (0..grid.width).map(move |c| (store::key(&grid, c, r), f(c, r)))).collect();
        all.sort_by_key(|x| x.0);
        let (old, kept) = (store::Store::from_keys("the model".into(), grid, all.into_iter()), d.0.join("raw/dem/terrain.bin"));
        io::save(&kept, store::TERRAIN_SCHEMA, &old).unwrap();
        let keys = store::needed(&g, &grid);
        let whole = store::make(&keys, Some(&old), None).unwrap();
        assert!(whole.changed && whole.missing == 0 && keys.len() > 500);
        io::save(&d.0.join("whole.bin"), store::TERRAIN_SCHEMA, &whole.store).unwrap();
        drop(old);
        let (rep, ready) = lv95(&g, &[], &d.0.join("none.tif"), &d.0.join("none.url"), &kept, &mut |_| {}).unwrap();
        assert_eq!((rep.needed, rep.kept, rep.missing), (keys.len(), keys.len(), 0));
        let Some(Ready::Lv95(s)) = ready else { panic!("no store") };
        assert_eq!(std::fs::read(&kept).unwrap(), std::fs::read(d.0.join("whole.bin")).unwrap());
        assert_eq!(crate::build(&g, &s).0, crate::build(&g, &whole.store).0);
        let t0 = std::fs::metadata(&kept).unwrap().modified().unwrap();
        drop(s);
        let (_, ready) = lv95(&g, &[], &d.0.join("none.tif"), &d.0.join("none.url"), &kept, &mut |_| {}).unwrap();
        assert!(ready.is_some() && std::fs::metadata(&kept).unwrap().modified().unwrap() == t0);
    }

    #[test]
    fn a_point_keeps_its_height_where_a_region_holding_it_has_heights() {
        struct Everywhere;
        impl Terrain for Everywhere { fn heights(&self, pts: &[LatLon]) -> Vec<f32> { vec![500.0; pts.len()] } }
        let regions = [Region { id: "ch".into(), area: Area::BBox(BBox::from_deg(45.8, 5.9, 47.9, 10.5)) }, Region { id: "de".into(), area: Area::BBox(BBox::from_deg(47.2, 5.8, 55.1, 15.1)) }];
        let h = Masked { inner: &Everywhere, regions: &regions, flat: &[true, false] }.heights(&[LatLon::from_deg(46.95, 7.44), LatLon::from_deg(47.66, 9.18), LatLon::from_deg(52.52, 13.40), LatLon::from_deg(50.08, 14.43)]);
        assert!(h[0].is_nan() && &h[1..] == &[500.0, 500.0, 500.0]);
    }

    #[test]
    fn terrarium_stores_made_in_bands_are_those_made_whole() {
        let d = Dir::new("merc");
        struct Corner;
        impl Terrain for Corner { fn heights(&self, pts: &[LatLon]) -> Vec<f32> { pts.iter().map(|p| if p.lat_deg() > pt(0.0, 3_000.0).lat_deg() && p.lon_deg() < pt(-2_000.0, 0.0).lon_deg() { 700.0 } else { f32::NAN }).collect() } }
        let mk_tiles = || {
            let size = 16;
            let f = |tx: u32, ty: u32| move |c: u32, r: u32| 600.0 + ((tx * size + c) % 97) as f32 * 2.5 + ((ty * size + r) as f32 * 0.3).cos() * 30.0 + 0.0078125;
            let t: Vec<_> = (1064..1069).flat_map(|x| (718..723).map(move |y| (x, y))).filter(|&xy| xy != (1066, 721)).map(|(x, y)| ((11u8, x, y), mercator::tests::webp(size, f(x, y)))).collect();
            let mut ts = mercator::Tiles::open(crate::pmtiles::Bytes::Mem(std::sync::Arc::new(crate::pmtiles::tests::archive(&t, crate::pmtiles::TILE_WEBP, 7))), size).unwrap();
            ts.grid.zoom = 11;
            ts
        };
        let (g, t, before, area) = (lattice(14, 1_200.0), mk_tiles(), [Layer { area: Area::BBox(BBox::from_deg(46.0, 6.0, 48.0, 9.0)), terrain: &Corner, off: false }], Area::BBox(BBox::from_deg(46.5, 6.5, 47.5, 8.5)));
        let collect = |graph: &WalkGraph| {
            let c = Collect { keys: Mutex::new(Vec::new()), within: 0..u64::MAX, map: |p: &LatLon| t.grid.corners(t.grid.pixel(p)).map(|px| px.map(|(c, r)| t.grid.key(c, r))) };
            crate::build(graph, &with(&before, Layer { area: area.clone(), terrain: &c, off: false }));
            let mut k = c.keys.into_inner().unwrap(); k.sort_unstable(); k.dedup(); k
        };
        let (keys, kept_m, url) = (collect(&g), d.0.join("raw/de/dem/terrain.bin"), d.0.join("raw/de/dem/URL"));
        let (whole_s, whole, _) = mercator::tests::make(&keys, None, Some(&t)).unwrap();
        assert!(whole.missing > 0 && whole.read > 1000 && whole.tiles > 10, "{} {} {}", whole.missing, whole.read, whole.tiles);
        io::save(&d.0.join("whole_m.bin"), mercator::MERC_SCHEMA, &whole_s).unwrap();
        let (rep, ready) = terrarium(&g, &before, &url, &kept_m, &area, &mut |_| Some(mk_tiles()), &mut |_| {}).unwrap();
        assert_eq!((rep.needed, rep.read, rep.tiles, rep.missing), (keys.len(), whole.read, whole.tiles, whole.missing));
        let Some(Ready::Merc(s, _)) = ready else { panic!("no store") };
        assert_eq!(std::fs::read(&kept_m).unwrap(), std::fs::read(d.0.join("whole_m.bin")).unwrap());
        let layered = |s| with(&before, Layer { area: area.clone(), terrain: s, off: false });
        assert_eq!(crate::build(&g, &layered(&s)).0, crate::build(&g, &layered(&whole_s)).0);
        drop(s);
        // Smaller map reuses kept store and leaves no temporary .part files behind.
        let small = lattice(5, 1_200.0);
        let (keys, old): (_, mercator::MercStore) = (collect(&small), io::load(&kept_m, mercator::MERC_SCHEMA).unwrap());
        let (again_s, again, ch) = mercator::tests::make(&keys, Some(&old), Some(&t)).unwrap();
        assert!(ch && again.read == 0 && again.kept == keys.len() - again.missing);
        io::save(&d.0.join("small.bin"), mercator::MERC_SCHEMA, &again_s).unwrap();
        drop(old);
        let (rep, ready) = terrarium(&small, &before, &url, &kept_m, &area, &mut |_| Some(mk_tiles()), &mut |_| {}).unwrap();
        assert_eq!((rep.kept, rep.read, ready.is_some()), (again.kept, 0, true));
        drop(ready);
        assert_eq!(std::fs::read(&kept_m).unwrap(), std::fs::read(d.0.join("small.bin")).unwrap());
        assert_eq!(std::fs::read_dir(kept_m.parent().unwrap()).unwrap().count(), 1);
    }
}
