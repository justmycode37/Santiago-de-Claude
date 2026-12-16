//! Buildings and their doors: built tile by tile ([`build_tiled`] / [`build_tiled_from`] → [`DoorIndex`])
//! and looked up at query time; how a walk uses them is in [`crate::ends`].
//!
//! - **Buildings.** Every building of OpenStreetMap, with its courtyards (a
//!   point in a courtyard is not in the building), whether it has a door or not:
//!   a straight line into any of them is known to cross a wall.
//! - **Doors.** A building's mapped entrances. A building with none gets a
//!   door at each address of the official building address register that
//!   belongs to it: the address point is in it, or its outline is the nearest
//!   within 8 m. The point is put on the nearest stretch of outline (within
//!   12 m) that faces the open — 1 m out from that wall is neither this
//!   building nor another one — and has a way out that does not run through
//!   a building (of the nearest four such stretches; else on the nearest).
//!   Two addresses within 2 m are one door ("Bahnhofstrasse 12, 12a").
//! - **Ways out.** A door is joined to the network by straight lines of up to
//!   80 m to walkable edges (no stairs, escalators, lifts, underpasses), never
//!   across a railway track on the ground (one in a tunnel or on a bridge does
//!   not count). Each line is tested by [`through_building`]: one that runs
//!   through a building (a back door joined through its own house to the street
//!   in front) is kept but marked, and counts four times its length plus 200 m
//!   (as an emergency exit); a line onto a main road walked on the carriageway
//!   counts four times ([`line_weight_m`]). The three cheapest, each onto
//!   another way, are kept, so a walker who may not use the first (a step-free
//!   one on a `wheelchair=no` path) has others.

use crate::register::Address;
use anyhow::{Context, Result};
use kante_core::geo::grid::{cell_of, pack_cell_key, TiledGrid};
use kante_core::geo::{conformal, planar, BBox, CellGrid, LatLon, LocalFrame};
use kante_core::walk::*;
use kante_osm::buildings::{BuildingTiles, TileRecord, TileSpec};
use kante_osm::pbf::{door_kind_from_u8, TempFile};
use kante_walk::{SnapGrid, SnapOptions, WalkRouter};
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::cmp::Reverse;
use std::collections::{BTreeMap, BinaryHeap};
use std::fs::File;
use std::io::{BufReader, BufWriter, Read, Write};

const CELL: f64 = 50.0;
const ATTACH_MAX_M: f32 = 80.0;
const MAX_ATTACH: usize = 3;
/// How much more a metre through a building, or onto a main road's carriageway, counts in route choice.
pub const DETOUR_FACTOR: f32 = 4.0;
/// What a line through a building costs on top, in metres of route choice: as much as an emergency exit, so it is
/// taken only when no door has a real way out.
pub const WALL_M: f32 = 200.0;

/// What a straight line `dist_m` long onto the network counts in route choice: four times onto a main road walked
/// on the carriageway, four times plus [`WALL_M`] through a building.
pub fn line_weight_m(dist_m: f32, busy_road: bool, wall: bool) -> f32 {
    let f = if busy_road { DETOUR_FACTOR } else { 1.0 } * if wall { DETOUR_FACTOR } else { 1.0 };
    dist_m * f + if wall { WALL_M } else { 0.0 }
}

/// [`line_weight_m`] of a line that may walk over a carriageway to reach its way ([`crosses_carriageway`]): over a
/// busy one twice, over another 1.5 times (less than one that ends on a main road's carriageway, four times).
pub fn line_weight_crossing_m(dist_m: f32, busy_road: bool, wall: bool, crosses: Option<bool>) -> f32 {
    let w = line_weight_m(dist_m, busy_road, wall);
    match crosses {
        Some(true) if !busy_road => w * 2.0,
        Some(false) if !busy_road => w * 1.5,
        _ => w,
    }
}

/// Does the straight line from `p` to `q` (on edge `target`) walk over a carriageway on the ground other than the
/// road it joins, more than half a metre from its ends? `Some(true)`: a busy one (tertiary and up, a `RoadBusy`, or
/// one whose sidewalks are drawn apart), `Some(false)`: another. `None` too when the rule is off
/// (`KANTE_WALK_RULES_OFF=lines`).
pub fn crosses_carriageway(router: &WalkRouter, p: LatLon, q: LatLon, target: u32) -> Option<bool> {
    crosses_carriageway_on(router.graph(), router.snap_grid(), p, q, target)
}

fn crosses_carriageway_on(g: &WalkGraph, grid: &SnapGrid, p: LatLon, q: LatLon, target: u32) -> Option<bool> {
    if !kante_walk::rules::is_on(kante_walk::rules::LINES) {
        return None;
    }
    let len = p.dist_m(&q);
    if len < 1.0 {
        return None;
    }
    let mut bb = kante_core::geo::BBox::empty();
    bb.extend(&p);
    bb.extend(&q);
    let frame = LocalFrame::new(p);
    let (pp, qq) = (frame.xy32(p), frame.xy32(q));
    let way = g.edge_way.get(target as usize).copied().unwrap_or(0);
    let attrs = g.attrs.fits(g).then_some(&g.attrs);
    let mut found: Option<bool> = None;
    for e in grid.edges_in(g, &bb) {
        let ed = &g.edges[e as usize];
        if e == target || !matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) || ed.flags & (EF_TUNNEL | EF_BRIDGE | EF_INDOOR) != 0 {
            continue;
        }
        if !matches!(ed.level_a, LEVEL_NONE | 0) || (way != 0 && g.edge_way[e as usize] == way) {
            continue;
        }
        let pts = g.edge_geom(e);
        let crossed = pts.windows(2).any(|w| planar::hit(pp, qq, frame.xy32(w[0]), frame.xy32(w[1])).is_some_and(|t| t * len > 0.5 && t * len < len - 0.5));
        if crossed {
            let busy = ed.kind == EdgeKind::RoadBusy || attrs.is_some_and(|a| a.road(e) >= RC_TERTIARY || a.edge(e) & EA_SIDEWALK_SEPARATE != 0);
            found = Some(found.unwrap_or(false) || busy);
        }
    }
    found
}

/// The street of an address ("Bahnhofstrasse 12, 12a" → "Bahnhofstrasse") and its numbers (["12", "12a"]); an
/// address without a number ("Rue du Rhône") is all street.
pub fn addr_parts(addr: &str) -> (&str, Vec<&str>) {
    let mut parts = addr.split(", ");
    let first = parts.next().unwrap_or("");
    let (street, nb) = match first.rsplit_once(' ') {
        Some((s, n)) if n.chars().any(|c| c.is_ascii_digit()) => (s, n),
        _ => (first, ""),
    };
    let mut nbs = vec![nb];
    nbs.extend(parts);
    (street, nbs.into_iter().filter(|s| !s.is_empty()).collect())
}

/// Does a door's address ("Bahnhofstrasse 12, 12a") hold this address ("Bahnhofstrasse 12a")?
pub fn addr_holds(door_addr: &str, addr: &str) -> bool {
    let (s, nbs) = addr_parts(door_addr);
    let (s2, nb2) = addr_parts(addr);
    !s.is_empty() && same_street(s, s2) && nb2.len() == 1 && nbs.iter().any(|n| n.eq_ignore_ascii_case(nb2[0]))
}

/// Two street names alike once case and accents are left out.
fn same_street(a: &str, b: &str) -> bool {
    kante_core::text::normalize(a) == kante_core::text::normalize(b)
}

/// Whether the nearest named street a door looks onto (a named carriageway or pedestrian street on the ground within
/// 30 m, the line to it through no building) is its address's street.
fn faces(g: &WalkGraph, grid: &SnapGrid, plan: &Plan<'_>, pos: LatLon, addr: &str, scratch: &mut Vec<u32>, rs: &mut RingScratch) -> u8 {
    let (street, _) = addr_parts(addr);
    if street.is_empty() {
        return DOOR_FACES_UNKNOWN;
    }
    let roads = (1u32 << EdgeKind::Road as u8) | (1 << EdgeKind::RoadBusy as u8) | (1 << EdgeKind::Pedestrian as u8);
    let opts = SnapOptions { max_dist_m: 30.0, level: Some(0), profile: None, exclude_kinds: !roads };
    for s in grid.snap_candidates(g, pos, &opts, 8) {
        let ed = &g.edges[s.edge as usize];
        let name = g.edge_name(s.edge);
        let off_ground = ed.flags & (EF_BRIDGE | EF_INDOOR) != 0 || (ed.flags & EF_TUNNEL != 0 && ed.flags & EF_COVERED == 0);
        if name.is_empty() || off_ground || plan.through(pos, s.pos, 0.0, scratch, rs) {
            continue;
        }
        return if same_street(name, street) { DOOR_FACES_OWN } else { DOOR_FACES_OTHER };
    }
    DOOR_FACES_UNKNOWN
}

/// Items with a conformal-plane box, by 50 conformal-unit cell.
struct BoxGrid(CellGrid<u32>);

impl Default for BoxGrid {
    fn default() -> Self {
        BoxGrid(CellGrid::new(CELL))
    }
}

impl BoxGrid {
    fn insert(&mut self, i: u32, x0: f64, y0: f64, x1: f64, y1: f64) {
        if self.0.box_cell_count(x0, y0, x1, y1) > 2500 {
            return; // a polygon kilometres across: not a building
        }
        self.0.insert_box(x0, y0, x1, y1, i);
    }
    fn for_box(&self, x0: f64, y0: f64, x1: f64, y1: f64, out: &mut Vec<u32>) {
        out.clear();
        self.0.for_box(x0, y0, x1, y1, |i| out.push(i));
        out.sort_unstable();
        out.dedup();
    }
    fn around(&self, x: f64, y: f64, r: f64, out: &mut Vec<u32>) {
        self.for_box(x - r, y - r, x + r, y + r, out);
    }
}

pub(crate) type P = (f32, f32);

/// Reusable per-call scratch for decoding packed building rings and running [`through_one_building`]
/// without per-building heap allocations.
#[derive(Default)]
struct RingScratch {
    rings: Vec<Vec<P>>,
    ts: Vec<f32>,
    samples: Vec<f32>,
    pieces: Vec<(bool, bool)>,
}

impl RingScratch {
    /// Decodes packed rings `(origin, packed)` into `frame`, returning `(n_rings, outer_aabb)`.
    fn decode(&mut self, origin: LatLon, packed: &[[i16; 2]], frame: &LocalFrame) -> (usize, [f32; 4]) {
        let mut n = 0usize;
        let (mut x0, mut y0, mut x1, mut y1) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
        for ring in packed.split(|d| *d == RING_BREAK) {
            if n == self.rings.len() {
                self.rings.push(Vec::with_capacity(ring.len()));
            }
            let buf = &mut self.rings[n];
            buf.clear();
            for d in ring {
                let p = frame.xy32(LatLon { lat: origin.lat + d[0] as i32 * 10, lon: origin.lon + d[1] as i32 * 10 });
                if n == 0 {
                    x0 = x0.min(p.0);
                    y0 = y0.min(p.1);
                    x1 = x1.max(p.0);
                    y1 = y1.max(p.1);
                }
                buf.push(p);
            }
            n += 1;
        }
        (n, [x0, y0, x1, y1])
    }
}

/// Core single-building test for [`through_building`], reusing scratch vectors and rejecting disjoint AABBs upfront.
fn through_one_building(p: P, q: P, len: f32, limit: f32, rings: &[Vec<P>], aabb: Option<[f32; 4]>, ts: &mut Vec<f32>, samples: &mut Vec<f32>, pieces: &mut Vec<(bool, bool)>) -> bool {
    if let Some([bx0, by0, bx1, by1]) = aabb {
        let (sx0, sy0) = (p.0.min(q.0) - 0.35, p.1.min(q.1) - 0.35);
        let (sx1, sy1) = (p.0.max(q.0) + 0.35, p.1.max(q.1) + 0.35);
        if bx1 < sx0 || bx0 > sx1 || by1 < sy0 || by0 > sy1 {
            return false;
        }
    }
    ts.clear();
    ts.push(0.0);
    ts.push(1.0);
    for r in rings {
        for i in 0..r.len() {
            if let Some(t) = planar::hit(p, q, r[i], r[(i + 1) % r.len()]) {
                ts.push(t.clamp(0.0, 1.0));
            }
        }
    }
    ts.sort_by(f32::total_cmp);
    let (pin, qin) = (planar::in_rings(p, rings), planar::in_rings(q, rings));
    let (pon, qon) = (planar::rings_dist(p, rings) < 0.3, planar::rings_dist(q, rings) < 0.3);
    // the pieces between the outline's crossings: (inside the building, clearly outside it), judged at points
    // every 25 cm along each (its deepest point counts: a line that skims along a wall a little inside it, or
    // leaves the building from a point inside, is inside), leaving out the half metre next to an end on the
    // outline (a door a few centimetres off it)
    pieces.clear();
    for w in ts.windows(2) {
        let (a, b) = (w[0], w[1].min(limit));
        if (b - a) * len < 0.05 {
            continue;
        }
        let m = (a + b) / 2.0;
        let mid = (p.0 + (q.0 - p.0) * m, p.1 + (q.1 - p.1) * m);
        let inn = planar::in_rings(mid, rings);
        // the middle more than 20 cm from the outline (and not next to a door): that decides it
        let near_door = (pon && m * len < 0.5) || (qon && (1.0 - m) * len < 0.5);
        if !near_door && planar::rings_dist(mid, rings) > 0.2 {
            pieces.push((inn, !inn));
            continue;
        }
        // else points every 25 cm, every 5 cm within 60 cm of an end on the outline (a door)
        samples.clear();
        let steps = (((b - a) * len) / 0.25).ceil().max(1.0) as usize;
        samples.extend((0..=steps).map(|k| a + (b - a) * k as f32 / steps as f32));
        for end in [(0.0f32, pon), (1.0, qon)].into_iter().filter(|e| e.1).map(|e| e.0) {
            for k in 0..=12 {
                let t = if end == 0.0 { k as f32 * 0.05 / len } else { 1.0 - k as f32 * 0.05 / len };
                if t >= a && t <= b {
                    samples.push(t);
                }
            }
        }
        let mut deep = 0f32;
        for &t in samples.iter() {
            let x = (p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t);
            if planar::in_rings(x, rings) != inn {
                continue;
            }
            let d = planar::rings_dist(x, rings);
            // next to an end on the outline (a door a few centimetres off it), only as deep as that end may be
            if d <= 0.25 && ((pon && t * len < 0.5) || (qon && (1.0 - t) * len < 0.5)) {
                continue;
            }
            deep = deep.max(d);
        }
        pieces.push((inn && deep > 0.2, !inn && deep > 0.2));
    }
    // a line that stays in the building (both ends in it or on its outline, not both on it, and never out of
    // it): not through it. Out of it and back in (across the open side of a U, a courtyard) it is.
    if (pin || pon) && (qin || qon) && !(pon && qon) && !pieces.iter().any(|x| x.1) {
        return false;
    }
    pieces.iter().any(|x| x.0)
}

/// Does the straight line p → q run through the inside of one of these buildings (rings: outline, courtyards)?
/// The line is cut where it meets each outline; a piece inside the building that somewhere (at points every 25 cm)
/// is more than 0.2 m from its outline is inside. Not counted: a building the line stays in (both ends in it or on
/// its outline, not both on it, and no piece outside it: from a door to the building's own corridor, from a point
/// inside to its door; across the open side of a U-shaped building it does count), and,
/// for a line to a way under an arcade (`arcade_m` > 0), the last `arcade_m` metres before q (the walkway under the
/// building's front).
pub fn through_building<'a>(p: P, q: P, arcade_m: f32, buildings: impl Iterator<Item = &'a [Vec<P>]>) -> bool {
    let len = ((q.0 - p.0).powi(2) + (q.1 - p.1).powi(2)).sqrt();
    if len < 0.4 {
        return false;
    }
    let limit = (1.0 - arcade_m / len).max(0.0);
    let (mut ts, mut samples, mut pieces) = (Vec::new(), Vec::new(), Vec::new());
    for rings in buildings {
        if through_one_building(p, q, len, limit, rings, None, &mut ts, &mut samples, &mut pieces) {
            return true;
        }
    }
    false
}

/// Conformal bounding box of a packed outer ring.
fn outer_conformal_box(origin: LatLon, packed: &[[i16; 2]]) -> [f64; 4] {
    let (mut x0, mut y0, mut x1, mut y1) = (f64::MAX, f64::MAX, f64::MIN, f64::MIN);
    for &d in packed.iter().take_while(|&&d| d != RING_BREAK) {
        let (x, y) = conformal::xy(LatLon { lat: origin.lat + d[0] as i32 * 10, lon: origin.lon + d[1] as i32 * 10 });
        (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x), y1.max(y));
    }
    [x0, y0, x1, y1]
}

/// Tile buildings indexed by conformal 50-unit cells; rings are decoded on the fly in an exact [`LocalFrame`]
/// so build peak memory stays low and metric checks have zero latitude distortion across DACH.
struct Plan<'a> {
    recs: &'a [TileRecord],
    grid: BoxGrid,
}

impl<'a> Plan<'a> {
    fn from_tile(recs: &'a [TileRecord]) -> Self {
        let mut grid = BoxGrid::default();
        for (i, rec) in recs.iter().enumerate() {
            let [x0, y0, x1, y1] = outer_conformal_box(rec.origin, &rec.packed_ring);
            if x0 <= x1 {
                grid.insert(i as u32, x0, y0, x1, y1);
            }
        }
        Plan { recs, grid }
    }
    fn in_any_but(&self, pos: LatLon, own: u32, scratch: &mut Vec<u32>, rs: &mut RingScratch) -> bool {
        let (cx, cy) = conformal::xy(pos);
        self.grid.around(cx, cy, conformal::radius_bound(pos, 0.5), scratch);
        let frame = LocalFrame::new(pos);
        let p = (0.0f32, 0.0f32);
        for &b in scratch.iter() {
            if b == own {
                continue;
            }
            let rec = &self.recs[b as usize];
            let (nr, [bx0, by0, bx1, by1]) = rs.decode(rec.origin, &rec.packed_ring, &frame);
            if nr > 0 && bx0 <= 0.0 && bx1 >= 0.0 && by0 <= 0.0 && by1 >= 0.0 && planar::in_rings(p, &rs.rings[..nr]) {
                return true;
            }
        }
        false
    }
    fn through(&self, a: LatLon, b: LatLon, arcade_m: f32, scratch: &mut Vec<u32>, rs: &mut RingScratch) -> bool {
        let frame = LocalFrame::new(a);
        let (p, q) = ((0.0f32, 0.0f32), frame.xy32(b));
        let len = (q.0 * q.0 + q.1 * q.1).sqrt();
        if len < 0.4 {
            return false;
        }
        let (ax, ay) = conformal::xy(a);
        let (bx, by) = conformal::xy(b);
        let pad = conformal::radius_bound(a, 1.0);
        self.grid.for_box(ax.min(bx) - pad, ay.min(by) - pad, ax.max(bx) + pad, ay.max(by) + pad, scratch);
        let limit = (1.0 - arcade_m / len).max(0.0);
        for &bi in scratch.iter() {
            let rec = &self.recs[bi as usize];
            let (nr, aabb) = rs.decode(rec.origin, &rec.packed_ring, &frame);
            if nr > 0 && through_one_building(p, q, len, limit, &rs.rings[..nr], Some(aabb), &mut rs.ts, &mut rs.samples, &mut rs.pieces) {
                return true;
            }
        }
        false
    }
}

/// Railway tracks on the ground, segment by segment, for the "never across the tracks" rule.
struct Rails {
    segs: Vec<[LatLon; 2]>,
    grid: BoxGrid,
}

impl Rails {
    fn from_segs(segs: Vec<[LatLon; 2]>) -> Self {
        let mut grid = BoxGrid::default();
        for (i, r) in segs.iter().enumerate() {
            let (a, b) = (conformal::xy(r[0]), conformal::xy(r[1]));
            grid.insert(i as u32, a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1));
        }
        Rails { segs, grid }
    }
    /// Does a–b touch or cross a track on the ground, however short it is?
    fn cuts(&self, a: LatLon, b: LatLon, scratch: &mut Vec<u32>) -> bool {
        let (ax, ay) = conformal::xy(a);
        let (bx, by) = conformal::xy(b);
        let pad = conformal::radius_bound(a, 1.0);
        self.grid.for_box(ax.min(bx) - pad, ay.min(by) - pad, ax.max(bx) + pad, ay.max(by) + pad, scratch);
        if scratch.is_empty() {
            return false;
        }
        let frame = LocalFrame::new(a);
        let (p, q) = ((0.0f32, 0.0f32), frame.xy32(b));
        scratch.iter().any(|&s| {
            let r = self.segs[s as usize];
            planar::hit(p, q, frame.xy32(r[0]), frame.xy32(r[1])).is_some()
        })
    }
}

/// Points on the building's outline facing the open, nearest to `q_ll` first (within 12 m, at most four, 3 m apart).
fn facade_points(plan: &Plan<'_>, b: u32, q_ll: LatLon, scratch: &mut Vec<u32>, rs: &mut RingScratch) -> Vec<LatLon> {
    let rec = &plan.recs[b as usize];
    let frame = LocalFrame::new(rec.origin);
    let (nr, _) = rs.decode(rec.origin, &rec.packed_ring, &frame);
    if nr == 0 {
        return Vec::new();
    }
    let own_rings: Vec<Vec<P>> = rs.rings[..nr].to_vec();
    let ring = &own_rings[0];
    let q = frame.xy32(q_ll);
    let n = ring.len();
    let mut opts: Vec<(f32, P, P, P)> = Vec::new();
    for i in 0..n {
        let (a, c) = (ring[i], ring[(i + 1) % n]);
        let (dx, dy) = (c.0 - a.0, c.1 - a.1);
        let l = (dx * dx + dy * dy).sqrt();
        if l < 0.5 {
            continue;
        }
        let (t, _, d) = planar::project(q, a, c);
        // put, and judged, a little in from a corner (where both sides of the wall may be outside the building, and
        // a line out of the door may cut the corner back through it)
        let m = (0.5f32).min(l / 2.0) / l;
        let tp = t.clamp(m, 1.0 - m);
        let at = (a.0 + dx * tp, a.1 + dy * tp);
        opts.push((d, at, at, (-dy / l, dx / l)));
    }
    opts.sort_by(|x, y| x.0.total_cmp(&y.0));
    let mut out_xy: Vec<P> = Vec::new();
    for (d, at, probe, (nx, ny)) in opts {
        if d > 12.0 || out_xy.len() == 4 {
            break;
        }
        let sides: Vec<P> = [(probe.0 + nx, probe.1 + ny), (probe.0 - nx, probe.1 - ny)].into_iter().filter(|o| !planar::in_rings(*o, &own_rings)).collect();
        if sides.len() == 1
            && !plan.in_any_but(frame.ll((sides[0].0 as f64, sides[0].1 as f64)), b, scratch, rs)
            && out_xy.iter().all(|o| ((o.0 - at.0).powi(2) + (o.1 - at.1).powi(2)).sqrt() >= 3.0)
        {
            out_xy.push(at);
        }
    }
    out_xy.into_iter().map(|at| frame.ll((at.0 as f64, at.1 as f64))).collect()
}

/// "Bahnhofstrasse 12" + "Bahnhofstrasse 12a" → "Bahnhofstrasse 12, 12a".
pub fn merge_addr(a: &str, b: &str) -> String {
    match b.rsplit_once(' ') {
        Some((street, nb)) if !street.is_empty() && a.starts_with(&format!("{street} ")) => format!("{a}, {nb}"),
        _ => format!("{a}, {b}"),
    }
}

struct DoorTmp {
    building: u32,
    pos: LatLon,
    kind: DoorKind,
    wheelchair: u8,
    addr: String,
}

#[derive(Default, Debug, Clone, Copy)]
pub struct DoorStats {
    pub buildings: usize,
    pub osm_doors: usize,
    pub register_doors: usize,
    pub unattached: usize,
    /// Doors whose every way out runs through a building.
    pub through_only: usize,
}

pub(crate) const NO_STEP: u32 = (1 << EdgeKind::Steps as u8) | (1 << EdgeKind::Escalator as u8) | (1 << EdgeKind::Lift as u8);

/// The ways from a door at `pos` onto the network, cheapest first.
fn attach_door(g: &WalkGraph, grid: &SnapGrid, plan: &Plan<'_>, rails: &Rails, pos: LatLon, scratch: &mut Vec<u32>, rs: &mut RingScratch) -> Vec<DoorAttach> {
    let opts = SnapOptions { max_dist_m: ATTACH_MAX_M, level: Some(0), profile: None, exclude_kinds: NO_STEP };
    // (weight as before carriageways were seen, weight with them, the way out)
    let mut out: Vec<(f32, f32, DoorAttach)> = Vec::new();
    for s in grid.snap_candidates(g, pos, &opts, 32) {
        // nothing further away can be cheaper than three found already (by either weight)
        if out.iter().filter(|(w, x, _)| *w <= s.dist_m && *x <= s.dist_m).count() >= MAX_ATTACH {
            break;
        }
        let ed = &g.edges[s.edge as usize];
        // never straight into an underpass below the door
        if ed.flags & EF_TUNNEL != 0 && ed.flags & EF_COVERED == 0 {
            continue;
        }
        // one way out onto each way (the others are alternatives for a walker who may not use it)
        let way = g.edge_way.get(s.edge as usize).copied();
        if out.iter().any(|(_, _, a)| a.edge == s.edge || g.edge_way.get(a.edge as usize).copied() == way || SnapGrid::snap_at(g, a.edge, a.frac()).pos.dist_m(&s.pos) < 1.0) {
            continue;
        }
        if rails.cuts(pos, s.pos, scratch) {
            continue;
        }
        let wall = plan.through(pos, s.pos, if ed.flags & EF_COVERED != 0 { 5.0 } else { 0.0 }, scratch, rs);
        let crosses = crosses_carriageway_on(g, grid, pos, s.pos, s.edge);
        let busy = ed.kind == EdgeKind::RoadBusy;
        // with carriageways seen: one whose sidewalks are drawn apart counts as a main road walked on (as `ends` does)
        let apart = g.attrs.fits(g) && g.attrs.edge(s.edge) & EA_SIDEWALK_SEPARATE != 0 && ed.flags & EF_HAS_SIDEWALK == 0;
        out.push((line_weight_m(s.dist_m, busy, wall), line_weight_crossing_m(s.dist_m, busy || apart, wall, crosses), DoorAttach::new(s.edge, s.frac, s.dist_m, wall, crosses)));
    }
    // the three cheapest as they were before lines over a carriageway counted more (so no door loses a way out it had),
    // and the cheapest with them, if it is another one
    out.sort_by(|a, b| a.0.total_cmp(&b.0));
    let best = out.iter().enumerate().min_by(|x, y| x.1 .1.total_cmp(&y.1 .1)).map(|x| x.0);
    let mut keep: Vec<(f32, DoorAttach)> = out.iter().take(MAX_ATTACH).map(|x| (x.1, x.2)).collect();
    if let Some(b) = best.filter(|&b| b >= MAX_ATTACH) {
        keep.push((out[b].1, out[b].2));
    }
    keep.sort_by(|a, b| a.0.total_cmp(&b.0));
    keep.into_iter().map(|x| x.1).collect()
}

// ---------------------------------------------------------------- spatially tiled doors build

struct FinishedDoor {
    pos: LatLon,
    kind: DoorKind,
    wheelchair: u8,
    faces: u8,
    addr: String,
    attach: Vec<DoorAttach>,
}

struct FinishedBuilding {
    seq: u32,
    origin: LatLon,
    packed_ring: Vec<[i16; 2]>,
    doors: Vec<FinishedDoor>,
}

fn write_finished(w: &mut impl Write, rec: &TileRecord, ds: &[usize], doors: &[DoorTmp], facing: &[u8], attach: &[Vec<DoorAttach>]) -> Result<()> {
    let mut h = [0u8; 14];
    h[0..4].copy_from_slice(&rec.seq.to_le_bytes());
    h[4..8].copy_from_slice(&rec.origin.lat.to_le_bytes());
    h[8..12].copy_from_slice(&rec.origin.lon.to_le_bytes());
    h[12..14].copy_from_slice(&u16::try_from(rec.packed_ring.len()).context("ring exceeds u16::MAX")?.to_le_bytes());
    w.write_all(&h)?;
    for &[x, y] in &rec.packed_ring {
        w.write_all(&x.to_le_bytes())?;
        w.write_all(&y.to_le_bytes())?;
    }
    w.write_all(&u16::try_from(ds.len()).context("building doors exceed u16::MAX")?.to_le_bytes())?;
    for &i in ds {
        let d = &doors[i];
        let a = &attach[i];
        let addr = &d.addr[..d.addr.floor_char_boundary(u16::MAX as usize)];
        let mut dh = [0u8; 14];
        dh[0..4].copy_from_slice(&d.pos.lat.to_le_bytes());
        dh[4..8].copy_from_slice(&d.pos.lon.to_le_bytes());
        dh[8..12].copy_from_slice(&[d.kind as u8, d.wheelchair, facing[i], u8::try_from(a.len()).context("attach exceeds u8::MAX")?]);
        dh[12..14].copy_from_slice(&(addr.len() as u16).to_le_bytes());
        w.write_all(&dh)?;
        w.write_all(addr.as_bytes())?;
        for x in a {
            w.write_all(&x.edge.to_le_bytes())?;
            w.write_all(&x.frac_q.to_le_bytes())?;
            w.write_all(&x.dist_dm.to_le_bytes())?;
        }
    }
    Ok(())
}

fn read_finished(r: &mut impl Read) -> Result<Option<FinishedBuilding>> {
    let mut h = [0u8; 14];
    let mut filled = 0;
    while filled < 14 {
        let n = r.read(&mut h[filled..14])?;
        if n == 0 {
            if filled == 0 {
                return Ok(None);
            }
            anyhow::bail!("truncated finished doors tile file");
        }
        filled += n;
    }
    let rlen = u16::from_le_bytes(h[12..14].try_into().unwrap()) as usize;
    let mut rbuf = vec![0u8; rlen * 4];
    r.read_exact(&mut rbuf)?;
    let packed_ring = rbuf
        .as_chunks::<4>()
        .0
        .iter()
        .map(|c| [i16::from_le_bytes([c[0], c[1]]), i16::from_le_bytes([c[2], c[3]])])
        .collect();
    let mut db = [0u8; 2];
    r.read_exact(&mut db)?;
    let dlen = u16::from_le_bytes(db) as usize;
    let mut doors = Vec::with_capacity(dlen);
    for _ in 0..dlen {
        let mut dh = [0u8; 14];
        r.read_exact(&mut dh)?;
        let mut sbuf = vec![0u8; u16::from_le_bytes(dh[12..14].try_into().unwrap()) as usize];
        r.read_exact(&mut sbuf)?;
        let mut abuf = vec![0u8; dh[11] as usize * 8];
        r.read_exact(&mut abuf)?;
        let attach = abuf
            .as_chunks::<8>()
            .0
            .iter()
            .map(|c| DoorAttach {
                edge: u32::from_le_bytes([c[0], c[1], c[2], c[3]]),
                frac_q: u16::from_le_bytes([c[4], c[5]]),
                dist_dm: u16::from_le_bytes([c[6], c[7]]),
            })
            .collect();
        doors.push(FinishedDoor {
            pos: LatLon {
                lat: i32::from_le_bytes(dh[0..4].try_into().unwrap()),
                lon: i32::from_le_bytes(dh[4..8].try_into().unwrap()),
            },
            kind: door_kind_from_u8(dh[8]),
            wheelchair: dh[9],
            faces: dh[10],
            addr: String::from_utf8(sbuf).unwrap_or_default(),
            attach,
        });
    }
    Ok(Some(FinishedBuilding {
        seq: u32::from_le_bytes(h[0..4].try_into().unwrap()),
        origin: LatLon {
            lat: i32::from_le_bytes(h[4..8].try_into().unwrap()),
            lon: i32::from_le_bytes(h[8..12].try_into().unwrap()),
        },
        packed_ring,
        doors,
    }))
}

/// Builds [`DoorIndex`] tile by tile over a mapped [`WalkGraph`] and merges the tiles back
/// into global `(rel, way, inner)` building order, keeping memory bounded on all of DACH.
pub fn build_tiled(tiles: &mut BuildingTiles, register: &[Address], graph: &WalkGraph, extract: &OsmExtract) -> Result<(DoorIndex, DoorStats)> {
    let mut reg = crate::register_tiles::RegisterTiles::new(tiles.spec, &tiles.tile_keys());
    for a in register { reg.add(a.pos, &a.label)?; }
    build_tiled_rails(tiles, &mut reg, graph, extract_ground_rails(extract))
}

fn extract_ground_rails(extract: &OsmExtract) -> Vec<[LatLon; 2]> {
    let mut all_rails: Vec<[LatLon; 2]> = Vec::new();
    for c in extract.carriageways.iter().filter(|c| c.kind == CarriagewayKind::RailTrack && !c.off_ground) {
        all_rails.extend(extract.carriageway_geom[c.geom_off as usize..c.geom_off as usize + c.geom_len as usize].windows(2).map(|w| [w[0], w[1]]));
    }
    all_rails
}

fn build_tile(tk: (i32, i32), recs: Vec<TileRecord>, edges: Vec<u32>, rails_segs: Vec<[LatLon; 2]>, reg: Vec<Address>, graph: &WalkGraph, st: &mut DoorStats) -> Result<TempFile> {
    let (plan, rails, snap) = (Plan::from_tile(&recs), Rails::from_segs(rails_segs), SnapGrid::build_edges(graph, &edges));
    drop(edges);
    let (mut doors, mut has_door) = (Vec::new(), vec![false; recs.len()]);
    for (bi, rec) in recs.iter().enumerate() {
        if !rec.owned { continue; }
        st.buildings += 1;
        if !rec.entrances.is_empty() {
            has_door[bi] = true;
            st.osm_doors += rec.entrances.len();
            doors.extend(rec.entrances.iter().map(|e| DoorTmp { building: bi as u32, pos: e.pos, kind: e.kind, wheelchair: e.wheelchair, addr: e.addr.clone() }));
        }
    }
    let mut attach: Vec<Vec<DoorAttach>> = doors
        .par_iter()
        .map_init(|| (Vec::new(), RingScratch::default()), |(scratch, rs), d| attach_door(graph, &snap, &plan, &rails, d.pos, scratch, rs))
        .collect();
    let placed: Vec<Option<(u32, LatLon, &str, Vec<DoorAttach>)>> = reg
        .par_iter()
        .map_init(|| (Vec::new(), Vec::new(), RingScratch::default()), |(scratch, s2, rs), a| {
            let (cx, cy) = conformal::xy(a.pos);
            plan.grid.around(cx, cy, conformal::radius_bound(a.pos, 8.0), scratch);
            let frame = LocalFrame::new(a.pos);
            let q = (0.0f32, 0.0f32);
            let mut owner: Option<(u8, f32, u32)> = None;
            for &b in scratch.iter() {
                let rec = &recs[b as usize];
                let (nr, [bx0, by0, bx1, by1]) = rs.decode(rec.origin, &rec.packed_ring, &frame);
                if nr == 0 {
                    continue;
                }
                // Fast AABB rejection: if the outer ring's AABB is > 8 m from q, skip rings_dist.
                let dx = 0.0f32.max(bx0).max(-bx1);
                let dy = 0.0f32.max(by0).max(-by1);
                if dx * dx + dy * dy > 64.0 {
                    continue;
                }
                let r = &rs.rings[..nr];
                let c = if planar::in_rings(q, r) { (0u8, 0.0, b) } else { (1u8, planar::rings_dist(q, r), b) };
                if owner.is_none_or(|o| (c.0, c.1) < (o.0, o.1)) {
                    owner = Some(c);
                }
            }
            let (out, d, b) = owner?;
            if (out == 1 && d > 8.0) || !recs[b as usize].owned || has_door[b as usize] {
                return None;
            }
            let mut first: Option<(LatLon, Vec<DoorAttach>)> = None;
            for at in facade_points(&plan, b, a.pos, s2, rs) {
                let ways = attach_door(graph, &snap, &plan, &rails, at, s2, rs);
                if ways.iter().any(|w| !w.through()) {
                    return Some((b, at, a.label.as_str(), ways));
                }
                first.get_or_insert((at, ways));
            }
            first.map(|(at, ways)| (b, at, a.label.as_str(), ways))
        })
        .collect();
    let mut per_bld: FxHashMap<u32, Vec<usize>> = FxHashMap::default();
    for (b, at, label, ways) in placed.into_iter().flatten() {
        let list = per_bld.entry(b).or_default();
        if let Some(&i) = list.iter().find(|&&i| doors[i].pos.dist_m(&at) < 2.0) {
            doors[i].addr = merge_addr(&doors[i].addr, label);
            continue;
        }
        list.push(doors.len());
        doors.push(DoorTmp { building: b, pos: at, kind: DoorKind::Address, wheelchair: DOOR_WC_UNKNOWN, addr: label.to_string() });
        attach.push(ways);
        st.register_doors += 1;
    }
    st.unattached += attach.iter().filter(|a| a.is_empty()).count();
    st.through_only += attach.iter().filter(|a| !a.is_empty() && a.iter().all(|x| x.through())).count();
    let facing: Vec<u8> = doors
        .par_iter()
        .map_init(|| (Vec::new(), RingScratch::default()), |(scratch, rs), d| faces(graph, &snap, &plan, d.pos, &d.addr, scratch, rs))
        .collect();
    drop((plan, rails, snap));
    let mut by_bld: Vec<Vec<usize>> = vec![Vec::new(); recs.len()];
    for (i, d) in doors.iter().enumerate() { by_bld[d.building as usize].push(i); }
    let (tmp, f) = TempFile::new(&format!("doors_{}_{}", tk.0, tk.1))?;
    let mut w = BufWriter::with_capacity(256 << 10, f);
    for (bi, rec) in recs.iter().enumerate() {
        if rec.owned && by_bld[bi].len() <= u16::MAX as usize { write_finished(&mut w, rec, &by_bld[bi], &doors, &facing, &attach)?; }
    }
    w.flush()?;
    Ok(tmp)
}

/// [`build_tiled`] with the register addresses already sorted into the tiles as they were read
/// ([`crate::register_tiles`]): one tile's addresses held at a time. Takes `extract` by value so
/// its ~650–880 MB heap allocation is freed immediately after extracting the ground rail segments.
pub fn build_tiled_from(tiles: &mut BuildingTiles, register: &mut crate::register_tiles::RegisterTiles, graph: &WalkGraph, extract: OsmExtract) -> Result<(DoorIndex, DoorStats)> {
    let all_rails = extract_ground_rails(&extract);
    drop(extract);
    build_tiled_rails(tiles, register, graph, all_rails)
}

fn build_tiled_rails(tiles: &mut BuildingTiles, register: &mut crate::register_tiles::RegisterTiles, graph: &WalkGraph, all_rails: Vec<[LatLon; 2]>) -> Result<(DoorIndex, DoorStats)> {
    let (spec, tile_keys) = (tiles.spec, tiles.tile_keys());
    // Bucket walk edges and ground rails into tiles in one pass each (the register addresses are
    // in theirs already).
    // Overlap padding for edges/rails around each tile's owned buildings: building radius + 100 m
    // (spec.pad is already > 550 m, plus 120 m margin here).
    let mut tile_edges: BTreeMap<(i32, i32), Vec<u32>> = tile_keys.iter().map(|&k| (k, Vec::new())).collect();
    let mut tile_rails: BTreeMap<(i32, i32), Vec<[LatLon; 2]>> = tile_keys.iter().map(|&k| (k, Vec::new())).collect();
    if spec.size.is_none() {
        if let Some(v) = tile_edges.get_mut(&(0, 0)) { *v = (0..graph.edges.len() as u32).collect(); }
        if let Some(v) = tile_rails.get_mut(&(0, 0)) { *v = all_rails.clone(); }
    } else {
        let edge_spec = TileSpec { size: spec.size, pad: (spec.pad.0 + 15_000, spec.pad.1 + 25_000) };
        let mut touched = Vec::new();
        for ei in 0..graph.edges.len() as u32 {
            let mut bb = BBox::empty();
            for p in graph.edge_geom(ei) { bb.extend(p); }
            edge_spec.touched_by(&bb, &mut touched);
            for &tk in &touched { if let Some(v) = tile_edges.get_mut(&tk) { v.push(ei); } }
        }
        graph.edges.release();
        graph.geom.release();
        for &r in &all_rails {
            let mut bb = BBox::empty();
            bb.extend(&r[0]);
            bb.extend(&r[1]);
            edge_spec.touched_by(&bb, &mut touched);
            for &tk in &touched {
                if let Some(v) = tile_rails.get_mut(&tk) {
                    v.push(r);
                }
            }
        }
    }
    let (mut st, mut out_files) = (DoorStats::default(), Vec::with_capacity(tile_keys.len()));
    // Process one spatial tile at a time and release mapped graph pages after each tile so peak RSS stays bounded.
    for tk in tile_keys {
        // (register addresses within the pad of a tile seam are in both tiles; only the owner tile
        // of the winning building emits a door)
        let (recs, edges, rails_segs, reg) = (tiles.take_tile(tk)?, tile_edges.remove(&tk).unwrap_or_default(), tile_rails.remove(&tk).unwrap_or_default(), register.take(tk)?);
        if !recs.is_empty() { out_files.push(build_tile(tk, recs, edges, rails_segs, reg, graph, &mut st)?); }
        graph.edges.release();
        graph.geom.release();
    }

    // ---- k-way merge all tile outputs back into global `seq` order directly into `Doors`
    let (mut out, mut grid_entries) = (Doors { graph: graph_fingerprint(graph), ..Doors::default() }, Vec::new());
    let mut street_ix: FxHashMap<String, u32> = FxHashMap::default();
    let mut addr_buf: Vec<u8> = Vec::new();
    {
        let (mut readers, mut cur, mut heap) = (Vec::with_capacity(out_files.len()), Vec::with_capacity(out_files.len()), BinaryHeap::new());
        for (i, tmp) in out_files.iter().enumerate() {
            let mut r = BufReader::with_capacity(256 << 10, File::open(tmp.path())?);
            let first = read_finished(&mut r)?;
            if let Some(ref b) = first { heap.push(Reverse((b.seq, i))); }
            readers.push(r);
            cur.push(first);
        }
        while let Some(Reverse((_, fi))) = heap.pop() {
            let fb = cur[fi].take().unwrap();
            if let Some(next) = read_finished(&mut readers[fi])? {
                heap.push(Reverse((next.seq, fi)));
                cur[fi] = Some(next);
            }
            let b_idx = u32::try_from(out.buildings.len()).context("Doors::buildings exceeds u32::MAX")?;
            let (ring_off, door_off) = (u32::try_from(out.ring.len()).context("Doors::ring exceeds u32::MAX")?, u32::try_from(out.doors.len()).context("Doors::doors exceeds u32::MAX")?);
            // Record conformal spatial grid cells of the outer ring without allocating rings_of().
            let bb = outer_conformal_box(fb.origin, &fb.packed_ring);
            if bb[0] <= bb[2] {
                push_box_cells(CELL, 2500, bb, b_idx, &mut grid_entries);
            }
            out.buildings.push(DoorBuilding { origin: fb.origin, ring_off, door_off });
            out.ring.extend_from_slice(&fb.packed_ring);
            for d in fb.doors {
                let addr = &d.addr[..d.addr.floor_char_boundary(u16::MAX as usize)];
                let addr_off = u32::try_from(addr_buf.len()).context("Doors::addr exceeds 4 GiB")?;
                let attach_off = u32::try_from(out.attach.len()).context("Doors::attach exceeds u32::MAX")?;
                out.doors.push(Door {
                    pos: d.pos,
                    addr_off,
                    attach_off,
                });
                out.door_flags.push(pack_door_flags(d.kind, d.wheelchair, d.faces));
                Doors::encode_addr(addr, &mut out.streets, &mut street_ix, &mut addr_buf);
                out.attach.extend_from_slice(&d.attach);
            }
        }
    }
    drop((out_files, street_ix));
    out.addr = addr_buf.into();
    out.rails = all_rails.into();
    let register_doors = out.door_flags.iter().filter(|&&f| DoorKind::from_u8(f & 0x0f) == DoorKind::Address).count();
    grid_entries.par_sort_unstable();
    let grid = TiledGrid::from_sorted_packed(CELL, grid_entries);
    let mut rail_entries = Vec::with_capacity(out.rails.len() * 2);
    for (i, r) in out.rails.iter().enumerate() {
        let (a, b) = (conformal::xy(r[0]), conformal::xy(r[1]));
        push_box_cells(CELL, 2500, [a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1)], i as u32, &mut rail_entries);
    }
    rail_entries.par_sort_unstable();
    let rail_grid = TiledGrid::from_sorted_packed(CELL, rail_entries);
    Ok((DoorIndex { doors: out, grid, rail_grid, register_doors }, st))
}

#[inline]
fn push_box_cells(size: f64, max_cells: i64, [x0, y0, x1, y1]: [f64; 4], item: u32, out: &mut Vec<(u64, u32)>) {
    if kante_core::geo::grid::box_cell_count(size, x0, y0, x1, y1) > max_cells {
        return;
    }
    let (a, b) = cell_of(size, x0, y0);
    let (c, d) = cell_of(size, x1, y1);
    for cx in a..=c {
        for cy in b..=d {
            out.push((pack_cell_key(cx, cy), item));
        }
    }
}

// ---------------------------------------------------------------- the index

/// The items of every cell of `g` the conformal box (x0, y0)–(x1, y1) touches, each once, in order.
fn in_box(g: &TiledGrid<u32>, x0: f64, y0: f64, x1: f64, y1: f64) -> Vec<u32> {
    let mut out = Vec::new();
    g.for_box(x0, y0, x1, y1, |i| out.push(i));
    out.sort_unstable();
    out.dedup();
    out
}

/// All buildings and their doors by place, for queries. Kept whole in `doors.bin` and read in place
/// with zero startup heap copies (rails live in `doors.rails`, grids in [`TiledGrid`]).
#[derive(serde::Serialize, serde::Deserialize)]
pub struct DoorIndex {
    pub doors: Doors,
    grid: TiledGrid<u32>,
    rail_grid: TiledGrid<u32>,
    /// Doors placed from the address register.
    pub register_doors: usize,
}

impl DoorIndex {
    /// Does the straight line a → b touch or cross a railway track on the ground, however short it is?
    pub fn crosses_track(&self, a: LatLon, b: LatLon) -> bool {
        let (ax, ay) = conformal::xy(a);
        let (bx, by) = conformal::xy(b);
        let pad = conformal::radius_bound(a, 1.0);
        let cands = in_box(&self.rail_grid, ax.min(bx) - pad, ay.min(by) - pad, ax.max(bx) + pad, ay.max(by) + pad);
        if cands.is_empty() {
            return false;
        }
        let frame = LocalFrame::new(a);
        let (p, q) = ((0.0f32, 0.0f32), frame.xy32(b));
        cands.into_iter().any(|s| {
            let r = self.doors.rails[s as usize];
            planar::hit(p, q, frame.xy32(r[0]), frame.xy32(r[1])).is_some()
        })
    }
    /// Was this index made for this graph?
    pub fn fits(&self, g: &WalkGraph) -> bool {
        self.doors.graph == graph_fingerprint(g)
    }
    pub fn rings_of(&self, b: u32) -> Vec<Vec<(f32, f32)>> {
        self.rings_xy(b)
    }
    pub(crate) fn rings_xy(&self, b: u32) -> Vec<Vec<P>> {
        self.doors.rings_of(b).iter().map(|r| r.iter().map(|x| x.xy()).collect()).collect()
    }
    /// The buildings `p` is inside (not in a courtyard of), streaming one building at a time with AABB rejection.
    pub fn buildings_at(&self, p: LatLon) -> Vec<u32> {
        let (cx, cy) = conformal::xy(p);
        let mut cand = in_box(&self.grid, cx, cy, cx, cy);
        if cand.is_empty() {
            return cand;
        }
        let frame = LocalFrame::new(p);
        let mut rs = RingScratch::default();
        cand.retain(|&b| {
            let (origin, packed) = self.doors.ring_slice(b);
            let (nr, [bx0, by0, bx1, by1]) = rs.decode(origin, packed, &frame);
            nr > 0 && bx0 <= 0.0 && bx1 >= 0.0 && by0 <= 0.0 && by1 >= 0.0 && planar::in_rings((0.0, 0.0), &rs.rings[..nr])
        });
        cand
    }
    /// The buildings whose box is near the straight line a → b.
    pub fn buildings_near(&self, a: LatLon, b: LatLon) -> Vec<u32> {
        let (ax, ay) = conformal::xy(a);
        let (bx, by) = conformal::xy(b);
        let pad = conformal::radius_bound(a, 1.0);
        in_box(&self.grid, ax.min(bx) - pad, ay.min(by) - pad, ax.max(bx) + pad, ay.max(by) + pad)
    }
    /// Does the straight line a → b run through a building ([`through_building`])?
    pub fn through(&self, a: LatLon, b: LatLon, arcade_m: f32) -> bool {
        self.through_except(a, b, arcade_m, u32::MAX)
    }
    /// Does the straight line a → q from inside building `b` to a door on its outline leave the building on the way
    /// (at a point every 5 cm, one more than 0.3 m outside it: across a U's open side, round a corner, or through a
    /// jog in its wall)?
    pub fn leaves(&self, a: LatLon, q: LatLon, b: u32) -> bool {
        let frame = LocalFrame::new(a);
        let (p, q) = ((0.0f32, 0.0f32), frame.xy32(q));
        let len = (q.0 * q.0 + q.1 * q.1).sqrt().max(1e-3);
        let (origin, packed) = self.doors.ring_slice(b);
        let mut rs = RingScratch::default();
        let (nr, _) = rs.decode(origin, packed, &frame);
        let rings = &rs.rings[..nr];
        let steps = (len / 0.05).ceil() as usize;
        (0..=steps).map(|k| (k as f32 * 0.05).min(len) / len).any(|t| {
            let x = (p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t);
            !planar::in_rings(x, rings) && planar::rings_dist(x, rings) > 0.3
        })
    }
    /// [`DoorIndex::through`], leaving building `skip` out. Streams buildings one-by-one into a reusable
    /// scratch buffer with AABB rejection and immediate short-circuit on hit.
    pub fn through_except(&self, a: LatLon, b: LatLon, arcade_m: f32, skip: u32) -> bool {
        let frame = LocalFrame::new(a);
        let (p, q) = ((0.0f32, 0.0f32), frame.xy32(b));
        let len = (q.0 * q.0 + q.1 * q.1).sqrt();
        if len < 0.4 {
            return false;
        }
        let near = self.buildings_near(a, b);
        if near.is_empty() {
            return false;
        }
        let limit = (1.0 - arcade_m / len).max(0.0);
        let mut rs = RingScratch::default();
        for &bi in &near {
            if bi == skip {
                continue;
            }
            let (origin, packed) = self.doors.ring_slice(bi);
            let (nr, aabb) = rs.decode(origin, packed, &frame);
            if nr > 0 && through_one_building(p, q, len, limit, &rs.rings[..nr], Some(aabb), &mut rs.ts, &mut rs.samples, &mut rs.pieces) {
                return true;
            }
        }
        false
    }
    /// Megabytes held: (outlines, doors, ways out, addresses, grid).
    pub fn breakdown_mb(&self) -> [f32; 5] {
        use std::mem::size_of;
        let d = &self.doors;
        let mb = |b: usize| b as f32 / 1048576.0;
        [
            mb(d.buildings.len() * size_of::<DoorBuilding>() + d.ring.len() * size_of::<[i16; 2]>()),
            mb(d.doors.len() * size_of::<Door>()),
            mb(d.attach.len() * size_of::<DoorAttach>()),
            mb(d.addr.len() + d.streets.heap_bytes()),
            mb(self.grid.byte_size() + self.rail_grid.byte_size()),
        ]
    }
    pub fn heap_bytes(&self) -> usize {
        (self.breakdown_mb().iter().sum::<f32>() * 1048576.0) as usize
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_merge() {
        assert_eq!(merge_addr("Bahnhofstrasse 12", "Bahnhofstrasse 12a"), "Bahnhofstrasse 12, 12a");
        assert_eq!(merge_addr("Bahnhofstrasse 12, 12a", "Bahnhofstrasse 14"), "Bahnhofstrasse 12, 12a, 14");
        assert_eq!(merge_addr("Bahnhofstrasse 12", "Gartenweg 1"), "Bahnhofstrasse 12, Gartenweg 1");
    }

    #[test]
    fn lines_through_buildings() {
        let house = vec![vec![(0.0, 0.0), (20.0, 0.0), (20.0, 16.0), (0.0, 16.0)]];
        let b = || std::iter::once(house.as_slice());
        // a chord from wall to wall through a 20 m house: through it, however the ends lie on the walls
        assert!(through_building((0.0, 8.0), (20.0, 8.0), 0.0, b()));
        // from a door on the front wall out to the street, and along the wall: not
        assert!(!through_building((10.0, 0.0), (10.0, -6.0), 0.0, b()));
        assert!(!through_building((1.0, -0.1), (19.0, -0.1), 0.0, b()));
        // from the back door through the house to a covered sidewalk 2 m in front: through it, arcade or not
        assert!(through_building((10.0, 16.0), (10.0, -2.0), 0.0, b()));
        assert!(through_building((10.0, 16.0), (10.0, -2.0), 5.0, b()));
        // to a walkway under the arcade inside the front 3 m of the building: not
        assert!(!through_building((10.0, 0.0), (10.0, 3.0), 5.0, b()));
        // a line that stays in the building (to its own corridor, from a point inside to its door): not
        assert!(!through_building((10.0, 0.0), (10.0, 8.0), 0.0, b()));
        assert!(!through_building((10.0, 8.0), (10.0, 0.0), 0.0, b()));
        // out of a building from a point inside it: through its wall
        assert!(through_building((10.0, 8.0), (10.0, -5.0), 0.0, b()));
        // to a door on the front wall from inside the house, the last half metre more than 30 cm in: through
        assert!(!through_building((10.0, -8.0), (10.0, 0.0), 0.0, b()));
        assert!(!through_building((4.0, 6.0), (10.0, 0.0), 0.0, b()), "from inside to its own door: stays in");
        assert!(through_building((30.0, 1.0), (10.0, 0.0), 0.0, b()));
        // in through the side wall 23 cm from the corner and along inside the front wall to a door on it: through
        assert!(through_building((-3.0, 0.3), (10.0, 0.0), 0.0, b()));
        // a door 25 cm inside the outline (as mapped) out to the street: not; a point 31 cm inside it: through the wall
        assert!(!through_building((10.0, 0.25), (10.0, -6.0), 0.0, b()));
        assert!(through_building((10.0, 0.31), (10.0, -6.0), 0.0, b()));
        // across the open side of a U, from one wing into the other: out through one wall and in through another
        let u = vec![vec![(0.0, 0.0), (30.0, 0.0), (30.0, 20.0), (20.0, 20.0), (20.0, 8.0), (10.0, 8.0), (10.0, 20.0), (0.0, 20.0)]];
        assert!(through_building((5.0, 15.0), (23.0, 15.0), 0.0, std::iter::once(u.as_slice())));
        assert!(!through_building((5.0, 4.0), (25.0, 4.0), 0.0, std::iter::once(u.as_slice())), "along the base of the U it stays inside");
        // a courtyard is not the building
        let court = vec![house[0].clone(), vec![(5.0, 4.0), (15.0, 4.0), (15.0, 12.0), (5.0, 12.0)]];
        assert!(!through_building((10.0, 8.0), (14.0, 8.0), 0.0, std::iter::once(court.as_slice())));
        // a line through a rail's vertex crosses it, whether the rail has a node there or not
        assert!(planar::hit((0.0, -5.0), (0.0, 5.0), (-10.0, 0.0), (0.0, 0.0)).is_some());
        assert!(planar::hit((0.0, -5.0), (0.0, 5.0), (0.0, 0.0), (10.0, 0.0)).is_some());
    }

    use crate::register::Address;
    use crate::test_world::*;

    #[test]
    fn doors_are_joined_by_the_cheapest_way_and_never_across_a_track_on_the_ground() {
        let mut w = World::new();
        // in front (y < 0): main roads 4 and 5 m from the door, a sidewalk 6 m
        w.way((-100.0, -4.0), (100.0, -4.0), 4, EdgeKind::RoadBusy, 0);
        w.way((-100.0, -5.0), (100.0, -5.0), 4, EdgeKind::RoadBusy, 0);
        w.way((-100.0, -6.0), (100.0, -6.0), 4, EdgeKind::Sidewalk, 0);
        let b = w.building(-10.0, 0.0, 10.0, 20.0);
        w.door(b, 0.0, 0.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        // a back door with nothing behind the house
        w.door(b, 0.0, 20.0, DoorKind::Yes, DOOR_WC_UNKNOWN);
        // a second house whose only way out is across a railway with a node right where the line would cross it
        let c = w.building(200.0, 10.0, 220.0, 30.0);
        w.door(c, 210.0, 10.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        w.way((150.0, 0.0), (250.0, 0.0), 4, EdgeKind::Sidewalk, 0);
        w.rail(&[(150.0, 5.0), (210.0, 5.0), (250.0, 5.0)], false);
        // a third whose way out passes over a railway in a tunnel
        let d = w.building(400.0, 10.0, 420.0, 30.0);
        w.door(d, 410.0, 10.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        w.way((350.0, 0.0), (450.0, 0.0), 4, EdgeKind::Sidewalk, 0);
        w.rail(&[(350.0, 5.0), (410.0, 5.0), (450.0, 5.0)], true);
        // a fourth right next to a track, the sidewalk 20 cm from the door on the other side of it
        let e = w.building(600.0, 0.0, 620.0, 20.0);
        w.door(e, 610.0, 0.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        w.way((550.0, -0.2), (650.0, -0.2), 4, EdgeKind::Sidewalk, 0);
        w.rail(&[(550.0, -0.1), (650.0, -0.1)], false);
        // a house with no door at all
        w.building(800.0, 0.0, 820.0, 20.0);
        let (r, ix, st) = w.finish_with_stats();
        let g = r.graph();
        let front = ix.doors.attach_of(0);
        assert_eq!(g.edges[front[0].edge as usize].kind, EdgeKind::Sidewalk, "the sidewalk before the main roads");
        assert!(front.iter().all(|a| !a.through()));
        let back = ix.doors.attach_of(1);
        assert!(!back.is_empty() && back.iter().all(|a| a.through()), "the back door is joined through the house only, marked");
        assert_eq!(st.through_only, 1);
        assert!(ix.doors.attach_of(2).is_empty(), "not across the track, even at its node");
        assert!(!ix.doors.attach_of(3).is_empty(), "a track in a tunnel does not block the door");
        assert!(ix.doors.attach_of(4).is_empty(), "nor across a track however short the line");
        // every building is known, with doors or not
        assert_eq!(ix.doors.buildings.len(), 5);
        assert_eq!(ix.buildings_at(pt(810.0, 10.0)).len(), 1);
    }

    #[test]
    fn a_register_point_goes_on_the_wall_with_a_way_out() {
        // the address point is 2 m from the back wall; behind the house its garden shed and the neighbours' houses,
        // in front the street
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 10, EdgeKind::Sidewalk, 0);
        w.building(0.0, 0.0, 20.0, 12.0);
        w.building(5.0, 12.0, 15.0, 18.0);
        w.building(-30.0, 12.0, 5.0, 30.0);
        w.building(15.0, 12.0, 40.0, 30.0);
        w.building(5.0, 21.0, 15.0, 40.0);
        let (r, x, b) = w.router();
        let reg = vec![
            Address { pos: pt(10.0, 10.0), label: "Gartenweg 5".into() },
            // the shed (5.1): its only wall facing the open is on the gap behind it
            Address { pos: pt(10.0, 17.0), label: "Gartenweg 5.1".into() },
        ];
        let mut tiles = kante_osm::buildings::BuildingTiles::from_raw(&b, kante_osm::buildings::TileSpec::whole()).unwrap();
        let (ix, st) = build_tiled(&mut tiles, &reg, r.graph(), &x).unwrap();
        let d = &ix.doors;
        assert_eq!(st.register_doors, 2);
        let house = d.doors.iter().position(|x| x.pos.dist_m(&pt(10.0, 10.0)) < 10.5 && x.pos.xy().1 < 11.0).expect("on a wall with a way out");
        assert!(!d.attach_of(house as u32).is_empty() && d.attach_of(house as u32).iter().all(|a| !a.through()));
        let shed = d.doors.iter().position(|x| x.pos.dist_m(&pt(10.0, 18.0)) < 0.5).expect("the shed's door on its back wall");
        assert!(!d.attach_of(shed as u32).is_empty() && d.attach_of(shed as u32).iter().all(|a| a.through()), "no way out but through a house: marked");
    }

    #[test]
    fn an_index_belongs_to_its_graph() {
        let mut w = World::new();
        w.way((0.0, 0.0), (100.0, 0.0), 2, EdgeKind::Sidewalk, 0);
        let mut v = World::new();
        v.way((0.0, 0.0), (100.0, 10.0), 2, EdgeKind::Sidewalk, 0);
        let mut u = World::new();
        u.way((0.0, 0.0), (100.0, 0.0), 2, EdgeKind::Sidewalk, EF_WHEELCHAIR_NO);
        let (rw, iw) = w.finish();
        let (rv, _) = v.finish();
        let (ru, _) = u.finish();
        assert_eq!(rw.graph().edges.len(), rv.graph().edges.len());
        assert!(iw.fits(rw.graph()) && !iw.fits(rv.graph()), "the same size, other geometry: not this index's graph");
        assert!(!iw.fits(ru.graph()), "the same geometry, other flags: not this index's graph");
    }

    #[test]
    fn build_tiled_matches_whole_build_byte_for_byte() {
        // Place buildings, mapped doors, register addresses, streets and rails straddling a tight tile seam.
        let mut w = World::new();
        w.way((-150.0, -4.0), (150.0, -4.0), 8, EdgeKind::Sidewalk, 0);
        w.way((-150.0, 26.0), (150.0, 26.0), 8, EdgeKind::RoadBusy, 0);
        w.rail(&[(-150.0, 35.0), (150.0, 35.0)], false);
        let b0 = w.building(-30.0, 0.0, -5.0, 18.0);
        w.door(b0, -15.0, 0.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        // Building straddling x = 0 (seam)
        w.building(-8.0, 2.0, 12.0, 20.0);
        // Building just east of seam with back door blocked by b1
        let b2 = w.building(15.0, 0.0, 35.0, 18.0);
        w.door(b2, 25.0, 0.0, DoorKind::Yes, DOOR_WC_UNKNOWN);
        w.building(40.0, 40.0, 60.0, 55.0);
        let (router, extract, raw) = w.router();
        let reg = [Address { pos: pt(2.0, 10.0), label: "Seamstrasse 1".into() }, Address { pos: pt(50.0, 45.0), label: "Bahnweg 9".into() }];
        let (whole_ix, whole_st) = build_tiled(&mut BuildingTiles::from_raw(&raw, TileSpec::whole()).unwrap(), &reg, router.graph(), &extract).unwrap();
        // Tiny ~50 m tiles with 250 m overlap so the seam cuts right between and across buildings.
        let mut tiles = BuildingTiles::from_raw(&raw, TileSpec { size: Some((5_000, 7_000)), pad: (25_000, 35_000) }).unwrap();
        assert!(tiles.tile_keys().len() >= 2, "expected buildings to span multiple tiles");
        let (tiled_ix, tiled_st) = build_tiled(&mut tiles, &reg, router.graph(), &extract).unwrap();
        assert_eq!((tiled_st.buildings, tiled_st.osm_doors, tiled_st.register_doors, tiled_st.unattached, tiled_st.through_only), (whole_st.buildings, whole_st.osm_doors, whole_st.register_doors, whole_st.unattached, whole_st.through_only));
        let dir = std::env::temp_dir().join(format!("kante-doors-tiled-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (pw, pt_) = (dir.join("whole.bin"), dir.join("tiled.bin"));
        kante_core::io::save(&pw, DOORS_SCHEMA, &whole_ix).unwrap();
        kante_core::io::save(&pt_, DOORS_SCHEMA, &tiled_ix).unwrap();
        assert_eq!(std::fs::read(&pt_).unwrap(), std::fs::read(&pw).unwrap());
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn doors_and_addresses_exact_at_flensburg_latitude() {
        // At 55°N, legacy LatLon::xy() stretched east-west by ~19%, shifting a 4.5 m arcade past 5.0 m.
        let origin = LatLon::from_deg(55.0, 9.43);
        let frame = LocalFrame::new(origin);
        let ll = |x: f64, y: f64| frame.ll((x, y));
        let mut g = WalkGraph { names: [""].into_iter().collect(), ..Default::default() };
        let add_node = |g: &mut WalkGraph, p: LatLon| {
            g.nodes.push(p);
            g.node_flags.push(0);
            g.nodes.len() as u32 - 1
        };
        let n0 = add_node(&mut g, ll(-20.0, -4.0));
        let n1 = add_node(&mut g, ll(40.0, -4.0));
        let off = g.geom.len() as u32;
        g.geom.extend([g.nodes[n0 as usize], g.nodes[n1 as usize]]);
        let len = g.nodes[n0 as usize].dist_m(&g.nodes[n1 as usize]);
        g.edges.push(WalkEdge { a: n0, b: n1, geom_off: off, name: 0, flags: 0, len_dm: (len * 10.0).round() as u16, kind: EdgeKind::Sidewalk, level_a: LEVEL_NONE, level_b: LEVEL_NONE, steps: 0 });
        g.edge_way.push(1);
        let mut b = kante_osm::buildings::BuildingsRaw::default();
        b.buildings.push(kante_osm::buildings::BuildingRaw { outer: vec![ll(0.0, 0.0), ll(20.0, 0.0), ll(20.0, 12.0), ll(0.0, 12.0)], holes: vec![] });
        b.entrances.push(kante_osm::buildings::EntranceRaw { pos: ll(10.0, 0.0), building: 0, kind: DoorKind::Main, wheelchair: DOOR_WC_YES, addr: "Holm 12, 12a".into() });
        b.entrances.push(kante_osm::buildings::EntranceRaw { pos: ll(14.0, 0.0), building: 0, kind: DoorKind::Shop, wheelchair: DOOR_WC_UNKNOWN, addr: "Holm 14".into() });
        let mut tiles = BuildingTiles::from_raw(&b, TileSpec::whole()).unwrap();
        let (ix, _) = build_tiled(&mut tiles, &[], &g, &OsmExtract::default()).unwrap();
        // Inside/outside and arcade depth 4.5 m east-west at 55°N.
        assert_eq!(ix.buildings_at(ll(10.0, 6.0)), vec![0]);
        assert!(!ix.through(ll(0.0, 6.0), ll(4.5, 6.0), 5.0), "4.5 m east-west inside building fits 5 m arcade at 55°N");
        assert!(ix.through(ll(-2.0, 6.0), ll(22.0, 6.0), 0.0), "east-west chord runs through building at 55°N");
        // Street interning round-trips exact addresses and deduplicates "Holm".
        assert_eq!(ix.doors.addr_of(0), "Holm 12, 12a");
        assert_eq!(ix.doors.addr_of(1), "Holm 14");
        assert_eq!(ix.doors.streets.len(), 2, "only empty + Holm interned");
    }
}
