//! The immutable live overlay the router queries.
//!
//! One snapshot is built per poll from what every live source reported, and swapped in as a whole
//! (`Arc<LiveSnapshot>`); queries keep the snapshot they started with. What the sources report is resolved first
//! (a trip's own feed's sources before another feed's: [`LiveSnapshotBuilder::add_source`]), and a vehicle's
//! lateness is carried on into the trips it goes on as over that, whichever feed's they are.

use crate::matcher::{MatchMethod, MatchedTrip, Matcher, REPORTED_ARR, REPORTED_DEP, REPORTED_SKIP};
use crate::model::{FeedMeta, RtJourney};
use kante_core::region::LiveSource;
use kante_core::time::{self, Date, Secs};
use kante_core::{DelayBounds, DelayIndex, DerivedSlot, ExtraTrip, FeedIdx, LiveView, Timetable, TripIdx, TripLive, NONE, OBSERVED_DEP};
use std::collections::HashMap;
use std::hash::{BuildHasherDefault, Hasher};
use std::sync::Arc;

/// Hasher for `(Date, TripIdx)` keys: the router looks trips up on its hot
/// path, where SipHash would cost more than the rest of the lookup.
#[derive(Default, Clone, Copy)]
pub struct KeyHasher(u64);

impl Hasher for KeyHasher {
    #[inline]
    fn write(&mut self, bytes: &[u8]) {
        for &b in bytes {
            self.0 = (self.0.rotate_left(8) ^ b as u64).wrapping_mul(0x9e37_79b9_7f4a_7c15);
        }
    }
    #[inline]
    fn write_u32(&mut self, v: u32) {
        self.0 = (self.0.rotate_left(32) ^ v as u64).wrapping_mul(0x9e37_79b9_7f4a_7c15);
    }
    #[inline]
    fn write_i32(&mut self, v: i32) {
        self.write_u32(v as u32)
    }
    #[inline]
    fn write_u64(&mut self, v: u64) {
        self.0 = v;
    }
    #[inline]
    fn finish(&self) -> u64 {
        // Fold the well-mixed high bits into the low ones the table indexes by.
        self.0 ^ (self.0 >> 29)
    }
}

type Key = (Date, TripIdx);
type Map<V> = HashMap<Key, V, BuildHasherDefault<KeyHasher>>;

/// Live state of all matched trips at one point in time.
#[derive(Default)]
pub struct LiveSnapshot {
    trips: Map<Arc<TripLive>>,
    /// `(position, planned, current)` platform texts per trip, for display.
    changes: Map<Vec<(u16, String, String)>>,
    max_delay: Secs,
    /// Trips running at least [`LATE_THRESHOLD`] late, latest first.
    late: Vec<(Date, TripIdx, Secs)>,
    common_max_delay: Secs,
    /// Sparse delay bounds per date, pattern and stop for the router.
    bounds: DelayIndex,
    /// Journeys that are not in the timetable, and their index by id.
    extras: Vec<ExtraTrip>,
    extra_ids: HashMap<String, usize>,
    /// Feeds that went into this snapshot.
    pub feeds: Vec<FeedMeta>,
    /// What the router derives from the snapshot (see [`LiveView::derived`]).
    derived: DerivedSlot,
}

/// Delay from which a trip is listed in [`LiveSnapshot::late_trips`].
pub const LATE_THRESHOLD: Secs = 900;

impl LiveSnapshot {
    pub fn len(&self) -> usize {
        self.trips.len()
    }
    pub fn is_empty(&self) -> bool {
        self.trips.is_empty()
    }
    pub fn iter(&self) -> impl Iterator<Item = (Date, TripIdx, &TripLive)> {
        self.trips.iter().map(|(&(d, t), l)| (d, t, l.as_ref()))
    }
    pub fn bounds(&self) -> &DelayIndex {
        &self.bounds
    }
    /// Platform texts `(position, planned, current)` of a trip where the live
    /// platform differs from the plan; empty if none. `TripLive::quay` has the
    /// resolved boarding point where there is one.
    pub fn platform_changes(&self, date: Date, trip: TripIdx) -> &[(u16, String, String)] {
        self.changes.get(&(date, trip)).map(Vec::as_slice).unwrap_or(&[])
    }
    /// The few trips that are very late (largest departure delay ≥
    /// [`LATE_THRESHOLD`]), latest first, with that delay. `max_delay()` is
    /// dictated by the worst of them — one ICE 2.5 h late makes it 9,000 s —
    /// so a router can look back only [`LiveSnapshot::common_max_delay`] in
    /// general and handle these trips one by one.
    pub fn late_trips(&self) -> &[(Date, TripIdx, Secs)] {
        &self.late
    }
    /// Largest positive departure delay among the trips *not* in
    /// [`LiveSnapshot::late_trips`] (below [`LATE_THRESHOLD`]).
    pub fn common_max_delay(&self) -> Secs {
        self.common_max_delay
    }
    /// Newest feed timestamp in the snapshot (unix seconds), 0 if none.
    pub fn timestamp(&self) -> i64 {
        self.feeds.iter().map(|f| f.timestamp).max().unwrap_or(0)
    }
}

impl LiveView for LiveSnapshot {
    #[inline]
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.trips.get(&(date, trip)).map(Arc::as_ref)
    }
    #[inline]
    fn max_delay(&self) -> Secs {
        self.max_delay
    }
    fn delay_bounds(&self, date: Date) -> DelayBounds<'_> {
        self.bounds.get(date)
    }
    fn extras(&self) -> &[ExtraTrip] {
        &self.extras
    }
    fn extra(&self, id: &str) -> Option<&ExtraTrip> {
        self.extra_ids.get(id).map(|&i| &self.extras[i])
    }
    fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        for (&(d, t), l) in &self.trips {
            f(d, t, l.as_ref());
        }
        true
    }
    fn derived(&self) -> Option<&DerivedSlot> {
        Some(&self.derived)
    }
}

/// A matched trip whose `TripLive` payload is shared across polls via `Arc` so unchanged
/// entities incur zero vector clones when a feed refreshes.
#[derive(Clone, Debug)]
pub struct SharedMatched {
    pub trip: TripIdx,
    pub date: Date,
    pub live: Arc<TripLive>,
    pub platform_changes: Vec<(u16, String, String)>,
    pub reported: Vec<u8>,
    pub own_timestamp: bool,
}

impl SharedMatched {
    /// As reported in a document of time `doc_ts`: an update without a time of its own is as current as its
    /// document, also when the update itself did not change since an earlier one.
    fn as_of(&self, doc_ts: i64) -> SharedMatched {
        if self.own_timestamp || self.live.updated_at == doc_ts {
            return self.clone();
        }
        let mut m = self.clone();
        Arc::make_mut(&mut m.live).updated_at = doc_ts;
        m
    }
}

impl From<MatchedTrip> for SharedMatched {
    fn from(m: MatchedTrip) -> Self {
        SharedMatched {
            trip: m.trip,
            date: m.date,
            live: Arc::new(m.live),
            platform_changes: m.platform_changes,
            reported: m.reported,
            own_timestamp: m.own_timestamp,
        }
    }
}

/// Statistics for one incremental GTFS-RT poll.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct IncrementalStats {
    pub entities: usize,
    pub reused: usize,
    pub decoded: usize,
    pub matched: usize,
}

/// Per-source incremental cache for GTFS-RT polls: hashes each raw protobuf `TripUpdate`
/// before decoding and reuses the previous poll's `SharedMatched` (`Arc<TripLive>`) whenever
/// the update's bytes did not change (immune to duplicate or renumbered `FeedEntity.id`s).
#[derive(Default)]
pub struct IncrementalGtfsCache {
    /// `content_hash -> matched_trips`
    entries: HashMap<u64, Vec<SharedMatched>, BuildHasherDefault<KeyHasher>>,
    last_other_version: bool,
}

impl IncrementalGtfsCache {
    /// Stream-parse a document of live source `source` (its bit, [`kante_core::region::live_bit`]), which reports on
    /// timetable feed `feed`, decoding and matching only entities whose raw `TripUpdate` changed since the previous
    /// poll. Returns `(meta, the trips, combined per trip and date, stats)`.
    pub fn ingest(
        &mut self,
        bytes: &[u8],
        tt: &Timetable,
        matcher: &Matcher,
        feed: FeedIdx,
        source: u8,
        check_feed_version: bool,
    ) -> anyhow::Result<(FeedMeta, Vec<SharedMatched>, IncrementalStats)> {
        let other = |version: &str| check_feed_version && !version.is_empty() && version != tt.feed_version;
        let mut next: HashMap<u64, Vec<SharedMatched>, BuildHasherDefault<KeyHasher>> = HashMap::with_capacity_and_hasher(self.entries.len().max(1024), Default::default());
        let mut out: Vec<SharedMatched> = Vec::with_capacity(self.entries.len().max(1024));
        let mut stats = IncrementalStats::default();
        let mut scratch: Vec<MatchedTrip> = Vec::with_capacity(4);
        let prev_other = self.last_other_version;
        let mut warned = false;

        // (the header comes first, wherever the document has it)
        let meta = crate::gtfsrt::parse_gtfs_rt_streaming(bytes, |m, content_hash, raw| {
            let other_version = other(&m.feed_version);
            if other_version && !warned {
                eprintln!("live: gtfs-rt refers to timetable {} but {} is loaded; matching without its trip ids", m.feed_version, tt.feed_version);
                warned = true;
            }
            stats.entities += 1;
            if other_version == prev_other {
                if let Some(prev_matches) = self.entries.get(&content_hash) {
                    stats.reused += 1;
                    stats.matched += prev_matches.len();
                    let now: Vec<SharedMatched> = prev_matches.iter().map(|p| p.as_of(m.timestamp)).collect();
                    out.extend(now.iter().cloned());
                    next.entry(content_hash).or_insert(now);
                    return Ok(());
                }
            }
            stats.decoded += 1;
            let mut j = crate::gtfsrt::decode_trip_update(raw, m.timestamp)?;
            if other_version {
                j.trip_id.clear();
            }
            scratch.clear();
            let _ = matcher.match_journey(tt, feed, &j, &mut scratch);
            let mut shared: Vec<SharedMatched> = Vec::with_capacity(scratch.len());
            for mut m in scratch.drain(..) {
                m.live.sources = source;
                shared.push(SharedMatched::from(m));
            }
            stats.matched += shared.len();
            out.extend(shared.iter().cloned());
            next.insert(content_hash, shared);
            Ok(())
        })?;
        self.entries = next;
        self.last_other_version = other(&meta.feed_version);
        Ok((meta, combine_per_trip(tt, out), stats))
    }
}

/// One source's reports, one per trip and date: where several of its updates reach one trip (two ids of trips the
/// join made one, each for its stretch; an update and a cancellation), they are combined event by event
/// ([`combine`]). Single reports stay as they are (shared).
pub fn combine_per_trip(tt: &Timetable, reports: Vec<SharedMatched>) -> Vec<SharedMatched> {
    let mut at: HashMap<Key, usize, BuildHasherDefault<KeyHasher>> = HashMap::with_capacity_and_hasher(reports.len(), Default::default());
    let mut out: Vec<SharedMatched> = Vec::with_capacity(reports.len());
    for m in reports {
        match at.get(&(m.date, m.trip)) {
            Some(&i) => out[i] = combine(tt, &out[i], &m),
            None => {
                at.insert((m.date, m.trip), out.len());
                out.push(m);
            }
        }
    }
    out
}

/// Two reports of one source on one trip and date, `b` the later in its document, as one. Each event (an arrival,
/// a departure, a skipped call) is taken from the report that reports it, from the one updated later where both
/// do (`b` on a tie); an event neither reports, from the report whose last reported call before it is the later
/// (it carried its delay on to there), `b` on a tie. Then no call is left before the one before it (measured times
/// stay). Cancelled as the report updated later says; on a tie, cancelled where either is. Measured: the further
/// one; live from the earlier of the two; the boarding point and the platform change of a call, the report's whose
/// time is taken there.
pub fn combine(tt: &Timetable, a: &SharedMatched, b: &SharedMatched) -> SharedMatched {
    let (la, lb) = (a.live.as_ref(), b.live.as_ref());
    let n = la.arr_delay.len();
    if lb.arr_delay.len() != n || a.reported.len() != n || b.reported.len() != n {
        return b.clone();
    }
    let b_newer = lb.updated_at >= la.updated_at;
    let pick = |p: usize, ev: u8| -> Option<bool> {
        match (a.reported[p] & ev != 0, b.reported[p] & ev != 0) {
            (false, false) => None,
            (true, false) => Some(false),
            (false, true) => Some(true),
            (true, true) => Some(b_newer),
        }
    };
    let (mut last_a, mut last_b) = (-1i32, -1i32);
    let mut live = TripLive {
        cancelled: if la.cancelled != lb.cancelled { if b_newer { lb.cancelled } else { la.cancelled } } else { la.cancelled },
        arr_delay: vec![0; n],
        dep_delay: vec![0; n],
        skipped: Vec::new(),
        quay: Vec::new(),
        updated_at: la.updated_at.max(lb.updated_at),
        sources: la.sources | lb.sources,
        inaccurate: la.inaccurate || lb.inaccurate,
        congestion: la.congestion || lb.congestion,
        ..Default::default()
    };
    (live.observed_pos, live.observed_kind) = match la.observed_pos.cmp(&lb.observed_pos) {
        std::cmp::Ordering::Less => (lb.observed_pos, lb.observed_kind),
        std::cmp::Ordering::Greater => (la.observed_pos, la.observed_kind),
        std::cmp::Ordering::Equal => (la.observed_pos, la.observed_kind | lb.observed_kind),
    };
    live.first_live = match (la.first_live, lb.first_live) {
        (x, y) if x < 0 => y,
        (x, y) if y < 0 => x,
        (x, y) => x.min(y),
    };
    let mut reported = vec![0u8; n];
    let mut skipped = vec![false; n];
    let mut quay = vec![NONE; n];
    let mut from_b = vec![false; n];
    for p in 0..n {
        if a.reported[p] != 0 {
            last_a = p as i32;
        }
        if b.reported[p] != 0 {
            last_b = p as i32;
        }
        // (where neither reports: the one whose report was carried on to here)
        let carried = last_b > last_a || (last_b == last_a && b_newer);
        let take = |ev: u8| pick(p, ev).unwrap_or(carried);
        let (src_arr, src_dep, src_skip) = (take(REPORTED_ARR), take(REPORTED_DEP), take(REPORTED_SKIP));
        live.arr_delay[p] = if src_arr { lb.arr_delay[p] } else { la.arr_delay[p] };
        live.dep_delay[p] = if src_dep { lb.dep_delay[p] } else { la.dep_delay[p] };
        skipped[p] = if src_skip { lb.skipped.get(p).copied().unwrap_or(false) } else { la.skipped.get(p).copied().unwrap_or(false) };
        from_b[p] = if pick(p, REPORTED_DEP).is_some() { src_dep } else { src_arr };
        let l = if from_b[p] { lb } else { la };
        quay[p] = l.quay.get(p).copied().unwrap_or(NONE);
        reported[p] = a.reported[p] | b.reported[p];
    }
    // no call before the one before it; a measured time is never moved
    let times = tt.trip_times(a.trip);
    let obs = live.observed_pos;
    let first_arr = (obs + 1).max(0) as usize;
    let first_dep = if obs >= 0 && live.observed_kind & OBSERVED_DEP == 0 { obs as usize } else { first_arr };
    let mut prev: Option<i64> = None;
    for p in 0..n.min(times.len() / 2) {
        let (sa, sd) = (times.get(2 * p) as i64, times.get(2 * p + 1) as i64);
        if p >= first_arr {
            if let Some(t) = prev {
                live.arr_delay[p] = (live.arr_delay[p] as i64).max(t - sa) as i32;
            }
        }
        let at = sa + live.arr_delay[p] as i64;
        prev = Some(prev.map_or(at, |t| t.max(at)));
        if p >= first_dep {
            if let Some(t) = prev {
                live.dep_delay[p] = (live.dep_delay[p] as i64).max(t - sd) as i32;
            }
        }
        let at = sd + live.dep_delay[p] as i64;
        prev = Some(prev.map_or(at, |t| t.max(at)));
    }
    if skipped.iter().any(|&s| s) {
        live.skipped = skipped;
    }
    if quay.iter().any(|&q| q != NONE) {
        live.quay = quay;
    }
    let mut platform_changes: Vec<(u16, String, String)> = Vec::new();
    for (p, &b_side) in from_b.iter().enumerate() {
        let m = if b_side { b } else { a };
        platform_changes.extend(m.platform_changes.iter().filter(|c| c.0 as usize == p).cloned());
    }
    SharedMatched {
        trip: a.trip,
        date: a.date,
        live: Arc::new(live),
        platform_changes,
        reported,
        own_timestamp: if b_newer { b.own_timestamp } else { a.own_timestamp },
    }
}

/// What one live source reported, for [`LiveSnapshotBuilder::add_source`].
pub struct SourceReports<'a> {
    /// The timetable feed it reports on.
    pub feed: FeedIdx,
    /// It is the feed's primary source (SIRI-ET: measured times, platform changes, extra journeys): its reports
    /// replace, the others' are merged over them.
    pub primary: bool,
    /// Per trip and date one ([`combine_per_trip`]).
    pub trips: &'a [SharedMatched],
    pub extras: &'a [ExtraTrip],
}

/// Collects [`MatchedTrip`]s into a [`LiveSnapshot`].
#[derive(Default)]
pub struct LiveSnapshotBuilder {
    snap: LiveSnapshot,
    /// Journeys that hit a trip which already had live data.
    pub duplicates: usize,
    /// Trips whose live data came from a source of another feed than the trip's.
    foreign: std::collections::HashSet<Key, BuildHasherDefault<KeyHasher>>,
}

impl LiveSnapshotBuilder {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn with_capacity(n: usize) -> Self {
        let mut b = Self::default();
        b.snap.trips.reserve(n);
        b
    }

    /// Add a trip, replacing earlier data for the same trip and date.
    pub fn push(&mut self, m: MatchedTrip) {
        let key = (m.date, m.trip);
        if m.platform_changes.is_empty() {
            self.snap.changes.remove(&key);
        } else {
            self.snap.changes.insert(key, m.platform_changes);
        }
        if self.snap.trips.insert(key, Arc::new(m.live)).is_some() {
            self.duplicates += 1;
        }
    }

    /// Add a shared matched trip without cloning its `TripLive` vectors (only increments `Arc`).
    pub fn push_shared(&mut self, m: &SharedMatched) {
        let key = (m.date, m.trip);
        if m.platform_changes.is_empty() {
            self.snap.changes.remove(&key);
        } else {
            self.snap.changes.insert(key, m.platform_changes.clone());
        }
        if self.snap.trips.insert(key, m.live.clone()).is_some() {
            self.duplicates += 1;
        }
    }

    /// Add a trip unless it already has live data. Returns whether it was added.
    pub fn push_shared_if_absent(&mut self, m: &SharedMatched) -> bool {
        let key = (m.date, m.trip);
        if self.snap.trips.contains_key(&key) {
            self.duplicates += 1;
            return false;
        }
        if !m.platform_changes.is_empty() {
            self.snap.changes.insert(key, m.platform_changes.clone());
        }
        self.snap.trips.insert(key, m.live.clone());
        true
    }

    /// Add what a live source reported. A trip's own feed's sources come first: their reports replace (the primary
    /// source's) or are merged over what is there ([`Self::merge_shared_forecasts`]), and both replace what another
    /// feed's source said of the trip. Another feed's source (it reports the trip through an id the join kept for
    /// it, [`kante_core::TripAlias`]) only fills a trip no source has reported yet: the trip's own feed knows its
    /// calls, platforms and cancellations first-hand. The order the sources are added in does not change this; the
    /// primary sources are added before the others of their feed.
    pub fn add_source(&mut self, tt: &Timetable, src: &SourceReports) {
        for m in src.trips {
            let key = (m.date, m.trip);
            if tt.trip_feed(m.trip) != src.feed {
                if self.push_shared_if_absent(m) {
                    self.foreign.insert(key);
                }
                continue;
            }
            if self.foreign.remove(&key) {
                self.snap.trips.remove(&key);
                self.snap.changes.remove(&key);
            }
            if src.primary {
                self.push_shared(m);
            } else {
                self.merge_shared_forecasts(tt, m);
            }
        }
        for e in src.extras {
            self.push_extra(e.clone());
        }
    }

    /// Like [`Self::merge_forecasts`] on a [`SharedMatched`], avoiding cloning `TripLive` when added.
    pub fn merge_shared_forecasts(&mut self, tt: &Timetable, m: &SharedMatched) -> Merge {
        let key = (m.date, m.trip);
        let Some(old_arc) = self.snap.trips.get_mut(&key) else {
            if !m.platform_changes.is_empty() {
                self.snap.changes.insert(key, m.platform_changes.clone());
            }
            self.snap.trips.insert(key, m.live.clone());
            return Merge::Added;
        };
        self.duplicates += 1;
        let new = m.live.as_ref();
        let n = old_arc.arr_delay.len();
        if !m.own_timestamp || new.updated_at <= old_arc.updated_at || new.arr_delay.len() != n || m.reported.len() != n {
            return Merge::Kept;
        }
        if new.cancelled != old_arc.cancelled {
            let old = Arc::make_mut(old_arc);
            old.cancelled = new.cancelled;
            old.updated_at = new.updated_at;
            old.sources |= new.sources;
            return Merge::Merged;
        }
        if old_arc.cancelled || m.reported.iter().all(|&r| r == 0) {
            return Merge::Kept;
        }
        let old = Arc::make_mut(old_arc);
        old.updated_at = new.updated_at;
        old.sources |= new.sources;
        let obs = old.observed_pos;
        let first_arr = (obs + 1).max(0) as usize;
        let first_dep = if obs >= 0 && old.observed_kind & OBSERVED_DEP == 0 { obs as usize } else { first_arr };
        let times = tt.trip_times(m.trip);
        let mut prev: Option<i64> = None;
        let mut changed = false;
        for p in 0..n {
            let (sa, sd) = (times.get(2 * p) as i64, times.get(2 * p + 1) as i64);
            let r = m.reported[p];
            if p >= first_arr {
                let want = if r & REPORTED_ARR != 0 { new.arr_delay[p] } else { old.arr_delay[p] } as i64;
                let a = prev.map_or(want, |t| want.max(t - sa)) as i32;
                changed |= a != old.arr_delay[p];
                old.arr_delay[p] = a;
            }
            prev = Some(prev.map_or(sa + old.arr_delay[p] as i64, |t| t.max(sa + old.arr_delay[p] as i64)));
            if p >= first_dep {
                let want = if r & REPORTED_DEP != 0 { new.dep_delay[p] } else { old.dep_delay[p] } as i64;
                let d = prev.map_or(want, |t| want.max(t - sd)) as i32;
                changed |= d != old.dep_delay[p];
                old.dep_delay[p] = d;
            }
            prev = Some(prev.map_or(sd + old.dep_delay[p] as i64, |t| t.max(sd + old.dep_delay[p] as i64)));
            if p >= first_arr && r & REPORTED_SKIP != 0 {
                if old.skipped.is_empty() {
                    old.skipped = vec![false; n];
                }
                changed |= !old.skipped[p];
                old.skipped[p] = true;
            }
            if r & (REPORTED_ARR | REPORTED_DEP) != 0 && (old.first_live < 0 || (p as i16) < old.first_live) {
                old.first_live = p as i16;
            }
        }
        if changed {
            Merge::Merged
        } else {
            Merge::Kept
        }
    }

    /// Add a trip from a secondary source (GTFS-RT), event by event:
    ///
    /// - a trip without live data yet is added as it is;
    /// - otherwise, when this report updated the trip later than the one
    ///   already there (by the trip's own timestamp, not the feed's), it adds
    ///   only what it actually reports for stops the vehicle has not reached:
    ///   an arrival, a departure, a skipped stop, or the cancellation of the
    ///   whole trip. Measured times and platform changes already there stay,
    ///   and nothing is taken from the delays the matcher carried over.
    pub fn merge_forecasts(&mut self, tt: &Timetable, m: MatchedTrip) -> Merge {
        self.merge_shared_forecasts(tt, &SharedMatched::from(m))
    }

    /// Add a journey that is not in the timetable, replacing an earlier report of it.
    pub fn push_extra(&mut self, e: ExtraTrip) {
        match self.snap.extra_ids.get(&e.id) {
            Some(&i) => self.snap.extras[i] = e,
            None => {
                self.snap.extra_ids.insert(e.id.clone(), self.snap.extras.len());
                self.snap.extras.push(e);
            }
        }
    }

    /// Record a feed that contributed.
    pub fn feed(&mut self, meta: FeedMeta) {
        self.snap.feeds.push(meta);
    }

    pub fn len(&self) -> usize {
        self.snap.trips.len()
    }
    pub fn is_empty(&self) -> bool {
        self.snap.trips.is_empty()
    }

    /// The snapshot, with delay bounds per date only: the router looks back
    /// by the date's largest delay on every pattern. See [`Self::build_indexed`].
    pub fn build(self) -> LiveSnapshot {
        self.finish(None)
    }

    /// The snapshot, with delay bounds per date, pattern and stop of `tt`, so
    /// that the router looks back far only where late trips run.
    pub fn build_indexed(self, tt: &Timetable) -> LiveSnapshot {
        self.finish(Some(tt))
    }

    /// A vehicle that goes on as another trip (the traveller stays seated) takes its lateness with it, whichever
    /// feeds the two trips are of and whichever sources reported them (all are in this snapshot): the trip it
    /// continues as cannot leave before it has arrived. One without live data of its own gets the lateness the
    /// vehicle arrives with, less the time it was to stand there (as the matcher carries a delay on: never early on
    /// a guess); one with live data that would leave earlier is moved to that arrival (by the timetable's arrival
    /// where the trip before has no live data). One measured to have left its first stop already, or that does not
    /// serve it today, is left as it is: the router does not stay seated into it either. Without this the router rode a
    /// tram 30 s late on as the next line "on time", leaving before it had arrived. Along chains too.
    fn carry_on(&mut self, tt: &Timetable) {
        // Every trip that goes on as another, with live data of its own or going on as one that has
        let mut work: Vec<Key> = self.snap.trips.keys().copied().filter(|&(_, t)| !tt.continuations_from(t).is_empty()).collect();
        let mut dates: HashMap<TripIdx, Vec<Date>> = HashMap::new();
        for &(d, t) in self.snap.trips.keys() {
            dates.entry(t).or_default().push(d);
        }
        for c in &tt.continuations {
            for &db in dates.get(&c.to).map(Vec::as_slice).unwrap_or(&[]) {
                for dd in [0, 1, -1] {
                    if !self.snap.trips.contains_key(&(db - dd, c.from)) {
                        work.push((db - dd, c.from));
                    }
                }
            }
        }
        // (each step only ever moves times later, so this ends; the budget is a safeguard)
        let mut budget = 16 * (work.len() + 1024);
        while let Some((date, a)) = work.pop() {
            if budget == 0 {
                break;
            }
            budget -= 1;
            let ta = tt.trip_times(a);
            let n = ta.len() / 2;
            if n == 0 {
                continue;
            }
            let (delay, sources, updated_at, inaccurate) = match self.snap.trips.get(&(date, a)) {
                Some(la) if la.cancelled || la.arr_delay.len() != n || la.is_skipped(n - 1) => continue,
                Some(la) => (la.arr_delay[n - 1], la.sources, la.updated_at, la.inaccurate),
                None if tt.trip_active(a, date) => (0, 0, 0, false),
                None => continue,
            };
            let sched_arr = ta.get(2 * (n - 1)) as i64;
            let arrives = sched_arr + delay as i64;
            let start_a = time::service_day_start_unix(date);
            for c in tt.continuations_from(a) {
                if c.service != NONE && !tt.service_active(c.service, date) {
                    continue;
                }
                let b = c.to;
                let tb = tt.trip_times(b);
                if tb.len() < 4 {
                    continue;
                }
                let dep0 = tb.get(1) as i64;
                // as the router finds it: on the same service day, else the one after or before (around midnight);
                // the seconds between the two days' starts (23 or 25 hours where the clocks change)
                let Some((db, shift)) = [0, 1, -1]
                    .into_iter()
                    .map(|dd| (date + dd, time::service_day_start_unix(date + dd) - start_a))
                    .find(|&(db, shift)| tt.trip_active(b, db) && (0..=3 * 3600).contains(&(dep0 + shift - sched_arr)))
                else {
                    continue;
                };
                let key = (db, b);
                let floor = arrives - shift; // in the seconds of b's service day
                let changed = match self.snap.trips.get_mut(&key) {
                    Some(lb) if lb.cancelled || lb.is_skipped(0) => false,
                    // measured to have left its first stop: it went (with another vehicle, or the feeds contradict
                    // each other), and is left as it is; the router does not stay seated into it
                    Some(lb) if lb.observed_pos > 0 || (lb.observed_pos == 0 && lb.observed_kind & OBSERVED_DEP != 0) => false,
                    Some(lb_arc) => {
                        let m = lb_arc.arr_delay.len().min(tb.len() / 2);
                        let needs_move = (0..m).any(|p| {
                            let a_hit = !(p == 0 && lb_arc.observed_pos == 0) && (tb.get(2 * p) as i64 + lb_arc.arr_delay[p] as i64) < floor;
                            let d_hit = (tb.get(2 * p + 1) as i64 + lb_arc.dep_delay[p] as i64) < floor;
                            a_hit || d_hit
                        });
                        if !needs_move {
                            false
                        } else {
                            let lb = Arc::make_mut(lb_arc);
                            let mut first_moved = None;
                            for p in 0..m {
                                for (k, d) in [(0, &mut lb.arr_delay[p]), (1, &mut lb.dep_delay[p])] {
                                    // (a measured arrival at the first stop stays)
                                    if p == 0 && k == 0 && lb.observed_pos == 0 {
                                        continue;
                                    }
                                    let at = tb.get(2 * p + k) as i64 + *d as i64;
                                    if at < floor {
                                        *d = (floor - tb.get(2 * p + k) as i64) as i32;
                                        first_moved.get_or_insert(p as i16);
                                    }
                                }
                            }
                            if let Some(p) = first_moved {
                                if lb.first_live < 0 || p < lb.first_live {
                                    lb.first_live = p;
                                }
                            }
                            first_moved.is_some()
                        }
                    }
                    None => {
                        let lag = (floor - dep0).max(0) as i32;
                        if lag > 0 {
                            let m = tb.len() / 2;
                            let carried = TripLive {
                                arr_delay: vec![lag; m],
                                dep_delay: vec![lag; m],
                                observed_pos: -1,
                                first_live: 0,
                                updated_at,
                                sources,
                                inaccurate,
                                ..Default::default()
                            };
                            self.snap.trips.insert(key, Arc::new(carried));
                        }
                        lag > 0
                    }
                };
                if changed && !tt.continuations_from(b).is_empty() {
                    work.push(key);
                }
            }
        }
    }

    fn finish(mut self, tt: Option<&Timetable>) -> LiveSnapshot {
        if let Some(tt) = tt {
            self.carry_on(tt);
        }
        // Only delays a traveller can still meet: trips that run, at stops they serve.
        let (mut max, mut common) = (0, 0);
        let mut late = Vec::new();
        for (&(date, trip), l) in &self.snap.trips {
            if l.cancelled {
                continue;
            }
            let mut worst = 0;
            for (p, &d) in l.dep_delay.iter().enumerate() {
                if d > worst && !l.skipped.get(p).copied().unwrap_or(false) {
                    worst = d;
                }
            }
            max = max.max(worst);
            if worst >= LATE_THRESHOLD {
                late.push((date, trip, worst));
            } else {
                common = common.max(worst);
            }
        }
        late.sort_unstable_by_key(|&(d, t, w)| (-w, d, t));
        self.snap.max_delay = max;
        self.snap.common_max_delay = common;
        self.snap.late = late;
        self.snap.bounds = DelayIndex::build(tt, self.snap.trips.iter().map(|(&(d, t), l)| (d, t, l.as_ref())));
        self.snap
    }
}

/// What [`LiveSnapshotBuilder::merge_forecasts`] did with a trip.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Merge {
    /// The trip had no live data yet.
    Added,
    /// Newer forecasts replaced older ones.
    Merged,
    /// The data already there stays (older report, or nothing new).
    Kept,
}

/// What happened to the journeys of one feed document.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MatchCounts {
    pub journeys: usize,
    pub by_trip_id: usize,
    pub by_journey_id: usize,
    pub by_fallback: usize,
    pub unmatched: usize,
    /// Unmatched journeys kept as [`ExtraTrip`]s.
    pub extras: usize,
}

impl MatchCounts {
    pub fn matched(&self) -> usize {
        self.by_trip_id + self.by_journey_id + self.by_fallback
    }
}

/// The timetable feed live source `source` reports on, where it is loaded.
pub fn feed_of_source(tt: &Timetable, source: &LiveSource) -> anyhow::Result<FeedIdx> {
    tt.feed_by_id(source.feed).ok_or_else(|| anyhow::anyhow!("live source {}: its feed {} is not in this timetable", source.id, source.feed))
}

/// Match the journeys of one SIRI-ET document (gzip or plain) of live source `source` on timetable feed `feed`:
/// the trips (combined per trip and date), the extra journeys, the document's meta and what was matched how.
pub fn match_siri_et<R: std::io::BufRead>(tt: &Timetable, matcher: &Matcher, feed: FeedIdx, source: u8, r: R) -> anyhow::Result<(FeedMeta, Vec<SharedMatched>, Vec<ExtraTrip>, MatchCounts)> {
    let (mut trips, mut extras, mut counts) = (Vec::new(), Vec::new(), MatchCounts::default());
    let meta = crate::siri::parse_siri_et_auto(r, |j| match_one(tt, matcher, feed, source, &j, true, &mut trips, &mut extras, &mut counts))?;
    Ok((meta, combine_per_trip(tt, trips), extras, counts))
}

/// [`match_siri_et`] for a GTFS-RT document (without the incremental cache: [`IncrementalGtfsCache::ingest`] matches
/// the same way).
pub fn match_gtfs_rt(tt: &Timetable, matcher: &Matcher, feed: FeedIdx, source: u8, bytes: &[u8]) -> anyhow::Result<(FeedMeta, Vec<SharedMatched>, MatchCounts)> {
    let (mut trips, mut counts) = (Vec::new(), MatchCounts::default());
    let meta = crate::gtfsrt::parse_gtfs_rt(bytes, |j| match_one(tt, matcher, feed, source, &j, false, &mut trips, &mut Vec::new(), &mut counts))?;
    Ok((meta, combine_per_trip(tt, trips), counts))
}

#[allow(clippy::too_many_arguments)]
fn match_one(tt: &Timetable, matcher: &Matcher, feed: FeedIdx, source: u8, j: &RtJourney, extras_too: bool, trips: &mut Vec<SharedMatched>, extras: &mut Vec<ExtraTrip>, counts: &mut MatchCounts) {
    counts.journeys += 1;
    let mut found = Vec::with_capacity(2);
    match matcher.match_journey(tt, feed, j, &mut found) {
        Ok(()) => {
            match found[0].method {
                MatchMethod::TripId => counts.by_trip_id += 1,
                MatchMethod::JourneyId => counts.by_journey_id += 1,
                MatchMethod::Fallback => counts.by_fallback += 1,
            }
            for mut m in found {
                m.live.sources = source;
                trips.push(SharedMatched::from(m));
            }
        }
        Err(_) => {
            counts.unmatched += 1;
            // (only SIRI-ET names lines and destinations of added journeys)
            if extras_too && j.extra {
                if let Some(mut e) = matcher.extra_trip(tt, feed, j) {
                    e.sources = source;
                    counts.extras += 1;
                    extras.push(e);
                }
            }
        }
    }
}

impl LiveSnapshotBuilder {
    /// Parse a SIRI-ET document of live source `source` (gzip or plain) and add what it reports
    /// ([`Self::add_source`], as the feed's primary source).
    pub fn add_siri_et<R: std::io::BufRead>(&mut self, tt: &Timetable, matcher: &Matcher, source: &LiveSource, r: R) -> anyhow::Result<MatchCounts> {
        let feed = feed_of_source(tt, source)?;
        let (meta, trips, extras, counts) = match_siri_et(tt, matcher, feed, kante_core::region::live_bit(source.id), r)?;
        self.add_source(tt, &SourceReports { feed, primary: true, trips: &trips, extras: &extras });
        self.feed(meta);
        Ok(counts)
    }

    /// Decode a GTFS-RT document of live source `source` and add what it reports ([`Self::add_source`]: merged over
    /// the primary source's, see [`LiveSnapshotBuilder::merge_forecasts`]).
    pub fn add_gtfs_rt(&mut self, tt: &Timetable, matcher: &Matcher, source: &LiveSource, bytes: &[u8]) -> anyhow::Result<MatchCounts> {
        let feed = feed_of_source(tt, source)?;
        let (meta, trips, counts) = match_gtfs_rt(tt, matcher, feed, kante_core::region::live_bit(source.id), bytes)?;
        self.add_source(tt, &SourceReports { feed, primary: false, trips: &trips, extras: &[] });
        self.feed(meta);
        Ok(counts)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::matcher::testkit::*;
    use kante_core::region::CH;
    use kante_core::{PatternIdx, StopIdx, NONE, SOURCE_GTFS_RT, SOURCE_SIRI_ET};

    const SIRI: &str = r#"<Siri><ServiceDelivery><ResponseTimestamp>2026-11-20T21:55:05Z</ResponseTimestamp>
<EstimatedTimetableDelivery><EstimatedJourneyVersionFrame>
<EstimatedVehicleJourney><RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime>
 <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:sjyid:100001:733-001</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
 <PublishedLineName>IC 1</PublishedLineName><Monitored>true</Monitored>
 <RecordedCalls><RecordedCall><StopPointRef>ch:1:sloid:1008</StopPointRef>
  <AimedDepartureTime>2026-11-20T20:42:00Z</AimedDepartureTime><ActualDepartureTime>2026-11-20T20:47:00Z</ActualDepartureTime></RecordedCall></RecordedCalls>
 <EstimatedCalls><EstimatedCall><StopPointRef>ch:1:sloid:7000</StopPointRef>
  <AimedArrivalTime>2026-11-20T22:26:00Z</AimedArrivalTime><ExpectedArrivalTime>2026-11-20T22:30:00Z</ExpectedArrivalTime>
  <AimedDepartureTime>2026-11-20T22:32:00Z</AimedDepartureTime><ExpectedDepartureTime>2026-11-20T22:34:00Z</ExpectedDepartureTime>
  <DeparturePlatformName>5</DeparturePlatformName></EstimatedCall></EstimatedCalls>
</EstimatedVehicleJourney>
<EstimatedVehicleJourney>
 <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:ServiceJourney:801:1</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
 <PublishedLineName>101</PublishedLineName><Cancellation>true</Cancellation>
 <EstimatedCalls>
  <EstimatedCall><StopPointRef>ch:1:sloid:76646:0:1</StopPointRef><AimedDepartureTime>2026-11-20T21:30:00Z</AimedDepartureTime><ExpectedDepartureTime>2026-11-20T23:30:00Z</ExpectedDepartureTime></EstimatedCall>
  <EstimatedCall><StopPointRef>ch:1:sloid:90002</StopPointRef><AimedArrivalTime>2026-11-20T21:34:00Z</AimedArrivalTime><AimedDepartureTime>2026-11-20T21:34:00Z</AimedDepartureTime></EstimatedCall>
  <EstimatedCall><StopPointRef>8590003</StopPointRef><AimedArrivalTime>2026-11-20T21:45:00Z</AimedArrivalTime></EstimatedCall>
 </EstimatedCalls>
</EstimatedVehicleJourney>
<EstimatedVehicleJourney><ExtraJourney>true</ExtraJourney>
 <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:sjyid:100001:extra</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
</EstimatedVehicleJourney>
</EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>"#;

    #[test]
    fn snapshot_from_both_feeds() {
        use crate::gtfsrt::enc::*;
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let fri = day("2026-11-20");
        let mut b = LiveSnapshotBuilder::new();

        let c = b.add_siri_et(&tt, &m, &CH.live[0], SIRI.as_bytes()).unwrap();
        assert_eq!(c, MatchCounts { journeys: 3, by_trip_id: 0, by_journey_id: 1, by_fallback: 1, unmatched: 1, extras: 0 });

        // GTFS-RT knows the IC too (with the planned stop id, i.e. no platform
        // change) and one more bus.
        let mut feed = header(1_795_211_721, "test");
        feed.extend(entity("e1", &[s(1, "ic733.fri"), s(3, "20261120"), i(4, 0)], &[stu(3, "ch:1:sloid:7000:4:7", Some(0), Some(0), 0)]));
        feed.extend(entity("e2", &[s(1, "bus101.3"), s(3, "20261120"), i(4, 0)], &[stu(1, "ch:1:sloid:76646:0:1", None, Some(240), 0)]));
        let c = b.add_gtfs_rt(&tt, &m, &CH.live[1], &feed).unwrap();
        assert_eq!((c.journeys, c.by_trip_id, c.unmatched), (2, 2, 0));
        assert_eq!((b.len(), b.duplicates), (3, 1));

        let snap = b.build();
        assert_eq!(snap.len(), 3);
        assert_eq!(snap.feeds.len(), 2);
        assert_eq!(snap.timestamp(), 1_795_211_721);

        // The IC keeps SIRI's data: 5 min late out of Genève, track 5 in Bern.
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(ic.dep_delay, vec![300, 300, 120, 120]);
        assert_eq!(ic.arr_delay, vec![0, 300, 240, 120]);
        assert_eq!(ic.quay, vec![NONE, NONE, ids.bern5, NONE]);
        assert_eq!(ic.observed_pos, 0);
        assert_eq!(snap.platform_changes(fri, ids.ic), &[(2, "7".to_string(), "5".to_string())]);
        assert!(snap.platform_changes(fri, ids.bus).is_empty());

        // Same trip on another day, or another trip: nothing.
        assert!(snap.trip(fri + 1, ids.ic).is_none());
        assert!(snap.trip(fri, ids.ic_sat).is_none());
        assert!(snap.trip(fri, ids.night).is_none());

        // The cancelled bus (2 h "late") does not count towards max_delay.
        let bus = snap.trip(fri, ids.bus).unwrap();
        assert!(bus.cancelled && bus.dep_delay[0] == 7200);
        assert_eq!(snap.trip(fri, ids.bus + 2).unwrap().dep_delay, vec![240, 240, 240]);
        assert_eq!(snap.max_delay(), 300);
        assert!(snap.late_trips().is_empty());
        assert_eq!(snap.common_max_delay(), 300);

        let view: &dyn LiveView = &snap;
        assert_eq!(view.trip(fri, ids.ic).unwrap().dep_delay_at(0), 300);
    }

    #[test]
    fn extra_journeys_are_kept() {
        let doc = r#"<Siri><ServiceDelivery><ResponseTimestamp>2026-11-20T21:55:05Z</ResponseTimestamp>
<EstimatedTimetableDelivery><EstimatedJourneyVersionFrame>
<EstimatedVehicleJourney><RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime><ExtraJourney>true</ExtraJourney>
 <VehicleMode>bus</VehicleMode><PublishedLineName>EV</PublishedLineName>
 <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:sjyid:100001:ev-1</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
 <RecordedCalls><RecordedCall><StopPointRef>ch:1:sloid:1008</StopPointRef>
  <AimedDepartureTime>2026-11-20T21:40:00Z</AimedDepartureTime><ActualDepartureTime>2026-11-20T21:42:00Z</ActualDepartureTime></RecordedCall></RecordedCalls>
 <EstimatedCalls>
  <EstimatedCall><StopPointRef>ch:1:sloid:99999999</StopPointRef><AimedArrivalTime>2026-11-20T22:00:00Z</AimedArrivalTime></EstimatedCall>
  <EstimatedCall><StopPointRef>ch:1:sloid:7000</StopPointRef><AimedArrivalTime>2026-11-20T22:20:00Z</AimedArrivalTime><ExpectedArrivalTime>2026-11-20T22:23:00Z</ExpectedArrivalTime></EstimatedCall>
 </EstimatedCalls>
</EstimatedVehicleJourney>
</EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>"#;
        let (tt, _) = bern();
        let m = Matcher::new(&tt);
        let mut b = LiveSnapshotBuilder::new();
        let c = b.add_siri_et(&tt, &m, &CH.live[0], doc.as_bytes()).unwrap();
        assert_eq!((c.unmatched, c.extras), (1, 1));
        let snap = b.build();
        let e = snap.extra("extra:ch:1:sjyid:100001:ev-1").expect("kept");
        assert_eq!(snap.extras().len(), 1);
        assert_eq!((e.line.as_str(), e.mode), ("EV", Some(kante_core::Mode::Bus)));
        assert_eq!(e.calls.len(), 2, "the call at an unknown stop is left out");
        assert_eq!((e.observed_pos, e.observed_kind), (0, OBSERVED_DEP));
        assert_eq!(e.calls[1].arr, Some(1_795_213_380), "expected, not aimed");
        assert_eq!(e.headsign, tt.station_name(e.calls[1].station));
    }

    #[test]
    fn gtfs_rt_merges_newer_forecasts_stop_by_stop() {
        use crate::gtfsrt::enc::*;
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let fri = day("2026-11-20");
        let ic_report = |ts: i64| {
            let mut feed = header(1_795_211_721, "test");
            // A delay-only update from Bern on: 7 min late in, 6 min late out.
            feed.extend(entity("e1", &[s(1, "ic733.fri"), s(3, "20261120"), i(4, 0)], &[stu(3, "ch:1:sloid:7000:4:7", Some(420), Some(360), 0), i(4, ts)]));
            feed
        };

        // Updated after SIRI-ET (21:54:00): its forecasts win from Bern on.
        let mut b = LiveSnapshotBuilder::new();
        b.add_siri_et(&tt, &m, &CH.live[0], SIRI.as_bytes()).unwrap();
        b.add_gtfs_rt(&tt, &m, &CH.live[1], &ic_report(1_795_211_700)).unwrap();
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(&ic.dep_delay[..3], &[300, 300, 360], "measured departure kept, Lausanne keeps SIRI's forecast");
        assert_eq!(&ic.arr_delay[..3], &[0, 300, 420]);
        // The last stop: SIRI's forecast, but not before the later departure from Bern.
        let times = tt.trip_times(ids.ic);
        assert!(times.get(6) as i64 + ic.arr_delay[3] as i64 >= times.get(5) as i64 + 360);
        assert_eq!((ic.observed_pos, ic.observed_kind), (0, OBSERVED_DEP));
        assert_eq!(ic.quay, vec![NONE, NONE, ids.bern5, NONE], "SIRI's platform change stays");
        assert_eq!(snap.platform_changes(fri, ids.ic), &[(2, "7".to_string(), "5".to_string())]);
        assert_eq!(ic.sources, SOURCE_SIRI_ET | SOURCE_GTFS_RT);
        assert_eq!(ic.updated_at, 1_795_211_700);

        // Updated before SIRI-ET: nothing changes.
        let mut b = LiveSnapshotBuilder::new();
        b.add_siri_et(&tt, &m, &CH.live[0], SIRI.as_bytes()).unwrap();
        b.add_gtfs_rt(&tt, &m, &CH.live[1], &ic_report(1_795_211_600)).unwrap();
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(ic.dep_delay, vec![300, 300, 120, 120]);
        assert_eq!(ic.sources, SOURCE_SIRI_ET);
    }

    #[test]
    fn merged_forecast_never_goes_back_in_time() {
        let (tt, ids) = bern();
        let fri = day("2026-11-20");
        let n = tt.pattern_stops(tt.trips[ids.ic as usize].pattern).len();
        let mk = |arr: Vec<i32>, dep: Vec<i32>, at: i64| MatchedTrip {
            date: fri,
            trip: ids.ic,
            live: TripLive { arr_delay: arr, dep_delay: dep, observed_pos: -1, updated_at: at, ..Default::default() },
            platform_changes: vec![],
            method: MatchMethod::TripId,
            calls: n as u16,
            aligned: n as u16,
            on_schedule: n as u16,
            implausible: 0,
            own_timestamp: true,
            first_reported: 0,
            reported: vec![REPORTED_ARR | REPORTED_DEP; n],
        };
        let mut b = LiveSnapshotBuilder::new();
        let mut first = mk(vec![0, 600, 600, 600], vec![600, 600, 600, 600], 100);
        first.live.observed_pos = 1;
        first.live.observed_kind = kante_core::OBSERVED_ARR;
        b.push(first);
        // A newer report that would have the train leave Lausanne before it arrived there.
        assert_eq!(b.merge_forecasts(&tt, mk(vec![0, 0, 0, 0], vec![0, -60_000, 0, 0], 200)), Merge::Merged);
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        let times = tt.trip_times(ids.ic);
        assert_eq!(ic.arr_delay[1], 600, "measured arrival stays");
        let left = times.get(3) as i64 + ic.dep_delay[1] as i64;
        assert!(left >= times.get(2) as i64 + 600, "departure from Lausanne not before the measured arrival");
        for p in 1..n {
            assert!(times.get(2 * p) as i64 + ic.arr_delay[p] as i64 >= times.get(2 * p - 1) as i64 + ic.dep_delay[p - 1] as i64);
        }
    }

    #[test]
    fn merge_takes_only_reported_events_and_newer_cancellations() {
        let (tt, ids) = bern();
        let fri = day("2026-11-20");
        let n = tt.pattern_stops(tt.trips[ids.ic as usize].pattern).len();
        let mk = |arr: Vec<i32>, dep: Vec<i32>, reported: Vec<u8>, at: i64, cancelled: bool| MatchedTrip {
            date: fri,
            trip: ids.ic,
            live: TripLive { arr_delay: arr, dep_delay: dep, observed_pos: -1, first_live: 0, updated_at: at, cancelled, ..Default::default() },
            platform_changes: vec![],
            method: MatchMethod::TripId,
            calls: n as u16,
            aligned: n as u16,
            on_schedule: n as u16,
            implausible: 0,
            own_timestamp: true,
            first_reported: 0,
            reported,
        };
        // Nothing measured yet; SIRI forecasts 2 min everywhere.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(vec![120; n], vec![120; n], vec![3; n], 100, false));
        // A newer departure-only report from the first stop on (also: no overflow at the first stop).
        let mut dep_only = vec![0u8; n];
        dep_only[0] = REPORTED_DEP;
        dep_only[1] = REPORTED_DEP;
        assert_eq!(b.merge_forecasts(&tt, mk(vec![0; n], vec![300, 300, 0, 0], dep_only, 200, false)), Merge::Merged);
        let ic = b.snap.trips.get(&(fri, ids.ic)).unwrap().clone();
        assert_eq!(ic.dep_delay[0], 300);
        assert_eq!(ic.arr_delay[1], 120, "the report has no arrival there: SIRI's forecast stays");
        let times = tt.trip_times(ids.ic);
        for p in 1..n {
            assert!(times.get(2 * p) as i64 + ic.arr_delay[p] as i64 >= times.get(2 * p - 1) as i64 + ic.dep_delay[p - 1] as i64, "no time travel at {p}");
        }
        assert_eq!(ic.dep_delay[2], 120, "an event the report does not carry keeps SIRI's forecast");
        // A newer cancellation applies; an older one does not.
        assert_eq!(b.merge_forecasts(&tt, mk(vec![0; n], vec![0; n], vec![0; n], 150, true)), Merge::Kept);
        assert!(!b.snap.trips.get(&(fri, ids.ic)).unwrap().cancelled);
        assert_eq!(b.merge_forecasts(&tt, mk(vec![0; n], vec![0; n], vec![0; n], 300, true)), Merge::Merged);
        let ic = b.snap.trips.get(&(fri, ids.ic)).unwrap();
        assert!(ic.cancelled && ic.dep_delay[0] == 300);
    }

    #[test]
    fn push_replaces_and_empty_snapshot() {
        let (tt, ids) = bern();
        let fri = day("2026-11-20");
        let n = tt.pattern_stops(tt.trips[ids.bus as usize].pattern).len();
        let mk = |delay: i32, changes: Vec<(u16, String, String)>| MatchedTrip {
            date: fri,
            trip: ids.bus,
            live: TripLive { arr_delay: vec![delay; n], dep_delay: vec![delay; n], observed_pos: -1, ..Default::default() },
            platform_changes: changes,
            method: MatchMethod::JourneyId,
            calls: 3,
            aligned: 3,
            on_schedule: 3,
            implausible: 0,
            own_timestamp: true,
            first_reported: 0,
            reported: vec![REPORTED_ARR | REPORTED_DEP; n],
        };
        let mut b = LiveSnapshotBuilder::with_capacity(4);
        b.push(mk(60, vec![(0, "A".into(), "C".into())]));
        assert!(!b.push_shared_if_absent(&mk(600, vec![]).into()));
        b.push(mk(-30, vec![]));
        b.push(MatchedTrip { trip: ids.ic, ..mk(9000, vec![]) });
        b.push(MatchedTrip { trip: ids.night, ..mk(1200, vec![]) });
        b.push(MatchedTrip { trip: ids.bus + 1, ..mk(240, vec![]) });
        let snap = b.build();
        assert_eq!(snap.max_delay(), 9000);
        assert_eq!(snap.late_trips(), &[(fri, ids.ic, 9000), (fri, ids.night, 1200)]);
        assert_eq!(snap.common_max_delay(), 240);
        assert_eq!(snap.trip(fri, ids.bus).unwrap().dep_delay_at(1), -30);
        assert!(snap.platform_changes(fri, ids.bus).is_empty(), "a newer report without change clears the old one");

        let empty = LiveSnapshotBuilder::new().build();
        assert!(empty.is_empty() && empty.max_delay() == 0 && empty.timestamp() == 0);
        assert!(empty.trip(fri, 0).is_none());
    }

    #[test]
    fn delay_bounds_per_pattern_and_stop() {
        let (tt, ids) = bern();
        let fri = day("2026-11-20");
        let mk = |trip: TripIdx, delay: i32, cancelled: bool| {
            let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
            MatchedTrip {
                date: fri,
                trip,
                live: TripLive { arr_delay: vec![delay; n], dep_delay: vec![delay; n], cancelled, observed_pos: -1, ..Default::default() },
                platform_changes: Vec::new(),
                method: MatchMethod::JourneyId,
                calls: 3,
                aligned: 3,
                on_schedule: 3,
                implausible: 0,
                own_timestamp: true,
                first_reported: 0,
                reported: vec![REPORTED_ARR | REPORTED_DEP; n],
            }
        };
        let fill = || {
            let mut b = LiveSnapshotBuilder::new();
            b.push(mk(ids.ic, 9000, false));
            b.push(mk(ids.bus, -30, false));
            b.push(mk(ids.night, 1200, true));
            b
        };
        let snap = fill().build_indexed(&tt);
        let b = snap.delay_bounds(fri);
        assert!(b.any() && b.max == 9000);
        let delays = [(ids.ic, 9000), (ids.bus, 0), (ids.night, 1200)];
        for p in 0..tt.patterns.len() as PatternIdx {
            let want = delays.iter().filter(|d| tt.trips[d.0 as usize].pattern == p).map(|d| d.1).max();
            assert_eq!(b.pattern(p), want, "pattern {p}");
        }
        for s in 0..tt.stops.len() as StopIdx {
            let want = delays.iter().filter(|d| tt.pattern_stops(tt.trips[d.0 as usize].pattern).contains(&s)).map(|d| d.1).max();
            assert_eq!(b.stop(s), want, "stop {s}");
        }
        assert!(!snap.delay_bounds(fri + 1).any(), "nothing live the next day");
        // Without the timetable: the date's maximum everywhere.
        let snap = fill().build();
        assert_eq!(snap.delay_bounds(fri).pattern(0), Some(9000));
        assert_eq!(snap.delay_bounds(fri).stop(0), Some(9000));
        assert!(!snap.delay_bounds(fri - 1).any());
    }

    #[test]
    fn a_vehicle_going_on_as_another_trip_takes_its_lateness_along() {
        let (mut tt, ids) = bern();
        let fri = day("2026-11-20");
        // Bus 101 at 22:30 (arriving 22:45) goes on as the one at 23:00; and that one as the one at 23:30.
        tt.continuations = vec![
            kante_core::Continuation { from: ids.bus, to: ids.bus + 1, service: NONE },
            kante_core::Continuation { from: ids.bus + 1, to: ids.bus + 2, service: NONE },
        ].into();
        let mk = |trip: TripIdx, arr: Vec<i32>, dep: Vec<i32>| MatchedTrip {
            date: fri,
            trip,
            live: TripLive { arr_delay: arr, dep_delay: dep, observed_pos: -1, first_live: 0, sources: SOURCE_SIRI_ET, ..Default::default() },
            platform_changes: Vec::new(),
            method: MatchMethod::JourneyId,
            calls: 3,
            aligned: 3,
            on_schedule: 3,
            implausible: 0,
            own_timestamp: true,
            first_reported: 0,
            reported: vec![REPORTED_ARR | REPORTED_DEP; 3],
        };
        // 20 minutes late: arrives 23:05, so the 23:00 run, without data of its own, leaves at 23:05 at the
        // earliest and is 5 minutes late all the way; the 23:30 run has its 15 minutes and is on time.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![1200; 3], vec![1200; 3]));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).expect("the run it goes on as");
        assert_eq!((next.dep_delay.clone(), next.arr_delay.clone(), next.first_live, next.observed_pos), (vec![300; 3], vec![300; 3], 0, -1));
        assert!(snap.trip(fri, ids.bus + 2).is_none());
        // With data of its own that would leave earlier: moved to the arrival, the rest as reported.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![1200; 3], vec![1200; 3]));
        b.push(mk(ids.bus + 1, vec![60; 3], vec![60, 60, 60]));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).unwrap();
        assert_eq!(next.dep_delay, vec![300, 60, 60]);
        assert_eq!(next.arr_delay, vec![300, 60, 60]);
        // On time: nothing is added.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![0; 3], vec![0; 3]));
        assert!(b.build_indexed(&tt).trip(fri, ids.bus + 1).is_none());
        // 50 minutes late: along the chain (arrives 23:35 → the 23:00 run is 35 min late, arrives 23:50 → the
        // 23:30 run is 20 min late).
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![3000; 3], vec![3000; 3]));
        let snap = b.build_indexed(&tt);
        assert_eq!(snap.trip(fri, ids.bus + 1).unwrap().dep_delay, vec![2100; 3]);
        assert_eq!(snap.trip(fri, ids.bus + 2).unwrap().dep_delay, vec![1200; 3]);
    }

    #[test]
    fn carrying_lateness_on_keeps_to_what_the_router_rides() {
        let (mut tt, ids) = bern();
        let fri = day("2026-11-20");
        tt.continuations = vec![
            kante_core::Continuation { from: ids.bus, to: ids.bus + 1, service: NONE },
            kante_core::Continuation { from: ids.bus + 1, to: ids.bus + 2, service: NONE },
        ].into();
        let mk = |trip: TripIdx, delay: i32, skipped: Vec<bool>, observed_pos: i16| MatchedTrip {
            date: fri,
            trip,
            live: TripLive { arr_delay: vec![delay; 3], dep_delay: vec![delay; 3], skipped, observed_pos, first_live: 0, ..Default::default() },
            platform_changes: Vec::new(),
            method: MatchMethod::JourneyId,
            calls: 3,
            aligned: 3,
            on_schedule: 3,
            implausible: 0,
            own_timestamp: true,
            first_reported: 0,
            reported: vec![REPORTED_ARR | REPORTED_DEP; 3],
        };
        // The trip before has no live data; the one it goes on as reports leaving 20 minutes early, before the
        // vehicle is due: not before the timetable's arrival.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus + 1, -1200, vec![], -1));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).unwrap();
        assert_eq!(next.dep_delay[0], -15 * 60, "not before 22:45, when the bus at 22:30 arrives");
        // A continuation that skips its first stop today is not ridden on: left as it is.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, vec![], -1));
        b.push(mk(ids.bus + 1, 60, vec![true, false, false], -1));
        assert_eq!(b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().dep_delay, vec![60; 3]);
        // Measured to have left its first stop: it went, and is left as it is (the router does not stay seated into it).
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, vec![], -1));
        let mut gone = mk(ids.bus + 1, 60, vec![], 0);
        gone.live.observed_kind = OBSERVED_DEP;
        b.push(gone);
        assert_eq!(b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().dep_delay, vec![60; 3]);
        // Arrived at its first stop, not yet left: the departure moves to the vehicle's arrival.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, vec![], -1));
        let mut there = mk(ids.bus + 1, 60, vec![], 0);
        there.live.observed_kind = kante_core::OBSERVED_ARR;
        there.live.first_live = 1;
        b.push(there);
        let next = b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().clone();
        assert_eq!((next.arr_delay[0], next.dep_delay[0], next.dep_delay[1], next.first_live), (60, 300, 60, 0));
    }

    #[test]
    fn a_long_chain_is_carried_to_its_end() {
        // Six runs of one bus, each 30 minutes after the one before (15 minutes to stand at the end): two hours late
        // at the start, still late at the end.
        let mut b = crate::matcher::testkit::Tb::new();
        let every = b.service(&["2026-11-20"]);
        let st = b.station("A", 8590010);
        let st2 = b.station("B", 8590011);
        let a = b.stop(st, "ch:1:sloid:90010", "", "", kante_core::Precision::Station);
        let z = b.stop(st2, "ch:1:sloid:90011", "", "", kante_core::Precision::Station);
        let line = b.line("7", kante_core::Mode::Bus);
        let names: Vec<String> = (0..6).map(|k| format!("r{k}")).collect();
        let times: Vec<[String; 2]> = (0..6).map(|k| [format!("{}:{:02}", 10 + k / 2, (k % 2) * 30), format!("{}:{:02}", 10 + k / 2, (k % 2) * 30 + 15)]).collect();
        let tts: Vec<[&str; 2]> = times.iter().map(|t| [t[0].as_str(), t[1].as_str()]).collect();
        let trips: Vec<(&str, &str, kante_core::ServiceIdx, &[&str])> = (0..6).map(|k| (names[k].as_str(), names[k].as_str(), every, &tts[k][..])).collect();
        let first = b.pattern(line, &[a, z], &trips);
        let mut tt = b.finish();
        tt.continuations = (0..5).map(|k| kante_core::Continuation { from: first + k, to: first + k + 1, service: NONE }).collect();
        let fri = day("2026-11-20");
        let mut sb = LiveSnapshotBuilder::new();
        sb.push(MatchedTrip {
            date: fri,
            trip: first,
            live: TripLive { arr_delay: vec![7200; 2], dep_delay: vec![7200; 2], observed_pos: -1, first_live: 0, ..Default::default() },
            platform_changes: Vec::new(),
            method: MatchMethod::JourneyId,
            calls: 2,
            aligned: 2,
            on_schedule: 2,
            implausible: 0,
            own_timestamp: true,
            first_reported: 0,
            reported: vec![REPORTED_ARR | REPORTED_DEP; 2],
        });
        let snap = sb.build_indexed(&tt);
        // each run eats 15 minutes of it: 105, 90, 75, 60, 45 minutes late
        for k in 1..6u32 {
            assert_eq!(snap.trip(fri, first + k).unwrap().dep_delay[0], 7200 - 900 * k as i32, "run {k}");
        }
    }

    /// Switzerland's trip from Basel to Karlsruhe, Germany's from Freiburg to Karlsruhe; DELFI's id 3599999999 is the
    /// Swiss trip's German stretch (the join kept the Swiss trip for it).
    fn basel_karlsruhe() -> (Timetable, TripIdx, TripIdx) {
        use kante_core::{Feed, TripAlias};
        let mut b = crate::matcher::testkit::Tb::new();
        let every = b.service(&["2026-12-14"]);
        let st_bs = b.station("Basel SBB", 8500010);
        let st_fr = b.station("Freiburg Hbf", 0);
        let st_ka = b.station("Karlsruhe Hbf", 0);
        let s_bs = b.stop(st_bs, "ch:1:sloid:10:0:1", "1", "", kante_core::Precision::Edge);
        let s_fr = b.stop(st_fr, "de:08311:1001:0:2", "2", "", kante_core::Precision::Edge);
        let s_ka = b.stop(st_ka, "de:08212:2001:0:3", "3", "", kante_core::Precision::Edge);
        let line_ic = b.line("ICE 70", kante_core::Mode::Rail);
        let line_re = b.line("RE 7", kante_core::Mode::Rail);
        let t_ch = b.pattern(line_ic, &[s_bs, s_fr, s_ka], &[("ch-ice-70", "", every, &["10:00", "10:40", "11:45"])]);
        let t_de = b.pattern(line_re, &[s_fr, s_ka], &[("delfi:3515666694", "", every, &["12:00", "13:15"])]);
        let mut tt = b.finish();
        tt.feeds = vec![
            Feed { id: "ch".into(), name: "CH".into(), countries: vec!["ch".into(), "li".into()], ..Default::default() },
            Feed { id: "delfi".into(), name: "DELFI".into(), countries: vec!["de".into()], ..Default::default() },
        ];
        tt.trips.to_mut()[t_de as usize].feed = 1;
        let mut keys = kante_core::flat::Strs::new();
        keys.push("ch:1:sloid:10");
        keys.push("de:08311:1001");
        keys.push("de:08212:2001");
        tt.station_keys = keys;
        let alias_str = tt.strings.len() as u32;
        tt.strings.push("3599999999");
        tt.trip_aliases = vec![TripAlias { id: alias_str, trip: t_ch, service: NONE, from: 1, to: 2, feed: 1, days: 0, pad: [0; 2] }].into();
        (tt, t_ch, t_de)
    }

    /// A DELFI TripUpdate: trip id, calls `(stop, departure delay)`, cancelled.
    fn delfi_update(id: &str, calls: &[(&str, i64)], cancelled: bool) -> Vec<u8> {
        use crate::gtfsrt::enc;
        let mut td = vec![enc::s(1, id), enc::s(3, "20261214")];
        if cancelled {
            td.push(enc::i(4, 3));
        }
        let stus: Vec<Vec<u8>> = calls.iter().map(|&(stop, delay)| enc::msg(2, &[enc::s(4, stop), enc::msg(3, &[enc::i(1, delay)])])).collect();
        let mut tu = vec![enc::msg(1, &td)];
        tu.extend(stus);
        enc::msg(2, &[enc::s(1, id), enc::msg(3, &tu)])
    }

    fn delfi_doc(ts: i64, entities: &[Vec<u8>]) -> Vec<u8> {
        let mut hdr = Vec::new();
        crate::gtfsrt::enc::int(&mut hdr, 3, ts);
        [vec![crate::gtfsrt::enc::msg(1, &[hdr])], entities.to_vec()].concat().concat()
    }

    #[test]
    fn dhid_stops_alias_stretches_and_incremental_cache() {
        let (tt, t_ch, t_de) = basel_karlsruhe();
        let matcher = Matcher::new(&tt);
        let st_of = |r: &str| matcher.station_of_ref(&tt, 1, r);
        let freiburg = tt.stops[matcher.stops_of_ref(&tt, 1, "de:08311:1001:0:2")[0] as usize].station;
        // DHID station key resolution (both 5-part quay DHID with unknown quay suffix and 3-part station DHID)
        assert_eq!(st_of("de:08311:1001:9:9"), Some(freiburg));
        assert!(st_of("de:08212:2001").is_some());
        // Foreign DHID with trailing digit must never mis-resolve to a Swiss DiDok
        assert_eq!(st_of("de:99999:9999:0:8500010"), None);

        let feed = |ts: i64, alias_delay: i64| {
            delfi_doc(ts, &[delfi_update("3515666694", &[("de:08311:1001:0:2", 180)], false), delfi_update("3599999999", &[("de:08311:1001:9:9", alias_delay)], false)])
        };
        let delfi = kante_core::region::live_bit("delfi-rt");
        let mut cache = IncrementalGtfsCache::default();
        let (_, m1, st1) = cache.ingest(&feed(1_797_250_000, 300), &tt, &matcher, 1, delfi, false).unwrap();
        assert_eq!((st1.entities, st1.reused, st1.decoded, st1.matched), (2, 0, 2, 2));
        assert!(m1.iter().all(|m| m.live.sources == delfi), "the reporting source travels with the overlay");

        // Second poll: the German trip's update unchanged (shared), the alias's updated to +420 s
        let (_, m2, st2) = cache.ingest(&feed(1_797_250_000, 420), &tt, &matcher, 1, delfi, false).unwrap();
        assert_eq!((st2.entities, st2.reused, st2.decoded, st2.matched), (2, 1, 1, 2));
        let de1 = m1.iter().find(|m| m.trip == t_de).unwrap();
        let de2 = m2.iter().find(|m| m.trip == t_de).unwrap();
        assert!(Arc::ptr_eq(&de1.live, &de2.live), "unchanged TripUpdate must share Arc<TripLive> without cloning");
        let ch = m2.iter().find(|m| m.trip == t_ch).unwrap();
        assert_eq!(&ch.live.dep_delay[..], &[0, 420, 420]);
    }

    /// An update without a time of its own is as current as the document it is in, also when it did not change.
    #[test]
    fn an_unchanged_update_is_as_new_as_its_document() {
        let (tt, _, t_de) = basel_karlsruhe();
        let matcher = Matcher::new(&tt);
        let doc = |ts| delfi_doc(ts, &[delfi_update("3515666694", &[("de:08311:1001:0:2", 180)], false)]);
        let mut cache = IncrementalGtfsCache::default();
        let (_, m1, _) = cache.ingest(&doc(1_797_250_000), &tt, &matcher, 1, 4, false).unwrap();
        let (_, m2, s2) = cache.ingest(&doc(1_797_250_600), &tt, &matcher, 1, 4, false).unwrap();
        assert_eq!(s2.reused, 1);
        let (a, b) = (m1.iter().find(|m| m.trip == t_de).unwrap(), m2.iter().find(|m| m.trip == t_de).unwrap());
        assert_eq!((a.live.updated_at, b.live.updated_at), (1_797_250_000, 1_797_250_600));
    }

    /// Several updates of one source on one trip (here two ids the join made one Swiss trip of, each for its
    /// stretch): each stretch keeps what its update says; none replaces the other.
    #[test]
    fn two_stretches_of_one_trip_in_one_document() {
        use kante_core::TripAlias;
        let (mut tt, t_ch, _) = basel_karlsruhe();
        // DELFI's 3588888888 is the Swiss trip's first hop, Basel to Freiburg
        let id = tt.strings.len() as u32;
        tt.strings.push("3588888888");
        let mut aliases = tt.trip_aliases.to_vec();
        aliases.push(TripAlias { id, trip: t_ch, service: NONE, from: 0, to: 1, feed: 1, days: 0, pad: [0; 2] });
        tt.trip_aliases = aliases.into();
        let matcher = Matcher::new(&tt);
        let doc = delfi_doc(
            1_797_250_000,
            &[delfi_update("3588888888", &[("ch:1:sloid:10:0:1", 120)], false), delfi_update("3599999999", &[("de:08311:1001:9:9", 600)], false)],
        );
        let (_, m, _) = IncrementalGtfsCache::default().ingest(&doc, &tt, &matcher, 1, 4, false).unwrap();
        let on: Vec<_> = m.iter().filter(|m| m.trip == t_ch).collect();
        assert_eq!(on.len(), 1, "one report per trip and date");
        assert_eq!(&on[0].live.dep_delay[..], &[120, 600, 600], "Basel from the first, Freiburg on from the second");
        // the other order: the same
        let doc = delfi_doc(
            1_797_250_000,
            &[delfi_update("3599999999", &[("de:08311:1001:9:9", 600)], false), delfi_update("3588888888", &[("ch:1:sloid:10:0:1", 120)], false)],
        );
        let (_, m, _) = IncrementalGtfsCache::default().ingest(&doc, &tt, &matcher, 1, 4, false).unwrap();
        assert_eq!(&m.iter().find(|m| m.trip == t_ch).unwrap().live.dep_delay[..], &[120, 600, 600]);
    }

    /// A trip's own feed's report comes first: Germany's cancellation of its own trip is not hidden by what a Swiss
    /// source said of it, in whatever order the sources come; another feed's report fills a trip nobody else
    /// reports. And a vehicle's lateness is carried on over all of it: once, into whichever feed's trip it goes on
    /// as, and not over a trip its own feed reports.
    #[test]
    fn a_trips_own_feed_first_and_lateness_carried_once_over_all() {
        let (mut tt, t_ch, t_de) = basel_karlsruhe();
        let d = day("2026-12-14");
        let n_ch = 3;
        let report = |trip: TripIdx, delay: i32, cancelled: bool, source: u8| -> SharedMatched {
            let n = if trip == t_ch { n_ch } else { 2 };
            SharedMatched::from(MatchedTrip {
                date: d,
                trip,
                live: TripLive { arr_delay: vec![delay; n], dep_delay: vec![delay; n], cancelled, observed_pos: -1, first_live: 0, sources: source, updated_at: 1, ..Default::default() },
                platform_changes: Vec::new(),
                method: MatchMethod::TripId,
                calls: n as u16,
                aligned: n as u16,
                on_schedule: n as u16,
                implausible: 0,
                own_timestamp: true,
                first_reported: 0,
                reported: vec![REPORTED_ARR | REPORTED_DEP; n],
            })
        };
        // the Swiss source says the German trip runs 60 s late (an id of it it knows), Germany's that it is cancelled
        let ch = [report(t_de, 60, false, SOURCE_SIRI_ET)];
        let de = [report(t_de, 0, true, 4), report(t_ch, 900, false, 4)];
        let ch_src = SourceReports { feed: 0, primary: true, trips: &ch, extras: &[] };
        let de_src = SourceReports { feed: 1, primary: false, trips: &de, extras: &[] };
        for order in [[&ch_src, &de_src], [&de_src, &ch_src]] {
            let mut b = LiveSnapshotBuilder::new();
            for s in order {
                b.add_source(&tt, s);
            }
            let snap = b.build_indexed(&tt);
            let de_trip = snap.trip(d, t_de).unwrap();
            assert!(de_trip.cancelled && de_trip.sources == 4, "Germany's own report of its trip");
            assert_eq!(snap.trip(d, t_ch).unwrap().dep_delay[0], 900, "Germany's report fills the Swiss trip nobody else reports");
        }
        // The Swiss trip, due at 11:45, goes on as the German one, due to leave at 12:00: an hour late, the German
        // trip (no data of its own) leaves 45 minutes late; over Germany's own source as well as Switzerland's.
        tt.continuations = vec![kante_core::Continuation { from: t_ch, to: t_de, service: NONE }].into();
        let mut b = LiveSnapshotBuilder::new();
        b.add_source(&tt, &SourceReports { feed: 0, primary: true, trips: &[report(t_ch, 3600, false, SOURCE_SIRI_ET)], extras: &[] });
        b.add_source(&tt, &SourceReports { feed: 1, primary: false, trips: &[], extras: &[] });
        let snap = b.build_indexed(&tt);
        let carried = snap.trip(d, t_de).expect("carried into the German trip");
        assert_eq!((carried.dep_delay[0], carried.sources), (2700, SOURCE_SIRI_ET));
        // Germany reports its own trip as cancelled: nothing is carried into it
        let mut b = LiveSnapshotBuilder::new();
        b.add_source(&tt, &SourceReports { feed: 0, primary: true, trips: &[report(t_ch, 3600, false, SOURCE_SIRI_ET)], extras: &[] });
        b.add_source(&tt, &SourceReports { feed: 1, primary: false, trips: &[report(t_de, 0, true, 4)], extras: &[] });
        let snap = b.build_indexed(&tt);
        assert!(snap.trip(d, t_de).unwrap().cancelled && snap.trip(d, t_de).unwrap().dep_delay[0] == 0);
    }

    /// Real German GTFS-RT benchmark (36.4 MB / 188k entities): measures cold vs steady-state
    /// incremental poll cost on recorded snapshots in `C:\Users\samue\dach-data\c-live\`.
    #[test]
    #[ignore]
    fn bench_german_gtfs_rt_incremental_polls() {
        let p1 = std::env::var("KANTE_DE_RT_1").unwrap_or_else(|_| r"C:\Users\samue\dach-data\c-live\de-gtfsrt-1.pb".into());
        let p2 = std::env::var("KANTE_DE_RT_2").unwrap_or_else(|_| r"C:\Users\samue\dach-data\c-live\de-gtfsrt-3.pb".into());
        let b1 = std::fs::read(&p1).expect("read de-gtfsrt-1.pb");
        let b2 = std::fs::read(&p2).expect("read de-gtfsrt-3.pb");

        // Build a synthetic mini-timetable containing 20,000 real trip_ids and stop_ids sampled
        // from de-gtfsrt-1.pb so we exercise real matching + snapshot building + DelayIndex!
        let mut trip_ids: Vec<(String, Vec<String>, String)> = Vec::new();
        let _ = crate::gtfsrt::parse_gtfs_rt(&b1, |j| {
            if trip_ids.len() < 20_000 && !j.trip_id.is_empty() && !j.calls.is_empty() {
                let stops: Vec<String> = j.calls.iter().map(|c| c.stop_ref.clone()).filter(|s| !s.is_empty()).take(4).collect();
                if !stops.is_empty() {
                    trip_ids.push((j.trip_id, stops, j.operating_day));
                }
            }
        })
        .unwrap();
        let mut tb = crate::matcher::testkit::Tb::new();
        let svc = tb.service(&["2026-12-13", "2026-12-14", "2026-12-15"]);
        let line = tb.line("DE", kante_core::Mode::Bus);
        let mut stop_map: HashMap<String, kante_core::StopIdx> = HashMap::new();
        for (tid, stops, _) in &trip_ids {
            let mut pat_stops = Vec::with_capacity(stops.len().max(2));
            for s in stops {
                let idx = *stop_map.entry(s.clone()).or_insert_with(|| {
                    let st = tb.station(s, 0);
                    tb.stop(st, s, "", "", kante_core::Precision::Station)
                });
                pat_stops.push(idx);
            }
            if pat_stops.len() == 1 {
                let st2 = tb.station("end", 0);
                let s2 = tb.stop(st2, "de:00000:0", "", "", kante_core::Precision::Station);
                pat_stops.push(s2);
            }
            let times: Vec<&str> = (0..pat_stops.len()).map(|i| match i { 0 => "10:00", 1 => "10:10", 2 => "10:20", _ => "10:30" }).collect();
            let scoped = format!("delfi:{tid}");
            tb.pattern(line, &pat_stops, &[(&scoped, "", svc, &times)]);
        }
        let mut tt = tb.finish();
        tt.feeds = vec![
            kante_core::Feed { id: "ch".into(), name: "CH".into(), ..Default::default() },
            kante_core::Feed { id: "delfi".into(), name: "DELFI".into(), ..Default::default() },
        ];
        for t in tt.trips.to_mut().iter_mut() {
            t.feed = 1;
        }
        let matcher = Matcher::new(&tt);
        let mut cache = IncrementalGtfsCache::default();

        // Poll 1 (cold)
        let t0 = std::time::Instant::now();
        let (_, m1, s1) = cache.ingest(&b1, &tt, &matcher, 1, 4, false).unwrap();
        let t_ing1 = t0.elapsed();
        let mut sb1 = LiveSnapshotBuilder::with_capacity(m1.len());
        for m in &m1 {
            sb1.push_shared(m);
        }
        let snap1 = sb1.build_indexed(&tt);
        let t_tot1 = t0.elapsed();

        // Poll 2 (5 min later, 87.6% unchanged)
        let t1 = std::time::Instant::now();
        let (_, m2, s2) = cache.ingest(&b2, &tt, &matcher, 1, 4, false).unwrap();
        let t_ing2 = t1.elapsed();
        let mut sb2 = LiveSnapshotBuilder::with_capacity(m2.len());
        for m in &m2 {
            sb2.push_shared(m);
        }
        let snap2 = sb2.build_indexed(&tt);
        let t_tot2 = t1.elapsed();

        // Poll 3 (same snapshot, 100% unchanged)
        let t2 = std::time::Instant::now();
        let (_, m3, s3) = cache.ingest(&b2, &tt, &matcher, 1, 4, false).unwrap();
        let t_ing3 = t2.elapsed();
        let mut sb3 = LiveSnapshotBuilder::with_capacity(m3.len());
        for m in &m3 {
            sb3.push_shared(m);
        }
        let snap3 = sb3.build_indexed(&tt);
        let t_tot3 = t2.elapsed();

        eprintln!(
            "DE GTFS-RT Poll 1 (cold, {:.1} MB): ingest {:.1} ms, total+snap {:.1} ms | entities={} reused={} decoded={} matched={} snap_len={}",
            b1.len() as f64 / 1e6,
            t_ing1.as_secs_f64() * 1e3,
            t_tot1.as_secs_f64() * 1e3,
            s1.entities, s1.reused, s1.decoded, s1.matched, snap1.len()
        );
        eprintln!(
            "DE GTFS-RT Poll 2 (+281s, {:.1} MB): ingest {:.1} ms, total+snap {:.1} ms | entities={} reused={} decoded={} matched={} snap_len={}",
            b2.len() as f64 / 1e6,
            t_ing2.as_secs_f64() * 1e3,
            t_tot2.as_secs_f64() * 1e3,
            s2.entities, s2.reused, s2.decoded, s2.matched, snap2.len()
        );
        eprintln!(
            "DE GTFS-RT Poll 3 (unchanged): ingest {:.1} ms, total+snap {:.1} ms | entities={} reused={} decoded={} matched={} snap_len={}",
            t_ing3.as_secs_f64() * 1e3,
            t_tot3.as_secs_f64() * 1e3,
            s3.entities, s3.reused, s3.decoded, s3.matched, snap3.len()
        );
        assert!(s1.matched >= 19_000, "expected >=19k matched, got {}", s1.matched);
        assert!(s2.reused > 150_000, "expected >150k reused, got {}", s2.reused);
        assert_eq!(s3.decoded, 0);
    }
}
