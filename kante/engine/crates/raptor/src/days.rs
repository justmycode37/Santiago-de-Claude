//! Zero-heap, lock-free per-query date view over the prebuilt mapped [`crate::RaptorIndex`].
//!
//! Every routing array (`day_pat_bits`, `pat_meta`, `day_pat_var`, `pat_vars`,
//! `var_trips`, `var_deps`, `static_board`, `static_sd`) is read in place from
//! `raptorindex.bin` with no per-date heap allocation, no lock contention across
//! concurrent queries, and no cold-date stall.

use crate::index::RaptorIndex;
use kante_core::time::{service_day_start_unix, Date, Secs};
use kante_core::{PatternIdx, TripIdx};
use parking_lot::Mutex;

pub(crate) use crate::index::{ENT_BITS, ENT_MASK, STOP_VAR_EMPTY};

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
    /// Day index in `0 .. ix.n_days` for `date - 1`, `date`, `date + 1` (`None` if outside feed).
    pub day_idx: [Option<usize>; 3],
    /// Per-day active-pattern bitsets (`day_pat_bits` rows, ~13.5 kB/day for CH).
    pub day_bits: [Option<&'a [u64]>; 3],
    /// Per-day stop-variant rows (`day_stop_var` rows, ~69.5 kB/day for CH).
    pub stop_vars: [Option<&'a [u8]>; 3],
    /// Exact per-day earliest/latest departure bounds (`MAX`/`MIN` when no service).
    pub day_t_min: [Secs; 3],
    pub day_t_max: [Secs; 3],
    /// `off[day + MAX_DAY]`: start of service date `date + day` relative to that
    /// of `date`, in seconds. Not `day * DAY`: a service day is 23 or 25 h long
    /// on the nights the clocks change.
    off: [Secs; 2 * MAX_DAY + 1],
}

/// Pattern metadata with day 1 (`date`) pre-resolved for the hot daytime path;
/// days 0 and 2 are resolved on demand when a search spans midnight.
#[derive(Clone, Copy)]
pub(crate) struct PatDays {
    pub p: PatternIdx,
    var_off: u32,
    v0_col: u64,
    v0_trip: u32,
    v0_n: u32,
    col1: u64,
    lo1: u32,
    m1: u32,
    /// Earliest and latest time of any trip of the pattern (service-day seconds).
    pub min: Secs,
    pub max: Secs,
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
        let day_t_min = day_idx.map(|di| di.map_or(Secs::MAX, |i| ix.day_t_min[i]));
        let day_t_max = day_idx.map(|di| di.map_or(Secs::MIN, |i| ix.day_t_max[i]));
        DaySet { ix, day_idx, day_bits, stop_vars, day_t_min, day_t_max, off: offsets.get(date) }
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

    #[inline]
    pub fn pat(&self, p: PatternIdx) -> PatDays {
        let ix = self.ix;
        let meta = ix.pat_meta[p as usize];
        let (col1, lo1, m1) = match self.day_idx[1] {
            Some(di) if self.pat_active_on(1, p) => {
                let lv = ix.day_pat_var[di * ix.n_patterns as usize + p as usize];
                if lv == 0 {
                    (meta.v0_col, meta.v0_trip, meta.v0_n)
                } else if lv != u16::MAX {
                    let v = ix.pat_vars[meta.var_off as usize + lv as usize - 1];
                    (v.col_off, v.trip_off, v.n_trips)
                } else {
                    (0, 0, 0)
                }
            }
            _ => (0, 0, 0),
        };
        PatDays {
            p,
            var_off: meta.var_off,
            v0_col: meta.v0_col,
            v0_trip: meta.v0_trip,
            v0_n: meta.v0_n,
            col1,
            lo1,
            m1,
            min: meta.min,
            max: meta.max,
        }
    }

    /// Scheduled departures at position `pos` of the pattern's trips on day
    /// `d` (0 = the date before the query date), and those trips.
    #[inline]
    pub fn column(&self, h: &PatDays, d: usize, pos: usize) -> (&'a [Secs], &'a [TripIdx]) {
        let ix = self.ix;
        if d == 1 {
            let m = h.m1 as usize;
            if m == 0 {
                return (&[], &[]);
            }
            let b = h.col1 as usize + pos * m;
            return (&ix.var_deps[b..b + m], &ix.var_trips[h.lo1 as usize..h.lo1 as usize + m]);
        }
        let Some(di) = self.day_idx[d] else { return (&[], &[]) };
        if !self.pat_active_on(d, h.p) {
            return (&[], &[]);
        }
        let lv = ix.day_pat_var[di * ix.n_patterns as usize + h.p as usize];
        if lv == u16::MAX {
            return (&[], &[]);
        }
        let (col, lo, m) = if lv == 0 {
            (h.v0_col, h.v0_trip, h.v0_n)
        } else {
            let v = ix.pat_vars[h.var_off as usize + lv as usize - 1];
            (v.col_off, v.trip_off, v.n_trips)
        };
        let m = m as usize;
        let b = col as usize + pos * m;
        (&ix.var_deps[b..b + m], &ix.var_trips[lo as usize..lo as usize + m])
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
