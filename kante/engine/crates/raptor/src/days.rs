//! Zero-heap, lock-free per-query date view over the prebuilt mapped [`crate::RaptorIndex`].
//!
//! Every routing array (`day_pat_bits`, `pat_meta`, `day_pat_var`, `pat_vars`,
//! `var_trips`, `var_deps`, `stop_var_board`, `stop_var_sd`) is read in place from
//! `raptorindex.bin` with no per-date heap allocation, no lock contention across
//! concurrent queries, and no cold-date stall.

use crate::index::{PatMeta, PatVar, RaptorIndex};
use kante_core::time::{service_day_start_unix, Date, Secs};
use kante_core::{PatternIdx, TripIdx};
use parking_lot::Mutex;

pub(crate) use crate::index::{ENT_BITS, ENT_MASK, MIN_SD_BOARD_LEN, PAT_VAR_EMPTY, STOP_VAR_EMPTY};

/// How many service dates before or after the query date a trip instance may
/// be on (on-board starts and stay-seated continuations).
pub(crate) const MAX_DAY: usize = 3;

/// See `DaySet::off`.
pub(crate) fn day_offsets(date: Date) -> [Secs; 2 * MAX_DAY + 1] {
    let base = service_day_start_unix(date);
    std::array::from_fn(|i| (service_day_start_unix(date + i as Date - MAX_DAY as Date) - base) as Secs)
}

/// Tiny cache of DST-aware day offsets (at most 16 dates, < 1 kB total) so
/// fast calls like `departures()` avoid repeating timezone lookups.
#[derive(Default)]
pub(crate) struct OffsetCache {
    entries: Mutex<Vec<(Date, [Secs; 2 * MAX_DAY + 1])>>,
}

impl OffsetCache {
    pub fn get(&self, date: Date) -> [Secs; 2 * MAX_DAY + 1] {
        let mut g = self.entries.lock();
        if let Some(i) = g.iter().position(|e| e.0 == date) {
            let e = g[i];
            if i + 1 != g.len() {
                g.remove(i);
                g.push(e);
            }
            return e.1;
        }
        drop(g);
        let off = day_offsets(date);
        let mut g = self.entries.lock();
        if !g.iter().any(|e| e.0 == date) {
            if g.len() >= 16 {
                g.remove(0);
            }
            g.push((date, off));
        }
        off
    }
}

/// The three service dates a query on `date` looks at: `date - 1`, `date`, `date + 1`.
/// Lives on the stack with zero per-query heap allocation and zero locks.
#[derive(Clone, Copy)]
pub(crate) struct DaySet<'a> {
    pub ix: &'a RaptorIndex,
    /// Per-day active-pattern bitsets (`day_pat_bits` rows, ~13.5 kB/day for CH).
    pub day_bits: [Option<&'a [u64]>; 3],
    /// Per-day stop-variant rows (`day_stop_var` rows, ~69.5 kB/day for CH).
    pub stop_vars: [Option<&'a [u8]>; 3],
    /// Per-day pattern-variant rows (`day_pat_var` rows), pre-sliced to avoid `Arr` checks and `di * n_patterns`.
    pub day_pat_var: [Option<&'a [u8]>; 3],
    /// Pre-dereferenced mapped slices from `RaptorIndex` for branch-free hot-path lookups.
    pub pat_meta: &'a [PatMeta],
    pub pat_vars: &'a [PatVar],
    pub var_deps: &'a [Secs],
    pub var_trips: &'a [TripIdx],
    /// Exact per-day earliest/latest departure bounds (`MAX`/`MIN` when no service).
    pub day_t_min: [Secs; 3],
    pub day_t_max: [Secs; 3],
    /// `off[day + MAX_DAY]`: start of service date `date + day` relative to that
    /// of `date`, in seconds. Not `day * DAY`: a service day is 23 or 25 h long
    /// on the nights the clocks change.
    off: [Secs; 2 * MAX_DAY + 1],
}

/// Sentinel in `PatDays::m[d]` meaning day `d` (`0` or `2`) has not been resolved yet.
const DAY_UNRESOLVED: u32 = u32::MAX;

/// Pattern metadata with day 1 (`date`) resolved eagerly and days 0 and 2
/// resolved lazily at most once per pattern scan when a search spans midnight.
#[derive(Clone, Copy)]
pub(crate) struct PatDays {
    pub p: PatternIdx,
    col: [u64; 3],
    lo: [u32; 3],
    m: [u32; 3],
    /// Earliest and latest time of any trip of the pattern (service-day seconds).
    pub min: Secs,
    pub max: Secs,
    /// Bit `d` (`0..3`) is set when day `d`'s variant is exact (all its trips run on day `d`).
    exact: u8,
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
        let day_bits = day_idx.map(|di| di.map(|i| ix.day_pat_bits_row(i)));
        let stop_vars = day_idx.map(|di| di.map(|i| ix.day_stop_var_row(i)));
        let np = ix.n_patterns as usize;
        let dpv = ix.day_pat_var.as_slice();
        let day_pat_var = day_idx.map(|di| di.map(|i| &dpv[i * np..(i + 1) * np]));
        let day_t_min = day_idx.map(|di| di.map_or(Secs::MAX, |i| ix.day_t_min[i]));
        let day_t_max = day_idx.map(|di| di.map_or(Secs::MIN, |i| ix.day_t_max[i]));
        DaySet {
            ix,
            day_bits,
            stop_vars,
            day_pat_var,
            pat_meta: ix.pat_meta.as_slice(),
            pat_vars: ix.pat_vars.as_slice(),
            var_deps: ix.var_deps.as_slice(),
            var_trips: ix.var_trips.as_slice(),
            day_t_min,
            day_t_max,
            off: offsets.get(date),
        }
    }

    /// Seconds to add to a time of service date `date + day` to count it from
    /// the start of `date`; `day` within ±`MAX_DAY`.
    #[inline]
    pub fn shift(&self, day: i32) -> Secs {
        self.off[(day + MAX_DAY as i32) as usize]
    }

    /// Whether pattern `p` has at least one active trip on day `d` (`0..3`).
    #[inline]
    pub fn pat_active_on(&self, d: usize, p: PatternIdx) -> bool {
        self.day_bits[d].is_some_and(|b| (b[p as usize >> 6] >> (p & 63)) & 1 != 0)
    }

    /// Whether pattern `p` has at least one active trip on any of `date - 1..=date + 1`.
    #[inline]
    pub fn pat_active_any(&self, p: PatternIdx) -> bool {
        let w = p as usize >> 6;
        let m = 1u64 << (p & 63);
        self.day_bits[1].is_some_and(|b| b[w] & m != 0)
            || self.day_bits[0].is_some_and(|b| b[w] & m != 0)
            || self.day_bits[2].is_some_and(|b| b[w] & m != 0)
    }

    #[inline(always)]
    fn resolve_var(&self, d: usize, pi: usize, meta: PatMeta) -> (u64, u32, u32, bool) {
        match self.day_pat_var[d].map(|row| row[pi]) {
            Some(0) => (meta.v0_col, meta.v0_trip, meta.v0_n_trips(), meta.v0_exact()),
            Some(lv) if lv != PAT_VAR_EMPTY => {
                let v = self.pat_vars[meta.var_off as usize + lv as usize - 1];
                (v.col_off, v.trip_off, v.len(), v.is_exact())
            }
            _ => (0, 0, 0, true),
        }
    }

    #[inline(always)]
    pub fn pat(&self, p: PatternIdx) -> PatDays {
        let pi = p as usize;
        let meta = self.pat_meta[pi];
        let (col1, lo1, m1, exact1) = self.resolve_var(1, pi, meta);
        PatDays {
            p,
            col: [0, col1, 0],
            lo: [0, lo1, 0],
            m: [DAY_UNRESOLVED, m1, DAY_UNRESOLVED],
            min: meta.min,
            max: meta.max,
            exact: (exact1 as u8) << 1,
        }
    }

    /// Direct scheduled departure lookup for an already-resolved day `d` and valid trip `slot`.
    #[inline(always)]
    pub fn dep_at(&self, h: &PatDays, d: usize, pos: usize, slot: usize) -> Secs {
        let m = h.m[d] as usize;
        self.var_deps[h.col[d] as usize + pos * m + slot]
    }

    /// Scheduled departures at position `pos` of the pattern's trips on day
    /// `d` (0 = the date before the query date), those trips, and whether the
    /// variant is exact (false means callers must filter via `Timetable::trip_active`).
    #[inline(always)]
    pub fn column(&self, h: &mut PatDays, d: usize, pos: usize) -> (&'a [Secs], &'a [TripIdx], bool) {
        let mut m = h.m[d];
        if m == DAY_UNRESOLVED {
            m = self.resolve_day(h, d);
        }
        let m = m as usize;
        if m == 0 {
            return (&[], &[], true);
        }
        let b = h.col[d] as usize + pos * m;
        let lo = h.lo[d] as usize;
        (&self.var_deps[b..b + m], &self.var_trips[lo..lo + m], (h.exact >> d) & 1 != 0)
    }

    /// Single-day column lookup without resolving day 1 (for `departures()`).
    #[inline]
    pub fn column_day(&self, d: usize, p: PatternIdx, pos: usize) -> (&'a [Secs], &'a [TripIdx], bool) {
        let pi = p as usize;
        let (col, lo, m, exact) = self.resolve_var(d, pi, self.pat_meta[pi]);
        let m = m as usize;
        if m == 0 {
            return (&[], &[], true);
        }
        let b = col as usize + pos * m;
        let lo = lo as usize;
        (&self.var_deps[b..b + m], &self.var_trips[lo..lo + m], exact)
    }

    #[cold]
    #[inline(never)]
    fn resolve_day(&self, h: &mut PatDays, d: usize) -> u32 {
        let pi = h.p as usize;
        let (col, lo, m, exact) = self.resolve_var(d, pi, self.pat_meta[pi]);
        h.col[d] = col;
        h.lo[d] = lo;
        h.m[d] = m;
        if exact {
            h.exact |= 1 << d;
        }
        m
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
