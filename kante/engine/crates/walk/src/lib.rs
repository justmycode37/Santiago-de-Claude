//! Snapping, pedestrian routing, kerb-offset geometry, and turn-by-turn steps on a [`WalkGraph`].
//!
//! Reported time is always `var_m / speed + fix_s` ([`WalkCost`]); route-choice preferences
//! (road/rough/car-only/separate-sidewalk/favoured multipliers, junction turns, unmapped crossings,
//! opening hours, slope effort, avoid-stairs, and `Heading` turn-back) never leak into reported time.

mod net;
mod search;

pub use net::{rules, LevelJoin, LevelJoinKind};
pub use search::{Heading, TURN_BACK_S};

use kante_core::*;
use net::index;
use serde::Serialize;
use std::sync::Arc;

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
    pub fn new(graph: Arc<WalkGraph>) -> Self {
        let grid = index::Grid::build(&graph);
        let net = net::Net::build(&graph);
        let crumbs = index::Crumbs::from_flags(net.step_free_crumbs(&graph).into_iter());
        let islands = index::Crumbs::from_flags(net.islands(&graph, None).into_iter());
        WalkRouter { graph, grid, net, crumbs, islands, last_closed: Default::default() }
    }

    pub fn index(graph: &WalkGraph) -> WalkIndex {
        let release = || {
            graph.edges.release();
            graph.geom.release();
        };
        let grid = index::Grid::build(graph);
        release();
        let net = net::Net::build(graph);
        release();
        let crumbs = index::Crumbs::from_flags(net.step_free_crumbs(graph).into_iter());
        graph.edges.release();
        let islands = index::Crumbs::from_flags(net.islands(graph, None).into_iter());
        graph.edges.release();
        WalkIndex { nodes: graph.nodes.len() as u64, edges: graph.edges.len() as u64, grid, net, crumbs, islands }
    }

    pub fn with_index(graph: Arc<WalkGraph>, ix: WalkIndex) -> Option<Self> {
        if ix.nodes != graph.nodes.len() as u64 || ix.edges != graph.edges.len() as u64 {
            return None;
        }
        let WalkIndex { grid, mut net, crumbs, islands, .. } = ix;
        net.adopt();
        Some(WalkRouter { graph, grid, net, crumbs, islands, last_closed: Default::default() })
    }

    pub fn graph(&self) -> &Arc<WalkGraph> {
        &self.graph
    }
    pub fn snap(&self, p: LatLon, opts: &SnapOptions) -> Option<Snap> {
        let mut out = Vec::with_capacity(1);
        self.grid.nearest(&self.graph, &self.crumbs, None, p, opts, 1, &mut out);
        out.pop()
    }
    pub fn on_island(&self, edge: u32) -> bool {
        self.islands.contains(edge)
    }
    pub fn set_stops(&mut self, edges: &[u32]) {
        self.islands = index::Crumbs::from_flags(self.net.islands(&self.graph, Some(edges)).into_iter());
    }
    pub fn snap_mainland(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap> {
        let mut out = Vec::with_capacity(k.min(64) + 1);
        self.grid.nearest(&self.graph, &self.crumbs, Some(&self.islands), p, opts, k, &mut out);
        out
    }
    pub fn snap_candidates(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap> {
        let mut out = Vec::with_capacity(k.min(64) + 1);
        self.grid.nearest(&self.graph, &self.crumbs, None, p, opts, k, &mut out);
        out
    }
    pub fn usable(&self, edge: u32, profile: &WalkProfile) -> bool {
        self.graph.edges.get(edge as usize).is_some_and(|ed| {
            index::edge_allowed(edge, ed, &SnapOptions { max_dist_m: 0.0, level: None, profile: Some(*profile), exclude_kinds: 0 }, &self.crumbs)
        })
    }
    pub fn snap_at(&self, edge: u32, frac: f32) -> Snap {
        let frac = frac.clamp(0.0, 1.0);
        Snap { edge, frac, pos: path::point_on_edge(&self.graph, edge, frac), dist_m: 0.0 }
    }
    pub fn one_to_many(&self, from: &Snap, targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<Option<WalkCost>> {
        search::one_to_many(&self.graph, &self.net, from, targets, profile, max_time_s)
    }
    pub fn many_to_many(&self, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<Option<WalkCost>> {
        search::many_to_many(&self.graph, &self.net, froms, targets, profile, max_time_s)
    }
    pub fn many_to_many_raw(&self, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<Option<(usize, WalkCost, f32)>> {
        search::many_to_many_raw(&self.graph, &self.net, froms, targets, profile, max_time_s)
    }
    pub fn arcs_at(&self, node: u32) -> Vec<(u32, u32, u32, u8, f32, u8)> {
        let mut out = Vec::new();
        for r in 0..self.net.n {
            if self.net.orig_node(r) == node {
                for a in &self.net.arcs[self.net.out(r)] {
                    out.push((r, self.net.orig_node(a.head), a.edge(), a.cls, a.len_m, a.head_block & 7));
                }
            }
        }
        out
    }
    pub fn route_between(&self, froms: &[(Snap, f32, f32)], tos: &[(Snap, f32, f32)], profile: &WalkProfile) -> Option<(usize, usize, WalkPath, f32)> {
        self.route_between_heading(froms, tos, profile, None)
    }
    pub fn route_between_heading(&self, froms: &[(Snap, f32, f32)], tos: &[(Snap, f32, f32)], profile: &WalkProfile, heading: Option<&Heading>) -> Option<(usize, usize, WalkPath, f32)> {
        let (i, j, legs, gen) = search::route_between(&self.graph, &self.net, froms, tos, profile, false, heading)?;
        Some((i, j, path::build(self, &froms[i].0, &tos[j].0, profile, &legs), gen))
    }
    pub fn quickest_between(&self, froms: &[(Snap, f32, f32)], tos: &[(Snap, f32, f32)], profile: &WalkProfile) -> Option<(usize, usize, WalkPath, f32)> {
        let plain = |v: &[(Snap, f32, f32)]| v.iter().map(|&(s, m, _)| (s, m, 0.0)).collect::<Vec<_>>();
        let (f, t) = (plain(froms), plain(tos));
        let (i, j, legs, secs) = search::route_between(&self.graph, &self.net, &f, &t, profile, true, None)?;
        Some((i, j, path::build(self, &f[i].0, &t[j].0, profile, &legs), secs))
    }
    pub fn closed_ways(&self, at: Option<WalkTime>) -> Arc<[u32]> {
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
        self.net.closed_among(ways, at)
    }
    pub fn hours_within(&self, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<u32> {
        search::hours_within(&self.graph, &self.net, froms, targets, profile, max_time_s)
    }
    pub fn quickest_many(&self, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<Option<(usize, WalkCost)>> {
        let f: Vec<_> = froms.iter().map(|&(s, m, _)| (s, m, 0.0)).collect();
        let speed = profile.speed_mps.max(0.05);
        search::many_to_many_mode(&self.graph, &self.net, &f, targets, profile, max_time_s, true)
            .into_iter()
            .map(|r| r.filter(|r| walk_secs(r.1.var_m, r.1.fix_s, speed) <= max_time_s + 0.5).map(|r| (r.0, r.1)))
            .collect()
    }
    pub fn route(&self, from: &Snap, to: &Snap, profile: &WalkProfile) -> Option<WalkPath> {
        let legs = search::route(&self.graph, &self.net, from, to, profile)?;
        Some(path::build(self, from, to, profile, &legs))
    }
    pub fn route_edges(&self, from: &Snap, to: &Snap, profile: &WalkProfile) -> Option<Vec<(u32, f32, f32)>> {
        let legs = search::route(&self.graph, &self.net, from, to, profile)?;
        Some(legs.iter().filter(|l| l.edge != net::NO_EDGE).map(|l| (l.edge, l.f0, l.f1)).collect())
    }
    pub fn transition(&self, node: u32, e_in: u32, e_out: u32) -> (f32, f32, bool) {
        self.net.transition(&self.graph, node, e_in, e_out)
    }
    pub fn edges_in(&self, bbox: &BBox) -> Vec<u32> {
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
            grid_cell_m: self.grid.cell_m(),
            grid_cells: self.grid.cells(),
            grid_entries: self.grid.entries(),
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

    pub const CROSS_M: f32 = 30.0;
    pub const MIN_RUN_M: f32 = 8.0;
    pub const SIDE_M: f64 = 1.5;
    pub const SWITCH_SEG_M: f64 = 20.0;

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

    pub(crate) fn piece(g: &WalkGraph, e: u32, rev: bool, v0: u32, v1: u32, len_m: f32, cross_end: bool) -> Option<KerbPiece> {
        let ed = &g.edges[e as usize];
        if !matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) || ed.flags & (EF_INDOOR | EF_AREA) != 0 {
            return None;
        }
        let k = g.attrs.kerb(e);
        let by_size = match g.attrs.road(e) {
            RC_MINOR => 5.0,
            RC_TERTIARY => 6.5,
            RC_SECONDARY => 7.0,
            RC_PRIMARY => 7.5,
            RC_TRUNK => 8.0,
            _ => return None,
        };
        let tagged_w = ((k & KB_WIDTH) >> KB_WIDTH_SHIFT) as f32;
        let half = (if tagged_w > 0.0 { tagged_w } else { by_size }) / 2.0;
        let tagged = k & KB_TAGGED != 0;
        let (mut l, mut r) = (k & KB_LEFT != 0, k & KB_RIGHT != 0);
        if rev {
            std::mem::swap(&mut l, &mut r);
        }
        let at = |has: bool| (if has { half + 1.0 } else if tagged { half - 0.5 } else { half }).clamp(1.5, 8.0);
        Some(KerbPiece {
            v0,
            v1,
            left_m: at(l),
            right_m: at(r),
            pref: match (l, r) {
                (true, false) => 1,
                (false, true) => -1,
                _ => 0,
            },
            fixed: (k & KB_NO_GUESS != 0 && l == r) || ed.flags & (EF_TUNNEL | EF_COVERED) != 0,
            cross_end,
            len_m,
        })
    }

    type Xy = (f64, f64);
    fn sub(a: Xy, b: Xy) -> Xy { (a.0 - b.0, a.1 - b.1) }
    fn len(a: Xy) -> f64 { a.0.hypot(a.1) }
    fn dot(a: Xy, b: Xy) -> f64 { a.0 * b.0 + a.1 * b.1 }
    fn cross(a: Xy, b: Xy) -> f64 { a.0 * b.1 - a.1 * b.0 }
    fn left_normal(d: Xy) -> Xy { let l = len(d); (-d.1 / l, d.0 / l) }

    pub fn apply(geometry: &mut [LatLon], pieces: &[KerbPiece], shift: u32, path_end: u32, pinned: &[u32]) -> bool {
        let n = geometry.len();
        if n < 3 || pieces.is_empty() || rules::on() & rules::KERB == 0 {
            return false;
        }
        let frame = LocalFrame::new(geometry[0]);
        let xy: Vec<Xy> = geometry.iter().map(|&p| frame.xy(p)).collect();
        let fixed_ends: Vec<usize> = pieces.iter().filter(|p| p.fixed).flat_map(|p| [(p.v0 + shift) as usize, (p.v1 + shift) as usize]).collect();
        let fixed_at = |v: usize| v == 0 || v + 1 == n || pinned.contains(&(v as u32)) || fixed_ends.contains(&v);

        let mut runs = Vec::new();
        let mut i = 0;
        while i < pieces.len() {
            if pieces[i].fixed {
                i += 1;
                continue;
            }
            let mut j = i;
            while j + 1 < pieces.len() && !pieces[j + 1].fixed && pieces[j + 1].v0 == pieces[j].v1 {
                j += 1;
            }
            runs.push(&pieces[i..=j]);
            i = j + 1;
        }

        let mut moved = Vec::new();
        for run in runs {
            if run.iter().map(|p| p.len_m).sum::<f32>() < MIN_RUN_M {
                continue;
            }
            let (first, last) = ((run[0].v0 + shift) as usize, (run[run.len() - 1].v1 + shift) as usize);
            if last >= n || first >= last {
                continue;
            }
            let seg = |s: usize| sub(xy[s + 1], xy[s]);
            let dir = |k: usize| (k..last).chain((first..k).rev()).map(seg).find(|d| len(*d) > 0.01);
            let dir_back = |k: usize| (first..=k).rev().chain(k + 1..last).map(seg).find(|d| len(*d) > 0.01);
            let beside = |p: Xy, at: usize, s: usize| dir(s).map_or(0.0, |d| cross(d, sub(p, xy[at])) / len(d));
            let side = |off: f64| if off > SIDE_M { 1i8 } else if off < -SIDE_M { -1 } else { 0 };
            let entry_off = if first > 0 && !fixed_at(first) { beside(xy[first - 1], first, first) } else { 0.0 };
            let exit_off = if last + 1 < n && !fixed_at(last) { beside(xy[last + 1], last, last.saturating_sub(1).max(first)) } else { 0.0 };

            let crossable = |v: usize| v > first && v < last && len(sub(xy[v], xy[v - 1])) <= SWITCH_SEG_M && len(sub(xy[v + 1], xy[v])) <= SWITCH_SEG_M;
            let (mut subs, mut s0) = (Vec::new(), 0);
            for (k, p) in run.iter().enumerate() {
                if (p.cross_end && crossable((p.v1 + shift) as usize)) || k + 1 == run.len() {
                    subs.push((s0, k));
                    s0 = k + 1;
                }
            }
            let cost: Vec<[f64; 2]> = subs
                .iter()
                .enumerate()
                .map(|(si, &(a, b))| {
                    let mut c = [0f64; 2];
                    for p in &run[a..=b] {
                        if p.pref == 1 { c[1] += p.len_m as f64; } else if p.pref == -1 { c[0] += p.len_m as f64; }
                        let (p0, p1) = ((p.v0 + shift) as usize, (p.v1 + shift) as usize);
                        for k in p0 + 1..=p1 {
                            if k >= last || (k == p1 && p.cross_end && crossable(k)) {
                                continue;
                            }
                            let (din, dout) = (sub(xy[k], xy[k - 1]), sub(xy[k + 1], xy[k]));
                            if len(din) >= 0.01 && len(dout) >= 0.01 {
                                let t = cross(din, dout).atan2(dot(din, dout));
                                c[0] -= p.left_m as f64 * t;
                                c[1] += p.right_m as f64 * t;
                            }
                        }
                    }
                    let add_end = |s: i8, c: &mut [f64; 2]| {
                        if s == 1 { c[1] += CROSS_M as f64; } else if s == -1 { c[0] += CROSS_M as f64; }
                    };
                    if si == 0 { add_end(side(entry_off), &mut c); }
                    if si + 1 == subs.len() { add_end(side(exit_off), &mut c); }
                    c
                })
                .collect();
            let m = subs.len();
            let (mut best, mut from) = (vec![[0f64; 2]; m], vec![[0usize; 2]; m]);
            best[0] = cost[0];
            for si in 1..m {
                for s in 0..2 {
                    let (stay, swap) = (best[si - 1][s], best[si - 1][1 - s] + CROSS_M as f64);
                    (best[si][s], from[si][s]) = if stay <= swap { (stay, s) } else { (swap, 1 - s) };
                    best[si][s] += cost[si][s];
                }
            }
            let mut chosen = vec![0usize; m];
            chosen[m - 1] = usize::from(best[m - 1][0] > best[m - 1][1]);
            for si in (1..m).rev() {
                chosen[si - 1] = from[si][chosen[si]];
            }
            let mut sign = vec![0f64; run.len()];
            for (si, &(a, b)) in subs.iter().enumerate() {
                for k in a..=b {
                    sign[k] = if chosen[si] == 0 { run[k].left_m as f64 } else { -(run[k].right_m as f64) };
                }
            }

            let piece_of_seg = |s: usize| run.iter().position(|p| s >= (p.v0 + shift) as usize && s < (p.v1 + shift) as usize);
            let (mut run_moved, mut on_line) = (Vec::new(), Vec::new());
            for (k, &pt_k) in xy.iter().enumerate().take(last + 1).skip(first) {
                if fixed_at(k) {
                    continue;
                }
                let oin = (k > first).then(|| piece_of_seg(k - 1).map(|i| sign[i])).flatten();
                let oout = (k < last).then(|| piece_of_seg(k).map(|i| sign[i])).flatten();
                let mut o = match (oin, oout) {
                    (Some(a), Some(b)) if a.signum() != b.signum() => {
                        on_line.push(k);
                        continue;
                    }
                    (Some(a), Some(b)) => (a + b) / 2.0,
                    (Some(a), None) | (None, Some(a)) => a,
                    (None, None) => continue,
                };
                for (end, off, walk_end) in [(first, entry_off, first <= shift as usize), (last, exit_off, last >= path_end as usize)] {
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
                            let reach = (o.abs() / cos).min(2.0 * o.abs()).min(o.abs().max(len(a).min(len(b))));
                            let u = (mid.0 / len(mid), mid.1 / len(mid));
                            (u.0 * reach * o.signum(), u.1 * reach * o.signum())
                        }
                    }
                    (Some(a), None) | (None, Some(a)) => {
                        let na = left_normal(a);
                        (na.0 * o, na.1 * o)
                    }
                    (None, None) => continue,
                };
                run_moved.push((k, (pt_k.0 + d.0, pt_k.1 + d.1)));
            }
            let mut at: Vec<Xy> = xy[first..=last].to_vec();
            for &(k, p) in &run_moved {
                at[k - first] = p;
            }
            for _ in 0..=last - first {
                let mut again = false;
                for k in first..last {
                    let (a, b) = (k - first, k + 1 - first);
                    let keep = |v: usize| fixed_at(v) || on_line.contains(&v);
                    if dot(sub(at[b], at[a]), sub(xy[k + 1], xy[k])) < -1e-9 && !keep(k) && !keep(k + 1) {
                        let mid = ((at[a].0 + at[b].0) / 2.0, (at[a].1 + at[b].1) / 2.0);
                        (at[a], at[b]) = (mid, mid);
                        again = true;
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
    use crate::net::{steps_as_ramp, C_KIND, K_BOARD, K_JUMP, NO_EDGE};
    use crate::search::Leg;
    use crate::{steps, Cover, WalkCost, WalkPath, WalkRouter};
    use kante_core::*;

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) enum Dir { Up, Down, Unknown }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) enum Cat { Walk, Platform, Cross, Stairs(Dir), Ramp(Dir), Escalator(Dir), Walkway, Lift, Jump }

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

    fn edge_slice(g: &WalkGraph, e: u32, f0: f32, f1: f32, cum: &mut Vec<f32>, out: &mut Vec<(LatLon, f32)>) {
        let pts = g.edge_geom(e);
        let start = out.len();
        if pts.len() < 2 {
            let p = pts.first().copied().unwrap_or(LatLon::NONE);
            out.extend([(p, f0), (p, f1)]);
            return;
        }
        cum.clear();
        cum.push(0.0);
        for w in pts.windows(2) {
            cum.push(cum[cum.len() - 1] + w[0].dist_m(&w[1]));
        }
        let total = cum[cum.len() - 1];
        let (lo, hi) = (f0.min(f1), f0.max(f1));
        if total <= 0.0 {
            out.extend([(pts[0], lo), (pts[pts.len() - 1], hi)]);
        } else {
            let at = |f: f32| {
                if f <= 0.0 { return pts[0]; }
                if f >= 1.0 { return pts[pts.len() - 1]; }
                let d = f * total;
                let j = cum.partition_point(|&c| c <= d).clamp(1, pts.len() - 1);
                let seg = cum[j] - cum[j - 1];
                pts[j - 1].lerp(&pts[j], if seg > 0.0 { ((d - cum[j - 1]) / seg).clamp(0.0, 1.0) } else { 0.0 })
            };
            out.push((at(lo), lo));
            for i in 1..pts.len() - 1 {
                let f = cum[i] / total;
                if f > lo + 1e-6 && f < hi - 1e-6 {
                    out.push((pts[i], f));
                }
            }
            out.push((at(hi), hi));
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
        let mut left = f * kante_core::geo::polyline::length_m(pts);
        for w in pts.windows(2) {
            let l = w[0].dist_m(&w[1]);
            if left <= l {
                return w[0].lerp(&w[1], if l > 0.0 { left / l } else { 0.0 });
            }
            left -= l;
        }
        pts[pts.len() - 1]
    }

    fn vertical_dir(ed: &WalkEdge, rev: bool, l0: Level2, l1: Level2) -> Dir {
        if ed.flags & EF_UP_AB != 0 {
            if rev { Dir::Down } else { Dir::Up }
        } else if ed.flags & EF_UP_BA != 0 {
            if rev { Dir::Up } else { Dir::Down }
        } else if l0 != LEVEL_NONE && l1 != LEVEL_NONE && l0 != l1 {
            if l1 > l0 { Dir::Up } else { Dir::Down }
        } else {
            Dir::Unknown
        }
    }

    pub(crate) fn build(r: &WalkRouter, from: &Snap, to: &Snap, profile: &WalkProfile, legs: &[Leg]) -> WalkPath {
        let g = &**r.graph();
        let (mut geometry, mut levels) = (vec![from.pos], vec![LEVEL_NONE]);
        let (mut pieces, mut cum, mut pts) = (Vec::with_capacity(legs.len()), Vec::new(), Vec::new());
        let mut cost = WalkCost::default();
        let (mut dist_m, mut up, mut down, mut climb_m, mut descent_m) = (0f32, 0f32, 0f32, 0f32, 0f32);
        let slopes = (g.slopes.len() == g.edges.len()).then_some(&g.slopes);

        for leg in legs {
            cost.var_m += leg.var_m;
            cost.fix_s += leg.fix_s;
            let leg_cost = WalkCost { var_m: leg.var_m, fix_s: leg.fix_s };
            if leg.edge == NO_EDGE {
                let v0 = geometry.len() as u32 - 1;
                let jump = leg.cls & C_KIND == K_JUMP;
                if jump || leg.cls & C_KIND == K_BOARD {
                    geometry.push(geometry[v0 as usize]);
                    levels.push(LEVEL_NONE);
                }
                pieces.push(Piece {
                    cat: if jump { Cat::Jump } else { Cat::Lift },
                    edge: NO_EDGE, cls: leg.cls, kind: EdgeKind::Lift, flags: 0, name: 0, dist: 0.0, cost: leg_cost,
                    l0: LEVEL_NONE, l1: LEVEL_NONE, v0, v1: geometry.len() as u32 - 1, end_node: leg.end_node, steps: 0.0, rev: false,
                });
                continue;
            }
            let ed = &r.net.edge_view(g, leg.edge);
            let (rev, scale, d) = (leg.f0 > leg.f1, (leg.f1 - leg.f0).abs(), leg.len_m);
            dist_m += d;
            if let Some(sl) = slopes {
                let (u, dn) = sl.get(leg.edge as usize).climb(rev);
                climb_m += u * scale;
                descent_m += dn * scale;
            }
            pts.clear();
            edge_slice(g, leg.edge, leg.f0, leg.f1, &mut cum, &mut pts);
            let v0 = geometry.len() as u32 - 1;
            for (i, &(p, f)) in pts.iter().enumerate() {
                let l = level_at(ed, f);
                if i == 0 {
                    if levels[v0 as usize] == LEVEL_NONE { levels[v0 as usize] = l; }
                } else {
                    geometry.push(p);
                    levels.push(l);
                }
            }
            let v1 = geometry.len() as u32 - 1;
            let (l0, l1) = (level_at(ed, leg.f0), level_at(ed, leg.f1));
            let mut steps_n = 0f32;
            let cat = match ed.kind {
                EdgeKind::Steps => {
                    let dir = vertical_dir(ed, rev, l0, l1);
                    if steps_as_ramp(profile, ed.flags & EF_RAMP != 0) {
                        Cat::Ramp(dir)
                    } else {
                        steps_n = ed.steps as f32 * scale;
                        if dir == Dir::Down { down += steps_n; } else { up += steps_n; }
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
                _ if ed.level_a != LEVEL_NONE && ed.level_b != LEVEL_NONE && ed.level_a != ed.level_b => {
                    Cat::Ramp(if (ed.level_b > ed.level_a) != rev { Dir::Up } else { Dir::Down })
                }
                _ => Cat::Walk,
            };
            pieces.push(Piece { cat, edge: leg.edge, cls: leg.cls, kind: ed.kind, flags: ed.flags, name: ed.name, dist: d, cost: leg_cost, l0, l1, v0, v1, end_node: leg.end_node, steps: steps_n, rev });
        }

        let last = geometry.len() - 1;
        if !to.pos.is_none() && geometry[last].dist_m(&to.pos) < 5.0 {
            geometry[last] = to.pos;
        }
        let n = pieces.len();
        let mut jumps = 0u32;
        for i in 0..n {
            if pieces[i].cat == Cat::Jump {
                jumps += 1;
                pieces[i].l0 = if i > 0 { pieces[i - 1].l1 } else { LEVEL_NONE };
                pieces[i].l1 = if i + 1 < n { pieces[i + 1].l0 } else { LEVEL_NONE };
            }
        }
        let mut i = 0;
        while i < n {
            if pieces[i].cat != Cat::Lift {
                i += 1;
                continue;
            }
            let mut j = i;
            while j + 1 < n && pieces[j + 1].cat == Cat::Lift {
                j += 1;
            }
            let mut l0 = pieces[i..=j].iter().filter(|p| p.edge != NO_EDGE).map(|p| p.l0).next().unwrap_or(LEVEL_NONE);
            let mut l1 = pieces[i..=j].iter().rev().filter(|p| p.edge != NO_EDGE).map(|p| p.l1).next().unwrap_or(LEVEL_NONE);
            if l0 == LEVEL_NONE && i > 0 { l0 = pieces[i - 1].l1; }
            if l1 == LEVEL_NONE && j + 1 < n { l1 = pieces[j + 1].l0; }
            for p in &mut pieces[i..=j] { (p.l0, p.l1) = (l0, l1); }
            let (va, vb) = (pieces[i].v0 as usize, pieces[j].v1 as usize);
            if l0 != LEVEL_NONE { levels[va] = l0; }
            if vb > va && l1 != LEVEL_NONE { levels[va + 1..=vb].fill(l1); }
            i = j + 1;
        }

        let runs = |pred: &dyn Fn(&Cat) -> bool| -> u8 {
            let (mut cnt, mut inside) = (0u32, false);
            for p in &pieces {
                let is = pred(&p.cat);
                cnt += u32::from(is && !inside);
                inside = is;
            }
            cnt.min(255) as u8
        };
        let (lifts, escalators) = (runs(&|c| *c == Cat::Lift), runs(&|c| matches!(c, Cat::Escalator(_) | Cat::Walkway)));
        let steps = steps::build(g, &r.net, &geometry, &levels, &pieces);
        let mut covered: Vec<(u32, u32, Cover)> = Vec::new();
        for p in pieces.iter().filter(|p| p.edge != NO_EDGE && p.v1 > p.v0) {
            let Some(c) = Cover::of(p.kind, p.flags) else { continue };
            match covered.last_mut() {
                Some(last) if last.2 == c && last.1 == p.v0 => last.1 = p.v1,
                _ => covered.push((p.v0, p.v1, c)),
            }
        }
        let kerb = if g.attrs.kerb.len() == g.edges.len() {
            pieces
                .iter()
                .filter(|p| p.edge != NO_EDGE && p.v1 > p.v0)
                .filter_map(|p| {
                    let cross_end = g.node_flags.get(p.end_node as usize).is_some_and(|f| f & (NF_CROSSING | NF_CROSSING_SIGNALS) != 0);
                    crate::kerb::piece(g, p.edge, p.rev, p.v0, p.v1, p.dist, cross_end)
                })
                .collect()
        } else {
            Vec::new()
        };
        WalkPath {
            cost, dist_m, climb_m, descent_m,
            stairs_up: up.round() as u16, stairs_down: down.round() as u16,
            lifts, escalators, unmapped_level_changes: jumps.min(255) as u8,
            closed_m: legs.iter().map(|l| l.closed_m).sum(),
            geometry, levels, steps, covered, kerb,
        }
    }
}

/// Turn-by-turn instruction grouping and wording.
pub(crate) mod steps {
    use crate::net::{lvl0, Net, C_X, C_Y, NO_EDGE, NO_NODE};
    use crate::path::{Cat, Dir, Piece};
    use crate::{PathStep, StepKind, WalkCost};
    use kante_core::geo::{compass8, polyline};
    use kante_core::*;

    const FOLD_M: f32 = 8.0;
    const END_FOLD_M: f32 = 5.0;
    const ABSORB_M: f32 = 25.0;
    const SPLIT_TURN_DEG: f32 = 45.0;
    const SAY_TURN_DEG: f32 = 35.0;
    const LOOK_M: f32 = 10.0;
    const FLICKER_M: f32 = 12.0;

    #[derive(Clone, Copy, PartialEq, Debug)]
    enum Ev { None, Enter { door: bool, tunnel: bool }, Exit { tunnel: bool } }

    #[derive(Clone, Copy, Debug)]
    struct Group { cat: Cat, p0: usize, p1: usize }

    struct Ctx<'a> {
        g: &'a WalkGraph,
        net: &'a Net,
        geom: &'a [LatLon],
        pieces: &'a [Piece],
        cum: Vec<f32>,
        ev: Vec<Ev>,
    }

    fn inside(p: &Piece) -> bool { p.flags & EF_INDOOR != 0 || p.kind == EdgeKind::Corridor }

    pub(crate) fn fmt_level(l: Level2) -> String {
        let a = (l as i32).abs();
        let s = if a % 2 == 0 { format!("{}", a / 2) } else { format!("{}.5", a / 2) };
        if l < 0 { format!("\u{2212}{s}") } else { s }
    }

    pub(crate) fn level_name(l: Level2) -> String {
        if l == 0 { "ground level".into() } else { format!("level {}", fmt_level(l)) }
    }

    pub(crate) fn fmt_dist(d: f32) -> String {
        let m = if d < 20.0 { d.round().max(1.0) } else if d < 100.0 { (d / 5.0).round() * 5.0 } else { (d / 10.0).round() * 10.0 };
        format!("{} m", m as i32)
    }

    fn turn_phrase(angle: f32) -> Option<&'static str> {
        let a = angle.abs();
        if a < SAY_TURN_DEG { return None; }
        Some(match (a < 60.0, a <= 135.0, angle > 0.0) {
            (true, _, true) => "Bear right",
            (true, _, false) => "Bear left",
            (false, true, true) => "Turn right",
            (false, true, false) => "Turn left",
            (false, false, true) => "Turn sharp right",
            (false, false, false) => "Turn sharp left",
        })
    }

    fn with_turn(turn: Option<&'static str>, base: String) -> String {
        let Some(t) = turn else { return base };
        let mut c = base.chars();
        match c.next() {
            Some(f) => format!("{t} and {}{}", f.to_lowercase(), c.as_str()),
            None => t.into(),
        }
    }

    fn compass_word(bearing: f32) -> &'static str {
        match compass8(bearing) {
            "N" => "north", "NE" => "north-east", "E" => "east", "SE" => "south-east",
            "S" => "south", "SW" => "south-west", "W" => "west", _ => "north-west",
        }
    }

    impl<'a> Ctx<'a> {
        fn point_at(&self, d: f32) -> LatLon { polyline::point_at(self.geom, &self.cum, d) }
        fn turn_at(&self, v: usize) -> Option<f32> {
            let (here, total) = (self.cum[v], *self.cum.last()?);
            let (back, fwd) = ((here - LOOK_M).max(0.0), (here + LOOK_M).min(total));
            if here - back < 2.0 || fwd - here < 2.0 { return None; }
            let mut d = self.geom[v].bearing_deg(&self.point_at(fwd)) - self.point_at(back).bearing_deg(&self.geom[v]);
            while d > 180.0 { d -= 360.0; }
            while d <= -180.0 { d += 360.0; }
            Some(d)
        }
        fn way(&self, p: &Piece) -> u32 { self.g.edge_way.get(p.edge as usize).copied().unwrap_or(0) }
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
            if a.end_node == NO_NODE || self.same_area(a, b) { return false; }
            let mut deg = 0usize;
            self.net.visit_incident_edges(a.end_node, |_| { deg += 1; deg >= 3 });
            deg >= 3 && self.turn_at(a.v1 as usize).is_some_and(|t| t.abs() >= SPLIT_TURN_DEG)
        }
        fn split(&self, i: usize) -> bool {
            if self.ev[i] != Ev::None { return true; }
            let (a, b) = (&self.pieces[i], &self.pieces[i + 1]);
            if a.cat != b.cat { return true; }
            if a.cat != Cat::Walk { return false; }
            const SCENE: u16 = EF_TUNNEL | EF_BRIDGE;
            a.name != b.name || inside(a) != inside(b) || (a.flags & SCENE) != (b.flags & SCENE) || self.level_jump(i) || self.junction_turn(i)
        }
        fn dist(&self, gr: &Group) -> f32 { self.pieces[gr.p0..gr.p1].iter().map(|p| p.dist).sum() }
        fn mostly(&self, gr: &Group, f: impl Fn(&Piece) -> bool) -> bool {
            let (mut yes, mut all) = (0f32, 0f32);
            for p in &self.pieces[gr.p0..gr.p1] {
                all += p.dist;
                if f(p) { yes += p.dist; }
            }
            all > 0.0 && yes * 2.0 >= all
        }
        fn name(&self, gr: &Group) -> u32 {
            let (mut best, ps) = ((0u32, 0f32), &self.pieces[gr.p0..gr.p1]);
            for p in ps {
                if p.name == 0 || p.name == best.0 || p.cat != Cat::Walk { continue; }
                let d: f32 = ps.iter().filter(|q| q.name == p.name && q.cat == Cat::Walk).map(|q| q.dist).sum();
                if d > best.1 { best = (p.name, d); }
            }
            best.0
        }
        fn walk_compatible(&self, a: &Group, b: &Group) -> bool {
            if self.mostly(a, inside) != self.mostly(b, inside) || self.junction_turn(a.p1 - 1) || self.level_jump(a.p1 - 1) { return false; }
            let (na, nb) = (self.name(a), self.name(b));
            na == nb || (na == 0 && self.dist(a) < ABSORB_M) || (nb == 0 && self.dist(b) < ABSORB_M)
        }
        fn crossed_street(&self, gr: &Group) -> &'a str {
            let ps = &self.pieces[gr.p0..gr.p1];
            if let Some(p) = ps.iter().find(|p| p.cat == Cat::Cross && p.name != 0) {
                return &self.g.names[p.name as usize];
            }
            let road_at = |node: u32| -> Option<&'a str> {
                if node == NO_NODE { return None; }
                let mut found = None;
                self.net.visit_incident_edges(node, |e| {
                    let ed = &self.g.edges[e as usize];
                    if matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) && ed.name != 0 {
                        found = Some(&self.g.names[ed.name as usize]);
                        true
                    } else { false }
                });
                found
            };
            let cross: Vec<usize> = (gr.p0..gr.p1).filter(|&i| self.pieces[i].cat == Cat::Cross).collect();
            let (Some(&first), Some(&last)) = (cross.first(), cross.last()) else { return "" };
            for &i in &cross[..cross.len() - 1] {
                if let Some(n) = road_at(self.pieces[i].end_node) { return n; }
            }
            let before = if first > 0 { self.pieces[first - 1].end_node } else { NO_NODE };
            road_at(before).or_else(|| road_at(self.pieces[last].end_node)).unwrap_or("")
        }
    }

    pub(crate) fn build(g: &WalkGraph, net: &Net, geom: &[LatLon], levels: &[Level2], pieces: &[Piece]) -> Vec<PathStep> {
        let n = pieces.len();
        let mut cx = Ctx { g, net, geom, pieces, cum: polyline::cum_m(geom), ev: vec![Ev::None; n.max(1)] };
        let (zero, last_v) = (WalkCost::default(), geom.len() as u32 - 1);
        let mut out = Vec::new();

        let (total, start_level) = (*cx.cum.last().unwrap(), levels[0]);
        let heading = (total >= 2.0 && pieces.first().map(|p| p.cat) != Some(Cat::Lift))
            .then(|| compass_word(geom[0].bearing_deg(&cx.point_at(total.min(15.0)))));
        let text = match (start_level != LEVEL_NONE && start_level != 0, heading) {
            (true, Some(h)) => format!("Start on level {}, heading {h}", fmt_level(start_level)),
            (true, None) => format!("Start on level {}", fmt_level(start_level)),
            (false, Some(h)) => format!("Head {h}"),
            (false, None) => "Start".into(),
        };
        out.push(PathStep { kind: StepKind::Depart, text, dist_m: 0.0, cost: zero, name: String::new(), level: start_level, to_level: start_level, from: 0, to: 0 });

        for i in 0..n.saturating_sub(1) {
            let (a, b) = (&pieces[i], &pieces[i + 1]);
            if a.edge == NO_EDGE || b.edge == NO_EDGE || a.cat == Cat::Lift || b.cat == Cat::Lift || inside(a) == inside(b) {
                continue;
            }
            let nf = if a.end_node != NO_NODE { g.node_flags.get(a.end_node as usize).copied().unwrap_or(0) } else { 0 };
            let door = nf & (NF_ENTRANCE | NF_DOOR) != 0;
            let walkish = |c: Cat| matches!(c, Cat::Walk | Cat::Platform | Cat::Cross);
            let tunnel = (if inside(b) { b } else { a }).flags & EF_TUNNEL != 0;
            if door || (walkish(a.cat) && walkish(b.cat) && !tunnel) {
                cx.ev[i] = if inside(b) { Ev::Enter { door, tunnel } } else { Ev::Exit { tunnel } };
            }
        }
        let mut prev: Option<usize> = None;
        for i in 0..n.saturating_sub(1) {
            if cx.ev[i] == Ev::None { continue; }
            if let Some(j) = prev {
                if matches!(cx.ev[j], Ev::Enter { .. }) != matches!(cx.ev[i], Ev::Enter { .. }) && cx.cum[pieces[i].v1 as usize] - cx.cum[pieces[j].v1 as usize] < FLICKER_M {
                    (cx.ev[j], cx.ev[i], prev) = (Ev::None, Ev::None, None);
                    continue;
                }
            }
            prev = Some(i);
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
            let same_name = |j: usize| groups[j].cat == Cat::Walk && cx.name(&groups[j]) == nm;
            let tiny = cx.dist(&gr) < FOLD_M && groups.len() > 1;
            let at_end = (i == 0 || i + 1 == groups.len()) && cx.dist(&gr) < END_FOLD_M && groups.len() > 1 && matches!(gr.cat, Cat::Walk | Cat::Platform);
            let short = at_end || tiny && match gr.cat {
                Cat::Walk => nm == 0 || (i > 0 && same_name(i - 1)) || (i + 1 < groups.len() && same_name(i + 1)),
                Cat::Platform => i + 1 < groups.len(),
                _ => false,
            };
            if !short { i += 1; continue; }
            let prev_cat = (i > 0 && cx.ev[gr.p0 - 1] == Ev::None).then(|| groups[i - 1].cat);
            let next_cat = (i + 1 < groups.len() && cx.ev[gr.p1 - 1] == Ev::None).then(|| groups[i + 1].cat);
            let pointlike = |c: Option<Cat>| matches!(c, Some(Cat::Lift | Cat::Jump));
            let how = if prev_cat == Some(Cat::Walk) && (nm == 0 || same_name(i - 1)) { 1 }
                else if next_cat == Some(Cat::Walk) && (nm == 0 || same_name(i + 1)) { 2 }
                else if nm != 0 && !at_end { 0 }
                else if prev_cat.is_some() && prev_cat == next_cat && !pointlike(prev_cat) { 3 }
                else if prev_cat.is_some() && !pointlike(prev_cat) { 1 }
                else if next_cat.is_some() && !pointlike(next_cat) { 2 }
                else if prev_cat.is_some() { 1 }
                else if next_cat.is_some() { 2 }
                else { 0 };
            match how {
                1 => { groups[i - 1].p1 = gr.p1; groups.remove(i); }
                2 => { groups[i + 1].p0 = gr.p0; groups.remove(i); }
                3 => { groups[i - 1].p1 = groups[i + 1].p1; groups.drain(i..=i + 1); }
                _ => i += 1,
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

        let mut last_walk: Option<(usize, String)> = None;
        let mut arrive_from: Option<(u32, f32, WalkCost)> = None;
        let push_event = |cx: &Ctx, gr: &Group, v1: u32, out: &mut Vec<PathStep>| {
            let ev = if gr.p1 < n { cx.ev[gr.p1 - 1] } else { Ev::None };
            if ev == Ev::None { return; }
            let turn = cx.turn_at(v1 as usize).and_then(turn_phrase);
            let (kind, base) = match ev {
                Ev::Enter { door, tunnel } => {
                    let place = if tunnel { "underpass" } else { "building" };
                    (StepKind::Enter, if door { format!("Go through the entrance into the {place}") } else { format!("Enter the {place}") })
                }
                Ev::Exit { tunnel } => (StepKind::Exit, if tunnel { "Leave the underpass".into() } else { "Exit the building".into() }),
                Ev::None => unreachable!(),
            };
            let l = levels[v1 as usize];
            out.push(PathStep { kind, text: with_turn(turn, base), dist_m: 0.0, cost: zero, name: String::new(), level: l, to_level: l, from: v1, to: v1 });
        };

        for (gi, gr) in groups.iter().enumerate() {
            let ps = &pieces[gr.p0..gr.p1];
            let (v0, v1) = (ps[0].v0, ps[ps.len() - 1].v1);
            let dist: f32 = ps.iter().map(|p| p.dist).sum();
            if dist < 0.01 && groups.len() == 1 && matches!(gr.cat, Cat::Walk | Cat::Platform) { break; }
            let cost = ps.iter().fold(zero, |c, p| WalkCost { var_m: c.var_m + p.cost.var_m, fix_s: c.fix_s + p.cost.fix_s });
            if groups.len() > 1 && dist < END_FOLD_M && matches!(gr.cat, Cat::Walk | Cat::Platform) && (gi == 0 || gi + 1 == groups.len()) {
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
            let mut to_level = ps.iter().rev().find(|p| p.cat == gr.cat).map(|p| p.l1).unwrap_or(LEVEL_NONE);
            if !known(to_level) {
                to_level = if known(ps[ps.len() - 1].l1) { ps[ps.len() - 1].l1 } else { levels[v1 as usize] };
            }
            let vertical = matches!(gr.cat, Cat::Stairs(_) | Cat::Ramp(_) | Cat::Escalator(_));
            let mut say_level = if vertical && to_level == level { LEVEL_NONE } else { to_level };
            if !known(say_level) && gr.cat != Cat::Walk && gr.p1 < n && known(pieces[gr.p1].l0) && pieces[gr.p1].l0 != level {
                say_level = pieces[gr.p1].l0;
            }
            if !known(to_level) { to_level = say_level; }
            let jumped = gr.cat == Cat::Walk && gr.p0 > 0 && cx.level_jump(gr.p0 - 1) && !matches!(groups[gi - 1].cat, Cat::Stairs(_) | Cat::Ramp(_) | Cat::Escalator(_) | Cat::Lift | Cat::Jump);
            let after_event = gr.p0 > 0 && cx.ev[gr.p0 - 1] != Ev::None;
            let turn = if gi == 0 || after_event || matches!(gr.cat, Cat::Lift | Cat::Jump) || matches!(groups[gi - 1].cat, Cat::Lift | Cat::Jump) { None } else { cx.turn_at(v0 as usize).and_then(turn_phrase) };
            let to_txt = |l: Level2| if known(l) { format!(" to {}", level_name(l)) } else { String::new() };
            let dir_txt = |d: Dir| match d { Dir::Up => " up", Dir::Down => " down", Dir::Unknown => "" };
            let mut name = String::new();
            let (kind, base) = match gr.cat {
                Cat::Walk => {
                    let ni = cx.name(gr);
                    if ni != 0 { name = g.names[ni as usize].to_string(); }
                    let tunnel = cx.mostly(gr, |p| p.flags & EF_TUNNEL != 0);
                    let arcade = !tunnel && cx.mostly(gr, |p| p.flags & EF_COVERED != 0 && p.flags & (EF_TUNNEL | EF_INDOOR) == 0 && p.kind != EdgeKind::Corridor);
                    let passage = tunnel && cx.mostly(gr, |p| p.flags & EF_COVERED != 0);
                    let bridge = cx.mostly(gr, |p| p.flags & EF_BRIDGE != 0);
                    let area = ps.iter().any(|p| p.flags & EF_AREA != 0 && p.dist >= FOLD_M);
                    let road = cx.mostly(gr, |p| matches!(p.kind, EdgeKind::Road | EdgeKind::RoadBusy));
                    let indoor = cx.mostly(gr, inside);
                    let mut tail = if ni != 0 {
                        let prep = if tunnel || indoor { "through" } else if area { "across" } else if arcade { "under the arcades along" } else { "along" };
                        format!(" {prep} {name}")
                    } else if indoor && !tunnel { String::new() }
                    else if passage { " through the passage".into() }
                    else if tunnel { (if road { " through the tunnel" } else { " through the underpass" }).into() }
                    else if arcade && !area { " under the arcades".into() }
                    else if bridge { (if road { " across the bridge" } else { " across the footbridge" }).into() }
                    else if area { (if cx.mostly(gr, |p| p.flags & (EF_COVERED | EF_INDOOR) != 0) { " across the hall" } else { " across the square" }).into() }
                    else if road { " along the road".into() }
                    else { String::new() };
                    if jumped && known(level) { tail.push_str(&format!(" on level {}", fmt_level(level))); }
                    let same = turn.is_some() && !tail.is_empty() && last_walk.as_ref().is_some_and(|(at, t)| *at + 1 == out.len() && *t == tail);
                    last_walk = Some((out.len(), tail.clone()));
                    (StepKind::Walk, if same { format!("Continue for {}", fmt_dist(dist)) } else { format!("Walk {}{tail}", fmt_dist(dist)) })
                }
                Cat::Platform => (StepKind::Platform, format!("Walk {} along the platform", fmt_dist(dist))),
                Cat::Cross => {
                    let street = cx.crossed_street(gr);
                    name = street.to_string();
                    let what = if street.is_empty() { "the street" } else { street };
                    let how = if ps.iter().any(|p| p.cat == Cat::Cross && p.cls & C_X != 0) { " at the traffic lights" }
                        else if ps.iter().any(|p| p.cat == Cat::Cross && p.cls & C_Y != 0) { " at the zebra crossing" }
                        else { "" };
                    (StepKind::Cross, format!("Cross {what}{how}"))
                }
                Cat::Stairs(d) => {
                    let count = ps.iter().map(|p| p.steps).sum::<f32>().round() as i32;
                    let c = if count == 1 { " (1 step)".into() } else if count > 1 { format!(" ({count} steps)") } else { String::new() };
                    (if d == Dir::Down { StepKind::StairsDown } else { StepKind::StairsUp }, format!("Take the stairs{}{}{c}", dir_txt(d), to_txt(say_level)))
                }
                Cat::Ramp(d) => {
                    let beside = if ps.iter().any(|p| p.kind == EdgeKind::Steps) { " beside the stairs" } else { "" };
                    let len = if dist >= 10.0 { format!(" ({})", fmt_dist(dist)) } else { String::new() };
                    (if d == Dir::Down { StepKind::RampDown } else { StepKind::RampUp }, format!("Take the ramp{beside}{}{}{len}", dir_txt(d), to_txt(say_level)))
                }
                Cat::Escalator(d) => (if d == Dir::Down { StepKind::EscalatorDown } else { StepKind::EscalatorUp }, format!("Take the escalator{}{}", dir_txt(d), to_txt(say_level))),
                Cat::Walkway => (StepKind::Walk, format!("Take the moving walkway ({})", fmt_dist(dist))),
                Cat::Lift => {
                    let (a, b) = (lvl0(level), lvl0(to_level));
                    let d = if b > a { " up" } else if b < a { " down" } else { "" };
                    let target = if known(to_level) { to_txt(to_level) }
                        else if known(level) { " to ground level".into() }
                        else {
                            let next = groups.get(gi + 1).filter(|g| g.cat == Cat::Walk).map(|g| cx.name(g)).unwrap_or(0);
                            if next != 0 { format!(" to {}", &g.names[next as usize]) } else { String::new() }
                        };
                    (StepKind::Lift, format!("Take the lift{d}{target}"))
                }
                Cat::Jump => {
                    let (a, b) = (lvl0(level), lvl0(to_level));
                    let target = if known(to_level) { level_name(to_level) } else { "ground level".into() };
                    let text = if b > a { format!("Go up to {target} (stairs or lift not mapped)") }
                        else if b < a { format!("Go down to {target} (stairs or lift not mapped)") }
                        else { "Change floor here (stairs or lift not mapped)".into() };
                    (StepKind::Walk, text)
                }
            };
            out.push(PathStep { kind, text: with_turn(turn, base), dist_m: dist, cost, name, level, to_level, from: v0, to: v1 });
            push_event(&cx, gr, v1, &mut out);
        }

        let end_level = levels[last_v as usize];
        let text = if end_level != LEVEL_NONE && end_level != 0 { format!("Arrive at your destination on level {}", fmt_level(end_level)) } else { "Arrive at your destination".into() };
        let (from, dist_m, cost) = arrive_from.unwrap_or((last_v, 0.0, zero));
        out.push(PathStep { kind: StepKind::Arrive, text, dist_m, cost, name: String::new(), level: end_level, to_level: end_level, from, to: last_v });
        out
    }
}
