//! A feed's stop times in compact form, made trip by trip while `stop_times.txt` is read.
//!
//! A trip's rows are two things many trips share: where it calls (the stops with their pickup and drop-off flags:
//! its *sequence*) and how it runs (arrival and departure at every call, counted from its first arrival: its
//! *running times*). Both are kept once ([`Store`]), and a trip is three numbers: its sequence, its running times
//! and when it starts. DELFI's 76 million rows (1.5 GB as rows) are 315,000 sequences and 436,000 running times.
//!
//! Rows of a trip are consecutive and in order in every feed seen so far, so a trip is closed as soon as the next
//! one begins ([`Compactor::push`]). A file that is not like that is noticed ([`Compactor::messy`]) and read again
//! as a whole, sorted, and then fed trip by trip the same way ([`Compactor::add_trip`]).

use crate::patterns::{normalise_trip, NormStats};
use crate::stop_times::StRow;
use kante_core::{LatLon, NONE};
use rustc_hash::{FxHashMap, FxHasher};
use std::hash::Hasher;

/// Slices kept once each: `get(id)` is the slice `intern` was given.
pub struct Store<T> {
    off: Vec<u32>,
    vals: Vec<T>,
    /// Hash of a slice (moved on while another slice has it) → its id.
    map: FxHashMap<u64, u32>,
}

impl<T: Copy + PartialEq> Default for Store<T> {
    fn default() -> Self {
        Store { off: vec![0], vals: Vec::new(), map: FxHashMap::default() }
    }
}

impl<T: Copy + PartialEq> Store<T> {
    pub fn len(&self) -> usize {
        self.off.len() - 1
    }

    #[inline]
    pub fn get(&self, id: u32) -> &[T] {
        &self.vals[self.off[id as usize] as usize..self.off[id as usize + 1] as usize]
    }

    /// The id of `v`, `hash` being a hash of it. Panics past 4 G values (no feed is near: the caller checks rows).
    pub fn intern(&mut self, v: &[T], hash: u64) -> u32 {
        let mut h = hash;
        loop {
            match self.map.get(&h) {
                Some(&id) if self.get(id) == v => return id,
                // another slice with this hash: look on
                Some(_) => h = h.wrapping_mul(0x9E37_79B9_7F4A_7C15).wrapping_add(1),
                None => {
                    let id = self.len() as u32;
                    self.map.insert(h, id);
                    self.vals.extend_from_slice(v);
                    self.off.push(u32::try_from(self.vals.len()).expect("more than 4 G values in a feed's stop times"));
                    return id;
                }
            }
        }
    }

    pub fn values(&self) -> usize {
        self.vals.len()
    }
}

fn hash_u64s(v: &[u64]) -> u64 {
    let mut h = FxHasher::default();
    h.write_usize(v.len());
    for &x in v {
        h.write_u64(x);
    }
    h.finish()
}

fn hash_i32s(v: &[i32]) -> u64 {
    let mut h = FxHasher::default();
    h.write_usize(v.len());
    for &x in v {
        h.write_i32(x);
    }
    h.finish()
}

/// One call of a sequence: `stop row << 8 | pattern flags`.
#[inline]
pub fn call(stop: u32, flags: u8) -> u64 {
    (stop as u64) << 8 | flags as u64
}
#[inline]
pub fn call_stop(c: u64) -> u32 {
    (c >> 8) as u32
}
#[inline]
pub fn call_flags(c: u64) -> u8 {
    c as u8
}

/// The stop times of a feed's trips ([module docs](self)).
#[derive(Default)]
pub struct Runs {
    /// Sequences: per call [`call`].
    pub seqs: Store<u64>,
    /// Running times: `2 * calls` values (arr₀, dep₀, arr₁, dep₁, …) from the first arrival.
    pub rels: Store<i32>,
    /// Per trip row: its sequence, `NONE` for a trip without usable stop times.
    pub seq: Vec<u32>,
    /// Per trip row: its running times.
    pub rel: Vec<u32>,
    /// Per trip row: its first arrival.
    pub start: Vec<i32>,
}

impl Runs {
    #[inline]
    pub fn has(&self, t: u32) -> bool {
        self.seq[t as usize] != NONE
    }
    /// The calls of trip row `t` (empty when it has none).
    #[inline]
    pub fn calls(&self, t: u32) -> &[u64] {
        match self.seq[t as usize] {
            NONE => &[],
            s => self.seqs.get(s),
        }
    }
    /// The running times of trip row `t` and its start.
    #[inline]
    pub fn times(&self, t: u32) -> (&[i32], i32) {
        match self.seq[t as usize] {
            NONE => (&[], 0),
            _ => (self.rels.get(self.rel[t as usize]), self.start[t as usize]),
        }
    }
    /// Gives trip row `t` other calls and running times (`start`: its first arrival), or none at all.
    pub fn set(&mut self, t: u32, run: Option<(&[u64], &[i32], i32)>) {
        match run {
            Some((calls, rel, start)) => {
                let (seq, rel) = self.intern(calls, rel);
                self.seq[t as usize] = seq;
                self.rel[t as usize] = rel;
                self.start[t as usize] = start;
            }
            None => self.seq[t as usize] = NONE,
        }
    }
    /// Adds a run that is no trip row's own (a piece of a cut trip): its sequence and running times.
    pub fn intern(&mut self, calls: &[u64], rel: &[i32]) -> (u32, u32) {
        (self.seqs.intern(calls, hash_u64s(calls)), self.rels.intern(rel, hash_i32s(rel)))
    }
}

/// A hop of more than [`HOP_FAR_M`] at more than [`HOP_MPS`] is one no vehicle makes.
pub const HOP_FAR_M: f32 = 20_000.0;
pub const HOP_MPS: f32 = 400.0 / 3.6;

/// No vehicle gets from `a` to `b` in `secs`.
#[inline]
pub fn impossible(a: LatLon, b: LatLon, secs: i32) -> bool {
    !a.is_none() && !b.is_none() && {
        let d = a.dist_m(&b);
        d > HOP_FAR_M && d > secs.max(0) as f32 * HOP_MPS
    }
}

/// The calls of a run a vehicle can make, when it cannot make all of them: the most of them that it can make one
/// after the other (their places in the run). `pos`: where each call is; `rel`: the running times, two a call.
///
/// A call 100 km off between two calls a minute apart is a stop row in the wrong place, or a stop time at a row
/// that is not the stop the feed means: the trip does not go there, and a planner must not ride it there.
pub fn possible_calls(pos: &[LatLon], rel: &[i32]) -> Option<Vec<usize>> {
    let n = pos.len();
    if !(1..n).any(|j| impossible(pos[j - 1], pos[j], rel[2 * j] - rel[2 * j - 1])) {
        return None;
    }
    let (mut best, mut prev) = (vec![1u32; n], vec![usize::MAX; n]);
    for j in 1..n {
        for i in 0..j {
            if best[i] + 1 > best[j] && !impossible(pos[i], pos[j], rel[2 * j] - rel[2 * i + 1]) {
                best[j] = best[i] + 1;
                prev[j] = i;
            }
        }
    }
    let longest = *best.iter().max().expect("a call");
    let mut at = best.iter().position(|&b| b == longest).expect("the longest");
    let mut keep = vec![at];
    while prev[at] != usize::MAX {
        at = prev[at];
        keep.push(at);
    }
    keep.reverse();
    Some(keep)
}

/// What reading the stop times counted (`ImportReport`).
#[derive(Default)]
pub struct CompactStats {
    pub norm: NormStats,
    pub trips_single_stop: u64,
    pub trips_too_long: u64,
    pub trips_without_stop_times: u64,
    /// Rows whose stop is no place a vehicle calls at ([`Compactor::instead`]): left out, and taken as calls at
    /// the station.
    pub calls_not_at_a_stop: u64,
    pub calls_at_the_station: u64,
}

/// Turns rows into [`Runs`], a trip at a time.
pub struct Compactor {
    pub runs: Runs,
    /// Per stop row: a stop time names it.
    pub used: Vec<bool>,
    pub stats: CompactStats,
    seen: Vec<bool>,
    /// Per stop row: the row a call there is a call at (itself; `NONE`: nowhere); empty when every row is itself.
    instead: Vec<u32>,
    cur: Vec<StRow>,
    messy: bool,
    calls: Vec<u64>,
    rel: Vec<i32>,
}

impl Compactor {
    pub fn new(n_trips: usize, n_stops: usize) -> Compactor {
        Compactor {
            runs: Runs { seq: vec![NONE; n_trips], rel: vec![0; n_trips], start: vec![0; n_trips], ..Default::default() },
            used: vec![false; n_stops],
            stats: CompactStats::default(),
            seen: vec![false; n_trips],
            instead: Vec::new(),
            cur: Vec::new(),
            messy: false,
            calls: Vec::new(),
            rel: Vec::new(),
        }
    }

    /// Takes the rows [pushed](Self::push) at stop row `r` for rows at `instead[r]`, and leaves them out where
    /// that is `NONE`: for an entrance or a passage, where no vehicle calls (its station; nowhere when it has
    /// none). The trip keeps its other calls and their times.
    pub fn instead(mut self, instead: Vec<u32>) -> Compactor {
        self.instead = if instead.iter().enumerate().any(|(r, &to)| to != r as u32) { instead } else { Vec::new() };
        self
    }

    /// The rows were not grouped by trip and ordered by sequence: what was made of them is to be thrown away.
    pub fn messy(&self) -> bool {
        self.messy
    }

    /// The next rows of the file, in the file's order.
    pub fn push(&mut self, rows: &[StRow]) {
        if self.messy {
            return;
        }
        for r in rows {
            let mut r = *r;
            match self.instead.get(r.stop as usize) {
                Some(&NONE) => {
                    self.stats.calls_not_at_a_stop += 1;
                    continue;
                }
                Some(&to) if to != r.stop => {
                    self.stats.calls_at_the_station += 1;
                    r.stop = to;
                }
                _ => {}
            }
            if let Some(&last) = self.cur.last() {
                if last.trip != r.trip {
                    self.flush();
                } else if r.seq() <= last.seq() {
                    self.messy = true;
                }
            }
            if self.messy {
                return;
            }
            self.cur.push(r);
        }
    }

    fn flush(&mut self) {
        let Some(first) = self.cur.first() else { return };
        let t = first.trip;
        if self.seen[t as usize] {
            self.messy = true;
            return;
        }
        let mut cur = std::mem::take(&mut self.cur);
        self.add_trip(t, &mut cur);
        cur.clear();
        self.cur = cur;
    }

    /// All the rows of trip row `t`, in order of sequence, each sequence once.
    pub fn add_trip(&mut self, t: u32, rows: &mut [StRow]) {
        self.seen[t as usize] = true;
        for r in rows.iter() {
            self.used[r.stop as usize] = true;
        }
        if !normalise_trip(rows, &mut self.stats.norm) {
            return;
        }
        match rows.len() {
            0 => return,
            1 => {
                self.stats.trips_single_stop += 1;
                return;
            }
            n if n > u16::MAX as usize => {
                self.stats.trips_too_long += 1;
                return;
            }
            _ => {}
        }
        let start = rows[0].arr;
        self.calls.clear();
        self.rel.clear();
        for r in rows.iter() {
            self.calls.push(call(r.stop, r.flags()));
            self.rel.push(r.arr - start);
            self.rel.push(r.dep - start);
        }
        let (seq, rel) = self.runs.intern(&self.calls, &self.rel);
        self.runs.seq[t as usize] = seq;
        self.runs.rel[t as usize] = rel;
        self.runs.start[t as usize] = start;
    }

    /// The runs, the stop rows used and the counts; `None` when the file was [messy](Self::messy).
    pub fn finish(mut self) -> Option<(Runs, Vec<bool>, CompactStats)> {
        if !self.messy {
            self.flush();
        }
        if self.messy {
            return None;
        }
        self.stats.trips_without_stop_times = self.seen.iter().filter(|s| !**s).count() as u64;
        Some((self.runs, self.used, self.stats))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(trip: u32, stop: u32, seq: u32, arr: i32, dep: i32) -> StRow {
        StRow { trip, stop, arr, dep, seqf: seq << 8 }
    }

    #[test]
    fn trips_that_run_the_same_share_their_runs() {
        let mut c = Compactor::new(5, 10);
        c.push(&[row(0, 1, 1, 100, 110), row(0, 2, 2, 200, 200), row(1, 1, 1, 1100, 1110)]);
        // (a trip may go on in the next lot of rows)
        c.push(&[row(1, 2, 5, 1200, 1200), row(2, 1, 1, 0, 10), row(2, 3, 2, 100, 100), row(3, 7, 1, 5, 5)]);
        let (runs, used, stats) = c.finish().unwrap();
        assert_eq!((runs.seqs.len(), runs.rels.len()), (2, 1));
        assert_eq!((runs.seq[0], runs.rel[0], runs.start[0]), (runs.seq[1], runs.rel[1], 100));
        assert_eq!(runs.start[1], 1100);
        assert_eq!(runs.calls(2).iter().map(|&c| call_stop(c)).collect::<Vec<_>>(), [1, 3]);
        assert_eq!(runs.times(2), (&[0, 10, 100, 100][..], 0));
        assert!(!runs.has(3) && !runs.has(4));
        assert_eq!((stats.trips_single_stop, stats.trips_without_stop_times), (1, 1));
        assert_eq!(used.iter().filter(|u| **u).count(), 4);
    }

    #[test]
    fn a_row_at_an_entrance_is_at_its_station_or_left_out() {
        // stop row 2 is an entrance without a station, 5 one of the station that is row 6
        let mut instead: Vec<u32> = (0..10).collect();
        (instead[2], instead[5]) = (NONE, 6);
        let mut c = Compactor::new(4, 10).instead(instead);
        c.push(&[row(0, 1, 1, 100, 110), row(0, 2, 2, 150, 150), row(0, 3, 3, 200, 200), row(1, 2, 1, 0, 0), row(1, 4, 2, 50, 50), row(2, 2, 1, 0, 0)]);
        c.push(&[row(3, 5, 1, 0, 0), row(3, 4, 2, 50, 50)]);
        let (runs, used, stats) = c.finish().unwrap();
        let stops = |t: u32| runs.calls(t).iter().map(|&c| call_stop(c)).collect::<Vec<_>>();
        assert_eq!((stops(0), stops(3)), (vec![1, 3], vec![6, 4]));
        assert_eq!(runs.times(0), (&[0, 10, 100, 100][..], 100));
        // what is left of a trip may be too little to be one
        assert!(!runs.has(1) && !runs.has(2) && !used[2] && !used[5] && used[6]);
        assert_eq!((stats.calls_not_at_a_stop, stats.calls_at_the_station, stats.trips_single_stop, stats.trips_without_stop_times), (3, 1, 1, 1));
        // every row itself: nothing changes
        let mut c = Compactor::new(1, 10).instead((0..10).collect());
        c.push(&[row(0, 1, 1, 100, 110), row(0, 2, 2, 150, 150)]);
        assert_eq!(c.finish().unwrap().0.calls(0).len(), 2);
    }

    #[test]
    fn calls_no_vehicle_can_make() {
        let at = |lat: f64, lon: f64| LatLon::from_deg(lat, lon);
        // a bus through three villages, a minute apart each
        let (a, b, c) = (at(47.70, 8.60), at(47.71, 8.62), at(47.72, 8.64));
        let far = at(53.5, 10.0);
        let rel = |n: usize| (0..n as i32).flat_map(|i| [i * 60, i * 60]).collect::<Vec<_>>();
        assert_eq!(possible_calls(&[a, b, c], &rel(3)), None);
        // a stop in the middle that is 600 km off: the trip does not go there
        assert_eq!(possible_calls(&[a, far, b, c], &rel(4)), Some(vec![0, 2, 3]));
        // at an end, and two of them (each is as far from the other as from the trip)
        assert_eq!(possible_calls(&[far, a, b, c], &rel(4)), Some(vec![1, 2, 3]));
        assert_eq!(possible_calls(&[a, b, at(40.0, 20.0), far, c], &rel(5)), Some(vec![0, 1, 4]));
        // a place nobody knows is not a place too far
        assert_eq!(possible_calls(&[a, LatLon::NONE, c], &rel(3)), None);
        // a train may be fast and go far: 80 km in 20 minutes
        assert_eq!(possible_calls(&[a, at(47.70, 9.66)], &[0, 0, 1200, 1200]), None);
        // two calls and no telling which is the wrong one: one is left, which is no trip
        assert_eq!(possible_calls(&[a, far], &rel(2)).map(|k| k.len()), Some(1));
    }

    #[test]
    fn rows_out_of_order_are_noticed() {
        let mut c = Compactor::new(2, 10);
        c.push(&[row(0, 1, 2, 0, 0), row(0, 2, 1, 5, 5)]);
        assert!(c.messy() && c.finish().is_none());
        let mut c = Compactor::new(2, 10);
        c.push(&[row(0, 1, 1, 0, 0), row(1, 2, 1, 5, 5), row(0, 2, 2, 9, 9)]);
        assert!(c.finish().is_none());
    }

    #[test]
    fn slices_with_one_hash_stay_apart() {
        let mut s: Store<i32> = Store::default();
        let (a, b, c) = (s.intern(&[1, 2], 7), s.intern(&[3], 7), s.intern(&[1, 2], 7));
        assert_eq!((a, b, c), (0, 1, 0));
        assert_eq!(s.intern(&[3], 7), 1);
        assert_eq!((s.get(0), s.get(1)), (&[1, 2][..], &[3][..]));
    }
}
