//! Routing network derived from a [`WalkGraph`]: a compact directed arc array
//! with one cost class per arc, lifts expanded into "inside the lift" twin
//! nodes, and waits/penalties that belong to a whole crossing or stair flight
//! spread over the fragments it was split into.

use kante_core::flat::{Arr, Strs};
use kante_core::*;
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::cell::RefCell;
use std::sync::{OnceLock, RwLock};

/// `Arc::edge_dir >> 1` of the virtual arcs that enter / leave a lift.
pub(crate) const NO_EDGE: u32 = u32::MAX >> 1;
pub(crate) const NO_NODE: u32 = u32::MAX;

// Cost class byte: low nibble = kind, high nibble = modifiers.
pub(crate) const C_KIND: u8 = 0x0f;
/// Wheelchairs cannot use it (`wheelchair=no` on the way, or a lift at a barrier node).
pub(crate) const C_WC_BLOCK: u8 = 1 << 4;
pub(crate) const C_ROUGH: u8 = 1 << 5;
/// Steps: has a ramp. Crossing: signals. Road/RoadBusy: sidewalk tagged on the road.
pub(crate) const C_X: u8 = 1 << 6;
/// Crossing: marked (zebra).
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
/// Virtual arc: step into a lift (charges [`LIFT_S`]).
pub(crate) const K_BOARD: u8 = 12;
/// Virtual arc: step out of a lift (free).
pub(crate) const K_ALIGHT: u8 = 13;
/// Virtual arc: change floor at a node where OSM joins flat ways of different
/// levels without stairs, ramp or lift (see [`floors_at`]).
pub(crate) const K_JUMP: u8 = 14;

/// Route choice on a carriageway whose sidewalks are drawn as ways of their own (`EA_SIDEWALK_SEPARATE`), instead of
/// the road's own multiplier: a last resort. Measured at 2, 2.5, 3 and 4 (`kante/tools/refwalks`): 4 as a line
/// through a building scores no better on the checked walks and sends walks round 1.5 to 3 times the length of a
/// stretch where a drawn sidewalk has a gap (out of town); 2.5 keeps 95 % of the gain.
pub(crate) const SEPARATE_MULT: f32 = 2.5;
/// Route choice on a space for cars (`EA_CAR_ONLY`: parking aisles, driveways): at least this.
pub(crate) const CAR_ONLY_MULT: f32 = 1.3;
/// Route choice on a way away from traffic (`EA_FAVOURED`: footways, paths, pedestrian streets and squares): a
/// little less than it takes. The A* bound allows for it.
pub(crate) const FAVOURED_MULT: f32 = 0.95;


/// Transition costs at junctions ([`Junctions`]), in units of half a second.
pub(crate) const TRANS_UNIT_S: f32 = 0.5;
/// A turn of 35° to 145° at a junction of three or more ways: 2 s of route choice.
pub(crate) const TURN_UNITS: u8 = 4;
/// Turning back (more than 145°): 4 s.
pub(crate) const TURN_BACK_UNITS: u8 = 8;
/// Walking over a carriageway at a junction where no crossing is mapped, per carriageway crossed, by road size:
/// tertiary 15 s, secondary 30 s, primary and trunk 45 s. More than a signalled crossing's wait (18 s, real time):
/// the lights 20 to 35 m away are taken rather than the junction.
pub(crate) fn cross_units(road: u8) -> u8 {
    match road {
        RC_TERTIARY => 30,
        RC_SECONDARY => 60,
        RC_PRIMARY | RC_TRUNK => 90,
        _ => 0,
    }
}
/// The bounded searches by preference allow this many seconds more than the slack of their multipliers, for a
/// short walk's turns and crossings.
pub(crate) const TRANS_SLACK_S: f32 = 60.0;
/// Route choice on a way whose opening hours or closing condition exclude the walk's time (on top of the rest).
pub(crate) const CLOSED_MULT: f32 = 20.0;
/// A transition nobody may take (`crossing=no`).
pub(crate) const TRANS_BLOCKED: u8 = u8::MAX;

/// Horizontal metres an unmapped level change is assumed to take per half
/// level, walked as stairs (one floor ≈ 20 steps ≈ 6 m ≈ 10 s at 1.3 m/s).
pub(crate) const JUMP_M_PER_HALF_LEVEL: f32 = 3.0;
/// Route choice: an unmapped level change feels this many seconds longer than
/// it takes, so a mapped staircase or lift a few metres away is preferred.
pub(crate) const JUMP_PENALTY_S: f32 = 20.0;

/// Walking a ramp that runs beside stairs: metres counted per horizontal metre.
pub(crate) const RAMP_FACTOR: f32 = 1.5;
/// `StairsPref::Avoid`: stairs feel this many times longer than they take …
pub(crate) const AVOID_STAIRS_MULT: f32 = 3.0;
/// … plus this many seconds per flight.
pub(crate) const AVOID_STAIRS_FLIGHT_S: f32 = 25.0;

#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
#[repr(C)]
pub(crate) struct Arc {
    pub head: u32,
    /// The search state the arc leads to: `head`, or at a junction with transition costs the state "arrived at
    /// `head` along this arc" ([`Junctions`]).
    pub state: u32,
    /// `edge << 1 | rev`; `rev` = travelling from node `b` to node `a`.
    pub edge_dir: u32,
    pub len_m: f32,
    pub cls: u8,
    /// [`ARC_BARRIER`] if the head node is a barrier wheelchairs cannot pass
    /// (`NF_NO_WHEELCHAIR`): the arc cannot be walked *to its end* by them,
    /// though a walk may end part-way along it. On a one-way edge (an
    /// escalator) also [`ARC_NO_FWD`] or [`ARC_NO_BACK`]: both its arcs exist,
    /// one for searches in the direction of travel, the other for searches
    /// against it (`WalkProfile::backwards`).
    pub head_block: u8,
    /// Share (×65535) of the class's per-crossing / per-flight constant that
    /// this arc carries. 65535 unless the crossing or flight is split into
    /// several edges.
    pub share: u16,
}

kante_core::flat_struct!(Arc: u32, u32, u32, f32, u8, u8, u16);

/// `Arc::head_block`: the head is a barrier for wheelchairs.
pub(crate) const ARC_BARRIER: u8 = 1;
/// `Arc::head_block`: walking the arc is against its one-way edge (only a search against the direction of travel
/// takes it, as the walk the other way).
pub(crate) const ARC_NO_FWD: u8 = 2;
/// `Arc::head_block`: walking the arc the other way is against its one-way edge (a search against the direction of
/// travel does not take it).
pub(crate) const ARC_NO_BACK: u8 = 4;
/// `Arc::head_block`, route-choice groups (the bits above the three of the head): a carriageway whose sidewalks are
/// drawn apart, a space for cars, a way away from traffic. Together with `cls` they index [`CostTable::gen_m`]
/// ([`gen_index`]).
pub(crate) const ARC_G_SEPARATE: u8 = 1 << 3;
pub(crate) const ARC_G_CAR: u8 = 1 << 4;
pub(crate) const ARC_G_FAVOURED: u8 = 1 << 5;
/// `Arc::head_block`: the edge has opening hours ([`Net::edge_hours`]).
pub(crate) const ARC_HOURS: u8 = 1 << 6;
/// `Arc::head_block`: the edge has non-zero slope time, effort or steepness in `WalkGraph::slopes`.
/// Flat edges leave this bit clear so searches skip slope lookups completely.
pub(crate) const ARC_SLOPED: u8 = 1 << 7;

/// Index of an arc's generalised cost per metre in [`CostTable::gen_m`]: its route-choice groups and its class.
#[inline]
pub(crate) fn gen_index(a: &Arc) -> usize {
    (((a.head_block >> 3) & 7) as usize) << 8 | a.cls as usize
}

/// Route-choice rules that can be switched off at run time, to measure each alone: `KANTE_WALK_RULES_OFF` lists
/// them by name, comma-separated (`separate,cross,turns,car,favoured,hours,doors,lines,kerb`, or `all`). Read once.
pub mod rules {
    pub const SEPARATE: u32 = 1 << 0;
    pub const CROSS: u32 = 1 << 1;
    pub const TURNS: u32 = 1 << 2;
    pub const CAR: u32 = 1 << 3;
    pub const FAVOURED: u32 = 1 << 4;
    pub const HOURS: u32 = 1 << 5;
    /// Door preferences (`kante-link`): the main door, the door facing its address's street.
    pub const DOORS: u32 = 1 << 6;
    /// Straight lines onto the network that cross a carriageway (`kante-link`).
    pub const LINES: u32 = 1 << 7;
    /// Not route choice: walks along a carriageway drawn at its edge ([`crate::kerb`]). Off, every walk's line lies
    /// on the graph's edges, as `compare metrics` needs.
    pub const KERB: u32 = 1 << 8;
    const NAMES: [(&str, u32); 9] = [("separate", SEPARATE), ("cross", CROSS), ("turns", TURNS), ("car", CAR), ("favoured", FAVOURED), ("hours", HOURS), ("doors", DOORS), ("lines", LINES), ("kerb", KERB)];

    /// The rules on: all but those `KANTE_WALK_RULES_OFF` names.
    pub fn on() -> u32 {
        static ON: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
        *ON.get_or_init(|| {
            let off = std::env::var("KANTE_WALK_RULES_OFF").unwrap_or_default();
            let mut on = u32::MAX;
            for w in off.split(',').map(str::trim) {
                if w == "all" {
                    on = 0;
                }
                if let Some(&(_, b)) = NAMES.iter().find(|n| n.0 == w) {
                    on &= !b;
                }
            }
            on
        })
    }
    pub fn is_on(rule: u32) -> bool {
        on() & rule != 0
    }

    /// For measuring other values: `KANTE_WALK_TUNE=separate=2.5,favoured=1.0` overrides a multiplier (read once).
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
    /// `SEPARATE_MULT` (2.5), or its `KANTE_WALK_TUNE` override.
    pub fn separate_mult() -> f32 {
        tune("separate", super::SEPARATE_MULT)
    }
    /// `FAVOURED_MULT` (0.95), or its `KANTE_WALK_TUNE` override (at most 1).
    pub fn favoured_mult() -> f32 {
        tune("favoured", super::FAVOURED_MULT).min(1.0)
    }
}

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

/// Real time components and route-choice penalty of one cost class.
pub(crate) struct ClassCost {
    /// Speed-dependent metres per metre of edge.
    pub var_m: f32,
    /// Speed-independent seconds per metre of edge.
    pub fix_m: f32,
    /// Speed-independent seconds per whole crossing / lift ride.
    pub fix_c: f32,
    /// Route-choice multiplier on the time (never reported).
    pub pen_mult: f32,
    /// Route-choice seconds per whole flight (never reported).
    pub pen_c: f32,
}

/// Steps with a ramp are walked on the ramp by everyone who avoids stairs.
#[inline]
pub(crate) fn steps_as_ramp(p: &WalkProfile, has_ramp: bool) -> bool {
    has_ramp && (p.stairs != StairsPref::Ok || p.wheelchair)
}

/// `None` = this walker cannot use arcs of class `c`.
pub(crate) fn class_cost(c: u8, p: &WalkProfile) -> Option<ClassCost> {
    if p.wheelchair && c & C_WC_BLOCK != 0 {
        return None;
    }
    let (x, y) = (c & C_X != 0, c & C_Y != 0);
    let mut cc = ClassCost { var_m: 1.0, fix_m: 0.0, fix_c: 0.0, pen_mult: 1.0, pen_c: 0.0 };
    match c & C_KIND {
        K_FOOTWAY | K_SIDEWALK | K_PEDESTRIAN | K_CORRIDOR | K_PLATFORM => {}
        K_PATH => {
            if p.wheelchair {
                cc.pen_mult = 1.3;
            }
        }
        K_CROSSING => {
            cc.fix_c = if x {
                CROSSING_SIGNAL_S
            } else if y {
                CROSSING_MARKED_S
            } else {
                CROSSING_UNMARKED_S
            };
        }
        K_STEPS => {
            if steps_as_ramp(p, x) {
                cc.var_m = RAMP_FACTOR;
                if p.wheelchair {
                    cc.pen_mult = 1.5;
                }
            } else {
                if p.wheelchair {
                    return None;
                }
                cc.var_m = STAIRS_FACTOR;
                match p.stairs {
                    StairsPref::Ok => {}
                    StairsPref::Avoid => {
                        cc.pen_mult = AVOID_STAIRS_MULT;
                        cc.pen_c = AVOID_STAIRS_FLIGHT_S;
                    }
                    StairsPref::Never => return None,
                }
            }
        }
        K_ESCALATOR => {
            if !p.escalators {
                return None;
            }
            cc.var_m = 0.0;
            cc.fix_m = 1.0 / ESCALATOR_MPS;
        }
        K_LIFT => {
            if !p.lifts {
                return None;
            }
            cc.var_m = 0.0;
        }
        K_ROAD => {
            cc.pen_mult = match (x, p.wheelchair) {
                (true, _) => 1.0,
                (false, false) => 1.05,
                (false, true) => 1.15,
            };
        }
        K_ROADBUSY => {
            cc.pen_mult = match (x, p.wheelchair) {
                (true, false) => 1.05,
                (true, true) => 1.1,
                (false, false) => 1.3,
                (false, true) => 2.0,
            };
        }
        K_BOARD => {
            if !p.lifts {
                return None;
            }
            cc.var_m = 0.0;
            cc.fix_c = LIFT_S;
        }
        K_ALIGHT => cc.var_m = 0.0,
        K_JUMP => {
            // Nobody knows what is there: most likely stairs. Never for a
            // walker who must not meet a step.
            if p.wheelchair || p.stairs == StairsPref::Never {
                return None;
            }
            cc.var_m = STAIRS_FACTOR;
            cc.pen_c = JUMP_PENALTY_S;
            if p.stairs == StairsPref::Avoid {
                cc.pen_mult = AVOID_STAIRS_MULT;
                cc.pen_c += AVOID_STAIRS_FLIGHT_S;
            }
        }
        _ => return None,
    }
    // Rough ground in a wheelchair; not stacked on the kind's own penalty, so
    // no multiplier exceeds 2 (the headroom of the bounded search).
    if c & C_ROUGH != 0 && p.wheelchair {
        cc.pen_mult = cc.pen_mult.max(1.8);
    }
    Some(cc)
}

/// Per-profile lookup: generalised cost and time components per class.
pub(crate) struct CostTable {
    /// Generalised seconds per metre, by route-choice group and class ([`gen_index`]); `INFINITY` when unusable.
    pub gen_m: Vec<f32>,
    /// Generalised seconds per unit of `Arc::share`.
    pub gen_c: [f32; 256],
    pub var_m: [f32; 256],
    pub fix_m: [f32; 256],
    /// Real seconds per unit of `Arc::share`.
    pub fix_c: [f32; 256],
    pub usable: [bool; 256],
    /// The bits of `Arc::head_block` that keep this search from walking an arc to its end: [`ARC_BARRIER`] for a
    /// walker who cannot pass barrier nodes, and always [`CostTable::dir_mask`].
    pub head_mask: u8,
    /// Generalised seconds per decimetre of `Arc::slope` (time, effort, steepness).
    pub k_slope: [f32; 3],
    /// Which of `Arc::slope` a walk along the arc costs: 1 in a search against the direction of travel.
    pub slope_dir: usize,
    /// The one-way bit of `Arc::head_block` this search may not take ([`ARC_NO_FWD`] or [`ARC_NO_BACK`]).
    pub dir_mask: u8,
    /// By the time walked alone ([`CostTable::fill_walked`]): no transition costs (only what is blocked).
    pub walked: bool,
    /// The time opening hours are evaluated at (`None`: every way open, or rule off).
    pub at: Option<WalkTime>,
    /// Lazy per-search cache of `(hours_idx -> closed)` for `at`, populated only for
    /// opening-hours indices actually encountered by this search (never scans all hours).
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
    pub fn fill(&mut self, p: &WalkProfile) {
        let speed = p.speed_mps.max(0.05);
        self.dir_mask = if p.backwards { ARC_NO_BACK } else { ARC_NO_FWD };
        self.head_mask = if p.wheelchair { ARC_BARRIER } else { 0 } | self.dir_mask;
        // a slope's time counts for everyone; its effort as much as the walker minds hills, and a wheelchair
        // minds steep grades on top (unless hills do not matter at all)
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
            match cc {
                Some(cc) => {
                    self.gen_c[c] = (cc.fix_c + cc.pen_c) / 65535.0;
                    self.var_m[c] = cc.var_m;
                    self.fix_m[c] = cc.fix_m;
                    self.fix_c[c] = cc.fix_c / 65535.0;
                    self.usable[c] = true;
                }
                None => {
                    self.gen_c[c] = 0.0;
                    self.var_m[c] = 0.0;
                    self.fix_m[c] = 0.0;
                    self.fix_c[c] = 0.0;
                    self.usable[c] = false;
                }
            }
        }
    }
    /// As [`CostTable::fill`], but the generalised cost is the time walked: no preferences, only what the walker
    /// cannot use at all stays out (a search that finds the quickest walk).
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
    /// Sets the walk's time in O(1) without scanning the network's opening hours;
    /// individual entries are evaluated lazily only when an arc with `ARC_HOURS` is touched.
    pub fn set_time(&mut self, _net: &Net, at: Option<WalkTime>) {
        let at = if !rules::is_on(rules::HOURS) { None } else { at };
        if self.at != at {
            self.at = at;
            self.closed_cache.get_mut().clear();
        }
    }
    /// Clears cached time/hours state (e.g. when switching networks).
    pub fn clear_time(&mut self) {
        self.at = None;
        self.closed_cache.get_mut().clear();
    }
    /// Is the arc's way closed at the walk's time?
    #[inline]
    pub fn is_closed(&self, net: &Net, a: &Arc) -> bool {
        let Some(t) = self.at.filter(|_| a.head_block & ARC_HOURS != 0) else { return false };
        let Some(idx) = net.hours_of(a.edge()) else { return false };
        *self.closed_cache.borrow_mut().entry(idx).or_insert_with(|| net.hour_closed_at(idx, t))
    }
    /// The multiplier of an arc's generalised cost for its hours: [`CLOSED_MULT`] when closed at the walk's time
    /// (not by the time walked alone).
    #[inline]
    pub fn hours_mult(&self, net: &Net, a: &Arc) -> f32 {
        if !self.walked && self.is_closed(net, a) {
            CLOSED_MULT
        } else {
            1.0
        }
    }
    /// Generalised seconds per metre of an arc, hours included.
    #[inline]
    pub fn gen_per_m(&self, net: &Net, a: &Arc) -> f32 {
        self.gen_m[gen_index(a)] * self.hours_mult(net, a)
    }
    /// The generalised seconds of a transition at a junction of so many [`TRANS_UNIT_S`]; `None` when nobody may
    /// take it. By the time walked alone only what is blocked counts.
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
    /// Can this walker walk the arc to its end (class usable, no barrier at the head)?
    #[inline]
    pub fn through(&self, a: &Arc) -> bool {
        self.usable[a.cls as usize] && a.head_block & self.head_mask == 0
    }
    /// (generalised s, var m, fix s) of `scale` (0..=1) of an arc. Generalised
    /// cost is infinite for an unusable arc. A barrier at the head node is
    /// not considered: use [`CostTable::through`] where the walk goes on past it.
    #[inline]
    pub fn arc(&self, g: &WalkGraph, net: &Net, a: &Arc, scale: f32) -> (f32, f32, f32) {
        let c = a.cls as usize;
        if !self.usable[c] || a.head_block & self.dir_mask != 0 {
            return (f32::INFINITY, 0.0, 0.0);
        }
        let l = a.len_m * scale;
        let sh = a.share as f32 * scale;
        let (sg, sv) = self.slope_costs(g, a);
        (l * self.gen_per_m(net, a) + sh * self.gen_c[c] + scale * sg, l * self.var_m[c] + scale * sv, l * self.fix_m[c] + sh * self.fix_c[c])
    }
    /// (generalised seconds, extra `var_m` metres) of a whole arc's slopes; `(0.0, 0.0)` for flat arcs.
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

/// The two arcs of an edge and its end nodes in the routing network.
#[derive(Clone, Copy, Debug)]
pub(crate) struct EdgeArcs {
    pub ia: u32,
    pub ib: u32,
    /// Arc a → b (index into `Net::arcs`; `NO_NODE` only for an edge the network leaves out). On a one-way edge
    /// both arcs exist: `Arc::head_block` says which direction of search may take each.
    pub fwd: u32,
    pub back: u32,
}

/// The routing network ([`Net::build`]), or one read from `walkindex.bin` ([`crate::WalkIndex`]): all its
/// bulk arrays live in place in the mapped file (zero heap copy and zero full-graph pass at server start).
#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct Net {
    /// Unique among the networks of this process (the searches' per-thread scratch is for one at a time).
    #[serde(skip)]
    pub id: u64,
    /// Number of nodes of the graph; routing nodes `>= n0` are virtual.
    pub n0: u32,
    /// Number of routing nodes.
    pub n: u32,
    /// Graph node of virtual node `n0 + i`.
    pub orig: Arr<u32>,
    pub arc_off: Arr<u32>,
    pub arcs: Arr<Arc>,
    /// Routing end nodes of the edges that touch a lift or level join, sorted ascending by edge id.
    pub remap_edge: Arr<u32>,
    pub remap_ends: Arr<[u32; 2]>,
    /// Longest reach of a lift: slack for the A* bound inside lifts.
    pub lift_slack_m: f32,
    /// How far each lift that can beat walking reaches sideways (metres): what it can save against the A* bound.
    pub lift_reach_m: Arr<f32>,
    pub n_lift_nodes: u32,
    /// Routing nodes `>= lift_from` belong to a lift (floors and "inside"
    /// twins); virtual nodes below it are floors of a [`LevelJoin`].
    pub lift_from: u32,
    /// Nodes where ways of different floors meet without a connector, stored flat for in-place mmap.
    pub join_node: Arr<u32>,
    pub join_kind: Arr<u8>,
    pub join_off: Arr<u32>,
    pub join_levels: Arr<Level2>,
    /// Lazily materialised [`LevelJoin`] slice for diagnostics (never populated in the server).
    #[serde(skip)]
    joins_cache: OnceLock<Vec<LevelJoin>>,
    /// Stairs, escalators and ramps whose two end levels are the wrong way
    /// round in the graph (see [`upside_down`]), ascending.
    pub flipped: Arr<u32>,
    /// Junctions with transition costs (turns, crossing a busy road, `crossing=no`).
    pub jun: Junctions,
    /// Number of search states: the routing nodes, then one per arc into a junction.
    pub ns: u32,
    /// Raw opening-hours entries (`oh:…` / `no:…`), read in place from `walkindex.bin`.
    pub hours_str: Strs,
    /// Edges with opening hours, ascending by edge id, with their index into `hours_str`.
    pub eh_edge: Arr<u32>,
    pub eh_idx: Arr<u32>,
    /// Lazily parsed opening hours by index into `hours_str` (only parsed when touched).
    #[serde(skip)]
    parsed_hours: RwLock<FxHashMap<u32, Option<Hours>>>,
}

/// Nodes where it matters how a walk arrives: a turn costs a little route choice, and walking from a way on one
/// side of a busy road to one on the other where no crossing is mapped costs more, or is not allowed
/// (`crossing=no`). A search keeps one label per arc into such a node ("arrived along this arc"), so the costs are
/// exact; elsewhere one label per node as before.
///
/// The slots of junction `j` are the arcs out of its node in their order (`Net::out`); the arc into the node along
/// the same edge has the same slot. The transition cost matrix is symmetric with zero diagonal (`k == i` is 0), so
/// `cost` stores only the strict upper triangle `deg * (deg - 1) / 2` entries per junction starting at `off[j]`, in
/// [`TRANS_UNIT_S`] units ([`TRANS_BLOCKED`]: not allowed); a search against the direction of travel reads it
/// unchanged.
#[derive(Default, serde::Serialize, serde::Deserialize)]
pub(crate) struct Junctions {
    /// Per routing node: its junction, or `NO_NODE` (empty when there is none).
    pub of: Arr<u32>,
    /// First search state of each junction (its slots follow).
    pub base: Arr<u32>,
    pub off: Arr<u32>,
    pub deg: Arr<u8>,
    /// The largest transition cost at the junction, or `TRANS_BLOCKED` if one is blocked (no pruning there).
    pub max: Arr<u8>,
    pub cost: Arr<u8>,
}

/// Precomputed junction row handle hoisted outside the outgoing-arc loop in searches.
#[derive(Clone, Copy)]
pub(crate) struct JunRow {
    off: usize,
    deg: usize,
    k: usize,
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
        match self.of.get(node as usize) {
            Some(&j) if j != NO_NODE => Some(j as usize),
            _ => None,
        }
    }
    /// Upper-triangle index for unordered pair `(k, i)` in a `deg × deg` symmetric matrix with zero diagonal.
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
        Some(JunRow {
            off: self.off[j] as usize,
            deg: self.deg[j] as usize,
            k: (state - self.base[j]) as usize,
        })
    }
    #[inline]
    pub fn units_row(&self, row: JunRow, i: usize) -> u8 {
        match Self::tri_idx(row.deg, row.k, i) {
            Some(idx) => self.cost[row.off + idx],
            None => 0,
        }
    }
    #[inline]
    pub fn units(&self, j: usize, k: usize, i: usize) -> u8 {
        match Self::tri_idx(self.deg[j] as usize, k, i) {
            Some(idx) => self.cost[self.off[j] as usize + idx],
            None => 0,
        }
    }
}

impl Net {
    /// The search states of a routing node: itself, or its junction's slots.
    #[inline]
    pub fn states_of(&self, node: u32) -> std::ops::Range<u32> {
        match self.jun.of(node) {
            Some(j) => self.jun.base[j]..self.jun.base[j] + self.jun.deg[j] as u32,
            None => node..node + 1,
        }
    }
    /// Evaluates whether opening-hours entry `idx` is closed at `t`, lazily parsing and caching the entry.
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

    /// Which of the given opening-hours indices (`ways`, ascending) are closed at `at` (ascending).
    /// Evaluates only `ways`, never scanning the rest of the network.
    pub fn closed_among(&self, ways: &[u32], at: Option<WalkTime>) -> Vec<u32> {
        let Some(t) = at.filter(|_| rules::is_on(rules::HOURS)) else { return Vec::new() };
        ways.iter().copied().filter(|&i| self.hour_closed_at(i, t)).collect()
    }

    /// Index into `hours_str` of an edge's opening hours.
    #[inline]
    pub fn hours_of(&self, e: u32) -> Option<u32> {
        self.eh_edge.binary_search(&e).ok().map(|i| self.eh_idx[i])
    }

    /// Whether the network has any ways with opening hours.
    #[inline]
    pub fn has_hours(&self) -> bool { !self.hours_str.is_empty() }

    /// Materialised [`LevelJoin`] slice (cached lazily; never allocated unless called).
    pub fn level_joins(&self) -> &[LevelJoin] {
        const KINDS: [LevelJoinKind; 3] = [LevelJoinKind::Levels, LevelJoinKind::StreetOverTunnel, LevelJoinKind::StreetUnderBridge];
        self.joins_cache.get_or_init(|| {
            (0..self.join_node.len()).map(|i| LevelJoin {
                node: self.join_node[i],
                kind: KINDS[(self.join_kind[i] as usize).min(2)],
                levels: self.join_levels[self.join_off[i] as usize..self.join_off[i + 1] as usize].to_vec(),
            }).collect()
        })
    }

    /// The edge as the router reads it: end levels and the up-direction
    /// exchanged if the graph has them the wrong way round.
    pub fn edge_view(&self, g: &WalkGraph, e: u32) -> WalkEdge {
        let mut ed = g.edges[e as usize];
        if self.flipped.binary_search(&e).is_ok() {
            std::mem::swap(&mut ed.level_a, &mut ed.level_b);
            let up = ed.flags & (EF_UP_AB | EF_UP_BA);
            ed.flags &= !(EF_UP_AB | EF_UP_BA);
            if up & EF_UP_AB != 0 {
                ed.flags |= EF_UP_BA;
            }
            if up & EF_UP_BA != 0 {
                ed.flags |= EF_UP_AB;
            }
        }
        ed
    }
}

/// Borrowed or build-temporary CSR adjacency of a [`WalkGraph`] so [`Net::build`] works without
/// `WalkGraph::adj` on disk and drops its temporary CSR before allocating the routing arcs.
enum TempAdj<'a> {
    Borrowed { off: &'a [u32], adj: &'a [u32] },
    Owned { off: Vec<u32>, adj: Vec<u32> },
}

impl<'a> TempAdj<'a> {
    fn of(g: &'a WalkGraph) -> Self {
        if g.adj_off.len() == g.nodes.len() + 1 {
            return TempAdj::Borrowed { off: g.adj_off.as_slice(), adj: g.adj.as_slice() };
        }
        let n = g.nodes.len();
        let mut off = vec![0u32; n + 1];
        for ed in g.edges.iter() {
            off[ed.a as usize + 1] += 1;
            off[ed.b as usize + 1] += 1;
        }
        for i in 1..=n {
            off[i] += off[i - 1];
        }
        let mut adj = vec![0u32; off[n] as usize];
        let mut cur = off.clone();
        for (e, ed) in g.edges.iter().enumerate() {
            adj[cur[ed.a as usize] as usize] = e as u32;
            cur[ed.a as usize] += 1;
            adj[cur[ed.b as usize] as usize] = e as u32;
            cur[ed.b as usize] += 1;
        }
        TempAdj::Owned { off, adj }
    }
    #[inline]
    fn incident(&self, n: u32) -> &[u32] {
        let (off, adj) = match self {
            TempAdj::Borrowed { off, adj } => (*off, *adj),
            TempAdj::Owned { off, adj } => (off.as_slice(), adj.as_slice()),
        };
        &adj[off[n as usize] as usize..off[n as usize + 1] as usize]
    }
}

/// Multi-level edges (stairs, escalators, ramps with `level_a != level_b`)
/// that are upside down: at *both* ends the flat ways meeting there are on
/// the level the graph gives to the other end. The importer orients a way
/// tagged `level=-1;0` from `incline` or from its surroundings; where that
/// went wrong, instructions would say "stairs down to level −1" for the
/// stairs up into the hall. Costs do not depend on the direction, so only
/// levels, wording and the up/down step counts are corrected.
fn upside_down(g: &WalkGraph, adj: &TempAdj<'_>) -> Vec<u32> {
    let has = |n: u32, l: Level2| adj.incident(n).iter().any(|&f| {
        let fd = &g.edges[f as usize];
        fd.level_a == fd.level_b && fd.level_a == l && !matches!(fd.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift)
    });
    (0..g.edges.len() as u32)
        .into_par_iter()
        .filter(|&e| {
            let ed = &g.edges[e as usize];
            if ed.kind == EdgeKind::Lift || ed.level_a == ed.level_b || ed.level_a == LEVEL_NONE || ed.level_b == LEVEL_NONE {
                return false;
            }
            has(ed.a, ed.level_b) && !has(ed.a, ed.level_a) && has(ed.b, ed.level_a) && !has(ed.b, ed.level_b)
        })
        .collect()
}

/// Why the ways meeting at a node are taken to be on different floors.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum LevelJoinKind {
    /// Flat ways tagged with different `level`s share the node.
    Levels,
    /// A pedestrian tunnel or indoor way below ground and an untagged
    /// street-level way both run through the node.
    StreetOverTunnel,
    /// A footbridge with a level above ground and an untagged street-level
    /// way both run through the node.
    StreetUnderBridge,
}

/// A node at which the router does not let a walker change floor for free.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct LevelJoin {
    pub node: u32,
    pub kind: LevelJoinKind,
    /// The floors that meet here; `LEVEL_NONE` = untagged street level.
    pub levels: Vec<Level2>,
}

/// One end of an edge at a node, as [`floors_at`] sees it.
#[derive(Clone, Copy)]
struct End {
    level: Level2,
    /// Stays on one floor (not stairs, escalator, lift or a multi-level ramp).
    flat: bool,
    kind: EdgeKind,
    flags: u16,
}

/// Decides whether the edge ends meeting at a node are on one floor.
///
/// OSM joins ways in a node wherever a mapper drew them through the same
/// point; nothing says the ways are at the same height. Two patterns are
/// read as "different floors, connection unknown":
///
/// 1. **Different known levels**: flat ways (not stairs, escalators, lifts or
///    multi-level ramps) with different `level` tags. Nationally 326 nodes,
///    321 of them a whole level or more apart — mostly an underpass or
///    concourse polygon sharing outline nodes with the platform above it.
///    Exception: if all the levelled ways are carriageways (`Road`,
///    `RoadBusy`), vehicles drive through, so it is a slope and stays joined
///    (all five half-level cases nationally are of this kind: car park ramps).
/// 2. **Street over tunnel / under bridge**: a pedestrian way below ground
///    (level < 0, a real tunnel or indoors) continues through the node, and so
///    does an untagged open-air way that is certainly at street level (the
///    group contains a crossing, sidewalk, carriageway or platform). The
///    mirror case is a footbridge with level > 0.
///
/// Deliberately *not* split: a levelled way that simply continues as an
/// untagged one (about 1 900 nodes: bridges and tunnels tagged `level=±1`
/// running into their approach, building exits onto a slope) — these are
/// continuous surfaces or plausible ramps; and tunnels without any level tag
/// crossing a street node (arcades tagged `tunnel=building_passage`, covered
/// passages with a real crossing) — not decidable from the graph.
///
/// On a split, `group[i]` receives the floor index of `ends[i]` and the
/// floors' levels are returned. Ends that fit no floor exactly join the
/// nearest one (untagged counts as ground).
fn floors_at(ends: &[End], group: &mut Vec<u8>) -> Option<(LevelJoinKind, Vec<Level2>)> {
    group.clear();
    let carriageway = |k: EdgeKind| matches!(k, EdgeKind::Road | EdgeKind::RoadBusy);
    let mut known: Vec<Level2> = ends.iter().filter(|e| e.flat && e.level != LEVEL_NONE).map(|e| e.level).collect();
    known.sort_unstable();
    known.dedup();
    if known.is_empty() || known.len() > 250 {
        return None;
    }
    let nearest = |floors: &[Level2], l: Level2| -> u8 {
        let l = lvl0(l) as i32;
        let mut best = (i32::MAX, 0u8);
        for (i, &f) in floors.iter().enumerate() {
            let d = (lvl0(f) as i32 - l).abs();
            if d < best.0 {
                best = (d, i as u8);
            }
        }
        best.1
    };
    if known.len() >= 2 {
        if ends.iter().filter(|e| e.flat && e.level != LEVEL_NONE).all(|e| carriageway(e.kind)) {
            return None;
        }
        group.extend(ends.iter().map(|e| nearest(&known, e.level)));
        return Some((LevelJoinKind::Levels, known));
    }
    let l = known[0];
    if l == 0 {
        return None;
    }
    // Stairs without a level arriving here could belong to either side.
    if ends.iter().any(|e| !e.flat && e.level == LEVEL_NONE) {
        return None;
    }
    let (off_ground, kind) = if l < 0 { (EF_TUNNEL | EF_INDOOR, LevelJoinKind::StreetOverTunnel) } else { (EF_BRIDGE, LevelJoinKind::StreetUnderBridge) };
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
            if carriageway(e.kind) || !buried(e) {
                return None;
            }
            n_lev += 1;
        } else if e.flags & (off_ground | EF_TUNNEL | EF_INDOOR) == 0 {
            n_street += 1;
            street_kind |= matches!(e.kind, EdgeKind::Crossing | EdgeKind::Sidewalk | EdgeKind::Road | EdgeKind::RoadBusy | EdgeKind::Platform);
        }
    }
    if n_lev < 2 || n_street < 2 || !street_kind {
        return None;
    }
    // Floor 0 = the levelled way, floor 1 = the street.
    group.extend(ends.iter().map(|e| {
        if e.level == LEVEL_NONE {
            (e.flags & (off_ground | EF_TUNNEL | EF_INDOOR) == 0) as u8
        } else {
            ((e.level as i32 - l as i32).abs() > (e.level as i32).abs()) as u8
        }
    }));
    Some((kind, vec![l, LEVEL_NONE]))
}


#[inline]
pub(crate) fn lvl0(l: Level2) -> Level2 {
    if l == LEVEL_NONE {
        0
    } else {
        l
    }
}

impl Net {
    pub fn build(g: &WalkGraph) -> Net {
        let n0 = u32::try_from(g.nodes.len()).expect("walk graph node count exceeds u32::MAX");
        assert!(g.nodes.len() < u32::MAX as usize, "walk graph node count reaches NO_NODE sentinel (u32::MAX)");
        assert!(
            g.edges.len() < (u32::MAX / 2) as usize,
            "walk graph has {} edges, exceeding directed-edge u32 limit ({})",
            g.edges.len(),
            u32::MAX / 2
        );
        assert!(
            g.geom.len() <= u32::MAX as usize,
            "walk graph geometry has {} points, exceeding WalkEdge.geom_off u32 limit",
            g.geom.len()
        );
        assert!(
            g.attrs.hours.len() < u32::MAX as usize,
            "walk graph opening-hours table exceeds u32::MAX entries"
        );
        let adj = TempAdj::of(g);
        let flipped = upside_down(g, &adj);
        let is_flipped = |e: u32| flipped.binary_search(&e).is_ok();
        let nflag = |n: u32| g.node_flags.get(n as usize).copied().unwrap_or(0);
        let way = |e: u32| g.edge_way.get(e as usize).copied().unwrap_or(0);

        // ---- lifts: split elevator nodes by level, add an "inside" twin
        let mut special: Vec<u32> = Vec::new();
        for (n, &f) in g.node_flags.iter().enumerate() {
            if f & NF_ELEVATOR != 0 {
                special.push(n as u32);
            }
        }
        let lifts: Vec<(u32, &WalkEdge)> = g.edges.iter().enumerate().filter(|(_, ed)| ed.kind == EdgeKind::Lift).map(|(e, ed)| (e as u32, ed)).collect();
        for &(_, ed) in &lifts {
            special.push(ed.a);
            special.push(ed.b);
        }
        special.sort_unstable();
        special.dedup();
        // Reach of each lift (its edges joined through shared ends): the diagonal of its box, over the 0.995
        // of the A* bound's planar metric. From the first boarding of a lift to the last alighting, a route moves at
        // most that, for at least one LIFT_S, whatever it does in between.
        let at = |n: u32| special.binary_search(&n).unwrap() as u32;
        let mut dsu = Dsu::new(special.len());
        for &(_, ed) in &lifts {
            dsu.union(at(ed.a), at(ed.b));
        }
        // (lat min, lon min, lat max, lon max)
        let mut lift_box = vec![(i32::MAX, i32::MAX, i32::MIN, i32::MIN); special.len()];
        for &(e, ed) in &lifts {
            let b = &mut lift_box[dsu.find(at(ed.a)) as usize];
            for p in g.edge_geom(e) {
                *b = (b.0.min(p.lat), b.1.min(p.lon), b.2.max(p.lat), b.3.max(p.lon));
            }
        }
        let mut lift_reach_m: Vec<f32> = lift_box.into_iter().filter(|b| b.0 <= b.2).map(|b| LatLon { lat: b.0, lon: b.1 }.dist_m(&LatLon { lat: b.2, lon: b.3 }) / 0.995).collect();
        let lift_slack_m = lift_reach_m.iter().fold(0f32, |m, &r| m.max(r));
        // Only a lift that rides further than the slowest bound rate walks in LIFT_S can save anything.
        lift_reach_m.retain(|&r| r * 0.995 / ESCALATOR_MPS > LIFT_S);

        let mut orig: Vec<u32> = Vec::new();
        let mut remap: FxHashMap<u32, [u32; 2]> = FxHashMap::default();
        // (tail, head, class, metres)
        let mut virt: Vec<(u32, u32, u8, f32)> = Vec::new();
        let mut ends: Vec<(u32, usize)> = Vec::new();
        let mut groups: Vec<(Level2, u32)> = Vec::new();

        // ---- ways of different floors joined in one node: one routing node
        // per floor, joined by "unmapped level change" arcs
        let is_special = |n: u32| special.binary_search(&n).is_ok();
        let end_of = |e: u32, end: usize| -> End {
            let ed = &g.edges[e as usize];
            End {
                level: if (end == 0) != is_flipped(e) { ed.level_a } else { ed.level_b },
                flat: ed.level_a == ed.level_b && !matches!(ed.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift),
                kind: ed.kind,
                flags: ed.flags,
            }
        };
        let candidates: Vec<u32> = (0..n0)
            .into_par_iter()
            .filter(|&n| {
                // cheap test: two different levels among the incident edges
                let inc = adj.incident(n);
                let Some(&first) = inc.first() else { return false };
                let l = g.edges[first as usize].level_a;
                inc.iter().any(|&e| g.edges[e as usize].level_a != l || g.edges[e as usize].level_b != l)
            })
            .collect();
        let mut joins: Vec<LevelJoin> = Vec::new();
        let mut floor_of: Vec<u8> = Vec::new();
        let mut end_info: Vec<End> = Vec::new();
        let mut ids: Vec<u32> = Vec::new();
        for &n in &candidates {
            if is_special(n) {
                continue;
            }
            ends.clear();
            for &e in adj.incident(n) {
                let ed = &g.edges[e as usize];
                for (end, node) in [ed.a, ed.b].into_iter().enumerate() {
                    if node == n && !ends.contains(&(e, end)) {
                        ends.push((e, end));
                    }
                }
            }
            end_info.clear();
            end_info.extend(ends.iter().map(|&(e, end)| end_of(e, end)));
            let Some((kind, levels)) = floors_at(&end_info, &mut floor_of) else { continue };
            ids.clear();
            for f in 0..levels.len() {
                // An empty floor cannot happen (every floor has a flat end), but stay safe.
                ids.push(if f == 0 {
                    n
                } else {
                    orig.push(n);
                    n0 + orig.len() as u32 - 1
                });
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
            ends.clear();
            for &e in adj.incident(n) {
                let ed = &g.edges[e as usize];
                for (end, node) in [ed.a, ed.b].into_iter().enumerate() {
                    if node == n && !ends.contains(&(e, end)) {
                        ends.push((e, end));
                    }
                }
            }
            let is_lift = |e: u32| g.edges[e as usize].kind == EdgeKind::Lift;
            let level_at = |e: u32, end: usize| {
                let ed = &g.edges[e as usize];
                if (end == 0) != is_flipped(e) {
                    ed.level_a
                } else {
                    ed.level_b
                }
            };
            let n_lift = ends.iter().filter(|&&(e, _)| is_lift(e)).count();
            let elevator = nflag(n) & NF_ELEVATOR != 0;
            groups.clear();
            let mut twin = NO_NODE;
            let new_node = |orig: &mut Vec<u32>| {
                orig.push(n);
                n0 + orig.len() as u32 - 1
            };
            // Non-lift ways, grouped by floor.
            let mut assigned: Vec<(u32, usize, u32)> = Vec::with_capacity(ends.len());
            for &(e, end) in ends.iter().filter(|&&(e, _)| !is_lift(e)) {
                // A node that already has lift edges is one floor of that lift
                // (the importer's "port"): its ways are not split again.
                let key = if !elevator || n_lift > 0 { 0 } else { lvl0(level_at(e, end)) };
                let found = groups.iter().find(|g| g.0 == key).map(|g| g.1);
                let id = match found {
                    Some(id) => id,
                    None => {
                        let id = if groups.is_empty() { n } else { new_node(&mut orig) };
                        groups.push((key, id));
                        id
                    }
                };
                assigned.push((e, end, id));
            }
            if n_lift > 0 || groups.len() >= 2 {
                twin = new_node(&mut orig);
            }
            for &(e, end) in ends.iter().filter(|&&(e, _)| is_lift(e)) {
                assigned.push((e, end, twin));
            }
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
        let extra = u32::try_from(orig.len()).expect("walk graph split-node count exceeds u32::MAX");
        let n = n0.checked_add(extra).filter(|&v| v < NO_NODE).expect("walk graph total internal nodes exceed u32::MAX - 1");

        // ---- crossings and stair flights split into several edges: the wait /
        // per-flight penalty is shared out by length so it is charged once.
        let mut chain_idx: FxHashMap<u32, u32> = FxHashMap::default();
        let mut chain_edges: Vec<u32> = Vec::new();
        for (e, ed) in g.edges.iter().enumerate() {
            if matches!(ed.kind, EdgeKind::Crossing | EdgeKind::Steps) {
                chain_idx.insert(e as u32, chain_edges.len() as u32);
                chain_edges.push(e as u32);
            }
        }
        let mut dsu = Dsu::new(chain_edges.len());
        for (i, &e) in chain_edges.iter().enumerate() {
            let ed = &g.edges[e as usize];
            let w = way(e);
            if w == 0 {
                continue;
            }
            for node in [ed.a, ed.b] {
                for &f in adj.incident(node) {
                    if f > e && way(f) == w && g.edges[f as usize].kind == ed.kind {
                        if let Some(&j) = chain_idx.get(&f) {
                            dsu.union(i as u32, j);
                        }
                    }
                }
            }
        }
        // Release temporary CSR before allocating the routing arc array.
        drop(adj);
        let mut chain_len = vec![0f32; chain_edges.len()];
        let mut chain_flags = vec![0u16; chain_edges.len()];
        for (i, &e) in chain_edges.iter().enumerate() {
            let r = dsu.find(i as u32) as usize;
            let ed = &g.edges[e as usize];
            chain_len[r] += g.edge_len_m(e);
            let mut f = ed.flags & (EF_SIGNALS | EF_MARKED);
            if ed.kind == EdgeKind::Crossing && (nflag(ed.a) | nflag(ed.b)) & NF_CROSSING_SIGNALS != 0 {
                f |= EF_SIGNALS;
            }
            chain_flags[r] |= f;
        }

        // ---- arcs
        let ends_of = |e: u32, ed: &WalkEdge| -> (u32, u32) {
            if remap.is_empty() {
                return (ed.a, ed.b);
            }
            match remap.get(&e) {
                Some(r) => (r[0], r[1]),
                None => (ed.a, ed.b),
            }
        };
        let mut arc_off = vec![0u32; n as usize + 2];
        // both arcs of every edge: those against a one-way edge for searches against the direction of travel
        for (e, ed) in g.edges.iter().enumerate() {
            let (ia, ib) = ends_of(e as u32, ed);
            arc_off[ia as usize + 2] += 1;
            arc_off[ib as usize + 2] += 1;
        }
        for &(t, _, _, _) in &virt {
            arc_off[t as usize + 2] += 1;
        }
        for i in 2..arc_off.len() {
            arc_off[i] = arc_off[i].checked_add(arc_off[i - 1]).expect("walk routing arc count exceeds u32::MAX");
        }
        let total = arc_off[n as usize + 1] as usize;
        let blank = Arc { head: 0, state: 0, edge_dir: 0, len_m: 0.0, cls: 0, head_block: 0, share: 0 };
        let has_attrs = g.attrs.fits(g);
        let mut arcs = vec![blank; total];
        // Flag arcs whose edge carries non-zero slope penalties so flat edges skip g.slopes at query time.
        let has_slopes = g.slopes.len() == g.edges.len();
        // arc_off[i + 1] is the fill cursor of node i; after filling it is the
        // end of node i = start of node i + 1.
        for (e, ed) in g.edges.iter().enumerate() {
            let e = e as u32;
            let (ia, ib) = ends_of(e, ed);
            let mut flags = ed.flags;
            let mut share = 65535u16;
            if let Some(&ci) = chain_idx.get(&e) {
                let r = dsu.find(ci) as usize;
                flags |= chain_flags[r];
                let em = g.edge_len_m(e);
                if chain_len[r] > em + 0.05 {
                    share = ((em / chain_len[r]) * 65535.0).round().clamp(1.0, 65535.0) as u16;
                }
            }
            let mut base = ed.kind as u8;
            let mut grp = 0u8;
            if has_attrs {
                let ea = g.attrs.edge(e);
                if ea & EA_SIDEWALK_SEPARATE != 0 && matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) && flags & EF_HAS_SIDEWALK == 0 {
                    grp |= ARC_G_SEPARATE;
                }
                if ea & EA_CAR_ONLY != 0 {
                    grp |= ARC_G_CAR;
                }
                if ea & EA_FAVOURED != 0 {
                    grp |= ARC_G_FAVOURED;
                }
                if ea & EA_HOURS != 0 {
                    grp |= ARC_HOURS;
                }
            }
            if has_slopes && g.slopes.get(e as usize).has_penalty() {
                grp |= ARC_SLOPED;
            }
            if flags & EF_WHEELCHAIR_NO != 0 {
                base |= C_WC_BLOCK;
            }
            if flags & EF_ROUGH != 0 {
                base |= C_ROUGH;
            }
            match ed.kind {
                EdgeKind::Steps => {
                    if flags & EF_RAMP != 0 {
                        base |= C_X;
                    }
                }
                EdgeKind::Crossing => {
                    if flags & EF_SIGNALS != 0 {
                        base |= C_X;
                    } else if flags & EF_MARKED != 0 {
                        base |= C_Y;
                    }
                }
                EdgeKind::Road | EdgeKind::RoadBusy
                    if flags & EF_HAS_SIDEWALK != 0 => {
                        base |= C_X;
                    }
                _ => {}
            }
            // Never shorter than the beeline between its ends: `len_dm` is
            // rounded to decimetres, and A* needs cost >= distance covered.
            let len_m = g.edge_len_m(e).max(g.nodes[ed.a as usize].dist_m(&g.nodes[ed.b as usize]));
            let (ab, ba) = (ed.flags & EF_ONEWAY_BA == 0, ed.flags & EF_ONEWAY_AB == 0);
            let dir_bits = |fwd: bool, back: bool| if fwd { 0 } else { ARC_NO_FWD } | if back { 0 } else { ARC_NO_BACK };
            {
                let head_block = if nflag(ed.b) & NF_NO_WHEELCHAIR != 0 { ARC_BARRIER } else { 0 } | dir_bits(ab, ba) | grp;
                let slot = &mut arc_off[ia as usize + 1];
                arcs[*slot as usize] = Arc { head: ib, state: ib, edge_dir: e << 1, len_m, cls: base, head_block, share };
                *slot += 1;
            }
            {
                let head_block = if nflag(ed.a) & NF_NO_WHEELCHAIR != 0 { ARC_BARRIER } else { 0 } | dir_bits(ba, ab) | grp;
                let slot = &mut arc_off[ib as usize + 1];
                arcs[*slot as usize] = Arc { head: ia, state: ia, edge_dir: e << 1 | 1, len_m, cls: base, head_block, share };
                *slot += 1;
            }
        }
        for &(t, h, cls, len_m) in &virt {
            let slot = &mut arc_off[t as usize + 1];
            arcs[*slot as usize] = Arc { head: h, state: h, edge_dir: NO_EDGE << 1, len_m, cls, head_block: 0, share: 65535 };
            *slot += 1;
        }
        arc_off.truncate(n as usize + 1);
        debug_assert_eq!(arc_off[n as usize] as usize, total);

        let mut remap_pairs: Vec<(u32, [u32; 2])> = remap.into_iter().collect();
        remap_pairs.sort_unstable_by_key(|x| x.0);
        let (remap_edge, remap_ends): (Vec<_>, Vec<_>) = remap_pairs.into_iter().unzip();

        let (mut join_node, mut join_kind, mut join_off, mut join_levels) = (Vec::with_capacity(joins.len()), Vec::with_capacity(joins.len()), Vec::with_capacity(joins.len() + 1), Vec::new());
        join_off.push(0u32);
        for j in joins {
            join_node.push(j.node);
            join_kind.push(match j.kind { LevelJoinKind::Levels => 0, LevelJoinKind::StreetOverTunnel => 1, LevelJoinKind::StreetUnderBridge => 2 });
            join_levels.extend_from_slice(&j.levels);
            join_off.push(u32::try_from(join_levels.len()).expect("join_levels exceeds u32::MAX"));
        }

        let (hours_str, eh_edge, eh_idx) = if has_attrs {
            let (ee, ei): (Vec<_>, Vec<_>) = g.attrs.edge_hours.iter().map(|&[e, i]| (e, i)).unzip();
            (g.attrs.hours.clone(), ee, ei)
        } else { (Strs::new(), Vec::new(), Vec::new()) };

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
        net.build_junctions(g);
        net.adopt();
        net
    }

    /// Assigns a fresh process-unique id to this network (O(1), zero heap work).
    pub fn adopt(&mut self) {
        static NEXT_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        self.id = NEXT_ID.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    }

    /// The direction (degrees clockwise from north) in which arc `x` leaves its tail: towards the point of its
    /// edge 4 m along it (or its far end).
    fn bearing_out(&self, g: &WalkGraph, x: usize) -> f32 {
        let a = &self.arcs[x];
        let pts = g.edge_geom(a.edge());
        if pts.len() < 2 {
            return 0.0;
        }
        let at = |i: usize| if a.rev() { pts[pts.len() - 1 - i] } else { pts[i] };
        let p0 = at(0);
        let mut q = at(1);
        let mut d = p0.dist_m(&q);
        let mut i = 1;
        while d < 4.0 && i + 1 < pts.len() {
            let r = at(i + 1);
            d += q.dist_m(&r);
            q = r;
            i += 1;
        }
        let (dx, dy) = LocalFrame::new(p0).xy(q);
        ((dx.atan2(dy).to_degrees() + 360.0) % 360.0) as f32
    }

    /// The transition costs at a routing node, slot by slot: `None` when every one is free (not a junction).
    fn node_transitions(&self, g: &WalkGraph, u: u32, on: u32) -> Option<Vec<u8>> {
        let cost = self.node_matrix(g, u, on)?;
        cost.iter().any(|&c| c > 0).then_some(cost)
    }

    /// Passing graph node `u` from edge `e_in` to edge `e_out`: (route-choice seconds of the turn, of crossing busy
    /// roads where no crossing is mapped, not allowed), whatever the junctions of this network keep. For tools.
    pub fn transition(&self, g: &WalkGraph, u: u32, e_in: u32, e_out: u32) -> (f32, f32, bool) {
        if u >= self.n0 || u >= self.n {
            return (0.0, 0.0, false);
        }
        let r = self.out(u);
        let slot = |e: u32| self.arcs[r.clone()].iter().position(|a| a.edge() == e);
        let (Some(k), Some(i)) = (slot(e_in), slot(e_out)) else { return (0.0, 0.0, false) };
        let deg = r.len();
        let part = |on: u32| {
            Junctions::tri_idx(deg, k, i).map_or(0, |idx| self.node_matrix(g, u, on).map_or(0, |m| m[idx]))
        };
        let (t, c) = (part(rules::TURNS), part(rules::CROSS));
        let blocked = c == TRANS_BLOCKED;
        (t as f32 * TRANS_UNIT_S, if blocked { 0.0 } else { c as f32 * TRANS_UNIT_S }, blocked)
    }

    /// The transition costs at a routing node for the rules `on`, slot by slot (all of them, free or not); `None`
    /// where there are none to have (fewer than three ways, a lift, a floor of a level join).
    fn node_matrix(&self, g: &WalkGraph, u: u32, on: u32) -> Option<Vec<u8>> {
        if u >= self.n0 {
            return None;
        }
        let r = self.out(u);
        let deg = r.len();
        if !(3..=64).contains(&deg) {
            return None;
        }
        let arcs = &self.arcs[r.clone()];
        if arcs.iter().any(|a| a.edge() == NO_EDGE) {
            return None;
        }
        let attrs = &g.attrs;
        let has_attrs = attrs.fits(g);
        let nflag = g.node_flags.get(u as usize).copied().unwrap_or(0);
        let crossing_no = has_attrs && attrs.node(u) & NA_CROSSING_NO != 0;
        let mapped = nflag & (NF_CROSSING | NF_CROSSING_SIGNALS) != 0;
        let brg: Vec<f32> = r.clone().map(|x| self.bearing_out(g, x)).collect();
        let kind: Vec<EdgeKind> = arcs.iter().map(|a| g.edges[a.edge() as usize].kind).collect();
        let area: Vec<bool> = arcs.iter().map(|a| g.edges[a.edge() as usize].flags & EF_AREA != 0).collect();
        let road = |i: usize| matches!(kind[i], EdgeKind::Road | EdgeKind::RoadBusy);
        // a carriageway walked as a last resort (its sidewalks are drawn apart): its walker is on the road
        let apart = |i: usize| road(i) && has_attrs && attrs.edge(arcs[i].edge()) & EA_SIDEWALK_SEPARATE != 0;
        // a carriageway's size: from the attributes; without them a busy road counts as secondary
        let size: Vec<u8> = (0..deg)
            .map(|i| {
                if !road(i) {
                    RC_NONE
                } else if has_attrs {
                    attrs.road(arcs[i].edge())
                } else if kind[i] == EdgeKind::RoadBusy {
                    RC_SECONDARY
                } else {
                    RC_MINOR
                }
            })
            .collect();
        let crossing_way = |i: usize| kind[i] == EdgeKind::Crossing;
        let mut cost = vec![0u8; deg * (deg - 1) / 2];
        let mut pos = 0usize;
        for k in 0..deg {
            for i in k + 1..deg {
                let mut units: u32 = 0;
                // clockwise angle from the way arrived along (pointing back along it) to the way out
                let diff = (brg[i] - brg[k]).rem_euclid(360.0);
                let between = diff.min(360.0 - diff); // 0: back the same way, 180: straight on
                let dev = 180.0 - between;
                if on & rules::TURNS != 0 && !area[k] && !area[i] && kind[k] != EdgeKind::Platform && kind[i] != EdgeKind::Platform {
                    if dev > 145.0 {
                        units += TURN_BACK_UNITS as u32;
                    } else if dev > 35.0 {
                        units += TURN_UNITS as u32;
                    }
                }
                // the carriageways between the way arrived along and the way out, on each side; the walker crosses
                // those of the cheaper side
                if on & rules::CROSS != 0 {
                    let sweep = |cw: bool| -> (u32, bool) {
                        let (mut c, mut any_road) = (0u32, false);
                        for j in 0..deg {
                            if j == k || j == i || !road(j) {
                                continue;
                            }
                            let a = (brg[j] - brg[k]).rem_euclid(360.0);
                            if (cw && a > 0.0 && a < diff) || (!cw && a > diff) {
                                any_road = true;
                                c += cross_units(size[j]) as u32;
                            }
                        }
                        (c, any_road)
                    };
                    let ((c_cw, r_cw), (c_ccw, r_ccw)) = (sweep(true), sweep(false));
                    // `crossing=no` first: a crossing way drawn through such a node does not make it one
                    if crossing_no && !road(k) && !road(i) && r_cw && r_ccw {
                        cost[pos] = TRANS_BLOCKED;
                        pos += 1;
                        continue;
                    }
                    // a walker on a footway or sidewalk (or on a carriageway whose sidewalks are drawn apart), not on a
                    // mapped crossing; along carriageways through a junction the walker is on the road's line already
                    if !mapped && !crossing_way(k) && !crossing_way(i) && (!road(k) || !road(i) || apart(k) || apart(i)) {
                        units += c_cw.min(c_ccw);
                    }
                }
                cost[pos] = units.min(TRANS_BLOCKED as u32 - 1) as u8;
                pos += 1;
            }
        }
        Some(cost)
    }

    /// Finds the junctions and numbers their states (see [`Junctions`]).
    fn build_junctions(&mut self, g: &WalkGraph) {
        let on = rules::on();
        if on & (rules::TURNS | rules::CROSS) == 0 {
            return;
        }
        let found: Vec<(u32, Vec<u8>)> = (0..self.n0.min(self.n)).into_par_iter().filter_map(|u| self.node_transitions(g, u, on).map(|c| (u, c))).collect();
        if found.is_empty() {
            return;
        }
        assert!(found.len() < NO_NODE as usize, "walk junction count exceeds u32::MAX - 1");
        let mut jun = Junctions { of: (vec![NO_NODE; self.n as usize]).into(), ..Default::default() };
        let mut next = self.n;
        for (j, (u, c)) in found.into_iter().enumerate() {
            let deg = self.out(u).len();
            let deg8 = u8::try_from(deg).expect("walk junction degree exceeds u8::MAX");
            jun.of[u as usize] = j as u32;
            jun.base.push(next);
            jun.off.push(u32::try_from(jun.cost.len()).expect("walk junction transition cost table exceeds u32::MAX"));
            jun.deg.push(deg8);
            jun.max.push(if c.contains(&TRANS_BLOCKED) { TRANS_BLOCKED } else { c.iter().copied().max().unwrap_or(0) });
            jun.cost.extend(c);
            next = next.checked_add(deg8 as u32).filter(|&v| v < NO_NODE).expect("walk routing state count exceeds u32::MAX - 1");
        }
        // the state each arc leads to: at a junction, the slot of the arc back along its edge
        let states: Vec<u32> = (0..self.arcs.len())
            .into_par_iter()
            .map(|x| {
                let a = &self.arcs[x];
                let Some(j) = jun.of(a.head) else { return a.state };
                if a.edge() == NO_EDGE {
                    return a.state;
                }
                let back = a.edge_dir ^ 1;
                match self.arcs[self.out(a.head)].iter().position(|b| b.edge_dir == back) {
                    Some(k) => jun.base[j] + k as u32,
                    None => a.state,
                }
            })
            .collect();
        for (a, s) in self.arcs.iter_mut().zip(states) {
            a.state = s;
        }
        self.ns = next;
        self.jun = jun;
    }

    #[inline]
    pub fn out(&self, node: u32) -> std::ops::Range<usize> {
        self.arc_off[node as usize] as usize..self.arc_off[node as usize + 1] as usize
    }

    /// Calls `f` for every graph edge incident to graph node `node`, including edges remapped onto virtual
    /// floor/lift copies of `node`, without touching `WalkGraph::adj`. Stops early if `f` returns `true`.
    pub fn visit_incident_edges(&self, node: u32, mut f: impl FnMut(u32) -> bool) -> bool {
        if node >= self.n {
            return false;
        }
        let mut has_virt = false;
        for a in &self.arcs[self.out(node)] {
            let e = a.edge();
            if e == NO_EDGE {
                has_virt = true;
            } else if f(e) {
                return true;
            }
        }
        if !has_virt {
            return false;
        }
        // Visit virtual copies of `node` reachable via virtual arcs (level joins and lift twins).
        let mut seen = [node; 16];
        let mut n_seen = 1usize;
        let mut qi = 0usize;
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

    /// Graph node behind a routing node.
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
        let (ia, ib) = self.remap_edge.binary_search(&e).map(|i| (self.remap_ends[i][0], self.remap_ends[i][1])).unwrap_or((ed.a, ed.b));
        let find = |tail: u32, key: u32| -> u32 {
            let r = self.out(tail);
            let base = r.start;
            self.arcs[r].iter().position(|a| a.edge_dir == key).map(|i| (base + i) as u32).unwrap_or(NO_NODE)
        };
        EdgeArcs { ia, ib, fwd: find(ia, e << 1), back: find(ib, e << 1 | 1) }
    }

    /// Connected pieces of the network as `p` can walk it: one id per graph
    /// edge, `u32::MAX` for an edge the profile cannot use. An edge joins its
    /// two ends only if it can be walked in both directions (or is one-way
    /// by nature), so a barrier node separates what lies on either side.
    pub fn components(&self, g: &WalkGraph, p: &WalkProfile) -> Vec<u32> {
        let mut table = CostTable::new();
        table.fill(p);
        let (ne, mut dsu) = (g.edges.len(), Dsu::new(self.n as usize));
        // Single linear pass over all routing arcs instead of O(deg) lookups per edge.
        // Bit 0: fwd through, bit 1: back through, bit 2: class usable.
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
                if !a.rev() {
                    e_ia[eu] = u;
                    if table.through(a) {
                        eflags[eu] |= 1;
                    }
                } else {
                    e_ib[eu] = u;
                    if table.through(a) {
                        eflags[eu] |= 2;
                    }
                }
                if table.usable[a.cls as usize] {
                    eflags[eu] |= 4;
                }
            }
        }
        for (e, ed) in g.edges.iter().enumerate() {
            let (f, b) = (eflags[e] & 1 != 0, eflags[e] & 2 != 0);
            let oneway = ed.flags & (EF_ONEWAY_AB | EF_ONEWAY_BA) != 0;
            if (f && b) || (oneway && (f || b)) {
                dsu.union(e_ia[e], e_ib[e]);
            }
        }
        let check_barrier = table.head_mask & ARC_BARRIER != 0;
        let open = |n: u32| !check_barrier || g.node_flags.get(self.orig_node(n) as usize).copied().unwrap_or(0) & NF_NO_WHEELCHAIR == 0;
        // Reuse `e_ia` in place to hold each edge's component id (avoids a second `ne * 4` byte allocation).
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

    /// Per edge: is it on a crumb of the step-free network — a piece with
    /// less than [`crate::SNAP_MIN_PIECE_M`] of ways which a walker without
    /// restrictions could leave (so stairs or a barrier are what cuts it off)?
    pub fn step_free_crumbs(&self, g: &WalkGraph) -> Vec<bool> {
        let comp = self.components(g, &WalkProfile::step_free(DEFAULT_SPEED_MPS));
        // Plain connectivity of the graph, whatever the edges are.
        let mut all = Dsu::new(g.nodes.len());
        for ed in &g.edges {
            all.union(ed.a, ed.b);
        }
        let mut len: FxHashMap<u32, f32> = FxHashMap::default();
        let mut len_all: FxHashMap<u32, f32> = FxHashMap::default();
        for (e, ed) in g.edges.iter().enumerate() {
            let em = g.edge_len_m(e as u32);
            if comp[e] != u32::MAX {
                *len.entry(comp[e]).or_default() += em;
            }
            *len_all.entry(all.find(ed.a)).or_default() += em;
        }
        (0..g.edges.len())
            .map(|e| {
                let c = comp[e];
                c != u32::MAX && len[&c] < crate::SNAP_MIN_PIECE_M && len_all[&all.find(g.edges[e].a)] > len[&c] + 0.5
            })
            .collect()
    }

    /// Per edge: is it on an island of the network — a piece that a walker without restrictions cannot leave, with
    /// less than [`crate::ISLAND_M`] of ways (`anchors` `None`), or with none of the edges `anchors` lists?
    pub fn islands(&self, g: &WalkGraph, anchors: Option<&[u32]>) -> Vec<bool> {
        let comp = self.components(g, &WalkProfile::normal(DEFAULT_SPEED_MPS));
        let mut keep: FxHashMap<u32, f32> = FxHashMap::default();
        match anchors {
            None => {
                for e in 0..g.edges.len() {
                    if comp[e] != u32::MAX {
                        *keep.entry(comp[e]).or_default() += g.edge_len_m(e as u32);
                    }
                }
                keep.retain(|_, m| *m >= crate::ISLAND_M);
            }
            Some(a) => keep.extend(a.iter().filter_map(|&e| comp.get(e as usize)).filter(|&&c| c != u32::MAX).map(|&c| (c, 0.0))),
        }
        comp.iter().map(|&c| c != u32::MAX && !keep.contains_key(&c)).collect()
    }

    pub fn heap_bytes(&self) -> usize {
        self.arcs.len() * std::mem::size_of::<Arc>()
            + self.arc_off.len() * 4
            + self.orig.len() * 4
            + self.remap_edge.len() * 12
            + self.lift_reach_m.len() * 4
            + self.jun.of.len() * 4
            + self.jun.base.len() * 10
            + self.jun.cost.len()
            + self.eh_edge.len() * 8
    }
}
