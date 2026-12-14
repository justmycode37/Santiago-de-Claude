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
use kante_core::NONE;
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
    /// Adds a run that is no trip row's own (a piece of a cut trip): its sequence and running times.
    pub fn intern(&mut self, calls: &[u64], rel: &[i32]) -> (u32, u32) {
        (self.seqs.intern(calls, hash_u64s(calls)), self.rels.intern(rel, hash_i32s(rel)))
    }
}

/// What reading the stop times counted (`ImportReport`).
#[derive(Default)]
pub struct CompactStats {
    pub norm: NormStats,
    pub trips_single_stop: u64,
    pub trips_too_long: u64,
    pub trips_without_stop_times: u64,
}

/// Turns rows into [`Runs`], a trip at a time.
pub struct Compactor {
    pub runs: Runs,
    /// Per stop row: a stop time names it.
    pub used: Vec<bool>,
    pub stats: CompactStats,
    seen: Vec<bool>,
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
            cur: Vec::new(),
            messy: false,
            calls: Vec::new(),
            rel: Vec::new(),
        }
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
            self.cur.push(*r);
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
