//! Sparse two-level tiled grid over edge geometry: nearest-edge snapping and box queries.
//!
//! Each cell (fixed [`CELL_M`] conformal metres, grouped into `8 × 8` tiles in a
//! [`TiledGrid`]) lists the edges whose polyline passes through it (exact
//! rasterisation, so a ring search may stop as soon as the best hit is closer
//! than the next ring). Because the cell size is fixed and only populated tiles
//! are stored (grouped by latitude row), snap latency, cell density, and
//! resident memory for a region do not depend on how large the total bounding
//! box is.

use crate::net::{class_cost, lvl0, C_ROUGH, C_WC_BLOCK, C_X};
use crate::SnapOptions;
use kante_core::geo::grid::{cell_of, pack_cell_key, TiledGrid};
use kante_core::geo::{conformal, planar};
use kante_core::*;
use rayon::prelude::*;

/// Fixed cell size in conformal metres (`64 m` in Switzerland, `55.6 m` in Hamburg, `53.6 m` in Flensburg).
const CELL_M: f64 = 64.0;
/// Segments spanning more than this in latitude (~1.1 km) are subdivided during
/// rasterisation so conformal chord curvature stays below 0.04 m (< raster eps).
const MAX_SEG_DLAT: i32 = 100_000;
/// Minimum rasterisation / pruning margin in conformal units (> 0.04 m chord sagitta).
const RASTER_MIN_EPS: f64 = 0.1;

#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct Grid {
    tiled: TiledGrid<u32>,
}

/// Class of an edge irrespective of direction, for "can this walker use it".
fn edge_class(ed: &WalkEdge) -> u8 {
    let mut c = ed.kind as u8;
    if ed.flags & EF_WHEELCHAIR_NO != 0 {
        c |= C_WC_BLOCK;
    }
    if ed.flags & EF_ROUGH != 0 {
        c |= C_ROUGH;
    }
    if (ed.kind == EdgeKind::Steps && ed.flags & EF_RAMP != 0) || (matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) && ed.flags & EF_HAS_SIDEWALK != 0) {
        c |= C_X;
    }
    c
}

/// Edges on a crumb of the step-free network: usable in themselves, but cut
/// off from everything else by stairs (a landing between two flights, the
/// few metres of path between two staircases). One bit per edge.
#[derive(Default, serde::Serialize, serde::Deserialize)]
pub(crate) struct Crumbs {
    bits: kante_core::flat::Arr<u64>,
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
    if let Some(p) = &opts.profile {
        if class_cost(edge_class(ed), p).is_none() {
            return false;
        }
        if (p.wheelchair || p.stairs == StairsPref::Never) && crumbs.contains(e) {
            return false;
        }
    }
    true
}

impl Grid {
    pub fn build(g: &WalkGraph) -> Grid {
        if g.edges.is_empty() {
            return Grid { tiled: TiledGrid::empty(CELL_M) };
        }
        assert!(g.edges.len() < u32::MAX as usize, "walk graph edge count exceeds u32::MAX");
        assert!(g.geom.len() <= u32::MAX as usize, "walk graph geometry exceeds WalkEdge.geom_off u32 limit");
        const CHUNK: usize = 4096;
        let eps = (CELL_M * 1e-3).max(RASTER_MIN_EPS);
        let chunks: Vec<Vec<(u64, u32)>> = g
            .edges
            .par_chunks(CHUNK)
            .enumerate()
            .map(|(ci, es)| {
                let mut out: Vec<(u64, u32)> = Vec::with_capacity(es.len() * 2);
                let mut tmp: Vec<u64> = Vec::new();
                for (j, ed) in es.iter().enumerate() {
                    let e = (ci * CHUNK + j) as u32;
                    let pts = &g.geom[ed.geom_off as usize..ed.geom_off as usize + ed.geom_len as usize];
                    tmp.clear();
                    raster_poly(CELL_M, eps, pts, &mut tmp);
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
        // Sorting by (cell_key, edge_id) groups by tile/cell and orders edge ids ascending within each cell.
        entries.par_sort_unstable();
        Grid { tiled: TiledGrid::from_sorted_packed(CELL_M, entries) }
    }

    pub fn heap_bytes(&self) -> usize {
        self.tiled.byte_size()
    }
    pub fn cell_m(&self) -> f32 {
        self.tiled.cell_size() as f32
    }
    pub fn cells(&self) -> usize {
        self.tiled.cells()
    }
    pub fn entries(&self) -> usize {
        self.tiled.entries()
    }

    /// Up to `k` nearest distinct allowed edges, nearest first, into `out`.
    /// `skip`: edges never taken (the islands, for [`crate::WalkRouter::snap_mainland`]).
    #[allow(clippy::too_many_arguments)]
    pub fn nearest(&self, g: &WalkGraph, crumbs: &Crumbs, skip: Option<&Crumbs>, p: LatLon, opts: &SnapOptions, k: usize, out: &mut Vec<Snap>) {
        out.clear();
        if k == 0 || self.tiled.is_empty() || !(opts.max_dist_m >= 0.0) {
            return;
        }
        let cell = self.tiled.cell_size();
        let inv = 1.0 / cell;
        let (min_cx, max_cx, min_cy, max_cy) = self.tiled.bounds();
        let (px, py) = conformal::xy(p);
        let (fx, fy) = (px * inv, py * inv);
        let (pcx, pcy) = (fx.floor() as i32, fy.floor() as i32);
        // Distance from p to the border of its own lattice cell (in conformal units).
        let (rx, ry) = (fx - pcx as f64, fy - pcy as f64);
        let border = rx.min(1.0 - rx).min(ry).min(1.0 - ry).max(0.0) * cell;
        // metres around p
        let frame = LocalFrame::new(p);
        // Upper bound on conformal units per true metre across the search disc at p's latitude.
        let scale = conformal::scale_bound(p, opts.max_dist_m as f64);
        let eps = RASTER_MIN_EPS;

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
                break; // the ring encloses the whole grid
            }
            if x1 < min_cx || y1 < min_cy || x0 > max_cx || y0 > max_cy {
                continue; // p lies outside the grid; a later ring may reach it
            }
            let mut cy = y0.max(min_cy);
            let cy_end = y1.min(max_cy);
            let cx_end = x1.min(max_cx);
            while cy <= cy_end {
                let edge_row = cy == y0 || cy == y1;
                let mut cx = x0.max(min_cx);
                let step = if edge_row { 1 } else { (2 * r).max(1) };
                // On interior rows only the two end cells belong to the ring.
                if !edge_row && cx != x0 {
                    cx = x1;
                }
                while cx <= cx_end {
                    // Exact distance from p to this cell's rectangle (in conformal units).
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
                            let ed = &g.edges[e as usize];
                            if !edge_allowed(e, ed, opts, crumbs) || skip.is_some_and(|s| s.contains(e)) {
                                continue;
                            }
                            if let Some(s) = project(g, e, ed, &frame, bound) {
                                if out.iter().any(|o| o.edge == e) {
                                    continue;
                                }
                                let at = out.partition_point(|o| o.dist_m < s.dist_m || (o.dist_m == s.dist_m && o.edge < s.edge));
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
    }

    /// Edges whose geometry intersects `bbox`, ascending.
    pub fn edges_in(&self, g: &WalkGraph, bbox: &BBox) -> Vec<u32> {
        let mut out = Vec::new();
        if self.tiled.is_empty() || bbox.min.lat > bbox.max.lat || bbox.min.lon > bbox.max.lon {
            return out;
        }
        let cell = self.tiled.cell_size();
        let eps = (cell * 1e-3).max(RASTER_MIN_EPS);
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
                // Cell entirely inside the box (even allowing for raster margin): everything in it intersects.
                out.extend_from_slice(items);
            } else {
                out.extend(items.iter().copied().filter(|&e| geom_hits_box(g.edge_geom(e), bbox)));
            }
        });
        out.sort_unstable();
        out.dedup();
        out
    }
}

/// Packed [`TiledGrid`] cell keys touched by a polyline (may contain duplicates).
fn raster_poly(cell: f64, eps: f64, pts: &[LatLon], out: &mut Vec<u64>) {
    let Some(&first) = pts.first() else { return };
    if pts.len() == 1 {
        let (ax, ay) = conformal::xy(first);
        let (cx, cy) = cell_of(cell, ax, ay);
        out.push(pack_cell_key(cx, cy));
        return;
    }
    for w in pts.windows(2) {
        raster_seg(cell, eps, w[0], w[1], out);
    }
}

fn raster_seg(cell: f64, eps: f64, a: LatLon, b: LatLon, out: &mut Vec<u64>) {
    if (a.lat as i64 - b.lat as i64).abs() > MAX_SEG_DLAT as i64 {
        let mid = LatLon {
            lat: ((a.lat as i64 + b.lat as i64) / 2) as i32,
            lon: ((a.lon as i64 + b.lon as i64) / 2) as i32,
        };
        raster_seg(cell, eps, a, mid, out);
        raster_seg(cell, eps, mid, b, out);
        return;
    }
    let (ax, ay) = conformal::xy(a);
    let (bx, by) = conformal::xy(b);
    let (cx0, cy0) = cell_of(cell, ax.min(bx) - eps, ay.min(by) - eps);
    let (cx1, cy1) = cell_of(cell, ax.max(bx) + eps, ay.max(by) + eps);
    // An east-west (or zero-length) segment has no slope: it lies within eps of every row it touches.
    if cx0 == cx1 || cy0 == cy1 || ay == by {
        for cy in cy0..=cy1 {
            for cx in cx0..=cx1 {
                out.push(pack_cell_key(cx, cy));
            }
        }
    } else {
        // Row by row: the x-extent of the segment inside the row's slab.
        let (ymin, ymax) = (ay.min(by), ay.max(by));
        let slope = (bx - ax) / (by - ay);
        for cy in cy0..=cy1 {
            let ylo = (cy as f64 * cell - eps).max(ymin);
            let yhi = ((cy + 1) as f64 * cell + eps).min(ymax);
            let xa = ax + (ylo - ay) * slope;
            let xb = ax + (yhi - ay) * slope;
            let lo = cell_of(cell, xa.min(xb) - eps, ylo).0.max(cx0);
            let hi = cell_of(cell, xa.max(xb) + eps, yhi).0.min(cx1);
            for cx in lo..=hi {
                out.push(pack_cell_key(cx, cy));
            }
        }
    }
}

/// Project `p` onto edge `e`; `None` if farther than `bound` metres.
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
    // Fraction of the polyline length up to the projected point.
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
    if pts.iter().any(|p| b.contains(p)) {
        return true;
    }
    pts.windows(2).any(|w| seg_hits_box(&w[0], &w[1], b))
}

/// Liang–Barsky: does segment a–b pass through the box (neither end inside)?
fn seg_hits_box(a: &LatLon, b: &LatLon, bx: &BBox) -> bool {
    let (x0, y0) = (a.lon as f64, a.lat as f64);
    let (dx, dy) = (b.lon as f64 - x0, b.lat as f64 - y0);
    let (mut t0, mut t1) = (0f64, 1f64);
    for (p, q) in [
        (-dx, x0 - bx.min.lon as f64),
        (dx, bx.max.lon as f64 - x0),
        (-dy, y0 - bx.min.lat as f64),
        (dy, bx.max.lat as f64 - y0),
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
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn raster_east_west_on_a_row_boundary() {
        // 10 conformal-metre cells around Hamburg latitude (53.55°N), aligned to cell boundaries.
        let cell = 10.0;
        let (rx, ry) = conformal::xy(LatLon::from_deg(53.55, 10.0));
        let (bx, by) = ((rx / cell).floor() * cell, (ry / cell).floor() * cell);
        let (cx0, cy0) = cell_of(cell, bx + 0.5, by + 0.5);
        let ll = |x: f64, y: f64| conformal::ll(bx + x, by + y);
        let mut out = Vec::new();
        // Exactly on the boundary between rows cy0+1 and cy0+2, across columns cx0+1 and cx0+2.
        raster_poly(cell, 0.1, &[ll(15.0, 20.0), ll(25.0, 20.0)], &mut out);
        for (dcx, dcy) in [(1, 1), (2, 1), (1, 2), (2, 2)] {
            let k = pack_cell_key(cx0 + dcx, cy0 + dcy);
            assert!(out.contains(&k), "cell ({}, {}) missing", cx0 + dcx, cy0 + dcy);
        }
        // A zero-length segment on a cell corner.
        out.clear();
        raster_poly(cell, 0.1, &[ll(20.0, 20.0), ll(20.0, 20.0)], &mut out);
        assert!(out.contains(&pack_cell_key(cx0 + 2, cy0 + 2)));
    }
}
