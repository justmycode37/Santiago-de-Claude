//! Items in square cells, to find those near a point or a box without looking
//! at them all. The unit is the caller's: metres of a frame, or 1e-7 degrees.

use crate::flat::{Arr, Flat};
use rustc_hash::FxHashMap;

/// The cell (column, row) a coordinate pair falls in, for cells `size` across.
#[inline]
pub fn cell_of(size: f64, x: f64, y: f64) -> (i32, i32) {
    ((x / size).floor() as i32, (y / size).floor() as i32)
}

/// The cells the box x0..=x1, y0..=y1 covers, column by column from the west, each from the south.
pub fn box_cells(size: f64, x0: f64, y0: f64, x1: f64, y1: f64) -> impl Iterator<Item = (i32, i32)> {
    let (a, b, c, d) = span(size, x0, y0, x1, y1);
    (a..=c).flat_map(move |cx| (b..=d).map(move |cy| (cx, cy)))
}

/// How many cells the box x0..=x1, y0..=y1 covers: 0 for an empty box (x1 < x0 or y1 < y0), and never overflowing
/// however large the box (it saturates), so a size guard before [`CellGrid::insert_box`] or a `for_box` holds.
pub fn box_cell_count(size: f64, x0: f64, y0: f64, x1: f64, y1: f64) -> i64 {
    let (a, b, c, d) = span(size, x0, y0, x1, y1);
    (c as i64 - a as i64 + 1).max(0).saturating_mul((d as i64 - b as i64 + 1).max(0))
}

/// The cells a box covers: columns `.0 ..= .2`, rows `.1 ..= .3`.
#[inline]
fn span(size: f64, x0: f64, y0: f64, x1: f64, y1: f64) -> (i32, i32, i32, i32) {
    let (a, b) = cell_of(size, x0, y0);
    let (c, d) = cell_of(size, x1, y1);
    (a, b, c, d)
}

/// Items by cell, as they are added (see [`CellGrid::freeze`] for one to keep).
#[derive(Clone, Debug)]
pub struct CellGrid<T> {
    size: f64,
    cells: FxHashMap<(i32, i32), Vec<T>>,
}

impl<T: Copy> CellGrid<T> {
    /// A grid of cells `size` across.
    pub fn new(size: f64) -> Self {
        assert!(size > 0.0 && size.is_finite(), "cell size must be positive and finite");
        CellGrid { size, cells: FxHashMap::default() }
    }
    pub fn size(&self) -> f64 {
        self.size
    }
    #[inline]
    pub fn cell_of(&self, x: f64, y: f64) -> (i32, i32) {
        cell_of(self.size, x, y)
    }
    /// How many cells the box x0..=x1, y0..=y1 covers.
    pub fn box_cell_count(&self, x0: f64, y0: f64, x1: f64, y1: f64) -> i64 {
        box_cell_count(self.size, x0, y0, x1, y1)
    }
    /// Adds an item at a point.
    pub fn insert(&mut self, x: f64, y: f64, item: T) {
        self.push(self.cell_of(x, y), item);
    }
    /// Adds an item to one cell.
    pub fn push(&mut self, c: (i32, i32), item: T) {
        self.cells.entry(c).or_default().push(item);
    }
    /// Adds an item to every cell the box x0..=x1, y0..=y1 covers.
    pub fn insert_box(&mut self, x0: f64, y0: f64, x1: f64, y1: f64, item: T) {
        let (a, b, c, d) = span(self.size, x0, y0, x1, y1);
        for cx in a..=c {
            for cy in b..=d {
                self.push((cx, cy), item);
            }
        }
    }
    /// The items of one cell, in the order added.
    #[inline]
    pub fn cell(&self, c: (i32, i32)) -> &[T] {
        self.cells.get(&c).map_or(&[], |v| v.as_slice())
    }
    /// Calls `f` for each item in a cell the box covers (an item in several of them as often), column by column
    /// from the west, each from the south.
    pub fn for_box(&self, x0: f64, y0: f64, x1: f64, y1: f64, mut f: impl FnMut(T)) {
        let (a, b, c, d) = span(self.size, x0, y0, x1, y1);
        for cx in a..=c {
            for cy in b..=d {
                self.cell((cx, cy)).iter().for_each(|&i| f(i));
            }
        }
    }
    /// [`CellGrid::for_box`] for the box reaching `r` from (x, y) each way.
    pub fn around(&self, x: f64, y: f64, r: f64, f: impl FnMut(T)) {
        self.for_box(x - r, y - r, x + r, y + r, f)
    }
    /// The cells that hold something.
    pub fn cells(&self) -> impl Iterator<Item = ((i32, i32), &[T])> {
        self.cells.iter().map(|(c, v)| (*c, v.as_slice()))
    }
    /// Sorts each cell's items.
    pub fn sort_cells(&mut self)
    where
        T: Ord,
    {
        self.cells.values_mut().for_each(|v| v.sort_unstable());
    }
    /// The same grid in a few flat arrays: smaller, and quick to read.
    pub fn freeze(self) -> FrozenGrid<T>
    where
        T: Flat,
    {
        let mut cells: Vec<((i32, i32), Vec<T>)> = self.cells.into_iter().collect();
        cells.sort_unstable_by_key(|c| c.0);
        let (mut keys, mut off, mut items) = (Vec::with_capacity(cells.len()), Vec::with_capacity(cells.len() + 1), Vec::new());
        off.push(0);
        for (k, v) in cells {
            keys.push([k.0, k.1]);
            items.extend_from_slice(&v);
            off.push(items.len() as u32);
        }
        FrozenGrid { size: self.size, keys: keys.into(), off: off.into(), items: items.into() }
    }
}

/// A [`CellGrid`] frozen into sorted arrays: the cells by (column, row), and the items of cell `i` at
/// `items[off[i] .. off[i + 1]]`. Kept in a cache file, read in place ([`crate::flat`]).
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(bound(serialize = "T: serde::Serialize", deserialize = "T: serde::Deserialize<'de>"))]
pub struct FrozenGrid<T: Flat> {
    size: f64,
    /// (column, row)
    keys: Arr<[i32; 2]>,
    off: Arr<u32>,
    items: Arr<T>,
}

impl<T: Flat> FrozenGrid<T> {
    pub fn size(&self) -> f64 {
        self.size
    }
    #[inline]
    pub fn cell_of(&self, x: f64, y: f64) -> (i32, i32) {
        cell_of(self.size, x, y)
    }
    #[inline]
    pub fn cell(&self, c: (i32, i32)) -> &[T] {
        match self.keys.binary_search(&[c.0, c.1]) {
            Ok(i) => &self.items[self.off[i] as usize..self.off[i + 1] as usize],
            Err(_) => &[],
        }
    }
    /// Calls `f` for each item in a cell the box covers, as [`CellGrid::for_box`] does.
    pub fn for_box(&self, x0: f64, y0: f64, x1: f64, y1: f64, mut f: impl FnMut(T)) {
        let (a, b, c, d) = span(self.size, x0, y0, x1, y1);
        for cx in a..=c {
            let lo = self.keys.partition_point(|k| *k < [cx, b]);
            for (i, k) in self.keys[lo..].iter().enumerate() {
                if *k > [cx, d] {
                    break;
                }
                let j = lo + i;
                self.items[self.off[j] as usize..self.off[j + 1] as usize].iter().for_each(|&x| f(x));
            }
        }
    }
    pub fn around(&self, x: f64, y: f64, r: f64, f: impl FnMut(T)) {
        self.for_box(x - r, y - r, x + r, y + r, f)
    }
    pub fn heap_bytes(&self) -> usize {
        self.keys.heap_bytes() + self.off.heap_bytes() + self.items.heap_bytes()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grid() {
        let mut g = CellGrid::new(10.0);
        g.insert(5.0, 5.0, 1u32);
        g.insert(-5.0, 5.0, 2);
        g.insert(15.0, -5.0, 3);
        g.insert_box(0.0, 0.0, 25.0, 5.0, 4);
        assert_eq!(g.cell_of(-0.1, 10.0), (-1, 1));
        assert_eq!(g.cell((0, 0)), &[1, 4]);
        assert_eq!(g.box_cell_count(0.0, 0.0, 25.0, 5.0), 3);
        assert_eq!(g.box_cell_count(5.0, 5.0, -5.0, -5.0), 0, "an empty box covers no cell");
        assert_eq!(g.box_cell_count(-1e12, -1e12, 1e12, 1e12), i64::MAX, "saturates");
        assert_eq!(g.box_cell_count(f32::MAX as f64, f32::MAX as f64, f32::MIN as f64, f32::MIN as f64), 0);
        assert_eq!(box_cells(10.0, 0.0, 0.0, 25.0, 5.0).collect::<Vec<_>>(), [(0, 0), (1, 0), (2, 0)]);
        let mut seen = Vec::new();
        g.around(5.0, 5.0, 6.0, |i| seen.push(i));
        assert_eq!(seen, [2, 1, 4, 3, 4]); // west to east, each column from the south
        let f = g.clone().freeze();
        let mut seen2 = Vec::new();
        f.around(5.0, 5.0, 6.0, |i| seen2.push(i));
        assert_eq!(seen, seen2);
        assert_eq!(f.cell((2, 0)), &[4]);
        assert_eq!(f.cell((9, 9)), &[] as &[u32]);
        assert!(f.heap_bytes() > 0);
    }
}
