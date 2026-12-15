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
            let (x, y) = conformal::xy(p);
            let r = conformal::radius_bound(p, max_m as f64);
            grid.around(x, y, r, |o| {
                if o as usize == s {
                    return;
                }
                let d = p.dist_m(&tt.stops[o as usize].pos);
                if d < max_m {
                    out.push((o, (d * detour).round().min(65_535.0) as u16));
                }
            });
            out.sort_unstable();
            out
        })
        .collect();
    let total: usize = lists.iter().map(Vec::len).sum();
    let mut fp = Footpaths { off: Vec::with_capacity(n + 1).into(), to: Vec::with_capacity(total).into(), var_m: Vec::with_capacity(total).into(), fix_s: vec![0; total].into(), ..Default::default() };
    fp.off.push(0);
    for l in &lists {
        for &(to, v) in l {
            fp.to.push(to);
            fp.var_m.push(v);
        }
        fp.off.push(fp.to.len() as u32);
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
        // At 55°N (Flensburg), legacy LatLon::xy() stretches east–west by ~19 %,
        // which would push a 390 m pair past a 1.03× cell boundary and miss it.
        let mut b = Builder::new();
        let lat: f64 = 55.0;
        let lon0 = 9.43;
        let dlon = 390.0 / (M_PER_DEG_LAT * lat.to_radians().cos());
        let a = b.stop("A");
        let c = b.stop("C");
        let mut tt = b.build().tt;
        tt.stops.to_mut()[a as usize].pos = LatLon::from_deg(lat, lon0);
        tt.stops.to_mut()[c as usize].pos = LatLon::from_deg(lat, lon0 + dlon);

        let fp = crowfly_footpaths(&tt, 400.0, 1.0);
        assert_eq!(&fp.to[fp.off[a as usize] as usize..fp.off[a as usize + 1] as usize], &[c]);
        assert_eq!(&fp.to[fp.off[c as usize] as usize..fp.off[c as usize + 1] as usize], &[a]);
        let d = fp.var_m[fp.off[a as usize] as usize];
        assert!((388..=392).contains(&d), "unexpected distance {d} m");
    }
}
