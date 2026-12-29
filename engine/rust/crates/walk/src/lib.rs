//! Snapping and pedestrian routing on a [`WalkGraph`].
//! Reported time is always `var_m / speed + fix_s` ([`WalkCost`]); route-choice preferences never leak into it.
macro_rules! cdef { ($v:vis $t:ty; $($n:ident = $e:expr),+ $(,)?) => { $($v const $n: $t = $e;)+ }; }

mod search;
use kante_core::*;
use net::index;
pub use search::{Heading, TURN_BACK_S};
use serde::Serialize;
use std::sync::Arc;

pub const WALKINDEX_SCHEMA: &str = "walkindex-v4";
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
    pub stairs_up: u16,
    pub stairs_down: u16,
    pub lifts: u8,
    pub escalators: u8,
    pub unmapped_level_changes: u8,
    pub geometry: Vec<LatLon>,
    pub levels: Vec<Level2>,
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
        let grid = index::Grid::build(graph);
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
        WalkRouter { graph, grid, net, crumbs, islands }
    }
    pub fn index(graph: &WalkGraph) -> WalkIndex {
        Self::build_index(graph, true)
    }
    pub fn with_index(graph: Arc<WalkGraph>, ix: WalkIndex) -> Option<Self> {
        if ix.nodes != graph.nodes.len() as u64 || ix.edges != graph.edges.len() as u64 {
            return None;
        }
        let WalkIndex { grid, mut net, crumbs, islands, .. } = ix;
        net.adopt();
        Some(WalkRouter { graph, grid, net, crumbs, islands })
    }
    fn snap_k(&self, p: LatLon, opts: &SnapOptions, skip: Option<&index::Crumbs>, k: usize) -> Vec<Snap> {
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
        let (i, j, legs, score) = search::route_between(&self.graph, &self.net, f, t, p, w, h)?;
        Some((i, j, path::build(self, &f[i].0, &t[j].0, p, &legs), score))
    }
    pub fn graph(&self) -> &Arc<WalkGraph> {
        &self.graph
    }
    pub fn snap(&self, p: LatLon, opts: &SnapOptions) -> Option<Snap> {
        self.snap_k(p, opts, None, 1).pop()
    }
    pub fn on_island(&self, edge: u32) -> bool {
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
        let opts = SnapOptions { max_dist_m: 0.0, level: None, profile: Some(*profile), exclude_kinds: 0 };
        self.graph.edges.get(edge as usize).is_some_and(|ed| index::edge_allowed(edge, ed, &opts, &self.crumbs))
    }
    pub fn snap_at(&self, edge: u32, frac: f32) -> Snap {
        let frac = frac.clamp(0.0, 1.0);
        Snap { edge, frac, pos: path::point_on_edge(&self.graph, edge, frac), dist_m: 0.0 }
    }
    pub fn one_to_many(&self, f: &Snap, t: &[Snap], p: &WalkProfile, max_s: f32) -> Vec<Option<WalkCost>> {
        search::one_to_many(&self.graph, &self.net, f, t, p, max_s)
    }
    pub fn many_to_many(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[Snap],
        p: &WalkProfile,
        max_s: f32,
    ) -> Vec<Option<WalkCost>> {
        search::many_to_many(&self.graph, &self.net, f, t, p, max_s)
    }
    pub fn many_to_many_raw(
        &self,
        f: &[(Snap, f32, f32)],
        t: &[Snap],
        p: &WalkProfile,
        max_s: f32,
    ) -> Vec<Option<(usize, WalkCost, f32)>> {
        search::many_to_many_raw(&self.graph, &self.net, f, t, p, max_s)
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
    pub fn quickest_many(
        &self,
        froms: &[(Snap, f32, f32)],
        targets: &[Snap],
        profile: &WalkProfile,
        max_time_s: f32,
    ) -> Vec<Option<(usize, WalkCost)>> {
        let (f, speed): (Vec<_>, f32) =
            (froms.iter().map(|&(s, m, _)| (s, m, 0.0)).collect(), profile.speed_mps.max(0.05));
        search::many_to_many_mode(&self.graph, &self.net, &f, targets, profile, max_time_s, true)
            .into_iter()
            .map(|r| r.filter(|r| walk_secs(r.1.var_m, r.1.fix_s, speed) <= max_time_s + 0.5).map(|r| (r.0, r.1)))
            .collect()
    }
    pub fn route(&self, f: &Snap, t: &Snap, p: &WalkProfile) -> Option<WalkPath> {
        search::route(&self.graph, &self.net, f, t, p).map(|l| path::build(self, f, t, p, &l))
    }
    pub fn edges_in(&self, bbox: &BBox) -> Vec<u32> {
        self.grid.edges_in(&self.graph, bbox)
    }
    pub fn components(&self, profile: &WalkProfile) -> Vec<u32> {
        self.net.components(&self.graph, profile)
    }
}

/// Polyline slicing and summary counts from raw search legs.
pub(crate) mod path {
    use crate::{
        net::{steps_as_ramp, C_KIND, K_BOARD, K_JUMP, NO_EDGE},
        search::Leg,
        WalkCost, WalkPath, WalkRouter,
    };
    use kante_core::{geo::polyline, *};

    #[derive(Clone, Copy, PartialEq)]
    enum Kind {
        Walk,
        Lift,
        Escalator,
        Jump,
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

    fn edge_slice(g: &WalkGraph, e: u32, f0: f32, f1: f32, cum: &mut Vec<f32>, out: &mut Vec<(LatLon, f32)>) {
        let (pts, start) = (g.edge_geom(e), out.len());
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

    fn going_down(ed: &WalkEdge, rev: bool, l0: Level2, l1: Level2) -> bool {
        if ed.flags & EF_UP_AB != 0 {
            rev
        } else if ed.flags & EF_UP_BA != 0 {
            !rev
        } else {
            l0 != LEVEL_NONE && l1 != LEVEL_NONE && l1 < l0
        }
    }

    pub(crate) fn build(r: &WalkRouter, from: &Snap, to: &Snap, profile: &WalkProfile, legs: &[Leg]) -> WalkPath {
        let g = &**r.graph();
        let (mut geometry, mut levels, mut cum, mut pts) = (vec![from.pos], vec![LEVEL_NONE], Vec::new(), Vec::new());
        let (mut cost, mut dist_m, mut up, mut down, mut jumps) = (WalkCost::default(), 0f32, 0f32, 0f32, 0u32);
        let (mut lifts, mut escalators, mut prev) = (0u32, 0u32, Kind::Walk);
        for leg in legs {
            (cost.var_m, cost.fix_s) = (cost.var_m + leg.var_m, cost.fix_s + leg.fix_s);
            let kind = if leg.edge == NO_EDGE {
                let jump = leg.cls & C_KIND == K_JUMP;
                if jump || leg.cls & C_KIND == K_BOARD {
                    geometry.push(*geometry.last().unwrap());
                    levels.push(LEVEL_NONE);
                }
                if jump {
                    jumps += 1;
                    Kind::Jump
                } else {
                    Kind::Lift
                }
            } else {
                let (ed, rev, scale) = (&r.net.edge_view(g, leg.edge), leg.f0 > leg.f1, (leg.f1 - leg.f0).abs());
                dist_m += leg.len_m;
                pts.clear();
                edge_slice(g, leg.edge, leg.f0, leg.f1, &mut cum, &mut pts);
                let v0 = geometry.len() - 1;
                for (i, &(p, f)) in pts.iter().enumerate() {
                    let l = level_at(ed, f);
                    if i == 0 {
                        if levels[v0] == LEVEL_NONE {
                            levels[v0] = l;
                        }
                    } else {
                        geometry.push(p);
                        levels.push(l);
                    }
                }
                let (l0, l1) = (level_at(ed, leg.f0), level_at(ed, leg.f1));
                match ed.kind {
                    EdgeKind::Steps if !steps_as_ramp(profile, ed.flags & EF_RAMP != 0) => {
                        let n = ed.steps as f32 * scale;
                        if going_down(ed, rev, l0, l1) {
                            down += n;
                        } else {
                            up += n;
                        }
                        Kind::Walk
                    }
                    EdgeKind::Escalator => Kind::Escalator,
                    EdgeKind::Lift => Kind::Lift,
                    _ => Kind::Walk,
                }
            };
            if kind == Kind::Lift && prev != Kind::Lift {
                lifts += 1;
            }
            if kind == Kind::Escalator && prev != Kind::Escalator {
                escalators += 1;
            }
            prev = kind;
        }
        let last = geometry.len() - 1;
        if !to.pos.is_none() && geometry[last].dist_m(&to.pos) < 5.0 {
            geometry[last] = to.pos;
        }
        WalkPath {
            cost,
            dist_m,
            stairs_up: up.round() as u16,
            stairs_down: down.round() as u16,
            lifts: lifts.min(255) as u8,
            escalators: escalators.min(255) as u8,
            unmapped_level_changes: jumps.min(255) as u8,
            geometry,
            levels,
        }
    }
}

/// Directed routing graph with per-profile cost table, level/lift splitting, and spatial snapping grid.
pub(crate) mod net {
    use kante_core::{flat::Arr, util::build_csr, *};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::borrow::Cow;

    cdef!(pub(crate) u32; NO_EDGE = u32::MAX >> 1, NO_NODE = u32::MAX);
    cdef!(pub(crate) u8;
        C_KIND = 0x0f, C_WC_BLOCK = 1 << 4, C_ROUGH = 1 << 5, C_X = 1 << 6, C_Y = 1 << 7,
        K_BOARD = 12, K_ALIGHT = 13, K_JUMP = 14,
        ARC_BARRIER = 1, ARC_NO_FWD = 2, ARC_NO_BACK = 4,
    );
    cdef!(pub(crate) f32;
        JUMP_M_PER_HALF_LEVEL = 3.0, JUMP_PENALTY_S = 20.0, RAMP_FACTOR = 1.5,
        AVOID_STAIRS_MULT = 3.0, AVOID_STAIRS_FLIGHT_S = 25.0,
    );

    #[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
    #[repr(C)]
    pub(crate) struct Arc {
        pub head: u32,
        pub edge_dir: u32,
        pub len_m: f32,
        pub cls: u8,
        pub head_block: u8,
        pub share: u16,
    }
    kante_core::flat_struct!(Arc: u32, u32, f32, u8, u8, u16);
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
        pub gen_m: [f32; 256],
        pub gen_c: [f32; 256],
        pub var_m: [f32; 256],
        pub fix_m: [f32; 256],
        pub fix_c: [f32; 256],
        pub usable: [bool; 256],
        pub head_mask: u8,
        pub dir_mask: u8,
    }
    impl CostTable {
        pub fn new() -> Self {
            CostTable {
                gen_m: [f32::INFINITY; 256],
                gen_c: [0.0; 256],
                var_m: [0.0; 256],
                fix_m: [0.0; 256],
                fix_c: [0.0; 256],
                usable: [false; 256],
                head_mask: ARC_NO_FWD,
                dir_mask: ARC_NO_FWD,
            }
        }
        pub fn fill_mode(&mut self, p: &WalkProfile, walked: bool) {
            let speed = p.speed_mps.max(0.05);
            self.dir_mask = if p.backwards { ARC_NO_BACK } else { ARC_NO_FWD };
            self.head_mask = if p.wheelchair { ARC_BARRIER } else { 0 } | self.dir_mask;
            for c in 0..256usize {
                match class_cost(c as u8, p) {
                    Some(cc) => {
                        let m = if walked { 1.0 } else { cc.pen_mult };
                        self.gen_m[c] = (cc.var_m / speed + cc.fix_m) * m;
                        self.gen_c[c] = (cc.fix_c + if walked { 0.0 } else { cc.pen_c }) / 65535.0;
                        self.var_m[c] = cc.var_m;
                        self.fix_m[c] = cc.fix_m;
                        self.fix_c[c] = cc.fix_c / 65535.0;
                        self.usable[c] = true;
                    }
                    None => {
                        self.gen_m[c] = f32::INFINITY;
                        (self.gen_c[c], self.var_m[c], self.fix_m[c], self.fix_c[c], self.usable[c]) =
                            (0.0, 0.0, 0.0, 0.0, false);
                    }
                }
            }
        }
        #[inline]
        pub fn through(&self, a: &Arc) -> bool {
            self.usable[a.cls as usize] && a.head_block & self.head_mask == 0
        }
        #[inline]
        pub fn arc(&self, a: &Arc, scale: f32) -> (f32, f32, f32) {
            let c = a.cls as usize;
            if !self.usable[c] || a.head_block & self.dir_mask != 0 {
                return (f32::INFINITY, 0.0, 0.0);
            }
            let (l, sh) = (a.len_m * scale, a.share as f32 * scale);
            (l * self.gen_m[c] + sh * self.gen_c[c], l * self.var_m[c], l * self.fix_m[c] + sh * self.fix_c[c])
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
        pub flipped: Arr<u32>,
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
    fn floors_at(ends: &[End], group: &mut Vec<u8>) -> Option<Vec<Level2>> {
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
            return Some(known);
        }
        let l = known[0];
        if l == 0 || ends.iter().any(|e| !e.flat && e.level == LEVEL_NONE) {
            return None;
        }
        let off_ground = if l < 0 { EF_TUNNEL | EF_INDOOR } else { EF_BRIDGE };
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
        Some(vec![l, LEVEL_NONE])
    }

    impl Net {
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
            let n0 = u32::try_from(g.nodes.len())
                .ok()
                .filter(|&v| v < NO_NODE)
                .expect("walk graph node count exceeds u32::MAX - 1");
            assert!(g.edges.len() < (u32::MAX / 2) as usize && g.geom.len() <= u32::MAX as usize);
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
                let Some(levels) = floors_at(&end_info, &mut floor_of) else { continue };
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
            let mut arcs = vec![
                Arc { head: 0, edge_dir: 0, len_m: 0.0, cls: 0, head_block: 0, share: 0 };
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
                let (cls, len_m) = (
                    edge_class(ed, flags),
                    g.edge_len_m(e).max(g.nodes[ed.a as usize].dist_m(&g.nodes[ed.b as usize])),
                );
                let (ab, ba) = (ed.flags & EF_ONEWAY_BA == 0, ed.flags & EF_ONEWAY_AB == 0);
                for (tail, head, end_node, dir, edge_dir) in
                    [(ia, ib, ed.b, dir_bits(ab, ba), e << 1), (ib, ia, ed.a, dir_bits(ba, ab), e << 1 | 1)]
                {
                    let head_block = if nflag(end_node) & NF_NO_WHEELCHAIR != 0 { ARC_BARRIER } else { 0 } | dir;
                    push_arc(tail, Arc { head, edge_dir, len_m, cls, head_block, share });
                }
            }
            for &(t, h, cls, len_m) in &virt {
                push_arc(t, Arc { head: h, edge_dir: NO_EDGE << 1, len_m, cls, head_block: 0, share: 65535 });
            }
            arc_off.truncate(n as usize + 1);
            let mut remap_pairs: Vec<_> = remap.into_iter().collect();
            remap_pairs.sort_unstable_by_key(|x| x.0);
            let (remap_edge, remap_ends): (Vec<_>, Vec<_>) = remap_pairs.into_iter().unzip();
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
                flipped: flipped.into(),
            };
            net.adopt();
            net
        }
        #[inline]
        pub fn out(&self, node: u32) -> std::ops::Range<usize> {
            self.arc_off[node as usize] as usize..self.arc_off[node as usize + 1] as usize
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
        }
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
            pub fn build(g: &WalkGraph) -> Grid {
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
                };
                const CHUNK: usize = 4096;
                let gr = &grid;
                let chunks: Vec<Vec<u64>> = g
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
                let cells = nx as usize * ny as usize;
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
                let c = cy as usize * self.nx as usize + cx as usize;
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
