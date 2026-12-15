//! Per-snapshot derived caches shared via [`LiveView::derived`] (`LiveFold` + `PatDelays`).

use crate::lower_bounds::LiveFold;
use kante_core::time::{Date, Secs};
use kante_core::{LiveView, PatternIdx, Timetable, TripIdx};
use rustc_hash::FxHashMap;
use std::borrow::Cow;
use std::sync::OnceLock;

/// Exact per-`(date, pattern)` late and early delay bounds across arrivals and departures.
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct PatDelayBound {
    pub late: Secs,
    pub early: Secs,
}

/// Sparse per-`(date, pattern)` live delay bounds built once per live snapshot for `vehicles()`
/// (tracks both arrival and departure delays in both directions, unlike `DelayIndex`).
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
            let (mut late, mut early) = (0, 0);
            for &d in l.arr_delay.iter().chain(&l.dep_delay) {
                late = late.max(d);
                early = early.max(-d);
            }
            let e = by_date_pat.entry((date, trip.pattern)).or_default();
            e.late = e.late.max(late);
            e.early = e.early.max(early);
        });
        listed.then_some(PatDelays { n_trips: tt.trips.len(), by_date_pat })
    }

    #[inline]
    pub(crate) fn get(&self, date: Date, pattern: PatternIdx) -> Option<PatDelayBound> {
        self.by_date_pat.get(&(date, pattern)).copied()
    }
}

#[derive(Default)]
pub(crate) struct LiveDerived {
    pub fold: OnceLock<Option<LiveFold>>,
    pub pat_delays: OnceLock<Option<PatDelays>>,
}

#[inline]
pub(crate) fn derived_slot(lv: &dyn LiveView) -> Option<&LiveDerived> {
    lv.derived()?.get_or_init(|| Box::new(LiveDerived::default())).downcast_ref::<LiveDerived>()
}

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
