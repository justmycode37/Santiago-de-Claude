//! Routing network (`Net`, `Junctions`, `CostTable`) and spatial snap grid (`index`).

use kante_core::flat::{Arr, Strs};
use kante_core::util::build_csr;
use kante_core::*;
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::cell::RefCell;
use std::sync::{OnceLock, RwLock};

pub(crate) const NO_EDGE: u32 = u32::MAX >> 1;
pub(crate) const NO_NODE: u32 = u32::MAX;

pub(crate) const C_KIND: u8 = 0x0f;
pub(crate) const C_WC_BLOCK: u8 = 1 << 4;
pub(crate) const C_ROUGH: u8 = 1 << 5;
pub(crate) const C_X: u8 = 1 << 6;
pub(crate) const C_Y: u8 = 1 << 7;

pub(crate) const K_FOOTWAY: u8 = EdgeKind::Footway as u8;
pub(crate) const K_SIDEWALK: u8 = EdgeKind::Sidewalk as u8;
pub(crate) const K_CROSSING: u8 = EdgeKind::Crossing as u8;
pub(crate) const K_PATH: u8 = EdgeKind::Path as u8;
pub(crate) const K_PEDESTRIAN: u8 = EdgeKind::Pedestrian as u8;
pub(crate) const K_STEPS: u8 = EdgeKind::Steps as u8;
pub(crate) const K_ESCALATOR: u8 = EdgeKind::Escalator as u8;
pub(crate) const K_LIFT: u8 = EdgeKind::Lift as u8;
pub(crate) const K_CORRIDOR: u8 = EdgeKind::Corridor as u8;
pub(crate) const K_PLATFORM: u8 = EdgeKind::Platform as u8;
pub(crate) const K_ROAD: u8 = EdgeKind::Road as u8;
pub(crate) const K_ROADBUSY: u8 = EdgeKind::RoadBusy as u8;
pub(crate) const K_BOARD: u8 = 12;
pub(crate) const K_ALIGHT: u8 = 13;
pub(crate) const K_JUMP: u8 = 14;

pub(crate) const SEPARATE_MULT: f32 = 2.5;
pub(crate) const CAR_ONLY_MULT: f32 = 1.3;
pub(crate) const FAVOURED_MULT: f32 = 0.95;

pub(crate) const TRANS_UNIT_S: f32 = 0.5;
pub(crate) const TURN_UNITS: u8 = 4;
pub(crate) const TURN_BACK_UNITS: u8 = 8;
pub(crate) const TRANS_SLACK_S: f32 = 60.0;
pub(crate) const CLOSED_MULT: f32 = 20.0;
pub(crate) const TRANS_BLOCKED: u8 = u8::MAX;

pub(crate) const JUMP_M_PER_HALF_LEVEL: f32 = 3.0;
pub(crate) const JUMP_PENALTY_S: f32 = 20.0;
pub(crate) const RAMP_FACTOR: f32 = 1.5;
pub(crate) const AVOID_STAIRS_MULT: f32 = 3.0;
pub(crate) const AVOID_STAIRS_FLIGHT_S: f32 = 25.0;

pub(crate) const ARC_BARRIER: u8 = 1;
pub(crate) const ARC_NO_FWD: u8 = 2;
pub(crate) const ARC_NO_BACK: u8 = 4;
pub(crate) const ARC_G_SEPARATE: u8 = 1 << 3;
pub(crate) const ARC_G_CAR: u8 = 1 << 4;
pub(crate) const ARC_G_FAVOURED: u8 = 1 << 5;
pub(crate) const ARC_HOURS: u8 = 1 << 6;
pub(crate) const ARC_SLOPED: u8 = 1 << 7;

pub(crate) fn cross_units(road: u8) -> u8 {
    match road {
        RC_TERTIARY => 30,
        RC_SECONDARY => 60,
        RC_PRIMARY | RC_TRUNK => 90,
        _ => 0,
    }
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
    pub fn edge(&self) -> u32 { self.edge_dir >> 1 }
    #[inline]
    pub fn rev(&self) -> bool { self.edge_dir & 1 != 0 }
}

#[inline]
pub(crate) fn gen_index(a: &Arc) -> usize {
    (((a.head_block >> 3) & 7) as usize) << 8 | a.cls as usize
}

/// Route-choice rule switches via `KANTE_WALK_RULES_OFF` and multiplier overrides via `KANTE_WALK_TUNE`.
pub mod rules {
    pub const SEPARATE: u32 = 1 << 0;
    pub const CROSS: u32 = 1 << 1;
    pub const TURNS: u32 = 1 << 2;
    pub const CAR: u32 = 1 << 3;
    pub const FAVOURED: u32 = 1 << 4;
    pub const HOURS: u32 = 1 << 5;
    pub const DOORS: u32 = 1 << 6;
    pub const LINES: u32 = 1 << 7;
    pub const KERB: u32 = 1 << 8;
    const NAMES: [(&str, u32); 9] = [
        ("separate", SEPARATE), ("cross", CROSS), ("turns", TURNS), ("car", CAR),
        ("favoured", FAVOURED), ("hours", HOURS), ("doors", DOORS), ("lines", LINES), ("kerb", KERB),
    ];

    pub fn on() -> u32 {
        static ON: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
        *ON.get_or_init(|| {
            let mut on = u32::MAX;
            for w in std::env::var("KANTE_WALK_RULES_OFF").unwrap_or_default().split(',').map(str::trim) {
                if w == "all" { on = 0; }
                if let Some(&(_, b)) = NAMES.iter().find(|n| n.0 == w) { on &= !b; }
            }
            on
        })
    }
    pub fn is_on(rule: u32) -> bool { on() & rule != 0 }
    pub fn tune(name: &str, default: f32) -> f32 {
        static TUNE: std::sync::OnceLock<Vec<(String, f32)>> = std::sync::OnceLock::new();
        TUNE.get_or_init(|| {
            std::env::var("KANTE_WALK_TUNE")
                .unwrap_or_default()
                .split(',')
                .filter_map(|kv| kv.split_once('=').and_then(|(k, v)| Some((k.trim().to_string(), v.trim().parse().ok()?))))
                .collect()
        })
        .iter()
        .find(|t| t.0 == name)
        .map_or(default, |t| t.1)
    }
    pub fn separate_mult() -> f32 { tune("separate", super::SEPARATE_MULT) }
    pub fn favoured_mult() -> f32 { tune("favoured", super::FAVOURED_MULT).min(1.0) }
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

pub(crate) fn class_cost(c: u8, p: &WalkProfile) -> Option<ClassCost> {
    if p.wheelchair && c & C_WC_BLOCK != 0 {
        return None;
    }
    let (x, y) = (c & C_X != 0, c & C_Y != 0);
    let mut cc = ClassCost { var_m: 1.0, fix_m: 0.0, fix_c: 0.0, pen_mult: 1.0, pen_c: 0.0 };
    match c & C_KIND {
        K_FOOTWAY | K_SIDEWALK | K_PEDESTRIAN | K_CORRIDOR | K_PLATFORM => {}
        K_PATH => if p.wheelchair { cc.pen_mult = 1.3; },
        K_CROSSING => cc.fix_c = if x { CROSSING_SIGNAL_S } else if y { CROSSING_MARKED_S } else { CROSSING_UNMARKED_S },
        K_STEPS => {
            if steps_as_ramp(p, x) {
                cc.var_m = RAMP_FACTOR;
                if p.wheelchair { cc.pen_mult = 1.5; }
            } else {
                if p.wheelchair || p.stairs == StairsPref::Never { return None; }
                cc.var_m = STAIRS_FACTOR;
                if p.stairs == StairsPref::Avoid {
                    cc.pen_mult = AVOID_STAIRS_MULT;
                    cc.pen_c = AVOID_STAIRS_FLIGHT_S;
                }
            }
        }
        K_ESCALATOR => {
            if !p.escalators { return None; }
            (cc.var_m, cc.fix_m) = (0.0, 1.0 / ESCALATOR_MPS);
        }
        K_LIFT => {
            if !p.lifts { return None; }
            cc.var_m = 0.0;
        }
        K_ROAD => cc.pen_mult = match (x, p.wheelchair) { (true, _) => 1.0, (false, false) => 1.05, (false, true) => 1.15 },
        K_ROADBUSY => cc.pen_mult = match (x, p.wheelchair) { (true, false) => 1.05, (true, true) => 1.1, (false, false) => 1.3, (false, true) => 2.0 },
        K_BOARD => {
            if !p.lifts { return None; }
            (cc.var_m, cc.fix_c) = (0.0, LIFT_S);
        }
        K_ALIGHT => cc.var_m = 0.0,
        K_JUMP => {
            if p.wheelchair || p.stairs == StairsPref::Never { return None; }
            (cc.var_m, cc.pen_c) = (STAIRS_FACTOR, JUMP_PENALTY_S);
            if p.stairs == StairsPref::Avoid {
                cc.pen_mult = AVOID_STAIRS_MULT;
                cc.pen_c += AVOID_STAIRS_FLIGHT_S;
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
            gen_m: vec![f32::INFINITY; 2048], gen_c: [0.0; 256], var_m: [0.0; 256], fix_m: [0.0; 256], fix_c: [0.0; 256],
            usable: [false; 256], head_mask: ARC_NO_FWD, k_slope: [0.0; 3], slope_dir: 0, dir_mask: ARC_NO_FWD,
            walked: false, at: None, closed_cache: RefCell::new(FxHashMap::default()),
        }
    }
    pub fn fill(&mut self, p: &WalkProfile) {
        let speed = p.speed_mps.max(0.05);
        self.dir_mask = if p.backwards { ARC_NO_BACK } else { ARC_NO_FWD };
        self.head_mask = if p.wheelchair { ARC_BARRIER } else { 0 } | self.dir_mask;
        let steep = if p.wheelchair && p.hills != HillsPref::Ignore { 1.0 } else { 0.0 };
        self.k_slope = [0.1 / speed, 0.1 * p.hills.effort_weight() / speed, 0.1 * steep / speed];
        self.slope_dir = p.backwards as usize;
        self.walked = false;
        let on = rules::on();
        for c in 0..256usize {
            let cc = class_cost(c as u8, p);
            for grp in 0..8usize {
                self.gen_m[grp << 8 | c] = match &cc {
                    Some(cc) => {
                        let g = (grp as u8) << 3;
                        let mut m = cc.pen_mult;
                        if g & ARC_G_SEPARATE != 0 && on & rules::SEPARATE != 0 { m = rules::separate_mult(); }
                        if g & ARC_G_CAR != 0 && on & rules::CAR != 0 { m = m.max(CAR_ONLY_MULT); }
                        if g & ARC_G_FAVOURED != 0 && on & rules::FAVOURED != 0 { m *= rules::favoured_mult(); }
                        (cc.var_m / speed + cc.fix_m) * m
                    }
                    None => f32::INFINITY,
                };
            }
            match cc {
                Some(cc) => {
                    self.gen_c[c] = (cc.fix_c + cc.pen_c) / 65535.0;
                    self.var_m[c] = cc.var_m;
                    self.fix_m[c] = cc.fix_m;
                    self.fix_c[c] = cc.fix_c / 65535.0;
                    self.usable[c] = true;
                }
                None => {
                    (self.gen_c[c], self.var_m[c], self.fix_m[c], self.fix_c[c], self.usable[c]) = (0.0, 0.0, 0.0, 0.0, false);
                }
            }
        }
    }
    pub fn fill_walked(&mut self, p: &WalkProfile) {
        self.fill(p);
        let speed = p.speed_mps.max(0.05);
        self.k_slope = [0.1 / speed, 0.0, 0.0];
        self.walked = true;
        for c in 0..256usize {
            if self.usable[c] {
                for grp in 0..8usize {
                    self.gen_m[grp << 8 | c] = self.var_m[c] / speed + self.fix_m[c];
                }
                self.gen_c[c] = self.fix_c[c];
            }
        }
    }
    pub fn set_time(&mut self, _net: &Net, at: Option<WalkTime>) {
        let at = at.filter(|_| rules::is_on(rules::HOURS));
        if self.at != at {
            self.at = at;
            self.closed_cache.get_mut().clear();
        }
    }
    pub fn clear_time(&mut self) {
        self.at = None;
        self.closed_cache.get_mut().clear();
    }
    #[inline]
    pub fn is_closed(&self, net: &Net, a: &Arc) -> bool {
        let Some(t) = self.at.filter(|_| a.head_block & ARC_HOURS != 0) else { return false };
        let Some(idx) = net.hours_of(a.edge()) else { return false };
        *self.closed_cache.borrow_mut().entry(idx).or_insert_with(|| net.hour_closed_at(idx, t))
    }
    #[inline]
    pub fn hours_mult(&self, net: &Net, a: &Arc) -> f32 {
        if !self.walked && self.is_closed(net, a) { CLOSED_MULT } else { 1.0 }
    }
    #[inline]
    pub fn gen_per_m(&self, net: &Net, a: &Arc) -> f32 {
        self.gen_m[gen_index(a)] * self.hours_mult(net, a)
    }
    #[inline]
    pub fn trans(&self, units: u8) -> Option<f32> {
        if units == TRANS_BLOCKED { None } else if self.walked { Some(0.0) } else { Some(units as f32 * TRANS_UNIT_S) }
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
        let (l, sh) = (a.len_m * scale, a.share as f32 * scale);
        let (sg, sv) = self.slope_costs(g, a);
        (l * self.gen_per_m(net, a) + sh * self.gen_c[c] + scale * sg, l * self.var_m[c] + scale * sv, l * self.fix_m[c] + sh * self.fix_c[c])
    }
    #[inline]
    pub fn slope_costs(&self, g: &WalkGraph, a: &Arc) -> (f32, f32) {
        if a.head_block & ARC_SLOPED == 0 {
            return (0.0, 0.0);
        }
        let s = g.slopes.get(a.edge() as usize);
        let i = (a.rev() as usize) ^ self.slope_dir;
        let t = s.time_dm[i] as f32;
        (t * self.k_slope[0] + s.effort_dm[i] as f32 * self.k_slope[1] + s.steep_dm[i] as f32 * self.k_slope[2], t * 0.1)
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
    off: usize,
    deg: usize,
    k: usize,
}

impl Junctions {
    #[inline]
    pub fn len(&self) -> usize { self.base.len() }
    #[inline]
    pub fn is_empty(&self) -> bool { self.base.is_empty() }
    #[inline]
    pub fn of(&self, node: u32) -> Option<usize> {
        self.of.get(node as usize).copied().filter(|&j| j != NO_NODE).map(|j| j as usize)
    }
    #[inline]
    pub fn tri_idx(deg: usize, k: usize, i: usize) -> Option<usize> {
        if k == i { return None; }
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
    #[inline]
    pub fn units(&self, j: usize, k: usize, i: usize) -> u8 {
        Self::tri_idx(self.deg[j] as usize, k, i).map_or(0, |idx| self.cost[self.off[j] as usize + idx])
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
    if l == LEVEL_NONE { 0 } else { l }
}

enum TempAdj<'a> {
    Borrowed(&'a [u32], &'a [u32]),
    Owned(Vec<u32>, Vec<u32>),
}

impl<'a> TempAdj<'a> {
    fn of(g: &'a WalkGraph) -> Self {
        if g.adj_off.len() == g.nodes.len() + 1 {
            TempAdj::Borrowed(g.adj_off.as_slice(), g.adj.as_slice())
        } else {
            let (off, adj) = build_csr(g.nodes.len(), g.edges.iter().map(|e| (e.a, e.b)));
            TempAdj::Owned(off, adj)
        }
    }
    #[inline]
    fn incident(&self, n: u32) -> &[u32] {
        let (off, adj) = match self {
            TempAdj::Borrowed(o, a) => (*o, *a),
            TempAdj::Owned(o, a) => (o.as_slice(), a.as_slice()),
        };
        &adj[off[n as usize] as usize..off[n as usize + 1] as usize]
    }
}

fn upside_down(g: &WalkGraph, adj: &TempAdj<'_>) -> Vec<u32> {
    let has = |n: u32, l: Level2| {
        adj.incident(n).iter().any(|&f| {
            let fd = &g.edges[f as usize];
            fd.level_a == fd.level_b && fd.level_a == l && !matches!(fd.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift)
        })
    };
    (0..g.edges.len() as u32)
        .into_par_iter()
        .filter(|&e| {
            let ed = &g.edges[e as usize];
            ed.kind != EdgeKind::Lift && ed.level_a != ed.level_b && ed.level_a != LEVEL_NONE && ed.level_b != LEVEL_NONE
                && has(ed.a, ed.level_b) && !has(ed.a, ed.level_a) && has(ed.b, ed.level_a) && !has(ed.b, ed.level_b)
        })
        .collect()
}

fn floors_at(ends: &[End], group: &mut Vec<u8>) -> Option<(LevelJoinKind, Vec<Level2>)> {
    group.clear();
    let carriageway = |k: EdgeKind| matches!(k, EdgeKind::Road | EdgeKind::RoadBusy);
    let mut known: Vec<Level2> = ends.iter().filter(|e| e.flat && e.level != LEVEL_NONE).map(|e| e.level).collect();
    known.sort_unstable();
    known.dedup();
    if known.is_empty() || known.len() > 250 {
        return None;
    }
    if known.len() >= 2 {
        if ends.iter().filter(|e| e.flat && e.level != LEVEL_NONE).all(|e| carriageway(e.kind)) {
            return None;
        }
        group.extend(ends.iter().map(|e| {
            let l = lvl0(e.level) as i32;
            known.iter().enumerate().min_by_key(|&(_, &f)| (lvl0(f) as i32 - l).abs()).unwrap().0 as u8
        }));
        return Some((LevelJoinKind::Levels, known));
    }
    let l = known[0];
    if l == 0 || ends.iter().any(|e| !e.flat && e.level == LEVEL_NONE) {
        return None;
    }
    let (off_ground, kind) = if l < 0 { (EF_TUNNEL | EF_INDOOR, LevelJoinKind::StreetOverTunnel) } else { (EF_BRIDGE, LevelJoinKind::StreetUnderBridge) };
    let buried = |e: &End| if l < 0 { e.flags & EF_INDOOR != 0 || e.flags & (EF_TUNNEL | EF_COVERED) == EF_TUNNEL } else { e.flags & EF_BRIDGE != 0 };
    let (mut n_lev, mut n_street, mut street_kind) = (0, 0, false);
    for e in ends.iter().filter(|e| e.flat) {
        if e.level == l {
            if carriageway(e.kind) || !buried(e) { return None; }
            n_lev += 1;
        } else if e.flags & (off_ground | EF_TUNNEL | EF_INDOOR) == 0 {
            n_street += 1;
            street_kind |= matches!(e.kind, EdgeKind::Crossing | EdgeKind::Sidewalk | EdgeKind::Road | EdgeKind::RoadBusy | EdgeKind::Platform);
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
    #[inline]
    pub fn states_of(&self, node: u32) -> std::ops::Range<u32> {
        match self.jun.of(node) {
            Some(j) => self.jun.base[j]..self.jun.base[j] + self.jun.deg[j] as u32,
            None => node..node + 1,
        }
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
        let Some(t) = at.filter(|_| rules::is_on(rules::HOURS)) else { return Vec::new() };
        (0..self.hours_str.len() as u32).filter(|&i| self.hour_closed_at(i, t)).collect()
    }
    pub fn closed_among(&self, ways: &[u32], at: Option<WalkTime>) -> Vec<u32> {
        let Some(t) = at.filter(|_| rules::is_on(rules::HOURS)) else { return Vec::new() };
        ways.iter().copied().filter(|&i| self.hour_closed_at(i, t)).collect()
    }
    #[inline]
    pub fn hours_of(&self, e: u32) -> Option<u32> { self.eh_edge.binary_search(&e).ok().map(|i| self.eh_idx[i]) }
    #[inline]
    pub fn has_hours(&self) -> bool { !self.hours_str.is_empty() }
    pub fn level_joins(&self) -> &[LevelJoin] {
        const KINDS: [LevelJoinKind; 3] = [LevelJoinKind::Levels, LevelJoinKind::StreetOverTunnel, LevelJoinKind::StreetUnderBridge];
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
    pub fn edge_view(&self, g: &WalkGraph, e: u32) -> WalkEdge {
        let mut ed = g.edges[e as usize];
        if self.flipped.binary_search(&e).is_ok() {
            std::mem::swap(&mut ed.level_a, &mut ed.level_b);
            let up = ed.flags & (EF_UP_AB | EF_UP_BA);
            ed.flags &= !(EF_UP_AB | EF_UP_BA);
            if up & EF_UP_AB != 0 { ed.flags |= EF_UP_BA; }
            if up & EF_UP_BA != 0 { ed.flags |= EF_UP_AB; }
        }
        ed
    }
    pub fn adopt(&mut self) {
        static NEXT_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        self.id = NEXT_ID.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    }

    pub fn build(g: &WalkGraph) -> Net {
        let n0 = u32::try_from(g.nodes.len()).ok().filter(|&v| v < NO_NODE).expect("walk graph node count exceeds u32::MAX - 1");
        assert!(g.edges.len() < (u32::MAX / 2) as usize && g.geom.len() <= u32::MAX as usize && g.attrs.hours.len() < u32::MAX as usize);
        let adj = TempAdj::of(g);
        let flipped = upside_down(g, &adj);
        let is_flipped = |e: u32| flipped.binary_search(&e).is_ok();
        let nflag = |n: u32| g.node_flags.get(n as usize).copied().unwrap_or(0);
        let way = |e: u32| g.edge_way.get(e as usize).copied().unwrap_or(0);

        let mut special: Vec<u32> = g.node_flags.iter().enumerate().filter(|(_, f)| **f & NF_ELEVATOR != 0).map(|(n, _)| n as u32).collect();
        let lifts: Vec<(u32, &WalkEdge)> = g.edges.iter().enumerate().filter(|(_, ed)| ed.kind == EdgeKind::Lift).map(|(e, ed)| (e as u32, ed)).collect();
        for &(_, ed) in &lifts { special.extend([ed.a, ed.b]); }
        special.sort_unstable();
        special.dedup();
        let at = |n: u32| special.binary_search(&n).unwrap() as u32;
        let mut dsu = Dsu::new(special.len());
        for &(_, ed) in &lifts { dsu.union(at(ed.a), at(ed.b)); }
        let mut lift_box = vec![(i32::MAX, i32::MAX, i32::MIN, i32::MIN); special.len()];
        for &(e, ed) in &lifts {
            let b = &mut lift_box[dsu.find(at(ed.a)) as usize];
            for p in g.edge_geom(e) {
                *b = (b.0.min(p.lat), b.1.min(p.lon), b.2.max(p.lat), b.3.max(p.lon));
            }
        }
        let mut lift_reach_m: Vec<f32> = lift_box.into_iter().filter(|b| b.0 <= b.2).map(|b| LatLon { lat: b.0, lon: b.1 }.dist_m(&LatLon { lat: b.2, lon: b.3 }) / 0.995).collect();
        let lift_slack_m = lift_reach_m.iter().copied().fold(0f32, f32::max);
        lift_reach_m.retain(|&r| r * 0.995 / ESCALATOR_MPS > LIFT_S);

        let (mut orig, mut remap, mut virt) = (Vec::new(), FxHashMap::<u32, [u32; 2]>::default(), Vec::new());
        let (mut ends, mut groups) = (Vec::new(), Vec::<(Level2, u32)>::new());
        let collect_ends = |n: u32, ends: &mut Vec<(u32, usize)>| {
            ends.clear();
            for &e in adj.incident(n) {
                let ed = &g.edges[e as usize];
                for (end, node) in [ed.a, ed.b].into_iter().enumerate() {
                    if node == n && !ends.contains(&(e, end)) { ends.push((e, end)); }
                }
            }
        };
        let level_at = |e: u32, end: usize| {
            let ed = &g.edges[e as usize];
            if (end == 0) != is_flipped(e) { ed.level_a } else { ed.level_b }
        };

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
        let (mut joins, mut floor_of, mut end_info, mut ids) = (Vec::new(), Vec::new(), Vec::new(), Vec::new());
        for &n in &candidates {
            if special.binary_search(&n).is_ok() { continue; }
            collect_ends(n, &mut ends);
            end_info.clear();
            end_info.extend(ends.iter().map(|&(e, end)| {
                let ed = &g.edges[e as usize];
                End { level: level_at(e, end), flat: ed.level_a == ed.level_b && !matches!(ed.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift), kind: ed.kind, flags: ed.flags }
            }));
            let Some((kind, levels)) = floors_at(&end_info, &mut floor_of) else { continue };
            ids.clear();
            for f in 0..levels.len() {
                ids.push(if f == 0 { n } else { orig.push(n); n0 + orig.len() as u32 - 1 });
            }
            for (i, &(e, end)) in ends.iter().enumerate() {
                let id = ids[floor_of[i] as usize];
                if id != n {
                    let ed = &g.edges[e as usize];
                    remap.entry(e).or_insert([ed.a, ed.b])[end] = id;
                }
            }
            let wc = if nflag(n) & NF_NO_WHEELCHAIR != 0 { C_WC_BLOCK } else { 0 };
            for i in 0..levels.len() {
                for j in 0..levels.len() {
                    if i != j {
                        let rise = (lvl0(levels[i]) as i32 - lvl0(levels[j]) as i32).abs().max(1) as f32;
                        virt.push((ids[i], ids[j], K_JUMP | wc, rise * JUMP_M_PER_HALF_LEVEL));
                    }
                }
            }
            joins.push(LevelJoin { node: n, kind, levels });
        }
        let lift_from = n0 + orig.len() as u32;

        for &n in &special {
            collect_ends(n, &mut ends);
            let is_lift = |e: u32| g.edges[e as usize].kind == EdgeKind::Lift;
            let (n_lift, elevator) = (ends.iter().filter(|&&(e, _)| is_lift(e)).count(), nflag(n) & NF_ELEVATOR != 0);
            groups.clear();
            let mut assigned = Vec::with_capacity(ends.len());
            for &(e, end) in ends.iter().filter(|&&(e, _)| !is_lift(e)) {
                let key = if !elevator || n_lift > 0 { 0 } else { lvl0(level_at(e, end)) };
                let id = match groups.iter().find(|g| g.0 == key) {
                    Some(&(_, id)) => id,
                    None => {
                        let id = if groups.is_empty() { n } else { orig.push(n); n0 + orig.len() as u32 - 1 };
                        groups.push((key, id));
                        id
                    }
                };
                assigned.push((e, end, id));
            }
            let twin = if n_lift > 0 || groups.len() >= 2 { orig.push(n); n0 + orig.len() as u32 - 1 } else { NO_NODE };
            for &(e, end) in ends.iter().filter(|&&(e, _)| is_lift(e)) { assigned.push((e, end, twin)); }
            for &(e, end, id) in &assigned {
                if id != n {
                    let ed = &g.edges[e as usize];
                    remap.entry(e).or_insert([ed.a, ed.b])[end] = id;
                }
            }
            if twin != NO_NODE {
                let wc = if nflag(n) & NF_NO_WHEELCHAIR != 0 { C_WC_BLOCK } else { 0 };
                for &(_, id) in &groups {
                    virt.push((id, twin, K_BOARD | wc, 0.0));
                    virt.push((twin, id, K_ALIGHT, 0.0));
                }
            }
        }
        let n = n0.checked_add(u32::try_from(orig.len()).unwrap()).filter(|&v| v < NO_NODE).expect("walk graph internal nodes exceed u32::MAX - 1");

        let (mut chain_idx, mut chain_edges) = (FxHashMap::default(), Vec::new());
        for (e, ed) in g.edges.iter().enumerate() {
            if matches!(ed.kind, EdgeKind::Crossing | EdgeKind::Steps) {
                chain_idx.insert(e as u32, chain_edges.len() as u32);
                chain_edges.push(e as u32);
            }
        }
        let mut dsu = Dsu::new(chain_edges.len());
        for (i, &e) in chain_edges.iter().enumerate() {
            let (ed, w) = (&g.edges[e as usize], way(e));
            if w == 0 { continue; }
            for node in [ed.a, ed.b] {
                for &f in adj.incident(node) {
                    if f > e && way(f) == w && g.edges[f as usize].kind == ed.kind {
                        if let Some(&j) = chain_idx.get(&f) { dsu.union(i as u32, j); }
                    }
                }
            }
        }
        drop(adj);
        let (mut chain_len, mut chain_flags) = (vec![0f32; chain_edges.len()], vec![0u16; chain_edges.len()]);
        for (i, &e) in chain_edges.iter().enumerate() {
            let (r, ed) = (dsu.find(i as u32) as usize, &g.edges[e as usize]);
            chain_len[r] += g.edge_len_m(e);
            let mut f = ed.flags & (EF_SIGNALS | EF_MARKED);
            if ed.kind == EdgeKind::Crossing && (nflag(ed.a) | nflag(ed.b)) & NF_CROSSING_SIGNALS != 0 { f |= EF_SIGNALS; }
            chain_flags[r] |= f;
        }

        let ends_of = |e: u32, ed: &WalkEdge| remap.get(&e).map_or((ed.a, ed.b), |r| (r[0], r[1]));
        let mut arc_off = vec![0u32; n as usize + 2];
        for (e, ed) in g.edges.iter().enumerate() {
            let (ia, ib) = ends_of(e as u32, ed);
            arc_off[ia as usize + 2] += 1;
            arc_off[ib as usize + 2] += 1;
        }
        for &(t, _, _, _) in &virt { arc_off[t as usize + 2] += 1; }
        for i in 2..arc_off.len() {
            arc_off[i] = arc_off[i].checked_add(arc_off[i - 1]).expect("walk routing arc count exceeds u32::MAX");
        }
        let total = arc_off[n as usize + 1] as usize;
        let (has_attrs, has_slopes) = (g.attrs.fits(g), g.slopes.len() == g.edges.len());
        let mut arcs = vec![Arc { head: 0, state: 0, edge_dir: 0, len_m: 0.0, cls: 0, head_block: 0, share: 0 }; total];
        for (e, ed) in g.edges.iter().enumerate() {
            let e = e as u32;
            let (ia, ib) = ends_of(e, ed);
            let (mut flags, mut share) = (ed.flags, 65535u16);
            if let Some(&ci) = chain_idx.get(&e) {
                let r = dsu.find(ci) as usize;
                flags |= chain_flags[r];
                let em = g.edge_len_m(e);
                if chain_len[r] > em + 0.05 { share = ((em / chain_len[r]) * 65535.0).round().clamp(1.0, 65535.0) as u16; }
            }
            let (mut base, mut grp) = (ed.kind as u8, 0u8);
            if has_attrs {
                let ea = g.attrs.edge(e);
                if ea & EA_SIDEWALK_SEPARATE != 0 && matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) && flags & EF_HAS_SIDEWALK == 0 { grp |= ARC_G_SEPARATE; }
                if ea & EA_CAR_ONLY != 0 { grp |= ARC_G_CAR; }
                if ea & EA_FAVOURED != 0 { grp |= ARC_G_FAVOURED; }
                if ea & EA_HOURS != 0 { grp |= ARC_HOURS; }
            }
            if has_slopes && g.slopes.get(e as usize).has_penalty() { grp |= ARC_SLOPED; }
            if flags & EF_WHEELCHAIR_NO != 0 { base |= C_WC_BLOCK; }
            if flags & EF_ROUGH != 0 { base |= C_ROUGH; }
            match ed.kind {
                EdgeKind::Steps if flags & EF_RAMP != 0 => base |= C_X,
                EdgeKind::Crossing if flags & EF_SIGNALS != 0 => base |= C_X,
                EdgeKind::Crossing if flags & EF_MARKED != 0 => base |= C_Y,
                EdgeKind::Road | EdgeKind::RoadBusy if flags & EF_HAS_SIDEWALK != 0 => base |= C_X,
                _ => {}
            }
            let len_m = g.edge_len_m(e).max(g.nodes[ed.a as usize].dist_m(&g.nodes[ed.b as usize]));
            let (ab, ba) = (ed.flags & EF_ONEWAY_BA == 0, ed.flags & EF_ONEWAY_AB == 0);
            let dir_bits = |fwd: bool, back: bool| if fwd { 0 } else { ARC_NO_FWD } | if back { 0 } else { ARC_NO_BACK };
            for (tail, head, end_node, dir, edge_dir) in [(ia, ib, ed.b, dir_bits(ab, ba), e << 1), (ib, ia, ed.a, dir_bits(ba, ab), e << 1 | 1)] {
                let head_block = if nflag(end_node) & NF_NO_WHEELCHAIR != 0 { ARC_BARRIER } else { 0 } | dir | grp;
                let slot = &mut arc_off[tail as usize + 1];
                arcs[*slot as usize] = Arc { head, state: head, edge_dir, len_m, cls: base, head_block, share };
                *slot += 1;
            }
        }
        for &(t, h, cls, len_m) in &virt {
            let slot = &mut arc_off[t as usize + 1];
            arcs[*slot as usize] = Arc { head: h, state: h, edge_dir: NO_EDGE << 1, len_m, cls, head_block: 0, share: 65535 };
            *slot += 1;
        }
        arc_off.truncate(n as usize + 1);

        let mut remap_pairs: Vec<_> = remap.into_iter().collect();
        remap_pairs.sort_unstable_by_key(|x| x.0);
        let (remap_edge, remap_ends): (Vec<_>, Vec<_>) = remap_pairs.into_iter().unzip();
        let (mut join_node, mut join_kind, mut join_off, mut join_levels) = (Vec::with_capacity(joins.len()), Vec::with_capacity(joins.len()), Vec::with_capacity(joins.len() + 1), Vec::new());
        join_off.push(0u32);
        for j in joins {
            join_node.push(j.node);
            join_kind.push(match j.kind { LevelJoinKind::Levels => 0, LevelJoinKind::StreetOverTunnel => 1, LevelJoinKind::StreetUnderBridge => 2 });
            join_levels.extend_from_slice(&j.levels);
            join_off.push(u32::try_from(join_levels.len()).unwrap());
        }
        let (hours_str, eh_edge, eh_idx) = if has_attrs {
            let (ee, ei): (Vec<_>, Vec<_>) = g.attrs.edge_hours.iter().map(|&[e, i]| (e, i)).unzip();
            (g.attrs.hours.clone(), ee, ei)
        } else {
            (Strs::new(), Vec::new(), Vec::new())
        };

        let mut net = Net {
            id: 0, n0, n, orig: orig.into(), arc_off: arc_off.into(), arcs: arcs.into(),
            remap_edge: remap_edge.into(), remap_ends: remap_ends.into(), lift_slack_m, lift_reach_m: lift_reach_m.into(),
            n_lift_nodes: special.len() as u32, lift_from, join_node: join_node.into(), join_kind: join_kind.into(),
            join_off: join_off.into(), join_levels: join_levels.into(), joins_cache: OnceLock::new(),
            flipped: flipped.into(), jun: Junctions::default(), ns: n, hours_str, eh_edge: eh_edge.into(),
            eh_idx: eh_idx.into(), parsed_hours: RwLock::new(FxHashMap::default()),
        };
        net.build_junctions(g);
        net.adopt();
        net
    }

    fn bearing_out(&self, g: &WalkGraph, x: usize) -> f32 {
        let a = &self.arcs[x];
        let pts = g.edge_geom(a.edge());
        if pts.len() < 2 { return 0.0; }
        let at = |i: usize| if a.rev() { pts[pts.len() - 1 - i] } else { pts[i] };
        let (p0, mut q, mut i) = (at(0), at(1), 1);
        let mut d = p0.dist_m(&q);
        while d < 4.0 && i + 1 < pts.len() {
            let r = at(i + 1);
            d += q.dist_m(&r);
            q = r;
            i += 1;
        }
        let (dx, dy) = LocalFrame::new(p0).xy(q);
        ((dx.atan2(dy).to_degrees() + 360.0) % 360.0) as f32
    }

    fn node_transitions(&self, g: &WalkGraph, u: u32, on: u32) -> Option<Vec<u8>> {
        self.node_matrix(g, u, on).filter(|c| c.iter().any(|&v| v > 0))
    }

    pub fn transition(&self, g: &WalkGraph, u: u32, e_in: u32, e_out: u32) -> (f32, f32, bool) {
        if u >= self.n0 || u >= self.n { return (0.0, 0.0, false); }
        let r = self.out(u);
        let slot = |e: u32| self.arcs[r.clone()].iter().position(|a| a.edge() == e);
        let (Some(k), Some(i)) = (slot(e_in), slot(e_out)) else { return (0.0, 0.0, false) };
        let part = |on: u32| Junctions::tri_idx(r.len(), k, i).map_or(0, |idx| self.node_matrix(g, u, on).map_or(0, |m| m[idx]));
        let (t, c) = (part(rules::TURNS), part(rules::CROSS));
        let blocked = c == TRANS_BLOCKED;
        (t as f32 * TRANS_UNIT_S, if blocked { 0.0 } else { c as f32 * TRANS_UNIT_S }, blocked)
    }

    fn node_matrix(&self, g: &WalkGraph, u: u32, on: u32) -> Option<Vec<u8>> {
        if u >= self.n0 { return None; }
        let r = self.out(u);
        let deg = r.len();
        if !(3..=64).contains(&deg) { return None; }
        let arcs = &self.arcs[r.clone()];
        if arcs.iter().any(|a| a.edge() == NO_EDGE) { return None; }
        let (attrs, has_attrs) = (&g.attrs, g.attrs.fits(g));
        let crossing_no = has_attrs && attrs.node(u) & NA_CROSSING_NO != 0;
        let mapped = g.node_flags.get(u as usize).copied().unwrap_or(0) & (NF_CROSSING | NF_CROSSING_SIGNALS) != 0;
        let brg: Vec<f32> = r.clone().map(|x| self.bearing_out(g, x)).collect();
        let kind: Vec<EdgeKind> = arcs.iter().map(|a| g.edges[a.edge() as usize].kind).collect();
        let area: Vec<bool> = arcs.iter().map(|a| g.edges[a.edge() as usize].flags & EF_AREA != 0).collect();
        let road = |i: usize| matches!(kind[i], EdgeKind::Road | EdgeKind::RoadBusy);
        let apart = |i: usize| road(i) && has_attrs && attrs.edge(arcs[i].edge()) & EA_SIDEWALK_SEPARATE != 0;
        let size: Vec<u8> = (0..deg)
            .map(|i| if !road(i) { RC_NONE } else if has_attrs { attrs.road(arcs[i].edge()) } else if kind[i] == EdgeKind::RoadBusy { RC_SECONDARY } else { RC_MINOR })
            .collect();
        let (mut cost, mut pos) = (vec![0u8; deg * (deg - 1) / 2], 0usize);
        for k in 0..deg {
            for i in k + 1..deg {
                let mut units = 0u32;
                let diff = (brg[i] - brg[k]).rem_euclid(360.0);
                let dev = 180.0 - diff.min(360.0 - diff);
                if on & rules::TURNS != 0 && !area[k] && !area[i] && kind[k] != EdgeKind::Platform && kind[i] != EdgeKind::Platform {
                    if dev > 145.0 { units += TURN_BACK_UNITS as u32; } else if dev > 35.0 { units += TURN_UNITS as u32; }
                }
                if on & rules::CROSS != 0 {
                    let sweep = |cw: bool| {
                        let (mut c, mut any_road) = (0u32, false);
                        for j in 0..deg {
                            if j == k || j == i || !road(j) { continue; }
                            let a = (brg[j] - brg[k]).rem_euclid(360.0);
                            if (cw && a > 0.0 && a < diff) || (!cw && a > diff) {
                                any_road = true;
                                c += cross_units(size[j]) as u32;
                            }
                        }
                        (c, any_road)
                    };
                    let ((c_cw, r_cw), (c_ccw, r_ccw)) = (sweep(true), sweep(false));
                    if crossing_no && !road(k) && !road(i) && r_cw && r_ccw {
                        cost[pos] = TRANS_BLOCKED;
                        pos += 1;
                        continue;
                    }
                    if !mapped && kind[k] != EdgeKind::Crossing && kind[i] != EdgeKind::Crossing && (!road(k) || !road(i) || apart(k) || apart(i)) {
                        units += c_cw.min(c_ccw);
                    }
                }
                cost[pos] = units.min(TRANS_BLOCKED as u32 - 1) as u8;
                pos += 1;
            }
        }
        Some(cost)
    }

    fn build_junctions(&mut self, g: &WalkGraph) {
        let on = rules::on();
        if on & (rules::TURNS | rules::CROSS) == 0 { return; }
        let found: Vec<_> = (0..self.n0.min(self.n)).into_par_iter().filter_map(|u| self.node_transitions(g, u, on).map(|c| (u, c))).collect();
        if found.is_empty() { return; }
        let mut jun = Junctions { of: vec![NO_NODE; self.n as usize].into(), ..Default::default() };
        let mut next = self.n;
        for (j, (u, c)) in found.into_iter().enumerate() {
            let deg8 = u8::try_from(self.out(u).len()).unwrap();
            jun.of[u as usize] = j as u32;
            jun.base.push(next);
            jun.off.push(u32::try_from(jun.cost.len()).unwrap());
            jun.deg.push(deg8);
            jun.max.push(if c.contains(&TRANS_BLOCKED) { TRANS_BLOCKED } else { c.iter().copied().max().unwrap_or(0) });
            jun.cost.extend(c);
            next = next.checked_add(deg8 as u32).filter(|&v| v < NO_NODE).unwrap();
        }
        let states: Vec<u32> = (0..self.arcs.len())
            .into_par_iter()
            .map(|x| {
                let a = &self.arcs[x];
                let Some(j) = jun.of(a.head) else { return a.state };
                if a.edge() == NO_EDGE { return a.state; }
                let back = a.edge_dir ^ 1;
                self.arcs[self.out(a.head)].iter().position(|b| b.edge_dir == back).map_or(a.state, |k| jun.base[j] + k as u32)
            })
            .collect();
        for (a, s) in self.arcs.iter_mut().zip(states) { a.state = s; }
        (self.ns, self.jun) = (next, jun);
    }

    #[inline]
    pub fn out(&self, node: u32) -> std::ops::Range<usize> {
        self.arc_off[node as usize] as usize..self.arc_off[node as usize + 1] as usize
    }

    pub fn visit_incident_edges(&self, node: u32, mut f: impl FnMut(u32) -> bool) -> bool {
        if node >= self.n { return false; }
        let mut has_virt = false;
        for a in &self.arcs[self.out(node)] {
            let e = a.edge();
            if e == NO_EDGE { has_virt = true; } else if f(e) { return true; }
        }
        if !has_virt { return false; }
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
                } else if u != node && f(e) {
                    return true;
                }
            }
        }
        false
    }

    #[inline]
    pub fn orig_node(&self, node: u32) -> u32 {
        if node < self.n0 { node } else { self.orig[(node - self.n0) as usize] }
    }

    pub fn edge_arcs(&self, g: &WalkGraph, e: u32) -> EdgeArcs {
        let ed = &g.edges[e as usize];
        let (ia, ib) = self.remap_edge.binary_search(&e).map(|i| (self.remap_ends[i][0], self.remap_ends[i][1])).unwrap_or((ed.a, ed.b));
        let find = |tail: u32, key: u32| {
            let r = self.out(tail);
            let base = r.start;
            self.arcs[r].iter().position(|a| a.edge_dir == key).map_or(NO_NODE, |i| (base + i) as u32)
        };
        EdgeArcs { ia, ib, fwd: find(ia, e << 1), back: find(ib, e << 1 | 1) }
    }

    pub fn components(&self, g: &WalkGraph, p: &WalkProfile) -> Vec<u32> {
        let mut table = CostTable::new();
        table.fill(p);
        let (ne, mut dsu) = (g.edges.len(), Dsu::new(self.n as usize));
        let (mut eflags, mut e_ia, mut e_ib) = (vec![0u8; ne], vec![0u32; ne], vec![0u32; ne]);
        for u in 0..self.n {
            for a in &self.arcs[self.out(u)] {
                let e = a.edge();
                if e == NO_EDGE {
                    if table.usable[a.cls as usize] { dsu.union(u, a.head); }
                    continue;
                }
                let eu = e as usize;
                if !a.rev() {
                    e_ia[eu] = u;
                    if table.through(a) { eflags[eu] |= 1; }
                } else {
                    e_ib[eu] = u;
                    if table.through(a) { eflags[eu] |= 2; }
                }
                if table.usable[a.cls as usize] { eflags[eu] |= 4; }
            }
        }
        for (e, ed) in g.edges.iter().enumerate() {
            let (f, b, oneway) = (eflags[e] & 1 != 0, eflags[e] & 2 != 0, ed.flags & (EF_ONEWAY_AB | EF_ONEWAY_BA) != 0);
            if (f && b) || (oneway && (f || b)) { dsu.union(e_ia[e], e_ib[e]); }
        }
        let check_barrier = table.head_mask & ARC_BARRIER != 0;
        let open = |n: u32| !check_barrier || g.node_flags.get(self.orig_node(n) as usize).copied().unwrap_or(0) & NF_NO_WHEELCHAIR == 0;
        for e in 0..ne {
            let (a, b) = (e_ia[e], e_ib[e]);
            e_ia[e] = if eflags[e] & 4 == 0 { u32::MAX } else if open(a) { dsu.find(a) } else if open(b) { dsu.find(b) } else { u32::MAX - 1 - e as u32 };
        }
        e_ia
    }

    pub fn step_free_crumbs(&self, g: &WalkGraph) -> Vec<bool> {
        let comp = self.components(g, &WalkProfile::step_free(DEFAULT_SPEED_MPS));
        let mut all = Dsu::new(g.nodes.len());
        for ed in &g.edges { all.union(ed.a, ed.b); }
        let (mut len, mut len_all) = (FxHashMap::<u32, f32>::default(), FxHashMap::<u32, f32>::default());
        for (e, ed) in g.edges.iter().enumerate() {
            let em = g.edge_len_m(e as u32);
            if comp[e] != u32::MAX { *len.entry(comp[e]).or_default() += em; }
            *len_all.entry(all.find(ed.a)).or_default() += em;
        }
        (0..g.edges.len()).map(|e| comp[e] != u32::MAX && len[&comp[e]] < crate::SNAP_MIN_PIECE_M && len_all[&all.find(g.edges[e].a)] > len[&comp[e]] + 0.5).collect()
    }

    pub fn islands(&self, g: &WalkGraph, anchors: Option<&[u32]>) -> Vec<bool> {
        let comp = self.components(g, &WalkProfile::normal(DEFAULT_SPEED_MPS));
        let mut keep: FxHashMap<u32, f32> = FxHashMap::default();
        match anchors {
            None => {
                for (e, &c) in comp.iter().enumerate() {
                    if c != u32::MAX { *keep.entry(c).or_default() += g.edge_len_m(e as u32); }
                }
                keep.retain(|_, m| *m >= crate::ISLAND_M);
            }
            Some(a) => keep.extend(a.iter().filter_map(|&e| comp.get(e as usize)).filter(|&&c| c != u32::MAX).map(|&c| (c, 0.0))),
        }
        comp.iter().map(|&c| c != u32::MAX && !keep.contains_key(&c)).collect()
    }

    pub fn heap_bytes(&self) -> usize {
        self.arcs.len() * std::mem::size_of::<Arc>() + (self.arc_off.len() + self.orig.len() + self.lift_reach_m.len() + self.jun.of.len()) * 4
            + self.remap_edge.len() * 12 + self.jun.base.len() * 10 + self.jun.cost.len() + self.eh_edge.len() * 8
    }
}

/// Uniform spatial grid over edge geometry for nearest-edge snapping and bbox queries.
pub(crate) mod index {
    use super::{class_cost, lvl0, C_ROUGH, C_WC_BLOCK, C_X};
    use crate::SnapOptions;
    use kante_core::geo::{planar, M_PER_DEG_LAT, REF_LAT};
    use kante_core::*;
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
        pub(crate) off: kante_core::flat::Arr<u32>,
        pub(crate) items: kante_core::flat::Arr<u32>,
    }

    fn edge_class(ed: &WalkEdge) -> u8 {
        let mut c = ed.kind as u8;
        if ed.flags & EF_WHEELCHAIR_NO != 0 { c |= C_WC_BLOCK; }
        if ed.flags & EF_ROUGH != 0 { c |= C_ROUGH; }
        if (ed.kind == EdgeKind::Steps && ed.flags & EF_RAMP != 0) || (matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) && ed.flags & EF_HAS_SIDEWALK != 0) {
            c |= C_X;
        }
        c
    }

    #[derive(Default, serde::Serialize, serde::Deserialize)]
    pub(crate) struct Crumbs {
        bits: kante_core::flat::Arr<u64>,
    }

    impl Crumbs {
        pub fn from_flags(flags: impl Iterator<Item = bool>) -> Crumbs {
            let mut bits = Vec::new();
            for (i, f) in flags.enumerate() {
                if i % 64 == 0 { bits.push(0u64); }
                if f { *bits.last_mut().unwrap() |= 1 << (i % 64); }
            }
            Crumbs { bits: bits.into() }
        }
        #[inline]
        pub fn contains(&self, e: u32) -> bool {
            self.bits.get(e as usize / 64).is_some_and(|w| w >> (e % 64) & 1 != 0)
        }
        pub fn heap_bytes(&self) -> usize { self.bits.len() * 8 }
    }

    #[inline]
    pub(crate) fn edge_allowed(e: u32, ed: &WalkEdge, opts: &SnapOptions, crumbs: &Crumbs) -> bool {
        if opts.exclude_kinds & (1u32 << ed.kind as u8) != 0 { return false; }
        if let Some(l) = opts.level {
            let (la, lb) = (lvl0(ed.level_a), lvl0(ed.level_b));
            if l < la.min(lb) || l > la.max(lb) { return false; }
        }
        if let Some(p) = &opts.profile {
            if class_cost(edge_class(ed), p).is_none() || ((p.wheelchair || p.stairs == StairsPref::Never) && crumbs.contains(e)) {
                return false;
            }
        }
        true
    }

    impl Grid {
        pub fn build(g: &WalkGraph) -> Grid {
            let none = (i32::MAX, i32::MAX, i32::MIN, i32::MIN);
            let mut bb = g.geom
                .par_chunks(1 << 16)
                .map(|pts| pts.iter().fold(none, |b, p| (b.0.min(p.lat), b.1.min(p.lon), b.2.max(p.lat), b.3.max(p.lon))))
                .reduce(|| none, |a, b| (a.0.min(b.0), a.1.min(b.1), a.2.max(b.2), a.3.max(b.3)));
            if bb.0 > bb.2 { bb = (0, 0, 0, 0); }
            let (kx, ky) = (1e-7 * M_PER_DEG_LAT * REF_LAT.to_radians().cos(), 1e-7 * M_PER_DEG_LAT);
            let (w, h) = ((bb.3 as f64 - bb.1 as f64) * kx, (bb.2 as f64 - bb.0 as f64) * ky);
            let cell = ((w * h) / MAX_CELLS).sqrt().max(MIN_CELL_M);
            let (nx, ny) = ((w / cell).floor() as i32 + 1, (h / cell).floor() as i32 + 1);
            let mut grid = Grid { lat0: bb.0, lon0: bb.1, kx, ky, cell: cell as f32, inv: (1.0 / cell) as f32, nx, ny, off: Vec::new().into(), items: Vec::new().into() };

            const CHUNK: usize = 4096;
            let gr = &grid;
            let chunks: Vec<Vec<u64>> = g.edges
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
            let ncells = nx as usize * ny as usize;
            let mut off = vec![0u32; ncells + 1];
            for ch in &chunks {
                for &p in ch { off[(p >> 32) as usize + 1] += 1; }
            }
            for i in 1..off.len() { off[i] += off[i - 1]; }
            let (mut items, mut cur) = (vec![0u32; off[ncells] as usize], off.clone());
            for ch in &chunks {
                for &p in ch {
                    let c = (p >> 32) as usize;
                    items[cur[c] as usize] = p as u32;
                    cur[c] += 1;
                }
            }
            (grid.off, grid.items) = (off.into(), items.into());
            grid
        }
        pub fn heap_bytes(&self) -> usize { (self.off.len() + self.items.len()) * 4 }
        pub fn cell_m(&self) -> f32 { self.cell }
        pub fn cells(&self) -> usize { self.nx as usize * self.ny as usize }
        pub fn entries(&self) -> usize { self.items.len() }
        #[inline]
        fn gxy(&self, p: &LatLon) -> (f32, f32) {
            (((p.lon as f64 - self.lon0 as f64) * self.kx) as f32, ((p.lat as f64 - self.lat0 as f64) * self.ky) as f32)
        }
        #[inline]
        fn cx(&self, x: f32) -> i32 { ((x * self.inv).floor() as i32).clamp(0, self.nx - 1) }
        #[inline]
        fn cy(&self, y: f32) -> i32 { ((y * self.inv).floor() as i32).clamp(0, self.ny - 1) }
        #[inline]
        fn cell_items(&self, cx: i32, cy: i32) -> &[u32] {
            let c = cy as usize * self.nx as usize + cx as usize;
            &self.items[self.off[c] as usize..self.off[c + 1] as usize]
        }

        pub(crate) fn raster(&self, pts: &[LatLon], out: &mut Vec<u32>) {
            let Some(first) = pts.first() else { return };
            let (mut ax, mut ay) = self.gxy(first);
            if pts.len() == 1 {
                out.push((self.cy(ay) * self.nx + self.cx(ax)) as u32);
                return;
            }
            let eps = self.cell * 1e-3;
            for p in &pts[1..] {
                let (bx, by) = self.gxy(p);
                let (cx0, cx1, cy0, cy1) = (self.cx(ax.min(bx) - eps), self.cx(ax.max(bx) + eps), self.cy(ay.min(by) - eps), self.cy(ay.max(by) + eps));
                if cx0 == cx1 || cy0 == cy1 || ay == by {
                    for cy in cy0..=cy1 {
                        for cx in cx0..=cx1 { out.push((cy * self.nx + cx) as u32); }
                    }
                } else {
                    let (ymin, ymax, slope) = (ay.min(by), ay.max(by), (bx - ax) / (by - ay));
                    for cy in cy0..=cy1 {
                        let (xa, xb) = (ax + ((cy as f32 * self.cell - eps).max(ymin) - ay) * slope, ax + (((cy + 1) as f32 * self.cell + eps).min(ymax) - ay) * slope);
                        for cx in self.cx(xa.min(xb) - eps).max(cx0)..=self.cx(xa.max(xb) + eps).min(cx1) {
                            out.push((cy * self.nx + cx) as u32);
                        }
                    }
                }
                (ax, ay) = (bx, by);
            }
        }

        #[allow(clippy::too_many_arguments)]
        pub fn nearest(&self, g: &WalkGraph, crumbs: &Crumbs, skip: Option<&Crumbs>, p: LatLon, opts: &SnapOptions, k: usize, out: &mut Vec<Snap>) {
            out.clear();
            if k == 0 || self.items.is_empty() || opts.max_dist_m.is_nan() || opts.max_dist_m < 0.0 { return; }
            let (px, py) = self.gxy(&p);
            let (fx, fy) = (px * self.inv, py * self.inv);
            let (pcx, pcy) = (fx.floor() as i32, fy.floor() as i32);
            let (rx, ry) = (fx - pcx as f32, fy - pcy as f32);
            let border = rx.min(1.0 - rx).min(ry).min(1.0 - ry).max(0.0) * self.cell;
            let frame = LocalFrame::new(p);
            let (mut bound, mut seen) = (opts.max_dist_m, [u32::MAX; 64]);
            let max_ring = (opts.max_dist_m * FRAME_SLACK * self.inv).ceil() as i32 + 1;
            for r in 0..=max_ring {
                if r > 0 && ((r - 1) as f32 * self.cell + border) > bound * FRAME_SLACK { break; }
                let (x0, x1, y0, y1) = (pcx - r, pcx + r, pcy - r, pcy + r);
                if x0 < 0 && y0 < 0 && x1 >= self.nx && y1 >= self.ny { break; }
                if x1 < 0 || y1 < 0 || x0 >= self.nx || y0 >= self.ny { continue; }
                for cy in y0.max(0)..=y1.min(self.ny - 1) {
                    let edge_row = cy == y0 || cy == y1;
                    let (mut cx, step) = (x0.max(0), if edge_row { 1 } else { (2 * r).max(1) });
                    if !edge_row && cx != x0 { cx = x1; }
                    while cx <= x1.min(self.nx - 1) {
                        let dx = (cx as f32 * self.cell - px).max(px - (cx + 1) as f32 * self.cell).max(0.0);
                        let dy = (cy as f32 * self.cell - py).max(py - (cy + 1) as f32 * self.cell).max(0.0);
                        if dx * dx + dy * dy <= (bound * FRAME_SLACK).powi(2) {
                            for &e in self.cell_items(cx, cy) {
                                let h = (e.wrapping_mul(0x9E37_79B1) >> 26) as usize;
                                if seen[h] == e { continue; }
                                seen[h] = e;
                                if !edge_allowed(e, &g.edges[e as usize], opts, crumbs) || skip.is_some_and(|s| s.contains(e)) { continue; }
                                if let Some(s) = project(g, e, &frame, bound) {
                                    if out.iter().any(|o| o.edge == e) { continue; }
                                    let at = out.partition_point(|o| o.dist_m < s.dist_m || (o.dist_m == s.dist_m && o.edge < s.edge));
                                    out.insert(at, s);
                                    out.truncate(k);
                                    if out.len() == k { bound = out[k - 1].dist_m; }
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
            if self.items.is_empty() || bbox.min.lat > bbox.max.lat || bbox.min.lon > bbox.max.lon { return out; }
            let ((x0, y0), (x1, y1)) = (self.gxy(&bbox.min), self.gxy(&bbox.max));
            if x1 < -self.cell || y1 < -self.cell || x0 > (self.nx + 1) as f32 * self.cell || y0 > (self.ny + 1) as f32 * self.cell { return out; }
            let (cx0, cx1, cy0, cy1) = (self.cx(x0), self.cx(x1), self.cy(y0), self.cy(y1));
            for cy in cy0..=cy1 {
                for cx in cx0..=cx1 {
                    let items = self.cell_items(cx, cy);
                    if cy > cy0 && cy < cy1 && cx > cx0 && cx < cx1 {
                        out.extend_from_slice(items);
                    } else {
                        out.extend(items.iter().copied().filter(|&e| geom_hits_box(g.edge_geom(e), bbox)));
                    }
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
        let (mut ax, mut ay) = frame.xy32(*first);
        let mut best = (ax * ax + ay * ay, 0usize, 0f32);
        for (i, q) in pts[1..].iter().enumerate() {
            let (bx, by) = frame.xy32(*q);
            let t = planar::seg_t((0.0, 0.0), (ax, ay), (bx, by));
            let (qx, qy) = planar::lerp((ax, ay), (bx, by), t);
            let d2 = qx * qx + qy * qy;
            if d2 < best.0 { best = (d2, i, t); }
            (ax, ay) = (bx, by);
        }
        if best.0.is_nan() || best.0 > bound * bound { return None; }
        let (seg, t) = (best.1, best.2);
        let (mut before, mut total) = (0f32, 0f32);
        let (mut ax, mut ay) = frame.xy32(*first);
        for (i, q) in pts[1..].iter().enumerate() {
            let (bx, by) = frame.xy32(*q);
            let l = ((bx - ax).powi(2) + (by - ay).powi(2)).sqrt();
            if i < seg { before += l; } else if i == seg { before += l * t; }
            total += l;
            (ax, ay) = (bx, by);
        }
        let frac = if total > 0.0 { (before / total).clamp(0.0, 1.0) } else { 0.0 };
        let pos = if pts.len() > 1 { pts[seg].lerp(&pts[seg + 1], t) } else { *first };
        Some(Snap { edge: e, frac, pos, dist_m: best.0.sqrt() })
    }

    fn geom_hits_box(pts: &[LatLon], b: &BBox) -> bool {
        pts.iter().any(|p| b.contains(p)) || pts.windows(2).any(|w| {
            let ((x0, y0), (dx, dy)) = ((w[0].lon as f64, w[0].lat as f64), ((w[1].lon - w[0].lon) as f64, (w[1].lat - w[0].lat) as f64));
            let (mut t0, mut t1) = (0f64, 1f64);
            for (p, q) in [(-dx, x0 - b.min.lon as f64), (dx, b.max.lon as f64 - x0), (-dy, y0 - b.min.lat as f64), (dy, b.max.lat as f64 - y0)] {
                if p == 0.0 {
                    if q < 0.0 { return false; }
                } else {
                    let r = q / p;
                    if p < 0.0 { t0 = t0.max(r); } else { t1 = t1.min(r); }
                    if t0 > t1 { return false; }
                }
            }
            true
        })
    }
}
