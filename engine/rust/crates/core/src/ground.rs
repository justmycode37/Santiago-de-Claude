//! Where only a part of the data is loaded (in a browser or on a phone): adaptive tile index (`TileIndex`)
//! and lock-free tracking of loaded walk tiles (`w/{id}`) and detail tiles (`d/{id}`).

use crate::geo::{BBox, LatLon};
use rustc_hash::FxHashMap;
use std::collections::BTreeSet;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::Relaxed};
use std::sync::Mutex;

/// A square of the map: its column, row and side in metres.
pub type Cell = (i32, i32, i32);
/// Towns are cut into smaller squares (down to 500 m) than the country around them.
pub const SIDES: [i32; 5] = [8000, 4000, 2000, 1000, 500];

/// Global IDs encode `(tile_id: u16) << 16 | (local_id: u16)`.
#[inline]
pub const fn tile_id(global: u32) -> u16 {
    (global >> 16) as u16
}
#[inline]
pub const fn local_id(global: u32) -> u16 {
    (global & 0xFFFF) as u16
}
#[inline]
pub const fn make_global(tile: u16, local: u16) -> u32 {
    ((tile as u32) << 16) | (local as u32)
}

#[inline]
pub fn walk_file(id: u16) -> String {
    format!("w/{id}")
}
#[inline]
pub fn detail_file(id: u16) -> String {
    format!("d/{id}")
}

#[inline]
fn at(p: LatLon, side: i32) -> (i32, i32) {
    let (x, y) = p.xy();
    ((x / side as f32).floor() as i32, (y / side as f32).floor() as i32)
}
pub fn cells(b: &BBox, side: i32) -> impl Iterator<Item = Cell> {
    let ((x, y), (u, v)) = (at(b.min, side), at(b.max, side));
    (x..=u).flat_map(move |i| (y..=v).map(move |j| (i, j, side)))
}

/// Adaptive quadtree directory mapping coordinates and boxes to dense `u16` tile IDs.
#[derive(Default)]
pub struct TileIndex {
    pub cells: Vec<Cell>,
    by_cell: FxHashMap<Cell, u16>,
    /// Which of `SIDES` actually appear in `cells` (avoids unnecessary lookups).
    present_sides: Vec<i32>,
}

impl TileIndex {
    pub fn new(cells: Vec<Cell>) -> Self {
        assert!(cells.len() <= u16::MAX as usize, "too many tiles ({}) for u16 IDs", cells.len());
        let mut by_cell = FxHashMap::with_capacity_and_hasher(cells.len(), Default::default());
        let mut present_sides = Vec::new();
        for (i, &c) in cells.iter().enumerate() {
            by_cell.insert(c, i as u16);
            if !present_sides.contains(&c.2) {
                present_sides.push(c.2);
            }
        }
        present_sides.sort_unstable_by(|a, b| b.cmp(a));
        TileIndex { cells, by_cell, present_sides }
    }
    #[inline]
    pub fn len(&self) -> usize {
        self.cells.len()
    }
    #[inline]
    pub fn is_empty(&self) -> bool {
        self.cells.is_empty()
    }
    /// The unique leaf tile containing `p`, if covered.
    #[inline]
    pub fn tile_of(&self, p: LatLon) -> Option<u16> {
        if p.is_none() {
            return None;
        }
        let (x, y) = p.xy();
        for &side in &self.present_sides {
            let c = ((x / side as f32).floor() as i32, (y / side as f32).floor() as i32, side);
            if let Some(&id) = self.by_cell.get(&c) {
                return Some(id);
            }
        }
        None
    }
    /// All leaf tiles intersecting `area`.
    pub fn tiles_in(&self, area: &BBox, out: &mut Vec<u16>) {
        out.clear();
        if area.min.lat > area.max.lat || area.min.lon > area.max.lon || self.present_sides.is_empty() {
            return;
        }
        let ((x0, y0), (x1, y1)) = (area.min.xy(), area.max.xy());
        for &side in &self.present_sides {
            let sf = side as f32;
            let (cx0, cy0) = ((x0 / sf).floor() as i32, (y0 / sf).floor() as i32);
            let (cx1, cy1) = ((x1 / sf).floor() as i32, (y1 / sf).floor() as i32);
            // Guard against huge boxes spanning thousands of empty cells.
            if (cx1 as i64 - cx0 as i64 + 1) * (cy1 as i64 - cy0 as i64 + 1) > 4096 {
                for (id, &(cx, cy, s)) in self.cells.iter().enumerate() {
                    if s == side && cx >= cx0 && cx <= cx1 && cy >= cy0 && cy <= cy1 {
                        out.push(id as u16);
                    }
                }
            } else {
                for cx in cx0..=cx1 {
                    for cy in cy0..=cy1 {
                        if let Some(&id) = self.by_cell.get(&(cx, cy, side)) {
                            out.push(id);
                        }
                    }
                }
            }
        }
    }
    /// Bounding box (in planar metres) of tile `id`.
    #[inline]
    pub fn cell_bbox_xy(&self, id: u16) -> (f32, f32, f32, f32) {
        let (cx, cy, side) = self.cells[id as usize];
        let s = side as f32;
        (cx as f32 * s, cy as f32 * s, (cx + 1) as f32 * s, (cy + 1) as f32 * s)
    }
}

#[derive(Default)]
pub struct Ground {
    index: TileIndex,
    have_w: Vec<AtomicBool>,
    have_d: Vec<AtomicBool>,
    used_w: Vec<AtomicU64>,
    used_d: Vec<AtomicU64>,
    question: AtomicU64,
    wants: Mutex<BTreeSet<String>>,
    /// The pieces of the map that are missing cannot be had: they are not noted, and an answer that guesses there holds.
    pub is_all: AtomicBool,
}

impl Ground {
    /// `cells`: leaf tiles with anything in them.
    pub fn new(cells: impl IntoIterator<Item = Cell>) -> Ground {
        let index = TileIndex::new(cells.into_iter().collect());
        let n = index.len();
        Ground {
            index,
            have_w: (0..n).map(|_| AtomicBool::new(false)).collect(),
            have_d: (0..n).map(|_| AtomicBool::new(false)).collect(),
            used_w: (0..n).map(|_| AtomicU64::new(0)).collect(),
            used_d: (0..n).map(|_| AtomicU64::new(0)).collect(),
            question: AtomicU64::new(1),
            wants: Mutex::new(BTreeSet::new()),
            is_all: AtomicBool::new(false),
        }
    }
    #[inline]
    pub fn index(&self) -> &TileIndex {
        &self.index
    }
    #[inline]
    pub fn next_question(&self) -> u64 {
        self.question.fetch_add(1, Relaxed) + 1
    }
    #[inline]
    pub fn current_question(&self) -> u64 {
        self.question.load(Relaxed)
    }
    #[inline]
    pub fn set_walk(&self, tid: u16, loaded: bool) {
        if let Some(slot) = self.have_w.get(tid as usize) {
            slot.store(loaded, Relaxed);
        }
    }
    #[inline]
    pub fn set_detail(&self, tid: u16, loaded: bool) {
        if let Some(slot) = self.have_d.get(tid as usize) {
            slot.store(loaded, Relaxed);
        }
    }
    #[inline]
    pub fn has_walk(&self, tid: u16) -> bool {
        self.have_w.get(tid as usize).is_some_and(|b| b.load(Relaxed))
    }
    #[inline]
    pub fn has_detail(&self, tid: u16) -> bool {
        self.have_d.get(tid as usize).is_some_and(|b| b.load(Relaxed))
    }
    #[inline]
    pub fn touch_walk(&self, tid: u16) {
        if let Some(slot) = self.used_w.get(tid as usize) {
            slot.store(self.question.load(Relaxed), Relaxed);
        }
    }
    #[inline]
    pub fn touch_detail(&self, tid: u16) {
        if let Some(slot) = self.used_d.get(tid as usize) {
            slot.store(self.question.load(Relaxed), Relaxed);
        }
    }
    #[inline]
    pub fn walk_last_used(&self, tid: u16) -> u64 {
        self.used_w.get(tid as usize).map_or(0, |s| s.load(Relaxed))
    }
    #[inline]
    pub fn detail_last_used(&self, tid: u16) -> u64 {
        self.used_d.get(tid as usize).map_or(0, |s| s.load(Relaxed))
    }
    #[inline]
    pub fn want_walk(&self, tid: u16) {
        if (tid as usize) < self.index.len() && !self.has_walk(tid) {
            self.want(walk_file(tid));
        }
    }
    #[inline]
    pub fn want_detail(&self, tid: u16) {
        if (tid as usize) < self.index.len() && !self.has_detail(tid) {
            self.want(detail_file(tid));
        }
    }
    /// Whether all walk tiles intersecting `area` are loaded; notes missing ones.
    pub fn covers_walk(&self, area: &BBox) -> bool {
        let mut ids = Vec::new();
        self.index.tiles_in(area, &mut ids);
        let mut all = true;
        for tid in ids {
            if self.has_walk(tid) {
                self.touch_walk(tid);
            } else {
                self.want(walk_file(tid));
                all = false;
            }
        }
        all
    }
    /// Whether all detail tiles intersecting `area` are loaded; notes missing ones.
    pub fn covers_detail(&self, area: &BBox) -> bool {
        let mut ids = Vec::new();
        self.index.tiles_in(area, &mut ids);
        let mut all = true;
        for tid in ids {
            if self.has_detail(tid) {
                self.touch_detail(tid);
            } else {
                self.want(detail_file(tid));
                all = false;
            }
        }
        all
    }
    /// Alias for `covers_walk` (prefetching walk network ahead of a query).
    pub fn covers(&self, area: &BBox) -> bool {
        self.covers_walk(area)
    }
    pub fn want(&self, file: String) {
        if !self.is_all.load(Relaxed) || file.starts_with("footpaths/") || file.starts_with("shapes/") {
            self.wants.lock().unwrap().insert(file);
        }
    }
    /// Whether something was missing since `take` that a trip or a walk depends on.
    /// (Not what is only shown with it: the lines, and how full it will be.)
    pub fn short(&self) -> bool {
        let is_shown_only = |w: &String| w.starts_with("shapes/") || w.starts_with("occupancy/");
        !self.wants.lock().unwrap().iter().all(is_shown_only)
    }
    pub fn take(&self) -> Vec<String> {
        std::mem::take(&mut *self.wants.lock().unwrap()).into_iter().collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notes_what_is_missing() {
        let g = Ground::new([(-1, -1, 4000), (-1, 0, 2000), (0, -1, 1000), (0, 0, 1000), (1, 1, 1000)]);
        let origin = BBox::around(LatLon::from_xy(0., 0.), 10.0);
        assert!(!g.covers_walk(&origin) && g.short());
        assert_eq!(g.take(), ["w/0", "w/1", "w/2", "w/3"]);
        assert!(!g.short());
        g.is_all.store(true, Relaxed);
        assert!(!g.covers_walk(&origin) && !g.short());
        g.want("footpaths/few".into());
        assert!(g.short());
        assert_eq!(g.take(), ["footpaths/few"]);
        g.is_all.store(false, Relaxed);
        g.want("shapes/3".into());
        g.want("occupancy/20451".into());
        assert!(!g.short() && g.take().len() == 2);
        g.set_walk(3, true);
        assert!(!g.covers_walk(&origin));
        assert_eq!(g.take(), ["w/0", "w/1", "w/2"]);
        assert!(g.covers_walk(&BBox::around(LatLon::from_xy(90_000., 0.), 10.0)) && g.covers_walk(&BBox::empty()) && !g.short());
    }
}
