//! Real-time overlay contract between the server (which owns the live store,
//! fed by `kante-rt`) and the router (`kante-raptor`).

use crate::time::{Date, Secs};
use crate::timetable::{Mode, PatternIdx, StationIdx, StopIdx, Timetable, TripIdx, NONE};

/// Sentinel in [`TripLive::delays`] meaning the exact `i32` delay lives in [`TripLiveExtra::delay_overflow`].
const DELAY_OVERFLOW: i16 = i16::MIN;

/// Sparse side-table for rare [`TripLive`] fields: skipped stops >= 64 (`word w` covers `64*(w+1)..64*(w+2)`),
/// sorted `(pos, stop)` quay overrides (`stop != NONE`), and sorted `(slot, Secs)` overflow delays (`2*pos`=arr, `2*pos+1`=dep).
#[derive(Clone, Debug, Default)]
struct TripLiveExtra {
    skipped_hi: Box<[u64]>,
    quay: Box<[(u16, StopIdx)]>,
    delay_overflow: Box<[(u32, Secs)]>,
}

/// Live state of one trip on one service date: interleaved `i16` `[arr, dep, ...]` delays, inline 64-stop `u64`
/// skipped bitmask, and optional boxed [`TripLiveExtra`] side-table so typical trips fit in <= 56 B.
#[derive(Clone, Debug, Default)]
pub struct TripLive {
    delays: Box<[i16]>,
    skipped_lo: u64,
    /// Unix time the source last updated this trip.
    pub updated_at: i64,
    extra: Option<Box<TripLiveExtra>>,
    /// Last position for which a *measured* time was reported, -1 if none:
    /// everything after it is a forecast.
    pub observed_pos: i16,
    /// First position with a time from the feed, -1 if none. Times before it
    /// are the timetable's, not live (see [`TripLive::is_live_at`]).
    pub first_live: i16,
    /// What was measured at `observed_pos`: [`OBSERVED_ARR`] and/or
    /// [`OBSERVED_DEP`]. A measured arrival alone does not mean the vehicle has left.
    pub observed_kind: u8,
    /// Feeds that contributed: [`SOURCE_SIRI_ET`] | [`SOURCE_GTFS_RT`].
    pub sources: u8,
    pub cancelled: bool,
    /// The operator flags the forecast as unreliable (SIRI `PredictionInaccurate`).
    pub inaccurate: bool,
    /// The vehicle is in a traffic jam (SIRI `InCongestion`).
    pub congestion: bool,
}

pub const OBSERVED_ARR: u8 = 1;
pub const OBSERVED_DEP: u8 = 2;
pub const SOURCE_SIRI_ET: u8 = 1;
pub const SOURCE_GTFS_RT: u8 = 2;

fn edit_slice<T>(slot: &mut Box<[T]>, f: impl FnOnce(&mut Vec<T>)) {
    let mut v = std::mem::take(slot).into_vec();
    f(&mut v);
    *slot = v.into_boxed_slice();
}

fn sparse_upsert<K: Ord, V>(slot: &mut Box<[(K, V)]>, key: K, val: V) {
    match slot.binary_search_by(|(k, _)| k.cmp(&key)) {
        Ok(i) => slot[i].1 = val,
        Err(i) => edit_slice(slot, |v| v.insert(i, (key, val))),
    }
}

fn sparse_remove<K: Ord, V>(slot: &mut Box<[(K, V)]>, key: &K) {
    if let Ok(i) = slot.binary_search_by(|(k, _)| k.cmp(key)) {
        edit_slice(slot, |v| {
            v.remove(i);
        });
    }
}

impl TripLive {
    /// Allocate zero delays for `n` stops (`observed_pos = -1`, `first_live = -1`).
    pub fn with_stops(n: usize) -> Self {
        Self { delays: vec![0i16; 2 * n].into_boxed_slice(), observed_pos: -1, first_live: -1, ..Default::default() }
    }

    /// Construct with uniform arrival/departure `delay` across `n` stops (`observed_pos = -1`, `first_live = -1`).
    pub fn uniform(n: usize, delay: Secs) -> Self {
        if delay > DELAY_OVERFLOW as Secs && delay <= i16::MAX as Secs {
            return Self { delays: vec![delay as i16; 2 * n].into_boxed_slice(), observed_pos: -1, first_live: -1, ..Default::default() };
        }
        let mut l = Self::with_stops(n);
        for p in 0..n {
            l.set_arr_delay(p, delay);
            l.set_dep_delay(p, delay);
        }
        l
    }

    /// Construct from per-stop arrival/departure delay slices (`observed_pos = -1`, `first_live = -1`).
    pub fn from_delays(arr: &[Secs], dep: &[Secs]) -> Self {
        let mut l = Self::with_stops(arr.len().max(dep.len()));
        for (p, &d) in arr.iter().enumerate() {
            l.set_arr_delay(p, d);
        }
        for (p, &d) in dep.iter().enumerate() {
            l.set_dep_delay(p, d);
        }
        l
    }

    #[inline]
    pub fn len(&self) -> usize {
        self.delays.len() / 2
    }

    #[inline]
    pub fn is_empty(&self) -> bool {
        self.delays.is_empty()
    }

    /// Resize the stop delay table to `n` positions, zero-filling any new entries.
    pub fn resize_stops(&mut self, n: usize) {
        let want = 2 * n;
        if self.delays.len() == want {
            return;
        }
        edit_slice(&mut self.delays, |v| v.resize(want, 0));
        if let Some(e) = self.extra.as_deref_mut().filter(|e| !e.delay_overflow.is_empty() && want < u32::MAX as usize) {
            edit_slice(&mut e.delay_overflow, |ov| ov.retain(|&(k, _)| (k as usize) < want));
        }
    }

    #[inline]
    fn delay_slot(&self, slot: usize) -> Secs {
        let Some(&v) = self.delays.get(slot) else { return 0 };
        if v != DELAY_OVERFLOW { v as Secs } else { self.delay_overflow_at(slot as u32) }
    }

    #[cold]
    #[inline(never)]
    fn delay_overflow_at(&self, slot: u32) -> Secs {
        self.extra
            .as_deref()
            .and_then(|e| e.delay_overflow.binary_search_by_key(&slot, |&(k, _)| k).ok().map(|i| e.delay_overflow[i].1))
            .unwrap_or(0)
    }

    fn set_delay_slot(&mut self, slot: usize, secs: Secs) {
        if slot >= self.delays.len() {
            self.resize_stops(slot / 2 + 1);
        }
        if secs > DELAY_OVERFLOW as Secs && secs <= i16::MAX as Secs {
            if self.delays[slot] == DELAY_OVERFLOW {
                if let Some(e) = self.extra.as_deref_mut() {
                    sparse_remove(&mut e.delay_overflow, &(slot as u32));
                }
            }
            self.delays[slot] = secs as i16;
        } else {
            self.delays[slot] = DELAY_OVERFLOW;
            sparse_upsert(&mut self.extra.get_or_insert_with(Default::default).delay_overflow, slot as u32, secs);
        }
    }

    #[inline]
    pub fn arr_delay_at(&self, pos: usize) -> Secs {
        self.delay_slot(2 * pos)
    }

    #[inline]
    pub fn dep_delay_at(&self, pos: usize) -> Secs {
        self.delay_slot(2 * pos + 1)
    }

    #[inline]
    pub fn set_arr_delay(&mut self, pos: usize, secs: Secs) {
        self.set_delay_slot(2 * pos, secs);
    }

    #[inline]
    pub fn set_dep_delay(&mut self, pos: usize, secs: Secs) {
        self.set_delay_slot(2 * pos + 1, secs);
    }

    #[inline]
    pub fn arr_delays(&self) -> impl Iterator<Item = Secs> + '_ {
        (0..self.len()).map(|p| self.arr_delay_at(p))
    }

    #[inline]
    pub fn dep_delays(&self) -> impl Iterator<Item = Secs> + '_ {
        (0..self.len()).map(|p| self.dep_delay_at(p))
    }

    /// Whether the time at `pos` comes from the feed (reported, or carried
    /// on from an earlier report) rather than the timetable.
    #[inline]
    pub fn is_live_at(&self, pos: usize) -> bool {
        self.first_live >= 0 && pos >= self.first_live as usize
    }

    /// Whether stop `pos` itself was marked skipped (ignoring whole-trip `cancelled`).
    #[inline]
    pub fn is_stop_skipped(&self, pos: usize) -> bool {
        if pos < 64 { (self.skipped_lo >> pos) & 1 != 0 } else { self.is_stop_skipped_hi(pos) }
    }

    #[cold]
    #[inline(never)]
    fn is_stop_skipped_hi(&self, pos: usize) -> bool {
        self.extra.as_deref().and_then(|e| e.skipped_hi.get((pos - 64) / 64)).is_some_and(|&bits| (bits >> (pos & 63)) & 1 != 0)
    }

    #[inline]
    pub fn is_skipped(&self, pos: usize) -> bool {
        self.cancelled || self.is_stop_skipped(pos)
    }

    /// Mark or clear stop `pos` as skipped.
    pub fn set_skipped(&mut self, pos: usize, skipped: bool) {
        if pos < 64 {
            if skipped {
                self.skipped_lo |= 1u64 << pos;
            } else {
                self.skipped_lo &= !(1u64 << pos);
            }
            return;
        }
        let (w, bit) = ((pos - 64) / 64, 1u64 << (pos & 63));
        if skipped {
            let e = self.extra.get_or_insert_with(Default::default);
            if w >= e.skipped_hi.len() {
                edit_slice(&mut e.skipped_hi, |hi| hi.resize(w + 1, 0));
            }
            e.skipped_hi[w] |= bit;
        } else if let Some(word) = self.extra.as_deref_mut().and_then(|e| e.skipped_hi.get_mut(w)) {
            *word &= !bit;
        }
    }

    pub fn with_skipped(mut self, skipped: &[bool]) -> Self {
        for (p, &s) in skipped.iter().enumerate() {
            if s {
                self.set_skipped(p, true);
            }
        }
        self
    }

    #[inline]
    pub fn has_skipped(&self) -> bool {
        self.skipped_lo != 0 || self.extra.as_deref().is_some_and(|e| e.skipped_hi.iter().any(|&w| w != 0))
    }

    /// Whether any stop position strictly after `pos` is marked skipped (ignoring `cancelled`).
    #[inline]
    pub fn any_skipped_after(&self, pos: usize) -> bool {
        let next = pos + 1;
        if next < 64 && (self.skipped_lo >> next) != 0 {
            return true;
        }
        let Some(e) = self.extra.as_deref().filter(|e| !e.skipped_hi.is_empty()) else { return false };
        let (start, first_w) = (next.saturating_sub(64), next.saturating_sub(64) / 64);
        e.skipped_hi
            .iter()
            .enumerate()
            .skip(first_w)
            .any(|(w, &bits)| (if w == first_w { bits >> (start & 63) } else { bits }) != 0)
    }

    /// Overridden boarding point at `pos`, or [`NONE`] when unchanged.
    #[inline]
    pub fn quay_at(&self, pos: usize) -> StopIdx {
        let (Some(e), Ok(p)) = (self.extra.as_deref(), u16::try_from(pos)) else { return NONE };
        e.quay.binary_search_by_key(&p, |&(k, _)| k).map_or(NONE, |i| e.quay[i].1)
    }

    /// Set (or clear with [`NONE`]) the boarding-point override at `pos`.
    pub fn set_quay(&mut self, pos: usize, stop: StopIdx) {
        let Ok(p) = u16::try_from(pos) else { return };
        if stop == NONE {
            if let Some(e) = self.extra.as_deref_mut() {
                sparse_remove(&mut e.quay, &p);
            }
        } else {
            sparse_upsert(&mut self.extra.get_or_insert_with(Default::default).quay, p, stop);
        }
    }

    pub fn with_quay(mut self, pos: usize, stop: StopIdx) -> Self {
        self.set_quay(pos, stop);
        self
    }

    #[inline]
    pub fn skipped_count(&self) -> usize {
        self.skipped_lo.count_ones() as usize + self.extra.as_deref().map_or(0, |e| e.skipped_hi.iter().map(|w| w.count_ones() as usize).sum())
    }

    #[inline]
    pub fn quay_changes(&self) -> &[(u16, StopIdx)] {
        self.extra.as_deref().map_or(&[], |e| &e.quay)
    }

    #[inline]
    pub fn has_quay_changes(&self) -> bool {
        !self.quay_changes().is_empty()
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
        DelayBounds { max: self.max_delay().max(0), pattern: &[], stop: &[] }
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

/// Delay bounds of the live trips of one service date. Each bound is at
/// least `max(0, dep_delay_at(i))` for every position `i` of every trip it
/// covers, cancelled trips and skipped positions included; `NO_LIVE` (or
/// `max == NO_LIVE` for the whole date) means no trip it covers has live data.
#[derive(Clone, Copy, Debug)]
pub struct DelayBounds<'a> {
    /// Over all trips of the date.
    pub max: Secs,
    /// Per pattern, over its trips; empty = unknown (use `max`).
    pub pattern: &'a [Secs],
    /// Per stop, over the trips calling there, at the positions where they
    /// call there; empty = unknown (use `max`).
    pub stop: &'a [Secs],
}

impl DelayBounds<'_> {
    /// No live data on the date.
    pub const NONE: DelayBounds<'static> = DelayBounds { max: NO_LIVE, pattern: &[], stop: &[] };

    /// Whether any trip of the date has live data.
    #[inline]
    pub fn any(&self) -> bool {
        self.max != NO_LIVE
    }
    /// Bound for the trips of pattern `p`, `None` if none of them has live data.
    #[inline]
    pub fn pattern(&self, p: PatternIdx) -> Option<Secs> {
        Self::get(self.max, self.pattern, p as usize)
    }
    /// Bound for the trips calling at stop `s`, `None` if none of them has live data.
    #[inline]
    pub fn stop(&self, s: StopIdx) -> Option<Secs> {
        Self::get(self.max, self.stop, s as usize)
    }
    #[inline]
    fn get(max: Secs, v: &[Secs], i: usize) -> Option<Secs> {
        if max == NO_LIVE {
            return None;
        }
        // A bound is never negative: the router subtracts it to look back.
        match v.get(i) {
            Some(&NO_LIVE) => None,
            Some(&b) => Some(b.max(0)),
            None => Some(max.max(0)),
        }
    }
    /// Drops per-pattern / per-stop bounds that were not built for a
    /// timetable with these sizes.
    pub fn fit(mut self, n_patterns: usize, n_stops: usize) -> Self {
        if self.pattern.len() != n_patterns {
            self.pattern = &[];
        }
        if self.stop.len() != n_stops {
            self.stop = &[];
        }
        self
    }
}

/// [`DelayBounds`] for every service date of a set of live trips; what a
/// [`LiveView`] returns from [`LiveView::delay_bounds`].
#[derive(Clone, Debug, Default)]
pub struct DelayIndex {
    /// `(date, max, per pattern, per stop)`; snapshots span a few dates.
    dates: Vec<(Date, Secs, Vec<Secs>, Vec<Secs>)>,
}

impl DelayIndex {
    /// Dates that get per-pattern and per-stop bounds. Those cost memory per
    /// date (4 bytes per pattern and stop); a feed normally spans two or three.
    pub const MAX_DATES: usize = 8;

    /// Bounds of `trips`. Without a timetable (or for a date with a trip it
    /// does not know) only the per-date maximum is kept; the same goes for all
    /// but the [`Self::MAX_DATES`] dates with most live trips.
    pub fn build<'a, I>(tt: Option<&Timetable>, trips: I) -> Self
    where
        I: IntoIterator<Item = (Date, TripIdx, &'a TripLive)>,
        I::IntoIter: Clone,
    {
        let trips = trips.into_iter();
        let mut counts: Vec<(Date, usize)> = Vec::new();
        for (date, _, _) in trips.clone() {
            match counts.iter_mut().find(|c| c.0 == date) {
                Some(c) => c.1 += 1,
                None => counts.push((date, 1)),
            }
        }
        counts.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        counts.truncate(Self::MAX_DATES);
        let mut ix = DelayIndex::default();
        let mut unknown: Vec<Date> = Vec::new();
        for (date, trip, l) in trips {
            let k = match ix.dates.iter().position(|e| e.0 == date) {
                Some(k) => k,
                None => {
                    let (np, ns) = match tt {
                        Some(tt) if counts.iter().any(|c| c.0 == date) => (tt.patterns.len(), tt.stops.len()),
                        _ => (0, 0),
                    };
                    ix.dates.push((date, 0, vec![NO_LIVE; np], vec![NO_LIVE; ns]));
                    ix.dates.len() - 1
                }
            };
            let e = &mut ix.dates[k];
            let worst = l.dep_delays().max().unwrap_or(0).max(0);
            e.1 = e.1.max(worst);
            let Some(tt) = tt else { continue };
            if e.2.is_empty() {
                continue;
            }
            let Some(t) = tt.trips.get(trip as usize) else {
                if !unknown.contains(&date) {
                    unknown.push(date);
                }
                continue;
            };
            let p = t.pattern;
            e.2[p as usize] = e.2[p as usize].max(worst);
            for (i, &s) in tt.pattern_stops(p).iter().enumerate() {
                let b = &mut e.3[s as usize];
                *b = (*b).max(l.dep_delay_at(i).max(0));
            }
        }
        for e in &mut ix.dates {
            if tt.is_none() || unknown.contains(&e.0) {
                e.2 = Vec::new();
                e.3 = Vec::new();
            }
        }
        ix
    }

    pub fn get(&self, date: Date) -> DelayBounds<'_> {
        match self.dates.iter().find(|e| e.0 == date) {
            Some((_, max, pattern, stop)) => DelayBounds { max: *max, pattern, stop },
            None => DelayBounds::NONE,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trip_live_packed_layout_overflow_and_bitmask() {
        assert_eq!(std::mem::size_of::<TripLive>(), 56, "TripLive size {}", std::mem::size_of::<TripLive>());
        let mut l = TripLive::with_stops(130);
        assert!(l.extra.is_none() && l.len() == 130 && !l.is_empty());
        assert_eq!((l.observed_pos, l.first_live), (-1, -1));
        l.set_arr_delay(0, -120);
        l.set_dep_delay(0, 300);
        l.set_arr_delay(129, 32767);
        l.set_dep_delay(129, -32767);
        assert!(l.extra.is_none());
        assert_eq!((l.arr_delay_at(0), l.dep_delay_at(0), l.arr_delay_at(129), l.dep_delay_at(129)), (-120, 300, 32767, -32767));
        assert_eq!((l.arr_delay_at(999), l.dep_delay_at(999)), (0, 0));

        // Overflow delays (> i16::MAX or <= i16::MIN) round-trip losslessly and clear cleanly.
        l.set_arr_delay(5, 60_000);
        l.set_dep_delay(5, -60_000);
        l.set_arr_delay(6, i16::MIN as i32);
        assert_eq!((l.arr_delay_at(5), l.dep_delay_at(5), l.arr_delay_at(6)), (60_000, -60_000, i16::MIN as i32));
        l.set_arr_delay(5, 42);
        assert_eq!((l.arr_delay_at(5), l.dep_delay_at(5)), (42, -60_000));

        // Skipped bitmask: low (<64) and high (>=64) stops + any_skipped_after + skipped_count.
        assert!(!l.has_skipped() && !l.any_skipped_after(0) && l.skipped_count() == 0);
        for p in [2, 64, 129] {
            l.set_skipped(p, true);
        }
        assert!(l.has_skipped() && l.skipped_count() == 3);
        assert!(l.is_stop_skipped(2) && !l.is_stop_skipped(3) && l.is_stop_skipped(64) && l.is_stop_skipped(129));
        assert!(l.any_skipped_after(0) && l.any_skipped_after(2) && l.any_skipped_after(63) && l.any_skipped_after(64) && !l.any_skipped_after(129));
        l.set_skipped(129, false);
        assert!(!l.any_skipped_after(64) && l.skipped_count() == 2);

        // Sparse quay overrides.
        assert!(!l.has_quay_changes() && l.quay_at(10) == NONE);
        l.set_quay(10, 77);
        l.set_quay(2, 55);
        assert!(l.has_quay_changes());
        assert_eq!(l.quay_changes(), &[(2, 55), (10, 77)]);
        assert_eq!((l.quay_at(2), l.quay_at(10), l.quay_at(3)), (55, 77, NONE));
        l.set_quay(2, NONE);
        assert_eq!((l.quay_at(2), l.quay_at(10)), (NONE, 77));

        // Constructors and iterators.
        let u = TripLive::uniform(3, 45_000);
        assert_eq!(u.arr_delays().collect::<Vec<_>>(), vec![45_000; 3]);
        assert_eq!(u.dep_delays().collect::<Vec<_>>(), vec![45_000; 3]);
        let f = TripLive::from_delays(&[10, -20], &[30, 40]).with_skipped(&[false, true]).with_quay(1, 9);
        assert_eq!(f.arr_delays().collect::<Vec<_>>(), vec![10, -20]);
        assert_eq!(f.dep_delays().collect::<Vec<_>>(), vec![30, 40]);
        assert!(!f.is_skipped(0) && f.is_skipped(1) && f.quay_at(1) == 9);
    }
}
