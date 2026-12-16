//! Zero-heap, lock-free per-query date view over the prebuilt mapped [`crate::RaptorIndex`].
//! All routing arrays are read in place from `raptorindex.bin` (no per-date heap, locks, or cold-date stall).

use crate::index::{PatMeta, PatVar, RaptorIndex};
use kante_core::time::{service_day_start_unix, Date, Secs};
use kante_core::{PatternIdx, TripIdx};
use parking_lot::Mutex;

pub(crate) use crate::index::{ENT_BITS, ENT_MASK, MIN_SD_BOARD_LEN, PAT_VAR_EMPTY, STOP_VAR_EMPTY};

/// Service dates before/after query date a trip instance may be on (on-board starts & continuations).
pub(crate) const MAX_DAY: usize = 3;

/// See `DaySet::off`.
pub(crate) fn day_offsets(date: Date) -> [Secs; 2 * MAX_DAY + 1] {
    let base = service_day_start_unix(date);
    std::array::from_fn(|i| (service_day_start_unix(date + i as Date - MAX_DAY as Date) - base) as Secs)
}

/// Tiny LRU cache of DST-aware day offsets (<= 16 dates, < 1 kB) so `departures()` avoids repeated tz lookups.
#[derive(Default)]
pub(crate) struct OffsetCache { entries: Mutex<Vec<(Date, [Secs; 2 * MAX_DAY + 1])>> }

impl OffsetCache {
    pub fn get(&self, date: Date) -> [Secs; 2 * MAX_DAY + 1] {
        let mut g = self.entries.lock();
        if let Some(i) = g.iter().position(|e| e.0 == date) {
            let e = g[i]; if i + 1 != g.len() { g.remove(i); g.push(e); } return e.1;
        }
        drop(g);
        let off = day_offsets(date);
        let mut g = self.entries.lock();
        if !g.iter().any(|e| e.0 == date) { if g.len() >= 16 { g.remove(0); } g.push((date, off)); }
        off
    }
}

/// The three service dates a query on `date` looks at (`date - 1..=date + 1`), stack-allocated and lock-free.
#[derive(Clone, Copy)]
pub(crate) struct DaySet<'a> {
    pub ix: &'a RaptorIndex,
    /// Per-day active-pattern bitsets (`day_pat_bits`), stop-variant rows (`day_stop_var`), and pattern-variant rows.
    pub day_bits: [Option<&'a [u64]>; 3], pub stop_vars: [Option<&'a [u8]>; 3], pub day_pat_var: [Option<&'a [u8]>; 3],
    /// Pre-dereferenced mapped slices from `RaptorIndex` for branch-free hot-path lookups.
    pub pat_meta: &'a [PatMeta], pub pat_vars: &'a [PatVar], pub var_deps: &'a [Secs], pub var_trips: &'a [TripIdx],
    /// Exact per-day earliest/latest departure bounds (`MAX`/`MIN` when no service).
    pub day_t_min: [Secs; 3], pub day_t_max: [Secs; 3],
    /// `off[day + MAX_DAY]`: DST-aware seconds between start of `date` and `date + day` (23/25 h on clock changes).
    off: [Secs; 2 * MAX_DAY + 1],
}

/// Sentinel in `PatDays::m[d]` meaning day `d` (`0` or `2`) has not been resolved yet.
const DAY_UNRESOLVED: u32 = u32::MAX;

/// Pattern metadata with day 1 (`date`) resolved eagerly and days 0/2 resolved lazily when spanning midnight.
#[derive(Clone, Copy)]
pub(crate) struct PatDays {
    pub p: PatternIdx,
    col: [u64; 3], lo: [u32; 3], m: [u32; 3],
    pub min: Secs, pub max: Secs, // Earliest/latest time of any trip (service-day seconds).
    exact: u8, // Bit `d` (`0..3`) set when day `d`'s variant is exact (all its trips run on day `d`).
}

impl PatDays {
    /// Trips of consecutive service dates can interleave in time (the pattern
    /// spans 23 h or more: the shortest night between two service dates).
    #[inline]
    pub fn wraps(&self) -> bool {
        // (a day is an hour shorter on the night the clocks go forward)
        self.max - self.min >= kante_core::time::DAY - 3600
    }
}

impl<'a> DaySet<'a> {
    #[inline]
    pub fn new(ix: &'a RaptorIndex, offsets: &OffsetCache, date: Date) -> Self {
        let day_idx = [ix.day_index(date - 1), ix.day_index(date), ix.day_index(date + 1)];
        let (np, dpv) = (ix.n_patterns as usize, ix.day_pat_var.as_slice());
        DaySet {
            ix,
            day_bits: day_idx.map(|di| di.map(|i| ix.day_pat_bits_row(i))),
            stop_vars: day_idx.map(|di| di.map(|i| ix.day_stop_var_row(i))),
            day_pat_var: day_idx.map(|di| di.map(|i| &dpv[i * np..(i + 1) * np])),
            pat_meta: ix.pat_meta.as_slice(), pat_vars: ix.pat_vars.as_slice(),
            var_deps: ix.var_deps.as_slice(), var_trips: ix.var_trips.as_slice(),
            day_t_min: day_idx.map(|di| di.map_or(Secs::MAX, |i| ix.day_t_min[i])),
            day_t_max: day_idx.map(|di| di.map_or(Secs::MIN, |i| ix.day_t_max[i])),
            off: offsets.get(date),
        }
    }

    /// Seconds to add to a time of service date `date + day` to count it from
    /// the start of `date`; `day` within ±`MAX_DAY`.
    #[inline]
    pub fn shift(&self, day: i32) -> Secs {
        self.off[(day + MAX_DAY as i32) as usize]
    }

    /// Whether pattern `p` has at least one active trip on day `d` (`0..3`) or any of `date - 1..=date + 1`.
    #[inline] pub fn pat_active_on(&self, d: usize, p: PatternIdx) -> bool { self.day_bits[d].is_some_and(|b| (b[p as usize >> 6] >> (p & 63)) & 1 != 0) }
    #[inline] pub fn pat_active_any(&self, p: PatternIdx) -> bool {
        let (w, m) = (p as usize >> 6, 1u64 << (p & 63));
        self.day_bits[1].is_some_and(|b| b[w] & m != 0) || self.day_bits[0].is_some_and(|b| b[w] & m != 0) || self.day_bits[2].is_some_and(|b| b[w] & m != 0)
    }

    #[inline(always)] fn resolve_var(&self, d: usize, pi: usize, meta: PatMeta) -> (u64, u32, u32, bool) {
        match self.day_pat_var[d].map(|row| row[pi]) {
            Some(0) => (meta.v0_col, meta.v0_trip, meta.v0_n_trips(), meta.v0_exact()),
            Some(lv) if lv != PAT_VAR_EMPTY => { let v = self.pat_vars[meta.var_off as usize + lv as usize - 1]; (v.col_off, v.trip_off, v.len(), v.is_exact()) }
            _ => (0, 0, 0, true),
        }
    }

    #[inline(always)] pub fn pat(&self, p: PatternIdx) -> PatDays {
        let (pi, meta) = (p as usize, self.pat_meta[p as usize]);
        let (col1, lo1, m1, exact1) = self.resolve_var(1, pi, meta);
        PatDays { p, col: [0, col1, 0], lo: [0, lo1, 0], m: [DAY_UNRESOLVED, m1, DAY_UNRESOLVED], min: meta.min, max: meta.max, exact: (exact1 as u8) << 1 }
    }

    /// Direct scheduled departure lookup for an already-resolved day `d` and valid trip `slot`.
    #[inline(always)] pub fn dep_at(&self, h: &PatDays, d: usize, pos: usize, slot: usize) -> Secs { self.var_deps[h.col[d] as usize + pos * h.m[d] as usize + slot] }

    #[inline(always)] fn slice_col(&self, col: u64, lo: u32, m: usize, pos: usize, exact: bool) -> (&'a [Secs], &'a [TripIdx], bool) {
        if m == 0 { return (&[], &[], true); }
        let (b, l) = (col as usize + pos * m, lo as usize); (&self.var_deps[b..b + m], &self.var_trips[l..l + m], exact)
    }

    /// Scheduled departures at `pos` on day `d` (`0..3`), trips, and whether variant is exact (`false` => `trip_active` check).
    #[inline(always)] pub fn column(&self, h: &mut PatDays, d: usize, pos: usize) -> (&'a [Secs], &'a [TripIdx], bool) {
        let m = if h.m[d] == DAY_UNRESOLVED { self.resolve_day(h, d) } else { h.m[d] };
        self.slice_col(h.col[d], h.lo[d], m as usize, pos, (h.exact >> d) & 1 != 0)
    }

    /// Single-day column lookup without resolving day 1 (for `departures()`).
    #[inline] pub fn column_day(&self, d: usize, p: PatternIdx, pos: usize) -> (&'a [Secs], &'a [TripIdx], bool) {
        let (col, lo, m, exact) = self.resolve_var(d, p as usize, self.pat_meta[p as usize]);
        self.slice_col(col, lo, m as usize, pos, exact)
    }

    #[cold] #[inline(never)] fn resolve_day(&self, h: &mut PatDays, d: usize) -> u32 {
        let (col, lo, m, exact) = self.resolve_var(d, h.p as usize, self.pat_meta[h.p as usize]);
        (h.col[d], h.lo[d], h.m[d]) = (col, lo, m); if exact { h.exact |= 1 << d; } m
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::time::{date_from_ymd, DAY};

    #[test]
    fn day_offsets_follow_the_clock_changes() {
        let d = |y, m, d| date_from_ymd(y, m, d).unwrap();
        let at = |date, day: i32| day_offsets(date)[(day + MAX_DAY as i32) as usize];
        // Spring forward in the night to 28 March 2027: that night is 23 h long.
        assert_eq!(at(d(2027, 3, 27), 1), DAY - 3600);
        assert_eq!(at(d(2027, 3, 28), -1), -(DAY - 3600));
        assert_eq!(at(d(2027, 3, 26), 2), 2 * DAY - 3600);
        // Fall back in the night to 31 October 2027: 25 h.
        assert_eq!(at(d(2027, 10, 30), 1), DAY + 3600);
        assert_eq!(at(d(2027, 10, 31), -1), -(DAY + 3600));
        // An ordinary week.
        let june = d(2027, 6, 15);
        assert_eq!((-3..=3).map(|k| at(june, k)).collect::<Vec<_>>(), (-3..=3).map(|k| k * DAY).collect::<Vec<_>>());
    }
}
