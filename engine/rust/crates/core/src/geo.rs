//! Fixed-point WGS84 coordinates (deg × 1e7) and planar geometry.

use serde::{Deserialize, Serialize};

pub use grid::CellGrid;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(C)]
pub struct LatLon {
    pub lat: i32,
    pub lon: i32,
}

pub const M_PER_DEG_LAT: f64 = 111_132.0;
pub const REF_LAT: f64 = 46.8;
pub const REF_LON: f64 = 8.2;

impl LatLon {
    pub const NONE: LatLon = LatLon { lat: i32::MIN, lon: i32::MIN };

    #[inline]
    pub fn from_deg(lat: f64, lon: f64) -> Self {
        LatLon { lat: (lat * 1e7).round() as i32, lon: (lon * 1e7).round() as i32 }
    }
    #[inline]
    pub fn is_none(&self) -> bool {
        self.lat == i32::MIN
    }
    #[inline]
    pub fn lat_deg(&self) -> f64 {
        self.lat as f64 * 1e-7
    }
    #[inline]
    pub fn lon_deg(&self) -> f64 {
        self.lon as f64 * 1e-7
    }

    /// Equirectangular distance in metres (< 0.1% error below 50 km).
    #[inline]
    pub fn dist_m(&self, o: &LatLon) -> f32 {
        let mid = ((self.lat as f64 + o.lat as f64) * 0.5e-7).to_radians();
        let dy = (self.lat as f64 - o.lat as f64) * 1e-7 * M_PER_DEG_LAT;
        let dx = (self.lon as f64 - o.lon as f64) * 1e-7 * M_PER_DEG_LAT * mid.cos();
        (dx * dx + dy * dy).sqrt() as f32
    }

    /// Initial bearing towards `o` in degrees (0 = north, clockwise, 0..360).
    #[inline]
    pub fn bearing_deg(&self, o: &LatLon) -> f32 {
        let mid = ((self.lat as f64 + o.lat as f64) * 0.5e-7).to_radians();
        let dy = (o.lat as f64 - self.lat as f64) * 1e-7;
        let dx = (o.lon as f64 - self.lon as f64) * 1e-7 * mid.cos();
        let b = dx.atan2(dy).to_degrees();
        (if b < 0.0 { b + 360.0 } else { b }) as f32
    }

    /// National planar metres (x east, y north) relative to `(REF_LAT, REF_LON)`.
    #[inline]
    pub fn xy(&self) -> (f32, f32) {
        let x = (self.lon_deg() - REF_LON) * M_PER_DEG_LAT * REF_LAT.to_radians().cos();
        let y = (self.lat_deg() - REF_LAT) * M_PER_DEG_LAT;
        (x as f32, y as f32)
    }

    #[inline]
    pub fn from_xy(x: f32, y: f32) -> LatLon {
        let lat = y as f64 / M_PER_DEG_LAT + REF_LAT;
        let lon = x as f64 / (M_PER_DEG_LAT * REF_LAT.to_radians().cos()) + REF_LON;
        LatLon::from_deg(lat, lon)
    }

    #[inline]
    pub fn lerp(&self, o: &LatLon, t: f32) -> LatLon {
        LatLon {
            lat: self.lat + ((o.lat - self.lat) as f64 * t as f64).round() as i32,
            lon: self.lon + ((o.lon - self.lon) as f64 * t as f64).round() as i32,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct BBox {
    pub min: LatLon,
    pub max: LatLon,
}

impl BBox {
    pub fn empty() -> Self {
        BBox { min: LatLon { lat: i32::MAX, lon: i32::MAX }, max: LatLon { lat: i32::MIN, lon: i32::MIN } }
    }
    pub fn from_deg(min_lat: f64, min_lon: f64, max_lat: f64, max_lon: f64) -> Self {
        BBox { min: LatLon::from_deg(min_lat, min_lon), max: LatLon::from_deg(max_lat, max_lon) }
    }
    pub fn around(c: LatLon, radius_m: f32) -> Self {
        let dlat = (radius_m as f64 / M_PER_DEG_LAT * 1e7) as i32;
        let dlon = (radius_m as f64 / (M_PER_DEG_LAT * c.lat_deg().to_radians().cos()) * 1e7) as i32;
        BBox {
            min: LatLon { lat: c.lat.saturating_sub(dlat), lon: c.lon.saturating_sub(dlon) },
            max: LatLon { lat: c.lat.saturating_add(dlat), lon: c.lon.saturating_add(dlon) },
        }
    }
    #[inline]
    pub fn contains(&self, p: &LatLon) -> bool {
        p.lat >= self.min.lat && p.lat <= self.max.lat && p.lon >= self.min.lon && p.lon <= self.max.lon
    }
    #[inline]
    pub fn intersects(&self, o: &BBox) -> bool {
        self.min.lat <= o.max.lat && self.max.lat >= o.min.lat && self.min.lon <= o.max.lon && self.max.lon >= o.min.lon
    }
    pub fn extend(&mut self, p: &LatLon) {
        self.min.lat = self.min.lat.min(p.lat);
        self.min.lon = self.min.lon.min(p.lon);
        self.max.lat = self.max.lat.max(p.lat);
        self.max.lon = self.max.lon.max(p.lon);
    }
}

/// Local planar metre frame around `origin` (x east, y north).
#[derive(Clone, Copy, Debug)]
pub struct LocalFrame {
    pub origin: LatLon,
    pub kx: f64,
    pub ky: f64,
}

impl LocalFrame {
    #[inline]
    pub fn new(origin: LatLon) -> Self {
        LocalFrame { origin, kx: origin.lat_deg().to_radians().cos() * M_PER_DEG_LAT * 1e-7, ky: M_PER_DEG_LAT * 1e-7 }
    }
    pub fn at_deg(lat: f64, lon: f64) -> Self {
        Self::new(LatLon::from_deg(lat, lon))
    }
    #[inline]
    pub fn xy(&self, p: LatLon) -> (f64, f64) {
        (
            (p.lon as i64 - self.origin.lon as i64) as f64 * self.kx,
            (p.lat as i64 - self.origin.lat as i64) as f64 * self.ky,
        )
    }
    #[inline]
    pub fn xy32(&self, p: LatLon) -> (f32, f32) {
        (
            (p.lon as i64 - self.origin.lon as i64) as f32 * self.kx as f32,
            (p.lat as i64 - self.origin.lat as i64) as f32 * self.ky as f32,
        )
    }
    #[inline]
    pub fn ll(&self, (x, y): (f64, f64)) -> LatLon {
        LatLon {
            lat: (self.origin.lat as i64 + (y / self.ky).round() as i64) as i32,
            lon: (self.origin.lon as i64 + (x / self.kx).round() as i64) as i32,
        }
    }
    #[inline]
    pub fn ll32(&self, (x, y): (f32, f32)) -> LatLon {
        LatLon {
            lat: (self.origin.lat as i64 + (y / self.ky as f32).round() as i64) as i32,
            lon: (self.origin.lon as i64 + (x / self.kx as f32).round() as i64) as i32,
        }
    }
}

pub fn in_ring_deg(p: LatLon, ring: &[LatLon]) -> bool {
    planar::in_ring_by((p.lon as f64, p.lat as f64), ring.len(), |i| (ring[i].lon as f64, ring[i].lat as f64))
}

pub fn in_rings_deg<R: AsRef<[LatLon]>>(p: LatLon, rings: &[R]) -> bool {
    rings.iter().fold(false, |inside, r| inside != in_ring_deg(p, r.as_ref()))
}

/// Project `p` onto segment `a`–`b` in planar metres; returns `(frac 0..=1, dist_m)`.
pub fn project_on_segment(p: &LatLon, a: &LatLon, b: &LatLon) -> (f32, f32) {
    let f = LocalFrame::new(*p);
    let (t, _, d) = planar::project((0.0, 0.0), f.xy(*a), f.xy(*b));
    (t as f32, d as f32)
}

pub fn compass8(bearing: f32) -> &'static str {
    const N: [&str; 8] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"];
    N[(((bearing.rem_euclid(360.0)) + 22.5) / 45.0) as usize % 8]
}

crate::flat_struct!(LatLon: i32, i32);

/// Flat 2D geometry in metres over `f32` or `f64`.
pub mod planar {
    use std::ops::{Add, Div, Mul, Neg, Sub};

    pub trait Real:
        Copy
        + PartialOrd
        + Add<Output = Self>
        + Sub<Output = Self>
        + Mul<Output = Self>
        + Div<Output = Self>
        + Neg<Output = Self>
    {
        const ZERO: Self;
        const ONE: Self;
        const TINY2: Self;
        fn sqrt(self) -> Self;
        fn abs(self) -> Self;
        fn from_f64(v: f64) -> Self;
    }

    macro_rules! impl_real {
        ($t:ty, $tiny2:expr) => {
            impl Real for $t {
                const ZERO: $t = 0.0;
                const ONE: $t = 1.0;
                const TINY2: $t = $tiny2;
                #[inline]
                fn sqrt(self) -> $t {
                    <$t>::sqrt(self)
                }
                #[inline]
                fn abs(self) -> $t {
                    <$t>::abs(self)
                }
                #[inline]
                fn from_f64(v: f64) -> $t {
                    v as $t
                }
            }
        };
    }
    impl_real!(f32, 1e-9);
    impl_real!(f64, 1e-12);

    pub type Pt<T> = (T, T);

    #[inline]
    fn clamp01<T: Real>(t: T) -> T {
        if t < T::ZERO {
            T::ZERO
        } else if t > T::ONE {
            T::ONE
        } else {
            t
        }
    }
    #[inline]
    pub fn orient<T: Real>(a: Pt<T>, b: Pt<T>, c: Pt<T>) -> T {
        (b.0 - a.0) * (c.1 - a.1) - (b.1 - a.1) * (c.0 - a.0)
    }
    #[inline]
    pub fn dist<T: Real>(a: Pt<T>, b: Pt<T>) -> T {
        let (dx, dy) = (a.0 - b.0, a.1 - b.1);
        (dx * dx + dy * dy).sqrt()
    }
    #[inline]
    pub fn lerp<T: Real>(a: Pt<T>, b: Pt<T>, t: T) -> Pt<T> {
        (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)
    }
    #[inline]
    pub fn seg_param<T: Real>(p: Pt<T>, a: Pt<T>, b: Pt<T>) -> T {
        let (dx, dy) = (b.0 - a.0, b.1 - a.1);
        let l2 = dx * dx + dy * dy;
        if l2 > T::TINY2 {
            ((p.0 - a.0) * dx + (p.1 - a.1) * dy) / l2
        } else {
            T::ZERO
        }
    }
    #[inline]
    pub fn seg_t<T: Real>(p: Pt<T>, a: Pt<T>, b: Pt<T>) -> T {
        clamp01(seg_param(p, a, b))
    }
    #[inline]
    pub fn project<T: Real>(p: Pt<T>, a: Pt<T>, b: Pt<T>) -> (T, Pt<T>, T) {
        let t = seg_t(p, a, b);
        let q = lerp(a, b, t);
        (t, q, dist(p, q))
    }
    #[inline]
    pub fn seg_dist<T: Real>(p: Pt<T>, a: Pt<T>, b: Pt<T>) -> T {
        project(p, a, b).2
    }
    #[inline]
    pub fn ring_segments<T: Real>(ring: &[Pt<T>]) -> impl Iterator<Item = (Pt<T>, Pt<T>)> + '_ {
        let n = ring.len();
        (0..n).map(move |i| (ring[i], ring[(i + 1) % n]))
    }
    pub fn in_ring<T: Real>(p: Pt<T>, ring: &[Pt<T>]) -> bool {
        in_ring_by(p, ring.len(), |i| ring[i])
    }
    pub fn in_ring_by<T: Real>(p: Pt<T>, n: usize, at: impl Fn(usize) -> Pt<T>) -> bool {
        let mut inside = false;
        let mut j = n.wrapping_sub(1);
        for i in 0..n {
            let (a, b) = (at(i), at(j));
            if (a.1 > p.1) != (b.1 > p.1) && p.0 < (b.0 - a.0) * (p.1 - a.1) / (b.1 - a.1) + a.0 {
                inside = !inside;
            }
            j = i;
        }
        inside
    }
    pub fn in_rings<T: Real, R: AsRef<[Pt<T>]>>(p: Pt<T>, rings: &[R]) -> bool {
        rings.iter().fold(false, |inside, r| inside != in_ring(p, r.as_ref()))
    }
    pub fn rings_dist<T: Real, R: AsRef<[Pt<T>]>>(p: Pt<T>, rings: &[R]) -> T {
        let mut best: Option<T> = None;
        for r in rings {
            for (a, b) in ring_segments(r.as_ref()) {
                let d = seg_dist(p, a, b);
                if best.is_none_or(|x| d < x) {
                    best = Some(d);
                }
            }
        }
        best.unwrap_or(T::from_f64(f64::INFINITY))
    }
    pub fn signed_area<T: Real>(ring: &[Pt<T>]) -> T {
        ring_segments(ring).fold(T::ZERO, |s, (a, b)| s + (a.0 * b.1 - b.0 * a.1)) * T::from_f64(0.5)
    }
    pub fn centroid<T: Real>(ring: &[Pt<T>]) -> Pt<T> {
        let (n, a) = (ring.len(), signed_area(ring));
        if n < 3 || a.abs() < T::from_f64(1e-6) {
            let k = T::from_f64(n.max(1) as f64);
            let (sx, sy) = ring.iter().fold((T::ZERO, T::ZERO), |s, p| (s.0 + p.0, s.1 + p.1));
            return (sx / k, sy / k);
        }
        let (mut cx, mut cy) = (T::ZERO, T::ZERO);
        for (p, q) in ring_segments(ring) {
            let w = p.0 * q.1 - q.0 * p.1;
            cx = cx + (p.0 + q.0) * w;
            cy = cy + (p.1 + q.1) * w;
        }
        let six_a = T::from_f64(6.0) * a;
        (cx / six_a, cy / six_a)
    }
    #[inline]
    pub fn crosses<T: Real>(p: Pt<T>, q: Pt<T>, u: Pt<T>, v: Pt<T>) -> bool {
        let z = T::ZERO;
        let (d1, d2, d3, d4) = (orient(p, q, u), orient(p, q, v), orient(u, v, p), orient(u, v, q));
        ((d1 > z && d2 < z) || (d1 < z && d2 > z)) && ((d3 > z && d4 < z) || (d3 < z && d4 > z))
    }
    pub fn hit<T: Real>(p: Pt<T>, q: Pt<T>, u: Pt<T>, v: Pt<T>) -> Option<T> {
        let (rx, ry) = (q.0 - p.0, q.1 - p.1);
        let (dx, dy) = (v.0 - u.0, v.1 - u.1);
        let den = rx * dy - ry * dx;
        if den.abs() < T::from_f64(1e-9) {
            return None;
        }
        let (wx, wy) = (u.0 - p.0, u.1 - p.1);
        let (t, s) = ((wx * dy - wy * dx) / den, (wx * ry - wy * rx) / den);
        let (lo, hi) = (T::from_f64(-1e-5), T::from_f64(1.0 + 1e-5));
        (t >= lo && t <= hi && s >= lo && s <= hi).then_some(t)
    }
}

/// Polyline measurement and Google polyline encoding.
pub mod polyline {
    use super::LatLon;

    pub fn cum_m(pts: &[LatLon]) -> Vec<f32> {
        let mut out = Vec::with_capacity(pts.len());
        let mut s = 0.0f32;
        for (k, p) in pts.iter().enumerate() {
            if k > 0 {
                s += pts[k - 1].dist_m(p);
            }
            out.push(s);
        }
        out
    }

    pub fn length_m(pts: &[LatLon]) -> f32 {
        pts.windows(2).map(|w| w[0].dist_m(&w[1])).sum()
    }

    pub fn locate(cum: &[f32], d: f32) -> (usize, f32) {
        let n = cum.len();
        let mut k = cum.partition_point(|&c| c < d).clamp(1, n.max(2) - 1) - 1;
        while k + 2 < n && cum[k + 1] <= cum[k] {
            k += 1;
        }
        while k > 0 && k + 1 < n && cum[k + 1] <= cum[k] {
            k -= 1;
        }
        if k + 1 >= n || cum[k + 1] <= cum[k] {
            return (0, 0.0);
        }
        let t = (d - cum[k]) / (cum[k + 1] - cum[k]);
        (k, if t.is_nan() { 0.0 } else { t.clamp(0.0, 1.0) })
    }

    pub fn point_at(pts: &[LatLon], cum: &[f32], d: f32) -> LatLon {
        if pts.len() < 2 {
            return pts.first().copied().unwrap_or(LatLon::NONE);
        }
        let (k, t) = locate(cum, d);
        pts[k].lerp(&pts[k + 1], t)
    }

    /// Google encoded polyline from pre-scaled integer `(lat, lon)` pairs.
    pub fn encode(pts: impl IntoIterator<Item = (i32, i32)>) -> String {
        fn put(out: &mut String, v: i64) {
            let mut v = if v < 0 { !(v << 1) } else { v << 1 };
            while v >= 0x20 {
                out.push((((v & 0x1f) | 0x20) as u8 + 63) as char);
                v >>= 5;
            }
            out.push((v as u8 + 63) as char);
        }
        let mut out = String::new();
        let (mut plat, mut plon) = (0i64, 0i64);
        for (lat, lon) in pts {
            let (lat, lon) = (i64::from(lat), i64::from(lon));
            put(&mut out, lat - plat);
            put(&mut out, lon - plon);
            (plat, plon) = (lat, lon);
        }
        out
    }

    /// What `encode` was given.
    pub fn decode(s: &str) -> Vec<(i32, i32)> {
        let mut bytes = s.bytes();
        let mut next = || {
            let (mut v, mut shift) = (0i64, 0);
            loop {
                let b = i64::from(bytes.next()?.wrapping_sub(63));
                v |= (b & 0x1f) << shift;
                shift += 5;
                if b & 0x20 == 0 || shift > 55 {
                    break Some(if v & 1 == 1 { !(v >> 1) } else { v >> 1 });
                }
            }
        };
        let (mut out, mut lat, mut lon) = (Vec::new(), 0i64, 0i64);
        while let (Some(dlat), Some(dlon)) = (next(), next()) {
            (lat, lon) = (lat.wrapping_add(dlat), lon.wrapping_add(dlon));
            out.push((lat as i32, lon as i32));
        }
        out
    }
}

/// Uniform square-cell spatial index (mutable `CellGrid` and mmap-friendly `FrozenGrid`).
pub mod grid {
    use crate::flat::{Arr, Flat};
    use rustc_hash::FxHashMap;

    #[inline]
    pub fn cell_of(size: f64, x: f64, y: f64) -> (i32, i32) {
        ((x / size).floor() as i32, (y / size).floor() as i32)
    }
    #[inline]
    fn span(size: f64, x0: f64, y0: f64, x1: f64, y1: f64) -> (i32, i32, i32, i32) {
        let ((a, b), (c, d)) = (cell_of(size, x0, y0), cell_of(size, x1, y1));
        (a, b, c, d)
    }
    pub fn box_cells(size: f64, x0: f64, y0: f64, x1: f64, y1: f64) -> impl Iterator<Item = (i32, i32)> {
        let (a, b, c, d) = span(size, x0, y0, x1, y1);
        (a..=c).flat_map(move |cx| (b..=d).map(move |cy| (cx, cy)))
    }
    pub fn box_cell_count(size: f64, x0: f64, y0: f64, x1: f64, y1: f64) -> i64 {
        let (a, b, c, d) = span(size, x0, y0, x1, y1);
        (c as i64 - a as i64 + 1).max(0).saturating_mul((d as i64 - b as i64 + 1).max(0))
    }

    #[derive(Clone, Debug)]
    pub struct CellGrid<T> {
        size: f64,
        cells: FxHashMap<(i32, i32), Vec<T>>,
    }

    impl<T: Copy> CellGrid<T> {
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
        pub fn box_cell_count(&self, x0: f64, y0: f64, x1: f64, y1: f64) -> i64 {
            box_cell_count(self.size, x0, y0, x1, y1)
        }
        pub fn insert(&mut self, x: f64, y: f64, item: T) {
            self.push(self.cell_of(x, y), item);
        }
        pub fn push(&mut self, c: (i32, i32), item: T) {
            self.cells.entry(c).or_default().push(item);
        }
        pub fn insert_box(&mut self, x0: f64, y0: f64, x1: f64, y1: f64, item: T) {
            let (a, b, c, d) = span(self.size, x0, y0, x1, y1);
            for cx in a..=c {
                for cy in b..=d {
                    self.push((cx, cy), item);
                }
            }
        }
        #[inline]
        pub fn cell(&self, c: (i32, i32)) -> &[T] {
            self.cells.get(&c).map_or(&[], Vec::as_slice)
        }
        pub fn for_box(&self, x0: f64, y0: f64, x1: f64, y1: f64, mut f: impl FnMut(T)) {
            let (a, b, c, d) = span(self.size, x0, y0, x1, y1);
            for cx in a..=c {
                for cy in b..=d {
                    self.cell((cx, cy)).iter().for_each(|&i| f(i));
                }
            }
        }
        pub fn around(&self, x: f64, y: f64, r: f64, f: impl FnMut(T)) {
            self.for_box(x - r, y - r, x + r, y + r, f);
        }
        pub fn cells(&self) -> impl Iterator<Item = ((i32, i32), &[T])> {
            self.cells.iter().map(|(c, v)| (*c, v.as_slice()))
        }
        pub fn sort_cells(&mut self)
        where
            T: Ord,
        {
            self.cells.values_mut().for_each(|v| v.sort_unstable());
        }
        pub fn freeze(self) -> FrozenGrid<T>
        where
            T: Flat,
        {
            let mut cells: Vec<_> = self.cells.into_iter().collect();
            cells.sort_unstable_by_key(|c| c.0);
            let (mut keys, mut off, mut items) =
                (Vec::with_capacity(cells.len()), Vec::with_capacity(cells.len() + 1), Vec::new());
            off.push(0);
            for (k, v) in cells {
                keys.push([k.0, k.1]);
                items.extend_from_slice(&v);
                off.push(items.len() as u32);
            }
            FrozenGrid { size: self.size, keys: keys.into(), off: off.into(), items: items.into() }
        }
    }

    #[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
    #[serde(bound(serialize = "T: serde::Serialize", deserialize = "T: serde::Deserialize<'de>"))]
    pub struct FrozenGrid<T: Flat> {
        size: f64,
        keys: Arr<[i32; 2]>,
        off: Arr<u32>,
        items: Arr<T>,
    }

    impl FrozenGrid<u32> {
        /// Of items that each lie in a box, in the order of their numbers: as `CellGrid::insert_box` of all of them and
        /// `freeze`. `None`: not in it, as is one that would be in more than `most` cells.
        pub fn of_boxes(
            size: f64,
            most: i64,
            boxes: impl Iterator<Item = Option<[f64; 4]>>,
            aside: &crate::flat::Aside,
        ) -> Self {
            let mut at: Vec<([i32; 2], u32)> = Vec::new();
            for (i, b) in boxes.enumerate() {
                let Some([x0, y0, x1, y1]) = b else { continue };
                if box_cell_count(size, x0, y0, x1, y1) <= most {
                    let (a, b, c, d) = span(size, x0, y0, x1, y1);
                    at.extend((a..=c).flat_map(|x| (b..=d).map(move |y| ([x, y], i as u32))));
                }
            }
            at.sort_unstable();
            let (mut keys, mut off, mut items) = (aside.pour(0), aside.pour(0), aside.pour(at.len()));
            let mut last = None;
            for (c, i) in at {
                if last.replace(c) != Some(c) {
                    keys.push(c);
                    off.push(items.len() as u32);
                }
                items.push(i);
            }
            off.push(items.len() as u32);
            FrozenGrid { size, keys: keys.done(), off: off.done(), items: items.done() }
        }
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
            self.for_box(x - r, y - r, x + r, y + r, f);
        }
        pub fn heap_bytes(&self) -> usize {
            self.keys.heap_bytes() + self.off.heap_bytes() + self.items.heap_bytes()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bern_bays() {
        let a = LatLon::from_deg(46.947568, 7.440602);
        let k2 = LatLon::from_deg(46.946648, 7.440871);
        let d = a.dist_m(&k2);
        assert!((d - 104.0).abs() < 3.0, "{d}");
        let (x, y) = a.xy();
        assert!(a.dist_m(&LatLon::from_xy(x, y)) < 0.05);
        assert_eq!(compass8(a.bearing_deg(&k2)), "S");
    }

    #[test]
    fn a_grid_of_boxes_is_the_one_they_are_put_in() {
        let mut r = 7u32;
        let mut next = || {
            r = r.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            f64::from(r >> 16) / 100. - 300.
        };
        let boxes: Vec<[f64; 4]> = (0..300)
            .map(|i| {
                let (x, y) = (next(), next());
                [x, y, x + next().abs() / 20., y + if i == 7 { 9e4 } else { 3. }]
            })
            .collect();
        let (mut one, aside) = (CellGrid::new(10.), crate::flat::Aside::default());
        for (i, b) in boxes.iter().enumerate().filter(|(_, b)| b[3] - b[1] < 1e4) {
            one.insert_box(b[0], b[1], b[2], b[3], i as u32);
        }
        let (one, all) = (one.freeze(), grid::FrozenGrid::of_boxes(10., 2500, boxes.iter().map(|b| Some(*b)), &aside));
        assert_eq!(format!("{one:?}"), format!("{all:?}"));
    }

    #[test]
    fn local_frame() {
        let f = LocalFrame::at_deg(46.948, 7.4474);
        let p = f.ll((120.0, -45.0));
        let (x, y) = f.xy(p);
        assert!((x - 120.0).abs() < 0.01 && (y + 45.0).abs() < 0.01);
        assert!((f.origin.dist_m(&p) - 120f32.hypot(45.0)).abs() < 0.05);
        let w = LocalFrame::at_deg(0.0, -120.0);
        assert_eq!(w.ll(w.xy(LatLon::from_deg(0.0, 120.0))), LatLon::from_deg(0.0, 120.0));
        let (x32, y32) = f.xy32(p);
        assert!((x32 as f64 - x).abs() < 1e-3 && (y32 as f64 - y).abs() < 1e-3);
        let (t, d) = project_on_segment(&f.ll((50.0, 10.0)), &f.ll((0.0, 0.0)), &f.ll((100.0, 0.0)));
        assert!((t - 0.5).abs() < 1e-3 && (d - 10.0).abs() < 0.02);
        let sq = [f.ll((0.0, 0.0)), f.ll((10.0, 0.0)), f.ll((10.0, 10.0)), f.ll((0.0, 10.0))];
        let hole = [f.ll((4.0, 4.0)), f.ll((6.0, 4.0)), f.ll((6.0, 6.0)), f.ll((4.0, 6.0))];
        assert!(in_ring_deg(f.ll((2.0, 5.0)), &sq) && !in_ring_deg(f.ll((12.0, 5.0)), &sq));
        assert!(
            !in_rings_deg(f.ll((5.0, 5.0)), &[&sq[..], &hole[..]])
                && in_rings_deg(f.ll((2.0, 5.0)), &[&sq[..], &hole[..]])
        );
    }

    #[test]
    fn bbox_around_saturates_near_poles() {
        for (lat, lon, r) in
            [(90.0, 180.0, 1000.0), (-90.0, -180.0, 1000.0), (89.9999, 179.0, 50_000.0), (46.8, 8.2, 1e12)]
        {
            let c = LatLon::from_deg(lat, lon);
            let b = BBox::around(c, r);
            assert!(
                b.min.lat <= c.lat && c.lat <= b.max.lat && b.min.lon <= c.lon && c.lon <= b.max.lon && b.contains(&c)
            );
        }
    }

    #[test]
    fn planar_segments_and_rings() {
        use planar::*;
        let (a, b) = ((0.0, 0.0), (10.0, 0.0));
        assert_eq!(project((5.0, 3.0), a, b), (0.5, (5.0, 0.0), 3.0));
        assert_eq!(seg_dist((-3.0, 4.0), a, b), 5.0);
        assert_eq!(seg_t((1.0f32, 1.0), (2.0, 2.0), (2.0, 2.0)), 0.0);
        assert_eq!(seg_param((-5.0, 1.0), a, b), -0.5);
        assert!(orient(a, b, (3.0, 1.0)) > 0.0 && orient(a, b, (3.0, -1.0)) < 0.0);
        assert!(crosses(a, b, (5.0, -1.0), (5.0, 1.0)) && !crosses(a, b, (5.0, 0.0), (5.0, 1.0)));
        assert_eq!(hit(a, b, (5.0, 0.0), (5.0, 1.0)), Some(0.5));
        assert_eq!(hit(a, b, (0.0, 1.0), (10.0, 1.0)), None);
        assert_eq!(hit(a, b, (11.0, -1.0), (11.0, 1.0)), None);

        let sq: Vec<Pt<f64>> = vec![(0.0, 0.0), (10.0, 0.0), (10.0, 10.0), (0.0, 10.0)];
        let hole: Vec<Pt<f64>> = vec![(4.0, 4.0), (6.0, 4.0), (6.0, 6.0), (4.0, 6.0)];
        assert!(in_ring((5.0, 5.0), &sq) && !in_ring((15.0, 5.0), &sq));
        let both = [sq.clone(), hole];
        assert!(!in_rings((5.0, 5.0), &both) && in_rings((2.0, 5.0), &both));
        assert_eq!(rings_dist((5.0, 5.0), &both), 1.0);
        assert_eq!(rings_dist::<f64, Vec<Pt<f64>>>((5.0, 5.0), &[]), f64::INFINITY);
        assert_eq!(signed_area(&sq), 100.0);
        assert_eq!(centroid(&sq), (5.0, 5.0));
        assert_eq!(centroid(&[(0.0, 0.0), (2.0, 0.0)]), (1.0, 0.0));
    }

    #[test]
    fn polyline_along() {
        use polyline::*;
        for way in [
            vec![],
            vec![(0, 0)],
            vec![
                (473_769_000, 85_417_000),
                (473_768_999, -85_417_001),
                (-900_000_000, 1_800_000_000),
                (900_000_000, -1_800_000_000),
            ],
        ] {
            assert_eq!(decode(&encode(way.iter().copied())), way);
        }
        assert_eq!(decode("_"), vec![]);
        let f = LocalFrame::at_deg(46.948, 7.4474);
        let l = [f.ll((0.0, 0.0)), f.ll((100.0, 0.0)), f.ll((100.0, 0.0)), f.ll((100.0, 200.0))];
        let cum = cum_m(&l);
        assert!((cum[1] - 100.0).abs() < 0.01 && cum[2] == cum[1] && (cum[3] - 300.0).abs() < 0.02);
        assert!((length_m(&l) - cum[3]).abs() < 1e-3);
        assert!(point_at(&l, &cum, 50.0).dist_m(&f.ll((50.0, 0.0))) < 0.02);
        assert!(point_at(&l, &cum, 200.0).dist_m(&f.ll((100.0, 100.0))) < 0.02);
        assert_eq!(point_at(&l, &cum, -5.0), l[0]);
        assert_eq!(point_at(&l, &cum, 1e6), l[3]);
        assert_eq!(point_at(&l[..1], &cum[..1], 3.0), l[0]);
        assert_eq!(locate(&cum, cum[1]), (0, 1.0));
        assert_eq!(locate(&[0.0, 0.0, 5.0, 5.0], 0.0), (1, 0.0));
        assert_eq!(locate(&[0.0, 5.0, 5.0], 9.0), (0, 1.0));
        assert_eq!(locate(&[0.0, 0.0], 1.0), (0, 0.0));
        assert_eq!(locate(&[0.0], 1.0), (0, 0.0));
        assert_eq!(point_at(&[], &[], 3.0), LatLon::NONE);
        assert_eq!(locate(&cum, f32::NAN).1, 0.0);
    }

    #[test]
    fn spatial_grid() {
        use grid::*;
        let mut g = CellGrid::new(10.0);
        g.insert(5.0, 5.0, 1u32);
        g.insert(-5.0, 5.0, 2);
        g.insert(15.0, -5.0, 3);
        g.insert_box(0.0, 0.0, 25.0, 5.0, 4);
        assert_eq!(g.cell_of(-0.1, 10.0), (-1, 1));
        assert_eq!(g.cell((0, 0)), &[1, 4]);
        assert_eq!(g.box_cell_count(0.0, 0.0, 25.0, 5.0), 3);
        assert_eq!(g.box_cell_count(5.0, 5.0, -5.0, -5.0), 0);
        assert_eq!(g.box_cell_count(-1e12, -1e12, 1e12, 1e12), i64::MAX);
        assert_eq!(g.box_cell_count(f32::MAX as f64, f32::MAX as f64, f32::MIN as f64, f32::MIN as f64), 0);
        assert_eq!(box_cells(10.0, 0.0, 0.0, 25.0, 5.0).collect::<Vec<_>>(), [(0, 0), (1, 0), (2, 0)]);
        let (mut seen, mut seen2) = (Vec::new(), Vec::new());
        g.around(5.0, 5.0, 6.0, |i| seen.push(i));
        assert_eq!(seen, [2, 1, 4, 3, 4]);
        let f = g.clone().freeze();
        f.around(5.0, 5.0, 6.0, |i| seen2.push(i));
        assert_eq!(seen, seen2);
        assert_eq!(f.cell((2, 0)), &[4]);
        assert_eq!(f.cell((9, 9)), &[] as &[u32]);
        assert!(f.heap_bytes() > 0);
    }
}
