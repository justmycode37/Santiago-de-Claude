//! Server runtime state (`App`), cache loading, place/quay builders, and cached stop-reach searches.

use crate::manifest::{self, Check, Manifest};
use crate::{pb, wire};
use anyhow::{Context, Result};
use kante_core::geo::grid::FrozenGrid;
use kante_core::geo::{BBox, CellGrid, LatLon};
use kante_core::time::Secs;
use kante_core::*;
use kante_link::ends::{self, End};
use kante_raptor::Router;
use kante_search::SearchIndex;
use kante_walk::{WalkCost, WalkRouter};
use parking_lot::RwLock;
use rustc_hash::FxHashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

pub struct PointGrid(FrozenGrid<u32>);

impl PointGrid {
    pub fn new(points: impl Iterator<Item = (u32, LatLon)>, cell_m: f32) -> Self {
        let mut g = CellGrid::new(cell_m as f64);
        for (i, p) in points.filter(|(_, p)| !p.is_none()) {
            let (x, y) = p.xy();
            g.insert(x as f64, y as f64, i);
        }
        PointGrid(g.freeze())
    }
    pub fn for_bbox(&self, bbox: &BBox, f: impl FnMut(u32)) {
        let ((x0, y0), (x1, y1)) = (bbox.min.xy(), bbox.max.xy());
        let (a, b) = (self.0.cell_of(x0 as f64, y0 as f64), self.0.cell_of(x1 as f64, y1 as f64));
        if (b.0 as i64 - a.0 as i64) * (b.1 as i64 - a.1 as i64) > 250_000 {
            return;
        }
        self.0.for_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, f)
    }
    pub fn around(&self, p: LatLon, radius_m: f32, f: impl FnMut(u32)) {
        self.for_bbox(&BBox::around(p, radius_m), f)
    }
}

pub struct LiveState {
    pub view: Option<Arc<dyn LiveView>>,
    pub meta: pb::RealtimeMeta,
}

pub struct StopLinks {
    pub links: kante_core::flat::Arr<FlatStopLink>,
    pub side_strings: kante_core::flat::Strs,
}

impl StopLinks {
    #[inline]
    pub fn get(&self, s: StopIdx) -> Option<&FlatStopLink> {
        self.links.get(s as usize).filter(|l| l.matched != LinkMatch::None)
    }
    #[inline]
    pub fn side_street(&self, l: &FlatStopLink) -> &str {
        self.side_strings.get(l.side_street as usize).unwrap_or("")
    }
    #[inline]
    pub fn side_place(&self, l: &FlatStopLink) -> &str {
        self.side_strings.get(l.side_place as usize).unwrap_or("")
    }
}

pub struct App {
    pub tt: Arc<Timetable>,
    pub router: Router,
    pub walk: Option<WalkRouter>,
    pub links: Option<StopLinks>,
    pub fp_normal: Footpaths,
    pub fp_step_free: Footpaths,
    pub fp_few: Footpaths,
    pub search: Option<SearchIndex>,
    pub stop_grid: PointGrid,
    pub station_ids: FxHashMap<String, StationIdx>,
    pub stop_ids: FxHashMap<String, StopIdx>,
    pub sloid_stops: FxHashMap<String, Vec<StopIdx>>,
    pub station_norm: Vec<String>,
    pub live: RwLock<LiveState>,
    pub feeds: parking_lot::Mutex<crate::live::Feeds>,
    pub live_tx: tokio::sync::watch::Sender<u64>,
    pub shutdown: tokio::sync::watch::Sender<bool>,
    pub heavy: Arc<tokio::sync::Semaphore>,
    pub due_slots: Arc<tokio::sync::Semaphore>,
    pub plan_slots: Arc<tokio::sync::Semaphore>,
    pub streams: std::sync::atomic::AtomicUsize,
    pub profiles: crate::profiles::Shared,
    pub occupancy: crate::occupancy::Shared,
    pub walk_bbox: BBox,
    pub walks_abroad: bool,
    pub data_dir: PathBuf,
    pub doors: Option<kante_link::doors::DoorIndex>,
    pub shapes: Option<kante_shapes::Shapes>,
    pub reaches: parking_lot::Mutex<ReachCache>,
}

fn per_core() -> Arc<tokio::sync::Semaphore> {
    Arc::new(tokio::sync::Semaphore::new(std::thread::available_parallelism().map_or(4, |n| n.get())))
}

fn plan_slots() -> Arc<tokio::sync::Semaphore> {
    match std::env::var("KANTE_PLAN_SLOTS").ok().map(|v| (v.trim().parse::<usize>(), v)) {
        Some((Ok(n), _)) if n > 0 => Arc::new(tokio::sync::Semaphore::new(n)),
        Some((_, v)) => {
            eprintln!("KANTE_PLAN_SLOTS={v:?} is not a number above 0; one per core");
            per_core()
        }
        None => per_core(),
    }
}

pub struct Endpoint {
    pub place: pb::Place,
    pub pos: LatLon,
    pub station: Option<StationIdx>,
}

pub struct Reach {
    pub stops: Vec<(StopIdx, Secs)>,
    pub end: End,
    pub via: FxHashMap<StopIdx, &'static str>,
}

#[derive(PartialEq, Clone)]
struct ReachKey {
    pos: LatLon,
    station: Option<StationIdx>,
    name: String,
    profile: WalkProfile,
    max_s: Secs,
    to_here: bool,
}

fn reach_key(ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> ReachKey {
    ReachKey { pos: ep.pos, station: ep.station, name: ep.place.name.clone(), profile: WalkProfile { at: None, ..*profile }, max_s, to_here }
}

const REACHES_KEPT: usize = 128;
const WARM_PER_KEY: usize = 4;

#[derive(Default)]
pub struct ReachCache {
    kept: std::collections::VecDeque<(ReachKey, Arc<[u32]>, Arc<Reach>)>,
    deps: std::collections::VecDeque<(ReachKey, Arc<[u32]>)>,
    warm: Vec<Warm>,
}

struct Warm {
    key: ReachKey,
    closed: Arc<[u32]>,
    deps: Arc<[u32]>,
    reach: Arc<Reach>,
}

fn alike(a: &[u32], b: &[u32], deps: &[u32]) -> bool {
    deps.iter().all(|h| a.binary_search(h).is_ok() == b.binary_search(h).is_ok())
}

impl ReachCache {
    fn get(&mut self, key: &ReachKey, closed: &[u32], deps: Option<&[u32]>) -> Option<Arc<Reach>> {
        let Some(i) = self.kept.iter().rposition(|(k, c, _)| k == key && (**c == *closed || deps.is_some_and(|d| alike(c, closed, d)))) else {
            return self.warm.iter().find(|w| w.key == *key && alike(&w.closed, closed, &w.deps)).map(|w| w.reach.clone());
        };
        let hit = self.kept.remove(i)?;
        let r = hit.2.clone();
        self.kept.push_back(hit);
        Some(r)
    }
    fn warm_for(&self, key: &ReachKey, closed: &[u32]) -> bool {
        self.warm.iter().any(|w| w.key == *key && alike(&w.closed, closed, &w.deps))
    }
    pub fn warm_size(&self) -> (usize, usize) {
        use std::mem::size_of;
        let one = |w: &Warm| {
            let r = &w.reach;
            size_of::<Reach>()
                + (w.closed.len() + w.deps.len()) * 4
                + r.stops.capacity() * size_of::<(StopIdx, Secs)>()
                + r.end.joins.capacity() * size_of::<ends::Join>()
                + r.via.capacity() * (size_of::<(StopIdx, &str)>() + 1)
        };
        (self.warm.len(), self.warm.iter().map(one).sum())
    }
    fn put_warm(&mut self, key: ReachKey, closed: Arc<[u32]>, deps: Arc<[u32]>, r: Arc<Reach>) {
        if self.warm.iter().filter(|w| w.key == key).count() >= WARM_PER_KEY {
            if let Some(i) = self.warm.iter().position(|w| w.key == key) {
                self.warm.remove(i);
            }
        }
        self.warm.push(Warm { key, closed, deps, reach: r });
    }
    fn deps(&self, key: &ReachKey) -> Option<Arc<[u32]>> {
        self.warm.iter().find(|w| w.key == *key).map(|w| &w.deps).or_else(|| self.deps.iter().find(|(k, _)| k == key).map(|(_, d)| d)).cloned()
    }
    fn put_deps(&mut self, key: ReachKey, deps: Arc<[u32]>) {
        if self.deps.iter().any(|(k, _)| *k == key) {
            return;
        }
        if self.deps.len() >= REACHES_KEPT {
            self.deps.pop_front();
        }
        self.deps.push_back((key, deps));
    }
    fn put(&mut self, key: ReachKey, closed: Arc<[u32]>, r: Arc<Reach>) {
        if let Some(i) = self.kept.iter().position(|(k, c, _)| *k == key && *c == closed) {
            self.kept.remove(i);
        }
        if self.kept.len() >= REACHES_KEPT {
            self.kept.pop_front();
        }
        self.kept.push_back((key, closed, r));
    }
}

pub const ACCESS_BUFFER_S: Secs = 30;

const SIDE_WORDS: [&str; 8] = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"];
const SIDE_COMPASS: [pb::Compass; 8] = [pb::Compass::N, pb::Compass::Ne, pb::Compass::E, pb::Compass::Se, pb::Compass::S, pb::Compass::Sw, pb::Compass::W, pb::Compass::Nw];
const MODE_ORDER: [Mode; 11] = [Mode::Rail, Mode::Metro, Mode::Tram, Mode::Bus, Mode::Boat, Mode::RackRail, Mode::Funicular, Mode::Cableway, Mode::Lift, Mode::OnDemand, Mode::Other];

pub fn modes_pb(mask: u16) -> Vec<i32> {
    MODE_ORDER.iter().filter(|m| mask & m.bit() != 0).map(|m| wire::mode(m.as_str()) as i32).collect()
}

pub fn level_f(l: Level2) -> Option<f32> {
    (l != LEVEL_NONE).then_some(l as f32 * 0.5)
}

fn in_area(lat: f64, lon: f64) -> bool {
    (40.0..=52.0).contains(&lat) && (0.0..=20.0).contains(&lon)
}

pub fn load_slopes(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<Slopes> {
    m.id_of(manifest::SLOPES)?;
    io::load::<Slopes>(&built.join(manifest::SLOPES), SLOPES_SCHEMA).ok().filter(|s| s.len() == g.edges.len())
}

pub fn load_attrs(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<WalkAttrs> {
    m.id_of(manifest::WALKATTR)?;
    io::load::<WalkAttrs>(&built.join(manifest::WALKATTR), WALKATTR_SCHEMA).ok().filter(|a| a.fits(g))
}

fn usable(m: &Manifest, built: &Path, file: &str, what_instead: &str) -> bool {
    match m.check_file(file) {
        Check::Stale(why) => {
            if built.join(file).exists() {
                eprintln!("  {file} not used ({why}): {what_instead} (run `kante build`)");
            }
            false
        }
        _ => true,
    }
}

fn join2<A: Send, B: Send>(a: impl FnOnce() -> A + Send, b: impl FnOnce() -> B + Send) -> (A, B) {
    if kante_core::mem::report() {
        let x = a();
        (x, b())
    } else {
        rayon::join(a, b)
    }
}

fn timed<T>(what: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
    let t = Instant::now();
    let r = kante_core::mem::step(what, f).with_context(|| what.to_string())?;
    eprintln!("  {what}: {:.2}s", t.elapsed().as_secs_f32());
    Ok(r)
}

impl App {
    pub fn load(data_dir: &Path) -> Result<App> {
        let built = data_dir.join("built");
        let t0 = Instant::now();
        eprintln!("loading caches from {}", built.display());

        let m = Manifest::read(&built);
        for root in [manifest::TIMETABLE, manifest::WALKGRAPH] {
            if let Check::Stale(why) = m.check_file(root) {
                if built.join(root).exists() {
                    eprintln!("  {why}: nothing built from it is used (run `kante build`)");
                }
            }
        }
        let search_ok = usable(&m, &built, manifest::SEARCH, "stations-only search");
        let links_ok = usable(&m, &built, manifest::LINKS, "straight-line footpaths");
        if let Check::Usable(_) = m.check_file(manifest::LINKS) {
            eprintln!("  links.bin was timed with other slopes: changes keep those times until `kante build` runs");
        }
        let slopes_ok = usable(&m, &built, manifest::SLOPES, "walks timed as if flat");
        let attrs_ok = usable(&m, &built, manifest::WALKATTR, "sidewalks drawn apart, road sizes and opening hours unknown");
        let doors_ok = usable(&m, &built, manifest::DOORS, "no doors");
        let shapes_ok = usable(&m, &built, manifest::SHAPES, "vehicles move in straight lines");
        let walkindex_ok = usable(&m, &built, manifest::WALKINDEX, "the walk index made at start");

        let load_opt = |ok: bool, name: &str, f: fn(&Path) -> Result<LinkData>, p: PathBuf| -> Option<LinkData> {
            ok.then(|| timed(name, || f(&p)).map_err(|e| eprintln!("  {name} unavailable: {e:#}")).ok()).flatten()
        };
        let (tt, ((graph, links), search)) = join2(
            || timed("timetable", || io::load::<Timetable>(&built.join(manifest::TIMETABLE), TIMETABLE_SCHEMA)),
            || {
                join2(
                    || {
                        let graph = [manifest::WALKGRAPH, "walkgraph-bern.bin"]
                            .iter()
                            .map(|f| built.join(f))
                            .find(|p| p.exists())
                            .and_then(|p| timed("walk graph", || io::load::<WalkGraph>(&p, WALKGRAPH_SCHEMA)).map_err(|e| eprintln!("  walk graph unavailable: {e:#}")).ok());
                        let links = load_opt(links_ok, "links", |p| io::load(p, LINKS_SCHEMA), built.join(manifest::LINKS));
                        (graph, links)
                    },
                    || {
                        search_ok
                            .then(|| timed("search index", || kante_search::load(&built.join(manifest::SEARCH))).map_err(|e| eprintln!("  search index unavailable: {e:#}")).ok())
                            .flatten()
                    },
                )
            },
        );
        let tt = Arc::new(tt?);
        let search = search.filter(|s| {
            let ok = s.station_count() as usize == tt.stations.len() && s.feed_version() == tt.feed_version;
            if !ok {
                eprintln!("  search.bin was built for another timetable: stations-only search (run `kante build`)");
            }
            ok
        });
        let links = links.filter(|l| {
            let ok = l.links.len() == tt.stops.len();
            if !ok {
                eprintln!("  links.bin does not fit the timetable's boarding points: ignoring it (run `kante build`)");
            }
            ok
        });
        let precomputed_bbox = links.as_ref().map(|l| l.walk_bbox).filter(|b| b.min.lat <= b.max.lat);
        let mut walk_bbox = precomputed_bbox.unwrap_or_else(BBox::empty);
        let slopes_path = built.join(manifest::SLOPES);
        let mut walk = graph.map(|mut g| {
            if precomputed_bbox.is_none() {
                for n in g.nodes.iter().step_by(64) {
                    walk_bbox.extend(n);
                }
            }
            let slopes = if slopes_ok && slopes_path.exists() { timed("slopes", || Ok(load_slopes(&m, &built, &g))).ok().flatten() } else { None };
            match slopes {
                Some(s) => g.slopes = s,
                None if !slopes_path.exists() => eprintln!("  no slopes.bin: walks timed as if flat (scripts/fetch-data.sh --elevation, then `kante build`)"),
                None if slopes_ok => eprintln!("  slopes.bin cannot be read or does not fit the walk graph: walks timed as if flat (run `kante build`)"),
                None => {}
            }
            let attrs = if attrs_ok { timed("walk attributes", || Ok(load_attrs(&m, &built, &g))).ok().flatten() } else { None };
            match attrs {
                Some(a) => g.attrs = a,
                None if attrs_ok => eprintln!("  walkattr.bin cannot be read or does not fit the walk graph: sidewalks drawn apart, road sizes and opening hours unknown (run `kante build`)"),
                None => {}
            }
            let t = Instant::now();
            let g = Arc::new(g);
            let r = walkindex_ok
                .then(|| io::load::<kante_walk::WalkIndex>(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA).ok())
                .flatten()
                .and_then(|ix| kante_core::mem::step("walk index (walkindex.bin)", || WalkRouter::with_index(g.clone(), ix)))
                .unwrap_or_else(|| kante_core::mem::step("walk index (made at start)", || WalkRouter::new(g)));
            let st = r.index_stats();
            eprintln!("  walk index: {:.2}s ({} junctions with turns or crossings, {} search states, {} MB)", t.elapsed().as_secs_f32(), st.junctions, st.search_states, st.net_bytes / 1_000_000);
            r
        });
        if walk.is_none() {
            walk_bbox = BBox::from_deg(0.0, 0.0, 0.0, 0.0);
        }
        let doors = (walk.is_some() && doors_ok)
            .then(|| timed("doors", || io::load::<kante_link::doors::DoorIndex>(&built.join(manifest::DOORS), DOORS_SCHEMA)).map_err(|e| eprintln!("  doors unavailable: {e:#}")).ok())
            .flatten()
            .inspect(|ix| {
                let b = ix.breakdown_mb();
                eprintln!(
                    "  door index: {} buildings, {} doors, {} MB (outlines {:.0}, doors {:.0}, ways out {:.0}, addresses {:.0}, grid {:.0})",
                    ix.doors.buildings.len(), ix.doors.doors.len(), ix.heap_bytes() >> 20, b[0], b[1], b[2], b[3], b[4]
                );
            });

        let (stop_links, fp_normal, fp_step_free, fp_few) = match links {
            Some(l) if walk.is_some() => {
                let few = if l.few.off.len() == tt.stops.len() + 1 { l.few } else { kante_core::mem::step("footpaths for few changes", || Footpaths::merge_few(&l.normal, &l.step_free)) };
                (Some(StopLinks { links: l.links, side_strings: l.side_strings }), l.normal, l.step_free, few)
            }
            _ => {
                eprintln!("  no stop links: using straight-line footpaths (run `kante build`)");
                let t = Instant::now();
                let fp = kante_raptor::crowfly_footpaths(&tt, 400.0, 1.35);
                eprintln!("  crow-fly footpaths: {} in {:.2}s", fp.len(), t.elapsed().as_secs_f32());
                (None, fp.clone(), fp.clone(), fp)
            }
        };
        if let (Some(w), Some(l)) = (walk.as_mut(), stop_links.as_ref()) {
            let t = Instant::now();
            let edges: Vec<u32> = l.links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap_edge).collect();
            kante_core::mem::step("islands", || w.set_stops(&edges));
            eprintln!("  islands of the walking network: {:.2}s", t.elapsed().as_secs_f32());
        }

        let shapes_path = built.join(manifest::SHAPES);
        let shapes = if !shapes_path.exists() {
            eprintln!("  no shapes.bin: vehicles move in straight lines between stops (run `kante build`)");
            None
        } else if !shapes_ok {
            None
        } else {
            match timed("shapes", || io::load::<kante_shapes::Shapes>(&shapes_path, kante_shapes::SHAPES_SCHEMA)) {
                Ok(mut sh) if sh.pattern_shape.len() == tt.patterns.len() => {
                    kante_core::mem::step("shapes measured", || sh.measure());
                    Some(sh)
                }
                Ok(_) => {
                    eprintln!("  shapes.bin does not fit the timetable's patterns: vehicles move in straight lines (run `kante build`)");
                    None
                }
                Err(e) => {
                    eprintln!("  shapes unavailable: {e:#}");
                    None
                }
            }
        };

        let t = Instant::now();
        let router = kante_core::mem::step("router", || Router::new(tt.clone()));
        if let Some(sh) = &shapes {
            kante_core::mem::step("router: shape boxes", || {
                let (boxes, of) = sh.hop_boxes(&tt);
                router.set_shape_boxes(sh.pattern_boxes(), kante_raptor::HopBoxes { boxes, of });
            });
        }
        let today = kante_core::time::from_unix(crate::moment::now_unix()).0;
        kante_core::mem::step("router: today's trips", || router.warm_up(today));
        kante_core::mem::step("router: footpaths prepared", || {
            for fp in [&fp_normal, &fp_step_free, &fp_few] {
                router.prepare_footpaths(fp);
            }
        });
        eprintln!("  router: {:.2}s", t.elapsed().as_secs_f32());

        let maps_heap = kante_core::mem::heap();
        let stop_grid = PointGrid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 250.0);
        let station_ids = tt.stations.iter().enumerate().map(|(i, s)| (s.gtfs_id.clone(), i as u32)).collect();
        let stop_ids = tt.stops.iter().enumerate().map(|(i, s)| (s.gtfs_id.clone(), i as u32)).collect();
        let mut sloid_stops: FxHashMap<String, Vec<StopIdx>> = FxHashMap::default();
        for (i, s) in tt.stops.iter().enumerate() {
            if !s.sloid.is_empty() {
                sloid_stops.entry(s.sloid.clone()).or_default().push(i as StopIdx);
            }
        }
        let station_norm = tt.stations.iter().map(|s| text::normalize(&s.name)).collect();
        if kante_core::mem::report() {
            eprintln!("  mem: stop grid and id maps: +{:.1} MB heap; {}", (kante_core::mem::heap() - maps_heap) as f64 / 1e6, kante_core::mem::line());
        }
        eprintln!(
            "ready in {:.2}s: {} stations, {} boarding points, {} trips, {} footpaths, walking {}, search {}",
            t0.elapsed().as_secs_f32(), tt.stations.len(), tt.stops.len(), tt.trips.len(), fp_normal.len(),
            if walk.is_some() { "on" } else { "off" }, if search.is_some() { "full" } else { "stations only" },
        );

        let walks_abroad = walk.is_some() && m.built_with(manifest::WALKGRAPH, manifest::BORDER, ".osm.pbf");
        Ok(App {
            tt,
            router,
            walk,
            links: stop_links,
            fp_normal,
            fp_step_free,
            fp_few,
            search,
            stop_grid,
            station_ids,
            stop_ids,
            sloid_stops,
            station_norm,
            live: RwLock::new(LiveState { view: None, meta: Default::default() }),
            feeds: Default::default(),
            live_tx: tokio::sync::watch::channel(0).0,
            shutdown: tokio::sync::watch::channel(false).0,
            heavy: Arc::new(tokio::sync::Semaphore::new(4)),
            due_slots: per_core(),
            plan_slots: plan_slots(),
            streams: Default::default(),
            profiles: Default::default(),
            occupancy: Default::default(),
            walk_bbox,
            walks_abroad,
            data_dir: data_dir.to_path_buf(),
            doors,
            shapes,
            reaches: Default::default(),
        })
    }

    #[cfg(test)]
    pub fn bare(tt: Timetable) -> App {
        let tt = Arc::new(tt);
        App {
            router: Router::new(tt.clone()),
            walk: None,
            links: None,
            fp_normal: Footpaths::default(),
            fp_step_free: Footpaths::default(),
            fp_few: Footpaths::default(),
            search: None,
            stop_grid: PointGrid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 250.0),
            station_ids: tt.stations.iter().enumerate().map(|(i, s)| (s.gtfs_id.clone(), i as u32)).collect(),
            stop_ids: tt.stops.iter().enumerate().map(|(i, s)| (s.gtfs_id.clone(), i as u32)).collect(),
            sloid_stops: FxHashMap::default(),
            station_norm: tt.stations.iter().map(|s| text::normalize(&s.name)).collect(),
            live: RwLock::new(LiveState { view: None, meta: Default::default() }),
            feeds: Default::default(),
            live_tx: tokio::sync::watch::channel(0).0,
            shutdown: tokio::sync::watch::channel(false).0,
            heavy: Arc::new(tokio::sync::Semaphore::new(4)),
            due_slots: per_core(),
            plan_slots: plan_slots(),
            streams: Default::default(),
            profiles: Default::default(),
            occupancy: Default::default(),
            walk_bbox: BBox::from_deg(0.0, 0.0, 0.0, 0.0),
            walks_abroad: false,
            data_dir: PathBuf::new(),
            doors: None,
            shapes: None,
            reaches: Default::default(),
            tt,
        }
    }

    pub fn quays_of(&self, id: &str) -> Vec<StopIdx> {
        self.sloid_stops.get(id).cloned().unwrap_or_else(|| self.stop_ids.get(id).map(|&s| vec![s]).unwrap_or_default())
    }

    pub fn live_view(&self) -> Option<Arc<dyn LiveView>> {
        self.live.read().view.clone()
    }

    pub fn bump_live(&self) {
        self.live_tx.send_modify(|v| *v += 1);
    }

    pub fn footpaths_for(&self, p: &WalkProfile) -> &Footpaths {
        match p.stairs {
            StairsPref::Never => &self.fp_step_free,
            StairsPref::Avoid => &self.fp_few,
            StairsPref::Ok if !p.escalators || p.wheelchair => &self.fp_few,
            StairsPref::Ok => &self.fp_normal,
        }
    }

    pub fn link(&self, s: StopIdx) -> Option<&FlatStopLink> {
        self.links.as_ref().and_then(|l| l.get(s))
    }

    pub fn station_place(&self, st: StationIdx) -> pb::Place {
        let s = &self.tt.stations[st as usize];
        pb::Place {
            id: format!("st:{}", s.gtfs_id),
            kind: pb::PlaceKind::Station as i32,
            name: s.name.clone(),
            pos: Some(wire::ll_of(s.pos)),
            modes: modes_pb(s.modes),
            icon: Some("station".into()),
            ..Default::default()
        }
    }

    pub fn line_badge(&self, trip: TripIdx) -> pb::Line {
        let line = self.tt.trip_line(trip);
        let internal = matches!(line.mode, Mode::Funicular | Mode::Cableway | Mode::Lift) && line.name.len() >= 3 && line.name.chars().all(|c| c.is_ascii_digit());
        pb::Line {
            name: if internal { String::new() } else { line.name.clone() },
            category: line.category.clone(),
            mode: wire::mode(line.mode.as_str()) as i32,
            operator: self.tt.agencies.get(line.agency as usize).map(|a| a.name.clone()).unwrap_or_default(),
        }
    }

    pub fn quay(&self, s: StopIdx) -> pb::Quay {
        let stop = &self.tt.stops[s as usize];
        let station = &self.tt.stations[stop.station as usize];
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let noun = if stop.precision == Precision::Station {
            pb::QuayNoun::Stop
        } else if stop.modes & railish != 0 {
            if stop.label.is_empty() { pb::QuayNoun::Edge } else { pb::QuayNoun::Track }
        } else if stop.modes & Mode::Boat.bit() != 0 {
            pb::QuayNoun::Pier
        } else if !stop.label.is_empty() {
            pb::QuayNoun::Bay
        } else {
            pb::QuayNoun::Edge
        };
        let link = self.link(s);
        let side = link.and_then(|l| {
            let links = self.links.as_ref()?;
            if l.side_side > 7 || l.side_ref_kind > 2 || (noun == pb::QuayNoun::Track && !stop.label.is_empty()) {
                return None;
            }
            let (of, generic) = match l.side_ref_kind {
                0 => (pb::SideOf::Road, "the road"),
                1 => (pb::SideOf::TramTrack, "the tram tracks"),
                _ => (pb::SideOf::RailTrack, "the tracks"),
            };
            let word = SIDE_WORDS[l.side_side as usize];
            let (street, place) = (links.side_street(l), links.side_place(l));
            let text = if !street.is_empty() {
                format!("{word} side of {street}")
            } else if !place.is_empty() {
                format!("on {place}, {word} side of {generic}")
            } else {
                format!("{word} side of {generic}")
            };
            Some(pb::QuaySide {
                street: if street.is_empty() { place.to_string() } else { street.to_string() },
                side: SIDE_COMPASS[l.side_side as usize] as i32,
                of: of as i32,
                text,
            })
        });
        pb::Quay {
            id: stop.gtfs_id.clone(),
            sloid: stop.sloid.clone(),
            station_id: format!("st:{}", station.gtfs_id),
            station_name: station.name.clone(),
            label: stop.label.clone(),
            sectors: (!stop.sectors.is_empty()).then(|| stop.sectors.clone()),
            noun: noun as i32,
            pos: Some(wire::ll_of(stop.pos)),
            precision: (match stop.precision {
                Precision::Edge => pb::QuayPrecision::Edge,
                Precision::EdgeAtStation => pb::QuayPrecision::EdgeAtStation,
                Precision::Station => pb::QuayPrecision::Station,
            }) as i32,
            level: link.and_then(|l| level_f(l.level)),
            side,
            access: (match stop.access {
                QuayAccess::Unknown => pb::QuayAccess::Unspecified,
                QuayAccess::Autonomous => pb::QuayAccess::Autonomous,
                QuayAccess::Assisted => pb::QuayAccess::Assisted,
                QuayAccess::AssistedOnNotice => pb::QuayAccess::AssistedOnNotice,
                QuayAccess::NotAccessible => pb::QuayAccess::NotAccessible,
            }) as i32,
            modes: modes_pb(stop.modes),
        }
    }

    pub(crate) fn station_end(&self, st: StationIdx) -> Endpoint {
        Endpoint { place: self.station_place(st), pos: self.tt.stations[st as usize].pos, station: Some(st) }
    }

    pub fn resolve(&self, r: &wire::PlaceRef) -> Result<Endpoint, String> {
        if let Some(id) = r.id.as_deref() {
            if let Some(st) = id.strip_prefix("st:") {
                let idx = *self.station_ids.get(st).ok_or_else(|| format!("unknown station {id}"))?;
                return Ok(self.station_end(idx));
            }
            if id.starts_with("addr:") || id.starts_with("poi:") {
                if let Some(hit) = self.search.as_ref().and_then(|s| s.resolve(id)) {
                    let pos = match (r.lat, r.lon) {
                        (Some(lat), Some(lon)) if in_area(lat, lon) => LatLon::from_deg(lat, lon),
                        _ => hit.pos,
                    };
                    return Ok(Endpoint { place: self.hit_place(&hit, None), pos, station: None });
                }
            }
        }
        let (Some(lat), Some(lon)) = (r.lat, r.lon) else { return Err("place needs an id or lat/lon".into()) };
        self.pinned(lat, lon, r.name.clone()).map(|(end, _)| end)
    }

    pub fn pinned(&self, lat: f64, lon: f64, name: Option<String>) -> Result<(Endpoint, Option<u32>), String> {
        if !in_area(lat, lon) {
            return Err("coordinate outside the supported area".into());
        }
        let pos = LatLon::from_deg(lat, lon);
        let rev = self.search.as_ref().and_then(|s| s.reverse(pos));
        let dist = rev.as_ref().map(|h| h.score.max(0.0).round() as u32);
        let name = name.filter(|n| !n.is_empty()).or_else(|| rev.as_ref().map(|h| h.name.clone())).unwrap_or_else(|| "Pinned location".into());
        let tag = rev.as_ref().map(|h| h.tag.clone()).filter(|t| !t.is_empty());
        let end = Endpoint {
            place: pb::Place {
                id: format!("coord:{lat:.6},{lon:.6}"),
                kind: pb::PlaceKind::Coord as i32,
                name,
                detail: rev.map(|h| h.detail).filter(|d| !d.is_empty()),
                pos: Some(wire::ll(lat, lon)),
                tag,
                ..Default::default()
            },
            pos,
            station: None,
        };
        Ok((end, dist))
    }

    pub fn hit_place(&self, hit: &kante_search::Hit, near: Option<LatLon>) -> pb::Place {
        let dist_m = near.map(|n| n.dist_m(&hit.pos) as u32);
        if let Some(st) = hit.station {
            let mut p = self.station_place(st);
            p.dist_m = dist_m;
            return p;
        }
        pb::Place {
            id: hit.id.clone(),
            kind: (match hit.kind {
                kante_search::HitKind::Station => pb::PlaceKind::Station,
                kante_search::HitKind::Address => pb::PlaceKind::Address,
                kante_search::HitKind::Poi => pb::PlaceKind::Poi,
            }) as i32,
            name: hit.name.clone(),
            detail: (!hit.detail.is_empty()).then(|| hit.detail.clone()),
            pos: Some(wire::ll_of(hit.pos)),
            modes: Vec::new(),
            dist_m,
            icon: Some(hit.icon.clone()),
            category: (!hit.category.is_empty()).then(|| hit.category.clone()),
            info: hit.info.as_deref().cloned().map(Into::into),
            prominence: hit.prominence.map(u32::from),
            tag: (!hit.tag.is_empty()).then(|| hit.tag.clone()),
        }
    }

    pub fn place_end(&self, pos: LatLon, profile: &WalkProfile, name: Option<&str>) -> End {
        match self.walk.as_ref() {
            Some(walk) => End::place_at(walk, self.doors.as_ref(), pos, profile, name),
            None => End::exact(pos, None),
        }
    }

    pub fn reach(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Arc<Reach> {
        let key = reach_key(ep, profile, max_s, to_here);
        let closed = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at));
        let deps = {
            let mut c = self.reaches.lock();
            if let Some(r) = c.get(&key, &closed, None) {
                return r;
            }
            c.deps(&key)
        };
        if let Some(r) = deps.as_ref().and_then(|d| self.reaches.lock().get(&key, &closed, Some(d))) {
            return r;
        }
        let (r, found) = match deps {
            Some(_) => (self.reach_now(ep, profile, max_s, to_here), None),
            None => {
                let (search, best, near, end) = self.reach_ends(ep, profile, max_s, to_here);
                let (r, found) = rayon::join(
                    || self.reach_now_from(ep, &search, best, &near, &end, max_s),
                    || self.reach_hours_from(&search, &near, &end, max_s),
                );
                (Reach { end, ..r }, Some(found))
            }
        };
        let r = Arc::new(r);
        let mut c = self.reaches.lock();
        if let Some(d) = found {
            c.put_deps(key.clone(), d.into());
        }
        c.put(key, closed, r.clone());
        r
    }

    pub fn reach_pair(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> (Arc<Reach>, Arc<Reach>) {
        if far <= reach {
            let r = self.reach(ep, profile, reach, to_here);
            return (r.clone(), r);
        }
        let (k_near, k_far) = (reach_key(ep, profile, reach, to_here), reach_key(ep, profile, far, to_here));
        let closed = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at));
        let (hit_n, hit_f, d_near, d_far) = {
            let mut c = self.reaches.lock();
            let (dn, df) = (c.deps(&k_near), c.deps(&k_far));
            (c.get(&k_near, &closed, dn.as_deref()), c.get(&k_far, &closed, df.as_deref()), dn, df)
        };
        match (hit_n, hit_f) {
            (Some(rn), Some(rf)) => (rn, rf),
            (Some(rn), None) => (rn, self.reach(ep, profile, far, to_here)),
            (None, Some(rf)) => (self.reach(ep, profile, reach, to_here), rf),
            (None, None) => {
                let (rn, rf, deps_n, deps_f) = self.compute_reach_pair(ep, profile, reach, far, to_here, d_near, d_far);
                let mut c = self.reaches.lock();
                c.put_deps(k_near.clone(), deps_n);
                c.put_deps(k_far.clone(), deps_f);
                c.put(k_near, closed.clone(), rn.clone());
                c.put(k_far, closed, rf.clone());
                (rn, rf)
            }
        }
    }

    pub fn warm_end(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> bool {
        let Some(walk) = self.walk.as_ref() else { return false };
        let key = reach_key(ep, profile, max_s, to_here);
        let closed = walk.closed_ways(profile.at);
        let deps = {
            let c = self.reaches.lock();
            if c.warm_for(&key, &closed) {
                return false;
            }
            c.deps(&key)
        };
        let (r, deps) = match deps {
            Some(d) => (Arc::new(self.reach_now(ep, profile, max_s, to_here)), d),
            None => {
                let (search, best, near, end) = self.reach_ends(ep, profile, max_s, to_here);
                let (r, found) = rayon::join(
                    || self.reach_now_from(ep, &search, best, &near, &end, max_s),
                    || self.reach_hours_from(&search, &near, &end, max_s),
                );
                (Arc::new(Reach { end, ..r }), found.into())
            }
        };
        self.reaches.lock().put_warm(key, closed, deps, r);
        true
    }

    pub fn warm_pair(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> usize {
        if far <= reach {
            return self.warm_end(ep, profile, reach, to_here) as usize;
        }
        let Some(walk) = self.walk.as_ref() else { return 0 };
        let (k_near, k_far) = (reach_key(ep, profile, reach, to_here), reach_key(ep, profile, far, to_here));
        let closed = walk.closed_ways(profile.at);
        let (warm_n, warm_f, d_near, d_far) = {
            let c = self.reaches.lock();
            (c.warm_for(&k_near, &closed), c.warm_for(&k_far, &closed), c.deps(&k_near), c.deps(&k_far))
        };
        match (warm_n, warm_f) {
            (true, true) => 0,
            (true, false) => self.warm_end(ep, profile, far, to_here) as usize,
            (false, true) => self.warm_end(ep, profile, reach, to_here) as usize,
            (false, false) => {
                let (rn, rf, deps_n, deps_f) = self.compute_reach_pair(ep, profile, reach, far, to_here, d_near, d_far);
                let mut c = self.reaches.lock();
                c.put_warm(k_near, closed.clone(), deps_n, rn);
                c.put_warm(k_far, closed, deps_f, rf);
                2
            }
        }
    }

    #[allow(clippy::too_many_arguments, clippy::type_complexity)]
    fn compute_reach_pair(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        reach: Secs,
        far: Secs,
        to_here: bool,
        d_near: Option<Arc<[u32]>>,
        d_far: Option<Arc<[u32]>>,
    ) -> (Arc<Reach>, Arc<Reach>, Arc<[u32]>, Arc<[u32]>) {
        let (search, best, near_far, end) = self.reach_ends(ep, profile, far, to_here);
        let need_deps = d_near.is_none() || d_far.is_none();
        let ((rn, rf), found) = rayon::join(
            || self.reach_now_pair(ep, &search, best, &near_far, &end, reach, far),
            || need_deps.then(|| self.reach_hours_from(&search, &near_far, &end, far)),
        );
        let found: Option<Arc<[u32]>> = found.map(Into::into);
        let deps_n = d_near.or_else(|| found.clone()).unwrap_or_else(|| Arc::from([]));
        let deps_f = d_far.or(found).unwrap_or_else(|| Arc::from([]));
        (Arc::new(Reach { end: end.clone(), ..rn }), Arc::new(Reach { end, ..rf }), deps_n, deps_f)
    }

    fn reach_ends(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> (WalkProfile, FxHashMap<StopIdx, Secs>, Vec<StopIdx>, End) {
        let search = WalkProfile { backwards: to_here, ..*profile };
        let mut best: FxHashMap<StopIdx, Secs> = FxHashMap::default();
        if let Some(st) = ep.station {
            for &s in &self.tt.stations[st as usize].stops {
                best.insert(s, 0);
            }
        }
        let radius = max_s as f32 * search.speed_mps;
        let mut near = Vec::new();
        self.stop_grid.around(ep.pos, radius, |s| {
            if !best.contains_key(&s) && self.tt.stops[s as usize].pos.dist_m(&ep.pos) <= radius {
                near.push(s);
            }
        });
        let end = match (ep.station, self.walk.as_ref()) {
            (Some(_), Some(walk)) => End::station(walk, self.doors.as_ref(), ep.pos, &search),
            (None, Some(walk)) => End::place_at(walk, self.doors.as_ref(), ep.pos, &search, Some(ep.place.name.as_str())),
            _ => End::exact(ep.pos, None),
        };
        (search, best, near, end)
    }

    fn reach_hours_from(&self, profile: &WalkProfile, near: &[StopIdx], end: &End, max_s: Secs) -> Vec<u32> {
        let Some(walk) = self.walk.as_ref() else { return Vec::new() };
        let froms: Vec<(Snap, f32, f32)> = end.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect();
        let targets: Vec<Snap> = near.iter().filter_map(|&s| self.link(s).map(|l| l.snap())).collect();
        walk.hours_within(&froms, &targets, profile, max_s as f32)
    }

    fn reach_now(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Reach {
        let (search, best, near, end) = self.reach_ends(ep, profile, max_s, to_here);
        Reach { end: end.clone(), ..self.reach_now_from(ep, &search, best, &near, &end, max_s) }
    }

    fn reach_now_from(&self, ep: &Endpoint, profile: &WalkProfile, best: FxHashMap<StopIdx, Secs>, near: &[StopIdx], end: &End, max_s: Secs) -> Reach {
        let (mut idx, mut targets) = (Vec::new(), Vec::new());
        let costs = if let (Some(walk), false) = (self.walk.as_ref(), end.joins.is_empty()) {
            idx.reserve(near.len());
            targets.reserve(near.len());
            for (i, &s) in near.iter().enumerate() {
                if let Some(l) = self.link(s) {
                    idx.push(i);
                    targets.push(l.snap());
                }
            }
            ends::reach_costs(walk, end, &targets, profile, max_s as f32, (max_s - ACCESS_BUFFER_S).max(0) as f32)
        } else {
            Vec::new()
        };
        self.finish_reach(ep, profile, best, near, end, &idx, costs, max_s)
    }

    #[allow(clippy::too_many_arguments)]
    fn reach_now_pair(&self, ep: &Endpoint, profile: &WalkProfile, best: FxHashMap<StopIdx, Secs>, near_far: &[StopIdx], end: &End, reach: Secs, far: Secs) -> (Reach, Reach) {
        let radius_near = reach as f32 * profile.speed_mps;
        let near_short: Vec<StopIdx> = near_far.iter().copied().filter(|&s| self.tt.stops[s as usize].pos.dist_m(&ep.pos) <= radius_near).collect();
        let Some(walk) = self.walk.as_ref().filter(|_| !end.joins.is_empty()) else {
            return (
                self.finish_reach(ep, profile, best.clone(), &near_short, end, &[], Vec::new(), reach),
                self.finish_reach(ep, profile, best, near_far, end, &[], Vec::new(), far),
            );
        };
        let (mut idx_far, mut targets_far) = (Vec::with_capacity(near_far.len()), Vec::with_capacity(near_far.len()));
        let (mut idx_short, mut targets_short, mut short_in_far) = (Vec::with_capacity(near_short.len()), Vec::with_capacity(near_short.len()), Vec::with_capacity(near_short.len()));
        let mut si = 0usize;
        for (i, &s) in near_far.iter().enumerate() {
            let is_short = near_short.get(si) == Some(&s);
            if let Some(l) = self.link(s) {
                let (snap, k) = (l.snap(), targets_far.len());
                idx_far.push(i);
                targets_far.push(snap);
                if is_short {
                    idx_short.push(si);
                    targets_short.push(snap);
                    short_in_far.push(k);
                }
            }
            si += is_short as usize;
        }
        let mut doubts: Vec<u8> = end.joins.iter().map(|j| j.doubt).collect();
        doubts.sort_unstable();
        doubts.dedup();
        let index0: Vec<usize> = (0..end.joins.len()).filter(|&k| end.joins[k].doubt == doubts[0]).collect();
        let src0: Vec<(Snap, f32, f32)> = index0.iter().map(|&k| (end.joins[k].snap, end.joins[k].extra_m, end.joins[k].pen_s)).collect();
        let raw0_far = walk.many_to_many_raw(&src0, &targets_far, profile, far as f32);
        let raw0_short: Vec<_> = short_in_far.iter().map(|&k| raw0_far[k]).collect();
        let (costs_short, costs_far) = rayon::join(
            || finish_reach_from_raw0(walk, end, &doubts, &index0, &src0, &targets_short, &raw0_short, profile, reach as f32, (reach - ACCESS_BUFFER_S).max(0) as f32),
            || finish_reach_from_raw0(walk, end, &doubts, &index0, &src0, &targets_far, &raw0_far, profile, far as f32, (far - ACCESS_BUFFER_S).max(0) as f32),
        );
        (
            self.finish_reach(ep, profile, best.clone(), &near_short, end, &idx_short, costs_short, reach),
            self.finish_reach(ep, profile, best, near_far, end, &idx_far, costs_far, far),
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn finish_reach(&self, ep: &Endpoint, profile: &WalkProfile, mut best: FxHashMap<StopIdx, Secs>, near: &[StopIdx], end: &End, idx: &[usize], costs: Vec<Option<(WalkCost, usize)>>, max_s: Secs) -> Reach {
        let speed = profile.speed_mps;
        let mut via: FxHashMap<StopIdx, &'static str> = best.keys().map(|&s| (s, "station")).collect();
        let mut routed = vec![false; near.len()];
        for (k, c) in costs.into_iter().enumerate() {
            let i = idx[k];
            if let Some((c, j)) = c {
                let secs = walk_secs(c.var_m, c.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S;
                routed[i] = true;
                if secs <= max_s {
                    best.insert(near[i], secs);
                    via.insert(near[i], if end.joins[j].door.is_some() { "door" } else { "point" });
                }
            }
        }
        let have_network = !end.joins.is_empty();
        for (i, &s) in near.iter().enumerate() {
            if routed[i] {
                continue;
            }
            let d = self.tt.stops[s as usize].pos.dist_m(&ep.pos);
            if have_network && (self.link(s).is_some() || d > 250.0) {
                continue;
            }
            let secs = (d * 1.35 / speed).ceil() as Secs + ACCESS_BUFFER_S;
            if secs <= max_s {
                best.insert(s, secs);
                via.insert(s, "line");
            }
        }
        let mut stops: Vec<(StopIdx, Secs)> = best.into_iter().collect();
        stops.sort_unstable();
        Reach { stops, end: End::default(), via }
    }
}

#[allow(clippy::too_many_arguments)]
fn finish_reach_from_raw0(
    walk: &WalkRouter,
    end: &End,
    doubts: &[u8],
    index0: &[usize],
    src0: &[(Snap, f32, f32)],
    targets: &[Snap],
    raw0: &[Option<(usize, WalkCost, f32)>],
    profile: &WalkProfile,
    max_s: f32,
    limit_s: f32,
) -> Vec<Option<(WalkCost, usize)>> {
    use rayon::prelude::*;
    const PREFER_AT_MOST: usize = 8;
    let speed = profile.speed_mps.max(0.05);
    let with_target = |c: WalkCost, t: &Snap| WalkCost { var_m: c.var_m + t.dist_m, fix_s: c.fix_s };
    let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;
    let mut out: Vec<Option<(WalkCost, usize)>> = vec![None; targets.len()];
    let mut won_by: Vec<Option<usize>> = vec![None; targets.len()];
    for (i, r) in raw0.iter().enumerate() {
        if let Some((k, c, _)) = *r {
            won_by[i] = Some(k);
            let c = with_target(c, &targets[i]);
            if within(c) {
                out[i] = Some((c, index0[k]));
            }
        }
    }
    let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
    if !left.is_empty() {
        let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
        let mut quick = Vec::new();
        for (j, r) in walk.quickest_many(src0, &sub, profile, limit_s).into_iter().enumerate() {
            if let Some((k, c)) = r {
                let c = with_target(c, &sub[j]);
                if within(c) {
                    quick.push((left[j], c, k));
                }
            }
        }
        let pref: Vec<usize> = quick.iter().map(|q| q.0).filter(|&i| won_by[i].is_some()).collect();
        let mut best: Vec<Option<(f32, WalkCost, usize)>> = vec![None; pref.len()];
        if !pref.is_empty() && src0.len() > 1 {
            let mut ks: Vec<usize> = (0..src0.len()).collect();
            ks.sort_by(|&x, &y| src0[x].1.total_cmp(&src0[y].1).then(x.cmp(&y)));
            ks.truncate(PREFER_AT_MOST);
            ks.sort_unstable();
            let runs: Vec<_> = ks
                .par_iter()
                .map(|&k| {
                    let idxs: Vec<usize> = pref.iter().enumerate().filter(|&(_, &i)| won_by[i] != Some(k)).map(|(j, _)| j).collect();
                    if idxs.is_empty() {
                        return (idxs, Vec::new());
                    }
                    let sub_k: Vec<Snap> = idxs.iter().map(|&j| targets[pref[j]]).collect();
                    (idxs, walk.many_to_many_raw(std::slice::from_ref(&src0[k]), &sub_k, profile, max_s))
                })
                .collect();
            for (k, (idxs, run)) in ks.into_iter().zip(runs) {
                for (j, r) in idxs.into_iter().zip(run) {
                    if let Some((_, c, gen)) = r {
                        let c = with_target(c, &targets[pref[j]]);
                        if within(c) && best[j].is_none_or(|b| gen < b.0) {
                            best[j] = Some((gen, c, k));
                        }
                    }
                }
            }
        }
        for (i, c, k) in quick {
            let (c, k) = pref.iter().position(|&p| p == i).and_then(|j| best[j]).map(|b| (b.1, b.2)).unwrap_or((c, k));
            out[i] = Some((c, index0[k]));
        }
    }
    for &lv in &doubts[1..] {
        let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
        if left.is_empty() {
            break;
        }
        let lv_index: Vec<usize> = (0..end.joins.len()).filter(|&k| end.joins[k].doubt == lv).collect();
        let lv_end = End { joins: lv_index.iter().map(|&k| end.joins[k]).collect(), ..end.clone() };
        let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
        for (j, r) in ends::reach_costs(walk, &lv_end, &sub, profile, max_s, limit_s).into_iter().enumerate() {
            out[left[j]] = r.map(|(c, k)| (c, lv_index[k]));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(n: i32) -> ReachKey {
        let profile = crate::plan::profile_from(&wire::PlanOptions::default());
        ReachKey { pos: LatLon { lat: 469_490_000 + n, lon: 74_391_000 }, station: None, name: "Pinned location".into(), profile, max_s: 1200, to_here: false }
    }
    fn reach(n: u32) -> Arc<Reach> {
        Arc::new(Reach { stops: vec![(n, 60)], end: End::default(), via: FxHashMap::default() })
    }
    const NONE: &[u32] = &[];

    #[test]
    fn address_coordinate_clamped_to_area() {
        let tt = kante_core::Timetable { feed_version: "test-feed".into(), ..Default::default() };
        let mut raw = kante_search::RawData::default();
        let house = LatLon::from_deg(46.94818, 7.44850);
        raw.add_addr("Kramgasse", "49", "3011", "Bern", house);
        let ix = kante_search::build_from_raw(&tt, &raw);
        let id = ix.reverse(house).expect("the house").id;
        let mut app = App::bare(tt);
        app.search = Some(ix);
        let at = |lat: f64, lon: f64| app.resolve(&wire::PlaceRef { id: Some(id.clone()), lat: Some(lat), lon: Some(lon), ..Default::default() }).unwrap().pos;
        assert_eq!(at(46.95, 7.44), LatLon::from_deg(46.95, 7.44));
        for (lat, lon) in [(f64::NAN, 7.44), (46.95, f64::INFINITY), (1e300, 1e300), (-214.7, 7.44), (46.95, 25.0), (0.0, 0.0)] {
            assert_eq!(at(lat, lon), house, "{lat},{lon}");
        }
        let far: wire::PlaceRef = pb::PlaceRef { id: Some(id), pos: Some(pb::Coord { lat_e7: i32::MAX, lon_e7: i32::MIN }), ..Default::default() }.into();
        assert_eq!(app.resolve(&far).unwrap().pos, house);
    }

    #[test]
    fn reach_cache_eviction_deps_and_warm() {
        let mut c = ReachCache::default();
        let r = reach(1);
        c.put(key(1), NONE.into(), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), NONE, None).unwrap(), &r));
        assert!(c.get(&key(2), NONE, None).is_none() && c.get(&key(1), &[7], None).is_none());

        let mut c = ReachCache::default();
        c.put(key(1), Arc::from([3, 7]), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), &[7], Some(&[7, 8])).unwrap(), &r));
        assert!(c.get(&key(1), &[7, 9], Some(&[7, 9])).is_none());
        assert!(c.get(&key(1), NONE, Some(&[7])).is_none());
        assert!(c.get(&key(2), &[3, 7], Some(&[])).is_none());
        c.put_deps(key(1), Arc::from([7, 8]));
        assert_eq!(c.deps(&key(1)).as_deref(), Some(&[7, 8][..]));
        assert!(c.deps(&key(2)).is_none());

        let mut c = ReachCache::default();
        c.put_warm(key(1), Arc::from([3]), Arc::from([3, 4]), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3, 9], None).unwrap(), &r));
        assert!(c.warm_for(&key(1), &[3]) && !c.warm_for(&key(1), &[3, 4]) && !c.warm_for(&key(2), &[3]));
        assert_eq!(c.deps(&key(1)).as_deref(), Some(&[3, 4][..]));
        assert!(c.get(&key(1), &[4], None).is_none());
        for n in 10..10 + REACHES_KEPT as i32 + 1 {
            c.put(key(n), NONE.into(), reach(0));
        }
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3], None).unwrap(), &r));
        for n in 0..WARM_PER_KEY as u32 {
            c.put_warm(key(1), Arc::from([100 + n]), Arc::from([3, 4, 100 + n]), reach(n));
        }
        assert_eq!(c.warm.len(), WARM_PER_KEY);
        assert!(!c.warm_for(&key(1), &[3]));

        let mut c = ReachCache::default();
        for n in 0..REACHES_KEPT as i32 {
            c.put(key(n), NONE.into(), reach(n as u32));
        }
        assert!(c.get(&key(0), NONE, None).is_some());
        c.put(key(-1), NONE.into(), reach(0));
        assert_eq!(c.kept.len(), REACHES_KEPT);
        assert!(c.get(&key(0), NONE, None).is_some() && c.get(&key(1), NONE, None).is_none() && c.get(&key(-1), NONE, None).is_some());
    }
}
