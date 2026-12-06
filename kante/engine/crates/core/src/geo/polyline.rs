//! Lines of [`LatLon`] measured along their length (metres, by [`LatLon::dist_m`]).

use super::{planar, LatLon, LocalFrame};

/// The cumulative lengths: `cum[k]` from the first point to point k.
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

/// The line's length.
pub fn length_m(pts: &[LatLon]) -> f32 {
    pts.windows(2).map(|w| w[0].dist_m(&w[1])).sum()
}

/// Where `d` metres along a line measured as `cum` lies: the segment (from point k to k + 1) and how far along it
/// (0..=1). The first segment with a length that reaches `d`, clamped to the line (the first or last segment with a
/// length); (0, 0) for a line with no length.
pub fn locate(cum: &[f32], d: f32) -> (usize, f32) {
    let n = cum.len();
    let mut k = cum.partition_point(|&c| c < d).clamp(1, n.max(2) - 1) - 1;
    // past segments of no length to one with a length (forwards, else backwards)
    while k + 2 < n && cum[k + 1] <= cum[k] {
        k += 1;
    }
    while k > 0 && k + 1 < n && cum[k + 1] <= cum[k] {
        k -= 1;
    }
    if k + 1 >= n || cum[k + 1] <= cum[k] {
        return (0, 0.0);
    }
    (k, ((d - cum[k]) / (cum[k + 1] - cum[k])).clamp(0.0, 1.0))
}

/// The point `d` metres along a line measured as `cum` (clamped to the line).
pub fn point_at(pts: &[LatLon], cum: &[f32], d: f32) -> LatLon {
    if pts.len() < 2 {
        return pts[0];
    }
    let (k, t) = locate(cum, d);
    pts[k].lerp(&pts[k + 1], t)
}

/// Where p lies along a line: its nearest point (the first nearest), in metres of a frame at p.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct OnLine {
    /// The segment, from point `seg` to `seg + 1`.
    pub seg: usize,
    /// How far along it, 0..=1.
    pub t: f32,
    /// Metres from p.
    pub dist: f32,
}

/// p's nearest point on the line (None for fewer than two points).
pub fn project(pts: &[LatLon], p: LatLon) -> Option<OnLine> {
    let f = LocalFrame::new(p);
    let mut best: Option<OnLine> = None;
    let mut prev = f.xy32(*pts.first()?);
    for (k, q) in pts.iter().enumerate().skip(1) {
        let b = f.xy32(*q);
        let (t, _, d) = planar::project((0.0, 0.0), prev, b);
        if best.is_none_or(|x| d < x.dist) {
            best = Some(OnLine { seg: k - 1, t, dist: d });
        }
        prev = b;
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn along() {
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
        assert_eq!(locate(&cum, cum[1]), (0, 1.0), "the end of the first segment, not the start of the third");
        assert_eq!(locate(&[0.0, 0.0, 5.0, 5.0], 0.0), (1, 0.0), "the segment with a length");
        assert_eq!(locate(&[0.0, 5.0, 5.0], 9.0), (0, 1.0));
        assert_eq!(locate(&[0.0, 0.0], 1.0), (0, 0.0));
        assert_eq!(locate(&[0.0], 1.0), (0, 0.0));
        let on = project(&l, f.ll((110.0, 150.0))).unwrap();
        assert_eq!(on.seg, 2);
        assert!((on.dist - 10.0).abs() < 0.02 && (on.t - 0.75).abs() < 1e-3);
        assert_eq!(project(&l[..1], l[0]), None);
    }
}
