//! Flat geometry in metres, points as `(x, y)` in `f32` or `f64` (whichever
//! the caller works in: the same code, its precision kept). Rings are open or
//! closed (a repeated first point adds a segment of no length) and tested
//! even–odd, so holes are just more rings.

use std::ops::{Add, Div, Mul, Neg, Sub};

/// `f32` or `f64`.
pub trait Real: Copy + PartialOrd + Add<Output = Self> + Sub<Output = Self> + Mul<Output = Self> + Div<Output = Self> + Neg<Output = Self> {
    const ZERO: Self;
    const ONE: Self;
    /// A segment's squared length (m²) at or below which it is a point.
    const TINY2: Self;
    fn sqrt(self) -> Self;
    fn abs(self) -> Self;
    fn from_f64(v: f64) -> Self;
}

impl Real for f32 {
    const ZERO: f32 = 0.0;
    const ONE: f32 = 1.0;
    const TINY2: f32 = 1e-9;
    #[inline]
    fn sqrt(self) -> f32 {
        f32::sqrt(self)
    }
    #[inline]
    fn abs(self) -> f32 {
        f32::abs(self)
    }
    #[inline]
    fn from_f64(v: f64) -> f32 {
        v as f32
    }
}

impl Real for f64 {
    const ZERO: f64 = 0.0;
    const ONE: f64 = 1.0;
    const TINY2: f64 = 1e-12;
    #[inline]
    fn sqrt(self) -> f64 {
        f64::sqrt(self)
    }
    #[inline]
    fn abs(self) -> f64 {
        f64::abs(self)
    }
    #[inline]
    fn from_f64(v: f64) -> f64 {
        v
    }
}

/// A point, metres east and north.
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

/// Twice the signed area of the triangle a, b, c: positive when c lies left of a → b.
#[inline]
pub fn orient<T: Real>(a: Pt<T>, b: Pt<T>, c: Pt<T>) -> T {
    (b.0 - a.0) * (c.1 - a.1) - (b.1 - a.1) * (c.0 - a.0)
}

#[inline]
pub fn dist<T: Real>(a: Pt<T>, b: Pt<T>) -> T {
    let (dx, dy) = (a.0 - b.0, a.1 - b.1);
    (dx * dx + dy * dy).sqrt()
}

/// The point a share `t` of the way from a to b.
#[inline]
pub fn lerp<T: Real>(a: Pt<T>, b: Pt<T>, t: T) -> Pt<T> {
    (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)
}

/// Where p's foot lies on the line through a and b: 0 at a, 1 at b, beyond them outside 0..=1 (0 for a segment of
/// no length).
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

/// How far along a → b (0..=1) its point nearest p is (0 for a segment of no length).
#[inline]
pub fn seg_t<T: Real>(p: Pt<T>, a: Pt<T>, b: Pt<T>) -> T {
    clamp01(seg_param(p, a, b))
}

/// p's nearest point on a → b: (how far along, 0..=1; the point; the distance to it).
#[inline]
pub fn project<T: Real>(p: Pt<T>, a: Pt<T>, b: Pt<T>) -> (T, Pt<T>, T) {
    let t = seg_t(p, a, b);
    let q = lerp(a, b, t);
    (t, q, dist(p, q))
}

/// The distance from p to the segment a → b.
#[inline]
pub fn seg_dist<T: Real>(p: Pt<T>, a: Pt<T>, b: Pt<T>) -> T {
    project(p, a, b).2
}

/// The segments of a ring, the last back to the first.
#[inline]
pub fn ring_segments<T: Real>(ring: &[Pt<T>]) -> impl Iterator<Item = (Pt<T>, Pt<T>)> + '_ {
    let n = ring.len();
    (0..n).map(move |i| (ring[i], ring[(i + 1) % n]))
}

/// Is p inside the ring (even–odd)?
pub fn in_ring<T: Real>(p: Pt<T>, ring: &[Pt<T>]) -> bool {
    in_ring_by(p, ring.len(), |i| ring[i])
}

/// [`in_ring`] for a ring of `n` points given by `at`.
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

/// Is p inside the rings taken together (even–odd: an outline and its holes)?
pub fn in_rings<T: Real, R: AsRef<[Pt<T>]>>(p: Pt<T>, rings: &[R]) -> bool {
    rings.iter().fold(false, |inside, r| inside != in_ring(p, r.as_ref()))
}

/// The distance from p to the nearest outline of the rings (infinite for none).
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

/// Signed area (positive counter-clockwise).
pub fn signed_area<T: Real>(ring: &[Pt<T>]) -> T {
    let mut s = T::ZERO;
    for (a, b) in ring_segments(ring) {
        s = s + (a.0 * b.1 - b.0 * a.1);
    }
    s * T::from_f64(0.5)
}

/// Area centroid of a ring; the mean of its points when it has no area (under 1e-6 m²).
pub fn centroid<T: Real>(ring: &[Pt<T>]) -> Pt<T> {
    let n = ring.len();
    let a = signed_area(ring);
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

/// Do p → q and u → v cross at a point inside both (touching or running along does not count)?
#[inline]
pub fn crosses<T: Real>(p: Pt<T>, q: Pt<T>, u: Pt<T>, v: Pt<T>) -> bool {
    let z = T::ZERO;
    let (d1, d2, d3, d4) = (orient(p, q, u), orient(p, q, v), orient(u, v, p), orient(u, v, q));
    ((d1 > z && d2 < z) || (d1 < z && d2 > z)) && ((d3 > z && d4 < z) || (d3 < z && d4 > z))
}

/// Where p → q meets u → v, as the share along p → q; touching counts (a crossing at an end of either segment, to
/// 1e-5 of its length). None when they are parallel or apart.
pub fn hit<T: Real>(p: Pt<T>, q: Pt<T>, u: Pt<T>, v: Pt<T>) -> Option<T> {
    let (rx, ry) = (q.0 - p.0, q.1 - p.1);
    let (dx, dy) = (v.0 - u.0, v.1 - u.1);
    let den = rx * dy - ry * dx;
    if den.abs() < T::from_f64(1e-9) {
        return None;
    }
    let (wx, wy) = (u.0 - p.0, u.1 - p.1);
    let t = (wx * dy - wy * dx) / den;
    let s = (wx * ry - wy * rx) / den;
    let (lo, hi) = (T::from_f64(-1e-5), T::from_f64(1.0 + 1e-5));
    (t >= lo && t <= hi && s >= lo && s <= hi).then_some(t)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn segments() {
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
    }

    #[test]
    fn rings() {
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
}
