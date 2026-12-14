//! Per-snapshot derived caches shared across `kante-raptor` subsystems via [`LiveView::derived`].
//!
//! Each immutable live snapshot exposes a single [`kante_core::DerivedSlot`]. Storing both the
//! lower-bound shortcut graph ([`crate::lower_bounds::LiveFold`]) and per-`(date, pattern)` delay
//! bounds ([`PatDelays`]) inside one [`LiveDerived`] container lets `plan()` and `vehicles()`
//! each populate their half lazily once per snapshot.

use crate::lower_bounds::LiveFold;
use kante_core::time::{Date, Secs};
use kante_core::{LiveView, PatternIdx, Timetable, TripIdx};
use rustc_hash::FxHashMap;
use std::borrow::Cow;
use std::sync::OnceLock;

/// Exact per-`(date, pattern)` late and early delay bounds across both arrivals and departures.
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct PatDelayBound {
    /// Maximum positive delay (`max(0, arr_delay, dep_delay)` across all stops of all live trips).
    pub late: Secs,
    /// Maximum negative delay magnitude (`max(0, -arr_delay, -dep_delay)` across all stops).
    pub early: Secs,
}

/// Sparse per-`(date, pattern)` live delay bounds built once per live snapshot for `vehicles()`.
///
/// Unlike [`kante_core::DelayIndex`] (which tracks departure delays only), this tracks both
/// arrival and departure delays in both directions (late and early) so `vehicles()` never misses
/// a trip whose terminus `arr_delay` exceeds its `dep_delay` or whose first stop runs early.
#[derive(Clone)]
pub(crate) struct PatDelays {
    n_trips: usize,
    by_date_pat: FxHashMap<(Date, PatternIdx), PatDelayBound>,
}

impl PatDelays {
    pub(crate) fn build(tt: &Timetable, live: &dyn LiveView) -> Option<Self> {
        let mut by_date_pat: FxHashMap<(Date, PatternIdx), PatDelayBound> = FxHashMap::default();
        let listed = live.for_each_trip(&mut |date: Date, t: TripIdx, l| {
            let Some(trip) = tt.trips.get(t as usize) else { return };
            let mut late = 0;
            let mut early = 0;
            for &d in l.arr_delay.iter().chain(&l.dep_delay) {
                if d > late {
                    late = d;
                } else if -d > early {
                    early = -d;
                }
            }
            let e = by_date_pat.entry((date, trip.pattern)).or_default();
            if late > e.late {
                e.late = late;
            }
            if early > e.early {
                e.early = early;
            }
        });
        listed.then_some(PatDelays { n_trips: tt.trips.len(), by_date_pat })
    }

    /// Per-pattern bounds on `(date, pattern)`, or `None` if no trip of that pattern has live data.
    #[inline]
    pub(crate) fn get(&self, date: Date, pattern: PatternIdx) -> Option<PatDelayBound> {
        self.by_date_pat.get(&(date, pattern)).copied()
    }
}

/// Container stored inside [`LiveView::derived`].
#[derive(Default)]
pub(crate) struct LiveDerived {
    pub fold: OnceLock<Option<LiveFold>>,
    pub pat_delays: OnceLock<Option<PatDelays>>,
}

#[inline]
pub(crate) fn derived_slot(lv: &dyn LiveView) -> Option<&LiveDerived> {
    lv.derived()?.get_or_init(|| Box::new(LiveDerived::default())).downcast_ref::<LiveDerived>()
}

/// Fetch or build [`PatDelays`] for `lv` (`None` if `lv` cannot enumerate its trips).
pub(crate) fn pat_delays<'l>(tt: &Timetable, lv: &'l dyn LiveView) -> Option<Cow<'l, PatDelays>> {
    if let Some(d) = derived_slot(lv) {
        match d.pat_delays.get_or_init(|| PatDelays::build(tt, lv)) {
            Some(pd) if pd.n_trips == tt.trips.len() => return Some(Cow::Borrowed(pd)),
            None => return None,
            _ => {}
        }
    }
    PatDelays::build(tt, lv).map(Cow::Owned)
}
