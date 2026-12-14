//! Buildings and their doors: built once ([`build`] → [`Doors`]) and looked up
//! at query time ([`DoorIndex`]); how a walk uses them is in [`crate::ends`].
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
use kante_core::geo::grid::{cell_of, pack_cell_key, FrozenGrid, TiledGrid};
use kante_core::geo::{conformal, planar, BBox, CellGrid, LatLon, LocalFrame};
use kante_core::walk::*;
use kante_osm::buildings::{BuildingTiles, BuildingsRaw, TileRecord};
use kante_osm::pbf::TempFile;
use kante_walk::{SnapOptions, WalkRouter};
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

/// Lightweight edge-snapping interface implemented by both [`WalkRouter`] and the
/// per-tile [`TileSnap`] index (so [`build_tiled`] never has to build a full `WalkRouter`
/// for the whole map).
trait Snapper: Sync {
    fn graph(&self) -> &WalkGraph;
    fn snap_candidates(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap>;
    fn snap_at(&self, edge: u32, frac: f32) -> Snap;
    fn edges_in(&self, bb: &BBox) -> Vec<u32>;
}

impl Snapper for WalkRouter {
    #[inline]
    fn graph(&self) -> &WalkGraph {
        WalkRouter::graph(self)
    }
    #[inline]
    fn snap_candidates(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap> {
        WalkRouter::snap_candidates(self, p, opts, k)
    }
    #[inline]
    fn snap_at(&self, edge: u32, frac: f32) -> Snap {
        WalkRouter::snap_at(self, edge, frac)
    }
    #[inline]
    fn edges_in(&self, bb: &BBox) -> Vec<u32> {
        WalkRouter::edges_in(self, bb)
    }
}

/// Local-tile snap index over a subset of edges from a mapped [`WalkGraph`], matching
/// `kante_walk::index::Grid`'s exact 64 m conformal `TiledGrid`, projection, and filtering.
struct TileSnap<'a> {
    graph: &'a WalkGraph,
    tiled: TiledGrid<u32>,
}

impl<'a> TileSnap<'a> {
    const CELL_M: f64 = 64.0;
    const MAX_SEG_DLAT: i32 = 100_000;
    const RASTER_MIN_EPS: f64 = 0.1;

    fn build(graph: &'a WalkGraph, edge_ids: &[u32]) -> Self {
        if edge_ids.is_empty() {
            return TileSnap { graph, tiled: TiledGrid::empty(Self::CELL_M) };
        }
        let eps = (Self::CELL_M * 1e-3).max(Self::RASTER_MIN_EPS);
        let chunks: Vec<Vec<(u64, u32)>> = edge_ids
            .par_chunks(4096)
            .map(|chunk| {
                let mut out: Vec<(u64, u32)> = Vec::with_capacity(chunk.len() * 2);
                let mut tmp: Vec<u64> = Vec::new();
                for &e in chunk {
                    let pts = graph.edge_geom(e);
                    tmp.clear();
                    Self::raster_poly(eps, pts, &mut tmp);
                    tmp.sort_unstable();
                    tmp.dedup();
                    out.extend(tmp.iter().map(|&k| (k, e)));
                }
                out
            })
            .collect();
        let total: usize = chunks.iter().map(Vec::len).sum();
        let mut entries: Vec<(u64, u32)> = Vec::with_capacity(total);
        for ch in chunks {
            entries.extend(ch);
        }
        entries.par_sort_unstable();
        TileSnap { graph, tiled: TiledGrid::from_sorted_packed(Self::CELL_M, entries) }
    }

    fn raster_poly(eps: f64, pts: &[LatLon], out: &mut Vec<u64>) {
        let Some(&first) = pts.first() else { return };
        if pts.len() == 1 {
            let (ax, ay) = conformal::xy(first);
            let (cx, cy) = cell_of(Self::CELL_M, ax, ay);
            out.push(pack_cell_key(cx, cy));
            return;
        }
        for w in pts.windows(2) {
            Self::raster_seg(eps, w[0], w[1], out);
        }
    }

    fn raster_seg(eps: f64, a: LatLon, b: LatLon, out: &mut Vec<u64>) {
        if (a.lat as i64 - b.lat as i64).abs() > Self::MAX_SEG_DLAT as i64 {
            let mid = LatLon {
                lat: ((a.lat as i64 + b.lat as i64) / 2) as i32,
                lon: ((a.lon as i64 + b.lon as i64) / 2) as i32,
            };
            Self::raster_seg(eps, a, mid, out);
            Self::raster_seg(eps, mid, b, out);
            return;
        }
        let (ax, ay) = conformal::xy(a);
        let (bx, by) = conformal::xy(b);
        let (cx0, cy0) = cell_of(Self::CELL_M, ax.min(bx) - eps, ay.min(by) - eps);
        let (cx1, cy1) = cell_of(Self::CELL_M, ax.max(bx) + eps, ay.max(by) + eps);
        if cx0 == cx1 || cy0 == cy1 || ay == by {
            for cy in cy0..=cy1 {
                for cx in cx0..=cx1 {
                    out.push(pack_cell_key(cx, cy));
                }
            }
        } else {
            let (ymin, ymax) = (ay.min(by), ay.max(by));
            let slope = (bx - ax) / (by - ay);
            for cy in cy0..=cy1 {
                let ylo = (cy as f64 * Self::CELL_M - eps).max(ymin);
                let yhi = ((cy + 1) as f64 * Self::CELL_M + eps).min(ymax);
                let xa = ax + (ylo - ay) * slope;
                let xb = ax + (yhi - ay) * slope;
                let lo = cell_of(Self::CELL_M, xa.min(xb) - eps, ylo).0.max(cx0);
                let hi = cell_of(Self::CELL_M, xa.max(xb) + eps, yhi).0.min(cx1);
                for cx in lo..=hi {
                    out.push(pack_cell_key(cx, cy));
                }
            }
        }
    }

    #[inline]
    fn lvl0(l: Level2) -> Level2 {
        if l == LEVEL_NONE { 0 } else { l }
    }

    #[inline]
    fn edge_allowed(ed: &WalkEdge, opts: &SnapOptions) -> bool {
        if opts.exclude_kinds & (1u32 << ed.kind as u8) != 0 {
            return false;
        }
        if let Some(l) = opts.level {
            let (la, lb) = (Self::lvl0(ed.level_a), Self::lvl0(ed.level_b));
            if l < la.min(lb) || l > la.max(lb) {
                return false;
            }
        }
        true
    }

    #[inline]
    fn project(g: &WalkGraph, e: u32, ed: &WalkEdge, frame: &LocalFrame, bound: f32) -> Option<Snap> {
        let pts = &g.geom[ed.geom_off as usize..ed.geom_off as usize + ed.geom_len as usize];
        let first = pts.first()?;
        let rel = |q: &LatLon| frame.xy32(*q);
        let (mut ax, mut ay) = rel(first);
        let mut best = (ax * ax + ay * ay, 0usize, 0f32);
        for (i, q) in pts[1..].iter().enumerate() {
            let (bx, by) = rel(q);
            let t = planar::seg_t((0.0, 0.0), (ax, ay), (bx, by));
            let (qx, qy) = planar::lerp((ax, ay), (bx, by), t);
            let d2 = qx * qx + qy * qy;
            if d2 < best.0 {
                best = (d2, i, t);
            }
            ax = bx;
            ay = by;
        }
        if !(best.0 <= bound * bound) {
            return None;
        }
        let (seg, t) = (best.1, best.2);
        let (mut before, mut total) = (0f32, 0f32);
        let (mut ax, mut ay) = rel(first);
        for (i, q) in pts[1..].iter().enumerate() {
            let (bx, by) = rel(q);
            let l = ((bx - ax) * (bx - ax) + (by - ay) * (by - ay)).sqrt();
            if i < seg {
                before += l;
            } else if i == seg {
                before += l * t;
            }
            total += l;
            ax = bx;
            ay = by;
        }
        let frac = if total > 0.0 { (before / total).clamp(0.0, 1.0) } else { 0.0 };
        let pos = if pts.len() > 1 { pts[seg].lerp(&pts[seg + 1], t) } else { *first };
        Some(Snap { edge: e, frac, pos, dist_m: best.0.sqrt() })
    }

    fn geom_hits_box(pts: &[LatLon], b: &BBox) -> bool {
        if pts.is_empty() {
            return false;
        }
        if pts.iter().any(|p| b.contains(p)) {
            return true;
        }
        let (x0, y0, x1, y1) = (b.min.lon as f64, b.min.lat as f64, b.max.lon as f64, b.max.lat as f64);
        pts.windows(2).any(|w| {
            let (ax, ay) = (w[0].lon as f64, w[0].lat as f64);
            let (bx, by) = (w[1].lon as f64, w[1].lat as f64);
            let (mut t0, mut t1) = (0.0f64, 1.0f64);
            let (dx, dy) = (bx - ax, by - ay);
            for (p, q) in [(-dx, ax - x0), (dx, x1 - ax), (-dy, ay - y0), (dy, y1 - ay)] {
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

impl Snapper for TileSnap<'_> {
    #[inline]
    fn graph(&self) -> &WalkGraph {
        self.graph
    }

    fn snap_candidates(&self, p: LatLon, opts: &SnapOptions, k: usize) -> Vec<Snap> {
        let mut out = Vec::with_capacity(k.min(64) + 1);
        if k == 0 || self.tiled.is_empty() || !(opts.max_dist_m >= 0.0) {
            return out;
        }
        let cell = self.tiled.cell_size();
        let inv = 1.0 / cell;
        let (min_cx, max_cx, min_cy, max_cy) = self.tiled.bounds();
        let (px, py) = conformal::xy(p);
        let (fx, fy) = (px * inv, py * inv);
        let (pcx, pcy) = (fx.floor() as i32, fy.floor() as i32);
        let (rx, ry) = (fx - pcx as f64, fy - pcy as f64);
        let border = rx.min(1.0 - rx).min(ry).min(1.0 - ry).max(0.0) * cell;
        let frame = LocalFrame::new(p);
        let scale = conformal::scale_bound(p, opts.max_dist_m as f64);
        let eps = Self::RASTER_MIN_EPS;
        let mut bound = opts.max_dist_m;
        let mut seen = [u32::MAX; 64];
        let mut cursor = self.tiled.cursor();
        let max_ring = ((opts.max_dist_m as f64 * scale + eps) * inv).ceil() as i32 + 1;
        for r in 0..=max_ring {
            if r > 0 && ((r - 1) as f64 * cell + border) > bound as f64 * scale + eps {
                break;
            }
            let (x0, x1, y0, y1) = (pcx - r, pcx + r, pcy - r, pcy + r);
            if x0 < min_cx && y0 < min_cy && x1 > max_cx && y1 > max_cy {
                break;
            }
            if x1 < min_cx || y1 < min_cy || x0 > max_cx || y0 > max_cy {
                continue;
            }
            let mut cy = y0.max(min_cy);
            let cy_end = y1.min(max_cy);
            let cx_end = x1.min(max_cx);
            while cy <= cy_end {
                let edge_row = cy == y0 || cy == y1;
                let mut cx = x0.max(min_cx);
                let step = if edge_row { 1 } else { (2 * r).max(1) };
                if !edge_row && cx != x0 {
                    cx = x1;
                }
                while cx <= cx_end {
                    let dx = (cx as f64 * cell - px).max(px - (cx + 1) as f64 * cell).max(0.0);
                    let dy = (cy as f64 * cell - py).max(py - (cy + 1) as f64 * cell).max(0.0);
                    let b = bound as f64 * scale + eps;
                    if dx * dx + dy * dy <= b * b {
                        for &e in cursor.cell(cx, cy) {
                            let h = (e.wrapping_mul(0x9E37_79B1) >> 26) as usize;
                            if seen[h] == e {
                                continue;
                            }
                            seen[h] = e;
                            let ed = &self.graph.edges[e as usize];
                            if !Self::edge_allowed(ed, opts) {
                                continue;
                            }
                            if let Some(s) = Self::project(self.graph, e, ed, &frame, bound) {
                                if out.iter().any(|o: &Snap| o.edge == e) {
                                    continue;
                                }
                                let at = out.partition_point(|o| o.dist_m <= s.dist_m);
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
                cy += 1;
            }
        }
        out
    }

    fn snap_at(&self, edge: u32, frac: f32) -> Snap {
        let frac = frac.clamp(0.0, 1.0);
        let pts = self.graph.edge_geom(edge);
        let pos = if pts.len() < 2 || frac <= 0.0 {
            pts.first().copied().unwrap_or(LatLon::NONE)
        } else if frac >= 1.0 {
            pts[pts.len() - 1]
        } else {
            let total = kante_core::geo::polyline::length_m(pts);
            let mut left = frac * total;
            let mut found = pts[pts.len() - 1];
            for w in pts.windows(2) {
                let l = w[0].dist_m(&w[1]);
                if left <= l {
                    found = w[0].lerp(&w[1], if l > 0.0 { left / l } else { 0.0 });
                    break;
                }
                left -= l;
            }
            found
        };
        Snap { edge, frac, pos, dist_m: 0.0 }
    }

    fn edges_in(&self, bbox: &BBox) -> Vec<u32> {
        let mut out = Vec::new();
        if self.tiled.is_empty() || bbox.min.lat > bbox.max.lat || bbox.min.lon > bbox.max.lon {
            return out;
        }
        let cell = self.tiled.cell_size();
        let eps = (cell * 1e-3).max(Self::RASTER_MIN_EPS);
        let (x0, y0) = conformal::xy(bbox.min);
        let (x1, y1) = conformal::xy(bbox.max);
        let (cx0, cy0) = cell_of(cell, x0 - eps, y0 - eps);
        let (cx1, cy1) = cell_of(cell, x1 + eps, y1 + eps);
        self.tiled.for_cell_box(cx0, cy0, cx1, cy1, |cx, cy, items| {
            let inside = (cx as f64 * cell) > x0 + eps
                && ((cx + 1) as f64 * cell) < x1 - eps
                && (cy as f64 * cell) > y0 + eps
                && ((cy + 1) as f64 * cell) < y1 - eps;
            if inside {
                out.extend_from_slice(items);
            } else {
                out.extend(items.iter().copied().filter(|&e| Self::geom_hits_box(self.graph.edge_geom(e), bbox)));
            }
        });
        out.sort_unstable();
        out.dedup();
        out
    }
}

/// Does the straight line from `p` to `q` (on edge `target`) walk over a carriageway on the ground other than the
/// road it joins, more than half a metre from its ends? `Some(true)`: a busy one (tertiary and up, a `RoadBusy`, or
/// one whose sidewalks are drawn apart), `Some(false)`: another. `None` too when the rule is off
/// (`KANTE_WALK_RULES_OFF=lines`).
pub fn crosses_carriageway(router: &WalkRouter, p: LatLon, q: LatLon, target: u32) -> Option<bool> {
    crosses_carriageway_with(router, p, q, target)
}

fn crosses_carriageway_with(router: &impl Snapper, p: LatLon, q: LatLon, target: u32) -> Option<bool> {
    if !kante_walk::rules::is_on(kante_walk::rules::LINES) {
        return None;
    }
    let g = router.graph();
    let len = p.dist_m(&q);
    if len < 1.0 {
        return None;
    }
    let mut bb = kante_core::geo::BBox::empty();
    bb.extend(&p);
    bb.extend(&q);
    let (pp, qq) = (p.xy(), q.xy());
    let way = g.edge_way.get(target as usize).copied().unwrap_or(0);
    let attrs = g.attrs.fits(g).then_some(&g.attrs);
    let mut found: Option<bool> = None;
    for e in router.edges_in(&bb) {
        let ed = &g.edges[e as usize];
        if e == target || !matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) || ed.flags & (EF_TUNNEL | EF_BRIDGE | EF_INDOOR) != 0 {
            continue;
        }
        if !matches!(ed.level_a, LEVEL_NONE | 0) || (way != 0 && g.edge_way[e as usize] == way) {
            continue;
        }
        let pts = g.edge_geom(e);
        let crossed = pts.windows(2).any(|w| planar::hit(pp, qq, w[0].xy(), w[1].xy()).is_some_and(|t| t * len > 0.5 && t * len < len - 0.5));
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
fn faces(router: &impl Snapper, plan: &Plan, pos: LatLon, addr: &str, scratch: &mut Vec<u32>) -> u8 {
    let (street, _) = addr_parts(addr);
    if street.is_empty() {
        return DOOR_FACES_UNKNOWN;
    }
    let g = router.graph();
    let roads = (1u32 << EdgeKind::Road as u8) | (1 << EdgeKind::RoadBusy as u8) | (1 << EdgeKind::Pedestrian as u8);
    let opts = SnapOptions { max_dist_m: 30.0, level: Some(0), profile: None, exclude_kinds: !roads };
    let p = pos.xy();
    for s in router.snap_candidates(pos, &opts, 8) {
        let ed = &g.edges[s.edge as usize];
        let name = g.edge_name(s.edge);
        let off_ground = ed.flags & (EF_BRIDGE | EF_INDOOR) != 0 || (ed.flags & EF_TUNNEL != 0 && ed.flags & EF_COVERED == 0);
        if name.is_empty() || off_ground || plan.through(p, s.pos.xy(), 0.0, scratch) {
            continue;
        }
        return if same_street(name, street) { DOOR_FACES_OWN } else { DOOR_FACES_OTHER };
    }
    DOOR_FACES_UNKNOWN
}

/// Items with a planar box, by 50 m cell of the national frame.
struct BoxGrid(CellGrid<u32>);

impl Default for BoxGrid {
    fn default() -> Self {
        BoxGrid(CellGrid::new(CELL))
    }
}

impl BoxGrid {
    fn insert(&mut self, i: u32, x0: f32, y0: f32, x1: f32, y1: f32) {
        let (x0, y0, x1, y1) = (x0 as f64, y0 as f64, x1 as f64, y1 as f64);
        if self.0.box_cell_count(x0, y0, x1, y1) > 2500 {
            return; // a polygon kilometres across: not a building
        }
        self.0.insert_box(x0, y0, x1, y1, i);
    }
    fn around(&self, x: f32, y: f32, r: f32, out: &mut Vec<u32>) {
        out.clear();
        self.0.around(x as f64, y as f64, r as f64, |i| out.push(i));
        out.sort_unstable();
        out.dedup();
    }
}

pub(crate) type P = (f32, f32);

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
    let on = |x: P, rings: &[Vec<P>]| planar::rings_dist(x, rings) < 0.3;
    let limit = (1.0 - arcade_m / len).max(0.0);
    for rings in buildings {
        let mut ts: Vec<f32> = vec![0.0, 1.0];
        for r in rings {
            for i in 0..r.len() {
                if let Some(t) = planar::hit(p, q, r[i], r[(i + 1) % r.len()]) {
                    ts.push(t.clamp(0.0, 1.0));
                }
            }
        }
        ts.sort_by(f32::total_cmp);
        let (pin, qin, pon, qon) = (planar::in_rings(p, rings), planar::in_rings(q, rings), on(p, rings), on(q, rings));
        // the pieces between the outline's crossings: (inside the building, clearly outside it), judged at points
        // every 25 cm along each (its deepest point counts: a line that skims along a wall a little inside it, or
        // leaves the building from a point inside, is inside), leaving out the half metre next to an end on the
        // outline (a door a few centimetres off it)
        let mut pieces: Vec<(bool, bool)> = Vec::new();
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
            let mut ts: Vec<f32> = Vec::new();
            let steps = (((b - a) * len) / 0.25).ceil().max(1.0) as usize;
            ts.extend((0..=steps).map(|k| a + (b - a) * k as f32 / steps as f32));
            for end in [(0.0f32, pon), (1.0, qon)].into_iter().filter(|e| e.1).map(|e| e.0) {
                for k in 0..=12 {
                    let t = if end == 0.0 { k as f32 * 0.05 / len } else { 1.0 - k as f32 * 0.05 / len };
                    if t >= a && t <= b {
                        ts.push(t);
                    }
                }
            }
            let mut deep = 0f32;
            for t in ts {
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
            continue;
        }
        if pieces.iter().any(|x| x.0) {
            return true;
        }
    }
    false
}

/// Planar rings of all buildings (outline first, then courtyards), with a grid for lookups.
struct Plan {
    rings: Vec<Vec<Vec<P>>>,
    grid: BoxGrid,
}

impl Plan {
    fn from_rings(rings: Vec<Vec<Vec<P>>>) -> Self {
        let mut grid = BoxGrid::default();
        for (i, r) in rings.iter().enumerate() {
            let (mut x0, mut y0, mut x1, mut y1) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
            for &(x, y) in &r[0] {
                x0 = x0.min(x);
                y0 = y0.min(y);
                x1 = x1.max(x);
                y1 = y1.max(y);
            }
            grid.insert(i as u32, x0, y0, x1, y1);
        }
        Plan { rings, grid }
    }
    fn new(raw: &BuildingsRaw) -> Self {
        // the outlines as `Doors` stores them (1e-6° from the first point), so that what is found through a building
        // here is what the server finds
        let rings: Vec<Vec<Vec<P>>> = raw
            .buildings
            .par_iter()
            .map(|b| {
                let o = b.outer[0];
                let q = |p: &LatLon| LatLon { lat: o.lat + ((p.lat - o.lat) as f64 / 10.0).round() as i32 * 10, lon: o.lon + ((p.lon - o.lon) as f64 / 10.0).round() as i32 * 10 }.xy();
                std::iter::once(&b.outer).chain(b.holes.iter()).map(|r| r.iter().map(q).collect()).collect()
            })
            .collect();
        Self::from_rings(rings)
    }
    fn from_tile(recs: &[TileRecord]) -> Self {
        let rings: Vec<Vec<Vec<P>>> = recs
            .par_iter()
            .map(|rec| {
                let o = rec.origin;
                rec.packed_ring
                    .split(|d| *d == RING_BREAK)
                    .map(|ring| ring.iter().map(|d| LatLon { lat: o.lat + d[0] as i32 * 10, lon: o.lon + d[1] as i32 * 10 }.xy()).collect())
                    .collect()
            })
            .collect();
        Self::from_rings(rings)
    }
    fn in_any_but(&self, p: P, own: u32, scratch: &mut Vec<u32>) -> bool {
        self.grid.around(p.0, p.1, 0.0, scratch);
        scratch.iter().any(|&b| b != own && planar::in_rings(p, &self.rings[b as usize]))
    }
    fn through(&self, p: P, q: P, arcade_m: f32, scratch: &mut Vec<u32>) -> bool {
        let (mx, my) = ((p.0 + q.0) / 2.0, (p.1 + q.1) / 2.0);
        let half = ((p.0 - q.0).powi(2) + (p.1 - q.1).powi(2)).sqrt() / 2.0;
        self.grid.around(mx, my, half + 1.0, scratch);
        through_building(p, q, arcade_m, scratch.iter().map(|&b| self.rings[b as usize].as_slice()))
    }
}

/// Railway tracks on the ground, segment by segment, for the "never across the tracks" rule.
struct Rails {
    segs: Vec<(P, P)>,
    grid: BoxGrid,
}

impl Rails {
    fn from_segs(segs: Vec<(P, P)>) -> Self {
        let mut grid = BoxGrid::default();
        for (i, (a, b)) in segs.iter().enumerate() {
            grid.insert(i as u32, a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1));
        }
        Rails { segs, grid }
    }
    fn new(x: &OsmExtract) -> Self {
        let mut segs = Vec::new();
        for c in x.carriageways.iter().filter(|c| c.kind == CarriagewayKind::RailTrack && !c.off_ground) {
            let g = &x.carriageway_geom[c.geom_off as usize..c.geom_off as usize + c.geom_len as usize];
            for w in g.windows(2) {
                segs.push((w[0].xy(), w[1].xy()));
            }
        }
        Self::from_segs(segs)
    }
    /// Does p–q touch or cross a track on the ground, however short it is?
    fn cuts(&self, p: P, q: P, scratch: &mut Vec<u32>) -> bool {
        let (mx, my) = ((p.0 + q.0) / 2.0, (p.1 + q.1) / 2.0);
        let half = ((p.0 - q.0).powi(2) + (p.1 - q.1).powi(2)).sqrt() / 2.0;
        self.grid.around(mx, my, half + 1.0, scratch);
        scratch.iter().any(|&s| {
            let (u, v) = self.segs[s as usize];
            planar::hit(p, q, u, v).is_some()
        })
    }
}

/// Points on the building's outline facing the open, nearest to `q` first (within 12 m, at most four, 3 m apart).
fn facade_points(plan: &Plan, b: u32, q: P, scratch: &mut Vec<u32>) -> Vec<P> {
    let rings = &plan.rings[b as usize];
    let ring = &rings[0];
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
    let mut out: Vec<P> = Vec::new();
    for (d, at, probe, (nx, ny)) in opts {
        if d > 12.0 || out.len() == 4 {
            break;
        }
        let sides: Vec<P> = [(probe.0 + nx, probe.1 + ny), (probe.0 - nx, probe.1 - ny)].into_iter().filter(|o| !planar::in_rings(*o, rings)).collect();
        if sides.len() == 1 && !plan.in_any_but(sides[0], b, scratch) && out.iter().all(|o| ((o.0 - at.0).powi(2) + (o.1 - at.1).powi(2)).sqrt() >= 3.0) {
            out.push(at);
        }
    }
    out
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
fn attach_door(router: &impl Snapper, plan: &Plan, rails: &Rails, pos: LatLon, scratch: &mut Vec<u32>) -> Vec<DoorAttach> {
    let g = router.graph();
    let opts = SnapOptions { max_dist_m: ATTACH_MAX_M, level: Some(0), profile: None, exclude_kinds: NO_STEP };
    let p = pos.xy();
    // (weight as before carriageways were seen, weight with them, the way out)
    let mut out: Vec<(f32, f32, DoorAttach)> = Vec::new();
    for s in router.snap_candidates(pos, &opts, 32) {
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
        if out.iter().any(|(_, _, a)| a.edge == s.edge || g.edge_way.get(a.edge as usize).copied() == way || router.snap_at(a.edge, a.frac()).pos.dist_m(&s.pos) < 1.0) {
            continue;
        }
        let q = s.pos.xy();
        if rails.cuts(p, q, scratch) {
            continue;
        }
        let wall = plan.through(p, q, if ed.flags & EF_COVERED != 0 { 5.0 } else { 0.0 }, scratch);
        let crosses = crosses_carriageway_with(router, pos, s.pos, s.edge);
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

pub fn build(raw: &BuildingsRaw, register: &[Address], router: &WalkRouter, extract: &OsmExtract) -> (Doors, DoorStats) {
    let plan = Plan::new(raw);
    let rails = Rails::new(extract);
    let mut st = DoorStats { buildings: raw.len(), osm_doors: raw.entrances.len(), ..Default::default() };
    let mut doors: Vec<DoorTmp> =
        raw.entrances.iter().map(|e| DoorTmp { building: e.building, pos: e.pos, kind: e.kind, wheelchair: e.wheelchair, addr: e.addr.clone() }).collect();
    let mut has_door = vec![false; raw.len()];
    for e in &raw.entrances {
        has_door[e.building as usize] = true;
    }

    // ---- join the mapped doors to the network
    let mut attach: Vec<Vec<DoorAttach>> = doors.par_iter().map_init(Vec::new, |scratch, d| attach_door(router, &plan, &rails, d.pos, scratch)).collect();

    // ---- register points of buildings without a mapped door: on the nearest wall facing the open that has a way
    // out not through a building (of the nearest four), else on the nearest
    let placed: Vec<Option<(u32, P, &str, Vec<DoorAttach>)>> = register
        .par_iter()
        .map_init(Vec::new, |scratch, a| {
            let q = a.pos.xy();
            plan.grid.around(q.0, q.1, 8.0, scratch);
            let mut owner: Option<(u8, f32, u32)> = None;
            for &b in scratch.iter() {
                let r = &plan.rings[b as usize];
                let c = if planar::in_rings(q, r) { (0u8, 0.0, b) } else { (1u8, planar::rings_dist(q, r), b) };
                if owner.is_none_or(|o| (c.0, c.1) < (o.0, o.1)) {
                    owner = Some(c);
                }
            }
            let (out, d, b) = owner?;
            if (out == 1 && d > 8.0) || has_door[b as usize] {
                return None;
            }
            let mut s2 = Vec::new();
            let mut first: Option<(P, Vec<DoorAttach>)> = None;
            for at in facade_points(&plan, b, q, &mut s2) {
                let ways = attach_door(router, &plan, &rails, LatLon::from_xy(at.0, at.1), &mut s2);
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
        if let Some(&i) = list.iter().find(|&&i| {
            let p = doors[i].pos.xy();
            ((p.0 - at.0).powi(2) + (p.1 - at.1).powi(2)).sqrt() < 2.0
        }) {
            doors[i].addr = merge_addr(&doors[i].addr, label);
            continue;
        }
        list.push(doors.len());
        doors.push(DoorTmp { building: b, pos: LatLon::from_xy(at.0, at.1), kind: DoorKind::Address, wheelchair: DOOR_WC_UNKNOWN, addr: label.to_string() });
        attach.push(ways);
        st.register_doors += 1;
    }
    st.unattached = attach.iter().filter(|a| a.is_empty()).count();
    st.through_only = attach.iter().filter(|a| !a.is_empty() && a.iter().all(|x| x.through())).count();

    // ---- whether each door looks onto its address's street
    let facing: Vec<u8> = doors.par_iter().map_init(Vec::new, |scratch, d| faces(router, &plan, d.pos, &d.addr, scratch)).collect();

    // ---- every building, with its doors (if any)
    let mut by_bld: Vec<Vec<usize>> = vec![Vec::new(); raw.len()];
    for (i, d) in doors.iter().enumerate() {
        by_bld[d.building as usize].push(i);
    }
    let mut out = Doors::default();
    for (b, bl) in raw.buildings.iter().enumerate() {
        let ds = &by_bld[b];
        let rings: Vec<&[LatLon]> = std::iter::once(bl.outer.as_slice()).chain(bl.holes.iter().map(|h| h.as_slice())).collect();
        let Some(packed) = Doors::pack_rings(bl.outer[0], &rings).filter(|r| r.len() <= u16::MAX as usize && ds.len() <= u16::MAX as usize) else { continue };
        let ring_off = u32::try_from(out.ring.len()).expect("Doors::ring exceeds u32::MAX");
        let door_off = u32::try_from(out.doors.len()).expect("Doors::doors exceeds u32::MAX");
        out.buildings.push(DoorBuilding { origin: bl.outer[0], ring_off, ring_len: packed.len() as u16, door_off, door_len: ds.len() as u16 });
        out.ring.extend_from_slice(&packed);
        for &i in ds {
            let (d, a) = (&doors[i], &attach[i]);
            let addr = &d.addr[..d.addr.floor_char_boundary(u16::MAX as usize)];
            let addr_off = u32::try_from(out.addr.len()).expect("Doors::addr exceeds 4 GiB");
            let attach_off = u32::try_from(out.attach.len()).expect("Doors::attach exceeds u32::MAX");
            let attach_len = u8::try_from(a.len()).expect("door attachments exceed u8::MAX");
            out.doors.push(Door {
                pos: d.pos,
                kind: d.kind,
                wheelchair: d.wheelchair,
                faces: facing[i],
                addr_off,
                addr_len: addr.len() as u16,
                attach_off,
                attach_len,
                pad: [0; 2],
            });
            out.addr.push_str(addr);
            out.attach.extend_from_slice(a);
        }
    }
    out.graph = graph_fingerprint(router.graph());
    for c in extract.carriageways.iter().filter(|c| c.kind == CarriagewayKind::RailTrack && !c.off_ground) {
        let g = &extract.carriageway_geom[c.geom_off as usize..c.geom_off as usize + c.geom_len as usize];
        out.rails.extend(g.windows(2).map(|w| [w[0], w[1]]));
    }
    (out, st)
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

fn write_finished_building(w: &mut impl Write, b: &FinishedBuilding) -> Result<()> {
    w.write_all(&b.seq.to_le_bytes())?;
    w.write_all(&b.origin.lat.to_le_bytes())?;
    w.write_all(&b.origin.lon.to_le_bytes())?;
    let rlen = u16::try_from(b.packed_ring.len()).context("ring exceeds u16::MAX")?;
    w.write_all(&rlen.to_le_bytes())?;
    for &[x, y] in &b.packed_ring {
        w.write_all(&x.to_le_bytes())?;
        w.write_all(&y.to_le_bytes())?;
    }
    let dlen = u16::try_from(b.doors.len()).context("building doors exceed u16::MAX")?;
    w.write_all(&dlen.to_le_bytes())?;
    for d in &b.doors {
        w.write_all(&d.pos.lat.to_le_bytes())?;
        w.write_all(&d.pos.lon.to_le_bytes())?;
        w.write_all(&[d.kind as u8, d.wheelchair, d.faces, u8::try_from(d.attach.len()).context("attach exceeds u8::MAX")?])?;
        let addr = &d.addr[..d.addr.floor_char_boundary(u16::MAX as usize)];
        w.write_all(&(addr.len() as u16).to_le_bytes())?;
        w.write_all(addr.as_bytes())?;
        for a in &d.attach {
            w.write_all(&a.edge.to_le_bytes())?;
            w.write_all(&a.frac_q.to_le_bytes())?;
            w.write_all(&a.dist_dm.to_le_bytes())?;
        }
    }
    Ok(())
}

fn read_finished_building(r: &mut impl Read) -> Result<Option<FinishedBuilding>> {
    let mut head = [0u8; 14];
    let mut filled = 0;
    while filled < 14 {
        let n = r.read(&mut head[filled..14])?;
        if n == 0 {
            if filled == 0 {
                return Ok(None);
            }
            anyhow::bail!("truncated finished doors tile file");
        }
        filled += n;
    }
    let seq = u32::from_le_bytes(head[0..4].try_into().unwrap());
    let origin = LatLon {
        lat: i32::from_le_bytes(head[4..8].try_into().unwrap()),
        lon: i32::from_le_bytes(head[8..12].try_into().unwrap()),
    };
    let rlen = u16::from_le_bytes(head[12..14].try_into().unwrap()) as usize;
    let mut rbuf = vec![0u8; rlen * 4];
    r.read_exact(&mut rbuf)?;
    let mut packed_ring = Vec::with_capacity(rlen);
    for c in rbuf.chunks_exact(4) {
        packed_ring.push([
            i16::from_le_bytes(c[0..2].try_into().unwrap()),
            i16::from_le_bytes(c[2..4].try_into().unwrap()),
        ]);
    }
    let mut dbuf = [0u8; 2];
    r.read_exact(&mut dbuf)?;
    let dlen = u16::from_le_bytes(dbuf) as usize;
    let mut doors = Vec::with_capacity(dlen);
    for _ in 0..dlen {
        let mut dh = [0u8; 14];
        r.read_exact(&mut dh)?;
        let pos = LatLon {
            lat: i32::from_le_bytes(dh[0..4].try_into().unwrap()),
            lon: i32::from_le_bytes(dh[4..8].try_into().unwrap()),
        };
        let kind = match dh[8] {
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
        };
        let wheelchair = dh[9];
        let faces = dh[10];
        let alen = dh[11] as usize;
        let slen = u16::from_le_bytes(dh[12..14].try_into().unwrap()) as usize;
        let mut sbuf = vec![0u8; slen];
        r.read_exact(&mut sbuf)?;
        let addr = String::from_utf8(sbuf).unwrap_or_default();
        let mut abuf = vec![0u8; alen * 8];
        r.read_exact(&mut abuf)?;
        let mut attach = Vec::with_capacity(alen);
        for c in abuf.chunks_exact(8) {
            attach.push(DoorAttach {
                edge: u32::from_le_bytes(c[0..4].try_into().unwrap()),
                frac_q: u16::from_le_bytes(c[4..6].try_into().unwrap()),
                dist_dm: u16::from_le_bytes(c[6..8].try_into().unwrap()),
            });
        }
        doors.push(FinishedDoor { pos, kind, wheelchair, faces, addr, attach });
    }
    Ok(Some(FinishedBuilding { seq, origin, packed_ring, doors }))
}

/// Builds [`DoorIndex`] tile by tile over a mapped [`WalkGraph`] and merges the tiles back
/// into global `(rel, way, inner)` building order, staying well under 12 GB on all of DACH
/// while reproducing whole-map [`build`] + [`DoorIndex::new`] byte for byte.
pub fn build_tiled(tiles: &mut BuildingTiles, register: &[Address], graph: &WalkGraph, extract: &OsmExtract) -> Result<(DoorIndex, DoorStats)> {
    let spec = tiles.spec;
    let tile_keys = tiles.tile_keys();
    let key_set: rustc_hash::FxHashSet<(i32, i32)> = tile_keys.iter().copied().collect();

    // Extract ground railway segments once (~24 MB on DACH).
    let mut all_rails: Vec<[LatLon; 2]> = Vec::new();
    for c in extract.carriageways.iter().filter(|c| c.kind == CarriagewayKind::RailTrack && !c.off_ground) {
        let g = &extract.carriageway_geom[c.geom_off as usize..c.geom_off as usize + c.geom_len as usize];
        all_rails.extend(g.windows(2).map(|w| [w[0], w[1]]));
    }

    // Bucket walk edges, ground rails, and register addresses into tiles in one pass each.
    // Overlap padding for edges/rails around each tile's owned buildings: building radius + 100 m
    // (spec.pad is already > 550 m, plus 120 m margin here).
    let mut tile_edges: BTreeMap<(i32, i32), Vec<u32>> = tile_keys.iter().map(|&k| (k, Vec::new())).collect();
    let mut tile_rails: BTreeMap<(i32, i32), Vec<(P, P)>> = tile_keys.iter().map(|&k| (k, Vec::new())).collect();
    let mut tile_reg: BTreeMap<(i32, i32), Vec<usize>> = tile_keys.iter().map(|&k| (k, Vec::new())).collect();

    if spec.size.is_none() {
        if let Some(v) = tile_edges.get_mut(&(0, 0)) {
            *v = (0..graph.edges.len() as u32).collect();
        }
        if let Some(v) = tile_rails.get_mut(&(0, 0)) {
            *v = all_rails.iter().map(|r| (r[0].xy(), r[1].xy())).collect();
        }
        if let Some(v) = tile_reg.get_mut(&(0, 0)) {
            *v = (0..register.len()).collect();
        }
    } else {
        let edge_spec = kante_osm::buildings::TileSpec {
            size: spec.size,
            pad: (spec.pad.0 + 15_000, spec.pad.1 + 25_000),
        };
        let mut touched = Vec::new();
        for (ei, ed) in graph.edges.iter().enumerate() {
            let pts = &graph.geom[ed.geom_off as usize..ed.geom_off as usize + ed.geom_len as usize];
            let mut bb = BBox::empty();
            for p in pts {
                bb.extend(p);
            }
            edge_spec.touched_by(&bb, &mut touched);
            for &tk in &touched {
                if let Some(v) = tile_edges.get_mut(&tk) {
                    v.push(ei as u32);
                }
            }
        }
        for r in &all_rails {
            let mut bb = BBox::empty();
            bb.extend(&r[0]);
            bb.extend(&r[1]);
            edge_spec.touched_by(&bb, &mut touched);
            let seg = (r[0].xy(), r[1].xy());
            for &tk in &touched {
                if let Some(v) = tile_rails.get_mut(&tk) {
                    v.push(seg);
                }
            }
        }
        // Register addresses within ~25 m of a tile seam go to both tiles; only the owner tile
        // of the winning building emits a door.
        let reg_spec = kante_osm::buildings::TileSpec {
            size: spec.size,
            pad: (spec.pad.0, spec.pad.1),
        };
        for (ri, a) in register.iter().enumerate() {
            let bb = BBox { min: a.pos, max: a.pos };
            reg_spec.touched_by(&bb, &mut touched);
            for &tk in &touched {
                if key_set.contains(&tk) {
                    if let Some(v) = tile_reg.get_mut(&tk) {
                        v.push(ri);
                    }
                }
            }
        }
    }

    let mut st = DoorStats::default();
    let mut out_files: Vec<TempFile> = Vec::with_capacity(tile_keys.len());

    // Process one spatial tile at a time so Plan + TileSnap stay small (~300 MB max per tile).
    for tk in tile_keys {
        let recs = tiles.take_tile(tk)?;
        let edges = tile_edges.remove(&tk).unwrap_or_default();
        let rails_segs = tile_rails.remove(&tk).unwrap_or_default();
        let reg_ids = tile_reg.remove(&tk).unwrap_or_default();
        if recs.is_empty() {
            continue;
        }

        let plan = Plan::from_tile(&recs);
        let rails = Rails::from_segs(rails_segs);
        let snap = TileSnap::build(graph, &edges);
        drop(edges);

        let mut doors: Vec<DoorTmp> = Vec::new();
        let mut has_door = vec![false; recs.len()];
        for (bi, rec) in recs.iter().enumerate() {
            if !rec.owned {
                continue;
            }
            st.buildings += 1;
            if !rec.entrances.is_empty() {
                has_door[bi] = true;
                st.osm_doors += rec.entrances.len();
                for e in &rec.entrances {
                    doors.push(DoorTmp {
                        building: bi as u32,
                        pos: e.pos,
                        kind: e.kind,
                        wheelchair: e.wheelchair,
                        addr: e.addr.clone(),
                    });
                }
            }
        }

        let mut attach: Vec<Vec<DoorAttach>> = doors
            .par_iter()
            .map_init(Vec::new, |scratch, d| attach_door(&snap, &plan, &rails, d.pos, scratch))
            .collect();

        let placed: Vec<Option<(u32, P, &str, Vec<DoorAttach>)>> = reg_ids
            .par_iter()
            .map_init(Vec::new, |scratch, &ri| {
                let a = &register[ri];
                let q = a.pos.xy();
                plan.grid.around(q.0, q.1, 8.0, scratch);
                let mut owner: Option<(u8, f32, u32)> = None;
                for &b in scratch.iter() {
                    let r = &plan.rings[b as usize];
                    let c = if planar::in_rings(q, r) { (0u8, 0.0, b) } else { (1u8, planar::rings_dist(q, r), b) };
                    if owner.is_none_or(|o| (c.0, c.1) < (o.0, o.1)) {
                        owner = Some(c);
                    }
                }
                let (out, d, b) = owner?;
                if (out == 1 && d > 8.0) || !recs[b as usize].owned || has_door[b as usize] {
                    return None;
                }
                let mut s2 = Vec::new();
                let mut first: Option<(P, Vec<DoorAttach>)> = None;
                for at in facade_points(&plan, b, q, &mut s2) {
                    let ways = attach_door(&snap, &plan, &rails, LatLon::from_xy(at.0, at.1), &mut s2);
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
            if let Some(&i) = list.iter().find(|&&i| {
                let p = doors[i].pos.xy();
                ((p.0 - at.0).powi(2) + (p.1 - at.1).powi(2)).sqrt() < 2.0
            }) {
                doors[i].addr = merge_addr(&doors[i].addr, label);
                continue;
            }
            list.push(doors.len());
            doors.push(DoorTmp { building: b, pos: LatLon::from_xy(at.0, at.1), kind: DoorKind::Address, wheelchair: DOOR_WC_UNKNOWN, addr: label.to_string() });
            attach.push(ways);
            st.register_doors += 1;
        }
        st.unattached += attach.iter().filter(|a| a.is_empty()).count();
        st.through_only += attach.iter().filter(|a| !a.is_empty() && a.iter().all(|x| x.through())).count();

        let facing: Vec<u8> = doors.par_iter().map_init(Vec::new, |scratch, d| faces(&snap, &plan, d.pos, &d.addr, scratch)).collect();
        drop((plan, rails, snap));

        let mut by_bld: Vec<Vec<usize>> = vec![Vec::new(); recs.len()];
        for (i, d) in doors.iter().enumerate() {
            by_bld[d.building as usize].push(i);
        }

        let (tmp, f) = TempFile::new(&format!("doors_{}_{}", tk.0, tk.1))?;
        let mut w = BufWriter::with_capacity(256 << 10, f);
        for (bi, rec) in recs.into_iter().enumerate() {
            if !rec.owned {
                continue;
            }
            let ds = &by_bld[bi];
            if ds.len() > u16::MAX as usize {
                continue;
            }
            let finished_doors: Vec<FinishedDoor> = ds
                .iter()
                .map(|&i| FinishedDoor {
                    pos: doors[i].pos,
                    kind: doors[i].kind,
                    wheelchair: doors[i].wheelchair,
                    faces: facing[i],
                    addr: std::mem::take(&mut doors[i].addr),
                    attach: std::mem::take(&mut attach[i]),
                })
                .collect();
            let fb = FinishedBuilding {
                seq: rec.seq,
                origin: rec.origin,
                packed_ring: rec.packed_ring,
                doors: finished_doors,
            };
            write_finished_building(&mut w, &fb)?;
        }
        w.flush()?;
        out_files.push(tmp);
    }

    // ---- k-way merge all tile outputs back into global `seq` order directly into `Doors`
    let mut out = Doors { graph: graph_fingerprint(graph), ..Doors::default() };
    let mut grid_entries: Vec<([i32; 2], u32)> = Vec::new();
    {
        let mut readers: Vec<BufReader<File>> = Vec::with_capacity(out_files.len());
        let mut cur: Vec<Option<FinishedBuilding>> = Vec::with_capacity(out_files.len());
        let mut heap: BinaryHeap<Reverse<(u32, usize)>> = BinaryHeap::new();
        for (i, tmp) in out_files.iter().enumerate() {
            let mut r = BufReader::with_capacity(256 << 10, File::open(tmp.path())?);
            let first = read_finished_building(&mut r)?;
            if let Some(ref b) = first {
                heap.push(Reverse((b.seq, i)));
            }
            readers.push(r);
            cur.push(first);
        }
        while let Some(Reverse((_, fi))) = heap.pop() {
            let fb = cur[fi].take().unwrap();
            if let Some(next) = read_finished_building(&mut readers[fi])? {
                heap.push(Reverse((next.seq, fi)));
                cur[fi] = Some(next);
            }
            let b_idx = u32::try_from(out.buildings.len()).context("Doors::buildings exceeds u32::MAX")?;
            let ring_off = u32::try_from(out.ring.len()).context("Doors::ring exceeds u32::MAX")?;
            let door_off = u32::try_from(out.doors.len()).context("Doors::doors exceeds u32::MAX")?;
            // Record spatial grid cells of the outer ring without allocating rings_of().
            let (mut x0, mut y0, mut x1, mut y1) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
            for &d in &fb.packed_ring {
                if d == RING_BREAK {
                    break;
                }
                let (x, y) = LatLon { lat: fb.origin.lat + d[0] as i32 * 10, lon: fb.origin.lon + d[1] as i32 * 10 }.xy();
                x0 = x0.min(x);
                y0 = y0.min(y);
                x1 = x1.max(x);
                y1 = y1.max(y);
            }
            push_box_cells(CELL, 2500, x0, y0, x1, y1, b_idx, &mut grid_entries);

            out.buildings.push(DoorBuilding {
                origin: fb.origin,
                ring_off,
                ring_len: fb.packed_ring.len() as u16,
                door_off,
                door_len: fb.doors.len() as u16,
            });
            out.ring.extend_from_slice(&fb.packed_ring);
            for d in fb.doors {
                let addr = &d.addr[..d.addr.floor_char_boundary(u16::MAX as usize)];
                let addr_off = u32::try_from(out.addr.len()).context("Doors::addr exceeds 4 GiB")?;
                let attach_off = u32::try_from(out.attach.len()).context("Doors::attach exceeds u32::MAX")?;
                let attach_len = u8::try_from(d.attach.len()).context("door attachments exceed u8::MAX")?;
                out.doors.push(Door {
                    pos: d.pos,
                    kind: d.kind,
                    wheelchair: d.wheelchair,
                    faces: d.faces,
                    addr_off,
                    addr_len: addr.len() as u16,
                    attach_off,
                    attach_len,
                    pad: [0; 2],
                });
                out.addr.push_str(addr);
                out.attach.extend_from_slice(&d.attach);
            }
        }
    }
    drop(out_files);

    out.rails = all_rails.into();
    let register_doors = out.doors.iter().filter(|d| d.kind == DoorKind::Address).count();
    grid_entries.par_sort_unstable();
    let grid = FrozenGrid::from_sorted_cells(CELL, grid_entries);

    let rails: Vec<(P, P)> = out.rails.iter().map(|r| (r[0].xy(), r[1].xy())).collect();
    let mut rail_entries: Vec<([i32; 2], u32)> = Vec::with_capacity(rails.len() * 2);
    for (i, (a, b)) in rails.iter().enumerate() {
        push_box_cells(CELL, 2500, a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1), i as u32, &mut rail_entries);
    }
    rail_entries.par_sort_unstable();
    let rail_grid = FrozenGrid::from_sorted_cells(CELL, rail_entries);

    Ok((DoorIndex { doors: out, grid, rails, rail_grid, register_doors }, st))
}

#[inline]
fn push_box_cells(size: f64, max_cells: i64, x0: f32, y0: f32, x1: f32, y1: f32, item: u32, out: &mut Vec<([i32; 2], u32)>) {
    let (x0, y0, x1, y1) = (x0 as f64, y0 as f64, x1 as f64, y1 as f64);
    if kante_core::geo::grid::box_cell_count(size, x0, y0, x1, y1) > max_cells {
        return;
    }
    let (a, b) = cell_of(size, x0, y0);
    let (c, d) = cell_of(size, x1, y1);
    for cx in a..=c {
        for cy in b..=d {
            out.push(([cx, cy], item));
        }
    }
}

// ---------------------------------------------------------------- the index

/// The items of every cell of `g` the box (x0, y0)–(x1, y1) touches, each once, in order.
fn in_box(g: &FrozenGrid<u32>, x0: f32, y0: f32, x1: f32, y1: f32) -> Vec<u32> {
    let mut out = Vec::new();
    g.for_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, |i| out.push(i));
    out.sort_unstable();
    out.dedup();
    out
}

/// All buildings and their doors by place, for queries. Kept whole in `doors.bin` and read in place.
#[derive(serde::Serialize, serde::Deserialize)]
pub struct DoorIndex {
    pub doors: Doors,
    grid: FrozenGrid<u32>,
    /// The tracks on the ground, as planar segments, and a grid of them.
    rails: Vec<(P, P)>,
    rail_grid: FrozenGrid<u32>,
    /// Doors placed from the address register.
    pub register_doors: usize,
}

impl DoorIndex {
    pub fn new(doors: Doors) -> Self {
        let mut entries: Vec<([i32; 2], u32)> = Vec::with_capacity(doors.buildings.len() * 2);
        for (b, rb) in doors.buildings.iter().enumerate() {
            let (mut x0, mut y0, mut x1, mut y1) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
            let slice = &doors.ring[rb.ring_off as usize..rb.ring_off as usize + rb.ring_len as usize];
            for &d in slice {
                if d == RING_BREAK {
                    break;
                }
                let (x, y) = LatLon { lat: rb.origin.lat + d[0] as i32 * 10, lon: rb.origin.lon + d[1] as i32 * 10 }.xy();
                x0 = x0.min(x);
                y0 = y0.min(y);
                x1 = x1.max(x);
                y1 = y1.max(y);
            }
            push_box_cells(CELL, 2500, x0, y0, x1, y1, b as u32, &mut entries);
        }
        entries.par_sort_unstable();
        let grid = FrozenGrid::from_sorted_cells(CELL, entries);

        let register_doors = doors.doors.iter().filter(|d| d.kind == DoorKind::Address).count();
        let rails: Vec<(P, P)> = doors.rails.iter().map(|r| (r[0].xy(), r[1].xy())).collect();
        let mut rail_entries: Vec<([i32; 2], u32)> = Vec::with_capacity(rails.len() * 2);
        for (i, (a, b)) in rails.iter().enumerate() {
            push_box_cells(CELL, 2500, a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1), i as u32, &mut rail_entries);
        }
        rail_entries.par_sort_unstable();
        let rail_grid = FrozenGrid::from_sorted_cells(CELL, rail_entries);
        DoorIndex { doors, grid, rails, rail_grid, register_doors }
    }
    /// Does the straight line a → b touch or cross a railway track on the ground, however short it is?
    pub fn crosses_track(&self, a: LatLon, b: LatLon) -> bool {
        let (p, q) = (a.xy(), b.xy());
        in_box(&self.rail_grid, p.0.min(q.0) - 1.0, p.1.min(q.1) - 1.0, p.0.max(q.0) + 1.0, p.1.max(q.1) + 1.0)
            .into_iter()
            .any(|s| {
                let (u, v) = self.rails[s as usize];
                planar::hit(p, q, u, v).is_some()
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
    /// The buildings `p` is inside (not in a courtyard of).
    pub fn buildings_at(&self, p: LatLon) -> Vec<u32> {
        let q = p.xy();
        let mut cand = in_box(&self.grid, q.0, q.1, q.0, q.1);
        cand.retain(|&b| planar::in_rings(q, &self.rings_xy(b)));
        cand
    }
    /// The buildings whose box is near the straight line a → b.
    pub fn buildings_near(&self, a: LatLon, b: LatLon) -> Vec<u32> {
        let (p, q) = (a.xy(), b.xy());
        in_box(&self.grid, p.0.min(q.0) - 1.0, p.1.min(q.1) - 1.0, p.0.max(q.0) + 1.0, p.1.max(q.1) + 1.0)
    }
    /// Does the straight line a → b run through a building ([`through_building`])?
    pub fn through(&self, a: LatLon, b: LatLon, arcade_m: f32) -> bool {
        self.through_except(a, b, arcade_m, u32::MAX)
    }
    /// Does the straight line a → q from inside building `b` to a door on its outline leave the building on the way
    /// (at a point every 5 cm, one more than 0.3 m outside it: across a U's open side, round a corner, or through a
    /// jog in its wall)?
    pub fn leaves(&self, a: LatLon, q: LatLon, b: u32) -> bool {
        let (p, q) = (a.xy(), q.xy());
        let len = ((q.0 - p.0).powi(2) + (q.1 - p.1).powi(2)).sqrt().max(1e-3);
        let rings = self.rings_xy(b);
        let steps = (len / 0.05).ceil() as usize;
        (0..=steps).map(|k| (k as f32 * 0.05).min(len) / len).any(|t| {
            let x = (p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t);
            !planar::in_rings(x, &rings) && planar::rings_dist(x, &rings) > 0.3
        })
    }
    /// [`DoorIndex::through`], leaving building `skip` out.
    pub fn through_except(&self, a: LatLon, b: LatLon, arcade_m: f32, skip: u32) -> bool {
        let (p, q) = (a.xy(), b.xy());
        let mut near = in_box(&self.grid, p.0.min(q.0) - 1.0, p.1.min(q.1) - 1.0, p.0.max(q.0) + 1.0, p.1.max(q.1) + 1.0);
        near.retain(|&x| x != skip);
        let rings: Vec<Vec<Vec<P>>> = near.iter().map(|&b| self.rings_xy(b)).collect();
        through_building(p, q, arcade_m, rings.iter().map(|r| r.as_slice()))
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
            mb(d.addr.len()),
            mb(self.grid.heap_bytes()),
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
        let (d, st) = build(&b, &reg, &r, &x);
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
        let _b1 = w.building(-8.0, 2.0, 12.0, 20.0);
        // Building just east of seam with back door blocked by b1
        let b2 = w.building(15.0, 0.0, 35.0, 18.0);
        w.door(b2, 25.0, 0.0, DoorKind::Yes, DOOR_WC_UNKNOWN);
        let _b3 = w.building(40.0, 40.0, 60.0, 55.0);
        let (router, extract, raw) = w.router();
        let reg = vec![
            Address { pos: pt(2.0, 10.0), label: "Seamstrasse 1".into() },
            Address { pos: pt(50.0, 45.0), label: "Bahnweg 9".into() },
        ];
        let (whole_doors, whole_st) = build(&raw, &reg, &router, &extract);
        let whole_ix = DoorIndex::new(whole_doors);

        // Tiny ~50 m tiles with 250 m overlap so the seam cuts right between and across buildings.
        let spec = kante_osm::buildings::TileSpec { size: Some((5_000, 7_000)), pad: (25_000, 35_000) };
        let mut tiles = kante_osm::buildings::BuildingTiles::from_raw(&raw, spec).unwrap();
        assert!(tiles.tile_keys().len() >= 2, "expected buildings to span multiple tiles");
        let (tiled_ix, tiled_st) = build_tiled(&mut tiles, &reg, router.graph(), &extract).unwrap();

        assert_eq!(tiled_st.buildings, whole_st.buildings);
        assert_eq!(tiled_st.osm_doors, whole_st.osm_doors);
        assert_eq!(tiled_st.register_doors, whole_st.register_doors);
        assert_eq!(tiled_st.unattached, whole_st.unattached);
        assert_eq!(tiled_st.through_only, whole_st.through_only);
        let dir = std::env::temp_dir().join(format!("kante-doors-tiled-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p_whole = dir.join("whole.bin");
        let p_tiled = dir.join("tiled.bin");
        kante_core::io::save(&p_whole, DOORS_SCHEMA, &whole_ix).unwrap();
        kante_core::io::save(&p_tiled, DOORS_SCHEMA, &tiled_ix).unwrap();
        assert_eq!(std::fs::read(&p_tiled).unwrap(), std::fs::read(&p_whole).unwrap());
        std::fs::remove_dir_all(&dir).ok();
    }
}
