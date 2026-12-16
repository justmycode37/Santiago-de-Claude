//! Vehicles under way in a map window, answered space-first via `RaptorIndex::pat_grid` (`VEH_CELL = 0.05°`)
//! and `crate::live_cache::PatDelays` (scales with patterns touching `bbox`, zero per-date heap cache).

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
    let (tt, ix, days, shape_bounds) = (&*rt.tt, &rt.ix, rt.day_set(date), rt.shape_bounds());
    let pat_delays = live.and_then(|l| crate::live_cache::pat_delays(tt, l));
    let (global_max_delay, global_early) = (live.map_or(0, |l| l.max_delay().max(0)), if live.is_some() { EARLY_SLACK } else { 0 });

    // Query mapped tile -> patterns index with a 1-cell halo (~5 km) for curved shapes bending outside straight cells.
    let ((cx0, cy0), (cx1, cy1)) = (cell_of(VEH_CELL, bbox.min.lon as f64, bbox.min.lat as f64), cell_of(VEH_CELL, bbox.max.lon as f64, bbox.max.lat as f64));
    let mut cands: Vec<PatternIdx> = Vec::new();
    ix.pat_grid.for_cell_box(cx0.saturating_sub(1), cy0.saturating_sub(1), cx1.saturating_add(1), cy1.saturating_add(1), |_, _, pats| {
        cands.extend(pats.iter().copied().filter(|&p| days.pat_active_any(p)));
    });
    cands.sort_unstable(); cands.dedup();
    let mut out = Vec::new();
    for p in cands {
        let n = tt.patterns[p as usize].n_stops as usize;
        if n < 2 || (!ix.pat_bbox[p as usize].intersects(bbox) && !shape_bounds.and_then(|sb| sb.pattern_box(p)).is_some_and(|b| b.intersects(bbox))) { continue; }
        let (mut h, max_dwell0, stops) = (days.pat(p), ix.pat_max_dwell0[p as usize], tt.pattern_stops(p));
        for d in 0..3usize {
            if !days.pat_active_on(d, p) { continue; }
            let (shift, tdate) = (days.shift(d as i32 - 1), date + d as Date - 1);
            let t = now - shift;
            let (back, early, pat_has_live) = match (live, &pat_delays) {
                (None, _) => (0, 0, false),
                (Some(_), Some(pd)) => pd.get(tdate, p).map_or((0, 0, false), |b| (b.late, b.early, true)),
                (Some(_), None) => (global_max_delay, global_early, true),
            };
            if h.max.saturating_add(back).saturating_add(END_SLACK) < t || h.min.saturating_sub(early) > t { continue; }
            let (dep0_col, trips, exact) = days.column(&mut h, d, 0);
            if trips.is_empty() { continue; }
            // Column `n - 1` stores monotonically non-decreasing prefix-max `trip_end`.
            let (end_col, _, _) = days.column(&mut h, d, n - 1);
            let lo = end_col.partition_point(|&e| e < t.saturating_sub(back).saturating_sub(END_SLACK));
            let hi = if lo < trips.len() { dep0_col.partition_point(|&d0| d0 <= t.saturating_add(early).saturating_add(max_dwell0)) } else { 0 };
            for &trip in &trips[lo..hi.max(lo)] {
                if !exact && !tt.trip_active(trip, tdate) { continue; }
                let lv = if pat_has_live { live.and_then(|l| l.trip(tdate, trip)) } else { None };
                if lv.is_some_and(|l| l.cancelled) { continue; }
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
    // Deterministic `(date, 15-min bucket, trip)` order independent of `global_max_delay` or network size.
    const BUCKET: Secs = 900;
    let b_lo = [0, 1, 2].map(|d| (now - days.shift(d - 1) - END_SLACK).max(0) / BUCKET);
    out.sort_unstable_by_key(|v| (v.date, (tt.trip_times(v.trip).get(1).max(0) / BUCKET).max(b_lo[(v.date - date + 1).clamp(0, 2) as usize]), v.trip));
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
        let ((a, z), l) = ((b.stop_at("A", 0.0, 0.0), b.stop_at("Z", 3000.0, 0.0)), b.line("R", Mode::Rail));
        let p = b.pattern(l, &[a, z]);
        // Dwelling at stop 0 from 07:55 to 08:05, arriving at Z at 08:15.
        let t = b.trip_on(p, 0, &[(hm(7, 55), hm(8, 5)), (hm(8, 15), hm(8, 15))]);
        let built = b.build();
        let (rt, trip, all) = (Router::new(Arc::new(built.tt)), built.trips[t], BBox::around(LatLon::from_xy(1500.0, 0.0), 5000.0));
        // Dwelling at stop 0 at 08:00 must be found via pat_max_dwell0; live: arr_delay=+20m, early=-10m (>EARLY_SLACK).
        assert_eq!(rt.vehicles(&all, D0, hm(8, 0), None), vec![VehicleSeg { trip, date: D0, pos: 0, dwell: true, dep: hm(8, 5), arr: hm(8, 15) }]);
        let (mut late, mut early) = (TestLive::default(), TestLive::default());
        late.map.insert((D0, trip), TripLive::from_delays(&[0, 1200], &[0, 0]));
        early.map.insert((D0, trip), TripLive::uniform(2, -600));
        assert_eq!(rt.vehicles(&all, D0, hm(8, 30), Some(&late)), vec![VehicleSeg { trip, date: D0, pos: 0, dwell: false, dep: hm(8, 5), arr: hm(8, 35) }]);
        assert_eq!(rt.vehicles(&all, D0, hm(7, 50), Some(&early)), vec![VehicleSeg { trip, date: D0, pos: 0, dwell: true, dep: hm(7, 55), arr: hm(8, 5) }]);
    }

    #[test]
    fn vehicles_spatial_isolation_and_deterministic_order() {
        let mut b = Builder::new();
        let ((a, m, far1, far2), (l1, l2)) = ((b.stop_at("A", 0.0, 0.0), b.stop_at("M", 2000.0, 0.0), b.stop_at("F1", 200_000.0, 200_000.0), b.stop_at("F2", 205_000.0, 200_000.0)), (b.line("L1", Mode::Rail), b.line("L2", Mode::Rail)));
        let (p1, p2, p_far) = (b.pattern(l1, &[a, m]), b.pattern(l2, &[a, m]), b.pattern(l1, &[far1, far2]));
        // Earlier trip index starts later (07:50); later trip index starts earlier (07:10); both under way at 08:10.
        let (t1, t2, t_far) = (b.trip(p1, &[hm(7, 50), hm(8, 20)]), b.trip(p2, &[hm(7, 10), hm(8, 20)]), b.trip(p_far, &[hm(6, 0), hm(6, 20)]));
        let built = b.build();
        let (rt, local_box) = (Router::new(Arc::new(built.tt)), BBox::around(LatLon::from_xy(1000.0, 0.0), 3000.0));
        let base_ids: Vec<_> = rt.vehicles(&local_box, D0, hm(8, 10), None).into_iter().map(|v| v.trip).collect();
        assert_eq!(base_ids, vec![built.trips[t1], built.trips[t2]]);
        // Distant 3 h delay on D0 / 2 h delay on D0+4 must not pull finished local trips in or alter order.
        let mut live = TestLive::default();
        live.delay(D0, built.trips[t_far], 2, 0, 3 * 3600).delay(D0 + 4, built.trips[t_far], 2, 0, 7200);
        assert_eq!(rt.vehicles(&local_box, D0, hm(8, 10), Some(&live)).into_iter().map(|v| v.trip).collect::<Vec<_>>(), base_ids);
        assert!(rt.vehicles(&local_box, D0, hm(8, 25), Some(&live)).is_empty());
    }
}
