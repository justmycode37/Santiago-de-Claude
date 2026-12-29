//! Pedestrian network, walking profiles, slopes, stop links, footpaths, and building doors.

use crate::flat::{Arr, Strs};
use crate::geo::LatLon;
use crate::timetable::{StopIdx, StrIdx};
use crate::util::{build_csr, Fnv};
use serde::{Deserialize, Serialize};

pub const WALKGRAPH_SCHEMA: &str = "walkgraph-v3";
pub const LINKS_SCHEMA: &str = "links-v8";
pub const EXTRACT_SCHEMA: &str = "osm-extract-v2";

pub const STAIRS_FACTOR: f32 = 2.2;
pub const LIFT_S: f32 = 50.0;
pub const ESCALATOR_MPS: f32 = 0.55;
pub const CROSSING_SIGNAL_S: f32 = 18.0;
pub const CROSSING_MARKED_S: f32 = 3.0;
pub const CROSSING_UNMARKED_S: f32 = 6.0;
pub const DEFAULT_SPEED_MPS: f32 = 1.3;

#[inline]
pub fn walk_secs(var_m: f32, fix_s: f32, speed_mps: f32) -> f32 {
    var_m / speed_mps + fix_s
}

/// Level × 2 (`level=-1` → -2, `level=1.5` → 3); `LEVEL_NONE` when untagged.
pub type Level2 = i8;
pub const LEVEL_NONE: Level2 = i8::MIN;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum EdgeKind {
    Footway = 0,
    Sidewalk = 1,
    Crossing = 2,
    Path = 3,
    Pedestrian = 4,
    Steps = 5,
    Escalator = 6,
    Lift = 7,
    Corridor = 8,
    Platform = 9,
    Road = 10,
    RoadBusy = 11,
}

// Edge flag bits (`WalkEdge::flags`).
pub const EF_INDOOR: u16 = 1 << 0;
pub const EF_TUNNEL: u16 = 1 << 1;
pub const EF_BRIDGE: u16 = 1 << 2;
pub const EF_COVERED: u16 = 1 << 3;
pub const EF_WHEELCHAIR_NO: u16 = 1 << 4;
pub const EF_WHEELCHAIR_YES: u16 = 1 << 5;
pub const EF_ONEWAY_AB: u16 = 1 << 6;
pub const EF_ONEWAY_BA: u16 = 1 << 7;
pub const EF_RAMP: u16 = 1 << 8;
pub const EF_SIGNALS: u16 = 1 << 9;
pub const EF_MARKED: u16 = 1 << 10;
pub const EF_AREA: u16 = 1 << 11;
pub const EF_ROUGH: u16 = 1 << 12;
pub const EF_UP_AB: u16 = 1 << 13;
pub const EF_UP_BA: u16 = 1 << 14;
pub const EF_HAS_SIDEWALK: u16 = 1 << 15;

// Node flag bits (`WalkGraph::node_flags`).
pub const NF_ELEVATOR: u8 = 1 << 0;
pub const NF_ENTRANCE: u8 = 1 << 1;
pub const NF_NO_WHEELCHAIR: u8 = 1 << 2;
pub const NF_CROSSING_SIGNALS: u8 = 1 << 3;
pub const NF_CROSSING: u8 = 1 << 4;
pub const NF_DOOR: u8 = 1 << 5;
pub const EDGE_LEN_OVERFLOW: u16 = u16::MAX;

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct WalkEdge {
    pub a: u32,
    pub b: u32,
    pub geom_off: u32,
    pub name: u32,
    pub flags: u16,
    pub len_dm: u16,
    pub kind: EdgeKind,
    pub level_a: Level2,
    pub level_b: Level2,
    pub steps: u8,
}

impl WalkEdge {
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
    pub nodes: Arr<LatLon>,
    pub node_flags: Arr<u8>,
    #[serde(skip)]
    pub adj_off: Arr<u32>,
    #[serde(skip)]
    pub adj: Arr<u32>,
    pub edges: Arr<WalkEdge>,
    pub long_edge_len_dm: Arr<[u32; 2]>,
    pub edge_way: Arr<u32>,
    pub way_ids: Arr<i64>,
    pub geom: Arr<LatLon>,
    pub names: Strs,
    #[serde(skip)]
    pub slopes: slope::Slopes,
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
        &self.geom
            [self.edges[i].geom_off as usize..self.edges.get(i + 1).map_or(self.geom.len(), |n| n.geom_off as usize)]
    }
    #[inline]
    pub fn edge_len_dm(&self, e: u32) -> u32 {
        match self.edges[e as usize].len_dm {
            EDGE_LEN_OVERFLOW => self.long_edge_len_dm_slow(e),
            d => d as u32,
        }
    }
    #[cold]
    #[inline(never)]
    fn long_edge_len_dm_slow(&self, e: u32) -> u32 {
        self.long_edge_len_dm
            .binary_search_by_key(&e, |x| x[0])
            .map_or(EDGE_LEN_OVERFLOW as u32, |i| self.long_edge_len_dm[i][1])
    }
    #[inline]
    pub fn edge_len_m(&self, e: u32) -> f32 {
        self.edge_len_dm(e) as f32 * 0.1
    }
    #[inline]
    pub fn incident(&self, n: u32) -> &[u32] {
        if self.adj_off.len() == self.nodes.len() + 1 {
            return &self.adj[self.adj_off[n as usize] as usize..self.adj_off[n as usize + 1] as usize];
        }
        let (off, adj) =
            self.lazy_adj.0.get_or_init(|| build_csr(self.nodes.len(), self.edges.iter().map(|ed| (ed.a, ed.b))));
        &adj[off[n as usize] as usize..off[n as usize + 1] as usize]
    }
    #[inline]
    pub fn osm_way(&self, e: u32) -> i64 {
        let w = self.edge_way.get(e as usize).copied().unwrap_or(0) as usize;
        if w == 0 {
            0
        } else {
            self.way_ids.get(w).copied().unwrap_or(w as i64)
        }
    }
    #[inline]
    pub fn edge_name(&self, e: u32) -> &str {
        &self.names[self.edges[e as usize].name as usize]
    }
}

// ---------------------------------------------------------------- attributes (walkattr.bin)

pub const WALKATTR_SCHEMA: &str = "walkattr-v3";

pub const EA_ROAD: u8 = 0x07;
pub const RC_NONE: u8 = 0;
pub const RC_MINOR: u8 = 1;
pub const RC_SERVICE: u8 = 2;
pub const RC_TERTIARY: u8 = 3;
pub const RC_SECONDARY: u8 = 4;
pub const RC_PRIMARY: u8 = 5;
pub const RC_TRUNK: u8 = 6;
pub const EA_SIDEWALK_SEPARATE: u8 = 1 << 3;
pub const EA_CAR_ONLY: u8 = 1 << 4;
pub const EA_FAVOURED: u8 = 1 << 5;
pub const EA_HOURS: u8 = 1 << 6;
pub const NA_CROSSING_NO: u8 = 1 << 0;

pub const KB_LEFT: u8 = 1 << 0;
pub const KB_RIGHT: u8 = 1 << 1;
pub const KB_TAGGED: u8 = 1 << 2;
pub const KB_NO_GUESS: u8 = 1 << 3;
pub const KB_WIDTH_SHIFT: u8 = 4;
pub const KB_WIDTH: u8 = 0x0f << KB_WIDTH_SHIFT;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct WalkAttrs {
    pub graph: u64,
    pub edge: Arr<u8>,
    pub node: Arr<u8>,
    pub hours: Strs,
    pub edge_hours: Arr<[u32; 2]>,
    pub kerb: Arr<u8>,
}

impl WalkAttrs {
    pub fn fits(&self, g: &WalkGraph) -> bool {
        self.edge.len() == g.edges.len()
            && self.node.len() == g.nodes.len()
            && (self.kerb.is_empty() || self.kerb.len() == g.edges.len())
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
    #[inline]
    pub fn road(&self, e: u32) -> u8 {
        self.edge(e) & EA_ROAD
    }
    pub fn hours_of(&self, e: u32) -> Option<crate::Hours> {
        parse_hours_entry(
            &self.hours[self.edge_hours[self.edge_hours.binary_search_by_key(&e, |x| x[0]).ok()?][1] as usize],
        )
    }
}

pub fn parse_hours_entry(s: &str) -> Option<crate::Hours> {
    if let Some(v) = s.strip_prefix("oh:") {
        crate::parse_opening_hours(v)
    } else if let Some(v) = s.strip_prefix("no:") {
        crate::parse_closing_condition(v)
    } else {
        None
    }
}

pub fn attrs_fingerprint(a: &WalkAttrs) -> u64 {
    let mut h = Fnv(Fnv::OFFSET ^ a.graph);
    h.mix(a.edge.len() as u64);
    for c in a.edge.chunks(8).chain(a.node.chunks(8)).chain(a.kerb.chunks(8)) {
        h.mix(c.iter().fold(0u64, |x, &b| x << 8 | b as u64));
    }
    for &[e, i] in a.edge_hours.iter() {
        h.mix((e as u64) << 32 | i as u64);
    }
    for s in a.hours.iter() {
        for c in s.as_bytes().chunks(8) {
            h.mix(c.iter().fold(0u64, |x, &b| x << 8 | b as u64));
        }
    }
    h.0
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum PlatformKind {
    PlatformWay = 0,
    PlatformNode = 1,
    StopPosition = 2,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct OsmPlatform {
    pub kind: PlatformKind,
    pub osm_type: u8,
    pub osm_id: i64,
    pub pos: LatLon,
    pub level: Level2,
    pub refs: Vec<String>,
    pub name: String,
    pub sloid: String,
    pub uic_ref: u32,
    pub modes: u8,
    pub edges: Vec<u32>,
}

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
    pub geom_off: u32,
    pub geom_len: u16,
    pub name: u32,
    pub off_ground: bool,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct OsmExtract {
    pub platforms: Vec<OsmPlatform>,
    pub carriageways: Vec<Carriageway>,
    pub carriageway_geom: Vec<LatLon>,
    pub carriageway_names: Vec<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum StairsPref {
    Ok,
    Avoid,
    Never,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct WalkProfile {
    pub speed_mps: f32,
    pub stairs: StairsPref,
    pub escalators: bool,
    pub lifts: bool,
    pub wheelchair: bool,
    pub hills: slope::HillsPref,
    pub backwards: bool,
    pub at: Option<crate::WalkTime>,
}

impl WalkProfile {
    pub const fn normal(speed_mps: f32) -> Self {
        WalkProfile {
            speed_mps,
            stairs: StairsPref::Ok,
            escalators: true,
            lifts: true,
            wheelchair: false,
            hills: slope::HillsPref::Normal,
            backwards: false,
            at: None,
        }
    }
    pub const fn step_free(speed_mps: f32) -> Self {
        WalkProfile {
            speed_mps,
            stairs: StairsPref::Never,
            escalators: false,
            lifts: true,
            wheelchair: true,
            hills: slope::HillsPref::Normal,
            backwards: false,
            at: None,
        }
    }
    pub fn is_step_free(&self) -> bool {
        self.stairs == StairsPref::Never
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Snap {
    pub edge: u32,
    pub frac: f32,
    pub pos: LatLon,
    pub dist_m: f32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum LinkMatch {
    None = 0,
    Sloid = 1,
    Label = 2,
    Nearest = 3,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct SideInfo {
    pub street: String,
    pub place: String,
    pub side: u8,
    pub ref_kind: u8,
    pub dist_m: f32,
    pub line_bearing: i16,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct StopLink {
    pub matched: LinkMatch,
    pub snap: Snap,
    pub level: Level2,
    pub osm_id: i64,
    pub osm_type: u8,
    pub side: SideInfo,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct FlatStopLink {
    pub osm_id: i64,
    pub snap_edge: u32,
    pub snap_frac: f32,
    pub snap_pos: LatLon,
    pub snap_dist_m: f32,
    pub side_street: StrIdx,
    pub side_place: StrIdx,
    pub side_dist_m: f32,
    pub side_line_bearing: i16,
    pub matched: LinkMatch,
    pub level: Level2,
    pub osm_type: u8,
    pub side_side: u8,
    pub side_ref_kind: u8,
    pub pad: u8,
}

impl FlatStopLink {
    #[inline]
    pub fn snap(&self) -> Snap {
        Snap { edge: self.snap_edge, frac: self.snap_frac, pos: self.snap_pos, dist_m: self.snap_dist_m }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct FootpathEdge {
    pub to: StopIdx,
    pub var_m: u16,
    pub fix_s: u16,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Footpaths {
    pub off: Arr<u32>,
    pub edges: Arr<FootpathEdge>,
    #[doc(hidden)]
    #[serde(skip)]
    pub derived: crate::live::DerivedSlot,
}

impl Footpaths {
    #[inline]
    pub fn row(&self, s: StopIdx) -> &[FootpathEdge] {
        &self.edges[self.off[s as usize] as usize..self.off[s as usize + 1] as usize]
    }
    #[inline]
    pub fn from(&self, s: StopIdx) -> impl Iterator<Item = (StopIdx, u16, u16)> + '_ {
        self.row(s).iter().map(|e| (e.to, e.var_m, e.fix_s))
    }
    #[inline]
    pub fn get(&self, from: StopIdx, to: StopIdx) -> Option<(u16, u16)> {
        let row = self.row(from);
        row.binary_search_by_key(&to, |e| e.to).ok().map(|i| (row[i].var_m, row[i].fix_s))
    }
    pub fn len(&self) -> usize {
        self.edges.len()
    }
    pub fn is_empty(&self) -> bool {
        self.edges.is_empty()
    }

    pub fn merge_few(normal: &Footpaths, step_free: &Footpaths) -> Footpaths {
        let (n, sf_n) = (normal.off.len().saturating_sub(1), step_free.off.len().saturating_sub(1));
        let (mut off, mut edges) = (Vec::with_capacity(n + 1), Vec::with_capacity(normal.edges.len()));
        let t = |e: FootpathEdge| walk_secs(e.var_m as f32, e.fix_s as f32, DEFAULT_SPEED_MPS);
        for s in 0..n {
            off.push(edges.len() as u32);
            let (sr, mut j) = (if s < sf_n { step_free.row(s as StopIdx) } else { &[] }, 0);
            for &ne in normal.row(s as StopIdx) {
                while j < sr.len() && sr[j].to < ne.to {
                    j += 1;
                }
                let chosen = if j < sr.len() && sr[j].to == ne.to {
                    let se = sr[j];
                    j += 1;
                    if t(se) <= t(ne) * 1.35 + 40.0 {
                        se
                    } else {
                        ne
                    }
                } else {
                    ne
                };
                edges.push(chosen);
            }
        }
        off.push(edges.len() as u32);
        Footpaths { off: off.into(), edges: edges.into(), derived: Default::default() }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct LinkData {
    pub links: Arr<FlatStopLink>,
    pub side_strings: Strs,
    pub normal: Footpaths,
    pub step_free: Footpaths,
    pub few: Footpaths,
    pub graph: u64,
    pub timetable: u64,
    pub slopes: u64,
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
    pub fn pack_links(links: &[StopLink]) -> (Arr<FlatStopLink>, Strs) {
        let (mut strings, mut seen) = (Strs::new(), rustc_hash::FxHashMap::<String, StrIdx>::default());
        strings.push("");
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
        let out: Vec<_> = links
            .iter()
            .map(|l| FlatStopLink {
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
            })
            .collect();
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
    pub fn stop_link(&self, s: StopIdx) -> StopLink {
        let l = &self.links[s as usize];
        StopLink {
            matched: l.matched,
            snap: l.snap(),
            level: l.level,
            osm_id: l.osm_id,
            osm_type: l.osm_type,
            side: SideInfo {
                street: self.side_street(l).into(),
                place: self.side_place(l).into(),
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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum DoorKind {
    Main = 0,
    Yes = 1,
    Shop = 2,
    Home = 3,
    Staircase = 4,
    Service = 5,
    Exit = 6,
    Emergency = 7,
    Garage = 8,
    Private = 9,
    Address = 10,
}

impl DoorKind {
    #[inline]
    pub const fn from_u8(v: u8) -> Self {
        const ALL: [DoorKind; 11] = [
            DoorKind::Main,
            DoorKind::Yes,
            DoorKind::Shop,
            DoorKind::Home,
            DoorKind::Staircase,
            DoorKind::Service,
            DoorKind::Exit,
            DoorKind::Emergency,
            DoorKind::Garage,
            DoorKind::Private,
            DoorKind::Address,
        ];
        if (v as usize) < ALL.len() {
            ALL[v as usize]
        } else {
            DoorKind::Address
        }
    }
    pub fn penalty_m(self) -> f32 {
        [0.0, 0.0, 0.0, 0.0, 2.0, 40.0, 60.0, 200.0, 120.0, 200.0, 10.0][self as usize]
    }
    pub fn as_str(self) -> &'static str {
        ["main", "yes", "shop", "home", "staircase", "service", "exit", "emergency", "garage", "private", "addr"]
            [self as usize]
    }
}

pub const DOOR_WC_UNKNOWN: u8 = 0;
pub const DOOR_WC_YES: u8 = 1;
pub const DOOR_WC_NO: u8 = 2;
pub const DOOR_WC_LIMITED: u8 = 3;

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct DoorAttach {
    pub edge: u32,
    pub frac_q: u16,
    pub dist_dm: u16,
}

impl DoorAttach {
    const THROUGH: u16 = 1 << 15;
    const CROSSES: u16 = 1 << 14;
    const BUSY: u16 = 1 << 13;
    const DM: u16 = (1 << 13) - 1;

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
    #[inline]
    pub fn through(&self) -> bool {
        self.dist_dm & Self::THROUGH != 0
    }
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

pub const DOOR_FACES_UNKNOWN: u8 = 0;
pub const DOOR_FACES_OWN: u8 = 1;
pub const DOOR_FACES_OTHER: u8 = 2;

#[inline]
pub const fn pack_door_flags(kind: DoorKind, wheelchair: u8, faces: u8) -> u8 {
    (kind as u8 & 0x0f) | ((wheelchair & 0x03) << 4) | ((faces & 0x03) << 6)
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct Door {
    pub pos: LatLon,
    pub addr_off: u32,
    pub attach_off: u32,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct DoorBuilding {
    pub origin: LatLon,
    pub ring_off: u32,
    pub door_off: u32,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Doors {
    pub buildings: Arr<DoorBuilding>,
    pub ring: Arr<[i16; 2]>,
    pub doors: Arr<Door>,
    pub door_flags: Arr<u8>,
    pub attach: Arr<DoorAttach>,
    pub streets: Strs,
    pub addr: Arr<u8>,
    pub graph: u64,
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

pub const RING_BREAK: [i16; 2] = [i16::MIN, i16::MIN];

pub fn graph_fingerprint(g: &WalkGraph) -> u64 {
    graph_fingerprint_with(g, &|| {})
}

pub fn graph_fingerprint_with(g: &WalkGraph, release: &dyn Fn()) -> u64 {
    const PART: usize = 1 << 20;
    let mut h = Fnv::new();
    h.mix(g.nodes.len() as u64);
    h.mix(g.edges.len() as u64);
    for (ci, part) in g.edges.chunks(PART).enumerate() {
        for (j, e) in part.iter().enumerate() {
            let ei = (ci * PART + j) as u32;
            h.mix(((e.a as u64) << 32) | e.b as u64);
            h.mix(
                ((g.edge_len_dm(ei) as u64) << 32) | ((e.flags as u64) << 16) | ((e.kind as u64) << 8) | e.steps as u64,
            );
            h.mix(
                ((e.level_a as u8 as u64) << 48)
                    | ((e.level_b as u8 as u64) << 40)
                    | ((g.edge_geom(ei).len() as u64) << 32)
                    | e.geom_off as u64,
            );
        }
        release();
    }
    for slice in [g.nodes.as_slice(), g.geom.as_slice()] {
        for part in slice.chunks(PART) {
            for p in part {
                h.mix(((p.lat as u32 as u64) << 32) | p.lon as u32 as u64);
            }
            release();
        }
    }
    h.0
}

impl Doors {
    #[inline]
    pub fn ring_slice(&self, b: u32) -> (LatLon, &[[i16; 2]]) {
        let (i, r) = (b as usize, &self.buildings[b as usize]);
        (
            r.origin,
            &self.ring[r.ring_off as usize..self.buildings.get(i + 1).map_or(self.ring.len(), |n| n.ring_off as usize)],
        )
    }
    pub fn rings_of(&self, b: u32) -> Vec<Vec<LatLon>> {
        let (o, slice) = self.ring_slice(b);
        slice
            .split(|d| *d == RING_BREAK)
            .map(|ring| {
                ring.iter().map(|d| LatLon { lat: o.lat + d[0] as i32 * 10, lon: o.lon + d[1] as i32 * 10 }).collect()
            })
            .collect()
    }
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
        self.buildings[i].door_off..self.buildings.get(i + 1).map_or(self.doors.len() as u32, |n| n.door_off)
    }
    pub fn encode_addr(
        addr: &str,
        streets: &mut Strs,
        street_ix: &mut rustc_hash::FxHashMap<String, u32>,
        out: &mut Vec<u8>,
    ) {
        if addr.is_empty() {
            return;
        }
        if streets.is_empty() {
            streets.push("");
        }
        let head_end = addr.find(", ").unwrap_or(addr.len());
        let (street, rest) = match addr[..head_end].rfind(' ') {
            Some(sp) if sp > 0 && addr[sp + 1..head_end].bytes().any(|b| b.is_ascii_digit()) => {
                (&addr[..sp], &addr[sp + 1..])
            }
            _ if head_end == addr.len() => (addr, ""),
            _ => ("", addr),
        };
        let mut v = if street.is_empty() {
            0
        } else if let Some(&id) = street_ix.get(street) {
            id
        } else {
            let id = streets.len() as u32;
            streets.push(street);
            street_ix.insert(street.to_string(), id);
            id
        };
        while v >= 0x80 {
            out.push((v as u8 & 0x7f) | 0x80);
            v >>= 7;
        }
        out.push(v as u8);
        out.extend_from_slice(rest.as_bytes());
    }
    #[inline]
    pub fn addr_of(&self, d: u32) -> std::borrow::Cow<'_, str> {
        let i = d as usize;
        let (lo, hi) =
            (self.doors[i].addr_off as usize, self.doors.get(i + 1).map_or(self.addr.len(), |n| n.addr_off as usize));
        if lo >= hi {
            return std::borrow::Cow::Borrowed("");
        }
        let (bytes, mut sid, mut shift, mut pos) = (&self.addr[lo..hi], 0u32, 0u32, 0usize);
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
            return std::borrow::Cow::Borrowed(rest);
        }
        let street = self.streets.get(sid as usize).unwrap_or("");
        if rest.is_empty() {
            std::borrow::Cow::Borrowed(street)
        } else {
            std::borrow::Cow::Owned(format!("{street} {rest}"))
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
        &self.attach[self.doors[i].attach_off as usize
            ..self.doors.get(i + 1).map_or(self.attach.len(), |n| n.attach_off as usize)]
    }
}

/// Terrain slopes: walking time/effort penalties and sparse rank-indexed edge table.
pub mod slope {
    use crate::flat::Arr;
    use crate::util::Fnv;
    use serde::{Deserialize, Serialize};

    pub const SLOPES_SCHEMA: &str = "slopes-v2";
    pub const STAIRS_EFFORT_PER_M: f32 = 6.0;

    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
    pub enum HillsPref {
        Ignore,
        #[default]
        Normal,
        Avoid,
    }

    impl HillsPref {
        #[inline]
        pub fn effort_weight(self) -> f32 {
            match self {
                HillsPref::Ignore => 0.0,
                HillsPref::Normal => 1.0,
                HillsPref::Avoid => 3.0,
            }
        }
    }

    #[inline]
    pub fn slope_time_factor(g: f32) -> f32 {
        if g > 0.02 {
            let x = g - 0.02;
            (1.0 + 1.2 * x + 5.0 * x * x).min(3.0)
        } else if g < -0.08 {
            let x = -g - 0.08;
            (1.0 + x + 6.0 * x * x).min(3.0)
        } else {
            1.0
        }
    }
    #[inline]
    pub fn slope_effort(g: f32) -> f32 {
        if g > 0.03 {
            let x = g - 0.03;
            2.7 * x + 43.0 * x * x
        } else if g < -0.08 {
            let x = -g - 0.08;
            20.0 * x * x
        } else {
            0.0
        }
    }
    #[inline]
    pub fn slope_steep(g: f32) -> f32 {
        let a = g.abs();
        if a > 0.06 {
            let x = a - 0.06;
            (8.0 * x + 150.0 * x * x).min(2.0)
        } else {
            0.0
        }
    }

    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
    #[repr(C)]
    pub struct EdgeSlope {
        pub up_dm: u16,
        pub down_dm: u16,
        pub time_dm: [u16; 2],
        pub effort_dm: [u16; 2],
        pub steep_dm: [u16; 2],
    }

    impl EdgeSlope {
        #[inline]
        pub fn is_flat(&self) -> bool {
            self.up_dm == 0 && self.down_dm == 0 && !self.has_penalty()
        }
        #[inline]
        pub fn has_penalty(&self) -> bool {
            self.time_dm != [0; 2] || self.effort_dm != [0; 2] || self.steep_dm != [0; 2]
        }
        #[inline]
        pub fn dir(&self, rev: bool) -> (u16, u16, u16) {
            let i = rev as usize;
            (self.time_dm[i], self.effort_dm[i], self.steep_dm[i])
        }
        #[inline]
        pub fn climb(&self, rev: bool) -> (f32, f32) {
            let (u, d) = (self.up_dm as f32 * 0.1, self.down_dm as f32 * 0.1);
            if rev {
                (d, u)
            } else {
                (u, d)
            }
        }
    }

    #[derive(Clone, Debug, Default, Serialize, Deserialize)]
    pub struct Slopes {
        pub graph: u64,
        pub source: String,
        pub len: u32,
        pub sloped: u32,
        pub bits: Arr<u64>,
        pub rank: Arr<u32>,
        pub vals: Arr<EdgeSlope>,
    }

    impl Slopes {
        pub fn empty() -> Self {
            Self::default()
        }
        pub fn from_dense(graph: u64, source: String, edges: &[EdgeSlope]) -> Self {
            let (len, words) =
                (u32::try_from(edges.len()).expect("slope edge count exceeds u32::MAX"), edges.len().div_ceil(64));
            let (mut bits, mut rank, mut vals, mut sloped) =
                (Vec::with_capacity(words), Vec::with_capacity(words), Vec::new(), 0u32);
            for chunk in edges.chunks(64) {
                rank.push(vals.len() as u32);
                let mut w = 0u64;
                for (b, s) in chunk.iter().enumerate().filter(|(_, s)| !s.is_flat()) {
                    w |= 1u64 << b;
                    vals.push(*s);
                    sloped += u32::from(s.up_dm > 0 || s.down_dm > 0);
                }
                bits.push(w);
            }
            Slopes { graph, source, len, sloped, bits: bits.into(), rank: rank.into(), vals: vals.into() }
        }
        pub fn from_edges(edges: &[EdgeSlope]) -> Self {
            Self::from_dense(0, String::new(), edges)
        }
        /// Of `len` edges those that have any, by their number.
        pub fn from_sparse(
            len: usize,
            edges: impl Iterator<Item = (u32, EdgeSlope)>,
            aside: &crate::flat::Aside,
        ) -> Self {
            let (mut bits, mut vals, mut sloped) = (vec![0u64; len.div_ceil(64)], aside.pour(0), 0u32);
            for (e, s) in edges.filter(|(_, s)| !s.is_flat()) {
                bits[e as usize / 64] |= 1 << (e % 64);
                vals.push(s);
                sloped += u32::from(s.up_dm > 0 || s.down_dm > 0);
            }
            let rank = bits.iter().scan(0, |n, w: &u64| Some(std::mem::replace(n, *n + w.count_ones())));
            Slopes {
                graph: 0,
                source: String::new(),
                len: u32::try_from(len).expect("slope edge count exceeds u32::MAX"),
                sloped,
                rank: rank.collect::<Vec<u32>>().into(),
                bits: bits.into(),
                vals: vals.done(),
            }
        }
        #[inline]
        pub fn len(&self) -> usize {
            self.len as usize
        }
        #[inline]
        pub fn is_empty(&self) -> bool {
            self.len == 0
        }
        #[inline]
        pub fn sloped_count(&self) -> usize {
            self.sloped as usize
        }
        #[inline]
        pub fn get(&self, e: usize) -> EdgeSlope {
            let (w, b) = (e >> 6, e & 63);
            let Some(&word) = self.bits.get(w).filter(|&&word| (word >> b) & 1 != 0) else {
                return EdgeSlope::default();
            };
            self.vals[self.rank[w] as usize + (word & ((1u64 << b) - 1)).count_ones() as usize]
        }

        pub fn to_dense(&self) -> Vec<EdgeSlope> {
            let (mut out, mut vi) = (vec![EdgeSlope::default(); self.len()], 0usize);
            for (w, &word) in self.bits.iter().enumerate() {
                let mut rem = word;
                while rem != 0 {
                    out[(w << 6) + rem.trailing_zeros() as usize] = self.vals[vi];
                    vi += 1;
                    rem &= rem - 1;
                }
            }
            out
        }
    }

    pub fn slopes_fingerprint(s: &Slopes) -> u64 {
        if s.is_empty() {
            return 0;
        }
        let mut h = Fnv::new();
        h.mix(s.len as u64);
        for &w in &s.bits {
            h.mix(w);
        }
        for e in &s.vals {
            h.mix(
                ((e.up_dm as u64) << 48)
                    | ((e.down_dm as u64) << 32)
                    | ((e.time_dm[0] as u64) << 16)
                    | e.time_dm[1] as u64,
            );
            h.mix(
                ((e.effort_dm[0] as u64) << 48)
                    | ((e.effort_dm[1] as u64) << 32)
                    | ((e.steep_dm[0] as u64) << 16)
                    | e.steep_dm[1] as u64,
            );
        }
        h.0
    }

    crate::flat_struct!(EdgeSlope: u16, u16, [u16; 2], [u16; 2], [u16; 2]);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compact_record_sizes_and_edge_overflow() {
        use std::mem::size_of;
        assert_eq!(
            (
                size_of::<WalkEdge>(),
                size_of::<FootpathEdge>(),
                size_of::<DoorBuilding>(),
                size_of::<Door>(),
                size_of::<FlatStopLink>()
            ),
            (24, 8, 16, 16, 48)
        );
        for (dm, want) in [
            (1234, (1234, None)),
            (EDGE_LEN_OVERFLOW as u32 - 1, (EDGE_LEN_OVERFLOW - 1, None)),
            (EDGE_LEN_OVERFLOW as u32, (EDGE_LEN_OVERFLOW, Some(EDGE_LEN_OVERFLOW as u32))),
            (90_000, (EDGE_LEN_OVERFLOW, Some(90_000))),
        ] {
            assert_eq!(WalkEdge::pack_len_dm(dm), want);
        }
        let p = |lat| LatLon { lat, lon: 0 };
        let mk = |a, b, geom_off, len_dm, kind| WalkEdge {
            a,
            b,
            geom_off,
            name: 0,
            flags: 0,
            len_dm,
            kind,
            level_a: LEVEL_NONE,
            level_b: LEVEL_NONE,
            steps: 0,
        };
        let g = WalkGraph {
            nodes: vec![p(0), p(1), p(2)].into(),
            edges: vec![mk(0, 1, 0, 1234, EdgeKind::Footway), mk(1, 2, 2, EDGE_LEN_OVERFLOW, EdgeKind::Path)].into(),
            long_edge_len_dm: vec![[1, 90_000]].into(),
            edge_way: vec![0, 1].into(),
            way_ids: vec![0, 9_876_543_210].into(),
            geom: vec![p(0), p(1), p(1), p(2), p(3)].into(),
            ..Default::default()
        };
        assert_eq!((g.edge_len_dm(0), g.edge_len_dm(1)), (1234, 90_000));
        assert!((g.edge_len_m(0) - 123.4).abs() < 1e-4 && (g.edge_len_m(1) - 9000.0).abs() < 1e-3);
        assert_eq!((g.edge_geom(0).len(), g.edge_geom(1).len()), (2, 3));
        assert_eq!((g.osm_way(0), g.osm_way(1)), (0, 9_876_543_210));
    }

    #[test]
    fn lazy_adj_builds_on_demand() {
        let p = |lat| LatLon { lat, lon: 0 };
        let mk = |a, b| WalkEdge {
            a,
            b,
            geom_off: 0,
            name: 0,
            flags: 0,
            len_dm: 10,
            kind: EdgeKind::Footway,
            level_a: LEVEL_NONE,
            level_b: LEVEL_NONE,
            steps: 0,
        };
        let g = WalkGraph {
            nodes: vec![p(0), p(1), p(2), p(3)].into(),
            edges: vec![mk(0, 1), mk(1, 2), mk(0, 2)].into(),
            ..Default::default()
        };
        assert!(g.adj_off.is_empty() && g.adj.is_empty());
        assert_eq!(
            (g.incident(0), g.incident(1), g.incident(2), g.incident(3)),
            (&[0, 2][..], &[0, 1][..], &[1, 2][..], &[][..])
        );
        assert_eq!(g.clone().incident(1), &[0, 1]);
    }

    #[test]
    fn footpaths_get_and_merge_few() {
        let fp = |off: Vec<u32>, edges: Vec<(u32, u16, u16)>| Footpaths {
            off: off.into(),
            edges: edges.into_iter().map(|(to, var_m, fix_s)| FootpathEdge { to, var_m, fix_s }).collect(),
            derived: Default::default(),
        };
        let normal = fp(vec![0, 3, 4], vec![(1, 100, 0), (5, 200, 10), (9, 300, 5), (0, 100, 0)]);
        for (a, b, want) in [
            (0, 1, Some((100, 0))),
            (0, 5, Some((200, 10))),
            (0, 9, Some((300, 5))),
            (0, 4, None),
            (1, 0, Some((100, 0))),
        ] {
            assert_eq!(normal.get(a, b), want);
        }
        assert_eq!(normal.len(), 4);
        let step_free = fp(vec![0, 2, 2], vec![(1, 120, 0), (5, 1000, 0)]);
        let few = Footpaths::merge_few(&normal, &step_free);
        for (a, b, want) in
            [(0, 1, Some((120, 0))), (0, 5, Some((200, 10))), (0, 9, Some((300, 5))), (1, 0, Some((100, 0)))]
        {
            assert_eq!(few.get(a, b), want);
        }
    }

    #[test]
    fn doors_flags_and_leb128_addr_roundtrip() {
        for k in 0..=10u8 {
            let kind = DoorKind::from_u8(k);
            for wc in 0..=3u8 {
                for f in 0..=2u8 {
                    let doors = Doors { door_flags: vec![pack_door_flags(kind, wc, f)].into(), ..Default::default() };
                    assert_eq!((doors.door_kind(0), doors.door_wheelchair(0), doors.door_faces(0)), (kind, wc, f));
                }
            }
        }
        let (mut streets, mut street_ix, mut addr_buf) = (Strs::new(), rustc_hash::FxHashMap::default(), Vec::new());
        let mut inputs: Vec<String> = (1..=140).map(|i| format!("Street {i} {i}a")).collect();
        inputs.extend(
            ["", "Bundesgasse 3", "Bundesgasse 5", "Bahnhofstrasse 12, 12a", "Marktplatz", "Haus A, Haus B"]
                .into_iter()
                .map(String::from),
        );
        let mut doors_vec = Vec::with_capacity(inputs.len());
        for s in &inputs {
            doors_vec.push(Door { pos: LatLon::default(), addr_off: addr_buf.len() as u32, attach_off: 0 });
            Doors::encode_addr(s, &mut streets, &mut street_ix, &mut addr_buf);
        }
        let doors = Doors { doors: doors_vec.into(), streets, addr: addr_buf.into(), ..Default::default() };
        for (i, expected) in inputs.iter().enumerate() {
            assert_eq!(doors.addr_of(i as u32).as_ref(), expected.as_str(), "door {i}");
        }
        assert!(street_ix.contains_key("Bundesgasse"));
    }

    #[test]
    fn slopes_curves_and_sparse_roundtrip() {
        use slope::*;
        for i in -60..=60 {
            let g = i as f32 / 100.0;
            assert!(slope_time_factor(g) >= 1.0 && slope_effort(g) >= 0.0 && slope_steep(g) >= 0.0, "{g}");
        }
        assert_eq!((slope_time_factor(0.0), slope_time_factor(-0.05), slope_steep(0.05)), (1.0, 1.0, 0.0));
        assert!(
            (slope_time_factor(0.10) - 1.128).abs() < 0.01
                && (slope_time_factor(0.15) - 1.241).abs() < 0.01
                && (slope_time_factor(-0.15) - 1.099).abs() < 0.01
        );
        assert!(
            (slope_effort(0.06) / 0.06 - 2.0).abs() < 0.01
                && (slope_effort(0.10) / 0.10 - 4.0).abs() < 0.05
                && (slope_effort(0.15) / 0.15 - 6.3).abs() < 0.1
        );
        assert!((slope_steep(0.10) - 0.56).abs() < 0.01);

        let mut dense = vec![EdgeSlope::default(); 700];
        dense[0] = EdgeSlope { up_dm: 12, down_dm: 3, time_dm: [5, 0], effort_dm: [10, 0], steep_dm: [0, 0] };
        dense[63] = EdgeSlope { up_dm: 0, down_dm: 8, time_dm: [0, 4], effort_dm: [0, 7], steep_dm: [1, 1] };
        dense[64] = EdgeSlope { up_dm: 2, ..Default::default() };
        dense[199] = EdgeSlope { time_dm: [1, 0], ..Default::default() };
        dense[511] = EdgeSlope { up_dm: 40, down_dm: 10, time_dm: [15, 2], effort_dm: [30, 0], steep_dm: [5, 5] };
        dense[512] = EdgeSlope { down_dm: 25, effort_dm: [0, 12], ..Default::default() };
        dense[699] = EdgeSlope { steep_dm: [3, 3], ..Default::default() };

        let sp = Slopes::from_dense(42, "dem".into(), &dense);
        assert_eq!((sp.len(), sp.vals.len(), sp.sloped_count(), sp.is_empty()), (700, 7, 5, false));
        assert_eq!((sp.get(700), sp.get(10_000)), (EdgeSlope::default(), EdgeSlope::default()));
        for (i, &expected) in dense.iter().enumerate() {
            assert_eq!(sp.get(i), expected, "edge {i}");
        }
        assert_eq!(sp.to_dense(), dense);

        let path = std::env::temp_dir().join(format!("kante-slopes-v2-test-{}.bin", std::process::id()));
        crate::io::save(&path, SLOPES_SCHEMA, &sp).unwrap();
        let loaded: Slopes = crate::io::load(&path, SLOPES_SCHEMA).unwrap();
        assert_eq!((loaded.graph, loaded.source.as_str(), loaded.len(), loaded.sloped_count()), (42, "dem", 700, 5));
        assert_eq!(slopes_fingerprint(&loaded), slopes_fingerprint(&sp));
        assert_eq!(loaded.to_dense(), dense);
        for (i, &expected) in dense.iter().enumerate() {
            assert_eq!(loaded.get(i), expected, "loaded {i}");
        }
        drop(loaded);
        let _ = std::fs::remove_file(&path);

        let empty = Slopes::empty();
        assert!(
            empty.is_empty()
                && (empty.len(), empty.sloped_count(), empty.vals.len()) == (0, 0, 0)
                && slopes_fingerprint(&empty) == 0
                && empty.to_dense().is_empty()
        );
        assert!(Slopes::from_edges(&[]).is_empty() && slopes_fingerprint(&Slopes::from_edges(&[])) == 0);
        let flat = Slopes::from_edges(&vec![EdgeSlope::default(); 600]);
        assert!(
            !flat.is_empty()
                && (flat.len(), flat.sloped_count(), flat.vals.len()) == (600, 0, 0)
                && slopes_fingerprint(&flat) != 0
        );
        assert_eq!(
            (flat.get(0), flat.get(512), flat.get(599)),
            (EdgeSlope::default(), EdgeSlope::default(), EdgeSlope::default())
        );
    }
}
