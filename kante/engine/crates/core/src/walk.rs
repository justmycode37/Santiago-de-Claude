//! Pedestrian network model (built from OpenStreetMap), walking profiles and
//! the precomputed stop-to-stop footpaths.
//!
//! # Walking time model (shared contract)
//!
//! Every walk is summarised by two numbers so that one precomputed path serves
//! any walking speed:
//!
//! ```text
//! time_s = var_m / speed_mps + fix_s
//! ```
//!
//! - `var_m`: metres that scale with the walker's speed. Flat ground counts
//!   1:1, stairs count [`STAIRS_FACTOR`] × their horizontal length.
//! - `fix_s`: seconds that do not depend on the walker: lift rides
//!   ([`LIFT_S`] each), escalators (length / [`ESCALATOR_MPS`]), expected waits
//!   at crossings ([`CROSSING_SIGNAL_S`], [`CROSSING_MARKED_S`],
//!   [`CROSSING_UNMARKED_S`]).
//!
//! Hills add to `var_m`: the extra metres their slopes cost ([`crate::slope`]), which depend on the
//! direction walked, so a footpath up a hill takes longer than the same one down.

use crate::flat::{Arr, Strs};
use crate::geo::LatLon;
use crate::timetable::{StopIdx, StrIdx};
use serde::{Deserialize, Serialize};

pub const WALKGRAPH_SCHEMA: &str = "walkgraph-v3";
/// Schema tag of `links.bin`; bump on any change in its layout or in what the linking writes into it (a quay's side
/// of the street, its links): `kante build` reruns a step only when an output's tag or an input changed, not its code.
pub const LINKS_SCHEMA: &str = "links-v8";
pub const EXTRACT_SCHEMA: &str = "osm-extract-v2";

pub const STAIRS_FACTOR: f32 = 2.2;
pub const LIFT_S: f32 = 50.0;
pub const ESCALATOR_MPS: f32 = 0.55;
pub const CROSSING_SIGNAL_S: f32 = 18.0;
pub const CROSSING_MARKED_S: f32 = 3.0;
pub const CROSSING_UNMARKED_S: f32 = 6.0;
/// Reference speed used when a cost must be compared without a user profile.
pub const DEFAULT_SPEED_MPS: f32 = 1.3;

#[inline]
pub fn walk_secs(var_m: f32, fix_s: f32, speed_mps: f32) -> f32 {
    var_m / speed_mps + fix_s
}

/// Levels are stored ×2 so half levels (mezzanines, "0.5") fit in an integer:
/// OSM `level=-1` → -2, `level=0` → 0, `level=1.5` → 3.
pub type Level2 = i8;
pub const LEVEL_NONE: Level2 = i8::MIN;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum EdgeKind {
    /// Dedicated footway or path not tagged as anything more specific.
    Footway = 0,
    /// Footway mapped as a sidewalk (`footway=sidewalk`).
    Sidewalk = 1,
    /// Street crossing (`footway=crossing` / `highway=crossing` way).
    Crossing = 2,
    /// Unpaved path / track / hiking trail.
    Path = 3,
    /// Pedestrian street or square edge (`highway=pedestrian`), including
    /// synthetic edges across an open square (see `EF_AREA`).
    Pedestrian = 4,
    Steps = 5,
    /// Escalator or moving walkway (`conveying=*`).
    Escalator = 6,
    /// Lift: an edge through an elevator node or across an elevator area.
    Lift = 7,
    /// Indoor corridor (`highway=corridor`, `indoor=corridor`).
    Corridor = 8,
    /// Public-transport platform (way or area edge).
    Platform = 9,
    /// Low-traffic road shared with cars: residential, living street, service,
    /// unclassified, track, cycleway open to pedestrians.
    Road = 10,
    /// Tertiary or bigger road walked along the carriageway because no
    /// separate sidewalk way is mapped.
    RoadBusy = 11,
}

// Edge flag bits (`WalkEdge::flags`).
pub const EF_INDOOR: u16 = 1 << 0;
pub const EF_TUNNEL: u16 = 1 << 1;
pub const EF_BRIDGE: u16 = 1 << 2;
pub const EF_COVERED: u16 = 1 << 3;
/// `wheelchair=no` on the way.
pub const EF_WHEELCHAIR_NO: u16 = 1 << 4;
/// `wheelchair=yes|designated`.
pub const EF_WHEELCHAIR_YES: u16 = 1 << 5;
/// Usable only from node `a` to node `b` (escalator direction).
pub const EF_ONEWAY_AB: u16 = 1 << 6;
/// Usable only from node `b` to node `a`.
pub const EF_ONEWAY_BA: u16 = 1 << 7;
/// Steps with a usable ramp (`ramp=yes`, `ramp:wheelchair=yes`).
pub const EF_RAMP: u16 = 1 << 8;
/// Crossing with traffic signals.
pub const EF_SIGNALS: u16 = 1 << 9;
/// Marked crossing (zebra) without signals.
pub const EF_MARKED: u16 = 1 << 10;
/// Synthetic straight edge across a pedestrian area / platform polygon.
pub const EF_AREA: u16 = 1 << 11;
/// Rough or unpaved surface (gravel, ground, cobblestone …).
pub const EF_ROUGH: u16 = 1 << 12;
/// For Steps/Escalator: node `b` is the upper end. If neither `EF_UP_AB` nor
/// `EF_UP_BA` is set the direction is unknown.
pub const EF_UP_AB: u16 = 1 << 13;
pub const EF_UP_BA: u16 = 1 << 14;
/// Road with a sidewalk tagged on the road itself (`sidewalk=both|left|right`).
pub const EF_HAS_SIDEWALK: u16 = 1 << 15;

// Node flag bits (`WalkGraph::node_flags`).
pub const NF_ELEVATOR: u8 = 1 << 0;
pub const NF_ENTRANCE: u8 = 1 << 1;
/// A barrier a wheelchair cannot pass (`barrier=stile|turnstile|kissing_gate|…`,
/// `kerb=raised`).
pub const NF_NO_WHEELCHAIR: u8 = 1 << 2;
/// `highway=crossing` node with `crossing=traffic_signals`.
pub const NF_CROSSING_SIGNALS: u8 = 1 << 3;
/// Any other `highway=crossing` node.
pub const NF_CROSSING: u8 = 1 << 4;
/// Door (`door=*` or `entrance=*` on a building outline).
pub const NF_DOOR: u8 = 1 << 5;

/// Sentinel in [`WalkEdge::len_dm`] meaning the edge is at least 6,553.5 m long
/// and its exact decimetre length is stored in [`WalkGraph::long_edge_len_dm`].
pub const EDGE_LEN_OVERFLOW: u16 = u16::MAX;

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct WalkEdge {
    pub a: u32,
    pub b: u32,
    /// Start index in `WalkGraph::geom`, ordered a → b; end is the next edge's
    /// `geom_off` (or `WalkGraph::geom.len()` for the last edge).
    pub geom_off: u32,
    /// Index into `WalkGraph::names`; 0 = unnamed.
    pub name: u32,
    pub flags: u16,
    /// Horizontal length in decimetres, or [`EDGE_LEN_OVERFLOW`] when the exact
    /// length lives in [`WalkGraph::long_edge_len_dm`].
    pub len_dm: u16,
    pub kind: EdgeKind,
    /// Level ×2 at node `a` / node `b` (they differ on stairs, ramps, lifts);
    /// `LEVEL_NONE` when OSM gives no level (ordinary outdoor ways).
    pub level_a: Level2,
    pub level_b: Level2,
    /// Number of steps for `Steps` (from `step_count`, else estimated), else 0.
    pub steps: u8,
}

impl WalkEdge {
    /// Packs a decimetre length into `u16`, returning `Some(dm)` when it overflows
    /// into [`WalkGraph::long_edge_len_dm`].
    #[inline]
    pub const fn pack_len_dm(dm: u32) -> (u16, Option<u32>) {
        if dm < EDGE_LEN_OVERFLOW as u32 {
            (dm as u16, None)
        } else {
            (EDGE_LEN_OVERFLOW, Some(dm))
        }
    }
    #[inline]
    pub fn len_m(&self) -> f32 {
        self.len_dm as f32 * 0.1
    }
    #[inline]
    pub fn other(&self, node: u32) -> u32 {
        if node == self.a {
            self.b
        } else {
            self.a
        }
    }
}

/// Lazy CSR adjacency built on demand only when [`WalkGraph::incident`] is called on a graph loaded without
/// `adj` (e.g. `kante build --only elevation`). Never populated in `kante serve`, where `WalkRouter` uses `Net::out`.
#[doc(hidden)]
#[derive(Default)]
pub struct LazyAdj(std::sync::OnceLock<(Vec<u32>, Vec<u32>)>);

impl Clone for LazyAdj {
    fn clone(&self) -> Self {
        LazyAdj::default()
    }
}

impl std::fmt::Debug for LazyAdj {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("LazyAdj(..)")
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct WalkGraph {
    /// Junction nodes (way ends, intersections, tagged nodes).
    pub nodes: Arr<LatLon>,
    pub node_flags: Arr<u8>,
    /// Optional CSR adjacency populated only in tests or build-time helpers; omitted from `walkgraph.bin`
    /// (`WalkRouter` uses `Net::out` at runtime and [`WalkGraph::incident`] builds a lazy fallback if needed).
    #[serde(skip)]
    pub adj_off: Arr<u32>,
    #[serde(skip)]
    pub adj: Arr<u32>,
    pub edges: Arr<WalkEdge>,
    /// Exact `[edge_idx, len_dm]` sorted ascending by `edge_idx` for edges with
    /// `len_dm == EDGE_LEN_OVERFLOW` (>= 6,553.5 m). Empty or tiny on real networks.
    pub long_edge_len_dm: Arr<[u32; 2]>,
    /// Dense way index per edge (`0` for synthetic edges; `1..` indexes [`WalkGraph::way_ids`]).
    /// Runtime callers only test equality `!= 0 && ==`, so `way_ids` stays unfaulted at serve time.
    pub edge_way: Arr<u32>,
    /// Unique OSM way IDs sorted ascending, with `way_ids[0] == 0` for synthetic edges.
    pub way_ids: Arr<i64>,
    pub geom: Arr<LatLon>,
    /// `names[0]` is the empty string.
    pub names: Strs,
    /// Sparse per-edge slopes, or empty when no terrain model is loaded (every edge flat). Not part of
    /// `walkgraph.bin`: `kante build` writes them to `slopes.bin` ([`crate::Slopes`]) and the server
    /// puts them here before it builds the router.
    #[serde(skip)]
    pub slopes: crate::slope::Slopes,
    /// What OpenStreetMap says about the edges and nodes beyond their kind and flags (sidewalks drawn apart, the
    /// size of a road, car-only service roads, opening hours, `crossing=no`), for route choice only. Not part of
    /// `walkgraph.bin`: `kante build` writes it to `walkattr.bin` ([`WalkAttrs`]); empty when there is none (every
    /// edge as before these were read).
    #[serde(skip)]
    pub attrs: WalkAttrs,
    #[doc(hidden)]
    #[serde(skip)]
    pub lazy_adj: LazyAdj,
}

impl WalkGraph {
    #[inline]
    pub fn edge_geom(&self, e: u32) -> &[LatLon] {
        let i = e as usize;
        let lo = self.edges[i].geom_off as usize;
        let hi = self.edges.get(i + 1).map_or(self.geom.len(), |n| n.geom_off as usize);
        &self.geom[lo..hi]
    }
    /// Exact horizontal length of edge `e` in decimetres (resolving overflow edges >= 6.55 km).
    #[inline]
    pub fn edge_len_dm(&self, e: u32) -> u32 {
        let d = self.edges[e as usize].len_dm;
        if d != EDGE_LEN_OVERFLOW {
            d as u32
        } else {
            self.long_edge_len_dm_slow(e)
        }
    }
    #[cold]
    #[inline(never)]
    fn long_edge_len_dm_slow(&self, e: u32) -> u32 {
        match self.long_edge_len_dm.binary_search_by_key(&e, |x| x[0]) {
            Ok(i) => self.long_edge_len_dm[i][1],
            Err(_) => EDGE_LEN_OVERFLOW as u32,
        }
    }
    /// Exact horizontal length of edge `e` in metres.
    #[inline]
    pub fn edge_len_m(&self, e: u32) -> f32 {
        self.edge_len_dm(e) as f32 * 0.1
    }
    #[inline]
    pub fn incident(&self, n: u32) -> &[u32] {
        if self.adj_off.len() == self.nodes.len() + 1 {
            return &self.adj[self.adj_off[n as usize] as usize..self.adj_off[n as usize + 1] as usize];
        }
        let (off, adj) = self.lazy_adj.0.get_or_init(|| {
            let nn = self.nodes.len();
            let mut off = vec![0u32; nn + 1];
            for ed in self.edges.iter() {
                off[ed.a as usize + 1] += 1;
                off[ed.b as usize + 1] += 1;
            }
            for i in 1..=nn {
                off[i] += off[i - 1];
            }
            let mut adj = vec![0u32; off[nn] as usize];
            let mut cur = off.clone();
            for (e, ed) in self.edges.iter().enumerate() {
                adj[cur[ed.a as usize] as usize] = e as u32;
                cur[ed.a as usize] += 1;
                adj[cur[ed.b as usize] as usize] = e as u32;
                cur[ed.b as usize] += 1;
            }
            (off, adj)
        });
        &adj[off[n as usize] as usize..off[n as usize + 1] as usize]
    }
    /// Original 64-bit OSM way ID of edge `e` (`0` for synthetic edges).
    #[inline]
    pub fn osm_way(&self, e: u32) -> i64 {
        let w = self.edge_way.get(e as usize).copied().unwrap_or(0) as usize;
        if w == 0 {
            0
        } else if w < self.way_ids.len() {
            self.way_ids[w]
        } else {
            w as i64
        }
    }
    #[inline]
    pub fn edge_name(&self, e: u32) -> &str {
        &self.names[self.edges[e as usize].name as usize]
    }
}

// ---------------------------------------------------------------- attributes (walkattr.bin)

pub const WALKATTR_SCHEMA: &str = "walkattr-v3";

/// [`WalkAttrs::edge`]: the size of the road a carriageway edge (`Road`, `RoadBusy`) belongs to.
pub const EA_ROAD: u8 = 0x07;
/// Not a road for cars (footways, paths, platforms … and cycleways, tracks).
pub const RC_NONE: u8 = 0;
/// residential, unclassified, living_street, road.
pub const RC_MINOR: u8 = 1;
pub const RC_SERVICE: u8 = 2;
pub const RC_TERTIARY: u8 = 3;
pub const RC_SECONDARY: u8 = 4;
pub const RC_PRIMARY: u8 = 5;
pub const RC_TRUNK: u8 = 6;
/// The road's sidewalks are drawn as ways of their own (`sidewalk[:both|:left|:right]=separate` with none tagged on
/// the road itself, or `foot=use_sidepath`): walking on the carriageway is a last resort.
pub const EA_SIDEWALK_SEPARATE: u8 = 1 << 3;
/// A space for cars: `service=parking_aisle|driveway|drive-through`, or a service road whose access is limited
/// (`destination`, `customers`, `delivery`, …).
pub const EA_CAR_ONLY: u8 = 1 << 4;
/// A way for walking away from traffic: a pedestrian street or square, a footway or path that is not a sidewalk,
/// or any footway or path in a park.
pub const EA_FAVOURED: u8 = 1 << 5;
/// Has opening hours or a closing condition ([`WalkAttrs::edge_hours`]).
pub const EA_HOURS: u8 = 1 << 6;

/// [`WalkAttrs::node`]: `crossing=no`: walkers may not cross the road here.
pub const NA_CROSSING_NO: u8 = 1 << 0;

/// [`WalkAttrs::kerb`]: a sidewalk on the left of the edge, looking from node `a` to node `b` (the way's own
/// direction: edges keep it).
pub const KB_LEFT: u8 = 1 << 0;
/// A sidewalk on the right of the edge, looking from `a` to `b`.
pub const KB_RIGHT: u8 = 1 << 1;
/// The road says where its sidewalks are (`sidewalk*=*`, `no` included): without it, [`KB_LEFT`] and [`KB_RIGHT`]
/// are unknown, not absent.
pub const KB_TAGGED: u8 = 1 << 2;
/// A roundabout, or a one-way main road (likely one half of a divided road): which edge is the outer one cannot be
/// told from the way alone, so without [`KB_TAGGED`] a walk along it stays on its line.
pub const KB_NO_GUESS: u8 = 1 << 3;
/// The carriageway's width in metres (`width`, else `lanes`), 0 when the road does not say.
pub const KB_WIDTH_SHIFT: u8 = 4;
pub const KB_WIDTH: u8 = 0x0f << KB_WIDTH_SHIFT;

/// Per edge and per node of a [`WalkGraph`], what route choice reads beyond kinds and flags. Built by `kante-osm`
/// with the graph (see its crate docs); [`WalkAttrs::fits`] says whether it belongs to a graph.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct WalkAttrs {
    /// [`graph_fingerprint`] of the graph it was made for.
    pub graph: u64,
    /// `EA_*`, one per edge.
    pub edge: Arr<u8>,
    /// `NA_*`, one per node.
    pub node: Arr<u8>,
    /// The hours read: `oh:<opening_hours>` (open while it holds) or `no:<condition>` (closed while it holds),
    /// stored in place with zero heap allocation at serve time.
    pub hours: Strs,
    /// `[edge, index into hours]`, ascending by edge, for the edges with `EA_HOURS`.
    pub edge_hours: Arr<[u32; 2]>,
    /// `KB_*`, one per edge: where a carriageway's sidewalks are and how wide it is, for drawing a walk along the
    /// road at its edge rather than down its middle. Not read by route choice.
    pub kerb: Arr<u8>,
}

impl WalkAttrs {
    pub fn fits(&self, g: &WalkGraph) -> bool {
        self.edge.len() == g.edges.len() && self.node.len() == g.nodes.len() && (self.kerb.is_empty() || self.kerb.len() == g.edges.len())
    }
    #[inline]
    pub fn kerb(&self, e: u32) -> u8 {
        self.kerb.get(e as usize).copied().unwrap_or(0)
    }
    #[inline]
    pub fn edge(&self, e: u32) -> u8 {
        self.edge.get(e as usize).copied().unwrap_or(0)
    }
    #[inline]
    pub fn node(&self, n: u32) -> u8 {
        self.node.get(n as usize).copied().unwrap_or(0)
    }
    /// The road size of a carriageway edge ([`RC_NONE`] … [`RC_TRUNK`]).
    #[inline]
    pub fn road(&self, e: u32) -> u8 {
        self.edge(e) & EA_ROAD
    }
    /// The hours of an edge, parsed: `None` when it has none or they cannot be read (open).
    pub fn hours_of(&self, e: u32) -> Option<crate::Hours> {
        let i = self.edge_hours.binary_search_by_key(&e, |x| x[0]).ok()?;
        parse_hours_entry(&self.hours[self.edge_hours[i][1] as usize])
    }
}

/// An entry of [`WalkAttrs::hours`], parsed.
pub fn parse_hours_entry(s: &str) -> Option<crate::Hours> {
    if let Some(v) = s.strip_prefix("oh:") {
        crate::parse_opening_hours(v)
    } else if let Some(v) = s.strip_prefix("no:") {
        crate::parse_closing_condition(v)
    } else {
        None
    }
}

/// Changes whenever the attributes do. Not used yet: the cue for the links (built with the attributes) to know
/// theirs, as they know the graph's, the timetable's and the slopes' (`LinkData`); today the attributes are only
/// built in the step that also rebuilds the links.
pub fn attrs_fingerprint(a: &WalkAttrs) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325 ^ a.graph;
    let mut mix = |v: u64| {
        h = (h ^ v).wrapping_mul(0x0000_0100_0000_01b3);
    };
    mix(a.edge.len() as u64);
    for c in a.edge.chunks(8).chain(a.node.chunks(8)).chain(a.kerb.chunks(8)) {
        mix(c.iter().fold(0u64, |x, &b| x << 8 | b as u64));
    }
    for &[e, i] in a.edge_hours.iter() {
        mix((e as u64) << 32 | i as u64);
    }
    for s in a.hours.iter() {
        for c in s.as_bytes().chunks(8) {
            mix(c.iter().fold(0u64, |x, &b| x << 8 | b as u64));
        }
    }
    h
}

/// What kind of OSM object a [`OsmPlatform`] came from.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum PlatformKind {
    /// `public_transport=platform` / `railway=platform` / `highway=platform`
    /// mapped as a way or area: passengers stand on it.
    PlatformWay = 0,
    /// Platform mapped as a single node (typical bus stop pole), incl. `highway=bus_stop`.
    PlatformNode = 1,
    /// `public_transport=stop_position`: where the vehicle stops, on the road or track.
    StopPosition = 2,
}

/// A public-transport platform or stop object from OSM, used to attach
/// registry boarding points to the walking network on the right level.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct OsmPlatform {
    pub kind: PlatformKind,
    /// 0 = node, 1 = way, 2 = relation
    pub osm_type: u8,
    pub osm_id: i64,
    /// Centroid.
    pub pos: LatLon,
    pub level: Level2,
    /// `ref` and `local_ref` split on `;` `/` `,` and trimmed: `["7", "8"]`, `["K1"]`.
    pub refs: Vec<String>,
    pub name: String,
    /// `ref:sloid` if tagged, else empty.
    pub sloid: String,
    /// `uic_ref` (DiDok number of the stop), 0 if absent.
    pub uic_ref: u32,
    /// Mode hints from tags: bit 0 bus, 1 tram, 2 train, 3 subway/light rail, 4 ferry, 5 aerialway/funicular.
    pub modes: u8,
    /// For `PlatformWay`: indices of the walk edges that make up the platform
    /// (its outline and synthetic area edges). Empty otherwise.
    pub edges: Vec<u32>,
}

/// Reference line used to say which side of the road / track a stop is on.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum CarriagewayKind {
    Road = 0,
    TramTrack = 1,
    RailTrack = 2,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Carriageway {
    pub kind: CarriagewayKind,
    /// Polyline in `OsmExtract::carriageway_geom`.
    pub geom_off: u32,
    pub geom_len: u16,
    /// Index into `OsmExtract::carriageway_names`; 0 = unnamed.
    pub name: u32,
    /// In a tunnel, on a bridge, or on another floor (`tunnel`, `bridge`, `layer`, `level`): not on the ground.
    pub off_ground: bool,
}

/// Everything the OSM import hands to the linker besides the graph itself.
/// Saved next to the graph; not needed by the server at query time.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct OsmExtract {
    pub platforms: Vec<OsmPlatform>,
    pub carriageways: Vec<Carriageway>,
    pub carriageway_geom: Vec<LatLon>,
    pub carriageway_names: Vec<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum StairsPref {
    /// Stairs are fine.
    Ok,
    /// Prefer routes without stairs when the detour is moderate.
    Avoid,
    /// Never use stairs (ramps on stairs are fine).
    Never,
}

/// A walker. `time = var_m / speed_mps + fix_s`; the other fields decide which
/// edges are usable and how unpleasant they are for route choice.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct WalkProfile {
    pub speed_mps: f32,
    pub stairs: StairsPref,
    /// May use escalators.
    pub escalators: bool,
    /// May use lifts.
    pub lifts: bool,
    /// Wheelchair / pushchair mode: additionally refuses `wheelchair=no` ways
    /// and impassable barriers, and penalises rough surfaces (and grades over 6 %).
    pub wheelchair: bool,
    /// How much hills matter for route choice ([`crate::slope`]); the time always counts them.
    pub hills: crate::slope::HillsPref,
    /// The search runs against the direction of travel: from where the walk ends back to where it starts (an
    /// egress search, from the destination to the stops), so every arc costs what walking it the other way does
    /// (its slopes: up a hill is not down it).
    pub backwards: bool,
    /// When the walk is walked (local time), for ways with opening hours ([`WalkAttrs::edge_hours`]): one closed
    /// then is avoided. `None`: not known, every way open.
    pub at: Option<crate::WalkTime>,
}

impl WalkProfile {
    pub const fn normal(speed_mps: f32) -> Self {
        WalkProfile { speed_mps, stairs: StairsPref::Ok, escalators: true, lifts: true, wheelchair: false, hills: crate::slope::HillsPref::Normal, backwards: false, at: None }
    }
    /// Strict step-free: no stairs, no escalators, wheelchair rules.
    pub const fn step_free(speed_mps: f32) -> Self {
        WalkProfile { speed_mps, stairs: StairsPref::Never, escalators: false, lifts: true, wheelchair: true, hills: crate::slope::HillsPref::Normal, backwards: false, at: None }
    }
    pub fn is_step_free(&self) -> bool {
        self.stairs == StairsPref::Never
    }
}

/// A position on the walking network.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Snap {
    pub edge: u32,
    /// Fraction of the edge length from node `a` (0..=1).
    pub frac: f32,
    /// The snapped point on the edge.
    pub pos: LatLon,
    /// Distance from the requested point to `pos` in metres.
    pub dist_m: f32,
}

/// How a Stop was attached to an OSM object.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum LinkMatch {
    /// Not attached to the network (no walkable edge nearby).
    None = 0,
    /// OSM platform with the same `ref:sloid`.
    Sloid = 1,
    /// OSM platform of the same stop (`uic_ref` or proximity) with the same label.
    Label = 2,
    /// Nearest suitable walkable edge to the registry coordinate.
    Nearest = 3,
}

/// Where a Stop sits relative to the street: "north side of Bubenbergplatz".
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct SideInfo {
    /// Name of the road / square the reference line belongs to ("" if unnamed,
    /// or if the side would not hold for every carriageway of that name —
    /// a stop on an island in the middle of a square).
    pub street: String,
    /// The named street or square the stop is on or beside, whether or not
    /// `side` can be stated relative to it ("" if none nearby). Lets the app
    /// say "on Bubenbergplatz, south side of the road".
    pub place: String,
    /// Compass side of the reference line the stop is on, as an index into
    /// N, NE, E, SE, S, SW, W, NW; 255 = unknown.
    pub side: u8,
    /// 0 road, 1 tram track, 2 rail track (see [`CarriagewayKind`]); 255 = none found.
    pub ref_kind: u8,
    /// Distance from the stop to the reference line in metres.
    pub dist_m: f32,
    /// Bearing of the reference line (0..180) in degrees, -1 unknown.
    pub line_bearing: i16,
}

/// Attachment of one timetable Stop to the walking network (owned form, used while building links).
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct StopLink {
    pub matched: LinkMatch,
    /// Valid unless `matched == LinkMatch::None`.
    pub snap: Snap,
    pub level: Level2,
    /// OSM object the stop was matched to (0 if none) and its type (0 node, 1 way, 2 relation).
    pub osm_id: i64,
    pub osm_type: u8,
    pub side: SideInfo,
}

/// Flat read-in-place form of [`StopLink`], stored in [`LinkData::links`] with its street/place strings in
/// [`LinkData::side_strings`].
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct FlatStopLink {
    pub osm_id: i64,
    pub snap_edge: u32,
    pub snap_frac: f32,
    pub snap_pos: LatLon,
    pub snap_dist_m: f32,
    /// Index into [`LinkData::side_strings`]; 0 = empty.
    pub side_street: StrIdx,
    /// Index into [`LinkData::side_strings`]; 0 = empty.
    pub side_place: StrIdx,
    pub side_dist_m: f32,
    pub side_line_bearing: i16,
    pub matched: LinkMatch,
    pub level: Level2,
    pub osm_type: u8,
    pub side_side: u8,
    pub side_ref_kind: u8,
    /// Zero.
    pub pad: u8,
}

impl FlatStopLink {
    #[inline]
    pub fn snap(&self) -> Snap {
        Snap { edge: self.snap_edge, frac: self.snap_frac, pos: self.snap_pos, dist_m: self.snap_dist_m }
    }
}

/// One precomputed stop-to-stop footpath, packed in 8 bytes so RAPTOR's transfer
/// scan reads `to`, `var_m` and `fix_s` from a single sequential cache stream.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct FootpathEdge {
    pub to: StopIdx,
    /// Speed-dependent metres (see module docs), saturating at 65 535.
    pub var_m: u16,
    /// Speed-independent seconds.
    pub fix_s: u16,
}

/// Stop-to-stop walking connections, CSR by origin stop.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Footpaths {
    /// `edges[off[s] .. off[s+1]]` are the footpaths leaving stop `s`, sorted by `to`.
    pub off: Arr<u32>,
    pub edges: Arr<FootpathEdge>,
    /// What a router derives from these footpaths (see [`crate::DerivedSlot`]);
    /// not part of the data, and empty in a clone. It is filled by the first
    /// query that uses the set and not checked against later changes: after
    /// changing `edges` in place, replace it with `Default::default()`.
    #[doc(hidden)]
    #[serde(skip)]
    pub derived: crate::live::DerivedSlot,
}

impl Footpaths {
    /// Slice of footpaths leaving stop `s`, sorted ascending by `to`.
    #[inline]
    pub fn row(&self, s: StopIdx) -> &[FootpathEdge] {
        let (lo, hi) = (self.off[s as usize] as usize, self.off[s as usize + 1] as usize);
        &self.edges[lo..hi]
    }
    #[inline]
    pub fn from(&self, s: StopIdx) -> impl Iterator<Item = (StopIdx, u16, u16)> + '_ {
        self.row(s).iter().map(|e| (e.to, e.var_m, e.fix_s))
    }
    #[inline]
    pub fn get(&self, from: StopIdx, to: StopIdx) -> Option<(u16, u16)> {
        let row = self.row(from);
        let idx = row.binary_search_by_key(&to, |e| e.to).ok()?;
        let e = row[idx];
        Some((e.var_m, e.fix_s))
    }
    pub fn len(&self) -> usize {
        self.edges.len()
    }
    pub fn is_empty(&self) -> bool {
        self.edges.is_empty()
    }
    /// Merge the normal and step-free footpaths into the "fewer stairs" set: take
    /// the step-free walk wherever it costs at most ~35 % + 40 s more.
    /// Both input rows are sorted by target stop, so each stop merges in linear O(deg) time.
    pub fn merge_few(normal: &Footpaths, step_free: &Footpaths) -> Footpaths {
        let n = normal.off.len().saturating_sub(1);
        let sf_n = step_free.off.len().saturating_sub(1);
        let mut off = Vec::with_capacity(n + 1);
        let mut edges = Vec::with_capacity(normal.edges.len());
        let t = |v: u16, f: u16| walk_secs(v as f32, f as f32, DEFAULT_SPEED_MPS);
        for s in 0..n {
            off.push(edges.len() as u32);
            let nr = normal.row(s as StopIdx);
            let sr = if s < sf_n { step_free.row(s as StopIdx) } else { &[] };
            let mut j = 0usize;
            for &ne in nr {
                let mut chosen = ne;
                while j < sr.len() && sr[j].to < ne.to {
                    j += 1;
                }
                if j < sr.len() && sr[j].to == ne.to {
                    let se = sr[j];
                    if t(se.var_m, se.fix_s) <= t(chosen.var_m, chosen.fix_s) * 1.35 + 40.0 {
                        chosen = se;
                    }
                    j += 1;
                }
                edges.push(chosen);
            }
        }
        off.push(edges.len() as u32);
        Footpaths { off: off.into(), edges: edges.into(), derived: Default::default() }
    }
}

/// Output of the linker: one [`FlatStopLink`] per timetable Stop plus the
/// precomputed footpaths for the normal, step-free and fewer-stairs profiles.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct LinkData {
    pub links: Arr<FlatStopLink>,
    /// Deduplicated street and place names for [`FlatStopLink`]; index 0 is `""`.
    pub side_strings: Strs,
    /// Shortest walks for an unrestricted walker.
    pub normal: Footpaths,
    /// Shortest walks without stairs or escalators (wheelchair rules).
    pub step_free: Footpaths,
    /// Precomputed "fewer stairs" footpaths ([`Footpaths::merge_few`]).
    pub few: Footpaths,
    /// What the links were made from: [`graph_fingerprint`] of the walk graph and
    /// [`crate::Timetable::stops_fingerprint`] of the timetable (stops are linked by index, edges by number).
    pub graph: u64,
    pub timetable: u64,
    /// [`crate::slopes_fingerprint`] of the slopes the footpaths were timed with (0: none, all flat).
    pub slopes: u64,
    /// Bounding box of the walk graph nodes (sampled every 64th node, as `GetMeta.walk_bbox`), precomputed at build.
    pub walk_bbox: crate::geo::BBox,
}

impl Default for LinkData {
    fn default() -> Self {
        LinkData {
            links: Arr::default(),
            side_strings: Strs::default(),
            normal: Footpaths::default(),
            step_free: Footpaths::default(),
            few: Footpaths::default(),
            graph: 0,
            timetable: 0,
            slopes: 0,
            walk_bbox: crate::geo::BBox::empty(),
        }
    }
}

impl LinkData {
    /// Packs owned [`StopLink`]s into flat mapped arrays with deduplicated side strings.
    pub fn pack_links(links: &[StopLink]) -> (Arr<FlatStopLink>, Strs) {
        let mut strings = Strs::new();
        strings.push("");
        let mut seen: rustc_hash::FxHashMap<String, StrIdx> = rustc_hash::FxHashMap::default();
        let mut intern = |s: &str| -> StrIdx {
            if s.is_empty() {
                return 0;
            }
            if let Some(&i) = seen.get(s) {
                return i;
            }
            let i = strings.len() as StrIdx;
            strings.push(s);
            seen.insert(s.to_string(), i);
            i
        };
        let mut out = Vec::with_capacity(links.len());
        for l in links {
            out.push(FlatStopLink {
                osm_id: l.osm_id,
                snap_edge: l.snap.edge,
                snap_frac: l.snap.frac,
                snap_pos: l.snap.pos,
                snap_dist_m: l.snap.dist_m,
                side_street: intern(&l.side.street),
                side_place: intern(&l.side.place),
                side_dist_m: l.side.dist_m,
                side_line_bearing: l.side.line_bearing,
                matched: l.matched,
                level: l.level,
                osm_type: l.osm_type,
                side_side: l.side.side,
                side_ref_kind: l.side.ref_kind,
                pad: 0,
            });
        }
        (out.into(), strings)
    }

    #[inline]
    pub fn side_street(&self, l: &FlatStopLink) -> &str {
        self.side_strings.get(l.side_street as usize).unwrap_or("")
    }

    #[inline]
    pub fn side_place(&self, l: &FlatStopLink) -> &str {
        self.side_strings.get(l.side_place as usize).unwrap_or("")
    }

    /// Reconstructs an owned [`StopLink`] for stop `s` (for inspection tools and tests).
    pub fn stop_link(&self, s: StopIdx) -> StopLink {
        let l = &self.links[s as usize];
        StopLink {
            matched: l.matched,
            snap: l.snap(),
            level: l.level,
            osm_id: l.osm_id,
            osm_type: l.osm_type,
            side: SideInfo {
                street: self.side_street(l).to_string(),
                place: self.side_place(l).to_string(),
                side: l.side_side,
                ref_kind: l.side_ref_kind,
                dist_m: l.side_dist_m,
                line_bearing: l.side_line_bearing,
            },
        }
    }
}

// ---------------------------------------------------------------- doors

pub const DOORS_SCHEMA: &str = "doors-v9";

/// What kind of way into a building a [`Door`] is: OSM `entrance=*` (or a bare
/// `door=*`), or a point of the official building address register.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum DoorKind {
    Main = 0,
    /// `entrance=yes`, a bare `door=*`, or an entrance value not listed here.
    Yes = 1,
    Shop = 2,
    Home = 3,
    Staircase = 4,
    Service = 5,
    Exit = 6,
    Emergency = 7,
    Garage = 8,
    /// `access=private|no` on an entrance that is not the main one.
    Private = 9,
    /// No door is mapped for the building: a point of the official building
    /// address register, put on the stretch of outline facing the open.
    Address = 10,
}

impl DoorKind {
    #[inline]
    pub const fn from_u8(v: u8) -> Self {
        match v {
            0 => DoorKind::Main,
            1 => DoorKind::Yes,
            2 => DoorKind::Shop,
            3 => DoorKind::Home,
            4 => DoorKind::Staircase,
            5 => DoorKind::Service,
            6 => DoorKind::Exit,
            7 => DoorKind::Emergency,
            8 => DoorKind::Garage,
            9 => DoorKind::Private,
            _ => DoorKind::Address,
        }
    }
    /// How much worse than the best door this kind is, in metres of walking
    /// (route choice only): back doors, garages and emergency exits only when
    /// there is nothing else; a register point when no mapped door is near.
    pub fn penalty_m(self) -> f32 {
        match self {
            DoorKind::Main | DoorKind::Yes | DoorKind::Shop | DoorKind::Home => 0.0,
            DoorKind::Staircase => 2.0,
            DoorKind::Address => 10.0,
            DoorKind::Service => 40.0,
            DoorKind::Exit => 60.0,
            DoorKind::Garage => 120.0,
            DoorKind::Emergency | DoorKind::Private => 200.0,
        }
    }
    /// OSM-style word for the API (`entrance=*`), `addr` for a register point.
    pub fn as_str(self) -> &'static str {
        match self {
            DoorKind::Main => "main",
            DoorKind::Yes => "yes",
            DoorKind::Shop => "shop",
            DoorKind::Home => "home",
            DoorKind::Staircase => "staircase",
            DoorKind::Service => "service",
            DoorKind::Exit => "exit",
            DoorKind::Emergency => "emergency",
            DoorKind::Garage => "garage",
            DoorKind::Private => "private",
            DoorKind::Address => "addr",
        }
    }
}

/// `Door::wheelchair`: OSM `wheelchair=*` on the entrance.
pub const DOOR_WC_UNKNOWN: u8 = 0;
pub const DOOR_WC_YES: u8 = 1;
pub const DOOR_WC_NO: u8 = 2;
pub const DOOR_WC_LIMITED: u8 = 3;

/// A way from a door onto the walking network: the straight line from the
/// door to `edge` at `frac`, `dist_m` long. It crosses no railway track on the
/// ground; one that runs through a building is marked (`through`), one that walks over a carriageway on the ground
/// to reach another way (the sidewalk across the street) too (`crosses`, `crosses_busy`). Stored in 8 bytes.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct DoorAttach {
    pub edge: u32,
    /// Fraction of the edge × 65 535.
    pub frac_q: u16,
    /// Decimetres (at most 819.1 m); the top bit: the line runs through a building (the way round it is not mapped:
    /// a guess); the next two: it walks over a carriageway ([`DoorAttach::crosses`]), a busy one.
    pub dist_dm: u16,
}

impl DoorAttach {
    const THROUGH: u16 = 1 << 15;
    const CROSSES: u16 = 1 << 14;
    const BUSY: u16 = 1 << 13;
    const DM: u16 = (1 << 13) - 1;
    /// `crosses`: the line walks over a carriageway on the ground to reach the way (`Some(true)`: a busy one).
    pub fn new(edge: u32, frac: f32, dist_m: f32, through: bool, crosses: Option<bool>) -> Self {
        let dm = (dist_m * 10.0).round().min(Self::DM as f32) as u16;
        let bits = if through { Self::THROUGH } else { 0 }
            | match crosses {
                Some(true) => Self::CROSSES | Self::BUSY,
                Some(false) => Self::CROSSES,
                None => 0,
            };
        DoorAttach { edge, frac_q: (frac.clamp(0.0, 1.0) * 65535.0).round() as u16, dist_dm: dm | bits }
    }
    /// The line runs through a building: the walk round it is not mapped.
    #[inline]
    pub fn through(&self) -> bool {
        self.dist_dm & Self::THROUGH != 0
    }
    /// The line walks over a carriageway on the ground to reach its way: `Some(true)` a busy one (tertiary and up, or
    /// one whose sidewalks are drawn apart).
    #[inline]
    pub fn crosses(&self) -> Option<bool> {
        (self.dist_dm & Self::CROSSES != 0).then_some(self.dist_dm & Self::BUSY != 0)
    }
    #[inline]
    pub fn frac(&self) -> f32 {
        self.frac_q as f32 / 65535.0
    }
    #[inline]
    pub fn dist_m(&self) -> f32 {
        (self.dist_dm & Self::DM) as f32 * 0.1
    }
}

/// [`Door::faces`]: not known (no address, or no named street near).
pub const DOOR_FACES_UNKNOWN: u8 = 0;
/// The nearest named street the door looks onto is its address's.
pub const DOOR_FACES_OWN: u8 = 1;
/// The nearest named street the door looks onto is another one (a side or back door of its address).
pub const DOOR_FACES_OTHER: u8 = 2;

/// Packs `(kind, wheelchair, faces)` into one byte for [`Doors::door_flags`].
#[inline]
pub const fn pack_door_flags(kind: DoorKind, wheelchair: u8, faces: u8) -> u8 {
    (kind as u8 & 0x0f) | ((wheelchair & 0x03) << 4) | ((faces & 0x03) << 6)
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct Door {
    pub pos: LatLon,
    /// Offset into [`Doors::addr`]; end is the next door's `addr_off` (or `Doors::addr.len()`).
    pub addr_off: u32,
    /// Offset into [`Doors::attach`]; end is the next door's `attach_off` (or `Doors::attach.len()`).
    /// Best first; empty when no walkable way is within reach (the door is then not used,
    /// but its building still counts as one: a walk into it is a guess).
    pub attach_off: u32,
}

/// A building of OpenStreetMap, with its doors if it has any. Its outline (an
/// outer ring of a multipolygon building is a building of its own) and its
/// courtyards, each stored open, are `Doors::ring[ring_off .. next.ring_off]`
/// as offsets from `origin` in 1e-6 degrees (about 10 cm; a building is never
/// 3 km across), the rings separated by [`RING_BREAK`].
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct DoorBuilding {
    pub origin: LatLon,
    pub ring_off: u32,
    pub door_off: u32,
}

/// Every building and its doors, for walks that start in or end at a building
/// and for telling a straight line through a building (`kante-link::doors`).
/// Built from OSM and the official building address register; see
/// `kante/docs/WALK-ENDS.md`.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Doors {
    pub buildings: Arr<DoorBuilding>,
    pub ring: Arr<[i16; 2]>,
    pub doors: Arr<Door>,
    /// Packed per-door metadata (`pack_door_flags(kind, wheelchair, faces)`), one byte per door.
    pub door_flags: Arr<u8>,
    pub attach: Arr<DoorAttach>,
    /// Interned street names referenced by varint prefix in [`Doors::addr`]; index 0 is `""`.
    pub streets: Strs,
    /// Compact per-door address bytes: empty for none, else LEB128 `street_idx` followed by
    /// the house-number suffix (or full raw address when `street_idx == 0`).
    pub addr: Arr<u8>,
    /// [`graph_fingerprint`] of the graph the attachments refer to.
    pub graph: u64,
    /// Railway tracks on the ground, segment by segment: a straight line onto the network across one is a guess.
    pub rails: Arr<[LatLon; 2]>,
}

crate::flat_struct!(WalkEdge: u32, u32, u32, u32, u16, u16, EdgeKind, Level2, Level2, u8);
crate::flat_enum!(EdgeKind: u8);
crate::flat_enum!(LinkMatch: u8);
crate::flat_struct!(FlatStopLink: i64, u32, f32, LatLon, f32, u32, u32, f32, i16, LinkMatch, Level2, u8, u8, u8, u8);
crate::flat_struct!(FootpathEdge: u32, u16, u16);
crate::flat_enum!(DoorKind: u8);
crate::flat_struct!(DoorAttach: u32, u16, u16);
crate::flat_struct!(Door: LatLon, u32, u32);
crate::flat_struct!(DoorBuilding: LatLon, u32, u32);

/// Between two rings of a building in `Doors::ring`.
pub const RING_BREAK: [i16; 2] = [i16::MIN, i16::MIN];

/// Changes whenever the graph does: nodes, edges (ends, kind, levels, flags, length) and every point of their
/// geometry. Ties caches that refer to edges by number to the graph they were made for.
pub fn graph_fingerprint(g: &WalkGraph) -> u64 {
    graph_fingerprint_with(g, &|| {})
}

/// [`graph_fingerprint`], calling `release` after each part of the graph read (to let the pages of a mapped graph
/// go: [`crate::flat::Arr::release`]).
pub fn graph_fingerprint_with(g: &WalkGraph, release: &dyn Fn()) -> u64 {
    const PART: usize = 1 << 20;
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    let mut mix = |v: u64| {
        h = (h ^ v).wrapping_mul(0x0000_0100_0000_01b3);
    };
    mix(g.nodes.len() as u64);
    mix(g.edges.len() as u64);
    for (chunk_idx, part) in g.edges.chunks(PART).enumerate() {
        let base = chunk_idx * PART;
        for (j, e) in part.iter().enumerate() {
            let ei = (base + j) as u32;
            let len_dm = g.edge_len_dm(ei);
            let geom_len = g.edge_geom(ei).len() as u64;
            mix(((e.a as u64) << 32) | e.b as u64);
            mix(((len_dm as u64) << 32) | ((e.flags as u64) << 16) | ((e.kind as u64) << 8) | e.steps as u64);
            mix(((e.level_a as u8 as u64) << 48) | ((e.level_b as u8 as u64) << 40) | (geom_len << 32) | e.geom_off as u64);
        }
        release();
    }
    for part in g.nodes.chunks(PART) {
        for n in part {
            mix(((n.lat as u32 as u64) << 32) | n.lon as u32 as u64);
        }
        release();
    }
    for part in g.geom.chunks(PART) {
        for p in part {
            mix(((p.lat as u32 as u64) << 32) | p.lon as u32 as u64);
        }
        release();
    }
    h
}

impl Doors {
    /// Raw packed ring slice and origin of building `b`, without heap allocation.
    #[inline]
    pub fn ring_slice(&self, b: u32) -> (LatLon, &[[i16; 2]]) {
        let i = b as usize;
        let r = &self.buildings[i];
        let end = self.buildings.get(i + 1).map_or(self.ring.len(), |n| n.ring_off as usize);
        (r.origin, &self.ring[r.ring_off as usize..end])
    }
    /// The rings of building `b`: its outline, then its courtyards.
    pub fn rings_of(&self, b: u32) -> Vec<Vec<LatLon>> {
        let (o, slice) = self.ring_slice(b);
        slice
            .split(|d| *d == RING_BREAK)
            .map(|ring| ring.iter().map(|d| LatLon { lat: o.lat + d[0] as i32 * 10, lon: o.lon + d[1] as i32 * 10 }).collect())
            .collect()
    }
    /// Rings as stored: offsets from `origin`, [`RING_BREAK`] between them; None if a ring is too big for them.
    pub fn pack_rings(origin: LatLon, rings: &[&[LatLon]]) -> Option<Vec<[i16; 2]>> {
        let mut out = Vec::new();
        for (i, ring) in rings.iter().enumerate() {
            if i > 0 {
                out.push(RING_BREAK);
            }
            for p in ring.iter() {
                let (dl, dn) = ((p.lat - origin.lat) as f64 / 10.0, (p.lon - origin.lon) as f64 / 10.0);
                if !(dl.abs() < 32000.0 && dn.abs() < 32000.0) {
                    return None;
                }
                out.push([dl.round() as i16, dn.round() as i16]);
            }
        }
        Some(out)
    }
    #[inline]
    pub fn doors_of(&self, b: u32) -> std::ops::Range<u32> {
        let i = b as usize;
        let start = self.buildings[i].door_off;
        let end = self.buildings.get(i + 1).map_or(self.doors.len() as u32, |n| n.door_off);
        start..end
    }
    /// Encodes one door address into `out`, interning its street prefix into `streets`.
    /// Reconstructs the exact input byte-for-byte in [`Doors::addr_of`].
    pub fn encode_addr(addr: &str, streets: &mut Strs, street_ix: &mut rustc_hash::FxHashMap<String, u32>, out: &mut Vec<u8>) {
        if addr.is_empty() {
            return;
        }
        if streets.is_empty() {
            streets.push("");
        }
        // Split `"Street Name 12, 12a"` -> `("Street Name", "12, 12a")`, or bare `"Street Name"` -> `("Street Name", "")`.
        let head_end = addr.find(", ").unwrap_or(addr.len());
        let (street, rest) = match addr[..head_end].rfind(' ') {
            Some(sp) if sp > 0 && addr[sp + 1..head_end].bytes().any(|b| b.is_ascii_digit()) => (&addr[..sp], &addr[sp + 1..]),
            _ if head_end == addr.len() => (addr, ""),
            _ => ("", addr),
        };
        let sid = if street.is_empty() {
            0u32
        } else if let Some(&id) = street_ix.get(street) {
            id
        } else {
            let id = streets.len() as u32;
            streets.push(street);
            street_ix.insert(street.to_string(), id);
            id
        };
        // LEB128 varint for street index (1–3 bytes for all of DACH).
        let mut v = sid;
        loop {
            let b = (v & 0x7f) as u8;
            v >>= 7;
            if v == 0 {
                out.push(b);
                break;
            }
            out.push(b | 0x80);
        }
        out.extend_from_slice(rest.as_bytes());
    }
    #[inline]
    pub fn addr_of(&self, d: u32) -> std::borrow::Cow<'_, str> {
        let i = d as usize;
        let lo = self.doors[i].addr_off as usize;
        let hi = self.doors.get(i + 1).map_or(self.addr.len(), |n| n.addr_off as usize);
        if lo >= hi {
            return std::borrow::Cow::Borrowed("");
        }
        let bytes = &self.addr[lo..hi];
        let (mut sid, mut shift, mut pos) = (0u32, 0u32, 0usize);
        while pos < bytes.len() {
            let b = bytes[pos];
            pos += 1;
            sid |= ((b & 0x7f) as u32) << shift;
            if b & 0x80 == 0 {
                break;
            }
            shift += 7;
        }
        let rest = std::str::from_utf8(&bytes[pos..]).unwrap_or("");
        if sid == 0 {
            std::borrow::Cow::Borrowed(rest)
        } else {
            let street = self.streets.get(sid as usize).unwrap_or("");
            if rest.is_empty() {
                std::borrow::Cow::Borrowed(street)
            } else {
                let mut s = String::with_capacity(street.len() + 1 + rest.len());
                s.push_str(street);
                s.push(' ');
                s.push_str(rest);
                std::borrow::Cow::Owned(s)
            }
        }
    }
    #[inline]
    pub fn door_kind(&self, d: u32) -> DoorKind {
        DoorKind::from_u8(self.door_flags[d as usize] & 0x0f)
    }
    #[inline]
    pub fn door_wheelchair(&self, d: u32) -> u8 {
        (self.door_flags[d as usize] >> 4) & 0x03
    }
    #[inline]
    pub fn door_faces(&self, d: u32) -> u8 {
        (self.door_flags[d as usize] >> 6) & 0x03
    }
    #[inline]
    pub fn attach_of(&self, d: u32) -> &[DoorAttach] {
        let i = d as usize;
        let lo = self.doors[i].attach_off as usize;
        let hi = self.doors.get(i + 1).map_or(self.attach.len(), |n| n.attach_off as usize);
        &self.attach[lo..hi]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compact_record_sizes_and_roundtrips() {
        assert_eq!(std::mem::size_of::<WalkEdge>(), 24);
        assert_eq!(std::mem::size_of::<Door>(), 16);
        assert_eq!(std::mem::size_of::<FootpathEdge>(), 8);

        // Door flags roundtrip across all kinds, wheelchair and faces values
        for k in 0..=10u8 {
            let kind = DoorKind::from_u8(k);
            for wc in 0..=3u8 {
                for f in 0..=2u8 {
                    let doors = Doors { door_flags: vec![pack_door_flags(kind, wc, f)].into(), ..Default::default() };
                    assert_eq!((doors.door_kind(0), doors.door_wheelchair(0), doors.door_faces(0)), (kind, wc, f));
                }
            }
        }

        // WalkGraph::edge_len_dm overflow and edge_geom slicing
        let (short_dm, short_ov) = WalkEdge::pack_len_dm(1234);
        assert_eq!((short_dm, short_ov), (1234, None));
        let (long_dm, long_ov) = WalkEdge::pack_len_dm(90_000);
        assert_eq!((long_dm, long_ov), (EDGE_LEN_OVERFLOW, Some(90_000)));
        let p = |lat| LatLon { lat, lon: 0 };
        let g = WalkGraph {
            edges: vec![
                WalkEdge { a: 0, b: 1, geom_off: 0, name: 0, flags: 0, len_dm: short_dm, kind: EdgeKind::Footway, level_a: LEVEL_NONE, level_b: LEVEL_NONE, steps: 0 },
                WalkEdge { a: 1, b: 2, geom_off: 2, name: 0, flags: 0, len_dm: long_dm, kind: EdgeKind::Path, level_a: LEVEL_NONE, level_b: LEVEL_NONE, steps: 0 },
            ].into(),
            long_edge_len_dm: vec![[1, 90_000]].into(),
            geom: vec![p(0), p(1), p(1), p(2), p(3)].into(),
            ..Default::default()
        };
        assert_eq!((g.edge_len_dm(0), g.edge_len_dm(1)), (1234, 90_000));
        assert_eq!((g.edge_geom(0).len(), g.edge_geom(1).len()), (2, 3));
    }
}
