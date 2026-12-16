//! Straight-line footpaths: the fallback when no walking network is linked.

use kante_core::geo::{conformal, CellGrid};
use kante_core::{Footpaths, StopIdx, Timetable};
use rayon::prelude::*;

/// Footpaths between all pairs of stops closer than `max_m` as the crow
/// flies: `var_m = distance × detour`, `fix_s = 0`. Symmetric, no self-entries,
/// each stop's list sorted by target.
pub fn crowfly_footpaths(tt: &Timetable, max_m: f32, detour: f32) -> Footpaths {
    let n = tt.stops.len();
    // Conformal Mercator grid: isotropic across all of DACH (and up to 85°N);
    // `conformal::radius_bound(p, max_m)` bounds the search box at every latitude.
    let mut grid = CellGrid::new(max_m.max(1.0) as f64);
    for s in 0..n {
        let p = tt.stops[s].pos;
        if !p.is_none() {
            let (x, y) = conformal::xy(p);
            grid.insert(x, y, s as StopIdx);
        }
    }
    let lists: Vec<Vec<(StopIdx, u16)>> = (0..n)
        .into_par_iter()
        .map(|s| {
            let mut out = Vec::new();
            let p = tt.stops[s].pos;
            if p.is_none() {
                return out;
            }
            let ((x, y), r) = (conformal::xy(p), conformal::radius_bound(p, max_m as f64));
            grid.around(x, y, r, |o| if o as usize != s {
                let d = p.dist_m(&tt.stops[o as usize].pos);
                if d < max_m { out.push((o, (d * detour).round().min(65_535.0) as u16)); }
            });
            out.sort_unstable();
            out
        })
        .collect();
    let total: usize = lists.iter().map(Vec::len).sum();
    let mut fp = Footpaths { off: Vec::with_capacity(n + 1).into(), edges: Vec::with_capacity(total).into(), ..Default::default() };
    fp.off.push(0);
    for l in &lists {
        for &(to, var_m) in l {
            fp.edges.push(kante_core::FootpathEdge { to, var_m, fix_s: 0 });
        }
        fp.off.push(fp.edges.len() as u32);
    }
    fp
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::Builder;
    use kante_core::geo::{LatLon, M_PER_DEG_LAT};

    #[test]
    fn crowfly_exact_at_flensburg_latitude() {
        // At 55°N (Flensburg), legacy LatLon::xy() stretches E–W by ~19 %, which would miss a 390 m pair.
        let (mut b, lat, lon0) = (Builder::new(), 55.0_f64, 9.43);
        let (a, c, dlon) = (b.stop("A"), b.stop("C"), 390.0 / (M_PER_DEG_LAT * lat.to_radians().cos()));
        let mut tt = b.build().tt;
        (tt.stops.to_mut()[a as usize].pos, tt.stops.to_mut()[c as usize].pos) = (LatLon::from_deg(lat, lon0), LatLon::from_deg(lat, lon0 + dlon));
        let fp = crowfly_footpaths(&tt, 400.0, 1.0);
        assert_eq!((fp.row(a).iter().map(|e| e.to).collect::<Vec<_>>(), fp.row(c).iter().map(|e| e.to).collect::<Vec<_>>()), (vec![c], vec![a]));
        assert!((388..=392).contains(&fp.row(a)[0].var_m), "unexpected distance {} m", fp.row(a)[0].var_m);
    }
}
