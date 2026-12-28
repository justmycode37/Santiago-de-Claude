# Kante — architecture and contracts

Kante is a mobile-first web app (PWA) for door-to-door public transport in
Switzerland. Its point of difference: it routes to the **individual boarding
point** (bus bay, tram edge, track + sector, pier — Swiss German "Kante"), walks
you there on a real multi-level pedestrian network at **your** walking speed,
and can start a journey from **inside a running vehicle**.

Pilot area for detailed walking is Bern; timetable routing is national. Nothing
in the design is Bern-specific: the walking area is a bounding box option.

```
 opentransportdata.swiss            OpenStreetMap (Geofabrik extracts)
 ┌───────────────────────┐          ┌──────────────────────────────┐
 │ GTFS static (national)│          │ CH, LI, border/*.osm.pbf     │
 │ atlas boarding points │          └──────┬───────────────┬───────┘
 │ SIRI-ET / GTFS-RT     │                 │               │
 └───┬────────────┬──────┘                 ▼               ▼
     │            │                  kante-osm        kante-search
     ▼            │                  WalkGraph +      addresses, POIs
 kante-gtfs       │                  OsmExtract       + stations
 Timetable        │                        │               │
     │            │        kante-link ◄────┤               │
     │            │        StopLink + Footpaths            │
     ▼            ▼              │         ▼               │
 kante-raptor  kante-rt          │    kante-walk           │
 journeys      live updates      │    snap/route/steps     │
     └────────────┴──────────────┴─────────┴───────────────┘
                              │
                        kante-server  (tonic gRPC + gRPC-Web; API in engine/proto)
                              │
                        the web app (apps/web/src/, generated client in apps/web/src/gen/)
```

## Repository layout

| Path | What |
|---|---|
| `rust/crates/core` | Shared data model. **The contract between crates.** Read it first. |
| `rust/crates/text` | Text without accents, case and punctuation. Without dependencies, so that the AR camera's matching stays small in every app |
| `rust/crates/gtfs` | GTFS + atlas → `Timetable` |
| `rust/crates/raptor` | Journey search, departures, vehicles on a `Timetable` |
| `rust/crates/osm` | OSM PBF → `WalkGraph` + `OsmExtract` |
| `rust/crates/walk` | Snapping, pedestrian routing, turn-by-turn steps on a `WalkGraph` |
| `rust/crates/link` | Attaches timetable Stops to the walk graph, precomputes `Footpaths` |
| `rust/crates/elevation` | The slopes of the walk graph's edges from swisstopo's terrain model (`Slopes`) |
| `rust/crates/shapes` | The way each pattern's vehicles take on OSM's rails and roads (`Shapes`, `shapes.bin`; `docs/LIVE-API.md`) |
| `rust/crates/search` | Geocoder: stations, addresses, POIs |
| `rust/crates/rt` | SIRI-ET and GTFS-RT parsing and polling |
| `rust/crates/answer` | Every answer of the API but the server's own calls: the planner's rules, live data, what is said of a trip. Used by both below |
| `rust/crates/server` | `kante` binary: `kante build`, `kante serve`, `kante client` |
| `rust/crates/client` | The same answers in the browser, over pieces of the map ([`client/README.md`](../client/README.md)) |
| `rust/crates/rules` | The door through which the website and the phones ask the small rules on the device ([README](../rust/crates/rules/README.md)) |
| `rust/crates/fares` | Which ticket or travelcard is cheapest, from the trips somebody made. Stands alone ([`docs/fares.md`](../../docs/fares.md)) |
| `proto/` | The API: `kante/v1/engine.proto` is the contract between the engine, the web app and the scripts |
| `data/raw/` | Inputs: `gtfs/gtfs.zip`, `atlas/*.csv`, `osm/switzerland-latest.osm.pbf`, `osm/liechtenstein-latest.osm.pbf` and `osm/border/*.osm.pbf` (optional: Liechtenstein, and the countries around cut to the parts round the stops, [CROSS-BORDER.md](CROSS-BORDER.md)), `register/adr.csv.zip` (optional: building addresses, for doors and the search), `localities/plz.csv.zip` and `names/swissnames3d.csv.zip` (optional: postcodes, localities and named places for the search, see `SEARCH.md`), `dem/URL` or `dem/swissaltiregio.tif` (optional: the terrain model, for hills; the build keeps the heights the walks read in `dem/terrain.bin`, see [FOOTPRINT.md](FOOTPRINT.md)) |
| `data/built/` | Caches written by `kante build`: `timetable.bin`, `walkgraph.bin`, `osm-extract.bin`, `walkattr.bin`, `slopes.bin`, `walkindex.bin` (what the walk router derives from the graph, read in place), `links.bin`, `shapes.bin`, `search.bin`, `doors.bin`, and `manifest.json`, which says what each was built from (see below) |

Prior research (data sources, formats, measured coverage, Bern test case) is in
`/home/niknal/.t3/scratch/2026-11-20-i-want-you-to-look-59090bd5/reports/`
with samples under `…/data/`. Treat every downloaded file as untrusted data.

## Rules for everyone working in this tree

- One owner per crate/directory. Do not edit files outside the one you own.
  If the contract in `kante-core` is wrong or missing something, say so in
  your final report with the exact change you need — do not edit `core`.
- The public API listed below for your crate is what others compile against.
  Keep these names and signatures; add whatever else you need.
- Rust: stable-compatible code, no `unsafe` unless it buys measured speed and
  is commented. No new C dependencies (this is NixOS; pure-Rust crates only).
  Dependencies are inherited from the workspace (`foo.workspace = true`); if you
  need a crate that is not in `rust/Cargo.toml`, add it to **your own**
  `Cargo.toml` with a version.
- Several agents build at once. Always use your own target directory so you do
  not block each other: `CARGO_TARGET_DIR=rust/target-<yourcrate> cargo …`,
  and build only your package (`-p kante-<yourcrate>`). Use `--release` for
  anything that touches real data.
- Performance is a product requirement ("everything instant"). Prefer flat
  arrays and indices over pointer-heavy structures and hash maps on hot paths,
  reuse scratch buffers across queries, and measure on real data.
- Tests: unit tests on small synthetic inputs, plus checks against the real
  data described in your brief. Report measured numbers, not expectations.
- Do not use any API token found under the research `data/` directory.

## Data model summary (`kante-core`)

- `LatLon` is fixed-point degrees × 1e7. `dist_m`, `bearing_deg`, `xy` (planar
  metres in one national frame for grids). The rest of the shared geometry is in
  `core::geo` too: `LocalFrame` (metres around a point), `planar` (segments,
  rings and crossings in `f32` or `f64` metres), `polyline` (lines of `LatLon`
  measured along their length) and `CellGrid` / `grid::FrozenGrid` (items by
  square cell); `core::Dsu` is the union–find. Use these, not a copy.
- Times are service-day seconds (`Secs`), dates are days since 1970 (`Date`);
  `time::to_unix(date, secs)` converts. Europe/Zurich.
- `Timetable`: `stations` ⊃ `stops` (boarding points); `patterns` (RAPTOR
  routes) with `pattern_stops`/`pattern_flags`; `trips` sorted within their
  pattern; `times` = `[arr, dep]` per stop per trip; service calendars as
  bitsets; `stop_patterns` CSR; in-seat `continuations`; `official_transfers`.
  `Timetable::day_index(date)` lists the trips running on a date per pattern.
- `WalkGraph`: junction `nodes`, `edges` (`WalkEdge`: kind, level at both
  ends, flags, steps, length, name), polyline pool `geom`, CSR `adj`.
- Walking time is always `var_m / speed + fix_s` (see `core::walk` docs). Hills add to `var_m`, per
  direction (`core::slope`): `Slopes` (`slopes.bin`) holds each edge's extra metres of time, route-choice
  effort and wheelchair steepness both ways, and the metres it climbs; the server puts them in
  `WalkGraph::slopes` before it builds the router. `WalkProfile::hills` (`HillsPref`: ignore, normal,
  avoid) weights the effort.
- `LinkData`: per-Stop `StopLink` (snap onto the graph, level, side of road)
  and `Footpaths` for the normal and the step-free profile.
- `LiveView` / `TripLive`: per-trip delays, cancellations, changed boarding
  points for one service date. `LiveView::delay_bounds` (a `DelayIndex`,
  built by `LiveSnapshotBuilder::build_indexed`) bounds the delays per date,
  pattern and stop: the router looks back for late trips only as far as the
  trips of that pattern or stop need, and plans without live data where a
  query's dates have none. `LiveView::for_each_trip` lists the live trips and
  `LiveView::derived` / `Footpaths::derived` hold what the router derives from
  a snapshot or a footpath set, once per snapshot or set.
- **Target pruning** (`raptor::lower_bounds`): a label at stop `s` at time `t`
  is dropped once `t + lb(s)` reaches the best arrival found with that many
  rides. `lb` is the distance to the destination in a minimum-travel-time
  graph over stations (fastest scheduled hop per pattern, in-seat
  continuations, footpaths at the query's speed, live hops that are faster
  than scheduled), found by a lazy, budgeted backward Dijkstra per query. It
  never over-estimates. (An in-seat continuation whose live departure would be
  before the live arrival of the trip feeding it is not ridden: the live
  snapshot carries the vehicle's lateness into the trip it goes on as
  (`LiveSnapshotBuilder::carry_on`), and `follow` skips what is left over, a
  continuation measured to have left already.)
  With vias the graph has a layer per via still to come, so `lb` counts the
  way through them and the stays; and `RideBounds` (`Router::ride_bounds`, made
  once per request) says how many rides a stop still is from the destination
  through them, so a label is held against the best arrival with that many
  more. A via that is a place is a goal of its own (`via_hopeless`): it is the
  only way out of its layer, so a label that can only reach it after an arrival
  already there with no more rides is dropped, by a second bound that ends at
  the place. The searches of the later service days (`by_day` in the server's
  `plan.rs`) are given what the earlier ones found (`Query::known`) and look
  only for better; where the search before got on no trip of its eve
  (`Query::eve`), what it found settles all but the day after. Of journeys that leave, arrive and change alike, which one
  is kept depends on the order of the scan, and so on what was pruned.

## Crate APIs

### kante-gtfs

```rust
pub struct ImportOptions {
    pub gtfs_zip: PathBuf,
    /// Directory with traffic-point.csv, sectors.csv, prm-platform.csv (atlas). Optional.
    pub atlas_dir: Option<PathBuf>,
    /// Frequency templates are materialised with at least this headway (default 300 s).
    pub min_headway_s: u32,
}
pub fn import(opts: &ImportOptions) -> anyhow::Result<kante_core::Timetable>;
```

### kante-raptor

```rust
pub struct Router { /* owns Arc<Timetable>, DayIndex cache, id maps, segment grid */ }

impl Router {
    pub fn new(tt: Arc<Timetable>) -> Self;
    pub fn timetable(&self) -> &Arc<Timetable>;
    /// Pareto-optimal journeys (arrival time vs. number of rides) for every
    /// departure in `[q.from, q.from + q.window]`, sorted by departure.
    pub fn plan(&self, q: &Query) -> Vec<Journey>;
    /// Next departures from any of `stops`, sorted by live departure time.
    pub fn departures(&self, stops: &[StopIdx], date: Date, from: Secs, limit: usize,
                      live: Option<&dyn LiveView>) -> Vec<DepartureEvent>;
    /// Trips under way inside `bbox` at `now` (service-day seconds of `date`), sorted by day and trip.
    pub fn vehicles(&self, bbox: &BBox, date: Date, now: Secs,
                    live: Option<&dyn LiveView>) -> Vec<VehicleSeg>;
    pub fn find_trip(&self, gtfs_trip_id: &str) -> Option<TripIdx>;
    /// Trips carrying this Swiss journey id (several GTFS variants can share one).
    pub fn find_sjyid(&self, sjyid: &str) -> &[TripIdx];
    /// Target pruning with per-stop lower bounds, on by default (for tests and measuring).
    pub fn set_target_bounds(&self, on: bool);
}

pub struct Query<'a> {
    /// Service date that all `Secs` in the query and the answer are relative to.
    pub date: Date,
    /// Earliest time to leave the origin.
    pub from: Secs,
    /// Length of the departure window; 0 = one earliest-arrival search.
    pub window: Secs,
    /// Latest acceptable arrival at the destination (`arriveBy`); later
    /// journeys are neither returned nor explored.
    pub max_arr: Option<Secs>,
    /// (stop, seconds needed to reach it from the origin). Ignored when `onboard` is set.
    pub access: &'a [(StopIdx, Secs)],
    /// (stop, seconds from it to the destination).
    pub egress: &'a [(StopIdx, Secs)],
    pub onboard: Option<Onboard>,
    pub footpaths: &'a Footpaths,
    pub walk_speed: f32,
    /// Added to every change of vehicle on top of the walking time.
    pub transfer_margin: Secs,
    /// Footpaths longer than this (at `walk_speed`) are not used.
    pub max_walk: Secs,
    pub max_transfers: u8,
    /// Allowed modes as a bitmask of `Mode::bit()`.
    pub modes: u16,
    pub live: Option<&'a dyn LiveView>,
    /// Stations or places every journey goes through, in order (at most `MAX_VIA` = 3).
    pub via: &'a [Via<'a>],
    /// From `Router::ride_bounds` for these ends and vias, or for more of them.
    pub rides: Option<&'a RideBounds>,
    /// (dep, arr, transfers), last departure first: only journeys better than these are wanted (with a `window`).
    pub known: &'a [(Secs, Secs, u8)],
    /// Set when the search got on a trip of the service day before `date`.
    pub eve: Option<&'a AtomicBool>,
}

/// A station a journey goes through: it gets off at or walks to one of `stops` (from the origin or between two
/// rides), or with `stay == 0` may also stay seated past one (not one the live feed has the vehicle skip); with
/// `stay > 0` the next vehicle leaves at least `stay` after the arrival there, plus the change time and walk, and a
/// walk to the destination starts `stay` after it. Planned in the one search, with labels per number of vias gone
/// through (`plan.rs`). A place that is no station has walks instead: `arrive` (stop → place) and `leave`
/// (place → stop), each stop once; it is a node of its own in the search, the best arrival there each round
/// starting the next layer from its `leave` stops once (`Leg::ToVia`/`FromVia`).
/// Limit: a journey through vias rides on at most three service days (a query knows its date and the days either
/// side; the server searches from every date that can hold one): one spanning four, e.g. a 71:35 service and a
/// change at the via, is not found.
pub struct Via<'a> { pub stops: &'a [StopIdx], pub stay: Secs,
                     pub arrive: &'a [(StopIdx, Secs)], pub leave: &'a [(StopIdx, Secs)],
                     // the walks straight from the origin to the first, from the last to the destination
                     pub from_origin: Option<Secs>, pub to_dest: Option<Secs> }

/// The traveller sits in `trip` (service date `date`) and its next stop is position `next_pos`.
pub struct Onboard { pub trip: TripIdx, pub date: Date, pub next_pos: u16 }

pub struct Journey {
    /// Leave the origin / reach the destination, relative to `Query::date`.
    pub dep: Secs,
    pub arr: Secs,
    pub transfers: u8,
    pub legs: Vec<Leg>,
}

pub enum Leg {
    /// Origin → first stop. Absent in on-board plans.
    Access { to: StopIdx, dep: Secs, arr: Secs },
    /// `date` is the trip's own service date; `dep`/`arr` are live-adjusted and
    /// relative to `Query::date`. `stay_seated`: reached by an in-seat
    /// continuation from the previous Ride. `onboard`: the trip the traveller is on.
    Ride { trip: TripIdx, date: Date, from_pos: u16, to_pos: u16, dep: Secs, arr: Secs,
           stay_seated: bool, onboard: bool },
    /// Walk between two stops (`from == to` for a same-point change; then var_m = fix_s = 0).
    /// `arr - dep` is the pure walking time; the margin is not included.
    Transfer { from: StopIdx, to: StopIdx, dep: Secs, arr: Secs, var_m: u16, fix_s: u16 },
    /// Last stop → destination.
    Egress { from: StopIdx, dep: Secs, arr: Secs },
    /// Walks to and from via place `via` (`from`/`to` NONE: the origin / the destination); the stay is the gap.
    ToVia { via: u8, from: StopIdx, dep: Secs, arr: Secs },
    FromVia { via: u8, to: StopIdx, dep: Secs, arr: Secs },
}

pub struct DepartureEvent { pub trip: TripIdx, pub date: Date, pub pos: u16, pub stop: StopIdx,
                            /// scheduled and live departure, relative to the `date` argument of `departures`
                            pub dep: Secs, pub live_dep: Secs, pub cancelled: bool }

pub struct VehicleSeg { pub trip: TripIdx, pub date: Date,
                        /// travelling from position `pos` to `pos + 1`, or dwelling at `pos` when `dwell`
                        pub pos: u16, pub dwell: bool,
                        /// live-adjusted departure at `pos` and arrival at `pos + 1`, relative to the `date` argument
                        pub dep: Secs, pub arr: Secs }
```

Change time between rides: `walk_secs(var_m, fix_s, walk_speed) + transfer_margin`
via a footpath (or `transfer_margin` alone at the same Stop); zero for an in-seat
continuation. Boarding at an access stop is possible from `q.from + access secs`.

### kante-osm

```rust
pub struct OsmOptions { pub pbf: PathBuf, /// Only import this area (None = whole file).
                        pub bbox: Option<BBox> }
pub fn import(opts: &OsmOptions) -> anyhow::Result<(WalkGraph, OsmExtract)>;
```

### kante-walk

```rust
pub struct WalkRouter { /* Arc<WalkGraph> + spatial index over edge geometry */ }

pub struct SnapOptions {
    pub max_dist_m: f32,
    /// Only edges on this level (edges without a level count as level 0).
    pub level: Option<Level2>,
    /// Only edges this walker may use.
    pub profile: Option<WalkProfile>,
    /// Bitmask of `1 << EdgeKind as u8` to exclude (e.g. Steps, Lift, RoadBusy).
    pub exclude_kinds: u32,
}

pub struct WalkCost { pub var_m: f32, pub fix_s: f32 }   // time = walk_secs(var_m, fix_s, speed)

pub struct WalkPath {
    pub cost: WalkCost,
    pub dist_m: f32,
    pub stairs_up: u16,      // number of steps
    pub stairs_down: u16,
    pub lifts: u8,
    pub escalators: u8,
    pub geometry: Vec<LatLon>,
    /// Level per geometry vertex, LEVEL_NONE where unknown.
    pub levels: Vec<Level2>,
    pub steps: Vec<PathStep>,
}

pub struct PathStep {
    pub kind: StepKind,      // Depart, Walk, Cross, StairsUp, StairsDown, EscalatorUp, EscalatorDown,
                             // Lift, RampUp, RampDown, Enter, Exit, Platform, Arrive
    pub text: String,        // English instruction
    pub dist_m: f32,
    pub cost: WalkCost,
    pub name: String,
    pub level: Level2,
    pub to_level: Level2,
    pub from: u32,           // vertex range in `geometry`, inclusive
    pub to: u32,
}

impl WalkRouter {
    pub fn new(graph: Arc<WalkGraph>) -> Self;
    pub fn graph(&self) -> &Arc<WalkGraph>;
    pub fn snap(&self, p: LatLon, opts: &SnapOptions) -> Option<Snap>;
    /// Up to `k` nearest distinct edges, nearest first.
    pub fn snap_candidates(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap>;
    /// Shortest walks from one point to many, bounded by `max_time_s` at the profile's speed.
    pub fn one_to_many(&self, from: &Snap, targets: &[Snap], profile: &WalkProfile, max_time_s: f32)
        -> Vec<Option<WalkCost>>;
    pub fn route(&self, from: &Snap, to: &Snap, profile: &WalkProfile) -> Option<WalkPath>;
    /// The same from the best of several starting points, each with metres walked to it and a route-choice
    /// penalty in seconds: costs to many targets, and one walk to the best of several end points. For one end
    /// point, `route_between` takes the start `many_to_many`'s cost comes from.
    pub fn many_to_many(&self, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32)
        -> Vec<Option<WalkCost>>;
    pub fn route_between(&self, froms: &[(Snap, f32, f32)], tos: &[(Snap, f32, f32)], profile: &WalkProfile)
        -> Option<(usize, usize, WalkPath, f32)>;
    /// Edges intersecting `bbox` (for map overlays).
    pub fn edges_in(&self, bbox: &BBox) -> Vec<u32>;
}
```

### kante-link

```rust
pub struct LinkOptions { /// Footpaths are computed up to this walking time at DEFAULT_SPEED_MPS (default 720 s).
                         pub max_transfer_s: f32 }
pub fn link(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract, opts: &LinkOptions) -> LinkData;
```

Buildings, their doors and the ends of a walk (`docs/WALK-ENDS.md`):

```rust
pub mod doors { pub fn build(raw: &BuildingsRaw, register: &[Address], router: &WalkRouter, x: &OsmExtract) -> (Doors, DoorStats);
                pub struct DoorIndex; /* buildings_at, through, fits */ }
pub mod ends  { pub struct End;   // End::place / End::stop / End::exact; End::sources() feeds both searches
                pub fn snap_point(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Option<Snap>;
                pub fn reach_costs(router: &WalkRouter, end: &End, targets: &[Snap], profile: &WalkProfile, max_s: f32)
                    -> Vec<Option<WalkCost>>;
                pub fn walk(router: &WalkRouter, a: &End, b: &End, profile: &WalkProfile) -> Option<Walk>;
                pub fn draw(doors: Option<&DoorIndex>, a: &End, b: &End, w: &Walk) -> Drawn; }
```

### kante-shapes

```rust
/// Lays every pattern of `tt` onto OSM's rails, roads, ferry lines and aerialways (whole-pattern map matching).
pub fn build(tt: &Timetable, pbf: &Path, threads: usize) -> anyhow::Result<(Shapes, BuildStats)>;
pub fn fingerprint(tt: &Timetable) -> u64;      // stored in Shapes::timetable (freshness: built/manifest.json)
impl Shapes {
    pub fn piece(&self, p: PatternIdx, from: usize, to: usize) -> Option<Piece>;  // the way between two stops
    pub fn anchor(&self, p: PatternIdx, pos: usize) -> Option<LatLon>;           // where the vehicle stands
    /// A pattern of the same mode (the line's own first) making the hop a → b: for extra journeys, changed platforms.
    pub fn borrow(&self, tt: &Timetable, mode: Option<Mode>, line: &str, a: StopIdx, b: StopIdx) -> Option<(PatternIdx, usize)>;
}
```

### kante-elevation

```rust
pub mod dem { pub trait Terrain { fn heights(&self, pts: &[(f64, f64)]) -> Vec<f32>; }   // LV95 → metres, NaN = none
              pub struct Dem;  /* Dem::open(path): a tiled GeoTIFF in LV95 (swissALTIRegio) */
              pub fn wgs84_to_lv95(p: &LatLon) -> (f64, f64); }
/// One `EdgeSlope` per edge of `g`: on the ground sampled every 10 m along the edge; bridges and tunnels
/// evenly between their ends on the ground; outdoor stairs their height; everything else flat.
pub fn build(g: &WalkGraph, terrain: &dyn Terrain) -> (Vec<EdgeSlope>, SlopeStats);
```

### kante-search

```rust
pub struct SearchIndex { /* serde-serialisable */ }
pub enum HitKind { Station, Address, Poi }
pub struct Hit { pub kind: HitKind, /// "st:<station gtfs id>", "addr:<n>", "poi:<n>"
                 pub id: String, pub name: String, pub detail: String, pub pos: LatLon,
                 /// Station hits: index into `Timetable::stations`.
                 pub station: Option<StationIdx>, pub score: f32 }

pub fn build(tt: &Timetable, pbf: Option<&Path>, bbox: Option<BBox>) -> anyhow::Result<SearchIndex>;
impl SearchIndex {
    pub fn search(&self, query: &str, near: Option<LatLon>, limit: usize) -> Vec<Hit>;
    pub fn resolve(&self, id: &str) -> Option<Hit>;
    /// Nearest address / place name for a coordinate ("Bundesgasse 3, Bern").
    pub fn reverse(&self, pos: LatLon) -> Option<Hit>;
}
```

### kante-rt

```rust
pub struct RtJourney {
    /// Journey reference as delivered (Swiss journey id, `ch:1:sjyid:…`, where available).
    pub journey_ref: String,
    /// Operating day, YYYY-MM-DD.
    pub operating_day: String,
    pub line_ref: String, pub operator_ref: String, pub line_name: String, pub destination: String,
    pub cancelled: bool, pub extra: bool, pub monitored: bool,
    pub calls: Vec<RtCall>,
}
pub struct RtCall {
    /// Stop reference as delivered (SLOID of a boarding point or stop, or a number).
    pub stop_ref: String,
    pub order: u16,
    /// Unix seconds.
    pub aimed_arr: Option<i64>, pub expected_arr: Option<i64>, pub actual_arr: Option<i64>,
    pub aimed_dep: Option<i64>, pub expected_dep: Option<i64>, pub actual_dep: Option<i64>,
    pub planned_platform: String, pub platform: String,
    pub cancelled: bool, pub extra_call: bool,
}
pub struct FeedMeta { pub timestamp: i64, pub journeys: usize, pub source: &'static str, pub feed_version: String }

pub fn parse_siri_et<R: std::io::BufRead>(r: R, sink: impl FnMut(RtJourney)) -> anyhow::Result<FeedMeta>;
pub fn parse_gtfs_rt(bytes: &[u8], sink: impl FnMut(RtJourney)) -> anyhow::Result<FeedMeta>;
/// Blocking fetch with gzip; `kind` selects the endpoint.
pub fn fetch(kind: FeedKind, api_key: &str) -> anyhow::Result<Vec<u8>>;
```

## The build and its caches

`kante build` (`crates/server/src/build.rs`) runs a fixed table of steps, `STEPS` in
`engine/rust/crates/server/src/build.rs`: each names its inputs (raw files under `data/raw`, build options such as
`--walk-bbox`, and caches made by earlier steps) and its outputs. After a step runs, `built/manifest.json` records
for each output its schema, a new id for that write, the file as written (size and modification time), and the
ids of the inputs it was built from. One rule, `Manifest::check`, decides freshness both for the build and for the
server at start-up:

- an output with no entry, another schema, or a file other than the one recorded (written by a dev tool such as
  `link-run` or `search-cli`, or changed since) is stale;
- an output built from a cache that has since been built again (a new id), or that is itself not usable, is stale:
  a new timetable makes `links.bin`, `shapes.bin` and `search.bin` stale, a new walk graph `doors.bin`,
  `slopes.bin` and `links.bin`;
- the build also compares the raw inputs (by size and time) and options; the server does not, as `raw/` may change
  under a running release.

The build runs the steps that are stale (or named in `--only`, or all with `--force`). The server reads only the
caches the manifest says are usable, and says which it ignores and why ("run `kante build`"); it does not
deserialise a cache to decide. The exception is the two roots, `timetable.bin` and the walk graph: they are built from raw
inputs only, so the server loads them even without a usable entry (saying so for `timetable.bin` and
`walkgraph.bin`; a dev tool's `walkgraph-bern.bin`, used when there is no `walkgraph.bin`, never has one), but then
uses nothing built from them. The check is made before the files are opened, so a server
should not start on a `data/built` that a build is rewriting at the time (deploys build into a new release folder). The one soft dependency is `links.bin` on `slopes.bin`: links timed with other
slopes are still used, with a warning, until the build makes them again. The fingerprint fields some cached types
still carry (`Doors::graph`, `LinkData::timetable`, `Shapes::timetable`, …) are no longer what decides.

## API

The API is protobuf: [`engine/proto/kante/v1/engine.proto`](../proto/kante/v1/engine.proto) is the contract (every
call, request and answer, and the conventions for times, ids and errors). The server serves it over gRPC and gRPC-Web
(`crates/server/src/grpc.rs`), with open CORS, on the same address as the app's files; the live vehicles are a
server-streaming call (`StreamVehicles`). The web app calls it through `apps/web/src/engine.ts` with code generated into
`apps/web/src/gen/`, the Python tools through `engine/tools/kante_client.py` with code generated into `engine/tools/pb/`
(`../proto/README.md` says how to regenerate both; CI fails when they are stale). `docs/LIVE-API.md` explains the live
parts of the answers.

Beside the API there are files for the engine in the browser (`crates/server/src/overlay.rs`): `/live/now`, `/live/profiles` and
`/live/occupancy/<day>` hold what is known right now, `/client/` the timetable and the map in pieces, if `kante client` wrote them.

Inside the server, `grpc.rs`, `plan.rs`, `liveapi.rs` and `live.rs` build the answers as the structs of `rt/src/lib.rs`,
and `grpc.rs` turns them into the API's messages (and its requests into what the planner takes).

A `Plan` with `choose` answers the list to show, not all that was found: `choose.rs` leaves out what another journey beats, finds the best
and the wanted one, and merges a further page into the list the app sends back (the server keeps nothing between two requests).
`outside.rs` reckons the time outside, with `shelter.json`. For less time outside `grpc.rs` runs a second search beside the first, in a slot
of its own. Rules and reasons: [docs/journeys.md](../../docs/journeys.md), [docs/less-outside.md](../../docs/less-outside.md). Without `choose` the
answer is as it was.

Most of a plan's time is the walk search for the stops near each end (`App::reach`, up to 200 ms around a big station;
the journey search itself takes some 30 ms). The searches of the two ends run at the same time, and the server keeps
the last 128 answers (`ReachCache`, by place and walker, each with the ways closed at the time asked:
`WalkRouter::closed_ways`), so the next page of journeys, a trip asked again or another trip to the same station skips
them. Asked at another time, a kept answer still holds when the ways with opening hours its search can meet are open
and closed as they were. Those ways (`WalkRouter::hours_within`, a search of its own a fifth as long, run beside the
first search of each place and walker) are few, while the ways closed in the whole country change all day. At start
the server searches ahead the stop searches of the 40 busiest stations for the app's default walker, to and from each,
within the longest walk and twice as far, and from each station's point as the search gives it (the app starts a
journey from a point: a station picked as the start is asked from there, not as the station) (`main.rs`: some 6 s in
a thread of its own, each search in one of the plans' slots, about 3 MB, kept apart so they stay; searched again every
10 minutes when the ways with opening hours they can meet have opened or closed). `KANTE_WARM_STATIONS` sets how many
stations (0: none; at most 500). The plans' slots are one per core; `KANTE_PLAN_SLOTS` sets fewer, for a small memory
limit (`FOOTPRINT.md`). A start from anywhere else (where GPS has you, a point near a station) is searched
when it is asked. Every answer says how long the server took for it, from the request to the answer ready to send
(`Server-Timing: engine;dur=…`, ms; `Timing-Allow-Origin: *`), so a client can tell it from the network's time.
`tools/perf/kante.mts latency` times each call the app makes, with the server's time beside it,
`tools/perf/kante.mts plans` plans ten trips across the country the app's way and keeps every answer, to compare two
builds byte for byte, and `tools/perf/kante.mts first-ask` times the first plan from each of 20 big stations' points
and from points near them.

Calls: `GetMeta`, `Search`, `Reverse`, `Plan`, `PlanWalk`, `Reach` (the stops walked to from a place, for comparing
engine builds: `engine/tools/compare`), `Departures`, `GetTrip`, `Refresh`, `GetFormation`, `Vehicles`, `StreamVehicles`, `Due`,
`Identify`, `Match`, `SaveShare` and `GetShare`. Shared journeys (`engine/rust/crates/server/src/main.rs`) are kept in
`<data>/shares`; `GET /s/{id}` is the short link's page, which leads to the app (`--share-app`) at `#s={id}`.
The server also serves the built app (`--app`, default `app/dist`).

## Product rules that cut across crates

1. **A boarding instruction has three separate facts**: the sign text (may be
   empty), the registry boarding point (SLOID → coordinate), and how precisely
   we know the place. Never invent a label; never derive ids by string surgery.
2. **Walking speed is a query parameter.** Nothing speed-dependent is baked
   into caches; footpaths store `var_m`/`fix_s`.
3. **Accessibility is a routing profile, not a filter on results**: step-free
   walks use the step-free footpaths and step-free access/egress searches.
4. **Vehicle positions are estimates** interpolated from (live) stop times.
   The API labels them `OBSERVED` / `PREDICTED` / `TIMETABLE` (`LiveState`).
5. **Live data overrides the plan** for times, cancellations and boarding
   points, and the answer says so.
