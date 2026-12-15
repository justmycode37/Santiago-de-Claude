//! Real-time overlay contract between the server (which owns the live store,
//! fed by `kante-rt`) and the router (`kante-raptor`).

use crate::time::{Date, Secs};
use crate::timetable::{Mode, PatternIdx, StationIdx, StopIdx, Timetable, TripIdx};

/// Live state of one trip on one service date. Vectors are indexed by stop
/// position in the trip's pattern and have `n_stops` entries unless noted.
#[derive(Clone, Debug, Default)]
pub struct TripLive {
    pub cancelled: bool,
    /// Seconds to add to the scheduled arrival / departure (may be negative).
    pub arr_delay: Vec<i32>,
    pub dep_delay: Vec<i32>,
    /// Stop positions not served today. Empty = all served.
    pub skipped: Vec<bool>,
    /// Boarding point actually used per position, `NONE` where unchanged.
    /// Empty = no changes.
    pub quay: Vec<StopIdx>,
    /// Last position for which a *measured* time was reported, -1 if none:
    /// everything after it is a forecast.
    pub observed_pos: i16,
    /// What was measured at `observed_pos`: [`OBSERVED_ARR`] and/or
    /// [`OBSERVED_DEP`]. A measured arrival alone does not mean the vehicle has left.
    pub observed_kind: u8,
    /// First position with a time from the feed, -1 if none. Times before it
    /// are the timetable's, not live (see [`TripLive::is_live_at`]).
    pub first_live: i16,
    /// Unix time the source last updated this trip.
    pub updated_at: i64,
    /// The live sources that reported it, a bit each ([`crate::region::live_bit`]): Switzerland's
    /// [`SOURCE_SIRI_ET`] | [`SOURCE_GTFS_RT`], then the other regions'. Its freshness is theirs.
    pub sources: u8,
    /// The operator flags the forecast as unreliable (SIRI `PredictionInaccurate`).
    pub inaccurate: bool,
    /// The vehicle is in a traffic jam (SIRI `InCongestion`).
    pub congestion: bool,
}

pub const OBSERVED_ARR: u8 = 1;
pub const OBSERVED_DEP: u8 = 2;
pub const SOURCE_SIRI_ET: u8 = 1;
pub const SOURCE_GTFS_RT: u8 = 2;

impl TripLive {
    #[inline]
    pub fn arr_delay_at(&self, pos: usize) -> Secs {
        self.arr_delay.get(pos).copied().unwrap_or(0)
    }
    #[inline]
    pub fn dep_delay_at(&self, pos: usize) -> Secs {
        self.dep_delay.get(pos).copied().unwrap_or(0)
    }
    /// Whether the time at `pos` comes from the feed (reported, or carried
    /// on from an earlier report) rather than the timetable.
    #[inline]
    pub fn is_live_at(&self, pos: usize) -> bool {
        self.first_live >= 0 && pos >= self.first_live as usize
    }
    #[inline]
    pub fn is_skipped(&self, pos: usize) -> bool {
        self.cancelled || self.skipped.get(pos).copied().unwrap_or(false)
    }
}

/// A journey the live feed reports that is not in the timetable: a
/// replacement bus, an extra train. It exists only while the feed carries it
/// and cannot be planned with; it can be shown, tracked and found at a stop.
#[derive(Clone, Debug, Default)]
pub struct ExtraTrip {
    /// `extra:<journey reference of the feed>`.
    pub id: String,
    /// Operating day.
    pub date: Date,
    /// Line as published ("EV", "S 1", "IC 8").
    pub line: String,
    pub mode: Option<Mode>,
    pub headsign: String,
    pub cancelled: bool,
    /// Calls at stops the timetable knows, in order (calls elsewhere are left out).
    pub calls: Vec<ExtraCall>,
    /// Last call with a measured time, -1 if none; see [`TripLive::observed_kind`].
    pub observed_pos: i16,
    pub observed_kind: u8,
    pub updated_at: i64,
    /// The live source that reported it (a bit, as [`TripLive::sources`]).
    pub sources: u8,
    pub inaccurate: bool,
    pub congestion: bool,
}

#[derive(Clone, Debug)]
pub struct ExtraCall {
    pub station: StationIdx,
    /// The boarding point, or the station's first stop when the feed names none.
    pub stop: StopIdx,
    /// Platform name as the feed gives it, may be empty.
    pub platform: String,
    /// Unix seconds. `arr`/`dep` are the live times (measured, else forecast, else aimed).
    pub aimed_arr: Option<i64>,
    pub aimed_dep: Option<i64>,
    pub arr: Option<i64>,
    pub dep: Option<i64>,
    pub skipped: bool,
}

impl ExtraCall {
    /// Live arrival, else live departure.
    pub fn at(&self) -> Option<i64> {
        self.arr.or(self.dep)
    }
    /// Live departure, else live arrival.
    pub fn leaves(&self) -> Option<i64> {
        self.dep.or(self.arr)
    }
}

/// An immutable snapshot of live data. The server swaps in a new snapshot
/// after every poll; queries hold one snapshot for their whole run.
pub trait LiveView: Send + Sync {
    /// Live state of `trip` on service date `date`, if any is known.
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive>;
    /// Upper bound on any positive departure delay in the snapshot. The router
    /// uses it to look back for late-running trips that are still catchable.
    fn max_delay(&self) -> Secs;
    /// Finer bounds for the trips of service date `date` (see [`DelayBounds`]),
    /// so that one very late train does not make every lookup look back as
    /// far as [`LiveView::max_delay`]. The router uses the smaller of the two.
    /// The default claims live data everywhere, delayed up to `max_delay`.
    fn delay_bounds(&self, _date: Date) -> DelayBounds<'_> {
        DelayBounds::max_only(self.max_delay().max(0))
    }
    /// Journeys that are not in the timetable (see [`ExtraTrip`]).
    fn extras(&self) -> &[ExtraTrip] {
        &[]
    }
    /// One of [`LiveView::extras`] by its id.
    fn extra(&self, id: &str) -> Option<&ExtraTrip> {
        self.extras().iter().find(|e| e.id == id)
    }
    /// Calls `f` for every trip that has live data. Returns `false` when the
    /// view cannot list its trips; the router then plans without the
    /// per-stop lower bounds it derives from them (long searches are slower).
    fn for_each_trip(&self, _f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        false
    }
    /// Storage for what a router derives from this snapshot, so that it is
    /// computed once per snapshot instead of once per query. Only a view
    /// whose contents never change may return a slot.
    fn derived(&self) -> Option<&DerivedSlot> {
        None
    }
}

/// See [`LiveView::derived`]: set at most once, by the first query that
/// needs it. A clone starts empty.
#[derive(Default)]
pub struct DerivedSlot(std::sync::OnceLock<Box<dyn std::any::Any + Send + Sync>>);

impl Clone for DerivedSlot {
    fn clone(&self) -> Self {
        DerivedSlot::default()
    }
}

impl std::fmt::Debug for DerivedSlot {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(if self.0.get().is_some() { "DerivedSlot(set)" } else { "DerivedSlot(empty)" })
    }
}

impl DerivedSlot {
    pub fn get_or_init(&self, f: impl FnOnce() -> Box<dyn std::any::Any + Send + Sync>) -> &(dyn std::any::Any + Send + Sync) {
        self.0.get_or_init(f).as_ref()
    }
}

/// In [`DelayBounds`] slices: no trip there has live data.
pub const NO_LIVE: Secs = Secs::MIN;

/// Sparse per-date delay bounds (`NO_LIVE` = no live trips).
#[derive(Clone, Copy, Debug)]
pub struct DelayBounds<'a> {
    pub max: Secs,
    pub pattern: &'a [(PatternIdx, Secs)],
    pub stop: &'a [(StopIdx, Secs)],
    pub n_patterns: usize,
    pub n_stops: usize,
}

impl DelayBounds<'_> {
    pub const NONE: DelayBounds<'static> = DelayBounds { max: NO_LIVE, pattern: &[], stop: &[], n_patterns: 0, n_stops: 0 };
    #[inline] pub const fn max_only(max: Secs) -> DelayBounds<'static> { DelayBounds { max, pattern: &[], stop: &[], n_patterns: 0, n_stops: 0 } }
    #[inline] pub fn any(&self) -> bool { self.max != NO_LIVE }
    #[inline] pub fn pattern(&self, p: PatternIdx) -> Option<Secs> { Self::get(self.max, self.pattern, p) }
    #[inline] pub fn stop(&self, s: StopIdx) -> Option<Secs> { Self::get(self.max, self.stop, s) }
    #[inline]
    fn get(max: Secs, v: &[(u32, Secs)], id: u32) -> Option<Secs> {
        if max == NO_LIVE { return None; }
        if v.is_empty() { return Some(max.max(0)); }
        v.binary_search_by_key(&id, |e| e.0).ok().map(|i| v[i].1.max(0))
    }
    pub fn fit(mut self, n_patterns: usize, n_stops: usize) -> Self {
        if self.n_patterns != n_patterns { self.pattern = &[]; }
        if self.n_stops != n_stops { self.stop = &[]; }
        self
    }
}

#[derive(Clone, Debug)]
struct DateBounds { date: Date, max: Secs, pattern: Vec<(PatternIdx, Secs)>, stop: Vec<(StopIdx, Secs)>, n_patterns: usize, n_stops: usize }

#[derive(Clone, Debug, Default)]
pub struct DelayIndex { dates: Vec<DateBounds> }

impl DelayIndex {
    pub const MAX_DATES: usize = 8;

    pub fn build<'a, I>(tt: Option<&Timetable>, trips: I) -> Self
    where I: IntoIterator<Item = (Date, TripIdx, &'a TripLive)>, I::IntoIter: Clone {
        use rustc_hash::FxHashMap;
        let trips = trips.into_iter();
        let mut counts: Vec<(Date, usize)> = Vec::new();
        for (date, _, _) in trips.clone() {
            match counts.iter_mut().find(|c| c.0 == date) { Some(c) => c.1 += 1, None => counts.push((date, 1)) }
        }
        counts.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        counts.truncate(Self::MAX_DATES);

        struct Acc { date: Date, max: Secs, indexed: bool, unknown: bool, pat: FxHashMap<PatternIdx, Secs>, stop: FxHashMap<StopIdx, Secs> }
        let (mut accs, (np, ns)): (Vec<Acc>, _) = (Vec::new(), tt.map_or((0, 0), |t| (t.patterns.len(), t.stops.len())));
        for (date, trip, l) in trips {
            let k = accs.iter().position(|e| e.date == date).unwrap_or_else(|| {
                accs.push(Acc { date, max: 0, indexed: tt.is_some() && counts.iter().any(|c| c.0 == date), unknown: false, pat: FxHashMap::default(), stop: FxHashMap::default() });
                accs.len() - 1
            });
            let (e, worst) = (&mut accs[k], l.dep_delay.iter().copied().max().unwrap_or(0).max(0));
            e.max = e.max.max(worst);
            let Some(tt) = tt else { continue };
            if !e.indexed || e.unknown { continue; }
            let Some(t) = tt.trips.get(trip as usize) else { e.unknown = true; continue };
            e.pat.entry(t.pattern).and_modify(|b| *b = (*b).max(worst)).or_insert(worst);
            for (i, &s) in tt.pattern_stops(t.pattern).iter().enumerate() {
                let d = l.dep_delay_at(i).max(0);
                e.stop.entry(s).and_modify(|b| *b = (*b).max(d)).or_insert(d);
            }
        }
        let dates = accs.into_iter().map(|a| if !a.indexed || a.unknown {
            DateBounds { date: a.date, max: a.max, pattern: Vec::new(), stop: Vec::new(), n_patterns: 0, n_stops: 0 }
        } else {
            let (mut pattern, mut stop): (Vec<_>, Vec<_>) = (a.pat.into_iter().collect(), a.stop.into_iter().collect());
            pattern.sort_unstable_by_key(|x| x.0);
            stop.sort_unstable_by_key(|x| x.0);
            DateBounds { date: a.date, max: a.max, pattern, stop, n_patterns: np, n_stops: ns }
        }).collect();
        DelayIndex { dates }
    }

    pub fn merge<'a>(indices: impl IntoIterator<Item = &'a DelayIndex>) -> Self {
        let mut out: Vec<DateBounds> = Vec::new();
        for db in indices.into_iter().flat_map(|ix| &ix.dates) {
            match out.iter_mut().find(|e| e.date == db.date) {
                Some(e) => {
                    e.max = e.max.max(db.max);
                    if e.pattern.is_empty() || db.pattern.is_empty() || e.n_patterns != db.n_patterns || e.n_stops != db.n_stops {
                        e.pattern.clear(); e.stop.clear(); e.n_patterns = 0; e.n_stops = 0;
                    } else {
                        e.pattern = merge_sparse(&e.pattern, &db.pattern);
                        e.stop = merge_sparse(&e.stop, &db.stop);
                    }
                }
                None => out.push(db.clone()),
            }
        }
        DelayIndex { dates: out }
    }

    pub fn get(&self, date: Date) -> DelayBounds<'_> {
        self.dates.iter().find(|e| e.date == date)
            .map_or(DelayBounds::NONE, |e| DelayBounds { max: e.max, pattern: &e.pattern, stop: &e.stop, n_patterns: e.n_patterns, n_stops: e.n_stops })
    }
}

fn merge_sparse(a: &[(u32, Secs)], b: &[(u32, Secs)]) -> Vec<(u32, Secs)> {
    let (mut out, mut i, mut j) = (Vec::with_capacity(a.len() + b.len()), 0, 0);
    while i < a.len() && j < b.len() {
        match a[i].0.cmp(&b[j].0) {
            std::cmp::Ordering::Less => { out.push(a[i]); i += 1; }
            std::cmp::Ordering::Greater => { out.push(b[j]); j += 1; }
            std::cmp::Ordering::Equal => { out.push((a[i].0, a[i].1.max(b[j].1))); i += 1; j += 1; }
        }
    }
    out.extend_from_slice(&a[i..]);
    out.extend_from_slice(&b[j..]);
    out
}
