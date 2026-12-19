//! Everything the server keeps in memory, and the small helpers that turn
//! engine indices into API objects.

use crate::model;
use crate::manifest::{self, Check, Manifest};
use anyhow::{Context, Result};
use kante_core::geo::grid::FrozenGrid;
use kante_core::geo::{BBox, CellGrid, LatLon};
use kante_core::time::Secs;
use kante_core::*;
use kante_raptor::Router;
use kante_search::SearchIndex;
use kante_walk::{WalkCost, WalkRouter};
use parking_lot::RwLock;
use rustc_hash::FxHashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

/// Uniform grid over points for radius and bbox lookups.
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
    /// Calls `f` for every point index in cells touching `bbox` (a superset of the points inside).
    pub fn for_bbox(&self, bbox: &BBox, f: impl FnMut(u32)) {
        let ((x0, y0), (x1, y1)) = (bbox.min.xy(), bbox.max.xy());
        let (a, b) = (self.0.cell_of(x0 as f64, y0 as f64), self.0.cell_of(x1 as f64, y1 as f64));
        if (b.0 as i64 - a.0 as i64) * (b.1 as i64 - a.1 as i64) > 250_000 {
            return; // absurdly large request
        }
        self.0.for_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, f)
    }
    pub fn around(&self, p: LatLon, radius_m: f32, f: impl FnMut(u32)) {
        self.for_bbox(&BBox::around(p, radius_m), f)
    }
}

pub struct LiveState {
    pub view: Option<Arc<dyn LiveView>>,
    pub meta: model::RealtimeMeta,
}

/// Mapped stop links and their interned street/place names from `links.bin`.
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
    /// ATLAS SLOID → the engine's quays on it. Usually one, whose id is the SLOID; a platform
    /// whose sectors the timetable splits has one quay per part (`…_pf:5A-C`).
    pub sloid_stops: FxHashMap<String, Vec<StopIdx>>,
    /// Normalised station names for the fallback search.
    pub station_norm: Vec<String>,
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
    /// Searches, reverse lookups and trips being answered at once (short work, apart from the other slots so it
    /// neither waits behind plans nor holds the request threads).
    pub lookup_slots: Arc<tokio::sync::Semaphore>,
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
    pub data_dir: PathBuf,
    /// Buildings and their doors (`doors.bin`), for walks that start in or end at one.
    pub doors: Option<kante_link::doors::DoorIndex>,
    /// The way each pattern's vehicles take on the rails and roads (`shapes.bin`); None: straight lines between stops.
    pub shapes: Option<kante_shapes::Shapes>,
    /// The last stop searches' answers ([`App::reach`]).
    pub reaches: parking_lot::Mutex<ReachCache>,
    /// The last stop time of any trip, from the start of its service day ([`App::last_time`]).
    pub last_time: std::sync::OnceLock<Secs>,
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
    (40.0..=52.0).contains(&lat) && (0.0..=20.0).contains(&lon)
}

fn round7(v: f64) -> f64 {
    (v * 1e7).round() / 1e7
}

/// The slopes in `slopes.bin` when the manifest says they belong to the walk graph in `walkgraph.bin`, which `g` is
/// (none when there are none, or they are stale: walks then timed as if flat).
pub fn load_slopes(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<Slopes> {
    m.id_of(manifest::SLOPES)?;
    let s = io::load::<Slopes>(&built.join(manifest::SLOPES), SLOPES_SCHEMA).ok()?;
    (s.len() == g.edges.len()).then_some(s)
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

        // A change takes the walk between the two boarding points, as the footpaths time it (and the seconds the
        // traveller asks for on top). The timetable's own minimum change times are not used: they are one number
        // for a whole station and every walker, sometimes more than this walk and sometimes less.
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
                (None, fp.clone(), fp.clone(), fp)
            }
        };
        // a piece of the walking network no boarding point is on is an island: an end of a walk only there also takes
        // a line to the nearest way of the rest (kante_walk::ISLAND_M, kante_link::ends)
        if let (Some(w), Some(l)) = (walk.as_mut(), stop_links.as_ref()) {
            let t = Instant::now();
            let edges: Vec<u32> = l.links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap_edge).collect();
            kante_core::mem::step("islands", || w.set_stops(&edges));
            eprintln!("  islands of the walking network: {:.2}s", t.elapsed().as_secs_f32());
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
        let today = kante_core::time::from_unix(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)).0;
        kante_core::mem::step("router: today's trips", || router.warm_up(today));
        // The footpath sets are final here: derive the router's data from them now.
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
            t0.elapsed().as_secs_f32(),
            tt.stations.len(),
            tt.stops.len(),
            tt.trips.len(),
            fp_normal.len(),
            if walk.is_some() { "on" } else { "off" },
            if search.is_some() { "full" } else { "stations only" },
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
            lookup_slots: per_core(),
            streams: Default::default(),
            profiles: Default::default(),
            occupancy: Default::default(),
            walk_bbox,
            walks_abroad,
            data_dir: data_dir.to_path_buf(),
            doors,
            shapes,
            reaches: Default::default(),
            last_time: Default::default(),
        })
    }

    /// An engine with this timetable and nothing else (no walking network, search index, links, doors or shapes),
    /// for tests of the HTTP API.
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
            lookup_slots: per_core(),
            streams: Default::default(),
            profiles: Default::default(),
            occupancy: Default::default(),
            walk_bbox: BBox::from_deg(0.0, 0.0, 0.0, 0.0),
            walks_abroad: false,
            data_dir: PathBuf::new(),
            doors: None,
            shapes: None,
            reaches: Default::default(),
            last_time: Default::default(),
            tt,
        }
    }

    /// The last stop time of any trip, from the start of its service day (past 24:00: a trip of the day before can
    /// run until then). Looked for when first asked.
    pub fn last_time(&self) -> Secs {
        *self.last_time.get_or_init(|| (0..self.tt.trips.len()).filter_map(|t| self.tt.trip_times(t as TripIdx).last()).max().unwrap_or(0))
    }

    /// The quays a `quay=` parameter names: an engine quay id, or an ATLAS SLOID (all the
    /// engine's quays on that boarding point). Empty when unknown.
    pub fn quays_of(&self, id: &str) -> Vec<StopIdx> {
        if let Some(v) = self.sloid_stops.get(id) {
            return v.clone();
        }
        self.stop_ids.get(id).map(|&s| vec![s]).unwrap_or_default()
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
            id: format!("st:{}", s.gtfs_id),
            kind: "station",
            name: s.name.clone(),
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
        let line = self.tt.trip_line(trip);
        // Cableways, funiculars and lifts carry an internal course number as
        // their "line name" ("2350"); nobody knows them by it.
        let internal = matches!(line.mode, Mode::Funicular | Mode::Cableway | Mode::Lift) && line.name.len() >= 3 && line.name.chars().all(|c| c.is_ascii_digit());
        model::LineBadge {
            name: if internal { String::new() } else { line.name.clone() },
            category: line.category.clone(),
            mode: line.mode.as_str(),
            operator: self.tt.agencies.get(line.agency as usize).map(|a| a.name.clone()).unwrap_or_default(),
        }
    }

    pub fn quay(&self, s: StopIdx) -> model::Quay {
        let stop = &self.tt.stops[s as usize];
        let station = &self.tt.stations[stop.station as usize];
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let noun = if stop.precision == Precision::Station {
            "stop"
        } else if stop.modes & railish != 0 {
            if stop.label.is_empty() {
                "edge"
            } else {
                "track"
            }
        } else if stop.modes & Mode::Boat.bit() != 0 {
            "pier"
        } else if !stop.label.is_empty() {
            "bay"
        } else {
            "edge"
        };
        let link = self.link(s);
        let side = link.and_then(|l| {
            let links = self.links.as_ref()?;
            if l.side_side > 7 || l.side_ref_kind > 2 || (noun == "track" && !stop.label.is_empty()) {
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
            id: stop.gtfs_id.clone(),
            sloid: stop.sloid.clone(),
            station_id: format!("st:{}", station.gtfs_id),
            station_name: station.name.clone(),
            label: stop.label.clone(),
            sectors: (!stop.sectors.is_empty()).then(|| stop.sectors.clone()),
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
                let idx = *self.station_ids.get(st).ok_or_else(|| format!("unknown station {id}"))?;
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
        let closed = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at));
        let deps = {
            let mut c = self.reaches.lock();
            if let Some(r) = c.get(&key, &closed, None) {
                return r;
            }
            c.deps(&key)
        };
        // kept for another time when the ways its search can meet were as now
        if let Some(r) = deps.as_ref().and_then(|d| self.reaches.lock().get(&key, &closed, Some(d))) {
            return r;
        }
        // searched; the first time, compute `reach_ends` once and share it across both searches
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

    /// Searches both `reach` and `far` (`far > reach`) for `ep`, sharing `reach_ends`, opening-hours
    /// discovery, and the primary doubt-0 Dijkstra pass up to `far` when both miss the cache.
    pub fn reach_pair(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> (Arc<Reach>, Arc<Reach>) {
        if far <= reach {
            let r = self.reach(ep, profile, reach, to_here);
            return (r.clone(), r);
        }
        let (k_near, k_far) = (reach_key(ep, profile, reach, to_here), reach_key(ep, profile, far, to_here));
        let closed = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at));
        let (hit_n, hit_f, d_near, d_far) = {
            let mut c = self.reaches.lock();
            let dn = c.deps(&k_near);
            let df = c.deps(&k_far);
            let hn = c.get(&k_near, &closed, dn.as_deref());
            let hf = c.get(&k_far, &closed, df.as_deref());
            (hn, hf, dn, df)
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

    /// Searches ahead [`App::reach`] of `ep` at `profile`'s time, unless an answer searched ahead holds then (the
    /// ways its search can meet open and closed as they are). Was it searched?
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

    /// Warms both `reach` and `far` for `ep` in one unified doubt-0 walk pass when both need warming.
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

    /// What [`App::reach_now`] searches from and to: the walker as it searches (against the direction of travel to
    /// `ep`), the stops it reaches by belonging to its station, the other stops near enough, and its ways onto the
    /// network.
    fn reach_ends(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> (WalkProfile, FxHashMap<StopIdx, Secs>, Vec<StopIdx>, End) {
        let search = WalkProfile { backwards: to_here, ..*profile };
        let profile = &search;
        let speed = profile.speed_mps;
        let mut best: FxHashMap<StopIdx, Secs> = FxHashMap::default();
        if let Some(st) = ep.station {
            for &s in &self.tt.stations[st as usize].stops {
                best.insert(s, 0);
            }
        }
        let radius = max_s as f32 * speed;
        let mut near: Vec<StopIdx> = Vec::new();
        self.stop_grid.around(ep.pos, radius, |s| {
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
    fn reach_hours_from(&self, profile: &WalkProfile, near: &[StopIdx], end: &End, max_s: Secs) -> Vec<u32> {
        let Some(walk) = self.walk.as_ref() else { return Vec::new() };
        let froms: Vec<(Snap, f32, f32)> = end.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect();
        let targets: Vec<Snap> = near.iter().filter_map(|&s| self.link(s).map(|l| l.snap())).collect();
        walk.hours_within(&froms, &targets, profile, max_s as f32)
    }

    /// [`App::reach`], searched.
    fn reach_now(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Reach {
        let (search, best, near, end) = self.reach_ends(ep, profile, max_s, to_here);
        let r = self.reach_now_from(ep, &search, best, &near, &end, max_s);
        Reach { end, ..r }
    }

    /// Finish a [`Reach`] from precomputed `reach_ends` (returns `end: End::default()`, filled by caller).
    fn reach_now_from(&self, ep: &Endpoint, profile: &WalkProfile, best: FxHashMap<StopIdx, Secs>, near: &[StopIdx], end: &End, max_s: Secs) -> Reach {
        let mut idx = Vec::new();
        let mut targets = Vec::new();
        let costs = if let (Some(walk), false) = (self.walk.as_ref(), end.joins.is_empty()) {
            idx.reserve(near.len());
            targets.reserve(near.len());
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
            ends::reach_costs(walk, end, &targets, profile, max_s as f32, limit)
        } else {
            Vec::new()
        };
        self.finish_reach(ep, profile, best, near, end, &idx, costs, max_s)
    }

    /// Unified `reach_now` for both `reach` and `far` (`far > reach`): runs one `many_to_many_raw`
    /// Dijkstra up to `far` for the primary doubt level and derives both `reach` and `far` results
    /// while preserving exact doubt-tier and per-candidate fallback semantics.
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
        let mut routed: Vec<bool> = vec![false; near.len()];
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
        Reach { stops, end: End::default(), via }
    }
}

/// Complete [`ends::reach_costs`] starting from an already-computed `many_to_many_raw` pass for `doubts[0]`.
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
        let mut quick: Vec<(usize, WalkCost, usize)> = Vec::new();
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
                    let res = walk.many_to_many_raw(std::slice::from_ref(&src0[k]), &sub_k, profile, max_s);
                    (idxs, res)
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
            let chosen = pref.iter().position(|&p| p == i).and_then(|j| best[j]).map(|b| (b.1, b.2));
            let (c, k) = chosen.unwrap_or((c, k));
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
