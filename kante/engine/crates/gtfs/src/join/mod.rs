//! Multi-feed join (`kante/docs/JOIN.md`) over parsed [`FeedData`] before patterns are built:
//! 1. [`stations`]: deduplicate border stations by key, override, name, calls, or place;
//! 2. [`pairs`]: match duplicate journeys across feeds (trains by number, others by time);
//! 3. [`cut`]: keep Swiss trips untouched, otherwise country-owner wins; cut losers into pieces with continuations & aliases.

pub(crate) mod cut; pub(crate) mod pairs; pub(crate) mod report; pub(crate) mod stations;

use crate::import::{Builder, FeedData};
use crate::runs::call_stop;
use crate::FeedKind;
use kante_core::geo::grid::CellGrid;
use kante_core::*;

/// A trip row of a feed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub(crate) struct Tk { pub feed: FeedIdx, pub row: u32 }

/// A feed as the join sees it (`station_of_row` maps stop rows to timetable stations, or past `n_there` while joining).
pub(crate) struct FeedCtx<'a> {
    pub idx: FeedIdx, pub id: &'a str, pub kind: FeedKind, pub owns: Vec<[u8; 2]>,
    pub data: &'a FeedData, pub svc_base: u32, pub station_of_row: Vec<u32>, pub trips: TripIndex,
}

/// Precomputed join view of every trip row: CSR sequence stations, train number (0 if none/>5 digits), and mode (`UNUSABLE` if skipped/freq).
pub(crate) struct TripIndex { seq_off: Vec<u32>, seq_st: Vec<u32>, pub num: Vec<u64>, pub mode: Vec<u8> }

pub(crate) const UNUSABLE: u8 = u8::MAX;
const MAX_TRAIN_NUMBER: u64 = 99_999;
const RAIL: u8 = Mode::Rail as u8;

/// Extracts digits without leading zeros ("RJ 658", "000658" -> 658); 0 if empty or >18 digits.
pub(crate) fn train_number(short: &[u8]) -> u64 {
    let (mut n, mut digits) = (0u64, 0);
    for &c in short.iter().filter(|c| c.is_ascii_digit()) {
        if n == 0 && c == b'0' { continue; }
        digits += 1;
        if digits > 18 { return 0; }
        n = n * 10 + (c - b'0') as u64;
    }
    n
}

impl TripIndex {
    pub fn new(data: &FeedData, station_of_row: &[u32]) -> TripIndex {
        let (mut num, mut mode) = (Vec::with_capacity(data.trip_rows.len()), Vec::with_capacity(data.trip_rows.len()));
        for (t, tr) in data.trip_rows.iter().enumerate() {
            let usable = data.runs.has(t as u32) && !data.freq.contains_key(&(t as u32));
            let m = data.lines[tr.route as usize].mode as u8;
            mode.push(if usable { m } else { UNUSABLE });
            // Train numbers have <=5 digits; longer DELFI operator counts (e.g. "1100077") fall back to time matching.
            num.push(if usable && m == RAIL { Some(train_number(tr.short.raw(&data.trips_buf))).filter(|&n| n <= MAX_TRAIN_NUMBER).unwrap_or(0) } else { 0 });
        }
        let mut index = TripIndex { seq_off: Vec::new(), seq_st: Vec::new(), num, mode };
        index.set_stations(data, station_of_row);
        index
    }
    /// Rebuilds CSR sequence stations after station assignments change.
    pub fn set_stations(&mut self, data: &FeedData, station_of_row: &[u32]) {
        let seqs = &data.runs.seqs;
        self.seq_off.clear(); self.seq_st.clear();
        self.seq_off.reserve(seqs.len() + 1); self.seq_st.reserve(seqs.values());
        self.seq_off.push(0);
        for s in 0..seqs.len() as u32 {
            self.seq_st.extend(seqs.get(s).iter().map(|&c| station_of_row[call_stop(c) as usize]));
            self.seq_off.push(self.seq_st.len() as u32);
        }
    }
    #[inline] pub fn seq_stations(&self, seq: u32) -> &[u32] { &self.seq_st[self.seq_off[seq as usize] as usize..self.seq_off[seq as usize + 1] as usize] }
}

/// Owned fields of [`FeedCtx`] detached while `FeedData` is mutated between join and trip emission.
pub(crate) struct CtxParts { pub idx: FeedIdx, pub kind: FeedKind, pub owns: Vec<[u8; 2]>, pub svc_base: u32, pub station_of_row: Vec<u32>, pub trips: TripIndex }
impl CtxParts {
    pub fn with<'a>(self, id: &'a str, data: &'a FeedData) -> FeedCtx<'a> {
        FeedCtx { idx: self.idx, id, kind: self.kind, owns: self.owns, data, svc_base: self.svc_base, station_of_row: self.station_of_row, trips: self.trips }
    }
}

impl<'a> FeedCtx<'a> {
    pub fn parts(self) -> CtxParts { CtxParts { idx: self.idx, kind: self.kind, owns: self.owns, svc_base: self.svc_base, station_of_row: self.station_of_row, trips: self.trips } }
    #[inline] pub fn stations(&self, row: u32) -> &[u32] { self.trips.seq_stations(self.data.runs.seq[row as usize]) }
    #[inline] pub fn times(&self, row: u32) -> (&[i32], i32) { (self.data.runs.rels.get(self.data.runs.rel[row as usize]), self.data.runs.start[row as usize]) }
    #[inline] pub fn service(&self, row: u32) -> ServiceIdx { self.svc_base + self.data.trip_rows[row as usize].service }
    pub fn stop_row(&self, row: u32, pos: u16) -> u32 { call_stop(self.data.runs.seqs.get(self.data.runs.seq[row as usize])[pos as usize]) }
    pub fn owns(&self, country: [u8; 2]) -> bool { country[0] != 0 && self.owns.contains(&country) }
    pub fn raw_id(&self, row: u32) -> String { self.data.trip_rows[row as usize].id.text(&self.data.trips_buf) }
    /// Number of calls on this trip with a non-empty `platform_code`.
    pub fn platforms(&self, row: u32) -> u32 {
        self.data.runs.seqs.get(self.data.runs.seq[row as usize]).iter().filter(|&&c| !self.data.stop_rows[call_stop(c) as usize].code.is_empty()).count() as u32
    }
    pub fn line_name(&self, row: u32) -> &str { self.data.lines[self.data.trip_rows[row as usize].route as usize].name.as_str() }
}

/// Uniform degree-cell spatial index (`CellGrid`) shared by station matching and join reporting.
pub(crate) fn grid_of(scale: f64, pts: impl IntoIterator<Item = (u32, LatLon)>) -> CellGrid<u32> {
    let mut g = CellGrid::new(1.0 / scale);
    for (id, p) in pts { if !p.is_none() { g.insert(p.lat_deg(), p.lon_deg(), id); } }
    g
}
pub(crate) fn grid_near(g: &CellGrid<u32>, p: LatLon, reach: i32, mut f: impl FnMut(u32)) {
    let (cy, cx) = g.cell_of(p.lat_deg(), p.lon_deg());
    for y in cy - reach..=cy + reach { for x in cx - reach..=cx + reach { for &id in g.cell((y, x)) { f(id); } } }
}

/// Shifts day bitset `days` by `k` days within `0..n_days`.
pub(crate) fn shift_days(days: &[u64], k: i32, n_days: u32) -> Vec<u64> {
    if k == 0 { return days.to_vec(); }
    let mut out = vec![0u64; days.len()];
    for (w, &word) in days.iter().enumerate() {
        let mut x = word;
        while x != 0 {
            let d = (w * 64 + x.trailing_zeros() as usize) as i64 + k as i64;
            x &= x - 1;
            if (0..n_days as i64).contains(&d) { out[d as usize >> 6] |= 1 << (d & 63); }
        }
    }
    out
}
pub(crate) fn and_days(a: &[u64], b: &[u64]) -> Vec<u64> { a.iter().zip(b).map(|(x, y)| x & y).collect() }
pub(crate) fn or_into(a: &mut [u64], b: &[u64]) { a.iter_mut().zip(b).for_each(|(x, y)| *x |= y); }
pub(crate) fn any_day(a: &[u64]) -> bool { a.iter().any(|&w| w != 0) }
pub(crate) fn count_days(a: &[u64]) -> u32 { a.iter().map(|w| w.count_ones()).sum() }
pub(crate) fn days_of<'b>(b: &'b Builder, feeds: &[FeedCtx], t: Tk) -> &'b [u64] { b.days(feeds[t.feed as usize].service(t.row)) }

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn numbers_and_days() {
        for (s, want) in [(&b"RJ 658"[..], 658), (b"000658", 658), (b"IC 2 104", 2104), (b"", 0), (b"S", 0), (b"12345678901234567890", 0)] { assert_eq!(train_number(s), want); }
        let d = vec![0b101u64, 1 << 63];
        assert_eq!((shift_days(&d, 1, 128), shift_days(&d, -1, 128)), (vec![0b1010, 0], vec![0b10, 1 << 62]));
        assert_eq!((shift_days(&shift_days(&[1 << 63, 0], 1, 128), -1, 128), count_days(&and_days(&d, &[0b100, 0]))), (vec![1 << 63, 0], 1));
    }
}
