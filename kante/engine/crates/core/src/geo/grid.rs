//! Items in square cells, to find those near a point or a box without looking
//! at them all. The unit is the caller's: metres of a frame, or 1e-7 degrees.

use super::{conformal, LatLon};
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
            let len = u32::try_from(items.len()).expect("FrozenGrid items exceed u32::MAX");
            off.push(len);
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
    /// Builds a [`FrozenGrid`] from `([cx, cy], item)` entries already sorted ascending by
    /// `[cx, cy]` (and in the desired item order within each cell). Avoids the per-cell hash-map
    /// allocation overhead of [`CellGrid::freeze`] on tens of millions of items.
    pub fn from_sorted_cells(size: f64, entries: Vec<([i32; 2], T)>) -> Self {
        assert!(size > 0.0 && size.is_finite(), "cell size must be positive and finite");
        let mut keys: Vec<[i32; 2]> = Vec::new();
        let mut off: Vec<u32> = vec![0];
        let mut items: Vec<T> = Vec::with_capacity(entries.len());
        let mut i = 0;
        while i < entries.len() {
            let k = entries[i].0;
            keys.push(k);
            while i < entries.len() && entries[i].0 == k {
                items.push(entries[i].1);
                i += 1;
            }
            let len = u32::try_from(items.len()).expect("FrozenGrid items exceed u32::MAX");
            off.push(len);
        }
        FrozenGrid { size, keys: keys.into(), off: off.into(), items: items.into() }
    }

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

/// Tile side length in cells (`8 × 8 = 64` cells per tile) for [`TiledGrid`].
pub const TILE_SHIFT: u32 = 3;
pub const TILE_DIM: i32 = 1 << TILE_SHIFT;
pub const TILE_CELLS: usize = (TILE_DIM * TILE_DIM) as usize;

/// Packs cell `(cx, cy)` into a `u64` sort key ordered by `(ty, tx, ly, lx)` where
/// `(tx, ty) = (cx >> TILE_SHIFT, cy >> TILE_SHIFT)`.
/// Supports tile coordinates in `[-2^23, 2^23 - 1]` (±8.3M tiles).
#[inline]
pub fn pack_cell_key(cx: i32, cy: i32) -> u64 {
    const BIAS: i64 = 1 << 23;
    const LIMIT: i64 = 1 << 24;
    let tx = (cx >> TILE_SHIFT) as i64 + BIAS;
    let ty = (cy >> TILE_SHIFT) as i64 + BIAS;
    assert!((0..LIMIT).contains(&tx) && (0..LIMIT).contains(&ty), "TiledGrid cell ({cx}, {cy}) out of tile range");
    let lx = (cx & (TILE_DIM - 1)) as u64;
    let ly = (cy & (TILE_DIM - 1)) as u64;
    let lc = (ly << TILE_SHIFT) | lx;
    ((ty as u64) << 30) | ((tx as u64) << 6) | lc
}

/// Segments spanning more than this in latitude (~1.1 km) are subdivided during
/// conformal rasterisation so chord curvature stays well below `0.1` conformal units.
const MAX_SEG_DLAT: i32 = 100_000;

/// Appends packed [`TiledGrid`] cell keys touched by segment `a`–`b` (in conformal coordinates
/// with cell size `cell` and raster margin `eps`). Output may contain duplicates.
pub fn raster_seg(cell: f64, eps: f64, a: LatLon, b: LatLon, out: &mut Vec<u64>) {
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

/// Appends packed [`TiledGrid`] cell keys touched by a polyline `pts` (may contain duplicates).
pub fn raster_poly(cell: f64, eps: f64, pts: &[LatLon], out: &mut Vec<u64>) {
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

#[inline]
fn unpack_cell_key(key: u64) -> (i32, i32, usize) {
    const BIAS: i32 = 1 << 23;
    let lc = (key & ((TILE_CELLS - 1) as u64)) as usize;
    let tx = ((key >> 6) & 0xFF_FFFF) as i32 - BIAS;
    let ty = ((key >> 30) & 0xFF_FFFF) as i32 - BIAS;
    (ty, tx, lc)
}

/// Two-level sparse tiled grid (`8 × 8` cells per populated tile) stored in flat [`Arr`]s
/// and read in place from a mapped cache file.
///
/// Tiles are grouped by tile row (`ty`, north–south) and sorted by `tx` (east–west) within
/// each row, so queries in one region only fault in that region's pages (no dense bounding-box
/// array and no global binary search across distant countries). `tile_base` is `u64`, so the
/// total entry count never hits `u32::MAX`.
#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
#[serde(bound(serialize = "T: serde::Serialize", deserialize = "T: serde::Deserialize<'de>"))]
pub struct TiledGrid<T: Flat> {
    cell: f64,
    /// Inclusive bounds of populated cells (`min_cx > max_cx` when empty).
    min_cx: i32,
    max_cx: i32,
    min_cy: i32,
    max_cy: i32,
    /// Sorted distinct populated tile rows `ty`.
    row_y: Arr<i32>,
    /// Row `r`'s tiles live at `tile_x[row_off[r] .. row_off[r + 1]]`.
    row_off: Arr<u32>,
    /// Sorted `tx` within each row.
    tile_x: Arr<i32>,
    /// Starting index of tile `t`'s items in `items`.
    tile_base: Arr<u64>,
    /// Per tile `t`, [`TILE_CELLS`] cumulative end offsets relative to `tile_base[t]`.
    cell_off: Arr<u32>,
    items: Arr<T>,
}

/// Cursor caching the last tile looked up in a [`TiledGrid`], avoiding repeated
/// binary searches across cells in the same `8 × 8` tile.
pub struct TileCursor<'a, T: Flat> {
    grid: &'a TiledGrid<T>,
    last_tx: i32,
    last_ty: i32,
    last_tile: Option<usize>,
}

impl<'a, T: Flat> TileCursor<'a, T> {
    #[inline]
    pub fn cell(&mut self, cx: i32, cy: i32) -> &'a [T] {
        let tx = cx >> TILE_SHIFT;
        let ty = cy >> TILE_SHIFT;
        if tx != self.last_tx || ty != self.last_ty {
            self.last_tx = tx;
            self.last_ty = ty;
            self.last_tile = self.grid.find_tile(tx, ty);
        }
        match self.last_tile {
            Some(t) => self.grid.tile_cell(t, (cx & (TILE_DIM - 1)) as usize, (cy & (TILE_DIM - 1)) as usize),
            None => &[],
        }
    }
}

impl<T: Flat> TiledGrid<T> {
    pub fn empty(cell: f64) -> Self {
        assert!(cell > 0.0 && cell.is_finite(), "cell size must be positive and finite");
        TiledGrid {
            cell,
            min_cx: i32::MAX,
            max_cx: i32::MIN,
            min_cy: i32::MAX,
            max_cy: i32::MIN,
            row_y: Arr::new(),
            row_off: Arr::new(),
            tile_x: Arr::new(),
            tile_base: Arr::new(),
            cell_off: Arr::new(),
            items: Arr::new(),
        }
    }

    /// Builds a [`TiledGrid`] from `(pack_cell_key(cx, cy), item)` entries already sorted
    /// ascending by key (callers with `rayon` can sort in parallel first).
    pub fn from_sorted_packed(cell: f64, entries: Vec<(u64, T)>) -> Self {
        assert!(cell > 0.0 && cell.is_finite(), "cell size must be positive and finite");
        if entries.is_empty() {
            return Self::empty(cell);
        }
        let mut min_cx = i32::MAX;
        let mut max_cx = i32::MIN;
        let mut min_cy = i32::MAX;
        let mut max_cy = i32::MIN;
        let mut row_y: Vec<i32> = Vec::new();
        let mut row_off: Vec<u32> = Vec::new();
        let mut tile_x: Vec<i32> = Vec::new();
        let mut tile_base: Vec<u64> = Vec::new();
        let mut cell_off: Vec<u32> = Vec::new();
        let mut items: Vec<T> = Vec::with_capacity(entries.len());

        let mut i = 0usize;
        while i < entries.len() {
            let (ty, _, _) = unpack_cell_key(entries[i].0);
            row_y.push(ty);
            row_off.push(u32::try_from(tile_x.len()).expect("TiledGrid tile count exceeds u32::MAX"));
            while i < entries.len() {
                let (ety, tx, _) = unpack_cell_key(entries[i].0);
                if ety != ty {
                    break;
                }
                let base = items.len() as u64;
                tile_x.push(tx);
                tile_base.push(base);
                let mut counts = [0u32; TILE_CELLS];
                let tile_prefix = entries[i].0 >> 6;
                while i < entries.len() && (entries[i].0 >> 6) == tile_prefix {
                    let lc = (entries[i].0 & ((TILE_CELLS - 1) as u64)) as usize;
                    let cx = (tx << TILE_SHIFT) | (lc as i32 & (TILE_DIM - 1));
                    let cy = (ty << TILE_SHIFT) | (lc as i32 >> TILE_SHIFT);
                    min_cx = min_cx.min(cx);
                    max_cx = max_cx.max(cx);
                    min_cy = min_cy.min(cy);
                    max_cy = max_cy.max(cy);
                    counts[lc] = counts[lc].checked_add(1).expect("TiledGrid single-cell count exceeds u32::MAX");
                    items.push(entries[i].1);
                    i += 1;
                }
                let mut acc = 0u32;
                for c in counts {
                    acc = acc.checked_add(c).expect("TiledGrid single-tile item count exceeds u32::MAX");
                    cell_off.push(acc);
                }
            }
        }
        row_off.push(u32::try_from(tile_x.len()).expect("TiledGrid tile count exceeds u32::MAX"));
        TiledGrid {
            cell,
            min_cx,
            max_cx,
            min_cy,
            max_cy,
            row_y: row_y.into(),
            row_off: row_off.into(),
            tile_x: tile_x.into(),
            tile_base: tile_base.into(),
            cell_off: cell_off.into(),
            items: items.into(),
        }
    }

    /// Builds a [`TiledGrid`] from unsorted `((cx, cy), item)` entries.
    pub fn build(cell: f64, entries: impl IntoIterator<Item = ((i32, i32), T)>) -> Self {
        let mut packed: Vec<(u64, T)> = entries.into_iter().map(|((cx, cy), v)| (pack_cell_key(cx, cy), v)).collect();
        packed.sort_unstable_by_key(|x| x.0);
        Self::from_sorted_packed(cell, packed)
    }

    #[inline]
    pub fn cell_size(&self) -> f64 {
        self.cell
    }
    #[inline]
    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }
    /// Number of populated `8 × 8` tiles.
    #[inline]
    pub fn tiles(&self) -> usize {
        self.tile_x.len()
    }
    /// Number of cells across populated tiles (`tiles * 64`).
    #[inline]
    pub fn cells(&self) -> usize {
        self.cell_off.len()
    }
    #[inline]
    pub fn entries(&self) -> usize {
        self.items.len()
    }
    /// Inclusive `(min_cx, max_cx, min_cy, max_cy)` of populated cells (`min > max` when empty).
    #[inline]
    pub fn bounds(&self) -> (i32, i32, i32, i32) {
        (self.min_cx, self.max_cx, self.min_cy, self.max_cy)
    }
    #[inline]
    pub fn cell_of(&self, x: f64, y: f64) -> (i32, i32) {
        cell_of(self.cell, x, y)
    }
    #[inline]
    pub fn cursor(&self) -> TileCursor<'_, T> {
        TileCursor { grid: self, last_tx: i32::MIN, last_ty: i32::MIN, last_tile: None }
    }
    #[inline]
    pub fn find_tile(&self, tx: i32, ty: i32) -> Option<usize> {
        let r = self.row_y.binary_search(&ty).ok()?;
        let lo = self.row_off[r] as usize;
        let hi = self.row_off[r + 1] as usize;
        self.tile_x[lo..hi].binary_search(&tx).ok().map(|k| lo + k)
    }
    #[inline]
    pub fn tile_cell(&self, t: usize, lx: usize, ly: usize) -> &[T] {
        let lc = (ly << TILE_SHIFT) | lx;
        let base = self.tile_base[t] as usize;
        let off_i = t * TILE_CELLS + lc;
        let start = if lc == 0 { 0 } else { self.cell_off[off_i - 1] as usize };
        let end = self.cell_off[off_i] as usize;
        &self.items[base + start..base + end]
    }
    #[inline]
    pub fn cell(&self, cx: i32, cy: i32) -> &[T] {
        match self.find_tile(cx >> TILE_SHIFT, cy >> TILE_SHIFT) {
            Some(t) => self.tile_cell(t, (cx & (TILE_DIM - 1)) as usize, (cy & (TILE_DIM - 1)) as usize),
            None => &[],
        }
    }
    /// Visits every populated cell inside `cx0..=cx1, cy0..=cy1`, skipping empty rows and tiles in O(1).
    pub fn for_cell_box(&self, cx0: i32, cy0: i32, cx1: i32, cy1: i32, mut f: impl FnMut(i32, i32, &[T])) {
        if self.items.is_empty() || cx0 > cx1 || cy0 > cy1 || cx1 < self.min_cx || cx0 > self.max_cx || cy1 < self.min_cy || cy0 > self.max_cy {
            return;
        }
        let (cx0, cx1) = (cx0.max(self.min_cx), cx1.min(self.max_cx));
        let (cy0, cy1) = (cy0.max(self.min_cy), cy1.min(self.max_cy));
        let (tx0, tx1) = (cx0 >> TILE_SHIFT, cx1 >> TILE_SHIFT);
        let (ty0, ty1) = (cy0 >> TILE_SHIFT, cy1 >> TILE_SHIFT);
        let r0 = self.row_y.partition_point(|&y| y < ty0);
        for r in r0..self.row_y.len() {
            let ty = self.row_y[r];
            if ty > ty1 {
                break;
            }
            let base_cy = ty << TILE_SHIFT;
            let ly0 = (cy0 - base_cy).max(0) as usize;
            let ly1 = (cy1 - base_cy).min(TILE_DIM - 1) as usize;
            let lo = self.row_off[r] as usize;
            let hi = self.row_off[r + 1] as usize;
            let t0 = lo + self.tile_x[lo..hi].partition_point(|&x| x < tx0);
            for t in t0..hi {
                let tx = self.tile_x[t];
                if tx > tx1 {
                    break;
                }
                let base_cx = tx << TILE_SHIFT;
                let lx0 = (cx0 - base_cx).max(0) as usize;
                let lx1 = (cx1 - base_cx).min(TILE_DIM - 1) as usize;
                for ly in ly0..=ly1 {
                    let cy = base_cy | ly as i32;
                    for lx in lx0..=lx1 {
                        let slice = self.tile_cell(t, lx, ly);
                        if !slice.is_empty() {
                            f(base_cx | lx as i32, cy, slice);
                        }
                    }
                }
            }
        }
    }
    /// Visits every item in cells covering `[x0..=x1] × [y0..=y1]`.
    pub fn for_box(&self, x0: f64, y0: f64, x1: f64, y1: f64, mut f: impl FnMut(T)) {
        let (cx0, cy0, cx1, cy1) = span(self.cell, x0, y0, x1, y1);
        self.for_cell_box(cx0, cy0, cx1, cy1, |_, _, items| {
            for &x in items {
                f(x);
            }
        });
    }
    /// Total bytes of the grid arrays (in RAM or mapped).
    pub fn byte_size(&self) -> usize {
        self.row_y.len() * 4
            + self.row_off.len() * 4
            + self.tile_x.len() * 4
            + self.tile_base.len() * 8
            + self.cell_off.len() * 4
            + self.items.len() * std::mem::size_of::<T>()
    }
    pub fn heap_bytes(&self) -> usize {
        self.row_y.heap_bytes()
            + self.row_off.heap_bytes()
            + self.tile_x.heap_bytes()
            + self.tile_base.heap_bytes()
            + self.cell_off.heap_bytes()
            + self.items.heap_bytes()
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
        // FrozenGrid::from_sorted_cells produces the exact same arrays as CellGrid::freeze.
        let mut entries: Vec<([i32; 2], u32)> = g.cells().flat_map(|((cx, cy), vs)| vs.iter().map(move |&v| ([cx, cy], v))).collect();
        entries.sort_unstable();
        let f2 = FrozenGrid::from_sorted_cells(10.0, entries);
        assert_eq!(bincode::serialize(&f).unwrap(), bincode::serialize(&f2).unwrap());
    }

    #[test]
    fn tiled_grid_handles_negative_coords_and_sparse_regions() {
        let entries = vec![
            ((-9, -9), 1u32),
            ((-1, -1), 2),
            ((0, 0), 3),
            ((0, 0), 4),
            ((7, 7), 5),
            ((8, 0), 6),
            // A distant tile 1000 km away: must only add 1 tile, not a dense bbox!
            ((20_000, 20_000), 7),
        ];
        let g = TiledGrid::build(50.0, entries);
        assert_eq!(g.tiles(), 5, "only populated 8x8 tiles are allocated");
        assert_eq!(g.entries(), 7);
        assert_eq!(g.cell(-9, -9), &[1]);
        assert_eq!(g.cell(-1, -1), &[2]);
        assert_eq!(g.cell(0, 0), &[3, 4]);
        assert_eq!(g.cell(7, 7), &[5]);
        assert_eq!(g.cell(8, 0), &[6]);
        assert_eq!(g.cell(20_000, 20_000), &[7]);
        assert_eq!(g.cell(500, 500), &[] as &[u32]);
        let mut cur = g.cursor();
        assert_eq!(cur.cell(0, 0), &[3, 4]);
        assert_eq!(cur.cell(7, 7), &[5]);
        assert_eq!(cur.cell(-1, -1), &[2]);
        let mut seen = Vec::new();
        g.for_cell_box(-10, -10, 10, 10, |_, _, s| seen.extend_from_slice(s));
        seen.sort_unstable();
        assert_eq!(seen, vec![1, 2, 3, 4, 5, 6]);
    }
}
