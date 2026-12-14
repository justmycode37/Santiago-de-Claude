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

use crate::dem::{Dem, Terrain};
use crate::layers::{Area, Layer, Layered};
use crate::{mercator, store};
use anyhow::Result;
use kante_core::{io, EdgeSlope, LatLon, WalkGraph};
use rayon::prelude::*;
use serde::Serialize;
use std::path::PathBuf;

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
#[derive(Clone, Debug, Default, Serialize)]
pub struct RegionReport {
    pub id: String,
    pub nodes: usize,
    /// Nodes without a height (no model answers there).
    pub no_height: usize,
    /// Timed flat: most of its nodes have no height.
    pub flat: bool,
}

/// What one model gave.
#[derive(Clone, Debug, Default, Serialize)]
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

#[derive(Clone, Debug, Default, Serialize)]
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

fn read_url(path: &PathBuf) -> Option<String> {
    std::fs::read_to_string(path).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

/// The slopes of `graph` from `models`; `None` (with why) when there are none: no model, or none with heights.
/// `regions` (none: the whole map is one) are judged apart.
pub fn run(graph: &WalkGraph, models: &[Model], regions: &[Region], log: &mut dyn FnMut(String)) -> Result<(Option<Outcome>, Report, Option<String>)> {
    let mut report = Report::default();
    let mut ready: Vec<Ready> = Vec::new();
    for m in models {
        let before: Vec<Layer> = ready.iter().map(Ready::layer).collect();
        let r = match m {
            Model::Lv95 { dem, url, kept } => lv95(graph, &before, dem, url, kept, log)?,
            Model::Terrarium { url, kept, area } => terrarium(graph, &before, url, kept, area, log)?,
        };
        let (rep, got) = r;
        report.models.push(rep);
        if let Some(s) = got {
            ready.push(s);
        }
    }
    if ready.is_empty() {
        let why = report.models.iter().filter_map(|m| m.skipped.clone()).collect::<Vec<_>>().join("; ");
        return Ok((None, report, Some(if why.is_empty() { "no terrain model".into() } else { why })));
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
        ready.iter().enumerate().map(|(i, r)| Region { id: r.source().to_string(), area: if i + 1 == ready.len() { Area::Everywhere } else { r.layer().area } }).collect()
    };
    let regions = if regions.is_empty() { &own[..] } else { regions };
    let hn = terrain.heights(&graph.nodes);
    let owner: Vec<u16> = graph.nodes.par_iter().map(|p| regions.iter().position(|r| r.area.contains(p)).map_or(u16::MAX, |i| i as u16)).collect();
    let mut flat = vec![false; regions.len()];
    for (i, r) in regions.iter().enumerate() {
        let (nodes, no_height) = owner.par_iter().zip(&hn).filter(|(o, _)| **o as usize == i).fold(|| (0usize, 0usize), |a, (_, h)| (a.0 + 1, a.1 + !h.is_finite() as usize)).reduce(|| (0, 0), |a, b| (a.0 + b.0, a.1 + b.1));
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
        crate::build(graph, &masked)
    } else {
        crate::build(graph, terrain)
    };
    Ok((Some(Outcome { edges, stats, source }), report, None))
}

/// Heights but in the regions timed flat.
struct Masked<'a> {
    inner: &'a dyn Terrain,
    regions: &'a [Region],
    flat: &'a [bool],
}

impl Terrain for Masked<'_> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let mut h = self.inner.heights(pts);
        h.par_iter_mut().zip(pts).for_each(|(h, p)| {
            if self.regions.iter().position(|r| r.area.contains(p)).is_some_and(|i| self.flat[i]) {
                *h = f32::NAN;
            }
        });
        h
    }
}

/// The Swiss model, as the build always read it.
fn lv95(graph: &WalkGraph, before: &[Layer], dem_path: &PathBuf, url_path: &PathBuf, terrain_path: &PathBuf, log: &mut dyn FnMut(String)) -> Result<(ModelReport, Option<Ready>)> {
    let mut rep = ModelReport { name: "swisstopo LV95".into(), ..Default::default() };
    if !before.is_empty() {
        // (only ever first: the area it is asked in is its own grid)
        rep.skipped = Some("the Swiss model must come first".into());
        return Ok((rep, None));
    }
    // the heights kept, the model as a file, the model's URL: each optional, and one that cannot be read is said, not a
    // reason to stop the build
    let old: Option<store::Store> = terrain_path.exists().then(|| io::load(terrain_path, store::TERRAIN_SCHEMA)).transpose().unwrap_or_else(|e| {
        log(format!("warning: {e:#}: the heights kept are not used"));
        None
    });
    let local = dem_path.exists().then(|| Dem::open(dem_path)).transpose().unwrap_or_else(|e| {
        log(format!("warning: the terrain model {} cannot be read ({e:#})", dem_path.display()));
        None
    });
    let url = read_url(url_path);
    let mut open_url = |url: &Option<String>| -> Option<Dem> {
        let u = url.as_deref()?;
        log(format!("reading the terrain model at {u}"));
        Dem::open_url(u).map_err(|e| log(format!("warning: the terrain model at {u} cannot be read ({e:#})"))).ok()
    };
    let mut remote = None;
    let grid = match local.as_ref().map(|d| d.grid).or(old.as_ref().map(|o| o.grid)) {
        Some(g) => g,
        None => match open_url(&url) {
            Some(d) => remote.insert(d).grid,
            None => {
                rep.skipped = Some(format!("no terrain model at {} and no heights kept of one (scripts/fetch-data.sh --elevation)", dem_path.display()));
                return Ok((rep, None));
            }
        },
    };
    let keys = store::needed(graph, &grid);
    let mut made = store::make(&keys, old.as_ref(), local.as_ref().or(remote.as_ref()))?;
    // pixels a new map reads beside those kept: from the model at its URL
    if made.missing > 0 && local.is_none() && remote.is_none() {
        if let Some(d) = open_url(&url) {
            made = store::make(&keys, old.as_ref(), Some(remote.insert(d)))?;
        }
    }
    log(format!("the walks read {} heights of the terrain model: {} kept, {} read from {} of its tiles, {} missing", keys.len(), made.kept, made.read, made.tiles, made.missing));
    (rep.needed, rep.kept, rep.read, rep.tiles, rep.missing) = (keys.len(), made.kept, made.read, made.tiles, made.missing);
    rep.source = made.store.source.clone();
    if let Some(dem) = local.as_ref().or(remote.as_ref()).filter(|d| d.failed_tiles() > 0) {
        rep.skipped = Some(format!("{} tiles of the terrain model cannot be read", dem.failed_tiles()));
        return Ok((rep, None));
    }
    if made.missing * 2 > keys.len() {
        rep.skipped = Some(format!("{} of the {} heights the walks read are missing", made.missing, keys.len()));
        return Ok((rep, None));
    }
    if made.changed {
        // (the store read is mapped: let go before it is replaced)
        drop(old);
        io::save(terrain_path, store::TERRAIN_SCHEMA, &made.store)?;
    }
    Ok((rep, Some(Ready::Lv95(made.store))))
}

/// Terrarium tiles for what the models before do not answer.
fn terrarium(graph: &WalkGraph, before: &[Layer], url_path: &PathBuf, kept_path: &PathBuf, area: &Area, log: &mut dyn FnMut(String)) -> Result<(ModelReport, Option<Ready>)> {
    let mut rep = ModelReport { name: "Terrarium tiles".into(), ..Default::default() };
    let old: Option<mercator::MercStore> = kept_path.exists().then(|| io::load(kept_path, mercator::MERC_SCHEMA)).transpose().unwrap_or_else(|e| {
        log(format!("warning: {e:#}: the heights kept are not used"));
        None
    });
    let url = read_url(url_path);
    let open = |log: &mut dyn FnMut(String)| -> Option<mercator::Tiles> {
        let u = url.as_deref()?;
        log(format!("reading the terrain tiles at {u}"));
        mercator::Tiles::open(crate::pmtiles::Bytes::Url(u.to_string()), 512).map_err(|e| log(format!("warning: the terrain tiles at {u} cannot be read ({e:#})"))).ok()
    };
    let mut tiles = None;
    let grid = match old.as_ref().map(|o| o.grid) {
        Some(g) => g,
        None => match open(log) {
            Some(t) => tiles.insert(t).grid,
            None => {
                rep.skipped = Some(format!("no terrain tiles named in {} and no heights kept of them", url_path.display()));
                return Ok((rep, None));
            }
        },
    };
    // the pixels the walks read here: of the points the models before do not answer
    let collect = mercator::Collect { grid, keys: std::sync::Mutex::new(Vec::new()) };
    {
        let mut layers: Vec<Layer> = before.iter().map(|l| Layer { area: l.area.clone(), terrain: l.terrain, off: l.off }).collect();
        layers.push(Layer { area: area.clone(), terrain: &collect, off: false });
        crate::build(graph, &Layered { layers });
    }
    let mut keys = collect.keys.into_inner().unwrap_or_else(|e| e.into_inner());
    keys.par_sort_unstable();
    keys.dedup();
    let mut made = mercator::make(&keys, old.as_ref(), tiles.as_ref())?;
    if made.missing > 0 && tiles.is_none() {
        if let Some(t) = open(log) {
            made = mercator::make(&keys, old.as_ref(), Some(tiles.insert(t)))?;
        }
    }
    let fetched = tiles.as_ref().map_or(0, |t| t.fetched());
    log(format!(
        "the walks read {} heights of the terrain tiles: {} kept, {} read from {} tiles ({:.0} MB fetched), {} missing",
        keys.len(),
        made.kept,
        made.read,
        made.tiles,
        fetched as f64 / 1e6,
        made.missing
    ));
    (rep.needed, rep.kept, rep.read, rep.tiles, rep.missing) = (keys.len(), made.kept, made.read, made.tiles, made.missing);
    rep.source = made.store.source.clone();
    // a few tiles that could not be read (a network hiccup) leave their pixels missing, to be read by the next build;
    // more, and the model is not used
    if let Some(t) = tiles.as_ref().filter(|t| t.failed_tiles() * 100 > made.tiles.max(1)) {
        // (the heights read are kept: the next build reads only the tiles that failed)
        if made.changed {
            drop(old);
            io::save(kept_path, mercator::MERC_SCHEMA, &made.store)?;
        }
        rep.skipped = Some(format!("{} terrain tiles cannot be read ({})", t.failed_tiles(), t.first_error().unwrap_or_default()));
        return Ok((rep, None));
    }
    if made.changed {
        drop(old);
        io::save(kept_path, mercator::MERC_SCHEMA, &made.store)?;
    }
    Ok((rep, Some(Ready::Merc(made.store, area.clone()))))
}
