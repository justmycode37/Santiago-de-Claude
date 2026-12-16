//! The build's elevation step: the slopes of the walk graph from one terrain model or several, each for its part of
//! the map ([`crate::layers`]), with the heights the walks read kept beside each model ([`crate::store`],
//! [`crate::mercator`]).
//!
//! - **The Swiss model** (swisstopo's LV95 GeoTIFF: a file, its URL, the heights kept) is read exactly as before;
//!   alone (Switzerland's configuration) its slopes are those it always gave, byte for byte.
//! - **Terrarium tiles** (Mapterhorn) for everything the models before them do not answer.
//! - **Missing terrain is per region**: a region most of whose nodes have no height is timed flat as a whole and
//!   said so in the [`Report`]; the others keep their slopes. A model that cannot be read is skipped (its points are
//!   asked of the next). Only when no region has heights are there no slopes at all.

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

/// One terrain model of the configuration, in the order they are asked.
#[derive(Clone, Debug)]
pub enum Model {
    /// swisstopo's model: the GeoTIFF (optional), the file holding its URL (optional), the heights kept.
    Lv95 { dem: PathBuf, url: PathBuf, kept: PathBuf },
    /// Terrarium tiles in a PMTiles archive: the file holding its URL, the heights kept; asked where `area` holds.
    Terrarium { url: PathBuf, kept: PathBuf, area: Area },
}

/// A part of the map whose missing terrain is judged on its own.
#[derive(Clone, Debug)]
pub struct Region {
    pub id: String,
    pub area: Area,
}

/// What one region got.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct RegionReport {
    pub id: String,
    pub nodes: usize,
    /// Nodes without a height (no model answers there).
    pub no_height: usize,
    /// Timed flat: most of its nodes have no height.
    pub flat: bool,
}

/// What one model gave.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct ModelReport {
    pub name: String,
    pub source: String,
    /// Heights the walks read of it: kept from before, read from its tiles now (from how many), missing.
    pub needed: usize,
    pub kept: usize,
    pub read: usize,
    pub tiles: usize,
    pub missing: usize,
    /// Why it is not used, when it is not.
    pub skipped: Option<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Report {
    pub models: Vec<ModelReport>,
    pub regions: Vec<RegionReport>,
}

pub struct Outcome {
    pub edges: Vec<EdgeSlope>,
    pub stats: crate::SlopeStats,
    /// The models' identities, " + " between them.
    pub source: String,
}

/// A model opened, with the heights the walks read.
enum Ready {
    Lv95(store::Store),
    Merc(mercator::MercStore, Area),
}

impl Ready {
    fn layer(&self) -> Layer<'_> {
        match self {
            Ready::Lv95(s) => {
                let g = &s.grid;
                let area = Area::Lv95([g.e0, g.n0 - g.px * g.height as f64], [g.e0 + g.px * g.width as f64, g.n0]);
                Layer { area, terrain: s, off: false }
            }
            Ready::Merc(s, area) => Layer { area: area.clone(), terrain: s, off: false },
        }
    }

    fn source(&self) -> &str {
        match self {
            Ready::Lv95(s) => &s.source,
            Ready::Merc(s, _) => &s.source,
        }
    }
}

/// What a model's bands found, summed.
#[derive(Default)]
struct Sums {
    needed: usize,
    kept: usize,
    read: usize,
    tiles: usize,
    missing: usize,
}

impl Sums {
    fn add(&mut self, needed: usize, f: &Filled) {
        self.needed += needed;
        self.kept += f.kept;
        self.read += f.read;
        self.tiles += f.tiles;
        self.missing += f.missing;
    }
}

/// The layers `before` and `last` after them.
fn with<'a>(before: &[Layer<'a>], last: Layer<'a>) -> Layered<'a> {
    let mut layers = before.to_vec();
    layers.push(last);
    Layered { layers }
}

fn read_url(path: &Path) -> Option<String> {
    std::fs::read_to_string(path).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn load_old<T: serde::de::DeserializeOwned>(path: &Path, schema: &str, log: &mut dyn FnMut(String)) -> Option<T> {
    path.exists().then(|| io::load(path, schema)).transpose().unwrap_or_else(|e| {
        log(format!("warning: {e:#}: the heights kept are not used"));
        None
    })
}

/// The slopes of `graph` from `models`; `None` (with why) when there are none: no model, or none with heights.
/// `regions` (none: the whole map is one) are judged apart.
pub fn run(graph: &WalkGraph, models: &[Model], regions: &[Region], log: &mut dyn FnMut(String)) -> Result<(Option<Outcome>, Report, Option<String>)> {
    let mut report = Report::default();
    let mut ready: Vec<Ready> = Vec::new();
    for m in models {
        let before: Vec<Layer> = ready.iter().map(Ready::layer).collect();
        let (rep, got) = match m {
            Model::Lv95 { dem, url, kept } => lv95(graph, &before, dem, url, kept, log)?,
            Model::Terrarium { url, kept, area } => terrarium(graph, &before, url, kept, area, &mut |log| open_tiles(url, log), log)?,
        };
        report.models.push(rep);
        if let Some(s) = got {
            ready.push(s);
        }
    }
    if ready.is_empty() {
        let why = report.models.iter().filter_map(|m| m.skipped.clone()).collect::<Vec<_>>().join("; ");
        return Ok((None, report, Some(if why.is_empty() { "no terrain model".into() } else { why })));
    }
    // (a model left out while others answer: said here, its regions then timed flat below)
    for m in report.models.iter().filter(|m| m.skipped.is_some()) {
        log(format!("{}: not used: {}", m.name, m.skipped.as_deref().unwrap_or_default()));
    }
    let source = ready.iter().map(Ready::source).collect::<Vec<_>>().join(" + ");
    let layered = Layered { layers: ready.iter().map(Ready::layer).collect() };
    // one model: asked directly, as it always was
    let terrain: &dyn Terrain = if ready.len() == 1 { layered.layers[0].terrain } else { &layered };

    // ---- per region: how many of its nodes have a height
    // (no regions given: one a model, its area, the last everything left; one model: the whole map)
    let own: Vec<Region> = if ready.len() == 1 {
        vec![Region { id: "all".into(), area: Area::Everywhere }]
    } else {
        ready
            .iter()
            .enumerate()
            .map(|(i, r)| Region { id: r.source().to_string(), area: if i + 1 == ready.len() { Area::Everywhere } else { r.layer().area } })
            .collect()
    };
    let regions = if regions.is_empty() { &own[..] } else { regions };
    // (the graph and the heights kept are mapped: the pages read are let go a part of the map at a time)
    let release = || {
        graph.nodes.release();
        terrain.release();
    };
    let hn = crate::heights_in_parts(terrain, &graph.nodes, &release);
    // a region is judged on every node its area holds: where areas overlap (the boxes round neighbours do), a node
    // counts in each of them
    let mut flat = vec![false; regions.len()];
    for (i, r) in regions.iter().enumerate() {
        let (mut nodes, mut no_height) = (0, 0);
        for (part, h) in graph.nodes.chunks(1 << 22).zip(hn.chunks(1 << 22)) {
            let (n, m) = part
                .par_iter()
                .zip(h)
                .filter(|(p, _)| r.area.contains(p))
                .fold(|| (0usize, 0usize), |a, (_, h)| (a.0 + 1, a.1 + !h.is_finite() as usize))
                .reduce(|| (0, 0), |a, b| (a.0 + b.0, a.1 + b.1));
            nodes += n;
            no_height += m;
            release();
        }
        flat[i] = no_height * 2 > nodes;
        if flat[i] && nodes > 0 {
            log(format!("{}: {no_height} of its {nodes} nodes have no height: timed flat", r.id));
        }
        report.regions.push(RegionReport { id: r.id.clone(), nodes, no_height, flat: flat[i] });
    }
    drop(hn);
    if report.regions.iter().all(|r| r.flat || r.nodes == 0) {
        let why = format!("{} of the {} nodes have no height", report.regions.iter().map(|r| r.no_height).sum::<usize>(), graph.nodes.len());
        return Ok((None, report, Some(why)));
    }
    // ---- the slopes, the flat regions' nodes without heights
    let (edges, stats) = if flat.iter().any(|f| *f) {
        let masked = Masked { inner: terrain, regions, flat: &flat };
        crate::build_with(graph, &masked, &release)
    } else {
        crate::build_with(graph, terrain, &release)
    };
    Ok((Some(Outcome { edges, stats, source }), report, None))
}

/// Heights but where every region whose area holds the point is timed flat: a point takes the height of the first
/// region holding it that has heights.
struct Masked<'a> {
    inner: &'a dyn Terrain,
    regions: &'a [Region],
    flat: &'a [bool],
}

impl Terrain for Masked<'_> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let mut h = self.inner.heights(pts);
        h.par_iter_mut().zip(pts).for_each(|(h, p)| {
            let mut holding = self.regions.iter().zip(self.flat).filter(|(r, _)| r.area.contains(p)).peekable();
            if holding.peek().is_some() && holding.all(|(_, flat)| *flat) {
                *h = f32::NAN;
            }
        });
        h
    }

    fn release(&self) {
        self.inner.release();
    }
}

trait BandSource {
    type Grid: Copy + Sync;
    fn grid(&self) -> Self::Grid;
    fn rows(g: Self::Grid) -> Rows;
    fn pos(g: Self::Grid, p: &LatLon) -> (f64, f64);
    fn keys_in(&self, g: Self::Grid, within: Range<u64>, pts: &[LatLon]) -> Vec<u64>;
    fn fill(&self, keys: &[u64]) -> Result<Filled>;
    fn try_open(&mut self, log: &mut dyn FnMut(String)) -> Option<bool>;
    fn release(&self);
}

fn run_bands<S: BandSource>(
    src: &mut S,
    graph: &WalkGraph,
    kept: &Path,
    block_bytes: usize,
    half_metres: bool,
    area: &Area,
    log: &mut dyn FnMut(String),
) -> Result<(Sums, Parts, S::Grid)> {
    // band by band ([`crate::bands`]); the model at its URL opened when the first pixels are missing that nothing
    // else has, and the bands made again from the first if the heights kept are not of that model
    let mut tried = false;
    'model: loop {
        let grid = src.grid();
        let bands = Bands::new(graph, S::rows(grid), |p| S::pos(grid, p), area, || graph.nodes.release());
        let mut parts = Parts::new(kept, block_bytes, half_metres)?;
        let mut sums = Sums::default();
        for b in 0..bands.len() {
            let keys = bands.keys(graph, b, |within, pts| src.keys_in(grid, within, pts));
            if keys.is_empty() {
                graph.nodes.release();
                src.release();
                continue;
            }
            let mut f = src.fill(&keys)?;
            // pixels a new map reads beside those kept: from the model at its URL
            if f.missing > 0 && !tried {
                tried = true;
                if let Some(usable) = src.try_open(log) {
                    if !usable {
                        continue 'model;
                    }
                    f = src.fill(&keys)?;
                }
            }
            sums.add(keys.len(), &f);
            for (k, v) in f.pairs(&keys) {
                parts.push(k, v)?;
            }
            // (the pages of the mapped files read let go after each band)
            graph.nodes.release();
            src.release();
        }
        return Ok((sums, parts, grid));
    }
}

fn open_lv95_url(url: &Option<String>, log: &mut dyn FnMut(String)) -> Option<Dem> {
    let u = url.as_deref()?;
    log(format!("reading the terrain model at {u}"));
    Dem::open_url(u).map_err(|e| log(format!("warning: the terrain model at {u} cannot be read ({e:#})"))).ok()
}

struct Lv95Src<'a> {
    old: Option<&'a store::Store>,
    local: Option<&'a Dem>,
    remote: Option<Dem>,
    url: Option<String>,
    init_grid: Grid,
}

impl BandSource for Lv95Src<'_> {
    type Grid = Grid;

    fn grid(&self) -> Grid {
        let d = self.local.or(self.remote.as_ref());
        d.map(|d| d.grid).or(store::usable(self.old, d).map(|o| o.grid)).unwrap_or(self.init_grid)
    }

    fn rows(g: Grid) -> Rows {
        Rows::new(g.width, g.height, g.width.div_ceil(8) as u64, g.tile_h, g.px)
    }

    fn pos(g: Grid, p: &LatLon) -> (f64, f64) {
        let (e, n) = crate::dem::wgs84_to_lv95(p);
        g.pixel(e, n)
    }

    fn keys_in(&self, g: Grid, within: Range<u64>, pts: &[LatLon]) -> Vec<u64> {
        let c = Collect {
            keys: Mutex::new(Vec::new()),
            within,
            map: |p: &LatLon| g.pixels_at(crate::dem::wgs84_to_lv95(p)).map(|px| px.map(|(c, r)| store::key(&g, c, r))),
        };
        c.heights(pts);
        c.keys.into_inner().unwrap_or_else(|e| e.into_inner())
    }

    fn fill(&self, keys: &[u64]) -> Result<Filled> {
        store::fill(keys, self.old, self.local.or(self.remote.as_ref())).map(|(_, _, f)| f)
    }

    fn try_open(&mut self, log: &mut dyn FnMut(String)) -> Option<bool> {
        if self.local.is_some() || self.remote.is_some() {
            return None;
        }
        let d = open_lv95_url(&self.url, log)?;
        let ok = store::usable(self.old, Some(&d)).is_some();
        self.remote = Some(d);
        Some(ok)
    }

    fn release(&self) {
        if let Some(o) = self.old {
            o.release();
        }
    }
}

/// The Swiss model, as the build always read it.
fn lv95(
    graph: &WalkGraph,
    before: &[Layer],
    dem_path: &Path,
    url_path: &Path,
    terrain_path: &Path,
    log: &mut dyn FnMut(String),
) -> Result<(ModelReport, Option<Ready>)> {
    let mut rep = ModelReport { name: "swisstopo LV95".into(), ..Default::default() };
    if !before.is_empty() {
        // (only ever first: the area it is asked in is its own grid)
        rep.skipped = Some("the Swiss model must come first".into());
        return Ok((rep, None));
    }
    // the heights kept, the model as a file, the model's URL: each optional, and one that cannot be read is said, not a
    // reason to stop the build
    let old: Option<store::Store> = load_old(terrain_path, store::TERRAIN_SCHEMA, log);
    let local = dem_path.exists().then(|| Dem::open(dem_path)).transpose().unwrap_or_else(|e| {
        log(format!("warning: the terrain model {} cannot be read ({e:#})", dem_path.display()));
        None
    });
    let url = read_url(url_path);
    let mut remote = None;
    let init_grid = match local.as_ref().map(|d| d.grid).or(old.as_ref().map(|o| o.grid)) {
        Some(g) => g,
        None => match open_lv95_url(&url, log) {
            Some(d) => remote.insert(d).grid,
            None => {
                rep.skipped = Some(format!(
                    "no terrain model at {} and no heights kept of one (scripts/fetch-data.sh --elevation)",
                    dem_path.display()
                ));
                return Ok((rep, None));
            }
        },
    };
    let mut src = Lv95Src { old: old.as_ref(), local: local.as_ref(), remote, url, init_grid };
    let (sums, parts, grid) = run_bands(&mut src, graph, terrain_path, 4, false, &Area::Everywhere, log)?;
    let dem = local.as_ref().or(src.remote.as_ref());
    let source = dem.map(|d| d.identity()).or(store::usable(old.as_ref(), dem).map(|o| o.source.clone())).unwrap_or_default();
    log(format!(
        "the walks read {} heights of the terrain model: {} kept, {} read from {} of its tiles, {} missing",
        sums.needed, sums.kept, sums.read, sums.tiles, sums.missing
    ));
    (rep.needed, rep.kept, rep.read, rep.tiles, rep.missing) = (sums.needed, sums.kept, sums.read, sums.tiles, sums.missing);
    rep.source = source.clone();
    if let Some(d) = dem.filter(|d| d.failed_tiles() > 0) {
        rep.skipped = Some(format!("{} tiles of the terrain model cannot be read", d.failed_tiles()));
        return Ok((rep, None));
    }
    if sums.missing * 2 > sums.needed {
        rep.skipped = Some(format!("{} of the {} heights the walks read are missing", sums.missing, sums.needed));
        return Ok((rep, None));
    }
    let changed = sums.read > 0 || store::usable(old.as_ref(), dem).is_none_or(|o| o.len() != sums.kept);
    drop(src);
    let kept = if changed {
        // (the store read is mapped: let go before it is replaced)
        drop(old);
        parts.save_store(terrain_path, store::TERRAIN_SCHEMA, &source, grid)?;
        io::load(terrain_path, store::TERRAIN_SCHEMA)?
    } else {
        old.expect("unchanged: the store kept")
    };
    Ok((rep, Some(Ready::Lv95(kept))))
}

/// The Terrarium tiles at the URL in `url_path`.
fn open_tiles(url_path: &Path, log: &mut dyn FnMut(String)) -> Option<mercator::Tiles> {
    let u = read_url(url_path)?;
    log(format!("reading the terrain tiles at {u}"));
    mercator::Tiles::open(crate::pmtiles::Bytes::Url(u.to_string()), 512)
        .map_err(|e| log(format!("warning: the terrain tiles at {u} cannot be read ({e:#})")))
        .ok()
}

type TileOpener<'a> = &'a mut dyn FnMut(&mut dyn FnMut(String)) -> Option<mercator::Tiles>;

struct MercSrc<'a> {
    old: Option<&'a mercator::MercStore>,
    tiles: Option<mercator::Tiles>,
    before: &'a [Layer<'a>],
    area: &'a Area,
    open: TileOpener<'a>,
}

impl BandSource for MercSrc<'_> {
    type Grid = mercator::MercGrid;

    fn grid(&self) -> mercator::MercGrid {
        mercator::usable(self.old, self.tiles.as_ref())
            .map(|o| o.grid)
            .or(self.tiles.as_ref().map(|t| t.grid))
            .expect("tiles or heights kept")
    }

    fn rows(g: mercator::MercGrid) -> Rows {
        let w = g.width().min(u32::MAX as u64) as u32;
        Rows::new(w, w, g.width() / 8, g.tile, g.pixel_m(&LatLon::from_deg(45.0, 0.0)))
    }

    fn pos(g: mercator::MercGrid, p: &LatLon) -> (f64, f64) {
        g.pixel(p)
    }

    fn keys_in(&self, g: mercator::MercGrid, within: Range<u64>, pts: &[LatLon]) -> Vec<u64> {
        let c = Collect {
            keys: Mutex::new(Vec::new()),
            within,
            map: |p: &LatLon| g.corners(g.pixel(p)).map(|px| px.map(|(c, r)| g.key(c, r))),
        };
        with(self.before, Layer { area: self.area.clone(), terrain: &c, off: false }).heights(pts);
        c.keys.into_inner().unwrap_or_else(|e| e.into_inner())
    }

    fn fill(&self, keys: &[u64]) -> Result<Filled> {
        mercator::fill(keys, self.old, self.tiles.as_ref()).map(|(_, _, f)| f)
    }

    fn try_open(&mut self, log: &mut dyn FnMut(String)) -> Option<bool> {
        if self.tiles.is_some() {
            return None;
        }
        let t = (self.open)(log)?;
        let ok = mercator::usable(self.old, Some(&t)).is_some();
        self.tiles = Some(t);
        Some(ok)
    }

    fn release(&self) {
        for l in self.before {
            l.terrain.release();
        }
        if let Some(o) = self.old {
            o.release();
        }
    }
}

/// Terrarium tiles for what the models before do not answer; `open` opens them.
fn terrarium(
    graph: &WalkGraph,
    before: &[Layer],
    url_path: &Path,
    kept_path: &Path,
    area: &Area,
    open: TileOpener<'_>,
    log: &mut dyn FnMut(String),
) -> Result<(ModelReport, Option<Ready>)> {
    let mut rep = ModelReport { name: "Terrarium tiles".into(), ..Default::default() };
    let old: Option<mercator::MercStore> = load_old(kept_path, mercator::MERC_SCHEMA, log);
    let tiles = if old.is_none() {
        match open(log) {
            Some(t) => Some(t),
            None => {
                rep.skipped = Some(format!(
                    "no terrain tiles named in {} and no heights kept of them (KANTE_REGIONS=… scripts/fetch-data.sh --elevation)",
                    url_path.display()
                ));
                return Ok((rep, None));
            }
        }
    } else {
        None
    };
    let mut src = MercSrc { old: old.as_ref(), tiles, before, area, open };
    let (sums, parts, grid) = run_bands(&mut src, graph, kept_path, 8, true, area, log)?;
    let tiles = src.tiles.take();
    drop(src);
    let source = tiles
        .as_ref()
        .map(|t| t.identity())
        .or(mercator::usable(old.as_ref(), tiles.as_ref()).map(|o| o.source.clone()))
        .unwrap_or_default();
    let fetched = tiles.as_ref().map_or(0, |t| t.fetched());
    log(format!(
        "the walks read {} heights of the terrain tiles: {} kept, {} read from {} tiles ({:.0} MB fetched), {} missing",
        sums.needed,
        sums.kept,
        sums.read,
        sums.tiles,
        fetched as f64 / 1e6,
        sums.missing
    ));
    (rep.needed, rep.kept, rep.read, rep.tiles, rep.missing) = (sums.needed, sums.kept, sums.read, sums.tiles, sums.missing);
    rep.source = source.clone();
    let changed = sums.read > 0 || mercator::usable(old.as_ref(), tiles.as_ref()).is_none_or(|o| o.len() != sums.kept);
    // a few tiles that could not be read (a network hiccup) leave their pixels missing, to be read by the next build;
    // more, and the model is not used (the heights read are kept: the next build reads only the tiles that failed)
    let failed = tiles
        .as_ref()
        .filter(|t| t.failed_tiles() * 100 > sums.tiles.max(1))
        .map(|t| format!("{} terrain tiles cannot be read ({})", t.failed_tiles(), t.first_error().unwrap_or_default()));
    let kept = if changed {
        drop(old);
        parts.save_store(kept_path, mercator::MERC_SCHEMA, &source, grid)?;
        if failed.is_some() {
            None
        } else {
            Some(io::load(kept_path, mercator::MERC_SCHEMA)?)
        }
    } else {
        old
    };
    if let Some(why) = failed {
        rep.skipped = Some(why);
        return Ok((rep, None));
    }
    Ok((rep, Some(Ready::Merc(kept.expect("unchanged: the store kept"), area.clone()))))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{pt, Gb};
    use kante_core::geo::BBox;
    use kante_core::EdgeKind;

    struct Dir(PathBuf);
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    /// Roads in a lattice `n` × `n`, `step` metres apart, around the test origin, some of them bent.
    fn lattice(n: i32, step: f32) -> WalkGraph {
        let mut b = Gb::new();
        let mut id = std::collections::HashMap::new();
        for i in -n..=n {
            for j in -n..=n {
                id.insert((i, j), b.node(i as f32 * step + (j as f32 * 37.0) % 90.0, j as f32 * step));
            }
        }
        for i in -n..=n {
            for j in -n..=n {
                if i < n {
                    b.edge(id[&(i, j)], id[&(i + 1, j)], EdgeKind::Road, 0);
                }
                if j < n {
                    b.edge(id[&(i, j)], id[&(i, j + 1)], EdgeKind::Footway, 0);
                }
            }
        }
        // a long one across all of it, and a bridge
        b.edge(id[&(-n, -n)], id[&(n, n)], EdgeKind::Path, 0);
        b.edge(id[&(-n, n)], id[&(0, 0)], EdgeKind::Road, kante_core::EF_BRIDGE);
        b.done()
    }

    #[test]
    fn the_swiss_store_made_in_bands_is_the_one_made_whole() {
        let d = Dir(std::env::temp_dir().join(format!("kante-bands-lv95-{}", std::process::id())));
        let _ = std::fs::remove_dir_all(&d.0);
        std::fs::create_dir_all(&d.0).unwrap();

        let g = lattice(12, 1_000.0);
        // 500 m pixels in tiles of 16: bands of 16 rows, four of them
        let (e0, n0) = crate::dem::wgs84_to_lv95(&pt(-15_000.0, 15_000.0));
        let grid = Grid { e0, n0, px: 500.0, width: 64, height: 60, tile_w: 16, tile_h: 16 };
        let f = |c: u32, r: u32| 500.0 + c as f32 * 3.25 + (r as f32 * 0.7).sin() * 40.0 + 0.125;
        let mut all: Vec<_> = (0..grid.height).flat_map(|r| (0..grid.width).map(move |c| (store::key(&grid, c, r), f(c, r)))).collect();
        all.sort_by_key(|x| x.0);
        let old = store::Store::from_keys("the model".into(), grid, all.into_iter());
        let kept = d.0.join("raw/dem/terrain.bin");
        io::save(&kept, store::TERRAIN_SCHEMA, &old).unwrap();
        // as it was made: all the pixels the walks read, at once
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
        // made again: the same pixels, nothing written
        let t0 = std::fs::metadata(&kept).unwrap().modified().unwrap();
        drop(s);
        let (_, ready) = lv95(&g, &[], &d.0.join("none.tif"), &d.0.join("none.url"), &kept, &mut |_| {}).unwrap();
        assert!(ready.is_some());
        assert_eq!(std::fs::metadata(&kept).unwrap().modified().unwrap(), t0);
    }

    #[test]
    fn a_point_keeps_its_height_where_a_region_holding_it_has_heights() {
        struct Everywhere;
        impl Terrain for Everywhere {
            fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
                vec![500.0; pts.len()]
            }
        }
        // Switzerland's box, timed flat, overlaps Germany's, which has heights: Konstanz is in both
        let regions = [
            Region { id: "ch".into(), area: Area::BBox(BBox::from_deg(45.8, 5.9, 47.9, 10.5)) },
            Region { id: "de".into(), area: Area::BBox(BBox::from_deg(47.2, 5.8, 55.1, 15.1)) },
        ];
        let masked = Masked { inner: &Everywhere, regions: &regions, flat: &[true, false] };
        let h = masked.heights(&[
            LatLon::from_deg(46.95, 7.44),
            LatLon::from_deg(47.66, 9.18),
            LatLon::from_deg(52.52, 13.40),
            LatLon::from_deg(50.08, 14.43),
        ]);
        assert!(h[0].is_nan());
        assert_eq!(&h[1..], &[500.0, 500.0, 500.0]);
    }

    #[test]
    fn terrarium_stores_made_in_bands_are_those_made_whole() {
        let d = Dir(std::env::temp_dir().join(format!("kante-bands-merc-{}", std::process::id())));
        let _ = std::fs::remove_dir_all(&d.0);
        std::fs::create_dir_all(&d.0).unwrap();

        /// Heights to the north-west of the origin.
        struct Corner;
        impl Terrain for Corner {
            fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
                pts.iter()
                    .map(|p| if p.lat_deg() > pt(0.0, 3_000.0).lat_deg() && p.lon_deg() < pt(-2_000.0, 0.0).lon_deg() { 700.0 } else { f32::NAN })
                    .collect()
            }
        }
        // Terrarium tiles at zoom 11, 16 pixels wide (some 13 km at the test origin), around it, but one.
        let mk_tiles = || {
            let size = 16;
            let f = |tx: u32, ty: u32| move |c: u32, r: u32| 600.0 + ((tx * size + c) % 97) as f32 * 2.5 + ((ty * size + r) as f32 * 0.3).cos() * 30.0 + 0.0078125;
            let t: Vec<_> = (1064..1069)
                .flat_map(|x| (718..723).map(move |y| (x, y)))
                .filter(|&xy| xy != (1066, 721))
                .map(|(x, y)| ((11u8, x, y), mercator::tests::webp(size, f(x, y))))
                .collect();
            let mut ts = mercator::Tiles::open(crate::pmtiles::Bytes::Mem(std::sync::Arc::new(crate::pmtiles::tests::archive(&t, crate::pmtiles::TILE_WEBP, 7))), size).unwrap();
            ts.grid.zoom = 11;
            ts
        };
        let g = lattice(14, 1_200.0);
        let before = [Layer { area: Area::BBox(BBox::from_deg(46.0, 6.0, 48.0, 9.0)), terrain: &Corner, off: false }];
        let area = Area::BBox(BBox::from_deg(46.5, 6.5, 47.5, 8.5));
        let t = mk_tiles();
        let collect = |graph: &WalkGraph| {
            let c = Collect {
                keys: Mutex::new(Vec::new()),
                within: 0..u64::MAX,
                map: |p: &LatLon| t.grid.corners(t.grid.pixel(p)).map(|px| px.map(|(c, r)| t.grid.key(c, r))),
            };
            crate::build(graph, &with(&before, Layer { area: area.clone(), terrain: &c, off: false }));
            let mut k = c.keys.into_inner().unwrap();
            k.sort_unstable();
            k.dedup();
            k
        };
        // as they were made: all the pixels the walks read, at once
        let keys = collect(&g);
        let (whole_s, whole, _) = mercator::tests::make(&keys, None, Some(&t)).unwrap();
        assert!(whole.missing > 0 && whole.read > 1000 && whole.tiles > 10, "{} {} {}", whole.missing, whole.read, whole.tiles);
        io::save(&d.0.join("whole_m.bin"), mercator::MERC_SCHEMA, &whole_s).unwrap();
        let kept_m = d.0.join("raw/de/dem/terrain.bin");
        let url = d.0.join("raw/de/dem/URL");
        let (rep, ready) = terrarium(&g, &before, &url, &kept_m, &area, &mut |_| Some(mk_tiles()), &mut |_| {}).unwrap();
        assert_eq!((rep.needed, rep.read, rep.tiles, rep.missing), (keys.len(), whole.read, whole.tiles, whole.missing));
        let Some(Ready::Merc(s, _)) = ready else { panic!("no store") };
        assert_eq!(std::fs::read(&kept_m).unwrap(), std::fs::read(d.0.join("whole_m.bin")).unwrap());
        let layered = |s| with(&before, Layer { area: area.clone(), terrain: s, off: false });
        assert_eq!(crate::build(&g, &layered(&s)).0, crate::build(&g, &layered(&whole_s)).0);
        drop(s);

        // a smaller map with those kept: what it reads of them, written again as they would have been
        let small = lattice(5, 1_200.0);
        let keys = collect(&small);
        let old: mercator::MercStore = io::load(&kept_m, mercator::MERC_SCHEMA).unwrap();
        let (again_s, again, ch) = mercator::tests::make(&keys, Some(&old), Some(&t)).unwrap();
        assert!(ch && again.read == 0 && again.kept == keys.len() - again.missing);
        io::save(&d.0.join("small.bin"), mercator::MERC_SCHEMA, &again_s).unwrap();
        drop(old);
        let (rep, ready) = terrarium(&small, &before, &url, &kept_m, &area, &mut |_| Some(mk_tiles()), &mut |_| {}).unwrap();
        assert_eq!((rep.kept, rep.read), (again.kept, 0));
        assert!(ready.is_some());
        drop(ready);
        assert_eq!(std::fs::read(&kept_m).unwrap(), std::fs::read(d.0.join("small.bin")).unwrap());
        // and nothing left beside it
        let left: Vec<_> = std::fs::read_dir(kept_m.parent().unwrap()).unwrap().map(|e| e.unwrap().file_name()).collect();
        assert_eq!(left.len(), 1, "{left:?}");
    }
}
