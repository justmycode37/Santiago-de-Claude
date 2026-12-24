//! Server runtime state (`App`), cache loading, place/quay builders, and cached stop-reach searches.

use crate::manifest::{self, Check, Manifest};
use crate::{pb, wire};
use anyhow::{Context, Result};
use kante_core::geo::{grid::FrozenGrid, BBox, CellGrid, LatLon};
use kante_core::{time::Secs, *};
use kante_link::ends::{self, End};
use kante_raptor::Router;
use kante_search::SearchIndex;
use kante_walk::{WalkCost, WalkRouter};
use parking_lot::{Mutex, RwLock};
use rustc_hash::FxHashMap;
use std::collections::VecDeque;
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
        if (b.0 as i64 - a.0 as i64) * (b.1 as i64 - a.1 as i64) <= 250_000 {
            self.0.for_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, f);
        }
    }
    pub fn around(&self, p: LatLon, radius_m: f32, f: impl FnMut(u32)) { self.for_bbox(&BBox::around(p, radius_m), f); }
}

pub struct LiveState {
    pub view: Option<Arc<dyn LiveView>>, pub meta: pb::RealtimeMeta,
    /// When each feed's data is from (`FeedState::as_of`).
    pub siri_at: Option<i64>, pub gtfs_at: Option<i64>,
}

pub struct StopLinks {
    pub links: kante_core::flat::Arr<FlatStopLink>,
    pub side_strings: kante_core::flat::Strs,
}
impl StopLinks {
    #[inline] pub fn get(&self, s: StopIdx) -> Option<&FlatStopLink> { self.links.get(s as usize).filter(|l| l.matched != LinkMatch::None) }
    #[inline] pub fn side_street(&self, l: &FlatStopLink) -> &str { self.side_strings.get(l.side_street as usize).unwrap_or("") }
    #[inline] pub fn side_place(&self, l: &FlatStopLink) -> &str { self.side_strings.get(l.side_place as usize).unwrap_or("") }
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
    pub feeds: Mutex<crate::live::Feeds>,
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
    pub reaches: Mutex<ReachCache>,
    pub last_time: std::sync::OnceLock<Secs>,
    /// The timetable's train numbers, made at the first formation asked for.
    pub train_numbers: std::sync::OnceLock<crate::formation::TrainNumbers>,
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

pub struct Endpoint { pub place: pb::Place, pub pos: LatLon, pub station: Option<StationIdx> }
pub struct Reach { pub stops: Vec<(StopIdx, Secs)>, pub end: End, pub via: FxHashMap<StopIdx, &'static str> }

#[derive(PartialEq, Clone)]
struct ReachKey { pos: LatLon, station: Option<StationIdx>, name: String, profile: WalkProfile, max_s: Secs, to_here: bool }

fn reach_key(ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> ReachKey {
    ReachKey { pos: ep.pos, station: ep.station, name: ep.place.name.clone(), profile: WalkProfile { at: None, ..*profile }, max_s, to_here }
}

const REACHES_KEPT: usize = 128;
const WARM_PER_KEY: usize = 4;

#[derive(Default)]
pub struct ReachCache {
    kept: VecDeque<(ReachKey, Arc<[u32]>, Arc<Reach>)>,
    deps: VecDeque<(ReachKey, Arc<[u32]>)>,
    warm: Vec<Warm>,
}
struct Warm { key: ReachKey, closed: Arc<[u32]>, deps: Arc<[u32]>, reach: Arc<Reach> }

fn alike(a: &[u32], b: &[u32], deps: &[u32]) -> bool {
    deps.iter().all(|h| a.binary_search(h).is_ok() == b.binary_search(h).is_ok())
}
fn push_lru<T>(q: &mut VecDeque<T>, v: T) {
    if q.len() >= REACHES_KEPT { q.pop_front(); }
    q.push_back(v);
}

impl ReachCache {
    fn get(&mut self, key: &ReachKey, closed: &[u32], deps: Option<&[u32]>) -> Option<Arc<Reach>> {
        if let Some(i) = self.kept.iter().rposition(|(k, c, _)| k == key && (**c == *closed || deps.is_some_and(|d| alike(c, closed, d)))) {
            let hit = self.kept.remove(i)?;
            let r = hit.2.clone();
            self.kept.push_back(hit);
            return Some(r);
        }
        self.warm.iter().find(|w| w.key == *key && alike(&w.closed, closed, &w.deps)).map(|w| w.reach.clone())
    }
    fn warm_for(&self, key: &ReachKey, closed: &[u32]) -> bool {
        self.warm.iter().any(|w| w.key == *key && alike(&w.closed, closed, &w.deps))
    }
    pub fn warm_size(&self) -> (usize, usize) {
        use std::mem::size_of;
        let bytes = self.warm.iter().map(|w| {
            let r = &w.reach;
            size_of::<Reach>() + (w.closed.len() + w.deps.len()) * 4 + r.stops.capacity() * size_of::<(StopIdx, Secs)>()
                + r.end.joins.capacity() * size_of::<ends::Join>() + r.via.capacity() * (size_of::<(StopIdx, &str)>() + 1)
        });
        (self.warm.len(), bytes.sum())
    }
    fn put_warm(&mut self, key: ReachKey, closed: Arc<[u32]>, deps: Arc<[u32]>, reach: Arc<Reach>) {
        if self.warm.iter().filter(|w| w.key == key).count() >= WARM_PER_KEY {
            if let Some(i) = self.warm.iter().position(|w| w.key == key) { self.warm.remove(i); }
        }
        self.warm.push(Warm { key, closed, deps, reach });
    }
    fn deps(&self, key: &ReachKey) -> Option<Arc<[u32]>> {
        self.warm.iter().find(|w| w.key == *key).map(|w| &w.deps).or_else(|| self.deps.iter().find(|(k, _)| k == key).map(|(_, d)| d)).cloned()
    }
    fn put_deps(&mut self, key: ReachKey, deps: Arc<[u32]>) {
        if !self.deps.iter().any(|(k, _)| *k == key) { push_lru(&mut self.deps, (key, deps)); }
    }
    fn put(&mut self, key: ReachKey, closed: Arc<[u32]>, r: Arc<Reach>) {
        if let Some(i) = self.kept.iter().position(|(k, c, _)| *k == key && *c == closed) { self.kept.remove(i); }
        push_lru(&mut self.kept, (key, closed, r));
    }
    fn lookup(&mut self, key: &ReachKey, closed: &[u32], warm: bool) -> (Option<Arc<Reach>>, Option<Arc<[u32]>>) {
        let d = self.deps(key);
        let hit = if warm { self.warm_for(key, closed).then(|| self.get(key, closed, None).unwrap()) }
            else { self.get(key, closed, None).or_else(|| d.as_deref().and_then(|d| self.get(key, closed, Some(d)))) };
        (hit, d)
    }
    fn store(&mut self, key: ReachKey, closed: Arc<[u32]>, deps: Arc<[u32]>, r: Arc<Reach>, put_deps: bool, warm: bool) {
        if warm {
            self.put_warm(key, closed, deps, r);
        } else {
            if put_deps { self.put_deps(key.clone(), deps); }
            self.put(key, closed, r);
        }
    }
}

pub const ACCESS_BUFFER_S: Secs = 30;
const SIDE_WORDS: [&str; 8] = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"];
const SIDE_COMPASS: [pb::Compass; 8] = [
    pb::Compass::N, pb::Compass::Ne, pb::Compass::E, pb::Compass::Se, pb::Compass::S, pb::Compass::Sw, pb::Compass::W, pb::Compass::Nw,
];
const MODE_ORDER: [Mode; 11] = [
    Mode::Rail, Mode::Metro, Mode::Tram, Mode::Bus, Mode::Boat, Mode::RackRail,
    Mode::Funicular, Mode::Cableway, Mode::Lift, Mode::OnDemand, Mode::Other,
];

pub fn modes_pb(mask: u16) -> Vec<i32> { MODE_ORDER.iter().filter(|m| mask & m.bit() != 0).map(|m| wire::mode(m.as_str()) as i32).collect() }
pub fn level_f(l: Level2) -> Option<f32> { (l != LEVEL_NONE).then_some(l as f32 * 0.5) }
fn in_area(lat: f64, lon: f64) -> bool { (40.0..=52.0).contains(&lat) && (0.0..=20.0).contains(&lon) }
pub fn load_slopes(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<Slopes> {
    m.id_of(manifest::SLOPES)?;
    io::load::<Slopes>(&built.join(manifest::SLOPES), SLOPES_SCHEMA).ok().filter(|s| s.len() == g.edges.len())
}
pub fn load_attrs(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<WalkAttrs> {
    m.id_of(manifest::WALKATTR)?;
    io::load::<WalkAttrs>(&built.join(manifest::WALKATTR), WALKATTR_SCHEMA).ok().filter(|a| a.fits(g))
}
fn usable(m: &Manifest, built: &Path, file: &str, what_instead: &str) -> bool {
    if let Check::Stale(why) = m.check_file(file) {
        if built.join(file).exists() { eprintln!("  {file} not used ({why}): {what_instead} (run `kante build`)"); }
        return false;
    }
    true
}
fn join2<A: Send, B: Send>(a: impl FnOnce() -> A + Send, b: impl FnOnce() -> B + Send) -> (A, B) {
    if kante_core::mem::report() { (a(), b()) } else { rayon::join(a, b) }
}
fn timed<T>(what: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
    let t = Instant::now();
    let r = kante_core::mem::step(what, f).with_context(|| what.to_string())?;
    eprintln!("  {what}: {:.2}s", t.elapsed().as_secs_f32());
    Ok(r)
}
fn load_opt<T>(ok: bool, name: &str, f: impl FnOnce() -> Result<T>) -> Option<T> {
    ok.then(|| timed(name, f).map_err(|e| eprintln!("  {name} unavailable: {e:#}")).ok()).flatten()
}
fn fit<T>(v: Option<T>, ok: impl FnOnce(&T) -> bool, msg: &str) -> Option<T> {
    v.filter(|x| {
        let good = ok(x);
        if !good { eprintln!("  {msg}"); }
        good
    })
}

impl App {
    fn empty(tt: Arc<Timetable>, router: Router, with_sloids: bool) -> App {
        let mut sloid_stops: FxHashMap<String, Vec<StopIdx>> = FxHashMap::default();
        if with_sloids {
            for (i, s) in tt.stops.iter().enumerate().filter(|(_, s)| !s.sloid.is_empty()) {
                sloid_stops.entry(s.sloid.clone()).or_default().push(i as StopIdx);
            }
        }
        App {
            router, walk: None, links: None, search: None, doors: None, shapes: None,
            fp_normal: Footpaths::default(), fp_step_free: Footpaths::default(), fp_few: Footpaths::default(),
            stop_grid: PointGrid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 250.0),
            station_ids: tt.stations.iter().enumerate().map(|(i, s)| (s.gtfs_id.clone(), i as u32)).collect(),
            stop_ids: tt.stops.iter().enumerate().map(|(i, s)| (s.gtfs_id.clone(), i as u32)).collect(),
            sloid_stops, station_norm: tt.stations.iter().map(|s| text::normalize(&s.name)).collect(),
            live: RwLock::new(LiveState { view: None, meta: Default::default(), siri_at: None, gtfs_at: None }),
            feeds: Default::default(), live_tx: tokio::sync::watch::channel(0).0, shutdown: tokio::sync::watch::channel(false).0,
            heavy: Arc::new(tokio::sync::Semaphore::new(4)), due_slots: per_core(), plan_slots: plan_slots(),
            streams: Default::default(), profiles: Default::default(), occupancy: Default::default(),
            walk_bbox: BBox::from_deg(0.0, 0.0, 0.0, 0.0), walks_abroad: false, data_dir: PathBuf::new(), reaches: Default::default(), last_time: Default::default(), train_numbers: Default::default(), tt,
        }
    }

    pub fn load(data_dir: &Path) -> Result<App> {
        let (built, t0) = (data_dir.join("built"), Instant::now());
        eprintln!("loading caches from {}", built.display());
        let m = Manifest::read(&built);
        for root in [manifest::TIMETABLE, manifest::WALKGRAPH] {
            if let Check::Stale(why) = m.check_file(root) {
                if built.join(root).exists() { eprintln!("  {why}: nothing built from it is used (run `kante build`)"); }
            }
        }
        let ok = |f, instead| usable(&m, &built, f, instead);
        let (search_ok, links_ok) = (ok(manifest::SEARCH, "stations-only search"), ok(manifest::LINKS, "straight-line footpaths"));
        if let Check::Usable(_) = m.check_file(manifest::LINKS) {
            eprintln!("  links.bin was timed with other slopes: changes keep those times until `kante build` runs");
        }
        let (slopes_ok, attrs_ok) = (ok(manifest::SLOPES, "walks timed as if flat"), ok(manifest::WALKATTR, "sidewalks drawn apart, road sizes and opening hours unknown"));
        let (doors_ok, shapes_ok) = (ok(manifest::DOORS, "no doors"), ok(manifest::SHAPES, "vehicles move in straight lines"));
        let walkindex_ok = ok(manifest::WALKINDEX, "the walk index made at start");

        let (tt, ((graph, links), search)) = join2(
            || timed("timetable", || io::load::<Timetable>(&built.join(manifest::TIMETABLE), TIMETABLE_SCHEMA)),
            || join2(
                || {
                    let gp = [manifest::WALKGRAPH, "walkgraph-bern.bin"].iter().map(|f| built.join(f)).find(|p| p.exists());
                    (
                        gp.and_then(|p| load_opt(true, "walk graph", || io::load::<WalkGraph>(&p, WALKGRAPH_SCHEMA))),
                        load_opt(links_ok, "links", || io::load::<LinkData>(&built.join(manifest::LINKS), LINKS_SCHEMA)),
                    )
                },
                || load_opt(search_ok, "search index", || kante_search::load(&built.join(manifest::SEARCH))),
            ),
        );
        let tt = Arc::new(tt?);
        let search = fit(search, |s| s.station_count() as usize == tt.stations.len() && s.feed_version() == tt.feed_version,
            "search.bin was built for another timetable: stations-only search (run `kante build`)");
        let links = fit(links, |l| l.links.len() == tt.stops.len(), "links.bin does not fit the timetable's boarding points: ignoring it (run `kante build`)");

        let pre_bbox = links.as_ref().map(|l| l.walk_bbox).filter(|b| b.min.lat <= b.max.lat);
        let (mut walk_bbox, slopes_path) = (pre_bbox.unwrap_or_else(BBox::empty), built.join(manifest::SLOPES));
        let mut walk = graph.map(|mut g| {
            if pre_bbox.is_none() {
                for n in g.nodes.iter().step_by(64) { walk_bbox.extend(n); }
            }
            match (slopes_ok && slopes_path.exists()).then(|| timed("slopes", || Ok(load_slopes(&m, &built, &g))).ok().flatten()).flatten() {
                Some(s) => g.slopes = s,
                None if !slopes_path.exists() => eprintln!("  no slopes.bin: walks timed as if flat (scripts/fetch-data.sh --elevation, then `kante build`)"),
                None if slopes_ok => eprintln!("  slopes.bin cannot be read or does not fit the walk graph: walks timed as if flat (run `kante build`)"),
                None => {}
            }
            match attrs_ok.then(|| timed("walk attributes", || Ok(load_attrs(&m, &built, &g))).ok().flatten()).flatten() {
                Some(a) => g.attrs = a,
                None if attrs_ok => eprintln!(
                    "  walkattr.bin cannot be read or does not fit the walk graph: sidewalks drawn apart, road sizes and opening hours unknown (run `kante build`)"
                ),
                None => {}
            }
            let (t, g) = (Instant::now(), Arc::new(g));
            let r = walkindex_ok
                .then(|| io::load::<kante_walk::WalkIndex>(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA).ok()).flatten()
                .and_then(|ix| kante_core::mem::step("walk index (walkindex.bin)", || WalkRouter::with_index(g.clone(), ix)))
                .unwrap_or_else(|| kante_core::mem::step("walk index (made at start)", || WalkRouter::new(g)));
            let st = r.index_stats();
            eprintln!("  walk index: {:.2}s ({} junctions with turns or crossings, {} search states, {} MB)",
                t.elapsed().as_secs_f32(), st.junctions, st.search_states, st.net_bytes / 1_000_000);
            r
        });
        if walk.is_none() { walk_bbox = BBox::from_deg(0.0, 0.0, 0.0, 0.0); }
        let doors = load_opt(walk.is_some() && doors_ok, "doors", || io::load::<kante_link::doors::DoorIndex>(&built.join(manifest::DOORS), DOORS_SCHEMA))
            .inspect(|ix| {
                let b = ix.breakdown_mb();
                eprintln!("  door index: {} buildings, {} doors, {} MB (outlines {:.0}, doors {:.0}, ways out {:.0}, addresses {:.0}, grid {:.0})",
                    ix.doors.buildings.len(), ix.doors.doors.len(), ix.heap_bytes() >> 20, b[0], b[1], b[2], b[3], b[4]);
            });
        let (stop_links, fp_normal, fp_step_free, fp_few) = match links {
            Some(l) if walk.is_some() => {
                let few = if l.few.off.len() == tt.stops.len() + 1 { l.few }
                    else { kante_core::mem::step("footpaths for few changes", || Footpaths::merge_few(&l.normal, &l.step_free)) };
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
        if !shapes_path.exists() { eprintln!("  no shapes.bin: vehicles move in straight lines between stops (run `kante build`)"); }
        let shapes = fit(
            load_opt(shapes_ok && shapes_path.exists(), "shapes", || io::load::<kante_shapes::Shapes>(&shapes_path, kante_shapes::SHAPES_SCHEMA)),
            |sh| sh.pattern_shape.len() == tt.patterns.len(),
            "shapes.bin does not fit the timetable's patterns: vehicles move in straight lines (run `kante build`)",
        ).map(|mut sh| {
            kante_core::mem::step("shapes measured", || sh.measure());
            sh
        });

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
        kante_core::mem::step("router: footpaths prepared", || for fp in [&fp_normal, &fp_step_free, &fp_few] { router.prepare_footpaths(fp); });
        eprintln!("  router: {:.2}s", t.elapsed().as_secs_f32());

        let maps_heap = kante_core::mem::heap();
        let mut app = Self::empty(tt, router, true);
        app.walks_abroad = walk.is_some() && m.built_with(manifest::WALKGRAPH, manifest::BORDER, ".osm.pbf");
        (app.walk, app.links, app.fp_normal, app.fp_step_free, app.fp_few) = (walk, stop_links, fp_normal, fp_step_free, fp_few);
        (app.search, app.walk_bbox, app.data_dir, app.doors, app.shapes) = (search, walk_bbox, data_dir.to_path_buf(), doors, shapes);
        if kante_core::mem::report() {
            eprintln!("  mem: stop grid and id maps: +{:.1} MB heap; {}", (kante_core::mem::heap() - maps_heap) as f64 / 1e6, kante_core::mem::line());
        }
        eprintln!(
            "ready in {:.2}s: {} stations, {} boarding points, {} trips, {} footpaths, walking {}, search {}",
            t0.elapsed().as_secs_f32(), app.tt.stations.len(), app.tt.stops.len(), app.tt.trips.len(), app.fp_normal.len(),
            if app.walk.is_some() { "on" } else { "off" }, if app.search.is_some() { "full" } else { "stations only" },
        );
        Ok(app)
    }

    #[cfg(test)]
    pub fn bare(tt: Timetable) -> App {
        let tt = Arc::new(tt);
        Self::empty(tt.clone(), Router::new(tt), false)
    }

    pub fn last_time(&self) -> Secs {
        *self.last_time.get_or_init(|| (0..self.tt.trips.len()).filter_map(|t| self.tt.trip_times(t as TripIdx).last()).max().unwrap_or(0))
    }

    #[inline] pub fn stop_station(&self, s: StopIdx) -> StationIdx { self.tt.stops[s as usize].station }
    #[inline] pub fn stop_name(&self, s: StopIdx) -> &str { &self.tt.stations[self.stop_station(s) as usize].name }
    #[inline] pub fn trip_stops(&self, t: TripIdx) -> &[StopIdx] { self.tt.pattern_stops(self.tt.trips[t as usize].pattern) }
    pub fn quays_of(&self, id: &str) -> Vec<StopIdx> {
        self.sloid_stops.get(id).cloned().unwrap_or_else(|| self.stop_ids.get(id).map(|&s| vec![s]).unwrap_or_default())
    }
    pub fn live_view(&self) -> Option<Arc<dyn LiveView>> { self.live.read().view.clone() }
    pub fn bump_live(&self) { self.live_tx.send_modify(|v| *v += 1); }
    pub fn footpaths_for(&self, p: &WalkProfile) -> &Footpaths {
        match p.stairs {
            StairsPref::Never => &self.fp_step_free,
            StairsPref::Avoid => &self.fp_few,
            StairsPref::Ok if !p.escalators || p.wheelchair => &self.fp_few,
            StairsPref::Ok => &self.fp_normal,
        }
    }
    pub fn link(&self, s: StopIdx) -> Option<&FlatStopLink> { self.links.as_ref().and_then(|l| l.get(s)) }
    pub(crate) fn station_end(&self, st: StationIdx) -> Endpoint {
        Endpoint { place: self.station_place(st), pos: self.tt.stations[st as usize].pos, station: Some(st) }
    }

    pub fn station_place(&self, st: StationIdx) -> pb::Place {
        let s = &self.tt.stations[st as usize];
        pb::Place {
            id: format!("st:{}", s.gtfs_id), kind: pb::PlaceKind::Station as i32, name: s.name.clone(),
            pos: Some(wire::ll_of(s.pos)), modes: modes_pb(s.modes), icon: Some("station".into()), ..Default::default()
        }
    }

    pub fn line_badge(&self, trip: TripIdx) -> pb::Line {
        let line = self.tt.trip_line(trip);
        let internal = matches!(line.mode, Mode::Funicular | Mode::Cableway | Mode::Lift) && line.name.len() >= 3 && line.name.chars().all(|c| c.is_ascii_digit());
        pb::Line {
            name: if internal { String::new() } else { line.name.clone() }, category: line.category.clone(),
            mode: wire::mode(line.mode.as_str()) as i32,
            operator: self.tt.agencies.get(line.agency as usize).map(|a| a.name.clone()).unwrap_or_default(),
        }
    }

    pub fn quay(&self, s: StopIdx) -> pb::Quay {
        let (stop, station) = (&self.tt.stops[s as usize], &self.tt.stations[self.stop_station(s) as usize]);
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let noun = match () {
            _ if stop.precision == Precision::Station => pb::QuayNoun::Stop,
            _ if stop.modes & railish != 0 => if stop.label.is_empty() { pb::QuayNoun::Edge } else { pb::QuayNoun::Track },
            _ if stop.modes & Mode::Boat.bit() != 0 => pb::QuayNoun::Pier,
            _ if !stop.label.is_empty() => pb::QuayNoun::Bay,
            _ => pb::QuayNoun::Edge,
        };
        let link = self.link(s);
        let side = link.and_then(|l| {
            let links = self.links.as_ref()?;
            if l.side_side > 7 || l.side_ref_kind > 2 || (noun == pb::QuayNoun::Track && !stop.label.is_empty()) {
                return None;
            }
            let (of, generic) = match l.side_ref_kind {
                0 => (pb::SideOf::Road, "the road"), 1 => (pb::SideOf::TramTrack, "the tram tracks"), _ => (pb::SideOf::RailTrack, "the tracks"),
            };
            let (word, street, place) = (SIDE_WORDS[l.side_side as usize], links.side_street(l), links.side_place(l));
            let text = if !street.is_empty() { format!("{word} side of {street}") }
                else if !place.is_empty() { format!("on {place}, {word} side of {generic}") }
                else { format!("{word} side of {generic}") };
            Some(pb::QuaySide {
                street: if street.is_empty() { place } else { street }.to_string(),
                side: SIDE_COMPASS[l.side_side as usize] as i32, of: of as i32, text,
            })
        });
        let precision = match stop.precision {
            Precision::Edge => pb::QuayPrecision::Edge, Precision::EdgeAtStation => pb::QuayPrecision::EdgeAtStation, Precision::Station => pb::QuayPrecision::Station,
        };
        let access = match stop.access {
            QuayAccess::Unknown => pb::QuayAccess::Unspecified, QuayAccess::Autonomous => pb::QuayAccess::Autonomous,
            QuayAccess::Assisted => pb::QuayAccess::Assisted, QuayAccess::AssistedOnNotice => pb::QuayAccess::AssistedOnNotice,
            QuayAccess::NotAccessible => pb::QuayAccess::NotAccessible,
        };
        pb::Quay {
            id: stop.gtfs_id.clone(), sloid: stop.sloid.clone(), station_id: format!("st:{}", station.gtfs_id),
            station_name: station.name.clone(), label: stop.label.clone(),
            sectors: (!stop.sectors.is_empty()).then(|| stop.sectors.clone()), noun: noun as i32, pos: Some(wire::ll_of(stop.pos)),
            precision: precision as i32, level: link.and_then(|l| level_f(l.level)), side, access: access as i32, modes: modes_pb(stop.modes),
        }
    }

    pub fn resolve(&self, r: &wire::PlaceRef) -> Result<Endpoint, String> {
        if let Some(id) = r.id.as_deref() {
            if let Some(st) = id.strip_prefix("st:") {
                return Ok(self.station_end(*self.station_ids.get(st).ok_or_else(|| format!("unknown station {id}"))?));
            }
            if id.starts_with("addr:") || id.starts_with("poi:") {
                if let Some(hit) = self.search.as_ref().and_then(|s| s.resolve(id)) {
                    let pos = match (r.lat, r.lon) { (Some(lat), Some(lon)) if in_area(lat, lon) => LatLon::from_deg(lat, lon), _ => hit.pos };
                    return Ok(Endpoint { place: self.hit_place(&hit, None), pos, station: None });
                }
            }
        }
        let (Some(lat), Some(lon)) = (r.lat, r.lon) else { return Err("place needs an id or lat/lon".into()) };
        self.pinned(lat, lon, r.name.clone()).map(|(end, _)| end)
    }

    pub fn pinned(&self, lat: f64, lon: f64, name: Option<String>) -> Result<(Endpoint, Option<u32>), String> {
        if !in_area(lat, lon) { return Err("coordinate outside the supported area".into()); }
        let pos = LatLon::from_deg(lat, lon);
        let rev = self.search.as_ref().and_then(|s| s.reverse(pos));
        let dist = rev.as_ref().map(|h| h.score.max(0.0).round() as u32);
        let name = name.filter(|n| !n.is_empty()).or_else(|| rev.as_ref().map(|h| h.name.clone())).unwrap_or_else(|| "Pinned location".into());
        let tag = rev.as_ref().map(|h| h.tag.clone()).filter(|t| !t.is_empty());
        let place = pb::Place {
            id: format!("coord:{lat:.6},{lon:.6}"), kind: pb::PlaceKind::Coord as i32, name,
            detail: rev.map(|h| h.detail).filter(|d| !d.is_empty()), pos: Some(wire::ll(lat, lon)), tag, ..Default::default()
        };
        Ok((Endpoint { place, pos, station: None }, dist))
    }

    pub fn hit_place(&self, hit: &kante_search::Hit, near: Option<LatLon>) -> pb::Place {
        let dist_m = near.map(|n| n.dist_m(&hit.pos) as u32);
        if let Some(st) = hit.station {
            let mut p = self.station_place(st);
            p.dist_m = dist_m;
            return p;
        }
        let kind = match hit.kind {
            kante_search::HitKind::Station => pb::PlaceKind::Station,
            kante_search::HitKind::Address => pb::PlaceKind::Address,
            kante_search::HitKind::Poi => pb::PlaceKind::Poi,
        };
        let opt = |s: &String| (!s.is_empty()).then(|| s.clone());
        pb::Place {
            id: hit.id.clone(), kind: kind as i32, name: hit.name.clone(), detail: opt(&hit.detail), pos: Some(wire::ll_of(hit.pos)),
            modes: Vec::new(), dist_m, icon: Some(hit.icon.clone()), category: opt(&hit.category),
            info: hit.info.as_deref().cloned().map(Into::into), prominence: hit.prominence.map(u32::from), tag: opt(&hit.tag),
        }
    }

    pub fn place_end(&self, pos: LatLon, profile: &WalkProfile, name: Option<&str>) -> End {
        match self.walk.as_ref() {
            Some(walk) => End::place_at(walk, self.doors.as_ref(), pos, profile, name),
            None => End::exact(pos, None),
        }
    }

    fn reach_one(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool, warm: bool) -> (Arc<Reach>, usize) {
        let (key, closed) = (reach_key(ep, profile, max_s, to_here), self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at)));
        let (hit, deps) = self.reaches.lock().lookup(&key, &closed, warm);
        if let Some(r) = hit { return (r, 0); }
        let (had, (search, best, near, end)) = (deps.is_some(), self.reach_ends(ep, profile, max_s, to_here));
        let (r, found) = match deps {
            Some(d) => (Arc::new(Reach { end: end.clone(), ..self.reach_now_from(ep, &search, best, &near, &end, max_s) }), d),
            None => {
                let (r, found) = rayon::join(
                    || self.reach_now_from(ep, &search, best, &near, &end, max_s),
                    || self.reach_hours_from(&search, &near, &end, max_s),
                );
                (Arc::new(Reach { end, ..r }), found.into())
            }
        };
        self.reaches.lock().store(key, closed, found, r.clone(), !had, warm);
        (r, 1)
    }

    pub fn reach(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Arc<Reach> {
        self.reach_one(ep, profile, max_s, to_here, false).0
    }

    fn pair_inner(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool, warm: bool) -> (Arc<Reach>, Arc<Reach>, usize) {
        if far <= reach {
            let (r, n) = self.reach_one(ep, profile, reach, to_here, warm);
            return (r.clone(), r, n);
        }
        let (k_near, k_far) = (reach_key(ep, profile, reach, to_here), reach_key(ep, profile, far, to_here));
        let closed = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at));
        let ((hit_n, d_near), (hit_f, d_far)) = {
            let mut c = self.reaches.lock();
            (c.lookup(&k_near, &closed, warm), c.lookup(&k_far, &closed, warm))
        };
        match (hit_n, hit_f) {
            (Some(rn), Some(rf)) => (rn, rf, 0),
            (Some(rn), None) => {
                let (rf, n) = self.reach_one(ep, profile, far, to_here, warm);
                (rn, rf, n)
            }
            (None, Some(rf)) => {
                let (rn, n) = self.reach_one(ep, profile, reach, to_here, warm);
                (rn, rf, n)
            }
            (None, None) => {
                let (search, best, near_far, end) = self.reach_ends(ep, profile, far, to_here);
                let ((rn, rf), found) = rayon::join(
                    || self.reach_now_pair(ep, &search, best, &near_far, &end, reach, far),
                    || (d_near.is_none() || d_far.is_none()).then(|| self.reach_hours_from(&search, &near_far, &end, far)),
                );
                let found: Option<Arc<[u32]>> = found.map(Into::into);
                let (deps_n, deps_f) = (d_near.or_else(|| found.clone()).unwrap_or_else(|| Arc::from([])), d_far.or(found).unwrap_or_else(|| Arc::from([])));
                let (rn, rf) = (Arc::new(Reach { end: end.clone(), ..rn }), Arc::new(Reach { end, ..rf }));
                let mut c = self.reaches.lock();
                c.store(k_near, closed.clone(), deps_n, rn.clone(), true, warm);
                c.store(k_far, closed, deps_f, rf.clone(), true, warm);
                (rn, rf, 2)
            }
        }
    }

    pub fn reach_pair(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> (Arc<Reach>, Arc<Reach>) {
        let (rn, rf, _) = self.pair_inner(ep, profile, reach, far, to_here, false);
        (rn, rf)
    }
    pub fn warm_pair(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> usize {
        if self.walk.is_none() { 0 } else { self.pair_inner(ep, profile, reach, far, to_here, true).2 }
    }

    fn reach_ends(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> (WalkProfile, FxHashMap<StopIdx, Secs>, Vec<StopIdx>, End) {
        let search = WalkProfile { backwards: to_here, ..*profile };
        let best: FxHashMap<StopIdx, Secs> = ep.station.map(|st| self.tt.stations[st as usize].stops.iter().map(|&s| (s, 0)).collect()).unwrap_or_default();
        let (radius, mut near) = (max_s as f32 * search.speed_mps, Vec::new());
        self.stop_grid.around(ep.pos, radius, |s| if !best.contains_key(&s) && self.tt.stops[s as usize].pos.dist_m(&ep.pos) <= radius { near.push(s); });
        let end = match (ep.station, self.walk.as_ref()) {
            (Some(_), Some(walk)) => End::station(walk, self.doors.as_ref(), ep.pos, &search),
            (None, Some(walk)) => End::place_at(walk, self.doors.as_ref(), ep.pos, &search, Some(ep.place.name.as_str())),
            _ => End::exact(ep.pos, None),
        };
        (search, best, near, end)
    }

    fn reach_hours_from(&self, profile: &WalkProfile, near: &[StopIdx], end: &End, max_s: Secs) -> Vec<u32> {
        let Some(walk) = self.walk.as_ref() else { return Vec::new() };
        let froms: Vec<_> = end.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect();
        let targets: Vec<_> = near.iter().filter_map(|&s| self.link(s).map(|l| l.snap())).collect();
        walk.hours_within(&froms, &targets, profile, max_s as f32)
    }

    fn reach_now_from(&self, ep: &Endpoint, profile: &WalkProfile, best: FxHashMap<StopIdx, Secs>, near: &[StopIdx], end: &End, max_s: Secs) -> Reach {
        let (mut idx, mut targets) = (Vec::new(), Vec::new());
        let costs = if let (Some(walk), false) = (self.walk.as_ref(), end.joins.is_empty()) {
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
        let (mut idx_short, mut targets_short, mut short_in_far, mut si) = (Vec::new(), Vec::new(), Vec::new(), 0usize);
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
        let src0: Vec<_> = index0.iter().map(|&k| (end.joins[k].snap, end.joins[k].extra_m, end.joins[k].pen_s)).collect();
        let limit = |max_s: Secs| (max_s - ACCESS_BUFFER_S).max(0) as f32;
        let (quick_far, raw0_far) = ends::quick_then_preferred(walk, &src0, &targets_far, profile, far as f32, limit(far));
        let (quick_short, raw0_short): (Vec<_>, Vec<_>) = short_in_far.iter().map(|&k| (quick_far[k], raw0_far[k])).unzip();
        let (costs_short, costs_far) = rayon::join(
            || finish_reach_from_raw0(walk, end, &doubts, &index0, &src0, &targets_short, &quick_short, &raw0_short, profile, reach as f32, limit(reach)),
            || finish_reach_from_raw0(walk, end, &doubts, &index0, &src0, &targets_far, &quick_far, &raw0_far, profile, far as f32, limit(far)),
        );
        (
            self.finish_reach(ep, profile, best.clone(), &near_short, end, &idx_short, costs_short, reach),
            self.finish_reach(ep, profile, best, near_far, end, &idx_far, costs_far, far),
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn finish_reach(
        &self, ep: &Endpoint, profile: &WalkProfile, mut best: FxHashMap<StopIdx, Secs>,
        near: &[StopIdx], end: &End, idx: &[usize], costs: Vec<Option<(WalkCost, usize)>>, max_s: Secs,
    ) -> Reach {
        let (speed, mut routed) = (profile.speed_mps, vec![false; near.len()]);
        let mut via: FxHashMap<StopIdx, &'static str> = best.keys().map(|&s| (s, "station")).collect();
        for (k, c) in costs.into_iter().enumerate() {
            if let Some((c, j)) = c {
                let (i, secs) = (idx[k], walk_secs(c.var_m, c.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
                routed[i] = true;
                if secs <= max_s {
                    best.insert(near[i], secs);
                    via.insert(near[i], if end.joins[j].door.is_some() { "door" } else { "point" });
                }
            }
        }
        let have_network = !end.joins.is_empty();
        for (i, &s) in near.iter().enumerate() {
            let d = self.tt.stops[s as usize].pos.dist_m(&ep.pos);
            if routed[i] || (have_network && (self.link(s).is_some() || d > 250.0)) { continue; }
            let secs = (d * 1.35 / speed).ceil() as Secs + ACCESS_BUFFER_S;
            if secs <= max_s {
                best.insert(s, secs);
                via.insert(s, "line");
            }
        }
        let mut stops: Vec<_> = best.into_iter().collect();
        stops.sort_unstable();
        Reach { stops, end: End::default(), via }
    }
}

#[allow(clippy::too_many_arguments)]
fn finish_reach_from_raw0(
    walk: &WalkRouter, end: &End, doubts: &[u8], index0: &[usize], src0: &[(Snap, f32, f32)], targets: &[Snap],
    quick: &[Option<(usize, WalkCost)>], raw0: &[Option<(usize, WalkCost, f32)>], profile: &WalkProfile, max_s: f32, limit_s: f32,
) -> Vec<Option<(WalkCost, usize)>> {
    use rayon::prelude::*;
    const PREFER_AT_MOST: usize = 8;
    let speed = profile.speed_mps.max(0.05);
    let with_target = |c: WalkCost, t: &Snap| WalkCost { var_m: c.var_m + t.dist_m, fix_s: c.fix_s };
    let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;
    let (mut out, mut won_by) = (vec![None; targets.len()], vec![None; targets.len()]);
    for (i, r) in raw0.iter().enumerate() {
        if let Some((k, c, _)) = *r {
            won_by[i] = Some(k);
            let c = with_target(c, &targets[i]);
            if within(c) { out[i] = Some((c, index0[k])); }
        }
    }
    let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
    if !left.is_empty() {
        let quick: Vec<_> = left.into_iter().filter_map(|i| {
            let (k, c) = quick[i]?;
            let c = with_target(c, &targets[i]);
            within(c).then_some((i, c, k))
        }).collect();
        let pref: Vec<usize> = quick.iter().map(|q| q.0).filter(|&i| won_by[i].is_some()).collect();
        let mut best: Vec<Option<(f32, WalkCost, usize)>> = vec![None; pref.len()];
        if !pref.is_empty() && src0.len() > 1 {
            let mut ks: Vec<usize> = (0..src0.len()).collect();
            ks.sort_by(|&x, &y| src0[x].1.total_cmp(&src0[y].1).then(x.cmp(&y)));
            ks.truncate(PREFER_AT_MOST);
            ks.sort_unstable();
            let runs: Vec<_> = ks.par_iter().map(|&k| {
                let idxs: Vec<usize> = pref.iter().enumerate().filter(|&(_, &i)| won_by[i] != Some(k)).map(|(j, _)| j).collect();
                let sub_k: Vec<Snap> = idxs.iter().map(|&j| targets[pref[j]]).collect();
                let run = if idxs.is_empty() { Vec::new() } else { walk.many_to_many_raw(std::slice::from_ref(&src0[k]), &sub_k, profile, max_s) };
                (idxs, run)
            }).collect();
            for (k, (idxs, run)) in ks.into_iter().zip(runs) {
                for (j, r) in idxs.into_iter().zip(run) {
                    if let Some((_, c, gen)) = r {
                        let c = with_target(c, &targets[pref[j]]);
                        if within(c) && best[j].is_none_or(|b| gen < b.0) { best[j] = Some((gen, c, k)); }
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
        if left.is_empty() { break; }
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
        ReachKey {
            pos: LatLon { lat: 469_490_000 + n, lon: 74_391_000 }, station: None, name: "Pinned location".into(),
            profile: crate::plan::profile_from(&wire::PlanOptions::default()), max_s: 1200, to_here: false,
        }
    }
    fn reach(n: u32) -> Arc<Reach> { Arc::new(Reach { stops: vec![(n, 60)], end: End::default(), via: FxHashMap::default() }) }
    const NONE: &[u32] = &[];

    #[test]
    fn address_coordinate_clamped_to_area() {
        let (tt, mut raw, house) = (Timetable { feed_version: "test-feed".into(), ..Default::default() }, kante_search::RawData::default(), LatLon::from_deg(46.94818, 7.44850));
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
        let (mut c, r) = (ReachCache::default(), reach(1));
        c.put(key(1), NONE.into(), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), NONE, None).unwrap(), &r));
        assert!(c.get(&key(2), NONE, None).is_none() && c.get(&key(1), &[7], None).is_none());

        let mut c = ReachCache::default();
        c.put(key(1), Arc::from([3, 7]), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), &[7], Some(&[7, 8])).unwrap(), &r));
        for (k, cl, d) in [(1, &[7, 9][..], &[7, 9][..]), (1, NONE, &[7]), (2, &[3, 7], &[])] {
            assert!(c.get(&key(k), cl, Some(d)).is_none());
        }
        c.put_deps(key(1), Arc::from([7, 8]));
        assert_eq!((c.deps(&key(1)).as_deref(), c.deps(&key(2))), (Some(&[7, 8][..]), None));

        let mut c = ReachCache::default();
        c.put_warm(key(1), Arc::from([3]), Arc::from([3, 4]), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3, 9], None).unwrap(), &r));
        assert!(c.warm_for(&key(1), &[3]) && !c.warm_for(&key(1), &[3, 4]) && !c.warm_for(&key(2), &[3]));
        assert_eq!((c.deps(&key(1)).as_deref(), c.get(&key(1), &[4], None).is_none()), (Some(&[3, 4][..]), true));
        for n in 10..10 + REACHES_KEPT as i32 + 1 { c.put(key(n), NONE.into(), reach(0)); }
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3], None).unwrap(), &r));
        for n in 0..WARM_PER_KEY as u32 { c.put_warm(key(1), Arc::from([100 + n]), Arc::from([3, 4, 100 + n]), reach(n)); }
        assert!(c.warm.len() == WARM_PER_KEY && !c.warm_for(&key(1), &[3]));

        let mut c = ReachCache::default();
        for n in 0..REACHES_KEPT as i32 { c.put(key(n), NONE.into(), reach(n as u32)); }
        assert!(c.get(&key(0), NONE, None).is_some());
        c.put(key(-1), NONE.into(), reach(0));
        assert!(c.kept.len() == REACHES_KEPT && c.get(&key(0), NONE, None).is_some() && c.get(&key(1), NONE, None).is_none() && c.get(&key(-1), NONE, None).is_some());
    }
}
