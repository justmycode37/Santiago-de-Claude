//! The immutable live overlay the router queries.
//!
//! One snapshot is built per poll from the matched journeys and swapped in as
//! a whole (`Arc<LiveSnapshot>`); queries keep the snapshot they started with.

use crate::matcher::{MatchMethod, MatchedTrip, Matcher, REPORTED_ARR, REPORTED_DEP, REPORTED_SKIP};
use crate::model::{FeedMeta, RtJourney};
use kante_core::time::{self, Date, Secs};
use kante_core::{DelayBounds, DelayIndex, DerivedSlot, ExtraTrip, LiveView, Timetable, TripIdx, TripLive, NONE, OBSERVED_DEP, SOURCE_GTFS_RT, SOURCE_SIRI_ET};
use std::collections::HashMap;
use std::hash::{BuildHasherDefault, Hasher};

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
    trips: Map<TripLive>,
    /// `(position, planned, current)` platform texts per trip, for display.
    changes: Map<Vec<(u16, String, String)>>,
    max_delay: Secs,
    /// Trips running at least [`LATE_THRESHOLD`] late, latest first.
    late: Vec<(Date, TripIdx, Secs)>,
    common_max_delay: Secs,
    /// Delay bounds per date, pattern and stop for the router.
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
        self.trips.iter().map(|(&(d, t), l)| (d, t, l))
    }
    /// Platform texts `(position, planned, current)` of a trip where the live
    /// platform differs from the plan; empty if none. `TripLive::quay_at` has the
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
        self.trips.get(&(date, trip))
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
            f(d, t, l);
        }
        true
    }
    fn derived(&self) -> Option<&DerivedSlot> {
        Some(&self.derived)
    }
}

/// Collects [`MatchedTrip`]s into a [`LiveSnapshot`].
#[derive(Default)]
pub struct LiveSnapshotBuilder {
    snap: LiveSnapshot,
    /// Journeys that hit a trip which already had live data.
    pub duplicates: usize,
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
        if self.snap.trips.insert(key, m.live).is_some() {
            self.duplicates += 1;
        }
    }

    /// Add a trip unless it already has live data. Use this for the secondary
    /// feed (GTFS-RT after SIRI-ET): its unchanged stop ids must not undo a
    /// platform change the richer feed reported. Returns whether it was added.
    pub fn push_if_absent(&mut self, m: MatchedTrip) -> bool {
        let key = (m.date, m.trip);
        if self.snap.trips.contains_key(&key) {
            self.duplicates += 1;
            return false;
        }
        if !m.platform_changes.is_empty() {
            self.snap.changes.insert(key, m.platform_changes);
        }
        self.snap.trips.insert(key, m.live);
        true
    }

    /// Add a trip from the secondary feed (GTFS-RT), event by event:
    ///
    /// - a trip without live data yet is added as it is;
    /// - otherwise, when this report updated the trip later than the one
    ///   already there (by the trip's own timestamp, not the feed's), it adds
    ///   only what it actually reports for stops the vehicle has not reached:
    ///   an arrival, a departure, a skipped stop, or the cancellation of the
    ///   whole trip. Measured times and platform changes already there stay,
    ///   and nothing is taken from the delays the matcher carried over.
    pub fn merge_forecasts(&mut self, tt: &Timetable, m: MatchedTrip) -> Merge {
        let key = (m.date, m.trip);
        let Some(old) = self.snap.trips.get_mut(&key) else {
            if !m.platform_changes.is_empty() {
                self.snap.changes.insert(key, m.platform_changes);
            }
            self.snap.trips.insert(key, m.live);
            return Merge::Added;
        };
        self.duplicates += 1;
        let new = &m.live;
        let n = old.len();
        if !m.own_timestamp || new.updated_at <= old.updated_at || new.len() != n || m.reported.len() != n {
            return Merge::Kept;
        }
        if new.cancelled != old.cancelled {
            // A newer report cancels the trip (or brings it back): the measured history stays.
            old.cancelled = new.cancelled;
            old.updated_at = new.updated_at;
            old.sources |= SOURCE_GTFS_RT;
            return Merge::Merged;
        }
        if old.cancelled || m.reported.iter().all(|&r| r == 0) {
            return Merge::Kept;
        }
        old.updated_at = new.updated_at;
        old.sources |= SOURCE_GTFS_RT;
        // Positions whose arrival / departure is still a forecast.
        let obs = old.observed_pos;
        let first_arr = (obs + 1).max(0) as usize;
        let first_dep = if obs >= 0 && old.observed_kind & OBSERVED_DEP == 0 { obs as usize } else { first_arr };
        let times = tt.trip_times(m.trip);
        // Never earlier than what was measured or forecast before it: no time travel.
        let mut prev: Option<i64> = None;
        let mut changed = false;
        for p in 0..n {
            let (sa, sd) = (times.get(2 * p) as i64, times.get(2 * p + 1) as i64);
            let r = m.reported[p];
            let mut oa = old.arr_delay_at(p);
            if p >= first_arr {
                // The report's arrival where it gives one, else the forecast there was;
                // either way not before what comes before it.
                let want = if r & REPORTED_ARR != 0 { new.arr_delay_at(p) } else { oa } as i64;
                let a = prev.map_or(want, |t| want.max(t - sa)) as i32;
                changed |= a != oa;
                if a != oa {
                    old.set_arr_delay(p, a);
                    oa = a;
                }
            }
            prev = Some(prev.map_or(sa + oa as i64, |t| t.max(sa + oa as i64)));
            let mut od = old.dep_delay_at(p);
            if p >= first_dep {
                let want = if r & REPORTED_DEP != 0 { new.dep_delay_at(p) } else { od } as i64;
                let d = prev.map_or(want, |t| want.max(t - sd)) as i32;
                changed |= d != od;
                if d != od {
                    old.set_dep_delay(p, d);
                    od = d;
                }
            }
            prev = Some(prev.map_or(sd + od as i64, |t| t.max(sd + od as i64)));
            if p >= first_arr && r & REPORTED_SKIP != 0 {
                changed |= !old.is_stop_skipped(p);
                old.set_skipped(p, true);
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

    /// A vehicle that goes on as another trip (the traveller stays seated) takes its lateness with it: the trip it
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
                Some(la) if la.cancelled || la.len() != n || la.is_skipped(n - 1) => continue,
                Some(la) => (la.arr_delay_at(n - 1), la.sources, la.updated_at, la.inaccurate),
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
                    Some(lb) => {
                        let m = lb.len().min(tb.len() / 2);
                        let mut first_moved = None;
                        for p in 0..m {
                            for k in 0..2 {
                                // (a measured arrival at the first stop stays)
                                if p == 0 && k == 0 && lb.observed_pos == 0 {
                                    continue;
                                }
                                let d = if k == 0 { lb.arr_delay_at(p) } else { lb.dep_delay_at(p) };
                                let at = tb.get(2 * p + k) as i64 + d as i64;
                                if at < floor {
                                    let nd = (floor - tb.get(2 * p + k) as i64) as i32;
                                    if k == 0 {
                                        lb.set_arr_delay(p, nd);
                                    } else {
                                        lb.set_dep_delay(p, nd);
                                    }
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
                    None => {
                        let lag = (floor - dep0).max(0) as i32;
                        if lag > 0 {
                            let m = tb.len() / 2;
                            let mut carried = TripLive::uniform(m, lag);
                            carried.first_live = 0;
                            carried.updated_at = updated_at;
                            carried.sources = sources;
                            carried.inaccurate = inaccurate;
                            self.snap.trips.insert(key, carried);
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
            for (p, d) in l.dep_delays().enumerate() {
                if d > worst && !l.is_stop_skipped(p) {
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
        self.snap.bounds = DelayIndex::build(tt, self.snap.trips.iter().map(|(&(d, t), l)| (d, t, l)));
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

impl LiveSnapshotBuilder {
    /// Match one journey and add it. `primary` journeys replace existing data,
    /// others only fill gaps.
    pub fn add_journey(&mut self, tt: &Timetable, matcher: &Matcher, j: &RtJourney, primary: bool, counts: &mut MatchCounts) {
        counts.journeys += 1;
        match matcher.apply(tt, j) {
            Some(mut m) => {
                m.live.sources = if primary { SOURCE_SIRI_ET } else { SOURCE_GTFS_RT };
                match m.method {
                    MatchMethod::TripId => counts.by_trip_id += 1,
                    MatchMethod::JourneyId => counts.by_journey_id += 1,
                    MatchMethod::Fallback => counts.by_fallback += 1,
                }
                if primary {
                    self.push(m);
                } else {
                    self.merge_forecasts(tt, m);
                }
            }
            None => {
                counts.unmatched += 1;
                // Only the primary feed names lines and destinations of added journeys.
                if primary && j.extra {
                    if let Some(e) = matcher.extra_trip(tt, j) {
                        counts.extras += 1;
                        self.push_extra(e);
                    }
                }
            }
        }
    }

    /// Parse a SIRI-ET document (gzip or plain) and add every journey that matches.
    pub fn add_siri_et<R: std::io::BufRead>(&mut self, tt: &Timetable, matcher: &Matcher, r: R) -> anyhow::Result<MatchCounts> {
        let mut counts = MatchCounts::default();
        let meta = crate::siri::parse_siri_et_auto(r, |j| self.add_journey(tt, matcher, &j, true, &mut counts))?;
        self.feed(meta);
        Ok(counts)
    }

    /// Decode a GTFS-RT document and merge every trip that matches (see
    /// [`LiveSnapshotBuilder::merge_forecasts`]).
    pub fn add_gtfs_rt(&mut self, tt: &Timetable, matcher: &Matcher, bytes: &[u8]) -> anyhow::Result<MatchCounts> {
        let mut counts = MatchCounts::default();
        let meta = crate::gtfsrt::parse_gtfs_rt(bytes, |j| self.add_journey(tt, matcher, &j, false, &mut counts))?;
        self.feed(meta);
        Ok(counts)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::matcher::testkit::*;
    use kante_core::{PatternIdx, StopIdx, NONE};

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

        let c = b.add_siri_et(&tt, &m, SIRI.as_bytes()).unwrap();
        assert_eq!(c, MatchCounts { journeys: 3, by_trip_id: 0, by_journey_id: 1, by_fallback: 1, unmatched: 1, extras: 0 });

        // GTFS-RT knows the IC too (with the planned stop id, i.e. no platform
        // change) and one more bus.
        let mut feed = header(1_795_211_721, "test");
        feed.extend(entity("e1", &[s(1, "ic733.fri"), s(3, "20261120"), i(4, 0)], &[stu(3, "ch:1:sloid:7000:4:7", Some(0), Some(0), 0)]));
        feed.extend(entity("e2", &[s(1, "bus101.3"), s(3, "20261120"), i(4, 0)], &[stu(1, "ch:1:sloid:76646:0:1", None, Some(240), 0)]));
        let c = b.add_gtfs_rt(&tt, &m, &feed).unwrap();
        assert_eq!((c.journeys, c.by_trip_id, c.unmatched), (2, 2, 0));
        assert_eq!((b.len(), b.duplicates), (3, 1));

        let snap = b.build();
        assert_eq!(snap.len(), 3);
        assert_eq!(snap.feeds.len(), 2);
        assert_eq!(snap.timestamp(), 1_795_211_721);

        // The IC keeps SIRI's data: 5 min late out of Genève, track 5 in Bern.
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(ic.dep_delays().collect::<Vec<_>>(), vec![300, 300, 120, 120]);
        assert_eq!(ic.arr_delays().collect::<Vec<_>>(), vec![0, 300, 240, 120]);
        assert_eq!(ic.quay_changes(), &[(2, ids.bern5)]);
        assert_eq!(ic.observed_pos, 0);
        assert_eq!(snap.platform_changes(fri, ids.ic), &[(2, "7".to_string(), "5".to_string())]);
        assert!(snap.platform_changes(fri, ids.bus).is_empty());

        // Same trip on another day, or another trip: nothing.
        assert!(snap.trip(fri + 1, ids.ic).is_none());
        assert!(snap.trip(fri, ids.ic_sat).is_none());
        assert!(snap.trip(fri, ids.night).is_none());

        // The cancelled bus (2 h "late") does not count towards max_delay.
        let bus = snap.trip(fri, ids.bus).unwrap();
        assert!(bus.cancelled && bus.dep_delay_at(0) == 7200);
        assert_eq!(snap.trip(fri, ids.bus + 2).unwrap().dep_delays().collect::<Vec<_>>(), vec![240, 240, 240]);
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
        let c = b.add_siri_et(&tt, &m, doc.as_bytes()).unwrap();
        assert_eq!((c.unmatched, c.extras), (1, 1));
        let snap = b.build();
        let e = snap.extra("extra:ch:1:sjyid:100001:ev-1").expect("kept");
        assert_eq!(snap.extras().len(), 1);
        assert_eq!((e.line.as_str(), e.mode), ("EV", Some(kante_core::Mode::Bus)));
        assert_eq!(e.calls.len(), 2, "the call at an unknown stop is left out");
        assert_eq!((e.observed_pos, e.observed_kind), (0, OBSERVED_DEP));
        assert_eq!(e.calls[1].arr, Some(1_795_213_380), "expected, not aimed");
        assert_eq!(e.headsign, tt.stations[e.calls[1].station as usize].name);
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
        b.add_siri_et(&tt, &m, SIRI.as_bytes()).unwrap();
        b.add_gtfs_rt(&tt, &m, &ic_report(1_795_211_700)).unwrap();
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(ic.dep_delays().take(3).collect::<Vec<_>>(), vec![300, 300, 360], "measured departure kept, Lausanne keeps SIRI's forecast");
        assert_eq!(ic.arr_delays().take(3).collect::<Vec<_>>(), vec![0, 300, 420]);
        // The last stop: SIRI's forecast, but not before the later departure from Bern.
        let times = tt.trip_times(ids.ic);
        assert!(times.get(6) as i64 + ic.arr_delay_at(3) as i64 >= times.get(5) as i64 + 360);
        assert_eq!((ic.observed_pos, ic.observed_kind), (0, OBSERVED_DEP));
        assert_eq!(ic.quay_changes(), &[(2, ids.bern5)], "SIRI's platform change stays");
        assert_eq!(snap.platform_changes(fri, ids.ic), &[(2, "7".to_string(), "5".to_string())]);
        assert_eq!(ic.sources, SOURCE_SIRI_ET | SOURCE_GTFS_RT);
        assert_eq!(ic.updated_at, 1_795_211_700);

        // Updated before SIRI-ET: nothing changes.
        let mut b = LiveSnapshotBuilder::new();
        b.add_siri_et(&tt, &m, SIRI.as_bytes()).unwrap();
        b.add_gtfs_rt(&tt, &m, &ic_report(1_795_211_600)).unwrap();
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(ic.dep_delays().collect::<Vec<_>>(), vec![300, 300, 120, 120]);
        assert_eq!(ic.sources, SOURCE_SIRI_ET);
    }

    #[test]
    fn merged_forecast_never_goes_back_in_time() {
        let (tt, ids) = bern();
        let fri = day("2026-11-20");
        let n = tt.pattern_stops(tt.trips[ids.ic as usize].pattern).len();
        let mk = |arr: Vec<i32>, dep: Vec<i32>, at: i64| {
            let mut live = TripLive::from_delays(&arr, &dep);
            live.updated_at = at;
            MatchedTrip {
                date: fri,
                trip: ids.ic,
                live,
                platform_changes: vec![],
                method: MatchMethod::TripId,
                calls: n as u16,
                aligned: n as u16,
                on_schedule: n as u16,
                implausible: 0,
                own_timestamp: true,
                first_reported: 0,
                reported: vec![REPORTED_ARR | REPORTED_DEP; n],
            }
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
        assert_eq!(ic.arr_delay_at(1), 600, "measured arrival stays");
        let left = times.get(3) as i64 + ic.dep_delay_at(1) as i64;
        assert!(left >= times.get(2) as i64 + 600, "departure from Lausanne not before the measured arrival");
        for p in 1..n {
            assert!(times.get(2 * p) as i64 + ic.arr_delay_at(p) as i64 >= times.get(2 * p - 1) as i64 + ic.dep_delay_at(p - 1) as i64);
        }
    }

    #[test]
    fn merge_takes_only_reported_events_and_newer_cancellations() {
        let (tt, ids) = bern();
        let fri = day("2026-11-20");
        let n = tt.pattern_stops(tt.trips[ids.ic as usize].pattern).len();
        let mk = |arr: Vec<i32>, dep: Vec<i32>, reported: Vec<u8>, at: i64, cancelled: bool| {
            let mut live = TripLive::from_delays(&arr, &dep);
            live.first_live = 0;
            live.updated_at = at;
            live.cancelled = cancelled;
            MatchedTrip {
                date: fri,
                trip: ids.ic,
                live,
                platform_changes: vec![],
                method: MatchMethod::TripId,
                calls: n as u16,
                aligned: n as u16,
                on_schedule: n as u16,
                implausible: 0,
                own_timestamp: true,
                first_reported: 0,
                reported,
            }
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
        assert_eq!(ic.dep_delay_at(0), 300);
        assert_eq!(ic.arr_delay_at(1), 120, "the report has no arrival there: SIRI's forecast stays");
        let times = tt.trip_times(ids.ic);
        for p in 1..n {
            assert!(times.get(2 * p) as i64 + ic.arr_delay_at(p) as i64 >= times.get(2 * p - 1) as i64 + ic.dep_delay_at(p - 1) as i64, "no time travel at {p}");
        }
        assert_eq!(ic.dep_delay_at(2), 120, "an event the report does not carry keeps SIRI's forecast");
        // A newer cancellation applies; an older one does not.
        assert_eq!(b.merge_forecasts(&tt, mk(vec![0; n], vec![0; n], vec![0; n], 150, true)), Merge::Kept);
        assert!(!b.snap.trips.get(&(fri, ids.ic)).unwrap().cancelled);
        assert_eq!(b.merge_forecasts(&tt, mk(vec![0; n], vec![0; n], vec![0; n], 300, true)), Merge::Merged);
        let ic = b.snap.trips.get(&(fri, ids.ic)).unwrap();
        assert!(ic.cancelled && ic.dep_delay_at(0) == 300);
    }

    #[test]
    fn push_replaces_and_empty_snapshot() {
        let (tt, ids) = bern();
        let fri = day("2026-11-20");
        let n = tt.pattern_stops(tt.trips[ids.bus as usize].pattern).len();
        let mk = |delay: i32, changes: Vec<(u16, String, String)>| MatchedTrip {
            date: fri,
            trip: ids.bus,
            live: TripLive::uniform(n, delay),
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
        assert!(!b.push_if_absent(mk(600, vec![])));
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
            let mut live = TripLive::uniform(n, delay);
            live.cancelled = cancelled;
            MatchedTrip {
                date: fri,
                trip,
                live,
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
        let mk = |trip: TripIdx, arr: Vec<i32>, dep: Vec<i32>| {
            let mut live = TripLive::from_delays(&arr, &dep);
            live.first_live = 0;
            live.sources = SOURCE_SIRI_ET;
            MatchedTrip {
                date: fri,
                trip,
                live,
                platform_changes: Vec::new(),
                method: MatchMethod::JourneyId,
                calls: 3,
                aligned: 3,
                on_schedule: 3,
                implausible: 0,
                own_timestamp: true,
                first_reported: 0,
                reported: vec![REPORTED_ARR | REPORTED_DEP; 3],
            }
        };
        // 20 minutes late: arrives 23:05, so the 23:00 run, without data of its own, leaves at 23:05 at the
        // earliest and is 5 minutes late all the way; the 23:30 run has its 15 minutes and is on time.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![1200; 3], vec![1200; 3]));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).expect("the run it goes on as");
        assert_eq!((next.dep_delays().collect::<Vec<_>>(), next.arr_delays().collect::<Vec<_>>(), next.first_live, next.observed_pos), (vec![300; 3], vec![300; 3], 0, -1));
        assert!(snap.trip(fri, ids.bus + 2).is_none());
        // With data of its own that would leave earlier: moved to the arrival, the rest as reported.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![1200; 3], vec![1200; 3]));
        b.push(mk(ids.bus + 1, vec![60; 3], vec![60, 60, 60]));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).unwrap();
        assert_eq!(next.dep_delays().collect::<Vec<_>>(), vec![300, 60, 60]);
        assert_eq!(next.arr_delays().collect::<Vec<_>>(), vec![300, 60, 60]);
        // On time: nothing is added.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![0; 3], vec![0; 3]));
        assert!(b.build_indexed(&tt).trip(fri, ids.bus + 1).is_none());
        // 50 minutes late: along the chain (arrives 23:35 → the 23:00 run is 35 min late, arrives 23:50 → the
        // 23:30 run is 20 min late).
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, vec![3000; 3], vec![3000; 3]));
        let snap = b.build_indexed(&tt);
        assert_eq!(snap.trip(fri, ids.bus + 1).unwrap().dep_delays().collect::<Vec<_>>(), vec![2100; 3]);
        assert_eq!(snap.trip(fri, ids.bus + 2).unwrap().dep_delays().collect::<Vec<_>>(), vec![1200; 3]);
    }

    #[test]
    fn carrying_lateness_on_keeps_to_what_the_router_rides() {
        let (mut tt, ids) = bern();
        let fri = day("2026-11-20");
        tt.continuations = vec![
            kante_core::Continuation { from: ids.bus, to: ids.bus + 1, service: NONE },
            kante_core::Continuation { from: ids.bus + 1, to: ids.bus + 2, service: NONE },
        ].into();
        let mk = |trip: TripIdx, delay: i32, skipped: Vec<bool>, observed_pos: i16| {
            let mut live = TripLive::uniform(3, delay).with_skipped(&skipped);
            live.observed_pos = observed_pos;
            live.first_live = 0;
            MatchedTrip {
                date: fri,
                trip,
                live,
                platform_changes: Vec::new(),
                method: MatchMethod::JourneyId,
                calls: 3,
                aligned: 3,
                on_schedule: 3,
                implausible: 0,
                own_timestamp: true,
                first_reported: 0,
                reported: vec![REPORTED_ARR | REPORTED_DEP; 3],
            }
        };
        // The trip before has no live data; the one it goes on as reports leaving 20 minutes early, before the
        // vehicle is due: not before the timetable's arrival.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus + 1, -1200, vec![], -1));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).unwrap();
        assert_eq!(next.dep_delay_at(0), -15 * 60, "not before 22:45, when the bus at 22:30 arrives");
        // A continuation that skips its first stop today is not ridden on: left as it is.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, vec![], -1));
        b.push(mk(ids.bus + 1, 60, vec![true, false, false], -1));
        assert_eq!(b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().dep_delays().collect::<Vec<_>>(), vec![60; 3]);
        // Measured to have left its first stop: it went, and is left as it is (the router does not stay seated into it).
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, vec![], -1));
        let mut gone = mk(ids.bus + 1, 60, vec![], 0);
        gone.live.observed_kind = OBSERVED_DEP;
        b.push(gone);
        assert_eq!(b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().dep_delays().collect::<Vec<_>>(), vec![60; 3]);
        // Arrived at its first stop, not yet left: the departure moves to the vehicle's arrival.
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, vec![], -1));
        let mut there = mk(ids.bus + 1, 60, vec![], 0);
        there.live.observed_kind = kante_core::OBSERVED_ARR;
        there.live.first_live = 1;
        b.push(there);
        let next = b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().clone();
        assert_eq!((next.arr_delay_at(0), next.dep_delay_at(0), next.dep_delay_at(1), next.first_live), (60, 300, 60, 0));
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
        let mut live = TripLive::uniform(2, 7200);
        live.first_live = 0;
        sb.push(MatchedTrip {
            date: fri,
            trip: first,
            live,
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
            assert_eq!(snap.trip(fri, first + k).unwrap().dep_delay_at(0), 7200 - 900 * k as i32, "run {k}");
        }
    }
}
