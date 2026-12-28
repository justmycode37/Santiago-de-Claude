//! Where only a part of the data is loaded (in a browser): which part, and what an answer still needs.
//!
//! Whatever reads a missing part notes it here and goes on with what there is. An answer made meanwhile is thrown away,
//! the noted files are loaded and the question is asked again, until nothing is missing: then the answer is the very one
//! all of the data gives.

use crate::geo::{BBox, LatLon};
use rustc_hash::FxHashSet;
use std::collections::BTreeSet;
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
/// A walk needs the street graph along its whole path. Outlines, doors and
/// rails are only consulted where the traveller joins or leaves the graph.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, serde::Serialize, serde::Deserialize)]
pub enum Piece {
    Ways(Cell),
    Access(Cell),
}

impl Piece {
    pub fn file(self) -> String {
        match self {
            Self::Ways((x, y, side)) => format!("ground/{side}_{x}_{y}"),
            Self::Access((x, y, side)) => format!("ground/access_{side}_{x}_{y}"),
        }
    }
}

#[derive(Default)]
pub struct Ground {
    cells: FxHashSet<Piece>,
    have: RwLock<FxHashSet<Piece>>,
    wants: Mutex<BTreeSet<String>>,
    used: Mutex<FxHashSet<Piece>>,
}

impl Ground {
    /// `cells`: those with anything in them.
    pub fn new(cells: impl IntoIterator<Item = Piece>) -> Ground {
        Ground { cells: cells.into_iter().collect(), ..Default::default() }
    }
    pub fn set(&self, have: impl IntoIterator<Item = Piece>) {
        *self.have.write().unwrap() = have.into_iter().collect();
    }

    /// Whether all of `area` is loaded; notes what is not.
    pub fn covers(&self, area: &BBox) -> bool {
        self.cover(area, Piece::Ways)
    }
    pub fn access(&self, area: &BBox) {
        self.cover(area, Piece::Access);
    }
    fn cover(&self, area: &BBox, piece: fn(Cell) -> Piece) -> bool {
        if area.min.lat > area.max.lat || area.min.lon > area.max.lon {
            return true;
        }
        let have = self.have.read().unwrap();
        let mut all = true;
        for c in SIDES.iter().flat_map(|&s| cells(area, s)).map(piece).filter(|c| self.cells.contains(c)) {
            if have.contains(&c) {
                self.used.lock().unwrap().insert(c);
            } else {
                self.want(c.file());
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
            let c = Piece::Ways((x, y, s));
            !self.cells.contains(&c) || have.contains(&c)
        })
    }
    pub fn want(&self, file: String) {
        self.wants.lock().unwrap().insert(file);
    }
    /// Whether something was missing since `take`: an answer made now is not to be used.
    pub fn short(&self) -> bool {
        !self.wants.lock().unwrap().is_empty()
    }
    /// The loaded squares that were looked at since the last call.
    pub fn take_used(&self) -> FxHashSet<Piece> {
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
    fn walking_through_a_cell_does_not_request_its_buildings() {
        let cell = (0, 0, 1000);
        let (ways, access) = (Piece::Ways(cell), Piece::Access(cell));
        let g = Ground::new([ways, access]);
        let p = LatLon::from_xy(500., 500.);
        let area = BBox::around(p, 20.);
        assert!(!g.covers(&area));
        assert_eq!(g.take(), [ways.file()]);
        g.set([ways]);
        g.beyond(p);
        assert!(g.holds(p) && !g.short());
        g.access(&area);
        assert_eq!(g.take(), [access.file()]);
        g.set([access]);
        g.access(&area);
        assert!(!g.short() && !g.holds(p));
        assert_eq!(g.take_used(), [ways, access].into_iter().collect());
    }

    #[test]
    fn notes_what_is_missing() {
        let g =
            Ground::new([(-1, -1, 4000), (-1, 0, 2000), (0, -1, 1000), (0, 0, 1000), (1, 1, 1000)].map(Piece::Ways));
        let origin = BBox::around(LatLon::from_xy(0., 0.), 10.0);
        assert!(!g.covers(&origin) && g.short());
        assert_eq!(g.take(), ["ground/1000_0_-1", "ground/1000_0_0", "ground/2000_-1_0", "ground/4000_-1_-1"]);
        assert!(!g.short() && !g.holds(LatLon::from_xy(5., 5.)) && g.holds(LatLon::from_xy(-5000., 5.)));
        g.set([Piece::Ways((0, 0, 1000))]);
        assert!(g.holds(LatLon::from_xy(5., 5.)) && !g.covers(&origin));
        assert_eq!(g.take().len(), 3);
        assert!(g.covers(&BBox::around(LatLon::from_xy(90_000., 0.), 10.0)) && g.covers(&BBox::empty()) && !g.short());
    }
}
