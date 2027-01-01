//! Real-time overlay contract between `kante-rt`/server and `kante-raptor`.

use crate::time::{Date, Secs};
use crate::timetable::{Mode, PatternIdx, StationIdx, StopIdx, Timetable, TripIdx, NONE};

const DELAY_OVERFLOW: i16 = i16::MIN;

#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
struct TripLiveExtra {
    skipped_hi: Box<[u64]>,
    quay: Box<[(u16, StopIdx)]>,
    delay_overflow: Box<[(u32, Secs)]>,
}

/// Compact per-trip live state (56 B): interleaved `i16` `[arr, dep]` delays, 64-stop skipped
/// bitmask, and rare boxed overflow/quay side-table.
#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
pub struct TripLive {
    delays: Box<[i16]>,
    skipped_lo: u64,
    pub updated_at: i64,
    extra: Option<Box<TripLiveExtra>>,
    pub observed_pos: i16,
    pub first_live: i16,
    pub observed_kind: u8,
    pub sources: u8,
    pub cancelled: bool,
    pub inaccurate: bool,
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
    pub fn with_stops(n: usize) -> Self {
        Self { delays: vec![0i16; 2 * n].into_boxed_slice(), observed_pos: -1, first_live: -1, ..Default::default() }
    }

    pub fn uniform(n: usize, delay: Secs) -> Self {
        if delay > DELAY_OVERFLOW as Secs && delay <= i16::MAX as Secs {
            return Self {
                delays: vec![delay as i16; 2 * n].into_boxed_slice(),
                observed_pos: -1,
                first_live: -1,
                ..Default::default()
            };
        }
        let mut l = Self::with_stops(n);
        for p in 0..n {
            l.set_arr_delay(p, delay);
            l.set_dep_delay(p, delay);
        }
        l
    }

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

    pub fn resize_stops(&mut self, n: usize) {
        let want = 2 * n;
        if self.delays.len() == want {
            return;
        }
        edit_slice(&mut self.delays, |v| v.resize(want, 0));
        if let Some(e) = self.extra.as_deref_mut().filter(|e| !e.delay_overflow.is_empty() && want < u32::MAX as usize)
        {
            edit_slice(&mut e.delay_overflow, |ov| ov.retain(|&(k, _)| (k as usize) < want));
        }
    }

    #[inline]
    fn delay_slot(&self, slot: usize) -> Secs {
        let Some(&v) = self.delays.get(slot) else { return 0 };
        if v != DELAY_OVERFLOW {
            v as Secs
        } else {
            self.delay_overflow_at(slot as u32)
        }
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
    #[inline]
    pub fn is_live_at(&self, pos: usize) -> bool {
        self.first_live >= 0 && pos >= self.first_live as usize
    }
    #[inline]
    pub fn is_stop_skipped(&self, pos: usize) -> bool {
        if pos < 64 {
            (self.skipped_lo >> pos) & 1 != 0
        } else {
            self.is_stop_skipped_hi(pos)
        }
    }

    #[cold]
    #[inline(never)]
    fn is_stop_skipped_hi(&self, pos: usize) -> bool {
        self.extra
            .as_deref()
            .and_then(|e| e.skipped_hi.get((pos - 64) / 64))
            .is_some_and(|&bits| (bits >> (pos & 63)) & 1 != 0)
    }

    #[inline]
    pub fn is_skipped(&self, pos: usize) -> bool {
        self.cancelled || self.is_stop_skipped(pos)
    }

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

    #[inline]
    pub fn quay_at(&self, pos: usize) -> StopIdx {
        let (Some(e), Ok(p)) = (self.extra.as_deref(), u16::try_from(pos)) else { return NONE };
        e.quay.binary_search_by_key(&p, |&(k, _)| k).map_or(NONE, |i| e.quay[i].1)
    }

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
        self.skipped_lo.count_ones() as usize
            + self.extra.as_deref().map_or(0, |e| e.skipped_hi.iter().map(|w| w.count_ones() as usize).sum())
    }
    #[inline]
    pub fn quay_changes(&self) -> &[(u16, StopIdx)] {
        self.extra.as_deref().map_or(&[], |e| &e.quay)
    }
    #[inline]
    pub fn has_quay_changes(&self) -> bool {
        !self.quay_changes().is_empty()
    }
    #[inline]
    pub fn raw_delays(&self) -> &[i16] {
        &self.delays
    }
    #[inline]
    pub fn skipped_lo(&self) -> u64 {
        self.skipped_lo
    }
    #[inline]
    pub fn skipped_hi(&self) -> &[u64] {
        self.extra.as_deref().map_or(&[], |e| &e.skipped_hi)
    }
    #[inline]
    pub fn delay_overflow(&self) -> &[(u32, Secs)] {
        self.extra.as_deref().map_or(&[], |e| &e.delay_overflow)
    }
    #[allow(clippy::too_many_arguments)]
    pub fn from_raw(
        delays: Vec<i16>,
        skipped_lo: u64,
        skipped_hi: Vec<u64>,
        quay: Vec<(u16, StopIdx)>,
        delay_overflow: Vec<(u32, Secs)>,
        updated_at: i64,
        observed_pos: i16,
        first_live: i16,
        observed_kind: u8,
        sources: u8,
        cancelled: bool,
        inaccurate: bool,
        congestion: bool,
    ) -> Self {
        let extra = if skipped_hi.is_empty() && quay.is_empty() && delay_overflow.is_empty() {
            None
        } else {
            Some(Box::new(TripLiveExtra {
                skipped_hi: skipped_hi.into_boxed_slice(),
                quay: quay.into_boxed_slice(),
                delay_overflow: delay_overflow.into_boxed_slice(),
            }))
        };
        Self {
            delays: delays.into_boxed_slice(),
            skipped_lo,
            updated_at,
            extra,
            observed_pos,
            first_live,
            observed_kind,
            sources,
            cancelled,
            inaccurate,
            congestion,
        }
    }
}

#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
pub struct ExtraTrip {
    pub id: String,
    pub date: Date,
    pub line: String,
    pub mode: Option<Mode>,
    pub headsign: String,
    pub cancelled: bool,
    pub calls: Vec<ExtraCall>,
    pub observed_pos: i16,
    pub observed_kind: u8,
    pub updated_at: i64,
    pub inaccurate: bool,
    pub congestion: bool,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct ExtraCall {
    pub station: StationIdx,
    pub stop: StopIdx,
    pub platform: String,
    pub aimed_arr: Option<i64>,
    pub aimed_dep: Option<i64>,
    pub arr: Option<i64>,
    pub dep: Option<i64>,
    pub skipped: bool,
}

impl ExtraCall {
    pub fn at(&self) -> Option<i64> {
        self.arr.or(self.dep)
    }
    pub fn leaves(&self) -> Option<i64> {
        self.dep.or(self.arr)
    }
}

pub trait LiveView: Send + Sync {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive>;
    fn max_delay(&self) -> Secs;
    fn delay_bounds(&self, _date: Date) -> DelayBounds<'_> {
        DelayBounds { max: self.max_delay().max(0), pattern: &[], stop: &[] }
    }
    fn extras(&self) -> &[ExtraTrip] {
        &[]
    }
    fn extra(&self, id: &str) -> Option<&ExtraTrip> {
        self.extras().iter().find(|e| e.id == id)
    }
    fn for_each_trip(&self, _f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        false
    }
    fn derived(&self) -> Option<&DerivedSlot> {
        None
    }
}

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
    pub fn get_or_init(
        &self,
        f: impl FnOnce() -> Box<dyn std::any::Any + Send + Sync>,
    ) -> &(dyn std::any::Any + Send + Sync) {
        self.0.get_or_init(f).as_ref()
    }
}

pub const NO_LIVE: Secs = Secs::MIN;
/// Maximum early running against our timetable when the feed has no index.
pub const MAX_EARLY: Secs = 1800;

#[derive(Clone, Copy, Debug)]
pub struct DelayRange {
    late: Secs,
    early: Secs,
    /// Bit `h` (0..31) is set iff at least one live trip overlaps scheduled hour `h` (`[h*3600, (h+1)*3600)`).
    buckets: u32,
}

impl DelayRange {
    const EMPTY: Self = Self { late: NO_LIVE, early: 0, buckets: 0 };
}

/// 32-bit hour bitmask covering every scheduled hour intersecting `[lo, hi]`.
#[inline]
pub fn hour_mask(lo: Secs, hi: Secs) -> u32 {
    if hi < lo {
        return 0;
    }
    let a = lo.div_euclid(3600).clamp(0, 31) as u32;
    let b = hi.div_euclid(3600).clamp(0, 31) as u32;
    let width = b - a + 1;
    let bits = if width >= 32 { u32::MAX } else { (1u32 << width) - 1 };
    bits << a
}

#[derive(Clone, Copy, Debug)]
pub struct DelayBounds<'a> {
    pub max: Secs,
    pub pattern: &'a [DelayRange],
    pub stop: &'a [DelayRange],
}

impl DelayBounds<'_> {
    pub const NONE: DelayBounds<'static> = DelayBounds { max: NO_LIVE, pattern: &[], stop: &[] };

    #[inline]
    pub fn any(&self) -> bool {
        self.max != NO_LIVE
    }
    #[inline]
    pub fn pattern(&self, p: PatternIdx) -> Option<Secs> {
        let late = self.pattern.get(p as usize).map_or(self.max, |b| b.late);
        (late != NO_LIVE).then_some(late.max(0))
    }
    /// Include arrivals too. A later scheduled ride can arrive early without leaving early.
    #[inline]
    pub fn early(&self, p: PatternIdx) -> Secs {
        self.pattern.get(p as usize).map_or(MAX_EARLY, |b| b.early)
    }
    #[inline]
    pub fn stop(&self, s: StopIdx) -> Option<Secs> {
        let late = self.stop.get(s as usize).map_or(self.max, |b| b.late);
        (late != NO_LIVE).then_some(late.max(0))
    }
    #[inline]
    pub fn early_departure(&self, s: StopIdx) -> Secs {
        self.stop.get(s as usize).map_or(MAX_EARLY, |b| b.early)
    }
    /// Whether any live trip on pattern `p` has scheduled times overlapping `[lo, hi]`.
    #[inline]
    pub fn pat_has_live(&self, p: PatternIdx, lo: Secs, hi: Secs) -> bool {
        match self.pattern.get(p as usize) {
            Some(b) => b.late != NO_LIVE && (b.buckets & hour_mask(lo, hi)) != 0,
            None => self.max != NO_LIVE,
        }
    }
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

#[derive(Clone, Debug, Default)]
pub struct DelayIndex {
    dates: Vec<(Date, Secs, Vec<DelayRange>, Vec<DelayRange>)>,
}

impl DelayIndex {
    pub const MAX_DATES: usize = 8;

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
        let (mut ix, mut unknown) = (DelayIndex::default(), Vec::new());
        for (date, trip, l) in trips {
            let k = match ix.dates.iter().position(|e| e.0 == date) {
                Some(k) => k,
                None => {
                    let (np, ns) = match tt {
                        Some(tt) if counts.iter().any(|c| c.0 == date) => (tt.patterns.len(), tt.stops.len()),
                        _ => (0, 0),
                    };
                    ix.dates.push((date, 0, vec![DelayRange::EMPTY; np], vec![DelayRange::EMPTY; ns]));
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
            let pattern = &mut e.2[t.pattern as usize];
            pattern.late = pattern.late.max(worst);
            let tm = tt.trip_times(trip);
            if !tm.is_empty() {
                let (t0, t1) = (tm.get(0), tm.get(tm.len() - 1));
                pattern.buckets |= hour_mask(t0.min(t1), t0.max(t1));
            }
            for (i, &s) in tt.pattern_stops(t.pattern).iter().enumerate() {
                let dep = l.dep_delay_at(i);
                pattern.early = pattern.early.max(dep.min(l.arr_delay_at(i)).saturating_neg());
                let b = &mut e.3[s as usize];
                b.late = b.late.max(dep.max(0));
                b.early = b.early.max(dep.saturating_neg());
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
        assert_eq!(std::mem::size_of::<TripLive>(), 56);
        let mut l = TripLive::with_stops(130);
        assert!(l.extra.is_none() && l.len() == 130 && !l.is_empty() && (l.observed_pos, l.first_live) == (-1, -1));
        l.set_arr_delay(0, -120);
        l.set_dep_delay(0, 300);
        l.set_arr_delay(129, 32767);
        l.set_dep_delay(129, -32767);
        assert!(l.extra.is_none());
        assert_eq!(
            (l.arr_delay_at(0), l.dep_delay_at(0), l.arr_delay_at(129), l.dep_delay_at(129)),
            (-120, 300, 32767, -32767)
        );
        assert_eq!((l.arr_delay_at(999), l.dep_delay_at(999)), (0, 0));

        l.set_arr_delay(5, 60_000);
        l.set_dep_delay(5, -60_000);
        l.set_arr_delay(6, i16::MIN as i32);
        assert_eq!((l.arr_delay_at(5), l.dep_delay_at(5), l.arr_delay_at(6)), (60_000, -60_000, i16::MIN as i32));
        l.set_arr_delay(5, 42);
        assert_eq!((l.arr_delay_at(5), l.dep_delay_at(5)), (42, -60_000));

        assert!(!l.has_skipped() && !l.any_skipped_after(0) && l.skipped_count() == 0);
        for p in [2, 64, 129] {
            l.set_skipped(p, true);
        }
        assert!(l.has_skipped() && l.skipped_count() == 3);
        assert!(l.is_stop_skipped(2) && !l.is_stop_skipped(3) && l.is_stop_skipped(64) && l.is_stop_skipped(129));
        assert!(
            l.any_skipped_after(0)
                && l.any_skipped_after(2)
                && l.any_skipped_after(63)
                && l.any_skipped_after(64)
                && !l.any_skipped_after(129)
        );
        l.set_skipped(129, false);
        assert!(!l.any_skipped_after(64) && l.skipped_count() == 2);

        assert!(!l.has_quay_changes() && l.quay_at(10) == NONE);
        l.set_quay(10, 77);
        l.set_quay(2, 55);
        assert!(l.has_quay_changes() && l.quay_changes() == [(2, 55), (10, 77)]);
        assert_eq!((l.quay_at(2), l.quay_at(10), l.quay_at(3)), (55, 77, NONE));
        l.set_quay(2, NONE);
        assert_eq!((l.quay_at(2), l.quay_at(10)), (NONE, 77));

        let u = TripLive::uniform(3, 45_000);
        assert_eq!(u.arr_delays().collect::<Vec<_>>(), vec![45_000; 3]);
        assert_eq!(u.dep_delays().collect::<Vec<_>>(), vec![45_000; 3]);
        let f = TripLive::from_delays(&[10, -20], &[30, 40]).with_skipped(&[false, true]).with_quay(1, 9);
        assert_eq!(
            (f.arr_delays().collect::<Vec<_>>(), f.dep_delays().collect::<Vec<_>>()),
            (vec![10, -20], vec![30, 40])
        );
        assert!(!f.is_skipped(0) && f.is_skipped(1) && f.quay_at(1) == 9);
    }
}
