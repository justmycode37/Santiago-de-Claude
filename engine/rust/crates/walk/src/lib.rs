//! Snapping, pedestrian routing, kerb-offset geometry, and turn-by-turn steps on a [`WalkGraph`].
//! Reported time is always `var_m / speed + fix_s` ([`WalkCost`]); route-choice preferences never leak into it.
macro_rules! cdef { ($v:vis $t:ty; $($n:ident = $e:expr),+ $(,)?) => { $($v const $n: $t = $e;)+ }; }

mod search;
pub mod tiled;
use kante_core::*;
use net::index;
pub use net::{rules, LevelJoin, LevelJoinKind, NO_EDGE};
pub use search::{Heading, TURN_BACK_S};
use serde::Serialize;
use std::sync::Arc;
/// A level as it is told to a passenger (`kante_ways::mapped_level`).
pub fn told_level(at: LatLon, l: Level2) -> Level2 {
    if l == LEVEL_NONE {
        return l;
    }
    (2. * kante_ways::mapped_level(at.lat_deg(), at.lon_deg(), f64::from(l) / 2.)) as Level2
}
pub const WALKINDEX_SCHEMA: &str = "walkindex-v3";
pub const SNAP_MIN_PIECE_M: f32 = 150.0;
pub const ISLAND_M: f32 = 1000.0;

/// Precomputed spatial grid, routing network, step-free crumbs, and island bitsets (`walkindex.bin`).
#[derive(serde::Serialize, serde::Deserialize)]
pub struct WalkIndex {
    nodes: u64,
    edges: u64,
    grid: index::Grid,
    net: net::Net,
    crumbs: index::Crumbs,
    islands: index::Crumbs,
}
pub struct WalkRouter {
    graph: Arc<WalkGraph>,
    grid: index::Grid,
    net: net::Net,
    crumbs: index::Crumbs,
    islands: index::Crumbs,
    tiled: Option<Arc<tiled::TiledStore>>,
    last_closed: std::sync::Mutex<Option<(WalkTime, Arc<[u32]>)>>,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SnapOptions {
    pub max_dist_m: f32,
    pub level: Option<Level2>,
    pub profile: Option<WalkProfile>,
    pub exclude_kinds: u32,
}
impl Default for SnapOptions {
    fn default() -> Self {
        SnapOptions { max_dist_m: 50.0, level: None, profile: None, exclude_kinds: 0 }
    }
}

/// Real walking effort; never contains route-choice penalties.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct WalkCost {
    pub var_m: f32,
    pub fix_s: f32,
}
impl WalkCost {
    #[inline]
    pub fn secs(&self, speed_mps: f32) -> f32 {
        walk_secs(self.var_m, self.fix_s, speed_mps)
    }
}
#[derive(Clone, Debug, Serialize)]
pub struct WalkPath {
    pub cost: WalkCost,
    pub dist_m: f32,
    pub climb_m: f32,
    pub descent_m: f32,
    pub stairs_up: u16,
    pub stairs_down: u16,
    pub lifts: u8,
    pub escalators: u8,
    pub unmapped_level_changes: u8,
    pub closed_m: f32,
    pub geometry: Vec<LatLon>,
    pub levels: Vec<Level2>,
    pub steps: Vec<PathStep>,
    pub covered: Vec<(u32, u32, Cover)>,
    #[serde(skip)]
    pub kerb: Vec<kerb::KerbPiece>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
pub enum Cover {
    Arcade,
    Passage,
    Underpass,
    Indoors,
}
impl Cover {
    pub fn of(kind: EdgeKind, flags: u16) -> Option<Cover> {
        if flags & EF_INDOOR != 0 || kind == EdgeKind::Corridor {
            Some(Cover::Indoors)
        } else if flags & EF_TUNNEL != 0 && flags & EF_COVERED != 0 {
            Some(Cover::Passage)
        } else if flags & EF_COVERED != 0 {
            Some(Cover::Arcade)
        } else if flags & EF_TUNNEL != 0 {
            Some(Cover::Underpass)
        } else {
            None
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Cover::Arcade => "arcade",
            Cover::Passage => "passage",
            Cover::Underpass => "underpass",
            Cover::Indoors => "indoors",
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
pub enum StepKind {
    Depart,
    Walk,
    Cross,
    StairsUp,
    StairsDown,
    EscalatorUp,
    EscalatorDown,
    Lift,
    RampUp,
    RampDown,
    Enter,
    Exit,
    Platform,
    Arrive,
}
#[derive(Clone, Debug, Serialize)]
pub struct PathStep {
    pub kind: StepKind,
    pub text: String,
    pub dist_m: f32,
    pub cost: WalkCost,
    pub name: String,
    pub level: Level2,
    pub to_level: Level2,
    pub from: u32,
    pub to: u32,
}
#[derive(Clone, Copy, Debug)]
pub struct IndexStats {
    pub grid_cell_m: f32,
    pub grid_cells: usize,
    pub grid_entries: usize,
    pub grid_bytes: usize,
    pub routing_nodes: usize,
    pub arcs: usize,
    pub net_bytes: usize,
    pub lift_nodes: usize,
    pub junctions: usize,
    pub search_states: usize,
}
impl WalkRouter {
    fn build_index(graph: &WalkGraph, release: bool) -> WalkIndex {
        let drop_pages = |both: bool| {
            if release {
                graph.edges.release();
                if both {
                    graph.geom.release();
                }
            }
        };
        let grid = index::Grid::build(graph, false);
        drop_pages(true);
        let net = net::Net::build(graph);
        drop_pages(true);
        let (crumbs, islands) = (
            index::Crumbs::from_flags(net.step_free_crumbs(graph).into_iter()),
            index::Crumbs::from_flags(net.islands(graph, None).into_iter()),
        );
        drop_pages(false);
        WalkIndex { nodes: graph.nodes.len() as u64, edges: graph.edges.len() as u64, grid, net, crumbs, islands }
    }
    pub fn new(graph: Arc<WalkGraph>) -> Self {
        let WalkIndex { grid, net, crumbs, islands, .. } = Self::build_index(&graph, false);
        WalkRouter { graph, grid, net, crumbs, islands, tiled: None, last_closed: Default::default() }
    }
    pub fn tiled(store: Arc<tiled::TiledStore>) -> Self {
        WalkRouter {
            graph: Arc::new(WalkGraph::default()),
            grid: index::Grid::empty(),
            net: net::Net::empty(),
            crumbs: index::Crumbs::default(),
            islands: index::Crumbs::default(),
            tiled: Some(store),
            last_closed: Default::default(),
        }
    }
    pub fn tiled_store(&self) -> Option<&Arc<tiled::TiledStore>> {
        self.tiled.as_ref()
    }
    pub fn index(graph: &WalkGraph) -> WalkIndex {
        Self::build_index(graph, true)
    }
    pub fn lifts(&self) -> (f32, Vec<f32>) {
        if let Some(store) = &self.tiled {
            return store.lifts.clone();
        }
        (self.net.lift_slack_m, self.net.lift_reach_m.to_vec())
    }
    pub fn with_index(graph: Arc<WalkGraph>, ix: WalkIndex) -> Option<Self> {
        if ix.nodes != graph.nodes.len() as u64 || ix.edges != graph.edges.len() as u64 {
            return None;
        }
        let WalkIndex { grid, mut net, crumbs, islands, .. } = ix;
        net.adopt();
        Some(WalkRouter { graph, grid, net, crumbs, islands, tiled: None, last_closed: Default::default() })
    }
    fn snap_k(&self, p: LatLon, opts: &SnapOptions, skip: Option<&index::Crumbs>, k: usize) -> Vec<Snap> {
        if let Some(store) = &self.tiled {
            return tiled::snap_k(store, p, opts, skip.is_some(), k);
        }
        let mut out = Vec::with_capacity(k.min(64) + 1);
        self.grid.nearest(&self.graph, &self.crumbs, skip, p, opts, k, &mut out);
        out
    }
    fn route_mode(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[(Snap, f32, f32)],
        p: &WalkProfile,
        w: bool,
        h: Option<&Heading>,
    ) -> Option<(usize, usize, WalkPath, f32)> {
        if let Some(store) = &self.tiled {
            let (i, j, legs, score) = tiled::route_between(store, f, t, p, w, h)?;
            return Some((i, j, tiled::build_path(store, &f[i].0, &t[j].0, p, &legs), score));
        }
        let (i, j, legs, score) = search::route_between(&self.graph, &self.net, f, t, p, w, h)?;
        Some((i, j, path::build(self, &f[i].0, &t[j].0, p, &legs), score))
    }
    pub fn graph(&self) -> &Arc<WalkGraph> {
        &self.graph
    }
    pub fn edge_basic(&self, e: u32) -> Option<(EdgeKind, u16, Level2)> {
        if let Some(store) = &self.tiled {
            let (t, i) = store.detail_for_edge(e)?;
            let ed = &t.edges[i];
            return Some((ed.kind, ed.flags, ed.level_a));
        }
        let ed = self.graph.edges.get(e as usize)?;
        Some((ed.kind, ed.flags, ed.level_a))
    }
    pub fn edge_way(&self, e: u32) -> u32 {
        if let Some(store) = &self.tiled {
            return store.detail_for_edge(e).map_or(0, |(t, i)| t.edge_way[i]);
        }
        self.graph.edge_way.get(e as usize).copied().unwrap_or(0)
    }
    pub fn edge_is_apart(&self, e: u32) -> bool {
        if let Some(store) = &self.tiled {
            return store.detail_for_edge(e).is_some_and(|(t, i)| t.is_apart(i));
        }
        let g = &*self.graph;
        g.attrs.fits(g)
            && g.edges.get(e as usize).is_some_and(|ed| {
                matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy)
                    && ed.flags & EF_HAS_SIDEWALK == 0
                    && g.attrs.edge(e) & EA_SIDEWALK_SEPARATE != 0
            })
    }
    pub fn edge_is_busy_carriageway(&self, e: u32) -> bool {
        if let Some(store) = &self.tiled {
            return store.detail_for_edge(e).is_some_and(|(t, i)| {
                t.edges[i].kind == EdgeKind::RoadBusy
                    || t.road_class(i) >= RC_TERTIARY
                    || t.edge_attr[i] & EA_SIDEWALK_SEPARATE != 0
            });
        }
        let g = &*self.graph;
        let attrs = g.attrs.fits(g).then_some(&g.attrs);
        g.edges.get(e as usize).is_some_and(|ed| {
            ed.kind == EdgeKind::RoadBusy
                || attrs.is_some_and(|a| a.road(e) >= RC_TERTIARY || a.edge(e) & EA_SIDEWALK_SEPARATE != 0)
        })
    }
    pub fn with_edge_geom<R>(&self, e: u32, f: impl FnOnce(&[LatLon]) -> R) -> R {
        if let Some(store) = &self.tiled {
            return match store.detail_for_edge(e) {
                Some((t, i)) => f(t.edge_geom(i)),
                None => f(&[]),
            };
        }
        if (e as usize) < self.graph.edges.len() {
            f(self.graph.edge_geom(e))
        } else {
            f(&[])
        }
    }
    pub fn snap(&self, p: LatLon, opts: &SnapOptions) -> Option<Snap> {
        self.snap_k(p, opts, None, 1).pop()
    }
    pub fn on_island(&self, edge: u32) -> bool {
        if let Some(store) = &self.tiled {
            return tiled::on_island(store, edge);
        }
        self.islands.contains(edge)
    }
    pub fn set_stops(&mut self, edges: &[u32]) {
        self.islands = index::Crumbs::from_flags(self.net.islands(&self.graph, Some(edges)).into_iter());
    }
    pub fn snap_mainland(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap> {
        self.snap_k(p, opts, Some(&self.islands), k)
    }
    pub fn snap_candidates(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap> {
        self.snap_k(p, opts, None, k)
    }
    pub fn usable(&self, edge: u32, profile: &WalkProfile) -> bool {
        if let Some(store) = &self.tiled {
            return tiled::usable(store, edge, profile);
        }
        let opts = SnapOptions { max_dist_m: 0.0, level: None, profile: Some(*profile), exclude_kinds: 0 };
        self.graph.edges.get(edge as usize).is_some_and(|ed| index::edge_allowed(edge, ed, &opts, &self.crumbs))
    }
    pub fn snap_at(&self, edge: u32, frac: f32) -> Snap {
        let frac = frac.clamp(0.0, 1.0);
        if let Some(store) = &self.tiled {
            return Snap { edge, frac, pos: tiled::point_on_edge(store, edge, frac), dist_m: 0.0 };
        }
        Snap { edge, frac, pos: path::point_on_edge(&self.graph, edge, frac), dist_m: 0.0 }
    }
    pub fn one_to_many(&self, f: &Snap, t: &[Snap], p: &WalkProfile, max_s: f32) -> Vec<Option<WalkCost>> {
        self.many_to_many(&[(*f, 0.0, 0.0)], t, p, max_s)
    }
    pub fn many_to_many(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[Snap],
        p: &WalkProfile,
        max_s: f32,
    ) -> Vec<Option<WalkCost>> {
        let speed = p.speed_mps.max(0.05);
        self.many_to_many_raw(f, t, p, max_s)
            .into_iter()
            .map(|r| r.filter(|r| walk_secs(r.1.var_m, r.1.fix_s, speed) <= max_s + 1e-3).map(|r| r.1))
            .collect()
    }
    pub fn many_to_many_raw(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[Snap],
        p: &WalkProfile,
        max_s: f32,
    ) -> Vec<Option<(usize, WalkCost, f32)>> {
        if let Some(store) = &self.tiled {
            return tiled::many_to_many_mode(store, f, t, p, max_s, false);
        }
        search::many_to_many_raw(&self.graph, &self.net, f, t, p, max_s)
    }
    pub fn many_to_many_raw_loaded(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[Snap],
        p: &WalkProfile,
        max_s: f32,
    ) -> Vec<Option<(usize, WalkCost, f32)>> {
        if let Some(store) = &self.tiled {
            return tiled::many_to_many_raw_loaded(store, f, t, p, max_s);
        }
        search::many_to_many_raw(&self.graph, &self.net, f, t, p, max_s)
    }
    pub fn shortest_cost_one(
        &self,
        f: &[(Snap, f32, f32)],
        target: &Snap,
        p: &WalkProfile,
        max_s: f32,
        walked: bool,
    ) -> Option<(usize, WalkCost, f32)> {
        if let Some(store) = &self.tiled {
            return tiled::shortest_cost_one(store, f, target, p, max_s, walked);
        }
        let mut r = search::many_to_many_mode(&self.graph, &self.net, f, std::slice::from_ref(target), p, max_s, walked);
        r.pop().flatten()
    }
    pub fn shortest_cost_many(
        &self,
        f: &[(Snap, f32, f32)],
        targets: &[Snap],
        p: &WalkProfile,
        max_s: f32,
        walked: bool,
    ) -> Vec<Option<(usize, WalkCost, f32)>> {
        if let Some(store) = &self.tiled {
            return tiled::shortest_cost_many(store, f, targets, p, max_s, walked);
        }
        search::many_to_many_mode(&self.graph, &self.net, f, targets, p, max_s, walked)
    }
    pub fn arcs_at(&self, node: u32) -> Vec<(u32, u32, u32, u8, f32, u8)> {
        (0..self.net.n)
            .filter(|&r| self.net.orig_node(r) == node)
            .flat_map(|r| {
                self.net.arcs[self.net.out(r)]
                    .iter()
                    .map(move |a| (r, self.net.orig_node(a.head), a.edge(), a.cls, a.len_m, a.head_block & 7))
            })
            .collect()
    }
    pub fn route_between(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[(Snap, f32, f32)],
        p: &WalkProfile,
    ) -> Option<(usize, usize, WalkPath, f32)> {
        self.route_mode(f, t, p, false, None)
    }
    pub fn route_between_heading(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[(Snap, f32, f32)],
        p: &WalkProfile,
        h: Option<&Heading>,
    ) -> Option<(usize, usize, WalkPath, f32)> {
        self.route_mode(f, t, p, false, h)
    }
    pub fn quickest_between(
        &self,
        froms: &[(Snap, f32, f32)],
        tos: &[(Snap, f32, f32)],
        profile: &WalkProfile,
    ) -> Option<(usize, usize, WalkPath, f32)> {
        let plain = |v: &[(Snap, f32, f32)]| v.iter().map(|&(s, m, _)| (s, m, 0.0)).collect::<Vec<_>>();
        self.route_mode(&plain(froms), &plain(tos), profile, true, None)
    }
    pub fn closed_ways(&self, at: Option<WalkTime>) -> Arc<[u32]> {
        if let Some(store) = &self.tiled {
            return store.closed_ways(at);
        }
        let Some(t) = at else { return Arc::from([]) };
        if let Some((lt, ways)) = &*self.last_closed.lock().unwrap_or_else(|e| e.into_inner()) {
            if *lt == t {
                return ways.clone();
            }
        }
        let ways: Arc<[u32]> = self.net.closed_ways(at).into();
        *self.last_closed.lock().unwrap_or_else(|e| e.into_inner()) = Some((t, ways.clone()));
        ways
    }
    pub fn closed_among(&self, ways: &[u32], at: Option<WalkTime>) -> Vec<u32> {
        if let Some(store) = &self.tiled {
            return store.closed_among(ways, at);
        }
        self.net.closed_among(ways, at)
    }
    pub fn hours_in_bbox(&self, bb: &BBox) -> Option<Vec<u32>> {
        self.tiled.as_ref().map(|store| store.hours_in_bbox(bb))
    }
    pub fn hours_within(&self, f: &[(Snap, f32, f32)], t: &[Snap], p: &WalkProfile, max_s: f32) -> Vec<u32> {
        if let Some(store) = &self.tiled {
            return tiled::hours_within(store, f, t, p, max_s);
        }
        search::hours_within(&self.graph, &self.net, f, t, p, max_s)
    }
    pub fn quickest_many(
        &self,
        froms: &[(Snap, f32, f32)],
        targets: &[Snap],
        profile: &WalkProfile,
        max_time_s: f32,
    ) -> Vec<Option<(usize, WalkCost)>> {
        let (f, speed): (Vec<_>, f32) =
            (froms.iter().map(|&(s, m, _)| (s, m, 0.0)).collect(), profile.speed_mps.max(0.05));
        let raw = if let Some(store) = &self.tiled {
            tiled::many_to_many_mode(store, &f, targets, profile, max_time_s, true)
        } else {
            search::many_to_many_mode(&self.graph, &self.net, &f, targets, profile, max_time_s, true)
        };
        raw.into_iter()
            .map(|r| r.filter(|r| walk_secs(r.1.var_m, r.1.fix_s, speed) <= max_time_s + 0.5).map(|r| (r.0, r.1)))
            .collect()
    }
    pub fn route(&self, f: &Snap, t: &Snap, p: &WalkProfile) -> Option<WalkPath> {
        if let Some(store) = &self.tiled {
            return tiled::route_between(store, &[(*f, 0.0, 0.0)], &[(*t, 0.0, 0.0)], p, false, None)
                .map(|(_, _, l, _)| tiled::build_path(store, f, t, p, &l));
        }
        search::route(&self.graph, &self.net, f, t, p).map(|l| path::build(self, f, t, p, &l))
    }
    pub fn route_edges(&self, from: &Snap, to: &Snap, p: &WalkProfile) -> Option<Vec<(u32, f32, f32)>> {
        if let Some(store) = &self.tiled {
            return tiled::route_between(store, &[(*from, 0.0, 0.0)], &[(*to, 0.0, 0.0)], p, false, None)
                .map(|(_, _, l, _)| l.iter().filter(|l| l.edge != net::NO_EDGE).map(|l| (l.edge, l.f0, l.f1)).collect());
        }
        search::route(&self.graph, &self.net, from, to, p)
            .map(|l| l.iter().filter(|l| l.edge != net::NO_EDGE).map(|l| (l.edge, l.f0, l.f1)).collect())
    }
    pub fn transition(&self, node: u32, e_in: u32, e_out: u32) -> (f32, f32, bool) {
        self.net.transition(&self.graph, node, e_in, e_out)
    }
    pub fn edges_in(&self, bbox: &BBox) -> Vec<u32> {
        if let Some(store) = &self.tiled {
            return tiled::edges_in(store, bbox);
        }
        self.grid.edges_in(&self.graph, bbox)
    }
    pub fn level_joins(&self) -> &[LevelJoin] {
        self.net.level_joins()
    }
    pub fn components(&self, profile: &WalkProfile) -> Vec<u32> {
        self.net.components(&self.graph, profile)
    }
    pub fn upside_down_edges(&self) -> &[u32] {
        &self.net.flipped
    }
    pub fn index_stats(&self) -> IndexStats {
        IndexStats {
            grid_cell_m: self.grid.cell,
            grid_cells: self.grid.nx as usize * self.grid.ny as usize,
            grid_entries: self.grid.items.len(),
            grid_bytes: self.grid.heap_bytes() + self.crumbs.heap_bytes() + self.islands.heap_bytes(),
            routing_nodes: self.net.n as usize,
            arcs: self.net.arcs.len(),
            net_bytes: self.net.heap_bytes(),
            lift_nodes: self.net.n_lift_nodes as usize,
            junctions: self.net.jun.len(),
            search_states: self.net.ns as usize,
        }
    }
}

/// Offsets carriageway stretches of a drawn walk from road centreline to the kerb/sidewalk edge.
pub mod kerb {
    use crate::net::rules;
    use kante_core::*;
    cdef!(pub f32; CROSS_M = 30.0, MIN_RUN_M = 8.0);
    cdef!(pub f64; SIDE_M = 1.5, SWITCH_SEG_M = 20.0);
    #[derive(Clone, Copy, Debug, PartialEq)]
    pub struct KerbPiece {
        pub v0: u32,
        pub v1: u32,
        pub left_m: f32,
        pub right_m: f32,
        pub pref: i8,
        pub fixed: bool,
        pub cross_end: bool,
        pub len_m: f32,
    }
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn piece_raw(
        ed: &WalkEdge,
        road: u8,
        k: u8,
        rev: bool,
        v0: u32,
        v1: u32,
        len_m: f32,
        cross_end: bool,
    ) -> Option<KerbPiece> {
        if !matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) || ed.flags & (EF_INDOOR | EF_AREA) != 0 {
            return None;
        }
        let by_size = match road {
            RC_MINOR => 5.0,
            RC_TERTIARY => 6.5,
            RC_SECONDARY => 7.0,
            RC_PRIMARY => 7.5,
            RC_TRUNK => 8.0,
            _ => return None,
        };
        let tagged_w = ((k & KB_WIDTH) >> KB_WIDTH_SHIFT) as f32;
        let (half, tagged) = ((if tagged_w > 0.0 { tagged_w } else { by_size }) / 2.0, k & KB_TAGGED != 0);
        let (mut l, mut r) = (k & KB_LEFT != 0, k & KB_RIGHT != 0);
        if rev {
            std::mem::swap(&mut l, &mut r);
        }
        let at = |has: bool| {
            (if has {
                half + 1.0
            } else if tagged {
                half - 0.5
            } else {
                half
            })
            .clamp(1.5, 8.0)
        };
        Some(KerbPiece {
            v0,
            v1,
            left_m: at(l),
            right_m: at(r),
            pref: i8::from(l) - i8::from(r),
            fixed: (k & KB_NO_GUESS != 0 && l == r) || ed.flags & (EF_TUNNEL | EF_COVERED) != 0,
            cross_end,
            len_m,
        })
    }
    pub(crate) fn piece(
        g: &WalkGraph,
        e: u32,
        rev: bool,
        v0: u32,
        v1: u32,
        len_m: f32,
        cross_end: bool,
    ) -> Option<KerbPiece> {
        piece_raw(&g.edges[e as usize], g.attrs.road(e), g.attrs.kerb(e), rev, v0, v1, len_m, cross_end)
    }
    type Xy = (f64, f64);
    fn sub(a: Xy, b: Xy) -> Xy {
        (a.0 - b.0, a.1 - b.1)
    }
    fn len(a: Xy) -> f64 {
        a.0.hypot(a.1)
    }
    fn dot(a: Xy, b: Xy) -> f64 {
        a.0 * b.0 + a.1 * b.1
    }
    fn cross(a: Xy, b: Xy) -> f64 {
        a.0 * b.1 - a.1 * b.0
    }
    fn left_normal(d: Xy) -> Xy {
        (-d.1 / len(d), d.0 / len(d))
    }
    pub fn apply(geometry: &mut [LatLon], pieces: &[KerbPiece], shift: u32, path_end: u32, pinned: &[u32]) -> bool {
        let n = geometry.len();
        if n < 3 || pieces.is_empty() || rules::on() & rules::KERB == 0 {
            return false;
        }
        let frame = LocalFrame::new(geometry[0]);
        let xy: Vec<Xy> = geometry.iter().map(|&p| frame.xy(p)).collect();
        let fixed_ends: Vec<usize> = pieces
            .iter()
            .filter(|p| p.fixed)
            .flat_map(|p| [(p.v0 + shift) as usize, (p.v1 + shift) as usize])
            .collect();
        let fixed_at = |v: usize| v == 0 || v + 1 == n || pinned.contains(&(v as u32)) || fixed_ends.contains(&v);
        let (mut moved, mut i) = (Vec::new(), 0);
        while let Some(start) = (i..pieces.len()).find(|&k| !pieces[k].fixed) {
            let mut j = start;
            while j + 1 < pieces.len() && !pieces[j + 1].fixed && pieces[j + 1].v0 == pieces[j].v1 {
                j += 1;
            }
            let (run, first, last) =
                (&pieces[start..=j], (pieces[start].v0 + shift) as usize, (pieces[j].v1 + shift) as usize);
            i = j + 1;
            if run.iter().map(|p| p.len_m).sum::<f32>() < MIN_RUN_M || last >= n || first >= last {
                continue;
            }
            let seg = |s: usize| sub(xy[s + 1], xy[s]);
            let dir = |k: usize| (k..last).chain((first..k).rev()).map(seg).find(|d| len(*d) > 0.01);
            let dir_back = |k: usize| (first..=k).rev().chain(k + 1..last).map(seg).find(|d| len(*d) > 0.01);
            let beside = |p: Xy, at: usize, s: usize| dir(s).map_or(0.0, |d| cross(d, sub(p, xy[at])) / len(d));
            let side = |off: f64| {
                if off > SIDE_M {
                    1i8
                } else if off < -SIDE_M {
                    -1
                } else {
                    0
                }
            };
            let entry_off = if first > 0 && !fixed_at(first) { beside(xy[first - 1], first, first) } else { 0.0 };
            let exit_off = if last + 1 < n && !fixed_at(last) {
                beside(xy[last + 1], last, last.saturating_sub(1).max(first))
            } else {
                0.0
            };
            let crossable =
                |v: usize| v > first && v < last && len(seg(v - 1)) <= SWITCH_SEG_M && len(seg(v)) <= SWITCH_SEG_M;
            let (mut subs, mut s0) = (Vec::new(), 0);
            for (k, p) in run.iter().enumerate() {
                if (p.cross_end && crossable((p.v1 + shift) as usize)) || k + 1 == run.len() {
                    subs.push((s0, k));
                    s0 = k + 1;
                }
            }
            let (m, mut best, mut from) = (subs.len(), vec![[0f64; 2]; subs.len()], vec![[0usize; 2]; subs.len()]);
            for (si, &(a, b)) in subs.iter().enumerate() {
                let mut c = [0f64; 2];
                for p in &run[a..=b] {
                    if p.pref != 0 {
                        c[usize::from(p.pref > 0)] += p.len_m as f64;
                    }
                    let (p0, p1) = ((p.v0 + shift) as usize, (p.v1 + shift) as usize);
                    for k in (p0 + 1..=p1).filter(|&k| k < last && !(k == p1 && p.cross_end && crossable(k))) {
                        let (din, dout) = (seg(k - 1), seg(k));
                        if len(din) >= 0.01 && len(dout) >= 0.01 {
                            let t = cross(din, dout).atan2(dot(din, dout));
                            (c[0], c[1]) = (c[0] - p.left_m as f64 * t, c[1] + p.right_m as f64 * t);
                        }
                    }
                }
                for (cond, off) in [(si == 0, entry_off), (si + 1 == m, exit_off)] {
                    if cond && side(off) != 0 {
                        c[usize::from(side(off) > 0)] += CROSS_M as f64;
                    }
                }
                if si == 0 {
                    best[0] = c;
                } else {
                    for s in 0..2 {
                        let (stay, swap) = (best[si - 1][s], best[si - 1][1 - s] + CROSS_M as f64);
                        (best[si][s], from[si][s]) = if stay <= swap { (stay + c[s], s) } else { (swap + c[s], 1 - s) };
                    }
                }
            }
            let mut chosen = vec![0usize; m];
            chosen[m - 1] = usize::from(best[m - 1][0] > best[m - 1][1]);
            for si in (1..m).rev() {
                chosen[si - 1] = from[si][chosen[si]];
            }
            let sign: Vec<f64> = subs
                .iter()
                .enumerate()
                .flat_map(|(si, &(a, b))| {
                    let c = chosen[si];
                    (a..=b).map(move |k| if c == 0 { run[k].left_m as f64 } else { -(run[k].right_m as f64) })
                })
                .collect();
            let piece_of_seg =
                |s: usize| run.iter().position(|p| s >= (p.v0 + shift) as usize && s < (p.v1 + shift) as usize);
            let (mut at, mut on_line) = (xy[first..=last].to_vec(), Vec::new());
            for (k, &pt_k) in xy.iter().enumerate().take(last + 1).skip(first) {
                if fixed_at(k) {
                    continue;
                }
                let (oin, oout) = (
                    (k > first).then(|| piece_of_seg(k - 1).map(|p| sign[p])).flatten(),
                    (k < last).then(|| piece_of_seg(k).map(|p| sign[p])).flatten(),
                );
                let mut o = match (oin, oout) {
                    (Some(a), Some(b)) if a.signum() != b.signum() => {
                        on_line.push(k);
                        continue;
                    }
                    (Some(a), Some(b)) => (a + b) / 2.0,
                    (Some(a), None) | (None, Some(a)) => a,
                    (None, None) => continue,
                };
                for (end, off, walk_end) in
                    [(first, entry_off, first <= shift as usize), (last, exit_off, last >= path_end as usize)]
                {
                    if k == end && walk_end && off.abs() > 0.05 && off.signum() == o.signum() && off.abs() < o.abs() {
                        o = off;
                    }
                }
                let d = match ((k > first).then(|| dir_back(k - 1)).flatten(), (k < last).then(|| dir(k)).flatten()) {
                    (Some(a), Some(b)) => {
                        let (na, nb) = (left_normal(a), left_normal(b));
                        let mid = (na.0 + nb.0, na.1 + nb.1);
                        let cos = if len(mid) > 1e-6 { dot(mid, na) / len(mid) } else { 0.0 };
                        if cos < 0.25 {
                            (nb.0 * o, nb.1 * o)
                        } else {
                            let reach = (o.abs() / cos).min(2.0 * o.abs()).min(o.abs().max(len(a).min(len(b))))
                                * o.signum()
                                / len(mid);
                            (mid.0 * reach, mid.1 * reach)
                        }
                    }
                    (Some(a), None) | (None, Some(a)) => (left_normal(a).0 * o, left_normal(a).1 * o),
                    (None, None) => continue,
                };
                at[k - first] = (pt_k.0 + d.0, pt_k.1 + d.1);
            }
            for _ in 0..=last - first {
                let mut again = false;
                for k in first..last {
                    let ((a, b), keep) = ((k - first, k + 1 - first), |v: usize| fixed_at(v) || on_line.contains(&v));
                    if dot(sub(at[b], at[a]), seg(k)) < -1e-9 && !keep(k) && !keep(k + 1) {
                        let mid = ((at[a].0 + at[b].0) / 2.0, (at[a].1 + at[b].1) / 2.0);
                        (at[a], at[b], again) = (mid, mid, true);
                    }
                }
                if !again {
                    break;
                }
            }
            moved.extend((first..=last).filter(|&k| at[k - first] != xy[k]).map(|k| (k, at[k - first])));
        }
        for &(k, p) in &moved {
            geometry[k] = frame.ll(p);
        }
        !moved.is_empty()
    }
}

/// Turns search legs into a [`WalkPath`] (geometry, levels, totals, covered stretches, kerbs, steps).
pub(crate) mod path {
    use crate::{
        net::{steps_as_ramp, C_KIND, K_BOARD, K_JUMP, NO_EDGE},
        search::Leg,
        steps, told_level, Cover, WalkCost, WalkPath, WalkRouter,
    };
    use kante_core::{geo::polyline, *};
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) enum Dir {
        Up,
        Down,
        Unknown,
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) enum Cat {
        Walk,
        Platform,
        Cross,
        Stairs(Dir),
        Ramp(Dir),
        Escalator(Dir),
        Walkway,
        Lift,
        Jump,
    }
    #[derive(Clone, Debug)]
    pub(crate) struct Piece {
        pub cat: Cat,
        pub edge: u32,
        pub cls: u8,
        pub kind: EdgeKind,
        pub flags: u16,
        pub name: u32,
        pub dist: f32,
        pub cost: WalkCost,
        pub l0: Level2,
        pub l1: Level2,
        pub v0: u32,
        pub v1: u32,
        pub end_node: u32,
        pub steps: f32,
        pub rev: bool,
    }
    fn level_at(ed: &WalkEdge, f: f32) -> Level2 {
        if ed.level_a == ed.level_b || f <= 0.0 {
            ed.level_a
        } else if f >= 1.0 {
            ed.level_b
        } else if ed.level_a == LEVEL_NONE || ed.level_b == LEVEL_NONE {
            LEVEL_NONE
        } else if f < 0.5 {
            ed.level_a
        } else {
            ed.level_b
        }
    }
    pub(crate) trait DetailSource {
        fn edge_view(&self, e: u32) -> WalkEdge;
        fn edge_geom(&self, e: u32) -> &[LatLon];
        fn edge_way(&self, e: u32) -> u32;
        fn edge_name(&self, e: u32) -> &str;
        fn edge_slope(&self, e: u32) -> Option<slope::EdgeSlope>;
        fn kerb_piece(&self, e: u32, rev: bool, v0: u32, v1: u32, len_m: f32, cross_end: bool) -> Option<crate::kerb::KerbPiece>;
        fn node_flag(&self, node: u32) -> u8;
        fn visit_incident_edges(&self, node: u32, f: impl FnMut(u32) -> bool) -> bool;
    }
    struct FullDetailView<'a> {
        g: &'a WalkGraph,
        net: &'a crate::net::Net,
    }
    impl DetailSource for FullDetailView<'_> {
        fn edge_view(&self, e: u32) -> WalkEdge {
            self.net.edge_view(self.g, e)
        }
        fn edge_geom(&self, e: u32) -> &[LatLon] {
            self.g.edge_geom(e)
        }
        fn edge_way(&self, e: u32) -> u32 {
            self.g.edge_way.get(e as usize).copied().unwrap_or(0)
        }
        fn edge_name(&self, e: u32) -> &str {
            self.g.edge_name(e)
        }
        fn edge_slope(&self, e: u32) -> Option<slope::EdgeSlope> {
            (self.g.slopes.len() == self.g.edges.len()).then(|| self.g.slopes.get(e as usize))
        }
        fn kerb_piece(&self, e: u32, rev: bool, v0: u32, v1: u32, len_m: f32, cross_end: bool) -> Option<crate::kerb::KerbPiece> {
            if self.g.attrs.kerb.len() != self.g.edges.len() {
                return None;
            }
            crate::kerb::piece(self.g, e, rev, v0, v1, len_m, cross_end)
        }
        fn node_flag(&self, node: u32) -> u8 {
            self.g.node_flags.get(node as usize).copied().unwrap_or(0)
        }
        fn visit_incident_edges(&self, node: u32, f: impl FnMut(u32) -> bool) -> bool {
            self.net.visit_incident_edges(node, f)
        }
    }
    fn edge_slice(pts: &[LatLon], f0: f32, f1: f32, cum: &mut Vec<f32>, out: &mut Vec<(LatLon, f32)>) {
        let start = out.len();
        if pts.len() < 2 {
            let p = pts.first().copied().unwrap_or(LatLon::NONE);
            return out.extend([(p, f0), (p, f1)]);
        }
        cum.clear();
        cum.push(0.0);
        for w in pts.windows(2) {
            cum.push(cum[cum.len() - 1] + w[0].dist_m(&w[1]));
        }
        let (total, lo, hi) = (cum[cum.len() - 1], f0.min(f1), f0.max(f1));
        if total <= 0.0 {
            out.extend([(pts[0], lo), (pts[pts.len() - 1], hi)]);
        } else {
            out.push((polyline::point_at(pts, cum, lo * total), lo));
            out.extend(
                (1..pts.len() - 1).map(|i| (pts[i], cum[i] / total)).filter(|&(_, f)| f > lo + 1e-6 && f < hi - 1e-6),
            );
            out.push((polyline::point_at(pts, cum, hi * total), hi));
        }
        if f0 > f1 {
            out[start..].reverse();
        }
    }
    pub(crate) fn point_on_edge(g: &WalkGraph, e: u32, f: f32) -> LatLon {
        let pts = g.edge_geom(e);
        if pts.len() < 2 || f <= 0.0 {
            return pts.first().copied().unwrap_or(LatLon::NONE);
        }
        if f >= 1.0 {
            return pts[pts.len() - 1];
        }
        let cum = polyline::cum_m(pts);
        polyline::point_at(pts, &cum, f * cum[cum.len() - 1])
    }
    fn vertical_dir(ed: &WalkEdge, rev: bool, l0: Level2, l1: Level2) -> Dir {
        if ed.flags & EF_UP_AB != 0 {
            if rev {
                Dir::Down
            } else {
                Dir::Up
            }
        } else if ed.flags & EF_UP_BA != 0 {
            if rev {
                Dir::Up
            } else {
                Dir::Down
            }
        } else if l0 != LEVEL_NONE && l1 != LEVEL_NONE && l0 != l1 {
            if l1 > l0 {
                Dir::Up
            } else {
                Dir::Down
            }
        } else {
            Dir::Unknown
        }
    }
    pub(crate) fn build(r: &WalkRouter, from: &Snap, to: &Snap, profile: &WalkProfile, legs: &[Leg]) -> WalkPath {
        build_with(&FullDetailView { g: &**r.graph(), net: &r.net }, from, to, profile, legs)
    }
    pub(crate) fn build_with<D: DetailSource>(
        src: &D,
        from: &Snap,
        to: &Snap,
        profile: &WalkProfile,
        legs: &[Leg],
    ) -> WalkPath {
        let ((mut geometry, mut levels), (mut pieces, mut cum, mut pts)) =
            ((vec![from.pos], vec![LEVEL_NONE]), (Vec::with_capacity(legs.len()), Vec::new(), Vec::new()));
        let (mut cost, mut dist_m, mut up, mut down, mut climb_m, mut descent_m) =
            (WalkCost::default(), 0f32, 0f32, 0f32, 0f32, 0f32);
        let mut names = vec![String::new()];
        let mut intern_name = |s: &str| -> u32 {
            if s.is_empty() {
                return 0;
            }
            if let Some(i) = names.iter().position(|x| x == s) {
                return i as u32;
            }
            names.push(s.to_owned());
            (names.len() - 1) as u32
        };
        for leg in legs {
            (cost.var_m, cost.fix_s) = (cost.var_m + leg.var_m, cost.fix_s + leg.fix_s);
            let leg_cost = WalkCost { var_m: leg.var_m, fix_s: leg.fix_s };
            if leg.edge == NO_EDGE {
                let (v0, jump) = (geometry.len() as u32 - 1, leg.cls & C_KIND == K_JUMP);
                if jump || leg.cls & C_KIND == K_BOARD {
                    geometry.push(geometry[v0 as usize]);
                    levels.push(LEVEL_NONE);
                }
                pieces.push(Piece {
                    cat: if jump { Cat::Jump } else { Cat::Lift },
                    edge: NO_EDGE,
                    cls: leg.cls,
                    kind: EdgeKind::Lift,
                    flags: 0,
                    name: 0,
                    dist: 0.0,
                    cost: leg_cost,
                    l0: LEVEL_NONE,
                    l1: LEVEL_NONE,
                    v0,
                    v1: geometry.len() as u32 - 1,
                    end_node: leg.end_node,
                    steps: 0.0,
                    rev: false,
                });
                continue;
            }
            let (ed, rev, scale, d) =
                (&src.edge_view(leg.edge), leg.f0 > leg.f1, (leg.f1 - leg.f0).abs(), leg.len_m);
            dist_m += d;
            if let Some(sl) = src.edge_slope(leg.edge) {
                let (u, dn) = sl.climb(rev);
                (climb_m, descent_m) = (climb_m + u * scale, descent_m + dn * scale);
            }
            pts.clear();
            edge_slice(src.edge_geom(leg.edge), leg.f0, leg.f1, &mut cum, &mut pts);
            let v0 = geometry.len() as u32 - 1;
            for (i, &(p, f)) in pts.iter().enumerate() {
                let l = level_at(ed, f);
                if i == 0 {
                    if levels[v0 as usize] == LEVEL_NONE {
                        levels[v0 as usize] = l;
                    }
                } else {
                    geometry.push(p);
                    levels.push(l);
                }
            }
            let (v1, l0, l1, mut steps_n) =
                (geometry.len() as u32 - 1, level_at(ed, leg.f0), level_at(ed, leg.f1), 0f32);
            let mut cat = match ed.kind {
                EdgeKind::Steps => {
                    let dir = vertical_dir(ed, rev, l0, l1);
                    if steps_as_ramp(profile, ed.flags & EF_RAMP != 0) {
                        Cat::Ramp(dir)
                    } else {
                        steps_n = ed.steps as f32 * scale;
                        if dir == Dir::Down {
                            down += steps_n;
                        } else {
                            up += steps_n;
                        }
                        Cat::Stairs(dir)
                    }
                }
                EdgeKind::Escalator => match vertical_dir(ed, rev, l0, l1) {
                    Dir::Unknown => Cat::Walkway,
                    dir => Cat::Escalator(dir),
                },
                EdgeKind::Lift => Cat::Lift,
                EdgeKind::Crossing => Cat::Cross,
                EdgeKind::Platform => Cat::Platform,
                _ => Cat::Walk,
            };
            if cat == Cat::Walk && ed.level_a != LEVEL_NONE && ed.level_b != LEVEL_NONE && ed.level_a != ed.level_b {
                cat = Cat::Ramp(if (ed.level_b > ed.level_a) != rev { Dir::Up } else { Dir::Down });
            }
            let name = intern_name(src.edge_name(leg.edge));
            pieces.push(Piece {
                cat,
                edge: leg.edge,
                cls: leg.cls,
                kind: ed.kind,
                flags: ed.flags,
                name,
                dist: d,
                cost: leg_cost,
                l0,
                l1,
                v0,
                v1,
                end_node: leg.end_node,
                steps: steps_n,
                rev,
            });
        }
        let last = geometry.len() - 1;
        if !to.pos.is_none() && geometry[last].dist_m(&to.pos) < 5.0 {
            geometry[last] = to.pos;
        }
        let (n, mut jumps, mut i) = (pieces.len(), 0u32, 0);
        for k in 0..n {
            if pieces[k].cat == Cat::Jump {
                jumps += 1;
                (pieces[k].l0, pieces[k].l1) = (
                    if k > 0 { pieces[k - 1].l1 } else { LEVEL_NONE },
                    if k + 1 < n { pieces[k + 1].l0 } else { LEVEL_NONE },
                );
            }
        }
        while let Some(start) = (i..n).find(|&k| pieces[k].cat == Cat::Lift) {
            let mut j = start;
            while j + 1 < n && pieces[j + 1].cat == Cat::Lift {
                j += 1;
            }
            let mut l0 = pieces[start..=j].iter().find(|p| p.edge != NO_EDGE).map_or(LEVEL_NONE, |p| p.l0);
            let mut l1 = pieces[start..=j].iter().rev().find(|p| p.edge != NO_EDGE).map_or(LEVEL_NONE, |p| p.l1);
            if l0 == LEVEL_NONE && start > 0 {
                l0 = pieces[start - 1].l1;
            }
            if l1 == LEVEL_NONE && j + 1 < n {
                l1 = pieces[j + 1].l0;
            }
            for p in &mut pieces[start..=j] {
                (p.l0, p.l1) = (l0, l1);
            }
            let (va, vb) = (pieces[start].v0 as usize, pieces[j].v1 as usize);
            if l0 != LEVEL_NONE {
                levels[va] = l0;
            }
            if vb > va && l1 != LEVEL_NONE {
                levels[va + 1..=vb].fill(l1);
            }
            i = j + 1;
        }
        for (l, p) in levels.iter_mut().zip(&geometry) {
            *l = told_level(*p, *l);
        }
        for p in &mut pieces {
            let was = (p.l0, p.l1);
            (p.l0, p.l1) = (told_level(geometry[p.v0 as usize], p.l0), told_level(geometry[p.v1 as usize], p.l1));
            // (what lies on one level after all is no ramp)
            if was != (p.l0, p.l1) && p.l0 == p.l1 && p.kind != EdgeKind::Steps && matches!(p.cat, Cat::Ramp(_)) {
                p.cat = Cat::Walk;
            }
        }
        let runs = |pred: fn(&Cat) -> bool| -> u8 {
            pieces
                .iter()
                .fold((0u32, false), |(c, prev), p| (c + u32::from(pred(&p.cat) && !prev), pred(&p.cat)))
                .0
                .min(255) as u8
        };
        let steps = steps::build_with(src, &names, &geometry, &levels, &pieces);
        let mut covered: Vec<(u32, u32, Cover)> = Vec::new();
        for p in pieces.iter().filter(|p| p.edge != NO_EDGE && p.v1 > p.v0) {
            let Some(c) = Cover::of(p.kind, p.flags) else { continue };
            match covered.last_mut() {
                Some(last) if last.2 == c && last.1 == p.v0 => last.1 = p.v1,
                _ => covered.push((p.v0, p.v1, c)),
            }
        }
        let kerb = pieces
            .iter()
            .filter(|p| p.edge != NO_EDGE && p.v1 > p.v0)
            .filter_map(|p| {
                let cross_end = src.node_flag(p.end_node) & (NF_CROSSING | NF_CROSSING_SIGNALS) != 0;
                src.kerb_piece(p.edge, p.rev, p.v0, p.v1, p.dist, cross_end)
            })
            .collect();
        WalkPath {
            cost,
            dist_m,
            climb_m,
            descent_m,
            stairs_up: up.round() as u16,
            stairs_down: down.round() as u16,
            lifts: runs(|c| *c == Cat::Lift),
            escalators: runs(|c| matches!(c, Cat::Escalator(_) | Cat::Walkway)),
            unmapped_level_changes: jumps.min(255) as u8,
            closed_m: legs.iter().map(|l| l.closed_m).sum(),
            geometry,
            levels,
            steps,
            covered,
            kerb,
        }
    }
}

/// Turn-by-turn instruction grouping and wording.
pub(crate) mod steps {
    use crate::{
        net::{lvl0, C_X, C_Y, NO_EDGE, NO_NODE},
        path::{Cat, DetailSource, Dir, Piece},
        PathStep, StepKind, WalkCost,
    };
    use kante_core::{
        geo::{compass8, polyline},
        *,
    };
    cdef!(f32; FOLD_M = 8.0, END_FOLD_M = 5.0, ABSORB_M = 25.0, SPLIT_TURN_DEG = 45.0, SAY_TURN_DEG = 35.0, LOOK_M = 10.0, FLICKER_M = 12.0);
    #[derive(Clone, Copy, PartialEq, Debug)]
    enum Ev {
        None,
        Enter { door: bool, tunnel: bool },
        Exit { tunnel: bool },
    }
    #[derive(Clone, Copy, Debug)]
    struct Group {
        cat: Cat,
        p0: usize,
        p1: usize,
    }
    struct Ctx<'a, D: DetailSource> {
        src: &'a D,
        names: &'a [String],
        geom: &'a [LatLon],
        pieces: &'a [Piece],
        cum: Vec<f32>,
        ev: Vec<Ev>,
    }
    fn inside(p: &Piece) -> bool {
        p.flags & EF_INDOOR != 0 || p.kind == EdgeKind::Corridor
    }
    pub(crate) fn fmt_level(l: Level2) -> String {
        let a = (l as i32).abs();
        let s = if a % 2 == 0 { format!("{}", a / 2) } else { format!("{}.5", a / 2) };
        if l < 0 {
            format!("\u{2212}{s}")
        } else {
            s
        }
    }
    pub(crate) fn level_name(l: Level2) -> String {
        if l == 0 {
            "ground level".into()
        } else {
            format!("level {}", fmt_level(l))
        }
    }
    pub(crate) fn fmt_dist(d: f32) -> String {
        let m = if d < 20.0 {
            d.round().max(1.0)
        } else if d < 100.0 {
            (d / 5.0).round() * 5.0
        } else {
            (d / 10.0).round() * 10.0
        };
        format!("{} m", m as i32)
    }
    fn turn_phrase(angle: f32) -> Option<&'static str> {
        let a = angle.abs();
        if a < SAY_TURN_DEG {
            return None;
        }
        let idx = if a < 60.0 {
            0
        } else if a <= 135.0 {
            2
        } else {
            4
        } + usize::from(angle <= 0.0);
        Some(["Bear right", "Bear left", "Turn right", "Turn left", "Turn sharp right", "Turn sharp left"][idx])
    }
    fn with_turn(turn: Option<&'static str>, base: String) -> String {
        let Some(t) = turn else { return base };
        let mut c = base.chars();
        c.next().map_or_else(|| t.into(), |f| format!("{t} and {}{}", f.to_lowercase(), c.as_str()))
    }
    fn compass_word(bearing: f32) -> &'static str {
        match compass8(bearing) {
            "N" => "north",
            "NE" => "north-east",
            "E" => "east",
            "SE" => "south-east",
            "S" => "south",
            "SW" => "south-west",
            "W" => "west",
            _ => "north-west",
        }
    }
    #[allow(clippy::too_many_arguments)]
    fn mk_step(
        kind: StepKind,
        text: String,
        dist_m: f32,
        cost: WalkCost,
        name: String,
        level: Level2,
        to_level: Level2,
        from: u32,
        to: u32,
    ) -> PathStep {
        PathStep { kind, text, dist_m, cost, name, level, to_level, from, to }
    }
    impl<'a, D: DetailSource> Ctx<'a, D> {
        fn point_at(&self, d: f32) -> LatLon {
            polyline::point_at(self.geom, &self.cum, d)
        }
        fn turn_at(&self, v: usize) -> Option<f32> {
            let (here, total) = (self.cum[v], *self.cum.last()?);
            let (back, fwd) = ((here - LOOK_M).max(0.0), (here + LOOK_M).min(total));
            if here - back < 2.0 || fwd - here < 2.0 {
                return None;
            }
            let mut d = self.geom[v].bearing_deg(&self.point_at(fwd)) - self.point_at(back).bearing_deg(&self.geom[v]);
            while d > 180.0 {
                d -= 360.0;
            }
            while d <= -180.0 {
                d += 360.0;
            }
            Some(d)
        }
        fn way(&self, p: &Piece) -> u32 {
            self.src.edge_way(p.edge)
        }
        fn same_area(&self, a: &Piece, b: &Piece) -> bool {
            let open = |p: &Piece| matches!(p.kind, EdgeKind::Pedestrian | EdgeKind::Platform);
            a.flags & b.flags & EF_AREA != 0 || (open(a) && open(b) && self.way(a) != 0 && self.way(a) == self.way(b))
        }
        fn level_jump(&self, i: usize) -> bool {
            let (a, b) = (&self.pieces[i], &self.pieces[i + 1]);
            a.l1 != LEVEL_NONE && b.l0 != LEVEL_NONE && a.l1 != b.l0
        }
        fn junction_turn(&self, i: usize) -> bool {
            let (a, b) = (&self.pieces[i], &self.pieces[i + 1]);
            if a.end_node == NO_NODE || self.same_area(a, b) {
                return false;
            }
            let mut deg = 0usize;
            self.src.visit_incident_edges(a.end_node, |_| {
                deg += 1;
                deg >= 3
            });
            deg >= 3 && self.turn_at(a.v1 as usize).is_some_and(|t| t.abs() >= SPLIT_TURN_DEG)
        }
        fn split(&self, i: usize) -> bool {
            let (a, b) = (&self.pieces[i], &self.pieces[i + 1]);
            self.ev[i] != Ev::None
                || a.cat != b.cat
                || (a.cat == Cat::Walk
                    && (a.name != b.name
                        || inside(a) != inside(b)
                        || (a.flags & (EF_TUNNEL | EF_BRIDGE)) != (b.flags & (EF_TUNNEL | EF_BRIDGE))
                        || self.level_jump(i)
                        || self.junction_turn(i)))
        }
        fn dist(&self, gr: &Group) -> f32 {
            self.pieces[gr.p0..gr.p1].iter().map(|p| p.dist).sum()
        }
        fn mostly(&self, gr: &Group, f: impl Fn(&Piece) -> bool) -> bool {
            let (yes, all) = self.pieces[gr.p0..gr.p1]
                .iter()
                .fold((0f32, 0f32), |(y, a), p| (y + if f(p) { p.dist } else { 0.0 }, a + p.dist));
            all > 0.0 && yes * 2.0 >= all
        }
        fn name(&self, gr: &Group) -> u32 {
            let (mut best, ps) = ((0u32, 0f32), &self.pieces[gr.p0..gr.p1]);
            for p in ps.iter().filter(|p| p.name != 0 && p.cat == Cat::Walk) {
                if p.name == best.0 {
                    continue;
                }
                let d: f32 = ps.iter().filter(|q| q.name == p.name && q.cat == Cat::Walk).map(|q| q.dist).sum();
                if d > best.1 {
                    best = (p.name, d);
                }
            }
            best.0
        }
        fn walk_compatible(&self, a: &Group, b: &Group) -> bool {
            if self.mostly(a, inside) != self.mostly(b, inside)
                || self.junction_turn(a.p1 - 1)
                || self.level_jump(a.p1 - 1)
            {
                return false;
            }
            let (na, nb) = (self.name(a), self.name(b));
            na == nb || (na == 0 && self.dist(a) < ABSORB_M) || (nb == 0 && self.dist(b) < ABSORB_M)
        }
        fn crossed_street(&self, gr: &Group) -> String {
            if let Some(p) = self.pieces[gr.p0..gr.p1].iter().find(|p| p.cat == Cat::Cross && p.name != 0) {
                return self.names[p.name as usize].clone();
            }
            let road_at = |node: u32| -> Option<String> {
                let mut found = None;
                if node != NO_NODE {
                    self.src.visit_incident_edges(node, |e| {
                        let ed = self.src.edge_view(e);
                        if matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) {
                            let nm = self.src.edge_name(e);
                            if !nm.is_empty() {
                                found = Some(nm.to_string());
                            }
                        }
                        found.is_some()
                    });
                }
                found
            };
            let cross: Vec<usize> = (gr.p0..gr.p1).filter(|&i| self.pieces[i].cat == Cat::Cross).collect();
            let (Some(&first), Some(&last)) = (cross.first(), cross.last()) else { return String::new() };
            cross[..cross.len() - 1]
                .iter()
                .find_map(|&i| road_at(self.pieces[i].end_node))
                .or_else(|| road_at(if first > 0 { self.pieces[first - 1].end_node } else { NO_NODE }))
                .or_else(|| road_at(self.pieces[last].end_node))
                .unwrap_or_default()
        }
    }
    pub(crate) fn build_with<D: DetailSource>(
        src: &D,
        names: &[String],
        geom: &[LatLon],
        levels: &[Level2],
        pieces: &[Piece],
    ) -> Vec<PathStep> {
        let n = pieces.len();
        let mut cx = Ctx { src, names, geom, pieces, cum: polyline::cum_m(geom), ev: vec![Ev::None; n.max(1)] };
        let (zero, last_v, total, start_level) =
            (WalkCost::default(), geom.len() as u32 - 1, *cx.cum.last().unwrap(), levels[0]);
        let heading = (total >= 2.0 && pieces.first().map(|p| p.cat) != Some(Cat::Lift))
            .then(|| compass_word(geom[0].bearing_deg(&cx.point_at(total.min(15.0)))));
        let depart = match (start_level != LEVEL_NONE && start_level != 0, heading) {
            (true, Some(h)) => format!("Start on level {}, heading {h}", fmt_level(start_level)),
            (true, None) => format!("Start on level {}", fmt_level(start_level)),
            (false, Some(h)) => format!("Head {h}"),
            (false, None) => "Start".into(),
        };
        let mut out = vec![mk_step(StepKind::Depart, depart, 0.0, zero, String::new(), start_level, start_level, 0, 0)];
        for i in 0..n.saturating_sub(1) {
            let (a, b) = (&pieces[i], &pieces[i + 1]);
            if a.edge == NO_EDGE
                || b.edge == NO_EDGE
                || a.cat == Cat::Lift
                || b.cat == Cat::Lift
                || inside(a) == inside(b)
            {
                continue;
            }
            let nf = if a.end_node != NO_NODE { src.node_flag(a.end_node) } else { 0 };
            let (door, tunnel) =
                (nf & (NF_ENTRANCE | NF_DOOR) != 0, (if inside(b) { b } else { a }).flags & EF_TUNNEL != 0);
            let walkish = |c: Cat| matches!(c, Cat::Walk | Cat::Platform | Cat::Cross);
            if door || (walkish(a.cat) && walkish(b.cat) && !tunnel) {
                cx.ev[i] = if inside(b) { Ev::Enter { door, tunnel } } else { Ev::Exit { tunnel } };
            }
        }
        let mut prev: Option<usize> = None;
        for i in 0..n.saturating_sub(1) {
            if cx.ev[i] == Ev::None {
                continue;
            }
            if let Some(j) = prev.filter(|&j| {
                matches!(cx.ev[j], Ev::Enter { .. }) != matches!(cx.ev[i], Ev::Enter { .. })
                    && cx.cum[pieces[i].v1 as usize] - cx.cum[pieces[j].v1 as usize] < FLICKER_M
            }) {
                (cx.ev[j], cx.ev[i], prev) = (Ev::None, Ev::None, None);
            } else {
                prev = Some(i);
            }
        }
        let mut groups: Vec<Group> = Vec::new();
        for (i, p) in pieces.iter().enumerate() {
            if i > 0 && !cx.split(i - 1) {
                groups.last_mut().unwrap().p1 = i + 1;
            } else {
                groups.push(Group { cat: p.cat, p0: i, p1: i + 1 });
            }
        }
        let mut i = 0;
        while i < groups.len() {
            let gr = groups[i];
            let nm = if gr.cat == Cat::Platform { 0 } else { cx.name(&gr) };
            let (same_name, d, multi) =
                (|j: usize| groups[j].cat == Cat::Walk && cx.name(&groups[j]) == nm, cx.dist(&gr), groups.len() > 1);
            let at_end = multi
                && (i == 0 || i + 1 == groups.len())
                && d < END_FOLD_M
                && matches!(gr.cat, Cat::Walk | Cat::Platform);
            let short = at_end
                || (multi
                    && d < FOLD_M
                    && match gr.cat {
                        Cat::Walk => {
                            nm == 0 || (i > 0 && same_name(i - 1)) || (i + 1 < groups.len() && same_name(i + 1))
                        }
                        Cat::Platform => i + 1 < groups.len(),
                        _ => false,
                    });
            let prev_cat = (short && i > 0 && cx.ev[gr.p0 - 1] == Ev::None).then(|| groups[i - 1].cat);
            let next_cat = (short && i + 1 < groups.len() && cx.ev[gr.p1 - 1] == Ev::None).then(|| groups[i + 1].cat);
            let pt = |c: Option<Cat>| matches!(c, Some(Cat::Lift | Cat::Jump));
            match if !short {
                0
            } else if prev_cat == Some(Cat::Walk) && (nm == 0 || same_name(i - 1)) {
                1
            } else if next_cat == Some(Cat::Walk) && (nm == 0 || same_name(i + 1)) {
                2
            } else if nm != 0 && !at_end {
                0
            } else if prev_cat.is_some() && prev_cat == next_cat && !pt(prev_cat) {
                3
            } else if prev_cat.is_some() && !pt(prev_cat) {
                1
            } else if next_cat.is_some() && !pt(next_cat) {
                2
            } else if prev_cat.is_some() {
                1
            } else if next_cat.is_some() {
                2
            } else {
                0
            } {
                0 => i += 1,
                how => {
                    let two = usize::from(how == 3);
                    if how == 2 {
                        groups[i + 1].p0 = gr.p0;
                    } else {
                        groups[i - 1].p1 = groups[i + two].p1;
                    }
                    groups.drain(i..=i + two);
                }
            }
        }
        let mut i = 0;
        while i + 1 < groups.len() {
            let (a, b) = (groups[i], groups[i + 1]);
            if cx.ev[a.p1 - 1] == Ev::None && a.cat == b.cat && (a.cat != Cat::Walk || cx.walk_compatible(&a, &b)) {
                groups[i].p1 = b.p1;
                groups.remove(i + 1);
            } else {
                i += 1;
            }
        }
        let (mut last_walk, mut arrive_from) = (None::<(usize, String)>, None::<(u32, f32, WalkCost)>);
        let push_event = |cx: &Ctx<D>, gr: &Group, v1: u32, out: &mut Vec<PathStep>| {
            let (kind, base) = match if gr.p1 < n { cx.ev[gr.p1 - 1] } else { Ev::None } {
                Ev::Enter { door, tunnel } => (
                    StepKind::Enter,
                    format!(
                        "{}{}",
                        if door { "Go through the entrance into the " } else { "Enter the " },
                        if tunnel { "underpass" } else { "building" }
                    ),
                ),
                Ev::Exit { tunnel } => {
                    (StepKind::Exit, if tunnel { "Leave the underpass".into() } else { "Exit the building".into() })
                }
                Ev::None => return,
            };
            let (turn, l) = (cx.turn_at(v1 as usize).and_then(turn_phrase), levels[v1 as usize]);
            out.push(mk_step(kind, with_turn(turn, base), 0.0, zero, String::new(), l, l, v1, v1));
        };
        for (gi, gr) in groups.iter().enumerate() {
            let ps = &pieces[gr.p0..gr.p1];
            let (v0, v1, dist) = (ps[0].v0, ps[ps.len() - 1].v1, ps.iter().map(|p| p.dist).sum::<f32>());
            if dist < 0.01 && groups.len() == 1 && matches!(gr.cat, Cat::Walk | Cat::Platform) {
                break;
            }
            let cost =
                ps.iter().fold(zero, |c, p| WalkCost { var_m: c.var_m + p.cost.var_m, fix_s: c.fix_s + p.cost.fix_s });
            if groups.len() > 1
                && dist < END_FOLD_M
                && matches!(gr.cat, Cat::Walk | Cat::Platform)
                && (gi == 0 || gi + 1 == groups.len())
            {
                if gi == 0 {
                    (out[0].dist_m, out[0].cost, out[0].to) = (dist, cost, v1);
                    push_event(&cx, gr, v1, &mut out);
                } else {
                    arrive_from = Some((v0, dist, cost));
                }
                continue;
            }
            let known = |l: Level2| l != LEVEL_NONE;
            let level = if known(ps[0].l0) { ps[0].l0 } else { levels[v0 as usize] };
            let mut to_level = ps.iter().rev().find(|p| p.cat == gr.cat).map_or(LEVEL_NONE, |p| p.l1);
            if !known(to_level) {
                to_level = if known(ps[ps.len() - 1].l1) { ps[ps.len() - 1].l1 } else { levels[v1 as usize] };
            }
            let mut say_level =
                if matches!(gr.cat, Cat::Stairs(_) | Cat::Ramp(_) | Cat::Escalator(_)) && to_level == level {
                    LEVEL_NONE
                } else {
                    to_level
                };
            if !known(say_level)
                && gr.cat != Cat::Walk
                && gr.p1 < n
                && known(pieces[gr.p1].l0)
                && pieces[gr.p1].l0 != level
            {
                say_level = pieces[gr.p1].l0;
            }
            if !known(to_level) {
                to_level = say_level;
            }
            let jumped = gr.cat == Cat::Walk
                && gr.p0 > 0
                && cx.level_jump(gr.p0 - 1)
                && !matches!(
                    groups[gi - 1].cat,
                    Cat::Stairs(_) | Cat::Ramp(_) | Cat::Escalator(_) | Cat::Lift | Cat::Jump
                );
            let no_turn = gi == 0
                || (gr.p0 > 0 && cx.ev[gr.p0 - 1] != Ev::None)
                || matches!(gr.cat, Cat::Lift | Cat::Jump)
                || matches!(groups[gi - 1].cat, Cat::Lift | Cat::Jump);
            let turn = if no_turn { None } else { cx.turn_at(v0 as usize).and_then(turn_phrase) };
            let (to_txt, dir_txt) = (
                |l: Level2| if known(l) { format!(" to {}", level_name(l)) } else { String::new() },
                |d: Dir| match d {
                    Dir::Up => " up",
                    Dir::Down => " down",
                    Dir::Unknown => "",
                },
            );
            let mut name = String::new();
            let (kind, base) = match gr.cat {
                Cat::Walk => {
                    let ni = cx.name(gr);
                    if ni != 0 {
                        name = names[ni as usize].clone();
                    }
                    let (tunnel, bridge, indoor) = (
                        cx.mostly(gr, |p| p.flags & EF_TUNNEL != 0),
                        cx.mostly(gr, |p| p.flags & EF_BRIDGE != 0),
                        cx.mostly(gr, inside),
                    );
                    let (arcade, passage) = (
                        !tunnel
                            && cx.mostly(gr, |p| {
                                p.flags & EF_COVERED != 0
                                    && p.flags & (EF_TUNNEL | EF_INDOOR) == 0
                                    && p.kind != EdgeKind::Corridor
                            }),
                        tunnel && cx.mostly(gr, |p| p.flags & EF_COVERED != 0),
                    );
                    let (area, road) = (
                        ps.iter().any(|p| p.flags & EF_AREA != 0 && p.dist >= FOLD_M),
                        cx.mostly(gr, |p| matches!(p.kind, EdgeKind::Road | EdgeKind::RoadBusy)),
                    );
                    let mut tail = if ni != 0 {
                        format!(
                            " {} {name}",
                            if tunnel || indoor {
                                "through"
                            } else if area {
                                "across"
                            } else if arcade {
                                "under the arcades along"
                            } else {
                                "along"
                            }
                        )
                    } else if indoor && !tunnel {
                        String::new()
                    } else if passage {
                        " through the passage".into()
                    } else if tunnel {
                        (if road { " through the tunnel" } else { " through the underpass" }).into()
                    } else if arcade && !area {
                        " under the arcades".into()
                    } else if bridge {
                        (if road { " across the bridge" } else { " across the footbridge" }).into()
                    } else if area {
                        (if cx.mostly(gr, |p| p.flags & (EF_COVERED | EF_INDOOR) != 0) {
                            " across the hall"
                        } else {
                            " across the square"
                        })
                        .into()
                    } else if road {
                        " along the road".into()
                    } else {
                        String::new()
                    };
                    if jumped && known(level) {
                        tail.push_str(&format!(" on level {}", fmt_level(level)));
                    }
                    let same = turn.is_some()
                        && !tail.is_empty()
                        && last_walk.as_ref().is_some_and(|(at, t)| *at + 1 == out.len() && *t == tail);
                    last_walk = Some((out.len(), tail.clone()));
                    (
                        StepKind::Walk,
                        if same {
                            format!("Continue for {}", fmt_dist(dist))
                        } else {
                            format!("Walk {}{tail}", fmt_dist(dist))
                        },
                    )
                }
                Cat::Platform => (StepKind::Platform, format!("Walk {} along the platform", fmt_dist(dist))),
                Cat::Cross => {
                    name = cx.crossed_street(gr);
                    let how = if ps.iter().any(|p| p.cat == Cat::Cross && p.cls & C_X != 0) {
                        " at the traffic lights"
                    } else if ps.iter().any(|p| p.cat == Cat::Cross && p.cls & C_Y != 0) {
                        " at the zebra crossing"
                    } else {
                        ""
                    };
                    (StepKind::Cross, format!("Cross {}{how}", if name.is_empty() { "the street" } else { &name }))
                }
                Cat::Stairs(d) => {
                    let count = ps.iter().map(|p| p.steps).sum::<f32>().round() as i32;
                    let c = if count == 1 {
                        " (1 step)".into()
                    } else if count > 1 {
                        format!(" ({count} steps)")
                    } else {
                        String::new()
                    };
                    (
                        if d == Dir::Down { StepKind::StairsDown } else { StepKind::StairsUp },
                        format!("Take the stairs{}{}{c}", dir_txt(d), to_txt(say_level)),
                    )
                }
                Cat::Ramp(d) => {
                    let (beside, len) = (
                        if ps.iter().any(|p| p.kind == EdgeKind::Steps) { " beside the stairs" } else { "" },
                        if dist >= 10.0 { format!(" ({})", fmt_dist(dist)) } else { String::new() },
                    );
                    (
                        if d == Dir::Down { StepKind::RampDown } else { StepKind::RampUp },
                        format!("Take the ramp{beside}{}{}{len}", dir_txt(d), to_txt(say_level)),
                    )
                }
                Cat::Escalator(d) => (
                    if d == Dir::Down { StepKind::EscalatorDown } else { StepKind::EscalatorUp },
                    format!("Take the escalator{}{}", dir_txt(d), to_txt(say_level)),
                ),
                Cat::Walkway => (StepKind::Walk, format!("Take the moving walkway ({})", fmt_dist(dist))),
                Cat::Lift => {
                    let (a, b) = (lvl0(level), lvl0(to_level));
                    let d = if b > a {
                        " up"
                    } else if b < a {
                        " down"
                    } else {
                        ""
                    };
                    let next_name =
                        groups.get(gi + 1).filter(|g| g.cat == Cat::Walk).map(|g| cx.name(g)).filter(|&ni| ni != 0);
                    let target = if known(to_level) {
                        to_txt(to_level)
                    } else if known(level) {
                        " to ground level".into()
                    } else if let Some(ni) = next_name {
                        format!(" to {}", &names[ni as usize])
                    } else {
                        String::new()
                    };
                    (StepKind::Lift, format!("Take the lift{d}{target}"))
                }
                Cat::Jump => {
                    let (a, b, target) = (
                        lvl0(level),
                        lvl0(to_level),
                        if known(to_level) { level_name(to_level) } else { "ground level".into() },
                    );
                    (
                        StepKind::Walk,
                        if b > a {
                            format!("Go up to {target} (stairs or lift not mapped)")
                        } else if b < a {
                            format!("Go down to {target} (stairs or lift not mapped)")
                        } else {
                            "Change floor here (stairs or lift not mapped)".into()
                        },
                    )
                }
            };
            out.push(mk_step(kind, with_turn(turn, base), dist, cost, name, level, to_level, v0, v1));
            push_event(&cx, gr, v1, &mut out);
        }
        let end_level = levels[last_v as usize];
        let arrive = if end_level != LEVEL_NONE && end_level != 0 {
            format!("Arrive at your destination on level {}", fmt_level(end_level))
        } else {
            "Arrive at your destination".into()
        };
        let (from, dist_m, cost) = arrive_from.unwrap_or((last_v, 0.0, zero));
        out.push(mk_step(StepKind::Arrive, arrive, dist_m, cost, String::new(), end_level, end_level, from, last_v));
        out
    }
}

/// Routing network (`Net`, `Junctions`, `CostTable`) and spatial snap grid (`index`).
pub(crate) mod net {
    use kante_core::{
        flat::{Arr, Strs},
        util::build_csr,
        *,
    };
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::{
        borrow::Cow,
        cell::RefCell,
        sync::{OnceLock, RwLock},
    };
    pub const NO_EDGE: u32 = u32::MAX >> 1;
    pub(crate) const NO_NODE: u32 = u32::MAX;
    cdef!(pub(crate) u8;
        C_KIND = 0x0f, C_WC_BLOCK = 1 << 4, C_ROUGH = 1 << 5, C_X = 1 << 6, C_Y = 1 << 7,
        K_BOARD = 12, K_ALIGHT = 13, K_JUMP = 14, TURN_UNITS = 4, TURN_BACK_UNITS = 8, TRANS_BLOCKED = u8::MAX,
        ARC_BARRIER = 1, ARC_NO_FWD = 2, ARC_NO_BACK = 4, ARC_G_SEPARATE = 1 << 3,
        ARC_G_CAR = 1 << 4, ARC_G_FAVOURED = 1 << 5, ARC_HOURS = 1 << 6, ARC_SLOPED = 1 << 7,
    );
    cdef!(pub(crate) f32;
        SEPARATE_MULT = 2.5, CAR_ONLY_MULT = 1.3, FAVOURED_MULT = 0.95, TRANS_UNIT_S = 0.5, TRANS_SLACK_S = 60.0, CLOSED_MULT = 20.0,
        JUMP_M_PER_HALF_LEVEL = 3.0, JUMP_PENALTY_S = 20.0, RAMP_FACTOR = 1.5, AVOID_STAIRS_MULT = 3.0, AVOID_STAIRS_FLIGHT_S = 25.0,
    );
    pub(crate) fn cross_units(road: u8) -> u8 {
        [0, 0, 0, 30, 60, 90, 90][road.min(6) as usize]
    }
    #[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
    #[repr(C)]
    pub(crate) struct Arc {
        pub head: u32,
        pub state: u32,
        pub edge_dir: u32,
        pub len_m: f32,
        pub cls: u8,
        pub head_block: u8,
        pub share: u16,
    }
    kante_core::flat_struct!(Arc: u32, u32, u32, f32, u8, u8, u16);
    impl Arc {
        #[inline]
        pub fn edge(&self) -> u32 {
            self.edge_dir >> 1
        }
        #[inline]
        pub fn rev(&self) -> bool {
            self.edge_dir & 1 != 0
        }
    }
    #[inline]
    pub(crate) fn gen_index(a: &Arc) -> usize {
        (((a.head_block >> 3) & 7) as usize) << 8 | a.cls as usize
    }

    /// Route-choice rule switches via `KANTE_WALK_RULES_OFF` and multiplier overrides via `KANTE_WALK_TUNE`.
    pub mod rules {
        cdef!(pub u32; SEPARATE = 1 << 0, CROSS = 1 << 1, TURNS = 1 << 2, CAR = 1 << 3, FAVOURED = 1 << 4, HOURS = 1 << 5, DOORS = 1 << 6, LINES = 1 << 7, KERB = 1 << 8);
        const NAMES: [&str; 9] = ["separate", "cross", "turns", "car", "favoured", "hours", "doors", "lines", "kerb"];
        pub fn on() -> u32 {
            static ON: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
            *ON.get_or_init(|| {
                let mut on = u32::MAX;
                for w in std::env::var("KANTE_WALK_RULES_OFF").unwrap_or_default().split(',').map(str::trim) {
                    if w == "all" {
                        on = 0;
                    }
                    if let Some(i) = NAMES.iter().position(|&n| n == w) {
                        on &= !(1 << i);
                    }
                }
                on
            })
        }
        pub fn is_on(rule: u32) -> bool {
            on() & rule != 0
        }
        pub fn tune(name: &str, default: f32) -> f32 {
            static TUNE: std::sync::OnceLock<Vec<(String, f32)>> = std::sync::OnceLock::new();
            TUNE.get_or_init(|| {
                std::env::var("KANTE_WALK_TUNE")
                    .unwrap_or_default()
                    .split(',')
                    .filter_map(|kv| {
                        kv.split_once('=').and_then(|(k, v)| Some((k.trim().to_string(), v.trim().parse().ok()?)))
                    })
                    .collect()
            })
            .iter()
            .find(|t| t.0 == name)
            .map_or(default, |t| t.1)
        }
        pub fn separate_mult() -> f32 {
            tune("separate", super::SEPARATE_MULT)
        }
        pub fn favoured_mult() -> f32 {
            tune("favoured", super::FAVOURED_MULT).min(1.0)
        }
    }
    pub(crate) struct ClassCost {
        pub var_m: f32,
        pub fix_m: f32,
        pub fix_c: f32,
        pub pen_mult: f32,
        pub pen_c: f32,
    }
    #[inline]
    pub(crate) fn steps_as_ramp(p: &WalkProfile, has_ramp: bool) -> bool {
        has_ramp && (p.stairs != StairsPref::Ok || p.wheelchair)
    }
    #[inline]
    pub(crate) fn edge_class(ed: &WalkEdge, flags: u16) -> u8 {
        ed.kind as u8
            | if flags & EF_WHEELCHAIR_NO != 0 { C_WC_BLOCK } else { 0 }
            | if flags & EF_ROUGH != 0 { C_ROUGH } else { 0 }
            | match ed.kind {
                EdgeKind::Steps if flags & EF_RAMP != 0 => C_X,
                EdgeKind::Crossing if flags & EF_SIGNALS != 0 => C_X,
                EdgeKind::Crossing if flags & EF_MARKED != 0 => C_Y,
                EdgeKind::Road | EdgeKind::RoadBusy if flags & EF_HAS_SIDEWALK != 0 => C_X,
                _ => 0,
            }
    }
    pub(crate) fn class_cost(c: u8, p: &WalkProfile) -> Option<ClassCost> {
        if p.wheelchair && c & C_WC_BLOCK != 0 {
            return None;
        }
        let (x, y) = (c & C_X != 0, c & C_Y != 0);
        let mut cc = ClassCost { var_m: 1.0, fix_m: 0.0, fix_c: 0.0, pen_mult: 1.0, pen_c: 0.0 };
        match c & C_KIND {
            0 | 1 | 4 | 8 | 9 => {}
            3 => {
                if p.wheelchair {
                    cc.pen_mult = 1.3;
                }
            }
            2 => {
                cc.fix_c = if x {
                    CROSSING_SIGNAL_S
                } else if y {
                    CROSSING_MARKED_S
                } else {
                    CROSSING_UNMARKED_S
                }
            }
            5 if steps_as_ramp(p, x) => {
                cc.var_m = RAMP_FACTOR;
                if p.wheelchair {
                    cc.pen_mult = 1.5;
                }
            }
            5 | K_JUMP => {
                if p.wheelchair || p.stairs == StairsPref::Never {
                    return None;
                }
                cc.var_m = STAIRS_FACTOR;
                if c & C_KIND == K_JUMP {
                    cc.pen_c = JUMP_PENALTY_S;
                }
                if p.stairs == StairsPref::Avoid {
                    (cc.pen_mult, cc.pen_c) = (AVOID_STAIRS_MULT, cc.pen_c + AVOID_STAIRS_FLIGHT_S);
                }
            }
            6 => {
                if !p.escalators {
                    return None;
                }
                (cc.var_m, cc.fix_m) = (0.0, 1.0 / ESCALATOR_MPS);
            }
            7 | K_BOARD => {
                if !p.lifts {
                    return None;
                }
                cc.var_m = 0.0;
                if c & C_KIND == K_BOARD {
                    cc.fix_c = LIFT_S;
                }
            }
            K_ALIGHT => cc.var_m = 0.0,
            10 => {
                cc.pen_mult = match (x, p.wheelchair) {
                    (true, _) => 1.0,
                    (false, false) => 1.05,
                    (false, true) => 1.15,
                }
            }
            11 => {
                cc.pen_mult = match (x, p.wheelchair) {
                    (true, false) => 1.05,
                    (true, true) => 1.1,
                    (false, false) => 1.3,
                    (false, true) => 2.0,
                }
            }
            _ => return None,
        }
        if c & C_ROUGH != 0 && p.wheelchair {
            cc.pen_mult = cc.pen_mult.max(1.8);
        }
        Some(cc)
    }
    pub(crate) struct CostTable {
        pub gen_m: Vec<f32>,
        pub gen_c: [f32; 256],
        pub var_m: [f32; 256],
        pub fix_m: [f32; 256],
        pub fix_c: [f32; 256],
        pub usable: [bool; 256],
        pub head_mask: u8,
        pub k_slope: [f32; 3],
        pub slope_dir: usize,
        pub dir_mask: u8,
        pub walked: bool,
        pub at: Option<WalkTime>,
        pub closed_cache: RefCell<FxHashMap<u32, bool>>,
    }
    impl CostTable {
        pub fn new() -> Self {
            CostTable {
                gen_m: vec![f32::INFINITY; 2048],
                gen_c: [0.0; 256],
                var_m: [0.0; 256],
                fix_m: [0.0; 256],
                fix_c: [0.0; 256],
                usable: [false; 256],
                head_mask: ARC_NO_FWD,
                k_slope: [0.0; 3],
                slope_dir: 0,
                dir_mask: ARC_NO_FWD,
                walked: false,
                at: None,
                closed_cache: RefCell::new(FxHashMap::default()),
            }
        }
        pub fn fill_mode(&mut self, p: &WalkProfile, walked: bool) {
            let speed = p.speed_mps.max(0.05);
            self.dir_mask = if p.backwards { ARC_NO_BACK } else { ARC_NO_FWD };
            self.head_mask = if p.wheelchair { ARC_BARRIER } else { 0 } | self.dir_mask;
            let steep = if p.wheelchair && p.hills != HillsPref::Ignore { 1.0 } else { 0.0 };
            self.k_slope = if walked {
                [0.1 / speed, 0.0, 0.0]
            } else {
                [0.1 / speed, 0.1 * p.hills.effort_weight() / speed, 0.1 * steep / speed]
            };
            (self.slope_dir, self.walked) = (p.backwards as usize, walked);
            let on = rules::on();
            for c in 0..256usize {
                let cc = class_cost(c as u8, p);
                for grp in 0..8usize {
                    self.gen_m[grp << 8 | c] = match &cc {
                        Some(cc) if walked => cc.var_m / speed + cc.fix_m,
                        Some(cc) => {
                            let (g, mut m) = ((grp as u8) << 3, cc.pen_mult);
                            if g & ARC_G_SEPARATE != 0 && on & rules::SEPARATE != 0 {
                                m = rules::separate_mult();
                            }
                            if g & ARC_G_CAR != 0 && on & rules::CAR != 0 {
                                m = m.max(CAR_ONLY_MULT);
                            }
                            if g & ARC_G_FAVOURED != 0 && on & rules::FAVOURED != 0 {
                                m *= rules::favoured_mult();
                            }
                            (cc.var_m / speed + cc.fix_m) * m
                        }
                        None => f32::INFINITY,
                    };
                }
                (self.gen_c[c], self.var_m[c], self.fix_m[c], self.fix_c[c], self.usable[c]) = match cc {
                    Some(cc) => (
                        (cc.fix_c + if walked { 0.0 } else { cc.pen_c }) / 65535.0,
                        cc.var_m,
                        cc.fix_m,
                        cc.fix_c / 65535.0,
                        true,
                    ),
                    None => (0.0, 0.0, 0.0, 0.0, false),
                };
            }
        }
        pub fn set_time(&mut self, at: Option<WalkTime>) {
            let at = at.filter(|_| rules::is_on(rules::HOURS));
            if self.at != at {
                self.at = at;
                self.closed_cache.get_mut().clear();
            }
        }
        #[inline]
        pub fn is_closed(&self, net: &Net, a: &Arc) -> bool {
            let Some(t) = self.at.filter(|_| a.head_block & ARC_HOURS != 0) else { return false };
            let Some(idx) = net.hours_of(a.edge()) else { return false };
            *self.closed_cache.borrow_mut().entry(idx).or_insert_with(|| net.hour_closed_at(idx, t))
        }
        #[inline]
        pub fn gen_per_m(&self, net: &Net, a: &Arc) -> f32 {
            self.gen_m[gen_index(a)] * if !self.walked && self.is_closed(net, a) { CLOSED_MULT } else { 1.0 }
        }
        #[inline]
        pub fn trans(&self, units: u8) -> Option<f32> {
            if units == TRANS_BLOCKED {
                None
            } else if self.walked {
                Some(0.0)
            } else {
                Some(units as f32 * TRANS_UNIT_S)
            }
        }
        #[inline]
        pub fn through(&self, a: &Arc) -> bool {
            self.usable[a.cls as usize] && a.head_block & self.head_mask == 0
        }
        #[inline]
        pub fn arc(&self, g: &WalkGraph, net: &Net, a: &Arc, scale: f32) -> (f32, f32, f32) {
            let c = a.cls as usize;
            if !self.usable[c] || a.head_block & self.dir_mask != 0 {
                return (f32::INFINITY, 0.0, 0.0);
            }
            let (l, sh, (sg, sv)) = (a.len_m * scale, a.share as f32 * scale, self.slope_costs(g, a));
            (
                l * self.gen_per_m(net, a) + sh * self.gen_c[c] + scale * sg,
                l * self.var_m[c] + scale * sv,
                l * self.fix_m[c] + sh * self.fix_c[c],
            )
        }
        #[inline]
        pub fn slope_costs(&self, g: &WalkGraph, a: &Arc) -> (f32, f32) {
            if a.head_block & ARC_SLOPED == 0 {
                return (0.0, 0.0);
            }
            let (s, i) = (g.slopes.get(a.edge() as usize), (a.rev() as usize) ^ self.slope_dir);
            let t = s.time_dm[i] as f32;
            (
                t * self.k_slope[0] + s.effort_dm[i] as f32 * self.k_slope[1] + s.steep_dm[i] as f32 * self.k_slope[2],
                t * 0.1,
            )
        }
    }
    #[derive(Clone, Copy, Debug)]
    pub(crate) struct EdgeArcs {
        pub ia: u32,
        pub ib: u32,
        pub fwd: u32,
        pub back: u32,
    }
    #[derive(serde::Serialize, serde::Deserialize)]
    pub(crate) struct Net {
        #[serde(skip)]
        pub id: u64,
        pub n0: u32,
        pub n: u32,
        pub orig: Arr<u32>,
        pub arc_off: Arr<u32>,
        pub arcs: Arr<Arc>,
        pub remap_edge: Arr<u32>,
        pub remap_ends: Arr<[u32; 2]>,
        pub lift_slack_m: f32,
        pub lift_reach_m: Arr<f32>,
        pub n_lift_nodes: u32,
        pub lift_from: u32,
        pub join_node: Arr<u32>,
        pub join_kind: Arr<u8>,
        pub join_off: Arr<u32>,
        pub join_levels: Arr<Level2>,
        #[serde(skip)]
        joins_cache: OnceLock<Vec<LevelJoin>>,
        pub flipped: Arr<u32>,
        pub jun: Junctions,
        pub ns: u32,
        pub hours_str: Strs,
        pub eh_edge: Arr<u32>,
        pub eh_idx: Arr<u32>,
        #[serde(skip)]
        parsed_hours: RwLock<FxHashMap<u32, Option<Hours>>>,
    }
    #[derive(Default, serde::Serialize, serde::Deserialize)]
    pub(crate) struct Junctions {
        pub of: Arr<u32>,
        pub base: Arr<u32>,
        pub off: Arr<u32>,
        pub deg: Arr<u8>,
        pub max: Arr<u8>,
        pub cost: Arr<u8>,
    }
    #[derive(Clone, Copy)]
    pub(crate) struct JunRow {
        pub(crate) off: usize,
        pub(crate) deg: usize,
        pub(crate) k: usize,
    }
    impl JunRow {
        #[inline]
        pub(crate) const fn new(off: usize, deg: usize, k: usize) -> Self {
            Self { off, deg, k }
        }
    }
    impl Junctions {
        #[inline]
        pub fn len(&self) -> usize {
            self.base.len()
        }
        #[inline]
        pub fn is_empty(&self) -> bool {
            self.base.is_empty()
        }
        #[inline]
        pub fn of(&self, node: u32) -> Option<usize> {
            self.of.get(node as usize).copied().filter(|&j| j != NO_NODE).map(|j| j as usize)
        }
        #[inline]
        pub fn tri_idx(deg: usize, k: usize, i: usize) -> Option<usize> {
            if k == i {
                return None;
            }
            let (lo, hi) = if k < i { (k, i) } else { (i, k) };
            Some(lo * (2 * deg - lo - 1) / 2 + (hi - lo - 1))
        }
        #[inline]
        pub fn row(&self, node: u32, state: u32) -> Option<JunRow> {
            let j = self.of(node)?;
            Some(JunRow { off: self.off[j] as usize, deg: self.deg[j] as usize, k: (state - self.base[j]) as usize })
        }
        #[inline]
        pub fn units_row(&self, row: JunRow, i: usize) -> u8 {
            Self::tri_idx(row.deg, row.k, i).map_or(0, |idx| self.cost[row.off + idx])
        }
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
    pub enum LevelJoinKind {
        Levels,
        StreetOverTunnel,
        StreetUnderBridge,
    }
    #[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
    pub struct LevelJoin {
        pub node: u32,
        pub kind: LevelJoinKind,
        pub levels: Vec<Level2>,
    }
    #[derive(Clone, Copy)]
    struct End {
        level: Level2,
        flat: bool,
        kind: EdgeKind,
        flags: u16,
    }
    #[inline]
    pub(crate) fn lvl0(l: Level2) -> Level2 {
        if l == LEVEL_NONE {
            0
        } else {
            l
        }
    }
    struct TempAdj<'a>(Cow<'a, [u32]>, Cow<'a, [u32]>);
    impl<'a> TempAdj<'a> {
        fn of(g: &'a WalkGraph) -> Self {
            if g.adj_off.len() == g.nodes.len() + 1 {
                TempAdj(Cow::Borrowed(g.adj_off.as_slice()), Cow::Borrowed(g.adj.as_slice()))
            } else {
                let (off, adj) = build_csr(g.nodes.len(), g.edges.iter().map(|e| (e.a, e.b)));
                TempAdj(Cow::Owned(off), Cow::Owned(adj))
            }
        }
        #[inline]
        fn incident(&self, n: u32) -> &[u32] {
            &self.1[self.0[n as usize] as usize..self.0[n as usize + 1] as usize]
        }
    }
    fn upside_down(g: &WalkGraph, adj: &TempAdj<'_>) -> Vec<u32> {
        let has = |n: u32, l: Level2| {
            adj.incident(n).iter().any(|&f| {
                let fd = &g.edges[f as usize];
                fd.level_a == fd.level_b
                    && fd.level_a == l
                    && !matches!(fd.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift)
            })
        };
        (0..g.edges.len() as u32)
            .into_par_iter()
            .filter(|&e| {
                let ed = &g.edges[e as usize];
                ed.kind != EdgeKind::Lift
                    && ed.level_a != ed.level_b
                    && ed.level_a != LEVEL_NONE
                    && ed.level_b != LEVEL_NONE
                    && has(ed.a, ed.level_b)
                    && !has(ed.a, ed.level_a)
                    && has(ed.b, ed.level_a)
                    && !has(ed.b, ed.level_b)
            })
            .collect()
    }
    fn floors_at(ends: &[End], group: &mut Vec<u8>) -> Option<(u8, Vec<Level2>)> {
        group.clear();
        let road = |k: EdgeKind| matches!(k, EdgeKind::Road | EdgeKind::RoadBusy);
        let mut known: Vec<Level2> = ends.iter().filter(|e| e.flat && e.level != LEVEL_NONE).map(|e| e.level).collect();
        known.sort_unstable();
        known.dedup();
        if known.is_empty() || known.len() > 250 {
            return None;
        }
        if known.len() >= 2 {
            if ends.iter().filter(|e| e.flat && e.level != LEVEL_NONE).all(|e| road(e.kind)) {
                return None;
            }
            group.extend(ends.iter().map(|e| {
                known.iter().enumerate().min_by_key(|&(_, &f)| (lvl0(f) as i32 - lvl0(e.level) as i32).abs()).unwrap().0
                    as u8
            }));
            return Some((0, known));
        }
        let l = known[0];
        if l == 0 || ends.iter().any(|e| !e.flat && e.level == LEVEL_NONE) {
            return None;
        }
        let (off_ground, kind) = if l < 0 { (EF_TUNNEL | EF_INDOOR, 1u8) } else { (EF_BRIDGE, 2u8) };
        let buried = |e: &End| {
            if l < 0 {
                e.flags & EF_INDOOR != 0 || e.flags & (EF_TUNNEL | EF_COVERED) == EF_TUNNEL
            } else {
                e.flags & EF_BRIDGE != 0
            }
        };
        let (mut n_lev, mut n_street, mut street_kind) = (0, 0, false);
        for e in ends.iter().filter(|e| e.flat) {
            if e.level == l {
                if road(e.kind) || !buried(e) {
                    return None;
                }
                n_lev += 1;
            } else if e.flags & (off_ground | EF_TUNNEL | EF_INDOOR) == 0 {
                n_street += 1;
                street_kind |= matches!(
                    e.kind,
                    EdgeKind::Crossing | EdgeKind::Sidewalk | EdgeKind::Road | EdgeKind::RoadBusy | EdgeKind::Platform
                );
            }
        }
        if n_lev < 2 || n_street < 2 || !street_kind {
            return None;
        }
        group.extend(ends.iter().map(|e| {
            if e.level == LEVEL_NONE {
                u8::from(e.flags & (off_ground | EF_TUNNEL | EF_INDOOR) == 0)
            } else {
                u8::from((e.level as i32 - l as i32).abs() > (e.level as i32).abs())
            }
        }));
        Some((kind, vec![l, LEVEL_NONE]))
    }
    impl Net {
        pub fn empty() -> Net {
            Net {
                id: 0,
                n0: 0,
                n: 0,
                orig: Arr::default(),
                arc_off: vec![0u32].into(),
                arcs: Arr::default(),
                remap_edge: Arr::default(),
                remap_ends: Arr::default(),
                lift_slack_m: 0.0,
                lift_reach_m: Arr::default(),
                n_lift_nodes: 0,
                lift_from: 0,
                join_node: Arr::default(),
                join_kind: Arr::default(),
                join_off: vec![0u32].into(),
                join_levels: Arr::default(),
                joins_cache: OnceLock::new(),
                flipped: Arr::default(),
                jun: Junctions::default(),
                ns: 0,
                hours_str: Strs::new(),
                eh_edge: Arr::default(),
                eh_idx: Arr::default(),
                parsed_hours: RwLock::new(FxHashMap::default()),
            }
        }
        #[inline]
        pub fn states_of(&self, node: u32) -> std::ops::Range<u32> {
            self.jun.of(node).map_or(node..node + 1, |j| self.jun.base[j]..self.jun.base[j] + self.jun.deg[j] as u32)
        }
        pub fn hour_closed_at(&self, idx: u32, t: WalkTime) -> bool {
            if let Ok(m) = self.parsed_hours.read() {
                if let Some(h) = m.get(&idx) {
                    return h.as_ref().is_some_and(|x| x.closed_at(t));
                }
            }
            let parsed = self.hours_str.get(idx as usize).and_then(parse_hours_entry);
            let closed = parsed.as_ref().is_some_and(|x| x.closed_at(t));
            if let Ok(mut m) = self.parsed_hours.write() {
                m.entry(idx).or_insert(parsed);
            }
            closed
        }
        pub fn closed_ways(&self, at: Option<WalkTime>) -> Vec<u32> {
            at.filter(|_| rules::is_on(rules::HOURS)).map_or_else(Vec::new, |t| {
                (0..self.hours_str.len() as u32).filter(|&i| self.hour_closed_at(i, t)).collect()
            })
        }
        pub fn closed_among(&self, ways: &[u32], at: Option<WalkTime>) -> Vec<u32> {
            at.filter(|_| rules::is_on(rules::HOURS))
                .map_or_else(Vec::new, |t| ways.iter().copied().filter(|&i| self.hour_closed_at(i, t)).collect())
        }
        #[inline]
        pub fn hours_of(&self, e: u32) -> Option<u32> {
            self.eh_edge.binary_search(&e).ok().map(|i| self.eh_idx[i])
        }
        #[inline]
        pub fn has_hours(&self) -> bool {
            !self.hours_str.is_empty()
        }
        pub fn level_joins(&self) -> &[LevelJoin] {
            const KINDS: [LevelJoinKind; 3] =
                [LevelJoinKind::Levels, LevelJoinKind::StreetOverTunnel, LevelJoinKind::StreetUnderBridge];
            self.joins_cache.get_or_init(|| {
                (0..self.join_node.len())
                    .map(|i| LevelJoin {
                        node: self.join_node[i],
                        kind: KINDS[(self.join_kind[i] as usize).min(2)],
                        levels: self.join_levels[self.join_off[i] as usize..self.join_off[i + 1] as usize].to_vec(),
                    })
                    .collect()
            })
        }
        #[inline]
        pub fn edge_view(&self, g: &WalkGraph, e: u32) -> WalkEdge {
            let mut ed = g.edges[e as usize];
            if self.flipped.binary_search(&e).is_ok() {
                std::mem::swap(&mut ed.level_a, &mut ed.level_b);
                let up = ed.flags & (EF_UP_AB | EF_UP_BA);
                ed.flags = (ed.flags & !(EF_UP_AB | EF_UP_BA))
                    | if up & EF_UP_AB != 0 { EF_UP_BA } else { 0 }
                    | if up & EF_UP_BA != 0 { EF_UP_AB } else { 0 };
            }
            ed
        }
        pub fn adopt(&mut self) {
            static NEXT_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            self.id = NEXT_ID.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        }
        pub fn build(g: &WalkGraph) -> Net {
            Net::build_with(g, &[])
        }
        /// `turns`: of each node with all its ways, `node_matrix`, if that is known.
        pub fn build_with(g: &WalkGraph, turns: &[&[u8]]) -> Net {
            let n0 = u32::try_from(g.nodes.len())
                .ok()
                .filter(|&v| v < NO_NODE)
                .expect("walk graph node count exceeds u32::MAX - 1");
            assert!(
                g.edges.len() < (u32::MAX / 2) as usize
                    && g.geom.len() <= u32::MAX as usize
                    && g.attrs.hours.len() < u32::MAX as usize
            );
            let adj = TempAdj::of(g);
            let (flipped, nflag) = (upside_down(g, &adj), |n: u32| g.node_flags.get(n as usize).copied().unwrap_or(0));
            let way = |e: u32| g.edge_way.get(e as usize).copied().unwrap_or(0);
            let mut special: Vec<u32> = g
                .node_flags
                .iter()
                .enumerate()
                .filter(|(_, f)| **f & NF_ELEVATOR != 0)
                .map(|(n, _)| n as u32)
                .collect();
            let lifts: Vec<(u32, &WalkEdge)> = g
                .edges
                .iter()
                .enumerate()
                .filter(|(_, ed)| ed.kind == EdgeKind::Lift)
                .map(|(e, ed)| (e as u32, ed))
                .collect();
            special.extend(lifts.iter().flat_map(|(_, ed)| [ed.a, ed.b]));
            special.sort_unstable();
            special.dedup();
            let (at, mut dsu) = (|n: u32| special.binary_search(&n).unwrap() as u32, Dsu::new(special.len()));
            for &(_, ed) in &lifts {
                dsu.union(at(ed.a), at(ed.b));
            }
            let mut lift_box = vec![(i32::MAX, i32::MAX, i32::MIN, i32::MIN); special.len()];
            for &(e, ed) in &lifts {
                let b = &mut lift_box[dsu.find(at(ed.a)) as usize];
                for p in g.edge_geom(e) {
                    *b = (b.0.min(p.lat), b.1.min(p.lon), b.2.max(p.lat), b.3.max(p.lon));
                }
            }
            let mut lift_reach_m: Vec<f32> = lift_box
                .into_iter()
                .filter(|b| b.0 <= b.2)
                .map(|b| LatLon { lat: b.0, lon: b.1 }.dist_m(&LatLon { lat: b.2, lon: b.3 }) / 0.995)
                .collect();
            let lift_slack_m = lift_reach_m.iter().copied().fold(0f32, f32::max);
            lift_reach_m.retain(|&r| r * 0.995 / ESCALATOR_MPS > LIFT_S);
            let (mut orig, mut remap, mut virt) = (Vec::new(), FxHashMap::<u32, [u32; 2]>::default(), Vec::new());
            let alloc = |orig: &mut Vec<u32>, n: u32| {
                orig.push(n);
                n0 + orig.len() as u32 - 1
            };
            let remap_end = |remap: &mut FxHashMap<u32, [u32; 2]>, e: u32, end: usize, id: u32, n: u32| {
                if id != n {
                    remap.entry(e).or_insert([g.edges[e as usize].a, g.edges[e as usize].b])[end] = id;
                }
            };
            let collect_ends = |n: u32, ends: &mut Vec<(u32, usize)>| {
                ends.clear();
                for &e in adj.incident(n) {
                    for (end, node) in [g.edges[e as usize].a, g.edges[e as usize].b].into_iter().enumerate() {
                        if node == n && !ends.contains(&(e, end)) {
                            ends.push((e, end));
                        }
                    }
                }
            };
            let level_at = |e: u32, end: usize| {
                if (end == 0) != flipped.binary_search(&e).is_ok() {
                    g.edges[e as usize].level_a
                } else {
                    g.edges[e as usize].level_b
                }
            };
            let wc_bit = |n: u32| if nflag(n) & NF_NO_WHEELCHAIR != 0 { C_WC_BLOCK } else { 0 };
            let candidates: Vec<u32> = (0..n0)
                .into_par_iter()
                .filter(|&n| {
                    let inc = adj.incident(n);
                    inc.first().is_some_and(|&f| {
                        let l = g.edges[f as usize].level_a;
                        inc.iter().any(|&e| g.edges[e as usize].level_a != l || g.edges[e as usize].level_b != l)
                    })
                })
                .collect();
            let (mut join_node, mut join_kind, mut join_off, mut join_levels) =
                (Vec::new(), Vec::new(), vec![0u32], Vec::new());
            let (mut ends, mut floor_of, mut end_info, mut ids) = (Vec::new(), Vec::new(), Vec::new(), Vec::new());
            for &n in candidates.iter().filter(|&&n| special.binary_search(&n).is_err()) {
                collect_ends(n, &mut ends);
                end_info.clear();
                end_info.extend(ends.iter().map(|&(e, end)| {
                    let ed = &g.edges[e as usize];
                    let flat = ed.level_a == ed.level_b
                        && !matches!(ed.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift);
                    End { level: level_at(e, end), flat, kind: ed.kind, flags: ed.flags }
                }));
                let Some((kind, levels)) = floors_at(&end_info, &mut floor_of) else { continue };
                ids.clear();
                ids.extend((0..levels.len()).map(|f| if f == 0 { n } else { alloc(&mut orig, n) }));
                for (i, &(e, end)) in ends.iter().enumerate() {
                    remap_end(&mut remap, e, end, ids[floor_of[i] as usize], n);
                }
                let wc = wc_bit(n);
                for i in 0..levels.len() {
                    for j in (0..levels.len()).filter(|&j| j != i) {
                        virt.push((
                            ids[i],
                            ids[j],
                            K_JUMP | wc,
                            (lvl0(levels[i]) as i32 - lvl0(levels[j]) as i32).abs().max(1) as f32
                                * JUMP_M_PER_HALF_LEVEL,
                        ));
                    }
                }
                join_node.push(n);
                join_kind.push(kind);
                join_levels.extend_from_slice(&levels);
                join_off.push(u32::try_from(join_levels.len()).unwrap());
            }
            let (lift_from, mut groups) = (n0 + orig.len() as u32, Vec::<(Level2, u32)>::new());
            for &n in &special {
                collect_ends(n, &mut ends);
                let is_lift = |e: u32| g.edges[e as usize].kind == EdgeKind::Lift;
                let (n_lift, elevator) =
                    (ends.iter().filter(|&&(e, _)| is_lift(e)).count(), nflag(n) & NF_ELEVATOR != 0);
                groups.clear();
                for &(e, end) in ends.iter().filter(|&&(e, _)| !is_lift(e)) {
                    let key = if !elevator || n_lift > 0 { 0 } else { lvl0(level_at(e, end)) };
                    let id = groups.iter().find(|g| g.0 == key).map(|g| g.1).unwrap_or_else(|| {
                        let id = if groups.is_empty() { n } else { alloc(&mut orig, n) };
                        groups.push((key, id));
                        id
                    });
                    remap_end(&mut remap, e, end, id, n);
                }
                if n_lift > 0 || groups.len() >= 2 {
                    let (twin, wc) = (alloc(&mut orig, n), wc_bit(n));
                    for &(e, end) in ends.iter().filter(|&&(e, _)| is_lift(e)) {
                        remap_end(&mut remap, e, end, twin, n);
                    }
                    for &(_, id) in &groups {
                        virt.extend([(id, twin, K_BOARD | wc, 0.0), (twin, id, K_ALIGHT, 0.0)]);
                    }
                }
            }
            let n = n0
                .checked_add(u32::try_from(orig.len()).unwrap())
                .filter(|&v| v < NO_NODE)
                .expect("walk graph internal nodes exceed u32::MAX - 1");
            let chain_edges: Vec<u32> = g
                .edges
                .iter()
                .enumerate()
                .filter(|(_, ed)| matches!(ed.kind, EdgeKind::Crossing | EdgeKind::Steps))
                .map(|(e, _)| e as u32)
                .collect();
            let chain_idx: FxHashMap<u32, u32> = chain_edges.iter().enumerate().map(|(i, &e)| (e, i as u32)).collect();
            let mut dsu = Dsu::new(chain_edges.len());
            for (i, &e) in chain_edges.iter().enumerate() {
                let (ed, w) = (&g.edges[e as usize], way(e));
                if w == 0 {
                    continue;
                }
                for &f in adj.incident(ed.a).iter().chain(adj.incident(ed.b)) {
                    if f > e && way(f) == w && g.edges[f as usize].kind == ed.kind {
                        if let Some(&j) = chain_idx.get(&f) {
                            dsu.union(i as u32, j);
                        }
                    }
                }
            }
            drop(adj);
            let (mut chain_len, mut chain_flags) = (vec![0f32; chain_edges.len()], vec![0u16; chain_edges.len()]);
            for (i, &e) in chain_edges.iter().enumerate() {
                let (r, ed) = (dsu.find(i as u32) as usize, &g.edges[e as usize]);
                chain_len[r] += g.edge_len_m(e);
                let sig = if ed.kind == EdgeKind::Crossing && (nflag(ed.a) | nflag(ed.b)) & NF_CROSSING_SIGNALS != 0 {
                    EF_SIGNALS
                } else {
                    0
                };
                chain_flags[r] |= (ed.flags & (EF_SIGNALS | EF_MARKED)) | sig;
            }
            let (ends_of, mut arc_off) = (
                |e: u32, ed: &WalkEdge| remap.get(&e).map_or((ed.a, ed.b), |r| (r[0], r[1])),
                vec![0u32; n as usize + 2],
            );
            for (e, ed) in g.edges.iter().enumerate() {
                let (ia, ib) = ends_of(e as u32, ed);
                for x in [ia, ib] {
                    arc_off[x as usize + 2] += 1;
                }
            }
            for &(t, _, _, _) in &virt {
                arc_off[t as usize + 2] += 1;
            }
            for i in 2..arc_off.len() {
                arc_off[i] = arc_off[i].checked_add(arc_off[i - 1]).expect("walk routing arc count exceeds u32::MAX");
            }
            let (has_attrs, has_slopes) = (g.attrs.fits(g), g.slopes.len() == g.edges.len());
            let mut arcs = vec![
                Arc { head: 0, state: 0, edge_dir: 0, len_m: 0.0, cls: 0, head_block: 0, share: 0 };
                arc_off[n as usize + 1] as usize
            ];
            let mut push_arc = |tail: u32, a: Arc| {
                let slot = &mut arc_off[tail as usize + 1];
                arcs[*slot as usize] = a;
                *slot += 1;
            };
            let dir_bits =
                |fwd: bool, back: bool| if fwd { 0 } else { ARC_NO_FWD } | if back { 0 } else { ARC_NO_BACK };
            for (e, ed) in g.edges.iter().enumerate() {
                let (e, (ia, ib), mut flags, mut share) = (e as u32, ends_of(e as u32, ed), ed.flags, 65535u16);
                if let Some(&ci) = chain_idx.get(&e) {
                    let (r, em) = (dsu.find(ci) as usize, g.edge_len_m(e));
                    flags |= chain_flags[r];
                    if chain_len[r] > em + 0.05 {
                        share = ((em / chain_len[r]) * 65535.0).round().clamp(1.0, 65535.0) as u16;
                    }
                }
                let ea = if has_attrs { g.attrs.edge(e) } else { 0 };
                let grp = if has_slopes && g.slopes.get(e as usize).has_penalty() { ARC_SLOPED } else { 0 }
                    | if ea & EA_SIDEWALK_SEPARATE != 0
                        && matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy)
                        && flags & EF_HAS_SIDEWALK == 0
                    {
                        ARC_G_SEPARATE
                    } else {
                        0
                    }
                    | if ea & EA_CAR_ONLY != 0 { ARC_G_CAR } else { 0 }
                    | if ea & EA_FAVOURED != 0 { ARC_G_FAVOURED } else { 0 }
                    | if ea & EA_HOURS != 0 { ARC_HOURS } else { 0 };
                let (cls, len_m) = (
                    edge_class(ed, flags),
                    g.edge_len_m(e).max(g.nodes[ed.a as usize].dist_m(&g.nodes[ed.b as usize])),
                );
                let (ab, ba) = (ed.flags & EF_ONEWAY_BA == 0, ed.flags & EF_ONEWAY_AB == 0);
                for (tail, head, end_node, dir, edge_dir) in
                    [(ia, ib, ed.b, dir_bits(ab, ba), e << 1), (ib, ia, ed.a, dir_bits(ba, ab), e << 1 | 1)]
                {
                    let head_block = if nflag(end_node) & NF_NO_WHEELCHAIR != 0 { ARC_BARRIER } else { 0 } | dir | grp;
                    push_arc(tail, Arc { head, state: head, edge_dir, len_m, cls, head_block, share });
                }
            }
            for &(t, h, cls, len_m) in &virt {
                push_arc(t, Arc { head: h, state: h, edge_dir: NO_EDGE << 1, len_m, cls, head_block: 0, share: 65535 });
            }
            arc_off.truncate(n as usize + 1);
            let mut remap_pairs: Vec<_> = remap.into_iter().collect();
            remap_pairs.sort_unstable_by_key(|x| x.0);
            let (remap_edge, remap_ends): (Vec<_>, Vec<_>) = remap_pairs.into_iter().unzip();
            let (hours_str, eh_edge, eh_idx) = if has_attrs {
                let (ee, ei): (Vec<_>, Vec<_>) = g.attrs.edge_hours.iter().map(|&[e, i]| (e, i)).unzip();
                (g.attrs.hours.clone(), ee, ei)
            } else {
                (Strs::new(), Vec::new(), Vec::new())
            };
            let mut net = Net {
                id: 0,
                n0,
                n,
                orig: orig.into(),
                arc_off: arc_off.into(),
                arcs: arcs.into(),
                remap_edge: remap_edge.into(),
                remap_ends: remap_ends.into(),
                lift_slack_m,
                lift_reach_m: lift_reach_m.into(),
                n_lift_nodes: special.len() as u32,
                lift_from,
                join_node: join_node.into(),
                join_kind: join_kind.into(),
                join_off: join_off.into(),
                join_levels: join_levels.into(),
                joins_cache: OnceLock::new(),
                flipped: flipped.into(),
                jun: Junctions::default(),
                ns: n,
                hours_str,
                eh_edge: eh_edge.into(),
                eh_idx: eh_idx.into(),
                parsed_hours: RwLock::new(FxHashMap::default()),
            };
            net.build_junctions(g, turns);
            net.adopt();
            net
        }
        fn bearing_out(&self, g: &WalkGraph, x: usize) -> f32 {
            let (a, pts) = (&self.arcs[x], g.edge_geom(self.arcs[x].edge()));
            if pts.len() < 2 {
                return 0.0;
            }
            let at = |i: usize| if a.rev() { pts[pts.len() - 1 - i] } else { pts[i] };
            let (p0, mut q, mut i) = (at(0), at(1), 1);
            let mut d = p0.dist_m(&q);
            while d < 4.0 && i + 1 < pts.len() {
                let r = at(i + 1);
                d += q.dist_m(&r);
                (q, i) = (r, i + 1);
            }
            let (dx, dy) = LocalFrame::new(p0).xy(q);
            ((dx.atan2(dy).to_degrees() + 360.0) % 360.0) as f32
        }
        pub fn transition(&self, g: &WalkGraph, u: u32, e_in: u32, e_out: u32) -> (f32, f32, bool) {
            if u >= self.n0 || u >= self.n {
                return (0.0, 0.0, false);
            }
            let r = self.out(u);
            let slot = |e: u32| self.arcs[r.clone()].iter().position(|a| a.edge() == e);
            let (Some(k), Some(i)) = (slot(e_in), slot(e_out)) else { return (0.0, 0.0, false) };
            let part = |on: u32| {
                Junctions::tri_idx(r.len(), k, i).map_or(0, |idx| self.node_matrix(g, u, on).map_or(0, |m| m[idx]))
            };
            let (t, c) = (part(rules::TURNS), part(rules::CROSS));
            (
                t as f32 * TRANS_UNIT_S,
                if c == TRANS_BLOCKED { 0.0 } else { c as f32 * TRANS_UNIT_S },
                c == TRANS_BLOCKED,
            )
        }
        pub(crate) fn node_matrix(&self, g: &WalkGraph, u: u32, on: u32) -> Option<Vec<u8>> {
            if u >= self.n0 {
                return None;
            }
            let r = self.out(u);
            let (deg, arcs) = (r.len(), &self.arcs[r.clone()]);
            if !(3..=64).contains(&deg) || arcs.iter().any(|a| a.edge() == NO_EDGE) {
                return None;
            }
            let (attrs, has_attrs) = (&g.attrs, g.attrs.fits(g));
            let (crossing_no, mapped) = (
                has_attrs && attrs.node(u) & NA_CROSSING_NO != 0,
                g.node_flags.get(u as usize).copied().unwrap_or(0) & (NF_CROSSING | NF_CROSSING_SIGNALS) != 0,
            );
            let info: Vec<_> = r
                .clone()
                .zip(arcs)
                .map(|(x, a)| {
                    let ed = &g.edges[a.edge() as usize];
                    let road = matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy);
                    let size = if !road {
                        RC_NONE
                    } else if has_attrs {
                        attrs.road(a.edge())
                    } else if ed.kind == EdgeKind::RoadBusy {
                        RC_SECONDARY
                    } else {
                        RC_MINOR
                    };
                    (
                        self.bearing_out(g, x),
                        ed.kind,
                        ed.flags & EF_AREA != 0,
                        size,
                        road,
                        road && has_attrs && attrs.edge(a.edge()) & EA_SIDEWALK_SEPARATE != 0,
                    )
                })
                .collect();
            let mut cost = Vec::with_capacity(deg * (deg - 1) / 2);
            for k in 0..deg {
                for i in k + 1..deg {
                    let (mut units, diff) = (0u32, (info[i].0 - info[k].0).rem_euclid(360.0));
                    let dev = 180.0 - diff.min(360.0 - diff);
                    if on & rules::TURNS != 0
                        && !info[k].2
                        && !info[i].2
                        && info[k].1 != EdgeKind::Platform
                        && info[i].1 != EdgeKind::Platform
                    {
                        if dev > 145.0 {
                            units += TURN_BACK_UNITS as u32;
                        } else if dev > 35.0 {
                            units += TURN_UNITS as u32;
                        }
                    }
                    let mut blocked = false;
                    if on & rules::CROSS != 0 {
                        let sweep = |cw: bool| {
                            info.iter()
                                .enumerate()
                                .filter(|&(j, inf)| {
                                    j != k && j != i && inf.4 && {
                                        let a = (inf.0 - info[k].0).rem_euclid(360.0);
                                        (cw && a > 0.0 && a < diff) || (!cw && a > diff)
                                    }
                                })
                                .fold((0u32, false), |(c, _), (_, inf)| (c + cross_units(inf.3) as u32, true))
                        };
                        let ((c_cw, r_cw), (c_ccw, r_ccw)) = (sweep(true), sweep(false));
                        blocked = crossing_no && !info[k].4 && !info[i].4 && r_cw && r_ccw;
                        if !blocked
                            && !mapped
                            && info[k].1 != EdgeKind::Crossing
                            && info[i].1 != EdgeKind::Crossing
                            && (!info[k].4 || !info[i].4 || info[k].5 || info[i].5)
                        {
                            units += c_cw.min(c_ccw);
                        }
                    }
                    cost.push(if blocked { TRANS_BLOCKED } else { units.min(TRANS_BLOCKED as u32 - 1) as u8 });
                }
            }
            Some(cost)
        }
        fn build_junctions(&mut self, g: &WalkGraph, turns: &[&[u8]]) {
            let on = rules::on();
            if on & (rules::TURNS | rules::CROSS) == 0 {
                return;
            }
            let found: Vec<_> = (0..self.n0.min(self.n))
                .into_par_iter()
                .filter_map(|u| {
                    let (deg, known) = (self.out(u).len(), turns.get(u as usize).copied().unwrap_or_default());
                    // (of another length: some of its ways are not loaded)
                    let c = if deg >= 3 && known.len() == deg * (deg - 1) / 2 {
                        std::borrow::Cow::Borrowed(known)
                    } else {
                        self.node_matrix(g, u, on)?.into()
                    };
                    c.iter().any(|&v| v > 0).then_some((u, c))
                })
                .collect();
            if found.is_empty() {
                return;
            }
            let (mut jun, mut next) =
                (Junctions { of: vec![NO_NODE; self.n as usize].into(), ..Default::default() }, self.n);
            for (j, (u, c)) in found.into_iter().enumerate() {
                let deg8 = u8::try_from(self.out(u).len()).unwrap();
                jun.of[u as usize] = j as u32;
                jun.base.push(next);
                jun.off.push(u32::try_from(jun.cost.len()).unwrap());
                jun.deg.push(deg8);
                jun.max.push(if c.contains(&TRANS_BLOCKED) {
                    TRANS_BLOCKED
                } else {
                    c.iter().copied().max().unwrap_or(0)
                });
                jun.cost.extend_from_slice(&c);
                next = next.checked_add(deg8 as u32).filter(|&v| v < NO_NODE).unwrap();
            }
            let states: Vec<u32> = (0..self.arcs.len())
                .into_par_iter()
                .map(|x| {
                    let a = &self.arcs[x];
                    let Some(j) = jun.of(a.head).filter(|_| a.edge() != NO_EDGE) else { return a.state };
                    self.arcs[self.out(a.head)]
                        .iter()
                        .position(|b| b.edge_dir == a.edge_dir ^ 1)
                        .map_or(a.state, |k| jun.base[j] + k as u32)
                })
                .collect();
            for (a, s) in self.arcs.iter_mut().zip(states) {
                a.state = s;
            }
            (self.ns, self.jun) = (next, jun);
        }
        #[inline]
        pub fn out(&self, node: u32) -> std::ops::Range<usize> {
            self.arc_off[node as usize] as usize..self.arc_off[node as usize + 1] as usize
        }
        pub fn visit_incident_edges(&self, node: u32, mut f: impl FnMut(u32) -> bool) -> bool {
            if node >= self.n {
                return false;
            }
            let (mut seen, mut n_seen, mut qi) = ([node; 16], 1usize, 0usize);
            while qi < n_seen {
                let u = seen[qi];
                qi += 1;
                for a in &self.arcs[self.out(u)] {
                    let e = a.edge();
                    if e == NO_EDGE {
                        if self.orig_node(a.head) == node && n_seen < seen.len() && !seen[..n_seen].contains(&a.head) {
                            seen[n_seen] = a.head;
                            n_seen += 1;
                        }
                    } else if f(e) {
                        return true;
                    }
                }
            }
            false
        }
        #[inline]
        pub fn orig_node(&self, node: u32) -> u32 {
            if node < self.n0 {
                node
            } else {
                self.orig[(node - self.n0) as usize]
            }
        }
        pub fn edge_arcs(&self, g: &WalkGraph, e: u32) -> EdgeArcs {
            let ed = &g.edges[e as usize];
            let (ia, ib) = self
                .remap_edge
                .binary_search(&e)
                .map(|i| (self.remap_ends[i][0], self.remap_ends[i][1]))
                .unwrap_or((ed.a, ed.b));
            let find = |tail: u32, key: u32| {
                let r = self.out(tail);
                let base = r.start;
                self.arcs[r].iter().position(|a| a.edge_dir == key).map_or(NO_NODE, |i| (base + i) as u32)
            };
            EdgeArcs { ia, ib, fwd: find(ia, e << 1), back: find(ib, e << 1 | 1) }
        }
        pub fn components(&self, g: &WalkGraph, p: &WalkProfile) -> Vec<u32> {
            let mut table = CostTable::new();
            table.fill_mode(p, false);
            let (ne, mut dsu) = (g.edges.len(), Dsu::new(self.n as usize));
            let (mut eflags, mut e_ia, mut e_ib) = (vec![0u8; ne], vec![0u32; ne], vec![0u32; ne]);
            for u in 0..self.n {
                for a in &self.arcs[self.out(u)] {
                    let e = a.edge();
                    if e == NO_EDGE {
                        if table.usable[a.cls as usize] {
                            dsu.union(u, a.head);
                        }
                        continue;
                    }
                    let eu = e as usize;
                    let (end, bit) = if !a.rev() { (&mut e_ia[eu], 1u8) } else { (&mut e_ib[eu], 2u8) };
                    *end = u;
                    if table.through(a) {
                        eflags[eu] |= bit;
                    }
                    if table.usable[a.cls as usize] {
                        eflags[eu] |= 4;
                    }
                }
            }
            for (e, ed) in g.edges.iter().enumerate() {
                let (f, b) = (eflags[e] & 1 != 0, eflags[e] & 2 != 0);
                if (f && b) || (ed.flags & (EF_ONEWAY_AB | EF_ONEWAY_BA) != 0 && (f || b)) {
                    dsu.union(e_ia[e], e_ib[e]);
                }
            }
            let check_barrier = table.head_mask & ARC_BARRIER != 0;
            let open = |n: u32| {
                !check_barrier
                    || g.node_flags.get(self.orig_node(n) as usize).copied().unwrap_or(0) & NF_NO_WHEELCHAIR == 0
            };
            for e in 0..ne {
                let (a, b) = (e_ia[e], e_ib[e]);
                e_ia[e] = if eflags[e] & 4 == 0 {
                    u32::MAX
                } else if open(a) {
                    dsu.find(a)
                } else if open(b) {
                    dsu.find(b)
                } else {
                    u32::MAX - 1 - e as u32
                };
            }
            e_ia
        }
        fn comp_lens(g: &WalkGraph, comp: &[u32]) -> FxHashMap<u32, f32> {
            let mut len = FxHashMap::<u32, f32>::default();
            for (e, &c) in comp.iter().enumerate() {
                if c != u32::MAX {
                    *len.entry(c).or_default() += g.edge_len_m(e as u32);
                }
            }
            len
        }
        pub fn step_free_crumbs(&self, g: &WalkGraph) -> Vec<bool> {
            let (comp, mut all) =
                (self.components(g, &WalkProfile::step_free(DEFAULT_SPEED_MPS)), Dsu::new(g.nodes.len()));
            for ed in &g.edges {
                all.union(ed.a, ed.b);
            }
            let (len, mut len_all) = (Self::comp_lens(g, &comp), FxHashMap::<u32, f32>::default());
            for (e, ed) in g.edges.iter().enumerate() {
                *len_all.entry(all.find(ed.a)).or_default() += g.edge_len_m(e as u32);
            }
            (0..g.edges.len())
                .map(|e| {
                    comp[e] != u32::MAX
                        && len[&comp[e]] < crate::SNAP_MIN_PIECE_M
                        && len_all[&all.find(g.edges[e].a)] > len[&comp[e]] + 0.5
                })
                .collect()
        }
        pub fn islands(&self, g: &WalkGraph, anchors: Option<&[u32]>) -> Vec<bool> {
            let comp = self.components(g, &WalkProfile::normal(DEFAULT_SPEED_MPS));
            let keep: FxHashMap<u32, f32> = match anchors {
                None => Self::comp_lens(g, &comp).into_iter().filter(|&(_, l)| l >= crate::ISLAND_M).collect(),
                Some(a) => a
                    .iter()
                    .filter_map(|&e| comp.get(e as usize))
                    .filter(|&&c| c != u32::MAX)
                    .map(|&c| (c, 0.0))
                    .collect(),
            };
            comp.iter().map(|&c| c != u32::MAX && !keep.contains_key(&c)).collect()
        }
        pub fn heap_bytes(&self) -> usize {
            self.arcs.len() * std::mem::size_of::<Arc>()
                + (self.arc_off.len() + self.orig.len() + self.lift_reach_m.len() + self.jun.of.len()) * 4
                + self.remap_edge.len() * 12
                + self.jun.base.len() * 10
                + self.jun.cost.len()
                + self.eh_edge.len() * 8
        }
    }

    /// Uniform spatial grid over edge geometry for nearest-edge snapping and bbox queries.
    pub(crate) mod index {
        use super::{class_cost, edge_class, lvl0};
        use crate::SnapOptions;
        use kante_core::{
            flat::Arr,
            geo::{planar, M_PER_DEG_LAT, REF_LAT},
            *,
        };
        use rayon::prelude::*;
        const MIN_CELL_M: f64 = 25.0;
        const MAX_CELLS: f64 = 8_000_000.0;
        const FRAME_SLACK: f32 = 1.03;
        #[derive(serde::Serialize, serde::Deserialize)]
        pub(crate) struct Grid {
            pub(crate) lat0: i32,
            pub(crate) lon0: i32,
            pub(crate) kx: f64,
            pub(crate) ky: f64,
            pub(crate) cell: f32,
            pub(crate) inv: f32,
            pub(crate) nx: i32,
            pub(crate) ny: i32,
            pub(crate) off: Arr<u32>,
            pub(crate) items: Arr<u32>,
            /// Of a part of the network, which may be towns far apart: where the cells of each block of `BLOCK` x `BLOCK`
            /// are in `off`. Empty: all cells are there, row by row.
            #[serde(skip)]
            pub(crate) blocks: Vec<u32>,
        }
        const BLOCK: i32 = 64;
        #[derive(Default, serde::Serialize, serde::Deserialize)]
        pub(crate) struct Crumbs {
            bits: Arr<u64>,
        }
        impl Crumbs {
            pub fn from_flags(flags: impl Iterator<Item = bool>) -> Crumbs {
                let mut bits = Vec::new();
                for (i, f) in flags.enumerate() {
                    if i % 64 == 0 {
                        bits.push(0u64);
                    }
                    if f {
                        *bits.last_mut().unwrap() |= 1 << (i % 64);
                    }
                }
                Crumbs { bits: bits.into() }
            }
            #[inline]
            pub fn contains(&self, e: u32) -> bool {
                self.bits.get(e as usize / 64).is_some_and(|w| w >> (e % 64) & 1 != 0)
            }
            pub fn heap_bytes(&self) -> usize {
                self.bits.len() * 8
            }
        }
        #[inline]
        pub(crate) fn edge_allowed(e: u32, ed: &WalkEdge, opts: &SnapOptions, crumbs: &Crumbs) -> bool {
            if opts.exclude_kinds & (1u32 << ed.kind as u8) != 0 {
                return false;
            }
            if let Some(l) = opts.level {
                let (la, lb) = (lvl0(ed.level_a), lvl0(ed.level_b));
                if l < la.min(lb) || l > la.max(lb) {
                    return false;
                }
            }
            opts.profile.as_ref().is_none_or(|p| {
                class_cost(edge_class(ed, ed.flags), p).is_some()
                    && !((p.wheelchair || p.stairs == StairsPref::Never) && crumbs.contains(e))
            })
        }
        impl Grid {
            pub fn empty() -> Grid {
                Grid {
                    lat0: 0,
                    lon0: 0,
                    kx: 1.0,
                    ky: 1.0,
                    cell: 25.0,
                    inv: 1.0 / 25.0,
                    nx: 0,
                    ny: 0,
                    off: vec![0u32].into(),
                    items: Arr::default(),
                    blocks: Vec::new(),
                }
            }
            pub fn build(g: &WalkGraph, part: bool) -> Grid {
                let none = (i32::MAX, i32::MAX, i32::MIN, i32::MIN);
                let mut bb = g
                    .geom
                    .par_chunks(1 << 16)
                    .map(|pts| {
                        pts.iter().fold(none, |b, p| (b.0.min(p.lat), b.1.min(p.lon), b.2.max(p.lat), b.3.max(p.lon)))
                    })
                    .reduce(|| none, |a, b| (a.0.min(b.0), a.1.min(b.1), a.2.max(b.2), a.3.max(b.3)));
                if bb.0 > bb.2 {
                    bb = (0, 0, 0, 0);
                }
                let (kx, ky) = (1e-7 * M_PER_DEG_LAT * REF_LAT.to_radians().cos(), 1e-7 * M_PER_DEG_LAT);
                let (w, h) = ((bb.3 as f64 - bb.1 as f64) * kx, (bb.2 as f64 - bb.0 as f64) * ky);
                let cell = ((w * h) / MAX_CELLS).sqrt().max(MIN_CELL_M);
                let (nx, ny) = ((w / cell).floor() as i32 + 1, (h / cell).floor() as i32 + 1);
                let mut grid = Grid {
                    lat0: bb.0,
                    lon0: bb.1,
                    kx,
                    ky,
                    cell: cell as f32,
                    inv: (1.0 / cell) as f32,
                    nx,
                    ny,
                    off: Vec::new().into(),
                    items: Vec::new().into(),
                    blocks: Vec::new(),
                };
                const CHUNK: usize = 4096;
                let gr = &grid;
                let mut chunks: Vec<Vec<u64>> = g
                    .edges
                    .par_chunks(CHUNK)
                    .enumerate()
                    .map(|(ci, es)| {
                        let (mut out, mut tmp) = (Vec::with_capacity(es.len() * 2), Vec::new());
                        for j in 0..es.len() {
                            let e = (ci * CHUNK + j) as u32;
                            tmp.clear();
                            gr.raster(g.edge_geom(e), &mut tmp);
                            tmp.sort_unstable();
                            tmp.dedup();
                            out.extend(tmp.iter().map(|&c| (c as u64) << 32 | e as u64));
                        }
                        out
                    })
                    .collect();
                let mut cells = nx as usize * ny as usize;
                if part {
                    (grid.blocks, cells) = (vec![u32::MAX; (grid.blocks_x() * (ny / BLOCK + 1)) as usize], 0);
                    for p in chunks.iter_mut().flatten() {
                        let (cx, cy) = ((*p >> 32) as i32 % nx, (*p >> 32) as i32 / nx);
                        let b = grid.block_of(cx, cy);
                        if grid.blocks[b] == u32::MAX {
                            grid.blocks[b] = cells as u32;
                            cells += (BLOCK * BLOCK) as usize;
                        }
                        *p = (grid.at(cx, cy).unwrap() as u64) << 32 | (*p & u32::MAX as u64);
                    }
                }
                let (mut off, mut items) = (vec![0u32; cells + 1], Vec::new());
                for &p in chunks.iter().flatten() {
                    off[(p >> 32) as usize + 1] += 1;
                }
                for i in 1..off.len() {
                    off[i] += off[i - 1];
                }
                items.resize(*off.last().unwrap() as usize, 0u32);
                let mut cur = off.clone();
                for &p in chunks.iter().flatten() {
                    let c = (p >> 32) as usize;
                    (items[cur[c] as usize], cur[c]) = (p as u32, cur[c] + 1);
                }
                (grid.off, grid.items) = (off.into(), items.into());
                grid
            }
            pub fn heap_bytes(&self) -> usize {
                (self.off.len() + self.items.len() + self.blocks.len()) * 4
            }
            #[inline]
            fn blocks_x(&self) -> i32 {
                self.nx / BLOCK + 1
            }
            #[inline]
            fn block_of(&self, cx: i32, cy: i32) -> usize {
                (cy / BLOCK * self.blocks_x() + cx / BLOCK) as usize
            }
            /// The cell's place in `off`, if there is anything near it.
            #[inline]
            fn at(&self, cx: i32, cy: i32) -> Option<usize> {
                if self.blocks.is_empty() {
                    return Some(cy as usize * self.nx as usize + cx as usize);
                }
                let b = self.blocks[self.block_of(cx, cy)];
                (b != u32::MAX).then(|| b as usize + (cy % BLOCK * BLOCK + cx % BLOCK) as usize)
            }
            #[inline]
            fn gxy(&self, p: &LatLon) -> (f32, f32) {
                (
                    ((p.lon as f64 - self.lon0 as f64) * self.kx) as f32,
                    ((p.lat as f64 - self.lat0 as f64) * self.ky) as f32,
                )
            }
            #[inline]
            fn ci(&self, v: f32, n: i32) -> i32 {
                ((v * self.inv).floor() as i32).clamp(0, n - 1)
            }
            #[inline]
            fn cell_items(&self, cx: i32, cy: i32) -> &[u32] {
                let Some(c) = self.at(cx, cy) else { return &[] };
                &self.items[self.off[c] as usize..self.off[c + 1] as usize]
            }
            pub(crate) fn raster(&self, pts: &[LatLon], out: &mut Vec<u32>) {
                let Some(first) = pts.first() else { return };
                let (mut ax, mut ay) = self.gxy(first);
                if pts.len() == 1 {
                    out.push((self.ci(ay, self.ny) * self.nx + self.ci(ax, self.nx)) as u32);
                    return;
                }
                let eps = self.cell * 1e-3;
                for p in &pts[1..] {
                    let (bx, by) = self.gxy(p);
                    let (cx0, cx1) = (self.ci(ax.min(bx) - eps, self.nx), self.ci(ax.max(bx) + eps, self.nx));
                    let (cy0, cy1) = (self.ci(ay.min(by) - eps, self.ny), self.ci(ay.max(by) + eps, self.ny));
                    if cx0 == cx1 || cy0 == cy1 || ay == by {
                        for cy in cy0..=cy1 {
                            for cx in cx0..=cx1 {
                                out.push((cy * self.nx + cx) as u32);
                            }
                        }
                    } else {
                        let (ymin, ymax, slope) = (ay.min(by), ay.max(by), (bx - ax) / (by - ay));
                        for cy in cy0..=cy1 {
                            let xa = ax + ((cy as f32 * self.cell - eps).max(ymin) - ay) * slope;
                            let xb = ax + (((cy + 1) as f32 * self.cell + eps).min(ymax) - ay) * slope;
                            for cx in self.ci(xa.min(xb) - eps, self.nx).max(cx0)
                                ..=self.ci(xa.max(xb) + eps, self.nx).min(cx1)
                            {
                                out.push((cy * self.nx + cx) as u32);
                            }
                        }
                    }
                    (ax, ay) = (bx, by);
                }
            }
            #[allow(clippy::too_many_arguments)]
            pub fn nearest(
                &self,
                g: &WalkGraph,
                crumbs: &Crumbs,
                skip: Option<&Crumbs>,
                p: LatLon,
                opts: &SnapOptions,
                k: usize,
                out: &mut Vec<Snap>,
            ) {
                out.clear();
                if k == 0 || self.items.is_empty() || opts.max_dist_m.is_nan() || opts.max_dist_m < 0.0 {
                    return;
                }
                let (px, py) = self.gxy(&p);
                let (fx, fy) = (px * self.inv, py * self.inv);
                let (pcx, pcy) = (fx.floor() as i32, fy.floor() as i32);
                let border = (fx - pcx as f32)
                    .min(1.0 - (fx - pcx as f32))
                    .min(fy - pcy as f32)
                    .min(1.0 - (fy - pcy as f32))
                    .max(0.0)
                    * self.cell;
                let (frame, mut bound, mut seen) = (LocalFrame::new(p), opts.max_dist_m, [u32::MAX; 64]);
                let max_ring = (opts.max_dist_m * FRAME_SLACK * self.inv).ceil() as i32 + 1;
                for r in 0..=max_ring {
                    if r > 0 && ((r - 1) as f32 * self.cell + border) > bound * FRAME_SLACK {
                        break;
                    }
                    let (x0, x1, y0, y1) = (pcx - r, pcx + r, pcy - r, pcy + r);
                    if x0 < 0 && y0 < 0 && x1 >= self.nx && y1 >= self.ny {
                        break;
                    }
                    if x1 < 0 || y1 < 0 || x0 >= self.nx || y0 >= self.ny {
                        continue;
                    }
                    for cy in y0.max(0)..=y1.min(self.ny - 1) {
                        let edge_row = cy == y0 || cy == y1;
                        let (mut cx, step) = (x0.max(0), if edge_row { 1 } else { (2 * r).max(1) });
                        if !edge_row && cx != x0 {
                            cx = x1;
                        }
                        while cx <= x1.min(self.nx - 1) {
                            let dx = (cx as f32 * self.cell - px).max(px - (cx + 1) as f32 * self.cell).max(0.0);
                            let dy = (cy as f32 * self.cell - py).max(py - (cy + 1) as f32 * self.cell).max(0.0);
                            if dx * dx + dy * dy <= (bound * FRAME_SLACK).powi(2) {
                                for &e in self.cell_items(cx, cy) {
                                    let h = (e.wrapping_mul(0x9E37_79B1) >> 26) as usize;
                                    if seen[h] == e {
                                        continue;
                                    }
                                    seen[h] = e;
                                    if !edge_allowed(e, &g.edges[e as usize], opts, crumbs)
                                        || skip.is_some_and(|s| s.contains(e))
                                    {
                                        continue;
                                    }
                                    if let Some(s) = project(g, e, &frame, bound) {
                                        if out.iter().any(|o| o.edge == e) {
                                            continue;
                                        }
                                        let at = out.partition_point(|o| {
                                            o.dist_m < s.dist_m || (o.dist_m == s.dist_m && o.edge < s.edge)
                                        });
                                        out.insert(at, s);
                                        out.truncate(k);
                                        if out.len() == k {
                                            bound = out[k - 1].dist_m;
                                        }
                                    }
                                }
                            }
                            cx += step;
                        }
                    }
                }
            }
            pub fn edges_in(&self, g: &WalkGraph, bbox: &BBox) -> Vec<u32> {
                let mut out = Vec::new();
                if self.items.is_empty() || bbox.min.lat > bbox.max.lat || bbox.min.lon > bbox.max.lon {
                    return out;
                }
                let ((x0, y0), (x1, y1)) = (self.gxy(&bbox.min), self.gxy(&bbox.max));
                if x1 < -self.cell
                    || y1 < -self.cell
                    || x0 > (self.nx + 1) as f32 * self.cell
                    || y0 > (self.ny + 1) as f32 * self.cell
                {
                    return out;
                }
                let (cx0, cx1, cy0, cy1) =
                    (self.ci(x0, self.nx), self.ci(x1, self.nx), self.ci(y0, self.ny), self.ci(y1, self.ny));
                for (cy, cx) in (cy0..=cy1).flat_map(|cy| (cx0..=cx1).map(move |cx| (cy, cx))) {
                    let items = self.cell_items(cx, cy);
                    if cy > cy0 && cy < cy1 && cx > cx0 && cx < cx1 {
                        out.extend_from_slice(items);
                    } else {
                        out.extend(items.iter().copied().filter(|&e| geom_hits_box(g.edge_geom(e), bbox)));
                    }
                }
                out.sort_unstable();
                out.dedup();
                out
            }
        }
        #[inline]
        fn project(g: &WalkGraph, e: u32, frame: &LocalFrame, bound: f32) -> Option<Snap> {
            let pts = g.edge_geom(e);
            let first = pts.first()?;
            let ((mut ax, mut ay), mut total) = (frame.xy32(*first), 0f32);
            let mut best = (ax * ax + ay * ay, 0usize, 0f32, 0f32);
            for (i, q) in pts[1..].iter().enumerate() {
                let (bx, by) = frame.xy32(*q);
                let (t, l) =
                    (planar::seg_t((0.0, 0.0), (ax, ay), (bx, by)), ((bx - ax).powi(2) + (by - ay).powi(2)).sqrt());
                let (qx, qy) = planar::lerp((ax, ay), (bx, by), t);
                if qx * qx + qy * qy < best.0 {
                    best = (qx * qx + qy * qy, i, t, total + l * t);
                }
                (ax, ay, total) = (bx, by, total + l);
            }
            if best.0.is_nan() || best.0 > bound * bound {
                return None;
            }
            let frac = if total > 0.0 { (best.3 / total).clamp(0.0, 1.0) } else { 0.0 };
            Some(Snap {
                edge: e,
                frac,
                pos: if pts.len() > 1 { pts[best.1].lerp(&pts[best.1 + 1], best.2) } else { *first },
                dist_m: best.0.sqrt(),
            })
        }
        fn geom_hits_box(pts: &[LatLon], b: &BBox) -> bool {
            pts.iter().any(|p| b.contains(p))
                || pts.windows(2).any(|w| {
                    let ((x0, y0), (dx, dy)) = (
                        (w[0].lon as f64, w[0].lat as f64),
                        ((w[1].lon - w[0].lon) as f64, (w[1].lat - w[0].lat) as f64),
                    );
                    let (mut t0, mut t1) = (0f64, 1f64);
                    for (p, q) in [
                        (-dx, x0 - b.min.lon as f64),
                        (dx, b.max.lon as f64 - x0),
                        (-dy, y0 - b.min.lat as f64),
                        (dy, b.max.lat as f64 - y0),
                    ] {
                        if p == 0.0 {
                            if q < 0.0 {
                                return false;
                            }
                        } else {
                            let r = q / p;
                            if p < 0.0 {
                                t0 = t0.max(r);
                            } else {
                                t1 = t1.min(r);
                            }
                            if t0 > t1 {
                                return false;
                            }
                        }
                    }
                    true
                })
        }
    }
}
