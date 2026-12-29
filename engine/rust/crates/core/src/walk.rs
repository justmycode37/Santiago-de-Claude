//! Pedestrian network, walking profiles, stop links, and transfer footpaths.

use crate::flat::{Arr, Strs};
use crate::geo::LatLon;
use crate::timetable::StopIdx;
use crate::util::{build_csr, Fnv};
use serde::{Deserialize, Serialize};

pub const WALKGRAPH_SCHEMA: &str = "walkgraph-v4";
pub const LINKS_SCHEMA: &str = "links-v9";
pub const EXTRACT_SCHEMA: &str = "osm-extract-v3";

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

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct OsmExtract {
    pub platforms: Vec<OsmPlatform>,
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
    pub backwards: bool,
}

impl WalkProfile {
    pub const fn normal(speed_mps: f32) -> Self {
        WalkProfile {
            speed_mps,
            stairs: StairsPref::Ok,
            escalators: true,
            lifts: true,
            wheelchair: false,
            backwards: false,
        }
    }
    pub const fn step_free(speed_mps: f32) -> Self {
        WalkProfile {
            speed_mps,
            stairs: StairsPref::Never,
            escalators: false,
            lifts: true,
            wheelchair: true,
            backwards: false,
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

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct StopLink {
    pub matched: LinkMatch,
    pub snap: Snap,
    pub level: Level2,
    pub osm_id: i64,
    pub osm_type: u8,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct FlatStopLink {
    pub osm_id: i64,
    pub snap_edge: u32,
    pub snap_frac: f32,
    pub snap_pos: LatLon,
    pub snap_dist_m: f32,
    pub matched: LinkMatch,
    pub level: Level2,
    pub osm_type: u8,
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
    pub normal: Footpaths,
    pub step_free: Footpaths,
    pub few: Footpaths,
    pub graph: u64,
    pub timetable: u64,
    pub walk_bbox: crate::geo::BBox,
}

impl Default for LinkData {
    fn default() -> Self {
        LinkData {
            links: Arr::default(),
            normal: Footpaths::default(),
            step_free: Footpaths::default(),
            few: Footpaths::default(),
            graph: 0,
            timetable: 0,
            walk_bbox: crate::geo::BBox::empty(),
        }
    }
}

impl LinkData {
    pub fn pack_links(links: &[StopLink]) -> Arr<FlatStopLink> {
        links
            .iter()
            .map(|l| FlatStopLink {
                osm_id: l.osm_id,
                snap_edge: l.snap.edge,
                snap_frac: l.snap.frac,
                snap_pos: l.snap.pos,
                snap_dist_m: l.snap.dist_m,
                matched: l.matched,
                level: l.level,
                osm_type: l.osm_type,
                pad: 0,
            })
            .collect()
    }
    pub fn stop_link(&self, s: StopIdx) -> StopLink {
        let l = &self.links[s as usize];
        StopLink { matched: l.matched, snap: l.snap(), level: l.level, osm_id: l.osm_id, osm_type: l.osm_type }
    }
}

crate::flat_struct!(WalkEdge: u32, u32, u32, u32, u16, u16, EdgeKind, Level2, Level2, u8);
crate::flat_enum!(EdgeKind: u8);
crate::flat_enum!(LinkMatch: u8);
crate::flat_struct!(FlatStopLink: i64, u32, f32, LatLon, f32, LinkMatch, Level2, u8, u8);
crate::flat_struct!(FootpathEdge: u32, u16, u16);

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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compact_record_sizes_and_edge_overflow() {
        use std::mem::size_of;
        assert_eq!((size_of::<WalkEdge>(), size_of::<FootpathEdge>(), size_of::<FlatStopLink>()), (24, 8, 32));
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
}
