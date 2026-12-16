//! Vehicles under way in a map window.
//!
//! Answered space-first via the static mapped tile → patterns index
//! (`RaptorIndex::pat_grid`, `VEH_CELL = 0.05°`) and per-pattern delay bounds
//! (`crate::live_cache::PatDelays`), so work scales strictly with the patterns
//! touching `bbox` and their active trips around `now` — independent of the
//! rest of the network and without any per-date vehicle bucket cache on the heap.

use crate::index::VEH_CELL;
use crate::{Router, VehicleSeg, EARLY_SLACK};
use kante_core::geo::grid::cell_of;
use kante_core::geo::{BBox, LatLon};
use kante_core::time::{Date, Secs};
use kante_core::{LiveView, PatternIdx};

/// A vehicle is looked for this long past its arrival at its terminus: the server gives a hop too short for its vehicle
/// the time it needs, up to a minute more (`kante-server`'s `motion::BORROW_S`), and decides itself when it has ended.
const END_SLACK: Secs = 60;

/// Does the straight segment `a`–`b` touch `bbox`? (Liang–Barsky clipping.)
fn segment_hits(a: &LatLon, b: &LatLon, bbox: &BBox) -> bool {
    if bbox.contains(a) || bbox.contains(b) {
        return true;
    }
    let (x0, y0) = (a.lon as f64, a.lat as f64);
    let (dx, dy) = (b.lon as f64 - x0, b.lat as f64 - y0);
    let (mut t0, mut t1) = (0.0f64, 1.0f64);
    for (p, q) in [
        (-dx, x0 - bbox.min.lon as f64),
        (dx, bbox.max.lon as f64 - x0),
        (-dy, y0 - bbox.min.lat as f64),
        (dy, bbox.max.lat as f64 - y0),
    ] {
        if p == 0.0 {
            if q < 0.0 {
                return false;
            }
        } else {
            let r = q / p;
            if p < 0.0 {
                t0 = t0.max(r);
            } else {
                t1 = t1.min(r);
            }
            if t0 > t1 {
                return false;
            }
        }
    }
    true
}

pub(crate) fn vehicles(rt: &Router, bbox: &BBox, date: Date, now: Secs, live: Option<&dyn LiveView>) -> Vec<VehicleSeg> {
    if bbox.min.lat > bbox.max.lat || bbox.min.lon > bbox.max.lon {
        return Vec::new();
    }
    let tt = &*rt.tt;
    let ix = &rt.ix;
    let days = rt.day_set(date);
    let shape_bounds = rt.shape_bounds();

    let pat_delays = live.and_then(|l| crate::live_cache::pat_delays(tt, l));
    let global_max_delay = live.map_or(0, |l| l.max_delay().max(0));
    let global_early = if live.is_some() { EARLY_SLACK } else { 0 };

    // Query the static mapped tile → patterns index with a 1-cell halo (~5 km) so curved
    // shapes that bend slightly outside the straight stop-to-stop cell are still found.
    let (cx0, cy0) = cell_of(VEH_CELL, bbox.min.lon as f64, bbox.min.lat as f64);
    let (cx1, cy1) = cell_of(VEH_CELL, bbox.max.lon as f64, bbox.max.lat as f64);
    let mut cands: Vec<PatternIdx> = Vec::new();
    ix.pat_grid.for_cell_box(
        cx0.saturating_sub(1),
        cy0.saturating_sub(1),
        cx1.saturating_add(1),
        cy1.saturating_add(1),
        |_, _, pats| {
            for &p in pats {
                if days.pat_active_any(p) {
                    cands.push(p);
                }
            }
        },
    );
    cands.sort_unstable();
    cands.dedup();

    let mut out = Vec::new();
    for p in cands {
        let pat = &tt.patterns[p as usize];
        let n = pat.n_stops as usize;
        if n < 2 {
            continue;
        }
        // Zero-copy pattern bounding box reject (stop box + shape box if attached).
        let hits_pat_box = ix.pat_bbox[p as usize].intersects(bbox)
            || shape_bounds.and_then(|sb| sb.pattern_box(p)).is_some_and(|b| b.intersects(bbox));
        if !hits_pat_box {
            continue;
        }

        let mut h = days.pat(p);
        let max_dwell0 = ix.pat_max_dwell0[p as usize];
        let stops = tt.pattern_stops(p);

        for d in 0..3usize {
            if !days.pat_active_on(d, p) {
                continue;
            }
            let shift = days.shift(d as i32 - 1);
            let t = now - shift;
            let tdate = date + d as Date - 1;
            let (back, early, pat_has_live) = match (live, &pat_delays) {
                (None, _) => (0, 0, false),
                (Some(_), Some(pd)) => match pd.get(tdate, p) {
                    Some(b) => (b.late, b.early, true),
                    None => (0, 0, false),
                },
                (Some(_), None) => (global_max_delay, global_early, true),
            };
            // Quick pattern-span check before touching departure columns.
            if h.max.saturating_add(back).saturating_add(END_SLACK) < t || h.min.saturating_sub(early) > t {
                continue;
            }

            let (dep0_col, trips, exact) = days.column(&mut h, d, 0);
            if trips.is_empty() {
                continue;
            }
            // Column `n - 1` stores prefix-max `trip_end`, guaranteed monotonically non-decreasing.
            let (end_col, _, _) = days.column(&mut h, d, n - 1);
            let lo_cut = t.saturating_sub(back).saturating_sub(END_SLACK);
            let hi_cut = t.saturating_add(early).saturating_add(max_dwell0);
            let lo = end_col.partition_point(|&e| e < lo_cut);
            if lo >= trips.len() {
                continue;
            }
            let hi = dep0_col.partition_point(|&d0| d0 <= hi_cut);
            if lo >= hi {
                continue;
            }

            for &trip in &trips[lo..hi] {
                if !exact && !tt.trip_active(trip, tdate) {
                    continue;
                }
                let lv = if pat_has_live { live.and_then(|l| l.trip(tdate, trip)) } else { None };
                if lv.is_some_and(|l| l.cancelled) {
                    continue;
                }
                let times = tt.trip_times(trip);
                let arr = |i: usize| times.get(2 * i) + lv.map_or(0, |l| l.arr_delay_at(i));
                let dep = |i: usize| times.get(2 * i + 1) + lv.map_or(0, |l| l.dep_delay_at(i));
                // First position the vehicle has not left yet.
                // (the server's physical times may bring it into its terminus up to END_SLACK later: still under way)
                let Some(i) = (0..n).find(|&i| t < dep(i)).or_else(|| (t < arr(n - 1) + END_SLACK).then_some(n - 1)) else {
                    continue;
                };
                let pos_of = |i: usize| &tt.stops[stops[i] as usize].pos;
                // within END_SLACK of its arrival at its terminus: on its last hop still, as the server may have it
                let last_leg = i + 1 == n && t >= arr(i);
                if t >= arr(i) && !last_leg {
                    // Standing at stop `i`; a vehicle at its terminus is no longer under way.
                    if i + 1 < n && bbox.contains(pos_of(i)) {
                        out.push(VehicleSeg { trip, date: tdate, pos: i as u16, dwell: true, dep: dep(i) + shift, arr: arr(i + 1) + shift });
                    }
                } else if i > 0
                    && (segment_hits(pos_of(i - 1), pos_of(i), bbox)
                        // the way of the hop, and of those beside it: over a stop skipped today the vehicle is placed
                        // on the way between the stops it serves
                        || shape_bounds.is_some_and(|sb| (i.saturating_sub(2)..=i.min(n - 2)).any(|k| sb.hop_hits(p, k, bbox))))
                {
                    out.push(VehicleSeg { trip, date: tdate, pos: i as u16 - 1, dwell: false, dep: dep(i - 1) + shift, arr: arr(i) + shift });
                }
            }
        }
    }
    // Deterministic `(date, 15-min bucket, trip)` order that depends only on each
    // trip's own schedule and the query time (never on `global_max_delay`, other
    // feeds' live data, or how many patterns/tiles exist in the network).
    const BUCKET: Secs = 900;
    let b_lo = [0, 1, 2].map(|d| {
        let t = now - days.shift(d as i32 - 1);
        (t - END_SLACK).max(0) / BUCKET
    });
    out.sort_unstable_by_key(|v| {
        let d = (v.date - date + 1).clamp(0, 2) as usize;
        let b0 = tt.trip_times(v.trip).get(1).max(0) / BUCKET;
        (v.date, b0.max(b_lo[d]), v.trip)
    });
    out
}

#[cfg(test)]
mod tests {
    use crate::testutil::{hm, Builder, TestLive, D0};
    use crate::{Router, VehicleSeg};
    use kante_core::geo::{BBox, LatLon};
    use kante_core::{Mode, TripLive};
    use std::sync::Arc;

    #[test]
    fn vehicles_dwell_at_stop0_and_arr_delay_past_dep_delay() {
        let mut b = Builder::new();
        let a = b.stop_at("A", 0.0, 0.0);
        let z = b.stop_at("Z", 3000.0, 0.0);
        let line = b.line("R", Mode::Rail);
        let p = b.pattern(line, &[a, z]);
        // Dwelling at stop 0 from 07:55 to 08:05, arriving at Z at 08:15.
        let t = b.trip_on(p, 0, &[(hm(7, 55), hm(8, 5)), (hm(8, 15), hm(8, 15))]);
        let built = b.build();
        let rt = Router::new(Arc::new(built.tt));
        let trip = built.trips[t];
        let all = BBox::around(LatLon::from_xy(1500.0, 0.0), 5000.0);

        // Dwelling at stop 0 at 08:00 must be found via pat_max_dwell0.
        assert_eq!(
            rt.vehicles(&all, D0, hm(8, 0), None),
            vec![VehicleSeg { trip, date: D0, pos: 0, dwell: true, dep: hm(8, 5), arr: hm(8, 15) }]
        );

        // Live: dep_delay = 0 everywhere, but terminus arr_delay = +20 min (arr_delay > dep_delay!).
        let mut live = TestLive::default();
        live.map.insert(
            (D0, trip),
            TripLive { arr_delay: vec![0, 1200], dep_delay: vec![0, 0], observed_pos: -1, ..Default::default() },
        );
        // At 08:30 (15 min past scheduled end, still 5 min before live arrival at 08:35), must be found!
        assert_eq!(
            rt.vehicles(&all, D0, hm(8, 30), Some(&live)),
            vec![VehicleSeg { trip, date: D0, pos: 0, dwell: false, dep: hm(8, 5), arr: hm(8, 35) }]
        );

        // Live: running 10 min early (more than EARLY_SLACK = 5 min!) -> departing at 07:55, arriving 08:05.
        let mut early_live = TestLive::default();
        early_live.map.insert(
            (D0, trip),
            TripLive { arr_delay: vec![-600, -600], dep_delay: vec![-600, -600], observed_pos: -1, ..Default::default() },
        );
        assert_eq!(
            rt.vehicles(&all, D0, hm(7, 50), Some(&early_live)),
            vec![VehicleSeg { trip, date: D0, pos: 0, dwell: true, dep: hm(7, 55), arr: hm(8, 5) }]
        );
    }

    #[test]
    fn vehicles_spatial_isolation_and_per_pattern_delay_bounds() {
        let mut b = Builder::new();
        // Local pattern near (0, 0)
        let a = b.stop_at("A", 0.0, 0.0);
        let m = b.stop_at("M", 2000.0, 0.0);
        // Distant pattern 200 km away with a 3-hour delay
        let far1 = b.stop_at("F1", 200_000.0, 200_000.0);
        let far2 = b.stop_at("F2", 205_000.0, 200_000.0);
        let l = b.line("L", Mode::Bus);
        let p_loc = b.pattern(l, &[a, m]);
        let p_far = b.pattern(l, &[far1, far2]);
        let t_loc = b.trip(p_loc, &[hm(8, 0), hm(8, 20)]);
        let t_far = b.trip(p_far, &[hm(6, 0), hm(6, 20)]);
        let built = b.build();
        let rt = Router::new(Arc::new(built.tt));

        let mut live = TestLive::default();
        live.delay(D0, built.trips[t_far], 2, 0, 3 * 3600);
        let local_box = BBox::around(LatLon::from_xy(1000.0, 0.0), 3000.0);
        let v = rt.vehicles(&local_box, D0, hm(8, 10), Some(&live));
        assert_eq!(v.len(), 1);
        assert_eq!(v[0].trip, built.trips[t_loc]);
        // After local trip finishes, distant 3h delay does not pull local trip back in.
        assert!(rt.vehicles(&local_box, D0, hm(8, 25), Some(&live)).is_empty());
    }

    #[test]
    fn vehicles_order_does_not_depend_on_distant_global_max_delay() {
        let mut b = Builder::new();
        let a = b.stop_at("A", 0.0, 0.0);
        let m = b.stop_at("M", 2000.0, 0.0);
        let far1 = b.stop_at("F1", 200_000.0, 200_000.0);
        let far2 = b.stop_at("F2", 205_000.0, 200_000.0);
        let l1 = b.line("L1", Mode::Rail);
        let l2 = b.line("L2", Mode::Rail);
        let p1 = b.pattern(l1, &[a, m]);
        let p2 = b.pattern(l2, &[a, m]);
        let p_far = b.pattern(l1, &[far1, far2]);
        // Earlier trip index starts later (07:50, bucket 31); later trip index starts earlier (07:10, bucket 28).
        // Both are under way at 08:10 (query bucket 32).
        let t1 = b.trip(p1, &[hm(7, 50), hm(8, 30)]);
        let t2 = b.trip(p2, &[hm(7, 10), hm(8, 30)]);
        let t_far = b.trip(p_far, &[hm(6, 0), hm(6, 20)]);
        let built = b.build();
        let rt = Router::new(Arc::new(built.tt));

        let local_box = BBox::around(LatLon::from_xy(1000.0, 0.0), 3000.0);
        let base_ids: Vec<_> = rt.vehicles(&local_box, D0, hm(8, 10), None).into_iter().map(|v| v.trip).collect();
        assert_eq!(base_ids, vec![built.trips[t1], built.trips[t2]]);

        // A delayed trip in another country/date raises global `max_delay` to 2 h.
        // Local Swiss vehicle order must stay identical.
        let mut live = TestLive::default();
        live.delay(D0 + 4, built.trips[t_far], 2, 0, 7200);
        let live_ids: Vec<_> = rt.vehicles(&local_box, D0, hm(8, 10), Some(&live)).into_iter().map(|v| v.trip).collect();
        assert_eq!(live_ids, base_ids);
    }
}
