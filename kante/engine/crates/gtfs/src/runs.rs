//! Compact interned stop-time runs (`Store`/`Runs`/`Compactor`) and impossible-hop filtering.
//!
//! Each trip's stop times split into two interned slices: its call sequence (`stop << 8 | flags`) and its
//! relative arrival/departure offsets from the first arrival. `Compactor::push` compacts trips on the fly while
//! `stop_times.txt` is ordered; unordered files set `messy` and fall back to full sort + `add_trip`.

use crate::patterns::{normalise_trip, NormStats};
use crate::stop_times::StRow;
use kante_core::{LatLon, NONE};
use rustc_hash::{FxHashMap, FxHasher};
use std::hash::{Hash, Hasher};

pub struct Store<T> {
    off: Vec<u32>,
    vals: Vec<T>,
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
    pub fn intern(&mut self, v: &[T], mut h: u64) -> u32 {
        loop {
            match self.map.get(&h) {
                Some(&id) if self.get(id) == v => return id,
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

fn hash_slice<T: Hash>(v: &[T]) -> u64 {
    let mut h = FxHasher::default();
    v.hash(&mut h);
    h.finish()
}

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

#[derive(Default)]
pub struct Runs {
    pub seqs: Store<u64>,
    pub rels: Store<i32>,
    pub seq: Vec<u32>,
    pub rel: Vec<u32>,
    pub start: Vec<i32>,
}

impl Runs {
    #[inline]
    pub fn has(&self, t: u32) -> bool {
        self.seq[t as usize] != NONE
    }
    #[inline]
    pub fn calls(&self, t: u32) -> &[u64] {
        match self.seq[t as usize] {
            NONE => &[],
            s => self.seqs.get(s),
        }
    }
    #[inline]
    pub fn times(&self, t: u32) -> (&[i32], i32) {
        match self.seq[t as usize] {
            NONE => (&[], 0),
            _ => (self.rels.get(self.rel[t as usize]), self.start[t as usize]),
        }
    }
    pub fn set(&mut self, t: u32, run: Option<(&[u64], &[i32], i32)>) {
        match run {
            Some((calls, rel, start)) => {
                let (seq, rel) = self.intern(calls, rel);
                (self.seq[t as usize], self.rel[t as usize], self.start[t as usize]) = (seq, rel, start);
            }
            None => self.seq[t as usize] = NONE,
        }
    }
    pub fn intern(&mut self, calls: &[u64], rel: &[i32]) -> (u32, u32) {
        (self.seqs.intern(calls, hash_slice(calls)), self.rels.intern(rel, hash_slice(rel)))
    }
}

pub const HOP_FAR_M: f32 = 20_000.0;
pub const HOP_MPS: f32 = 400.0 / 3.6;

#[inline]
pub fn impossible(a: LatLon, b: LatLon, secs: i32) -> bool {
    !a.is_none() && !b.is_none() && {
        let d = a.dist_m(&b);
        d > HOP_FAR_M && d > secs.max(0) as f32 * HOP_MPS
    }
}

/// Longest subsequence of calls reachable without impossible hops (>20 km at >400 km/h); `None` if all hops are valid.
pub fn possible_calls(pos: &[LatLon], rel: &[i32]) -> Option<Vec<usize>> {
    let n = pos.len();
    if !(1..n).any(|j| impossible(pos[j - 1], pos[j], rel[2 * j] - rel[2 * j - 1])) {
        return None;
    }
    let (mut best, mut prev) = (vec![1u32; n], vec![usize::MAX; n]);
    for j in 1..n {
        for i in 0..j {
            if best[i] + 1 > best[j] && !impossible(pos[i], pos[j], rel[2 * j] - rel[2 * i + 1]) {
                (best[j], prev[j]) = (best[i] + 1, i);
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

#[derive(Default)]
pub struct CompactStats {
    pub norm: NormStats,
    pub trips_single_stop: u64,
    pub trips_too_long: u64,
    pub trips_without_stop_times: u64,
    pub calls_not_at_a_stop: u64,
    pub calls_at_the_station: u64,
}

pub struct Compactor {
    pub runs: Runs,
    pub used: Vec<bool>,
    pub stats: CompactStats,
    seen: Vec<bool>,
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

    pub fn instead(mut self, instead: Vec<u32>) -> Compactor {
        self.instead = if instead.iter().enumerate().any(|(r, &to)| to != r as u32) { instead } else { Vec::new() };
        self
    }

    pub fn messy(&self) -> bool {
        self.messy
    }

    pub fn push(&mut self, rows: &[StRow]) {
        if self.messy {
            return;
        }
        for &r in rows {
            let mut r = r;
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
            self.rel.extend([r.arr - start, r.dep - start]);
        }
        let (seq, rel) = self.runs.intern(&self.calls, &self.rel);
        (self.runs.seq[t as usize], self.runs.rel[t as usize], self.runs.start[t as usize]) = (seq, rel, start);
    }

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
        c.push(&[row(1, 2, 5, 1200, 1200), row(2, 1, 1, 0, 10), row(2, 3, 2, 100, 100), row(3, 7, 1, 5, 5)]);
        let (runs, used, stats) = c.finish().unwrap();
        assert_eq!((runs.seqs.len(), runs.rels.len()), (2, 1));
        assert_eq!((runs.seq[0], runs.rel[0]), (runs.seq[1], runs.rel[1]));
        assert_eq!((runs.start[0], runs.start[1]), (100, 1100));
        assert_eq!(runs.calls(2).iter().map(|&c| call_stop(c)).collect::<Vec<_>>(), [1, 3]);
        assert_eq!(runs.times(2), (&[0, 10, 100, 100][..], 0));
        assert!(!runs.has(3));
        assert!(!runs.has(4));
        assert_eq!(stats.trips_single_stop, 1);
        assert_eq!(stats.trips_without_stop_times, 1);
        assert_eq!(used.iter().filter(|u| **u).count(), 4);
    }

    #[test]
    fn a_row_at_an_entrance_is_at_its_station_or_left_out() {
        let mut instead: Vec<u32> = (0..10).collect();
        instead[2] = NONE;
        instead[5] = 6;
        let mut c = Compactor::new(4, 10).instead(instead);
        c.push(&[row(0, 1, 1, 100, 110), row(0, 2, 2, 150, 150), row(0, 3, 3, 200, 200), row(1, 2, 1, 0, 0), row(1, 4, 2, 50, 50), row(2, 2, 1, 0, 0)]);
        c.push(&[row(3, 5, 1, 0, 0), row(3, 4, 2, 50, 50)]);
        let (runs, used, stats) = c.finish().unwrap();
        let stops = |t: u32| runs.calls(t).iter().map(|&c| call_stop(c)).collect::<Vec<_>>();
        assert_eq!((stops(0), stops(3)), (vec![1, 3], vec![6, 4]));
        assert_eq!(runs.times(0), (&[0, 10, 100, 100][..], 100));
        assert!(!runs.has(1));
        assert!(!runs.has(2));
        assert!(!used[2] && !used[5] && used[6]);
        assert_eq!((stats.calls_not_at_a_stop, stats.calls_at_the_station, stats.trips_single_stop, stats.trips_without_stop_times), (3, 1, 1, 1));
        let mut c = Compactor::new(1, 10).instead((0..10).collect());
        c.push(&[row(0, 1, 1, 100, 110), row(0, 2, 2, 150, 150)]);
        assert_eq!(c.finish().unwrap().0.calls(0).len(), 2);
    }

    #[test]
    fn rows_out_of_order_are_noticed() {
        let mut c = Compactor::new(2, 10);
        c.push(&[row(0, 1, 2, 0, 0), row(0, 2, 1, 5, 5)]);
        assert!(c.messy());
        assert!(c.finish().is_none());
        let mut c = Compactor::new(2, 10);
        c.push(&[row(0, 1, 1, 0, 0), row(1, 2, 1, 5, 5), row(0, 2, 2, 9, 9)]);
        assert!(c.finish().is_none());
    }

    #[test]
    fn slices_with_one_hash_stay_apart() {
        let mut s: Store<i32> = Store::default();
        assert_eq!((s.intern(&[1, 2], 7), s.intern(&[3], 7), s.intern(&[1, 2], 7), s.intern(&[3], 7)), (0, 1, 0, 1));
        assert_eq!((s.get(0), s.get(1)), (&[1, 2][..], &[3][..]));
    }

    #[test]
    fn calls_no_vehicle_can_make() {
        let at = |lat: f64, lon: f64| LatLon::from_deg(lat, lon);
        let (a, b, c, far) = (at(47.70, 8.60), at(47.71, 8.62), at(47.72, 8.64), at(53.5, 10.0));
        let rel = |n: usize| (0..n as i32).flat_map(|i| [i * 60, i * 60]).collect::<Vec<_>>();
        assert_eq!(possible_calls(&[a, b, c], &rel(3)), None);
        assert_eq!(possible_calls(&[a, far, b, c], &rel(4)), Some(vec![0, 2, 3]));
        assert_eq!(possible_calls(&[far, a, b, c], &rel(4)), Some(vec![1, 2, 3]));
        assert_eq!(possible_calls(&[a, b, at(40.0, 20.0), far, c], &rel(5)), Some(vec![0, 1, 4]));
        assert_eq!(possible_calls(&[a, LatLon::NONE, c], &rel(3)), None);
        assert_eq!(possible_calls(&[a, at(47.70, 9.66)], &[0, 0, 1200, 1200]), None);
        assert_eq!(possible_calls(&[a, far], &rel(2)).map(|k| k.len()), Some(1));
    }
}
