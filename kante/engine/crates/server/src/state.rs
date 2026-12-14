//! Everything the server keeps in memory, and the small helpers that turn
//! engine indices into API objects.

use crate::model;
use crate::manifest::{self, Check, Manifest};
use anyhow::{Context, Result};
use kante_core::flat::{Arr, Strs};
use kante_core::geo::{BBox, LatLon};
use kante_core::time::Secs;
use kante_core::*;
use kante_raptor::Router;
use kante_search::SearchIndex;
use kante_walk::WalkRouter;
use parking_lot::RwLock;
use rustc_hash::FxHashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

/// Memory-mapped per-stop links and their side-of-road string pool.
pub struct StopLinks {
    pub links: Arr<FlatStopLink>,
    pub side_strings: Strs,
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

pub struct LiveState {
    pub view: Option<Arc<dyn LiveView>>,
    pub meta: model::RealtimeMeta,
    /// Per timetable feed id (`"ch"`, `"delfi"`, ...) live metadata.
    pub by_feed: FxHashMap<String, model::RealtimeMeta>,
}

/// Zero-copy adapter letting `kante-raptor::Router` query precomputed shape bounds in `shapes.bin` in place.
struct ShapesBounds(Arc<kante_shapes::Shapes>);

impl kante_raptor::ShapeBounds for ShapesBounds {
    #[inline]
    fn pattern_box(&self, p: PatternIdx) -> Option<BBox> {
        self.0.pattern_bbox_of(p)
    }
    #[inline]
    fn hop_hits(&self, p: PatternIdx, pos: usize, bbox: &BBox) -> bool {
        self.0.hop_hits_bbox(p, pos, bbox)
    }
}

pub struct App {
    pub tt: Arc<Timetable>,
    /// Read-in-place id maps, conformal stop grid, normalised station names and busiest stations.
    pub idx: Arc<TimetableIndex>,
    pub router: Router,
    pub walk: Option<WalkRouter>,
    pub links: Option<StopLinks>,
    pub fp_normal: Footpaths,
    pub fp_step_free: Footpaths,
    pub fp_few: Footpaths,
    pub search: Option<SearchIndex>,
    pub live: RwLock<LiveState>,
    /// Each live feed's last matched trips (see `live.rs`).
    pub feeds: parking_lot::Mutex<crate::live::Feeds>,
    /// Bumped whenever a new live snapshot is swapped in (for `StreamVehicles`).
    pub live_tx: tokio::sync::watch::Sender<u64>,
    /// Set when the server shuts down, so open streams end and do not hold it up.
    pub shutdown: tokio::sync::watch::Sender<bool>,
    /// Vehicle lists being computed at once (requests and streams wait their turn).
    pub heavy: Arc<tokio::sync::Semaphore>,
    /// Due and departure boards, and trip matches (each a departures scan), being built at once (apart from `heavy`, so
    /// the camera's boards do not wait behind vehicle lists).
    pub due_slots: Arc<tokio::sync::Semaphore>,
    /// Plans, walks and reaches being computed at once.
    pub plan_slots: Arc<tokio::sync::Semaphore>,
    /// Open `StreamVehicles` connections.
    pub streams: std::sync::atomic::AtomicUsize,
    /// Learned travel and dwell times per pair of stops.
    pub profiles: crate::profiles::Shared,
    /// The occupancy forecast (empty until it is loaded, and without the file).
    pub occupancy: crate::occupancy::Shared,
    pub walk_bbox: BBox,
    /// The walking network was built with maps of the countries around (`raw/osm/border`): walks abroad and across
    /// the border have ways (GetMeta "walks-abroad").
    pub walks_abroad: bool,
    /// Regions whose own OSM extracts went into the loaded `walkgraph.bin` (from `manifest.json`).
    pub walk_regions: Vec<&'static str>,
    /// Regions whose address registers went into the loaded `doors.bin` (from `manifest.json`).
    pub door_regions: Vec<&'static str>,
    /// Bounding box `[west, south, east, north]` (degrees) of usable `platforms.tiles`, if built for this timetable.
    pub platform_tiles_bounds: Option<[f64; 4]>,
    pub data_dir: PathBuf,
    /// Buildings and their doors (`doors.bin`), for walks that start in or end at one.
    pub doors: Option<kante_link::doors::DoorIndex>,
    /// The way each pattern's vehicles take on the rails and roads (`shapes.bin`); None: straight lines between stops.
    pub shapes: Option<Arc<kante_shapes::Shapes>>,
    /// The last stop searches' answers ([`App::reach`]).
    pub reaches: parking_lot::Mutex<ReachCache>,
    /// How many walk edges have a slope (GetMeta), counted when first asked: counting reads every edge's slope.
    pub sloped_edges: std::sync::OnceLock<usize>,
}

/// One permit per core: CPU-bound requests beyond that only queue up.
fn per_core() -> Arc<tokio::sync::Semaphore> {
    Arc::new(tokio::sync::Semaphore::new(std::thread::available_parallelism().map_or(4, |n| n.get())))
}

/// The plans, walks and reaches computed at once: one per core, or `KANTE_PLAN_SLOTS`. Each plan holds the cache pages
/// it reads, so under a small memory limit fewer at once keep the engine from being killed (FOOTPRINT.md: 8 plans at
/// once need about 1.5 GB; under 1 GB, 2 slots).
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
    pub place: model::Place,
    pub pos: LatLon,
    pub station: Option<StationIdx>,
}

use kante_link::ends::{self, End};

/// Stops reachable on foot from an endpoint.
pub struct Reach {
    pub stops: Vec<(StopIdx, Secs)>,
    /// The endpoint's ways onto the network the stops were reached from (the walks drawn take them too).
    pub end: End,
    /// How each stop was reached: `station` (a stop of the station asked for), `point` (a line from the point),
    /// `door` (through a door), `line` (no network: the straight line).
    pub via: FxHashMap<StopIdx, &'static str>,
}

/// What a stop search ([`App::reach`]) is asked, but the time: with the ways closed then
/// ([`WalkRouter::closed_ways`]), its answer depends on nothing else (the walking network, the stops and the doors
/// stay as they are while the engine runs).
#[derive(PartialEq, Clone)]
struct ReachKey {
    pos: LatLon,
    station: Option<StationIdx>,
    /// (a place's name tells which building it is in: `End::place_at`)
    name: String,
    /// The walker, without the time.
    profile: WalkProfile,
    max_s: Secs,
    to_here: bool,
}

/// What [`App::reach`] keeps an answer by.
fn reach_key(ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> ReachKey {
    ReachKey { pos: ep.pos, station: ep.station, name: ep.place.name.clone(), profile: WalkProfile { at: None, ..*profile }, max_s, to_here }
}

/// How many stop searches' answers are kept.
const REACHES_KEPT: usize = 128;

/// The last [`REACHES_KEPT`] stop searches' answers, the newest last, each with the ways closed when it was
/// searched. A walk search from a place around a big station takes up to 200 ms, and the same one comes again and
/// again: each page of earlier or later journeys, a shared journey looked for at several times, everyone going to
/// the same station.
///
/// Asked at another time, an answer still holds while the ways with opening hours its search can meet are open and
/// closed as they were ([`WalkRouter::hours_within`]: those of the key, `deps`, found once it is asked so). The
/// ways closed in the whole country change all day; those a walk of half an hour can meet, seldom.
#[derive(Default)]
pub struct ReachCache {
    kept: std::collections::VecDeque<(ReachKey, Arc<[u32]>, Arc<Reach>)>,
    deps: std::collections::VecDeque<(ReachKey, Arc<[u32]>)>,
    /// Answers searched ahead ([`crate::warm`]), each with the ways closed when searched and the ways its search can
    /// meet: never pushed out by the others.
    warm: Vec<Warm>,
}

/// An answer searched ahead: the search, the ways closed then, the ways it can meet, the answer.
struct Warm {
    key: ReachKey,
    closed: Arc<[u32]>,
    deps: Arc<[u32]>,
    reach: Arc<Reach>,
}

/// How many answers of one search are kept searched ahead, for times with other ways closed (a station's passages
/// by day and by night).
const WARM_PER_KEY: usize = 4;

/// Are the ways in `deps` (ascending) closed in `a` the same as in `b` (both ascending)?
fn alike(a: &[u32], b: &[u32], deps: &[u32]) -> bool {
    deps.iter().all(|h| a.binary_search(h).is_ok() == b.binary_search(h).is_ok())
}

impl ReachCache {
    /// The answer of `key` searched with these ways closed, or (`deps`: the ways its search can meet) with the same
    /// of `deps` closed.
    fn get(&mut self, key: &ReachKey, closed: &[u32], deps: Option<&[u32]>) -> Option<Arc<Reach>> {
        let Some(i) = self.kept.iter().rposition(|(k, c, _)| k == key && (**c == *closed || deps.is_some_and(|d| alike(c, closed, d)))) else {
            return self.warm.iter().find(|w| w.key == *key && alike(&w.closed, closed, &w.deps)).map(|w| w.reach.clone());
        };
        let hit = self.kept.remove(i)?;
        let r = hit.2.clone();
        self.kept.push_back(hit);
        Some(r)
    }
    /// Is an answer of `key` searched ahead that holds with these ways closed?
    fn warm_for(&self, key: &ReachKey, closed: &[u32]) -> bool {
        self.warm.iter().any(|w| w.key == *key && alike(&w.closed, closed, &w.deps))
    }
    /// How many answers are searched ahead, and about how many bytes they take.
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
    /// Keeps an answer searched ahead, in place of the oldest of the same search when it has [`WARM_PER_KEY`].
    fn put_warm(&mut self, key: ReachKey, closed: Arc<[u32]>, deps: Arc<[u32]>, r: Arc<Reach>) {
        if self.warm.iter().filter(|w| w.key == key).count() >= WARM_PER_KEY {
            if let Some(i) = self.warm.iter().position(|w| w.key == key) {
                self.warm.remove(i);
            }
        }
        self.warm.push(Warm { key, closed, deps, reach: r });
    }
    fn deps(&self, key: &ReachKey) -> Option<Arc<[u32]>> {
        let warm = self.warm.iter().find(|w| w.key == *key).map(|w| &w.deps);
        warm.or_else(|| self.deps.iter().find(|(k, _)| k == key).map(|(_, d)| d)).cloned()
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

/// Seconds added to every walked access/egress on top of the walking time:
/// finding the exact spot, the doors closing a little early. Shown to the
/// user as slack, not as walking.
pub const ACCESS_BUFFER_S: Secs = 30;

const SIDE_WORDS: [&str; 8] = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"];
const SIDE_CODES: [&str; 8] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"];
const MODE_ORDER: [Mode; 11] = [
    Mode::Rail,
    Mode::Metro,
    Mode::Tram,
    Mode::Bus,
    Mode::Boat,
    Mode::RackRail,
    Mode::Funicular,
    Mode::Cableway,
    Mode::Lift,
    Mode::OnDemand,
    Mode::Other,
];

pub fn modes_list(mask: u16) -> Vec<&'static str> {
    MODE_ORDER.iter().filter(|m| mask & m.bit() != 0).map(|m| m.as_str()).collect()
}

pub fn level_f(l: Level2) -> Option<f32> {
    (l != LEVEL_NONE).then_some(l as f32 * 0.5)
}

pub fn lonlat(p: &LatLon) -> [f64; 2] {
    [round7(p.lon_deg()), round7(p.lat_deg())]
}

/// Where a client's coordinate may be (false for NaN too).
fn in_area(lat: f64, lon: f64) -> bool {
    (40.0..=56.0).contains(&lat) && (0.0..=20.0).contains(&lon)
}

fn round7(v: f64) -> f64 {
    (v * 1e7).round() / 1e7
}

/// The slopes in `slopes.bin` when the manifest says they belong to the walk graph in `walkgraph.bin`, which `g` is
/// (none when there are none, or they are stale: walks then timed as if flat).
pub fn load_slopes(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<kante_core::flat::Arr<EdgeSlope>> {
    m.id_of(manifest::SLOPES)?;
    let s = io::load::<Slopes>(&built.join(manifest::SLOPES), SLOPES_SCHEMA).ok()?;
    (s.edges.len() == g.edges.len()).then_some(s.edges)
}

/// The attributes in `walkattr.bin` when the manifest says they belong to the walk graph in `walkgraph.bin`, which
/// `g` is (none otherwise: every edge then as before they were read).
pub fn load_attrs(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<WalkAttrs> {
    m.id_of(manifest::WALKATTR)?;
    let a = io::load::<WalkAttrs>(&built.join(manifest::WALKATTR), WALKATTR_SCHEMA).ok()?;
    a.fits(g).then_some(a)
}

/// Whether the server uses the cache `file`, by the manifest; says why not (when there is such a file).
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

/// Both at once, or one after the other when the memory each takes is logged (`KANTE_MEM`, [`kante_core::mem`]).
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

        // Which caches still belong to the timetable and walk graph there, by the manifest `kante build` keeps
        // (manifest.rs): those that do not are not read at all.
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
        let ttindex_ok = usable(&m, &built, manifest::TTINDEX, "id maps built at start");
        let raptorindex_ok = usable(&m, &built, manifest::RAPTORINDEX, "the raptor index made at start");

        // The big caches are independent: load them side by side.
        let (tt, (walk_parts, search)) = join2(
            || timed("timetable", || io::load::<Timetable>(&built.join(manifest::TIMETABLE), TIMETABLE_SCHEMA)),
            || {
                join2(
                    || {
                        // `walkgraph.bin`, or a regional one a dev tool wrote (nothing built from it is used then)
                        let graph_path = [manifest::WALKGRAPH, "walkgraph-bern.bin"].iter().map(|f| built.join(f)).find(|p| p.exists());
                        let graph = graph_path.and_then(|p| match timed("walk graph", || io::load::<WalkGraph>(&p, WALKGRAPH_SCHEMA)) {
                            Ok(g) => Some(g),
                            Err(e) => {
                                eprintln!("  walk graph unavailable: {e:#}");
                                None
                            }
                        });
                        let links = links_ok.then(|| timed("links", || io::load::<LinkData>(&built.join(manifest::LINKS), LINKS_SCHEMA))).and_then(|r| match r {
                            Ok(l) => Some(l),
                            Err(e) => {
                                eprintln!("  links unavailable: {e:#}");
                                None
                            }
                        });
                        (graph, links)
                    },
                    || {
                        let r = search_ok.then(|| timed("search index", || kante_search::load(&built.join(manifest::SEARCH))))?;
                        match r {
                            Ok(s) => Some(s),
                            Err(e) => {
                                eprintln!("  search index unavailable: {e:#}");
                                None
                            }
                        }
                    },
                )
            },
        );
        let tt = Arc::new(tt?);
        let (graph, links) = walk_parts;
        // the manifest ties the index to this timetable; its stations are checked too, as `Hit::station` indexes them
        let search = search.filter(|s| {
            let ok = s.station_count() as usize == tt.stations.len() && s.feed_version() == tt.feed_version;
            if !ok {
                eprintln!("  search.bin was built for another timetable: stations-only search (run `kante build`)");
            }
            ok
        });

        let precomputed_walk_bbox = links.as_ref().map(|l| l.walk_bbox).filter(|b| b.min.lat <= b.max.lat);
        let mut walk_bbox = precomputed_walk_bbox.unwrap_or_else(BBox::empty);
        let slopes_path = built.join(manifest::SLOPES);
        let mut walk = graph.map(|mut g| {
            if precomputed_walk_bbox.is_none() {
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
            // the index `kante build` keeps (walkindex.bin, read in place) when it is of this graph, its slopes and
            // attributes; else made here (and held in memory)
            let g = Arc::new(g);
            let kept = walkindex_ok
                .then(|| io::load::<kante_walk::WalkIndex>(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA).ok())
                .flatten()
                .and_then(|ix| kante_core::mem::step("walk index (walkindex.bin)", || WalkRouter::with_index(g.clone(), ix)));
            let r = match kept {
                Some(r) => r,
                None => kante_core::mem::step("walk index (made at start)", || WalkRouter::new(g)),
            };
            let st = r.index_stats();
            eprintln!("  walk index: {:.2}s ({} junctions with turns or crossings, {} search states, {} MB)", t.elapsed().as_secs_f32(), st.junctions, st.search_states, st.net_bytes / 1_000_000);
            r
        });
        if walk.is_none() {
            walk_bbox = BBox::from_deg(0.0, 0.0, 0.0, 0.0);
        }
        // Doors and stop links refer to edges of the graph they were built with (and links to the timetable's
        // stops by index): the manifest says they belong to the graph and timetable loaded.
        let doors_path = built.join(manifest::DOORS);
        let doors = match (&walk, doors_ok) {
            // the doors and their index, as `kante build` keeps them (read in place)
            (Some(_), true) => match timed("doors", || io::load::<kante_link::doors::DoorIndex>(&doors_path, DOORS_SCHEMA)) {
                Ok(ix) => {
                    let t = Instant::now();
                    let m = ix.breakdown_mb();
                    eprintln!(
                        "  door index: {} buildings, {} doors, {} MB (outlines {:.0}, doors {:.0}, ways out {:.0}, addresses {:.0}, grid {:.0}), {:.2}s",
                        ix.doors.buildings.len(),
                        ix.doors.doors.len(),
                        ix.heap_bytes() >> 20,
                        m[0],
                        m[1],
                        m[2],
                        m[3],
                        m[4],
                        t.elapsed().as_secs_f32()
                    );
                    Some(ix)
                }
                Err(e) => {
                    eprintln!("  doors unavailable: {e:#}");
                    None
                }
            },
            _ => None,
        };

        let links = links.filter(|l| {
            let ok = l.links.len() == tt.stops.len();
            if !ok {
                eprintln!("  links.bin does not fit the timetable's boarding points: ignoring it (run `kante build`)");
            }
            ok
        });
        let (stop_links, fp_normal, fp_step_free, fp_few) = match links {
            Some(l) if walk.is_some() => {
                let few = if l.few.off.len() == tt.stops.len() + 1 {
                    l.few
                } else {
                    kante_core::mem::step("footpaths for few changes", || Footpaths::merge_few(&l.normal, &l.step_free))
                };
                (Some(StopLinks { links: l.links, side_strings: l.side_strings }), l.normal, l.step_free, few)
            }
            _ => {
                eprintln!("  no stop links: using straight-line footpaths (run `kante build`)");
                let t = Instant::now();
                let fp = kante_raptor::crowfly_footpaths(&tt, 400.0, 1.35);
                eprintln!("  crow-fly footpaths: {} in {:.2}s", fp.len(), t.elapsed().as_secs_f32());
                let few = Footpaths::merge_few(&fp, &fp);
                (None, fp.clone(), fp, few)
            }
        };
        // a piece of the walking network no boarding point is on is an island: an end of a walk only there also takes
        // a line to the nearest way of the rest (kante_walk::ISLAND_M, kante_link::ends). Read precomputed
        // walkislands.bin in place when available to avoid scanning the whole walk graph at start.
        if let (Some(w), Some(l)) = (walk.as_mut(), stop_links.as_ref()) {
            let t = Instant::now();
            let islands_path = built.join(manifest::WALKISLANDS);
            let loaded = links_ok
                && islands_path.exists()
                && io::load::<kante_walk::WalkIslands>(&islands_path, kante_walk::WALKISLANDS_SCHEMA)
                    .ok()
                    .is_some_and(|isl| w.set_islands(isl));
            if loaded {
                eprintln!("  islands of the walking network (walkislands.bin): {:.2}s", t.elapsed().as_secs_f32());
            } else {
                let edges: Vec<u32> = l.links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap_edge).collect();
                kante_core::mem::step("islands", || w.set_stops(&edges));
                eprintln!("  islands of the walking network: {:.2}s", t.elapsed().as_secs_f32());
            }
        }

        // the ways vehicles take; only those made for this timetable
        let shapes_path = built.join(manifest::SHAPES);
        let shapes = if !shapes_path.exists() {
            eprintln!("  no shapes.bin: vehicles move in straight lines between stops (run `kante build`)");
            None
        } else if !shapes_ok {
            None
        } else {
            match timed("shapes", || io::load::<kante_shapes::Shapes>(&shapes_path, kante_shapes::SHAPES_SCHEMA)) {
                Ok(sh) if sh.pattern_shape.len() == tt.patterns.len() => Some(Arc::new(sh)),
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

        let idx_path = built.join(manifest::TTINDEX);
        let idx = Arc::new(
            ttindex_ok
                .then(|| timed("timetable index", || io::load::<TimetableIndex>(&idx_path, TTINDEX_SCHEMA)).ok())
                .flatten()
                .filter(|ix| ix.fits(&tt))
                .unwrap_or_else(|| {
                    if ttindex_ok && idx_path.exists() {
                        eprintln!("  ttindex.bin does not fit this timetable: building id maps at start (run `kante build`)");
                    }
                    kante_core::mem::step("timetable index (built at start)", || TimetableIndex::build(&tt))
                }),
        );

        let t = Instant::now();
        let router = match raptorindex_ok
            .then(|| io::load::<kante_raptor::RaptorIndex>(&built.join(manifest::RAPTORINDEX), kante_raptor::RAPTORINDEX_SCHEMA).ok())
            .flatten()
            .and_then(|ix| kante_core::mem::step("router (raptorindex.bin)", || Router::with_index(tt.clone(), ix)))
        {
            Some(r) => r,
            None => kante_core::mem::step("router (made at start)", || Router::new(tt.clone())),
        };
        router.set_id_index(idx.clone());
        if let Some(sh) = &shapes {
            // The boxes are in shapes.bin (kante build writes them): read in place, nothing scanned at start.
            router.set_shape_bounds(Arc::new(ShapesBounds(sh.clone())));
        }
        // Day tables, lower-bound graph and per-footpath graphs initialise lazily on first query
        // so server start does no whole-network pass before listening.
        eprintln!("  router: {:.2}s", t.elapsed().as_secs_f32());

        eprintln!(
            "ready in {:.2}s: {} stations, {} boarding points, {} trips, {} footpaths, walking {}, search {}",
            t0.elapsed().as_secs_f32(),
            tt.stations.len(),
            tt.stops.len(),
            tt.trips.len(),
            fp_normal.len(),
            if walk.is_some() { "on" } else { "off" },
            if search.is_some() { "full" } else { "stations only" },
        );

        let walks_abroad = walk.is_some() && m.built_with(manifest::WALKGRAPH, manifest::BORDER, ".osm.pbf");
        let walk_regions: Vec<&'static str> = if walk.is_some() {
            kante_core::region::ALL
                .iter()
                .filter(|r| m.built_with_any(manifest::WALKGRAPH, r.extracts.iter().filter(|s| s.format != "pbf-cuts").map(|s| s.path)))
                .map(|r| r.id)
                .collect()
        } else {
            Vec::new()
        };
        let door_regions: Vec<&'static str> = if doors.as_ref().is_some_and(|d| d.register_doors > 0) {
            kante_core::region::ALL
                .iter()
                .filter(|r| m.built_with_any(manifest::DOORS, r.paths(kante_core::region::Kind::Registers).into_iter()))
                .map(|r| r.id)
                .collect()
        } else {
            Vec::new()
        };
        let platform_tiles_bounds = match m.check_file(manifest::PLATFORM_TILES) {
            manifest::Check::Stale(_) => None,
            _ => kante_tiles::Store::open(&built.join(manifest::PLATFORM_TILES))
                .ok()
                .filter(|s| !s.is_empty())
                .map(|s| {
                    let [w, so, e, n] = s.head().bounds;
                    [w as f64 / 1e7, so as f64 / 1e7, e as f64 / 1e7, n as f64 / 1e7]
                }),
        };
        Ok(App {
            tt,
            idx,
            router,
            walk,
            links: stop_links,
            fp_normal,
            fp_step_free,
            fp_few,
            search,
            live: RwLock::new(LiveState { view: None, meta: Default::default(), by_feed: FxHashMap::default() }),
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
            walk_regions,
            door_regions,
            platform_tiles_bounds,
            data_dir: data_dir.to_path_buf(),
            doors,
            shapes,
            reaches: Default::default(),
            sloped_edges: Default::default(),
        })
    }

    /// An engine with this timetable and nothing else (no walking network, search index, links, doors or shapes),
    /// for tests of the HTTP API.
    #[cfg(test)]
    pub fn bare(tt: Timetable) -> App {
        let tt = Arc::new(tt);
        let idx = Arc::new(TimetableIndex::build(&tt));
        App {
            router: Router::with_id_index(tt.clone(), idx.clone()),
            walk: None,
            links: None,
            fp_normal: Footpaths::default(),
            fp_step_free: Footpaths::default(),
            fp_few: Footpaths::default(),
            search: None,
            live: RwLock::new(LiveState { view: None, meta: Default::default(), by_feed: FxHashMap::default() }),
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
            walk_regions: Vec::new(),
            door_regions: Vec::new(),
            platform_tiles_bounds: None,
            data_dir: PathBuf::new(),
            doors: None,
            shapes: None,
            reaches: Default::default(),
            sloped_edges: Default::default(),
            idx,
            tt,
        }
    }

    /// Look up a station by its canonical GTFS id (or station alias id).
    #[inline]
    pub fn station_by_id(&self, id: &str) -> Option<StationIdx> {
        self.idx.find_station(&self.tt, id)
    }

    /// Look up a stop by its exact GTFS id.
    #[inline]
    pub fn stop_by_id(&self, id: &str) -> Option<StopIdx> {
        self.idx.find_stop(&self.tt, id)
    }

    /// The quays a `quay=` parameter names: an engine quay id, or an ATLAS SLOID (all the
    /// engine's quays on that boarding point). Empty when unknown.
    pub fn quays_of(&self, id: &str) -> Vec<StopIdx> {
        let sloids: Vec<StopIdx> = self.idx.stops_by_sloid(&self.tt, id).collect();
        if !sloids.is_empty() {
            return sloids;
        }
        self.stop_by_id(id).map(|s| vec![s]).unwrap_or_default()
    }

    /// Feed id for API answers (`Trip.feed`, `RideLeg.feed`, `Departure.feed`): empty for the
    /// engine's first feed (Swiss answers stay byte-for-byte identical), else `Feed::id`.
    #[inline]
    pub fn api_feed(&self, trip: TripIdx) -> String {
        let f = self.tt.trip_feed(trip);
        if f == 0 {
            String::new()
        } else {
            self.tt.feed(f).map(|x| x.id.clone()).unwrap_or_default()
        }
    }

    /// Resolve an API `feed` string (from [`Self::api_feed`]) back to its timetable `Feed::id`.
    #[inline]
    pub fn resolve_api_feed<'a>(&'a self, api_feed: &'a str) -> Option<&'a str> {
        if api_feed.is_empty() {
            self.tt.feed(0).map(|f| f.id.as_str())
        } else {
            Some(api_feed)
        }
    }

    /// Whether the loaded timetable includes the Swiss feed (`"ch"`, or a legacy timetable without a feed table).
    #[inline]
    pub fn has_swiss_feed(&self) -> bool {
        self.tt.feeds.is_empty() || self.tt.feeds.iter().any(|f| f.id == kante_core::region::CH.feeds[0].id)
    }

    /// Whether `trip` belongs to the Swiss feed (`"ch"`, or feed 0 of a legacy timetable without a feed table).
    /// Swiss-only services (occupancy forecast, train formation) are asked only for trips of the Swiss feed.
    #[inline]
    pub fn is_swiss_trip(&self, trip: TripIdx) -> bool {
        let f = self.tt.trip_feed(trip);
        match self.tt.feed(f) {
            Some(feed) => feed.id == kante_core::region::CH.feeds[0].id,
            None => f == 0,
        }
    }

    /// Whether a `Departures` response had live data for the feeds of its own departures (or, when the
    /// board is empty, the canonical owner feed of `station`). Joined foreign stops on a station (e.g. a
    /// German stop joined into Zürich HB or Wien Hbf) do not flip a board whose departures have no live feed.
    pub fn departures_realtime(&self, departures: &[model::Departure], top_ups: &[(String, Vec<model::Departure>)], station: StationIdx) -> bool {
        let tt = &self.tt;
        let live = self.live.read();
        if tt.feeds.is_empty() && live.by_feed.is_empty() {
            return true;
        }
        let feed_live = |id: &str| live.by_feed.get(id).is_some_and(|m| m.updated_at.is_some());
        let mut any = false;
        for d in departures.iter().chain(top_ups.iter().flat_map(|(_, v)| v.iter())) {
            any = true;
            if d.live || self.resolve_api_feed(&d.feed).is_some_and(feed_live) {
                return true;
            }
        }
        if any {
            return false;
        }
        tt.feed(tt.station_feed(station)).is_some_and(|f| feed_live(&f.id))
    }

    pub fn live_view(&self) -> Option<Arc<dyn LiveView>> {
        self.live.read().view.clone()
    }

    /// Tell `StreamVehicles` listeners that the live data changed.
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

    pub fn station_place(&self, st: StationIdx) -> model::Place {
        let s = &self.tt.stations[st as usize];
        model::Place {
            id: format!("st:{}", self.tt.station_gtfs_id(st)),
            kind: "station",
            name: self.tt.station_name(st).to_string(),
            detail: None,
            lat: s.pos.lat_deg(),
            lon: s.pos.lon_deg(),
            modes: Some(modes_list(s.modes)),
            dist_m: None,
            icon: Some("station".into()),
            ..Default::default()
        }
    }

    pub fn line_badge(&self, trip: TripIdx) -> model::LineBadge {
        let li = self.tt.trip_line_idx(trip);
        let line = &self.tt.lines[li as usize];
        let lname = self.tt.line_name(li);
        let lcat = self.tt.line_category(li);
        // Cableways, funiculars and lifts carry an internal course number as
        // their "line name" ("2350"); nobody knows them by it.
        let internal = matches!(line.mode, Mode::Funicular | Mode::Cableway | Mode::Lift) && lname.len() >= 3 && lname.chars().all(|c| c.is_ascii_digit());
        let (color, text_color) = self.tt.line_color(li);
        model::LineBadge {
            name: if internal { String::new() } else { lname.to_string() },
            category: lcat.to_string(),
            mode: line.mode.as_str(),
            operator: if (line.agency as usize) < self.tt.agencies.len() { self.tt.agency_name(line.agency).to_string() } else { String::new() },
            color,
            text_color,
        }
    }

    pub fn quay(&self, s: StopIdx) -> model::Quay {
        let stop = &self.tt.stops[s as usize];
        let label = self.tt.stop_label(s);
        let sectors = self.tt.stop_sectors(s);
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let noun = if stop.precision == Precision::Station {
            "stop"
        } else if stop.modes & railish != 0 {
            if label.is_empty() {
                "edge"
            } else {
                "track"
            }
        } else if stop.modes & Mode::Boat.bit() != 0 {
            "pier"
        } else if !label.is_empty() {
            "bay"
        } else {
            "edge"
        };
        let link = self.link(s);
        let side = link.and_then(|l| {
            let links = self.links.as_ref()?;
            if l.side_side > 7 || l.side_ref_kind > 2 || (noun == "track" && !label.is_empty()) {
                return None;
            }
            let (of, generic) = match l.side_ref_kind {
                0 => ("road", "the road"),
                1 => ("tram-track", "the tram tracks"),
                _ => ("rail-track", "the tracks"),
            };
            let word = SIDE_WORDS[l.side_side as usize];
            let street = links.side_street(l);
            let place = links.side_place(l);
            let text = if !street.is_empty() {
                format!("{word} side of {street}")
            } else if !place.is_empty() {
                // On an island or in a square: the side is of the lane or
                // track right beside the stop, not of the whole street.
                format!("on {place}, {word} side of {generic}")
            } else {
                format!("{word} side of {generic}")
            };
            Some(model::QuaySide { street: if street.is_empty() { place.to_string() } else { street.to_string() }, side: SIDE_CODES[l.side_side as usize], of, text })
        });
        model::Quay {
            id: self.tt.stop_gtfs_id(s).to_string(),
            sloid: self.tt.stop_sloid(s).to_string(),
            station_id: format!("st:{}", self.tt.station_gtfs_id(stop.station)),
            station_name: self.tt.station_name(stop.station).to_string(),
            label: label.to_string(),
            sectors: (!sectors.is_empty()).then(|| sectors.to_string()),
            noun,
            lat: stop.pos.lat_deg(),
            lon: stop.pos.lon_deg(),
            precision: match stop.precision {
                Precision::Edge => "edge",
                Precision::EdgeAtStation => "edge-at-station",
                Precision::Station => "station",
            },
            level: link.and_then(|l| level_f(l.level)),
            side,
            access: match stop.access {
                QuayAccess::Unknown => None,
                QuayAccess::Autonomous => Some("autonomous"),
                QuayAccess::Assisted => Some("assisted"),
                QuayAccess::AssistedOnNotice => Some("assisted-on-notice"),
                QuayAccess::NotAccessible => Some("not-accessible"),
            },
            modes: modes_list(stop.modes),
        }
    }

    /// A station as a journey's end, as `st:…` is asked.
    pub(crate) fn station_end(&self, st: StationIdx) -> Endpoint {
        Endpoint { place: self.station_place(st), pos: self.tt.stations[st as usize].pos, station: Some(st) }
    }

    /// Turn an API place reference into a routable endpoint.
    pub fn resolve(&self, r: &model::PlaceRef) -> Result<Endpoint, String> {
        if let Some(id) = r.id.as_deref() {
            if let Some(st) = id.strip_prefix("st:") {
                let idx = self.station_by_id(st).ok_or_else(|| format!("unknown station {id}"))?;
                return Ok(self.station_end(idx));
            }
            if id.starts_with("addr:") || id.starts_with("poi:") {
                if let Some(hit) = self.search.as_ref().and_then(|s| s.resolve(id)) {
                    // Trust the client's coordinate if it sent one in the supported area (ids are only
                    // stable within one index build), else the index.
                    let pos = match (r.lat, r.lon) {
                        (Some(lat), Some(lon)) if in_area(lat, lon) => LatLon::from_deg(lat, lon),
                        _ => hit.pos,
                    };
                    return Ok(Endpoint { place: self.hit_place(&hit, None), pos, station: None });
                }
            }
        }
        let (lat, lon) = match (r.lat, r.lon) {
            (Some(a), Some(b)) => (a, b),
            _ => return Err("place needs an id or lat/lon".into()),
        };
        self.pinned(lat, lon, r.name.clone()).map(|(end, _)| end)
    }

    /// A point as a journey's end, named by what is there (`reverse`) unless `name` says, and how far that is from
    /// the point in metres (none when nothing is known there).
    pub fn pinned(&self, lat: f64, lon: f64, name: Option<String>) -> Result<(Endpoint, Option<u32>), String> {
        if !in_area(lat, lon) {
            return Err("coordinate outside the supported area".into());
        }
        let pos = LatLon::from_deg(lat, lon);
        let rev = self.search.as_ref().and_then(|s| s.reverse(pos));
        // (`Hit::score` is the distance for a reverse hit)
        let dist = rev.as_ref().map(|h| h.score.max(0.0).round() as u32);
        let name = name.filter(|n| !n.is_empty()).or_else(|| rev.as_ref().map(|h| h.name.clone())).unwrap_or_else(|| "Pinned location".into());
        // (a place under the pin: its kind, as in a search)
        let tag = rev.as_ref().map(|h| h.tag.clone()).filter(|t| !t.is_empty());
        let end = Endpoint {
            place: model::Place {
                id: format!("coord:{lat:.6},{lon:.6}"),
                kind: "coord",
                name,
                detail: rev.map(|h| h.detail).filter(|d| !d.is_empty()),
                lat,
                lon,
                modes: None,
                dist_m: None,
                tag,
                ..Default::default()
            },
            pos,
            station: None,
        };
        Ok((end, dist))
    }

    pub fn hit_place(&self, hit: &kante_search::Hit, near: Option<LatLon>) -> model::Place {
        let dist = near.map(|n| n.dist_m(&hit.pos) as u32);
        if let Some(st) = hit.station {
            let mut p = self.station_place(st);
            p.dist_m = dist;
            return p;
        }
        model::Place {
            id: hit.id.clone(),
            kind: match hit.kind {
                kante_search::HitKind::Station => "station",
                kante_search::HitKind::Address => "address",
                kante_search::HitKind::Poi => "poi",
            },
            name: hit.name.clone(),
            detail: (!hit.detail.is_empty()).then(|| hit.detail.clone()),
            lat: hit.pos.lat_deg(),
            lon: hit.pos.lon_deg(),
            modes: None,
            dist_m: dist,
            icon: Some(hit.icon.clone()),
            category: (!hit.category.is_empty()).then(|| hit.category.clone()),
            info: hit.info.as_deref().cloned(),
            prominence: hit.prominence.map(u32::from),
            tag: (!hit.tag.is_empty()).then(|| hit.tag.clone()),
        }
    }

    /// A place's ways onto the network: the point itself, and the doors of the building it is in.
    pub fn place_end(&self, pos: LatLon, profile: &WalkProfile, name: Option<&str>) -> End {
        match self.walk.as_ref() {
            Some(walk) => End::place_at(walk, self.doors.as_ref(), pos, profile, name),
            None => End::exact(pos, None),
        }
    }

    /// Which stops can be walked to from `ep` within `max_s` (`to_here`: from which stops `ep` can be walked to, an
    /// egress), and how long it takes. The search always runs from `ep`; for an egress against the direction of
    /// travel ([`WalkProfile::backwards`]), so its times are those of walking from the stop (up a hill, not down).
    /// The answer is kept ([`ReachCache`]): asked again, at the same time or at one when the ways with opening hours
    /// that can count are open and closed alike, it is given at once.
    pub fn reach(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Arc<Reach> {
        let key = reach_key(ep, profile, max_s, to_here);
        let deps = self.reaches.lock().deps(&key);
        if let Some(d) = &deps {
            let closed: Arc<[u32]> = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_among(d, profile.at).into());
            if let Some(r) = self.reaches.lock().get(&key, &closed, Some(d)) {
                return r;
            }
            let r = Arc::new(self.reach_now(ep, profile, max_s, to_here));
            self.reaches.lock().put(key, closed, r.clone());
            return r;
        }
        // first time for this key: find the local opening-hours ways this search can meet beside it,
        // then evaluate only those ways (never scanning opening hours of the whole map)
        let (r, found) = rayon::join(|| self.reach_now(ep, profile, max_s, to_here), || self.reach_hours(ep, profile, max_s, to_here));
        let closed: Arc<[u32]> = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_among(&found, profile.at).into());
        let r = Arc::new(r);
        let mut c = self.reaches.lock();
        c.put_deps(key.clone(), found.into());
        c.put(key, closed, r.clone());
        r
    }

    /// Searches ahead [`App::reach`] of `ep` at `profile`'s time, unless an answer searched ahead holds then (the
    /// ways its search can meet open and closed as they are). Was it searched?
    pub fn warm_end(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> bool {
        let Some(walk) = self.walk.as_ref() else { return false };
        let key = reach_key(ep, profile, max_s, to_here);
        let deps = self.reaches.lock().deps(&key);
        if let Some(d) = &deps {
            let closed: Arc<[u32]> = walk.closed_among(d, profile.at).into();
            if self.reaches.lock().warm_for(&key, &closed) {
                return false;
            }
            let r = Arc::new(self.reach_now(ep, profile, max_s, to_here));
            self.reaches.lock().put_warm(key, closed, d.clone(), r);
            return true;
        }
        let deps: Arc<[u32]> = self.reach_hours(ep, profile, max_s, to_here).into();
        let closed: Arc<[u32]> = walk.closed_among(&deps, profile.at).into();
        let r = Arc::new(self.reach_now(ep, profile, max_s, to_here));
        self.reaches.lock().put_warm(key, closed, deps, r);
        true
    }

    /// What [`App::reach_now`] searches from and to: the walker as it searches (against the direction of travel to
    /// `ep`), the stops it reaches by belonging to its station, the other stops near enough, and its ways onto the
    /// network.
    fn reach_ends(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> (WalkProfile, FxHashMap<StopIdx, Secs>, Vec<StopIdx>, End) {
        let search = WalkProfile { backwards: to_here, ..*profile };
        let profile = &search;
        let speed = profile.speed_mps;
        let mut best: FxHashMap<StopIdx, Secs> = FxHashMap::default();
        if let Some(st) = ep.station {
            for &s in self.tt.station_stops(st) {
                best.insert(s, 0);
            }
        }
        let radius = max_s as f32 * speed;
        let mut near: Vec<StopIdx> = Vec::new();
        self.idx.stops_around(ep.pos, radius, |s| {
            if !best.contains_key(&s) && self.tt.stops[s as usize].pos.dist_m(&ep.pos) <= radius {
                near.push(s);
            }
        });

        // A station is entered at street level: do not let its centre point
        // fall into an underpass or onto a deck that happens to be nearest.
        // from each of the point's lines onto the network and from the doors of the building it is in (a station is
        // entered at street level, as above)
        let end = match (ep.station, self.walk.as_ref()) {
            (Some(_), Some(walk)) => End::station(walk, self.doors.as_ref(), ep.pos, profile),
            (None, Some(walk)) => End::place_at(walk, self.doors.as_ref(), ep.pos, profile, Some(ep.place.name.as_str())),
            _ => End::exact(ep.pos, None),
        };
        (search, best, near, end)
    }

    /// The ways with opening hours [`App::reach_now`] can meet, at any time ([`WalkRouter::hours_within`]): from all
    /// of its ways onto the network to all of the stops it walks to, as far as its longest walk.
    fn reach_hours(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Vec<u32> {
        let Some(walk) = self.walk.as_ref() else { return Vec::new() };
        let (profile, _, near, end) = self.reach_ends(ep, profile, max_s, to_here);
        let froms: Vec<(Snap, f32, f32)> = end.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect();
        let targets: Vec<Snap> = near.iter().filter_map(|&s| self.link(s).map(|l| l.snap())).collect();
        walk.hours_within(&froms, &targets, &profile, max_s as f32)
    }

    /// [`App::reach`], searched.
    fn reach_now(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Reach {
        let (search, mut best, near, end) = self.reach_ends(ep, profile, max_s, to_here);
        let profile = &search;
        let speed = profile.speed_mps;
        let mut via: FxHashMap<StopIdx, &'static str> = best.keys().map(|&s| (s, "station")).collect();
        let mut routed: Vec<bool> = vec![false; near.len()];
        if let (Some(walk), false) = (self.walk.as_ref(), end.joins.is_empty()) {
            let mut idx = Vec::with_capacity(near.len());
            let mut targets = Vec::with_capacity(near.len());
            for (i, &s) in near.iter().enumerate() {
                if let Some(l) = self.link(s) {
                    idx.push(i);
                    targets.push(l.snap());
                }
            }
            // the metres from the point to the network and from it to the stop are in `c`; a stop is reached when a
            // candidate's walk to it leaves room for the buffer
            let limit = (max_s - ACCESS_BUFFER_S).max(0) as f32;
            // a line through a building, onto another floor or across unmapped ground only for the stops no other
            // reaches in time (ends::reach_costs); a step-free walker's journey that takes one says so (plan.rs)
            let costs = ends::reach_costs(walk, &end, &targets, profile, max_s as f32, limit);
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
        }
        // Stops the network search could not reach (not linked, or no walking
        // data here): fall back to the straight line with a detour factor,
        // but only nearby, so a river or motorway is not walked through.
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
        Reach { stops, end, via }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(n: i32) -> ReachKey {
        let profile = crate::plan::profile_from(&model::PlanOptions::default());
        ReachKey { pos: LatLon { lat: 469_490_000 + n, lon: 74_391_000 }, station: None, name: "Pinned location".into(), profile, max_s: 1200, to_here: false }
    }
    fn reach(n: u32) -> Arc<Reach> {
        Arc::new(Reach { stops: vec![(n, 60)], end: End::default(), via: FxHashMap::default() })
    }
    const NONE: &[u32] = &[];

    #[test]
    fn an_address_s_point_from_the_client_is_used_only_within_the_supported_area() {
        // ENG-4: a huge, NaN or out-of-area coordinate sent with an addr: id became LatLon::NONE or a point abroad
        let tt = kante_core::Timetable { feed_version: "test-feed".into(), ..Default::default() };
        let mut raw = kante_search::RawData::default();
        let house = LatLon::from_deg(46.94818, 7.44850);
        raw.add_addr("Kramgasse", "49", "3011", "Bern", house);
        let ix = kante_search::build_from_raw(&tt, &raw);
        let id = ix.reverse(house).expect("the house").id;
        let mut app = App::bare(tt);
        app.search = Some(ix);
        let at = |lat: f64, lon: f64| app.resolve(&model::PlaceRef { id: Some(id.clone()), lat: Some(lat), lon: Some(lon), ..Default::default() }).unwrap().pos;
        // a point the client sent within the area: its own (ids are only stable within one index build)
        assert_eq!(at(46.95, 7.44), LatLon::from_deg(46.95, 7.44));
        // anything else: the index's
        for (lat, lon) in [(f64::NAN, 7.44), (46.95, f64::INFINITY), (1e300, 1e300), (-214.7, 7.44), (46.95, 25.0), (0.0, 0.0)] {
            assert_eq!(at(lat, lon), house, "{lat},{lon}");
        }
        // and over gRPC, where a coordinate is i32 in 10^-7 degrees
        let far: model::PlaceRef = crate::pb::PlaceRef { id: Some(id.clone()), pos: Some(crate::pb::Coord { lat_e7: i32::MAX, lon_e7: i32::MIN }), ..Default::default() }.into();
        assert_eq!(app.resolve(&far).unwrap().pos, house);
    }

    #[test]
    fn a_stop_search_asked_again_is_given_as_it_was() {
        let mut c = ReachCache::default();
        let r = reach(1);
        c.put(key(1), NONE.into(), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), NONE, None).unwrap(), &r));
        // another place, or other ways closed at its time: not the same search
        assert!(c.get(&key(2), NONE, None).is_none());
        assert!(c.get(&key(1), &[7], None).is_none());
    }

    #[test]
    fn at_another_time_only_the_ways_its_search_can_meet_count() {
        let mut c = ReachCache::default();
        let r = reach(1);
        c.put(key(1), Arc::from([3, 7]), r.clone());
        // way 7 is closed then and now, way 3 only then, way 9 only now: the search meets 7 and 9, not 3
        assert!(Arc::ptr_eq(&c.get(&key(1), &[7], Some(&[7, 8])).unwrap(), &r));
        assert!(c.get(&key(1), &[7, 9], Some(&[7, 9])).is_none(), "a way it meets is closed now, not then");
        assert!(c.get(&key(1), NONE, Some(&[7])).is_none(), "a way it meets was closed then, not now");
        assert!(c.get(&key(2), &[3, 7], Some(&[])).is_none(), "another search");
        // the ways of a key are kept with it
        c.put_deps(key(1), Arc::from([7, 8]));
        assert_eq!(c.deps(&key(1)).as_deref(), Some(&[7, 8][..]));
        assert!(c.deps(&key(2)).is_none());
    }

    #[test]
    fn an_answer_searched_ahead_stays_for_times_alike() {
        let mut c = ReachCache::default();
        let r = reach(1);
        c.put_warm(key(1), Arc::from([3]), Arc::from([3, 4]), r.clone());
        // the ways it meets as then (way 9 it does not meet): given, and its ways known
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3, 9], None).unwrap(), &r));
        assert!(c.warm_for(&key(1), &[3]) && !c.warm_for(&key(1), &[3, 4]) && !c.warm_for(&key(2), &[3]));
        assert_eq!(c.deps(&key(1)).as_deref(), Some(&[3, 4][..]));
        assert!(c.get(&key(1), &[4], None).is_none(), "way 3 open, way 4 closed: not as then");
        // not pushed out by the others
        for n in 10..10 + REACHES_KEPT as i32 + 1 {
            c.put(key(n), NONE.into(), reach(0));
        }
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3], None).unwrap(), &r));
        // at most WARM_PER_KEY of one search, the oldest going first
        for n in 0..WARM_PER_KEY as u32 {
            c.put_warm(key(1), Arc::from([100 + n]), Arc::from([3, 4, 100 + n]), reach(n));
        }
        assert_eq!(c.warm.len(), WARM_PER_KEY);
        assert!(!c.warm_for(&key(1), &[3]), "the first one went");
    }

    #[test]
    fn the_search_asked_longest_ago_goes_first() {
        let mut c = ReachCache::default();
        for n in 0..REACHES_KEPT as i32 {
            c.put(key(n), NONE.into(), reach(n as u32));
        }
        // (asked again: kept as the newest)
        assert!(c.get(&key(0), NONE, None).is_some());
        c.put(key(-1), NONE.into(), reach(0));
        assert_eq!(c.kept.len(), REACHES_KEPT);
        assert!(c.get(&key(0), NONE, None).is_some());
        assert!(c.get(&key(1), NONE, None).is_none(), "the oldest left");
        assert!(c.get(&key(-1), NONE, None).is_some());
    }
}
