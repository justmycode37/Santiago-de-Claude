//! Where only a part of the data is loaded (in a browser): which part, and what an answer still needs.
//!
//! Whatever reads a missing part notes it here and goes on with what there is. An answer made meanwhile is thrown away,
//! the noted files are loaded and the question is asked again, until nothing is missing: then the answer is the very one
//! all of the data gives.

use crate::geo::{BBox, LatLon};
use rustc_hash::FxHashSet;
use std::collections::BTreeSet;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::{Mutex, RwLock};

/// A square of the map: its column, row and side in metres.
pub type Cell = (i32, i32, i32);
/// So far ahead of a walk that comes to the edge of what is loaded.
const BEYOND_M: f32 = 250.0;
/// Towns are cut into smaller squares than the country around them.
pub const SIDES: [i32; 4] = [8000, 4000, 2000, 1000];

fn at(p: LatLon, side: i32) -> (i32, i32) {
    let (x, y) = p.xy();
    ((x / side as f32).floor() as i32, (y / side as f32).floor() as i32)
}
pub fn cells(b: &BBox, side: i32) -> impl Iterator<Item = Cell> {
    let ((x, y), (u, v)) = (at(b.min, side), at(b.max, side));
    (x..=u).flat_map(move |i| (y..=v).map(move |j| (i, j, side)))
}
pub fn file_of((x, y, side): Cell) -> String {
    format!("ground/{side}_{x}_{y}")
}

pub fn detail_file((x, y, side): Cell) -> String {
    format!("detail/{side}_{x}_{y}")
}

#[derive(Default)]
pub struct Ground {
    /// Older map tiles include doors and tracks with the streets.
    pub bundled_detail: bool,
    cells: FxHashSet<Cell>,
    have: RwLock<FxHashSet<Cell>>,
    detail: RwLock<FxHashSet<Cell>>,
    wants: Mutex<BTreeSet<String>>,
    used: Mutex<FxHashSet<Cell>>,
    /// The pieces of the map that are missing cannot be had: they are not noted, and an answer that guesses there holds. (What else is missing is noted as
    /// ever: without the footpaths for few stairs an answer would be wrong, not rough.)
    pub is_all: AtomicBool,
}

fn replace_cells(layer: &RwLock<FxHashSet<Cell>>, cells: impl IntoIterator<Item = Cell>) -> bool {
    let new = cells.into_iter().collect();
    let mut old = layer.write().unwrap();
    let changed = *old != new;
    *old = new;
    changed
}

impl Ground {
    /// `cells`: those with anything in them.
    pub fn new(cells: impl IntoIterator<Item = Cell>) -> Ground {
        Ground { cells: cells.into_iter().collect(), ..Default::default() }
    }
    /// Whether the set of loaded squares changed.
    pub fn set(&self, have: impl IntoIterator<Item = Cell>) -> bool {
        replace_cells(&self.have, have)
    }

    pub fn set_detail(&self, have: impl IntoIterator<Item = Cell>) -> bool {
        replace_cells(&self.detail, have)
    }
    /// Only door and track lookups need building outlines and entrances.
    pub fn detail(&self, area: &BBox) -> bool {
        self.cover(area, !self.bundled_detail)
    }

    /// Whether all of `area` is loaded; notes what is not.
    pub fn covers(&self, area: &BBox) -> bool {
        self.cover(area, false)
    }
    fn cover(&self, area: &BBox, detail: bool) -> bool {
        if area.min.lat > area.max.lat || area.min.lon > area.max.lon {
            return true;
        }
        let have = self.have.read().unwrap();
        let details = detail.then(|| self.detail.read().unwrap());
        let mut all = true;
        for c in SIDES.iter().flat_map(|&s| cells(area, s)).filter(|c| self.cells.contains(c)) {
            if details.as_ref().is_some_and(|d| !d.contains(&c)) {
                self.want(detail_file(c));
                all = false;
            }
            if have.contains(&c) {
                self.used.lock().unwrap().insert(c);
            } else {
                self.want(file_of(c));
                all = false;
            }
        }
        all
    }
    /// A walk comes to `p`: if that is not loaded, neither is what comes after it.
    pub fn beyond(&self, p: LatLon) {
        if !self.covers(&BBox { min: p, max: p }) {
            self.covers(&BBox::around(p, BEYOND_M));
        }
    }
    /// `covers` without noting anything.
    pub fn holds(&self, p: LatLon) -> bool {
        let have = self.have.read().unwrap();
        SIDES.iter().all(|&s| {
            let (x, y) = at(p, s);
            !self.cells.contains(&(x, y, s)) || have.contains(&(x, y, s))
        })
    }
    pub fn want(&self, file: String) {
        if !self.is_all.load(Relaxed) || file.starts_with("footpaths/") || file.starts_with("shapes/") {
            self.wants.lock().unwrap().insert(file);
        }
    }
    /// Whether something was missing since `take` that a trip or a walk depends on. (Not what is only shown with it: the lines, and how full it will be.)
    pub fn short(&self) -> bool {
        let is_shown_only = |w: &String| w.starts_with("shapes/") || w.starts_with("occupancy/");
        !self.wants.lock().unwrap().iter().all(is_shown_only)
    }
    /// The loaded squares that were looked at since the last call.
    pub fn take_used(&self) -> FxHashSet<Cell> {
        std::mem::take(&mut *self.used.lock().unwrap())
    }
    pub fn take(&self) -> Vec<String> {
        std::mem::take(&mut *self.wants.lock().unwrap()).into_iter().collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn walking_only_needs_the_street_layer() {
        let cell = (0, 0, 1000);
        let g = Ground::new([cell]);
        g.set([cell]);
        let area = BBox::around(LatLon::from_xy(100., 100.), 10.);
        assert!(g.covers(&area) && !g.short());
        assert!(!g.detail(&area));
        assert_eq!(g.take(), [detail_file(cell)]);
        g.set_detail([cell]);
        assert!(g.detail(&area) && !g.short());
    }

    #[test]
    fn notes_what_is_missing() {
        let g = Ground::new([(-1, -1, 4000), (-1, 0, 2000), (0, -1, 1000), (0, 0, 1000), (1, 1, 1000)]);
        let origin = BBox::around(LatLon::from_xy(0., 0.), 10.0);
        assert!(!g.covers(&origin) && g.short());
        assert_eq!(g.take(), ["ground/1000_0_-1", "ground/1000_0_0", "ground/2000_-1_0", "ground/4000_-1_-1"]);
        assert!(!g.short() && !g.holds(LatLon::from_xy(5., 5.)) && g.holds(LatLon::from_xy(-5000., 5.)));
        g.is_all.store(true, Relaxed);
        assert!(!g.covers(&origin) && !g.short());
        g.want("footpaths/few".into());
        assert!(g.short());
        assert_eq!(g.take(), ["footpaths/few"]);
        g.is_all.store(false, Relaxed);
        g.want("shapes/3".into());
        g.want("occupancy/20451".into());
        assert!(!g.short() && g.take().len() == 2);
        g.set([(0, 0, 1000)]);
        assert!(g.holds(LatLon::from_xy(5., 5.)) && !g.covers(&origin));
        assert_eq!(g.take().len(), 3);
        assert!(g.covers(&BBox::around(LatLon::from_xy(90_000., 0.), 10.0)) && g.covers(&BBox::empty()) && !g.short());
    }
}
