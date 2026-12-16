//! From raw stop-time rows to RAPTOR patterns: index the rows per trip, repair
//! times, and group trips into non-overtaking patterns.

use crate::runs::Runs;
use crate::stop_times::{StRow, MISSING};
use kante_core::NONE;
use rayon::prelude::*;
use std::cmp::Ordering;

pub struct Grouped {
    /// First row of each trip (`NONE` when the trip has no rows).
    pub first: Vec<u32>,
    /// Number of rows of each trip.
    pub len: Vec<u32>,
    pub duplicate_seq: u64,
}

fn runs(rows: &[StRow], n_trips: usize) -> Option<(Vec<u32>, Vec<u32>)> {
    let mut first = vec![NONE; n_trips];
    let mut len = vec![0u32; n_trips];
    let mut i = 0;
    while i < rows.len() {
        let t = rows[i].trip as usize;
        let mut j = i + 1;
        while j < rows.len() && rows[j].trip as usize == t {
            if rows[j].seq() <= rows[j - 1].seq() {
                return None;
            }
            j += 1;
        }
        if first[t] != NONE {
            return None;
        }
        first[t] = i as u32;
        len[t] = (j - i) as u32;
        i = j;
    }
    Some((first, len))
}

/// Make the rows of every trip contiguous and ordered by `stop_sequence`.
/// The national feed already is, so the common case is one linear scan.
pub fn group_rows(rows: &mut Vec<StRow>, n_trips: usize) -> Grouped {
    if let Some((first, len)) = runs(rows, n_trips) {
        return Grouped { first, len, duplicate_seq: 0 };
    }
    rows.par_sort_by_key(|r| (r.trip, r.seq()));
    let before = rows.len();
    rows.dedup_by(|b, a| a.trip == b.trip && a.seq() == b.seq());
    let duplicate_seq = (before - rows.len()) as u64;
    let (first, len) = runs(rows, n_trips).expect("sorted rows are grouped");
    Grouped { first, len, duplicate_seq }
}

#[derive(Default)]
pub struct NormStats {
    /// Rows whose arrival and/or departure was empty and has been filled in.
    pub interpolated: u64,
    /// Rows moved forward because they ran backwards in time.
    pub clamped: u64,
    /// Trips dropped because not a single row carried a time.
    pub trips_no_times: u64,
}

/// Fill empty times and make times non-decreasing along a trip (`r`: all its rows, in order). False when not a
/// single row carries a time: the trip is to be dropped.
pub fn normalise_trip(r: &mut [StRow], st: &mut NormStats) -> bool {
    let mut gaps = false;
    for x in r.iter_mut() {
        match (x.arr == MISSING, x.dep == MISSING) {
            (true, false) => {
                x.arr = x.dep;
                st.interpolated += 1;
            }
            (false, true) => {
                x.dep = x.arr;
                st.interpolated += 1;
            }
            (true, true) => gaps = true,
            _ => {}
        }
    }
    if gaps {
        let known: Vec<usize> = (0..r.len()).filter(|&i| r[i].arr != MISSING).collect();
        if known.is_empty() {
            st.trips_no_times += 1;
            return false;
        }
        for i in 0..known[0] {
            let v = r[known[0]].arr;
            r[i].arr = v;
            r[i].dep = v;
            st.interpolated += 1;
        }
        for i in known[known.len() - 1] + 1..r.len() {
            let v = r[known[known.len() - 1]].dep;
            r[i].arr = v;
            r[i].dep = v;
            st.interpolated += 1;
        }
        for w in known.windows(2) {
            let (a, b) = (w[0], w[1]);
            let (ta, tb) = (r[a].dep as i64, r[b].arr.max(r[a].dep) as i64);
            for k in a + 1..b {
                let v = (ta + (tb - ta) * (k - a) as i64 / (b - a) as i64) as i32;
                r[k].arr = v;
                r[k].dep = v;
                st.interpolated += 1;
            }
        }
    }
    let mut prev = i32::MIN;
    for x in r.iter_mut() {
        let mut moved = false;
        if x.arr < prev {
            x.arr = prev;
            moved = true;
        }
        if x.dep < x.arr {
            x.dep = x.arr;
            moved = true;
        }
        st.clamped += moved as u64;
        prev = x.dep;
    }
    true
}

/// One trip of the output: a run that starts at `start`.
///
/// For the trips of a feed as it is, a unit is a trip row (`sub` 0), or one departure of a frequency template (the
/// template shifted: `shift`). Where the join cut a trip (`crate::join`), a unit is one of its pieces (`sub` its
/// number, from 1).
#[derive(Clone, Copy, Debug)]
pub struct Unit {
    /// The trip row it is made from: its line, its texts.
    pub src: u32,
    /// Which piece of the trip row, 0 for the trip itself.
    pub sub: u32,
    /// Its sequence and its running times (`Runs::seqs`, `Runs::rels`).
    pub seq: u32,
    pub rel: u32,
    /// Its first arrival.
    pub start: i32,
    /// How far a frequency instance is from its template; 0 otherwise.
    pub shift: i32,
    /// The line (route row) it runs on.
    pub line: u32,
    /// The days it runs (a service of the timetable being made).
    pub service: u32,
    /// Real headway in seconds for frequency instances, else 0.
    pub headway: u16,
    pub freq: bool,
}

/// The order of two units in time: by first departure, then by every arrival and departure in turn.
fn time_cmp(r: &Runs, x: &Unit, y: &Unit) -> Ordering {
    if x.rel == y.rel {
        return x.start.cmp(&y.start);
    }
    let (a, b) = (r.rels.get(x.rel), r.rels.get(y.rel));
    (x.start + a[1]).cmp(&(y.start + b[1])).then_with(|| {
        for (p, q) in a.iter().zip(b) {
            let o = (x.start + p).cmp(&(y.start + q));
            if o != Ordering::Equal {
                return o;
            }
        }
        Ordering::Equal
    })
}

/// `a` is nowhere later than `b`.
#[inline]
fn not_after(r: &Runs, a: &Unit, b: &Unit) -> bool {
    if a.rel == b.rel {
        return a.start <= b.start;
    }
    r.rels.get(a.rel).iter().zip(r.rels.get(b.rel)).all(|(p, q)| a.start + p <= b.start + q)
}

/// Group units by (line, stop sequence, pickup/drop-off flags) and split
/// each group into chains in which no trip overtakes another: inside a chain
/// arrival and departure are non-decreasing from trip to trip at every stop.
/// The result is ordered by line, then by first appearance in the feed.
/// Also returns the number of distinct (line, stop sequence, flags) keys.
pub fn build_patterns(r: &Runs, mut units: Vec<Unit>) -> (Vec<Vec<Unit>>, usize) {
    if units.is_empty() {
        return (Vec::new(), 0);
    }
    units.par_sort_unstable_by(|x, y| {
        (x.line, x.seq)
            .cmp(&(y.line, y.seq))
            .then_with(|| time_cmp(r, x, y))
            .then_with(|| (x.src, x.sub, x.shift).cmp(&(y.src, y.sub, y.shift)))
    });

    let mut bounds = vec![0usize];
    for i in 1..units.len() {
        if (units[i - 1].line, units[i - 1].seq) != (units[i].line, units[i].seq) {
            bounds.push(i);
        }
    }
    bounds.push(units.len());

    let mut groups: Vec<(u32, (u32, u32), Vec<Vec<Unit>>)> = bounds
        .par_windows(2)
        .map(|w| {
            let g = &units[w[0]..w[1]];
            let mut chains: Vec<Vec<Unit>> = Vec::new();
            'next: for u in g {
                for c in chains.iter_mut() {
                    if not_after(r, c.last().expect("chains are never empty"), u) {
                        c.push(*u);
                        continue 'next;
                    }
                }
                chains.push(vec![*u]);
            }
            let first = g.iter().map(|u| (u.src, u.sub)).min().unwrap_or((0, 0));
            (g[0].line, first, chains)
        })
        .collect();
    groups.par_sort_unstable_by_key(|g| (g.0, g.1));
    let n_keys = groups.len();
    (groups.into_iter().flat_map(|g| g.2).collect(), n_keys)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::runs::Compactor;

    fn row(trip: u32, stop: u32, seq: u32, arr: i32, dep: i32) -> StRow {
        StRow { trip, stop, arr, dep, seqf: seq << 8 }
    }

    #[test]
    fn grouping_and_resort() {
        let mut rows = vec![row(1, 5, 1, 10, 10), row(1, 6, 2, 20, 20), row(0, 5, 1, 0, 0), row(0, 6, 4, 5, 5)];
        let g = group_rows(&mut rows, 3);
        assert_eq!((g.first.clone(), g.len.clone()), (vec![2, 0, NONE], vec![2, 2, 0]));

        // Interleaved trips, descending sequence and a duplicate.
        let mut rows =
            vec![row(1, 6, 2, 20, 20), row(0, 5, 1, 0, 0), row(1, 5, 1, 10, 10), row(0, 6, 4, 5, 5), row(0, 7, 4, 6, 6)];
        let g = group_rows(&mut rows, 2);
        assert_eq!(g.duplicate_seq, 1);
        assert_eq!((g.first, g.len), (vec![0, 2], vec![2, 2]));
        assert_eq!(rows.iter().map(|r| (r.trip, r.stop)).collect::<Vec<_>>(), vec![(0, 5), (0, 6), (1, 5), (1, 6)]);
    }

    #[test]
    fn repair_times() {
        let m = MISSING;
        let mut rows = vec![row(0, 1, 1, m, 100), row(0, 2, 2, m, m), row(0, 3, 3, m, m), row(0, 4, 4, 400, m), row(0, 5, 5, 390, 380)];
        let mut st = NormStats::default();
        assert!(normalise_trip(&mut rows, &mut st));
        assert_eq!(rows.iter().map(|r| (r.arr, r.dep)).collect::<Vec<_>>(), vec![(100, 100), (200, 200), (300, 300), (400, 400), (400, 400)]);
        assert!(!normalise_trip(&mut [row(1, 1, 1, m, m), row(1, 2, 2, m, m)], &mut st));
        assert_eq!((st.interpolated, st.clamped, st.trips_no_times), (4, 1, 1));
    }

    #[test]
    fn overtaking_splits() {
        // Trips 0..3 on stops 1→2→3; trip 2 leaves after trip 1 but arrives earlier.
        // Trip 4 has other flags, trip 5 another line.
        let mut c = Compactor::new(6, 8);
        let mut add = |trip: u32, t: [i32; 3], flag: u32| {
            let mut rows: Vec<StRow> =
                t.iter().enumerate().map(|(i, &x)| StRow { trip, stop: i as u32 + 1, arr: x, dep: x, seqf: ((i as u32 + 1) << 8) | if i == 1 { flag } else { 0 } }).collect();
            c.add_trip(trip, &mut rows);
        };
        add(0, [100, 200, 300], 0);
        add(1, [150, 400, 500], 0);
        add(2, [160, 250, 350], 0);
        add(3, [400, 500, 600], 0);
        add(4, [100, 200, 300], 1);
        add(5, [100, 200, 300], 0);
        let (r, _, _) = c.finish().unwrap();
        let line = [0, 0, 0, 0, 0, 1];
        let unit = |src: u32, shift: i32| Unit {
            src,
            sub: 0,
            seq: r.seq[src as usize],
            rel: r.rel[src as usize],
            start: r.start[src as usize] + shift,
            shift,
            line: line[src as usize],
            service: 0,
            headway: 0,
            freq: shift != 0,
        };
        let (pats, keys) = build_patterns(&r, (0..6).rev().map(|s| unit(s, 0)).collect());
        assert_eq!(keys, 3);
        let got: Vec<Vec<u32>> = pats.iter().map(|c| c.iter().map(|i| i.src).collect()).collect();
        assert_eq!(got, vec![vec![0, 1, 3], vec![2], vec![4], vec![5]]);

        // Shifted copies of one template stay in one chain, in time order.
        let (pats, _) = build_patterns(&r, vec![unit(0, 600), unit(0, 0), unit(0, 300)]);
        assert_eq!(pats.len(), 1);
        assert_eq!(pats[0].iter().map(|i| i.shift).collect::<Vec<_>>(), vec![0, 300, 600]);
    }
}
