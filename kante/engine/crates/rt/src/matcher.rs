//! Joining live journeys to the static timetable.
//!
//! A feed names a journey by an id and an operating day, and its stops by
//! references that are sometimes a boarding point, sometimes the whole stop.
//! [`Matcher::match_journey`] turns one [`RtJourney`] of a feed into [`MatchedTrip`]s:
//!
//! 1. **Find the trip.**
//!    - GTFS-RT: `trip_id` is the static trip id.
//!    - Journey id (`ch:1:sjyid:…`): several static trips can share one id
//!      (one per calendar variant), so every trip with that id that runs on
//!      the operating day (± 1 day, for feeds that count after-midnight runs
//!      differently) is aligned against the calls and the best fit wins.
//!    - Fallback for operators whose live ids are not in the timetable (29 %
//!      of the national SIRI-ET sample, e.g. `ch:1:ServiceJourney:801:…` from
//!      PostAuto): trips that leave the journey's first stop at its aimed
//!      time are looked up through `stop_patterns`, and one is accepted when
//!      the stop sequence and the aimed times fit.
//! 2. **Align calls to stop positions** by station and scheduled time. Order
//!    numbers are not used: they differ between feeds and the timetable.
//!    Extra calls and calls at unknown stops stay unaligned; positions without
//!    a call inherit the last known delay.
//! 3. **Build the overlay**: delays relative to the *timetable's* scheduled
//!    times (so `scheduled + delay` is exactly the live time), skipped stops,
//!    the last measured position, and the boarding point in use when it
//!    differs from the planned one.

use crate::model::{RtCall, RtJourney};
use kante_core::index::TimetableIndex;
use kante_core::time::{self, Date};
use kante_core::{ExtraCall, ExtraTrip, FeedIdx, Mode, Precision, StationIdx, StopIdx, Timetable, TripIdx, TripLive, NONE};
use std::sync::Arc;

/// How a journey was tied to its trip.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum MatchMethod {
    /// GTFS-RT `trip_id` = static `trip_id`.
    TripId,
    /// Swiss journey id (`original_trip_id`) + operating day.
    JourneyId,
    /// Stop sequence + aimed times (+ line name).
    Fallback,
}

/// Why a journey could not be matched.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Unmatched {
    /// Operating day missing or unreadable, or outside the timetable.
    BadDay,
    /// An extra journey: not in the timetable by definition.
    Extra,
    /// None of its stops is known to the timetable.
    NoStops,
    /// The id is known, but no trip with it runs that day with these stops,
    /// and the fallback found nothing either.
    IdDoesNotFit,
    /// Unknown id and no trip with these stops and times.
    NotFound,
}

#[derive(Clone, Debug)]
pub struct MatchedTrip {
    pub date: Date,
    pub trip: TripIdx,
    pub live: TripLive,
    /// `(position, planned, current)` platform text wherever the live platform
    /// differs from the planned one, whether or not it could be resolved to a
    /// Stop (`live.quay[pos]`). `planned` is empty when the timetable has no
    /// label for the stop.
    pub platform_changes: Vec<(u16, String, String)>,

    // ---- additions beyond the contract ----
    pub method: MatchMethod,
    /// Calls of the journey (including extra calls).
    pub calls: u16,
    /// Of those, calls aligned to a stop position.
    pub aligned: u16,
    /// Of those, calls whose aimed time equals the timetable's (± [`MatchOptions::time_tolerance`]).
    pub on_schedule: u16,
    /// Reported times that were dropped as implausible (see [`MatchOptions::max_delay`]).
    pub implausible: u16,
    /// `live.updated_at` is the journey's own update time, not the feed's.
    pub own_timestamp: bool,
    /// First stop position the feed reported a time for; earlier positions
    /// only carry the timetable. `u16::MAX` if none.
    pub first_reported: u16,
    /// Per stop position, what the feed itself reported: [`REPORTED_ARR`],
    /// [`REPORTED_DEP`], [`REPORTED_SKIP`]. Other values are carried over.
    pub reported: Vec<u8>,
}

pub const REPORTED_ARR: u8 = 1;
pub const REPORTED_DEP: u8 = 2;
pub const REPORTED_SKIP: u8 = 4;

#[derive(Clone, Copy, Debug)]
pub struct MatchOptions {
    /// An aimed time within this many seconds of the timetable time counts as
    /// "the same stop event". The timetable is rounded to minutes, live aimed
    /// times are not.
    pub time_tolerance: i64,
    /// A call may be aligned to a position at the right station whose
    /// scheduled time is at most this far off (operating-day plan vs. annual plan).
    pub max_time_offset: i64,
    /// Share of a journey's calls that must fit for a fallback match.
    pub fallback_min_share: f32,
    /// Delays outside `-max_early ..= max_delay` seconds are treated as "no
    /// data": the national feed contains stale journeys "8 h late" and
    /// forecasts a whole day off.
    pub max_delay: i32,
    pub max_early: i32,
    /// A reported time more than this many seconds before the call's own aimed time (the timetable's where the
    /// feed has none) is not data. Vehicles do run early, but within about five minutes; measured on the national
    /// SIRI-ET feed (2026-11-25), the times earlier than that are a vehicle logged onto a later run than the one
    /// it drives (15 to 60 minutes early) or a frozen clock, and nearly none fall between 10 and 15 minutes.
    /// `max_early` still bounds the delay against the timetable, whose time can differ from the aimed one (the
    /// plan of the day).
    pub max_early_vs_plan: i32,
    /// Take a live stop reference to *another* boarding point of the station
    /// as a change of boarding point even when no platform name says so.
    /// Some operators' live systems consistently name another edge than the
    /// timetable does (measured: about 1 % of bus calls, see the report), and
    /// offline there is no telling which side is right. With `false` only
    /// platform names and references that refine a stop-level plan are used.
    pub trust_stop_refs: bool,
}

impl Default for MatchOptions {
    fn default() -> Self {
        MatchOptions { time_tolerance: 90, max_time_offset: 1800, fallback_min_share: 0.8, max_delay: 3 * 3600, max_early: 1800, max_early_vs_plan: 600, trust_stop_refs: true }
    }
}

/// The number after `ch:1:sloid:` (the service point), if `s` is a SLOID.
fn sloid_number(s: &str) -> Option<u32> {
    let b = s.as_bytes();
    const P: &[u8] = b"ch:1:sloid:";
    if b.len() <= P.len() || !b[..P.len()].eq_ignore_ascii_case(P) {
        return None;
    }
    let digits = &s[P.len()..];
    let end = digits.bytes().position(|c| !c.is_ascii_digit()).unwrap_or(digits.len());
    if end == 0 || end > 9 {
        return None;
    }
    digits[..end].parse().ok()
}

/// A trailing all-digit component: `8507000`, `ch:1:ScheduledStopPoint:8301318`.
fn trailing_number(s: &str) -> Option<u32> {
    let tail = s.rsplit(':').next()?;
    if tail.is_empty() || tail.len() > 9 || !tail.bytes().all(|c| c.is_ascii_digit()) {
        return None;
    }
    tail.parse().ok()
}

/// True for a non-Swiss registry id (`de:...`, `at:...`, `fr:...`), so its trailing
/// platform number (e.g. `de:08111:2590:1:5` -> `5`) is never misread as a Swiss DiDok.
fn is_foreign_registry_id(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() >= 3 && b[2] == b':' && b[0].is_ascii_alphabetic() && b[1].is_ascii_alphabetic() && !b[..2].eq_ignore_ascii_case(b"ch")
}

#[inline]
/// A registry id (`ch:1:sloid:…`, `de:08111:6115:1:9`): two lowercase letters and a colon, as the import tells them
/// (`kante_gtfs`'s `is_registry_id`).
fn is_registry_id(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() > 3 && b[2] == b':' && b[0].is_ascii_lowercase() && b[1].is_ascii_lowercase()
}

/// How one feed's live data names trips and stops: by the ids that feed gives them. The timetable keeps the first
/// feed's as they are and every other's as `<feed id>:<id>` ([`Timetable::feed_scoped_id`]), but for registry ids,
/// which all feeds share. A bare number is a DiDok number only in the feed that has Switzerland's stations.
#[derive(Clone, Copy)]
struct Scope<'a> {
    feed: FeedIdx,
    /// The feed's id where its ids carry it (every feed but the first).
    prefix: Option<&'a str>,
    didok: bool,
}

impl<'a> Scope<'a> {
    /// `None`: no such feed.
    fn of(tt: &'a Timetable, feed: FeedIdx) -> Option<Self> {
        let f = tt.feed(feed);
        if feed > 0 && f.is_none() {
            return None;
        }
        Some(Scope { feed, prefix: f.filter(|_| feed > 0).map(|f| f.id.as_str()), didok: f.is_some_and(|f| f.countries.iter().any(|c| c == "ch")) })
    }

    fn local<'r>(&self, r: &'r str) -> std::borrow::Cow<'r, str> {
        match self.prefix {
            Some(p) => std::borrow::Cow::Owned(Timetable::feed_scoped_id(self.feed, p, r)),
            None => std::borrow::Cow::Borrowed(r),
        }
    }
}

fn eq_label(a: &str, b: &str) -> bool {
    a.trim().eq_ignore_ascii_case(b.trim())
}

/// A platform label reduced to what distinguishes it: lower case, no blanks,
/// no generic word in front ("Kante B" → "b", "6 Süd" → "6süd").
fn norm_label(s: &str) -> String {
    let n: String = s.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_lowercase).collect();
    for word in ["kante", "gleis", "steig", "perron", "quai", "voie", "binario", "platform"] {
        if let Some(rest) = n.strip_prefix(word) {
            if !rest.is_empty() {
                return rest.to_string();
            }
        }
    }
    n
}

/// Do two platform texts name the same place? Equal after [`norm_label`], or
/// one is a double platform ("41/42") that includes the other ("42").
fn same_platform(a: &str, b: &str) -> bool {
    let (a, b) = (norm_label(a), norm_label(b));
    if a == b {
        return true;
    }
    if a.is_empty() || b.is_empty() {
        return false;
    }
    a.split('/').any(|part| part == b) || b.split('/').any(|part| part == a)
}

/// "12A-C" → ("12", "A-C"), "2CD" → ("2", "CD"); "A", "B2", "41/42" stay whole.
fn split_platform(name: &str) -> (&str, &str) {
    let name = name.trim();
    let digits = name.bytes().take_while(u8::is_ascii_digit).count();
    let rest = &name[digits..];
    if digits > 0 && !rest.is_empty() && rest.bytes().all(|c| c.is_ascii_uppercase() || c == b'-') {
        (&name[..digits], rest)
    } else {
        (name, "")
    }
}

fn norm_line(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_lowercase).collect()
}

/// Platform text as printed in the timetable: label plus sectors ("12A-C").
fn planned_text(tt: &Timetable, s: StopIdx) -> String {
    format!("{}{}", tt.stop_label(s), tt.stop_sectors(s))
}

/// A vehicle standing at a stop is reported twice by SIRI-ET: as the last
/// `RecordedCall` (with the measured arrival) and as the first `EstimatedCall`
/// (with the expected departure), both with the same stop and visit number.
/// Returns the calls with such pairs merged, or `None` if there are none.
fn merge_split_calls(calls: &[RtCall]) -> Option<Vec<RtCall>> {
    let split = |a: &RtCall, b: &RtCall| a.recorded && !b.recorded && a.order == b.order && a.stop_ref == b.stop_ref;
    if !calls.windows(2).any(|w| split(&w[0], &w[1])) {
        return None;
    }
    let mut out: Vec<RtCall> = Vec::with_capacity(calls.len());
    for c in calls {
        match out.last_mut() {
            Some(prev) if split(prev, c) => {
                prev.aimed_arr = prev.aimed_arr.or(c.aimed_arr);
                prev.expected_arr = prev.expected_arr.or(c.expected_arr);
                prev.actual_arr = prev.actual_arr.or(c.actual_arr);
                prev.aimed_dep = prev.aimed_dep.or(c.aimed_dep);
                prev.expected_dep = prev.expected_dep.or(c.expected_dep);
                prev.actual_dep = prev.actual_dep.or(c.actual_dep);
                // The estimate is the newer statement about the platform.
                if !c.platform.is_empty() {
                    prev.platform = c.platform.clone();
                }
                if prev.arr_platform.is_empty() {
                    prev.arr_platform = c.arr_platform.clone();
                }
                if !c.quay_ref.is_empty() {
                    prev.quay_ref = c.quay_ref.clone();
                }
                prev.cancelled |= c.cancelled;
                prev.extra_call |= c.extra_call;
            }
            _ => out.push(c.clone()),
        }
    }
    Some(out)
}

#[derive(Clone, Copy)]
struct CallInfo {
    station: StationIdx,
    /// Aimed departure, else aimed arrival; 0 when the feed has no aimed time.
    aimed: i64,
    aimed_is_dep: bool,
    extra: bool,
}

/// A time the feed reports for one arrival or departure of a trip.
#[derive(Clone, Copy, Debug)]
struct Reported {
    /// The live time, unix.
    t: i64,
    /// Measured (`Actual…`), not a forecast.
    measured: bool,
    /// When it was planned: the feed's aimed time, else the timetable's.
    plan: i64,
}

/// A run of times that stand still while the vehicle should be moving: each time from the second on is not data.
/// Seen at VBZ and ASm: a vehicle's recorded calls all carry the one moment its clock or forecast froze (sixteen
/// stops "passed" at 20:48:46, four stations a second apart). A hop between two stops planned to take
/// [`FROZEN_MIN_HOP_S`] or more that the live times cover in less than [`FROZEN_MAX_S`] (or in negative time) is no
/// hop a vehicle makes; the later of the two times goes. (Short city hops are made in a quarter of their planned
/// minute: 200 m in 14 s is measured, and kept.) The stop within a stop (arrival to departure) is not checked: a
/// vehicle that is late may well cut its dwell. Returns how many times were dropped.
fn drop_frozen(rep: &mut [[Option<Reported>; 2]]) -> u16 {
    let mut dropped = 0;
    // The time kept that the clock last moved on to, and its position: hops shorter than a minute each that add up to
    // more stand still all the same
    let mut last: Option<(Reported, usize)> = None;
    for p in 0..rep.len() {
        for k in 0..2 {
            let Some(r) = rep[p][k] else { continue };
            if let Some((l, lp)) = last {
                // a departure is checked against the stop before only where the arrival here is not known
                let hop = lp < p && (k == 0 || rep[p][0].is_none());
                let planned = r.plan - l.plan;
                if hop && planned >= FROZEN_MIN_HOP_S && r.t - l.t < FROZEN_MAX_S {
                    rep[p][k] = None;
                    dropped += 1;
                    continue;
                }
                if r.t - l.t < FROZEN_MAX_S {
                    continue; // kept, but the clock has not moved on (nor back)
                }
            }
            last = Some((r, p));
        }
    }
    dropped
}
/// See [`drop_frozen`].
const FROZEN_MIN_HOP_S: i64 = 60;
/// See [`drop_frozen`].
const FROZEN_MAX_S: i64 = 10;

#[derive(Clone, Copy, Default, PartialEq, PartialOrd)]
struct Score {
    on_schedule: u32,
    aligned: u32,
}

struct Candidate {
    trip: TripIdx,
    date: Date,
    score: Score,
    /// Call index per stop position, `u32::MAX` where none.
    pos_call: Vec<u32>,
}

pub struct Matcher {
    idx: Arc<TimetableIndex>,
    pub options: MatchOptions,
}

impl Matcher {
    pub fn new(tt: &Timetable) -> Self {
        Self::with_options(tt, MatchOptions::default())
    }

    pub fn with_options(tt: &Timetable, options: MatchOptions) -> Self {
        Self::with_index(Arc::new(TimetableIndex::build(tt)), options)
    }

    /// Share a prebuilt (or mmap-backed) [`TimetableIndex`] with zero heap allocation.
    pub fn with_index(idx: Arc<TimetableIndex>, options: MatchOptions) -> Self {
        Matcher { idx, options }
    }

    /// Stops of feed `feed` that its live data names `r` (ASCII case-insensitive): its own stop id, as the import
    /// scoped it, else a registry id (SLOID, DHID, IFOPT) as it is.
    pub fn stops_of_ref(&self, tt: &Timetable, feed: FeedIdx, r: &str) -> Vec<StopIdx> {
        Scope::of(tt, feed).map(|sc| self.scoped_stops(tt, sc, r)).unwrap_or_default()
    }

    fn scoped_stops(&self, tt: &Timetable, sc: Scope, r: &str) -> Vec<StopIdx> {
        let own = sc.local(r);
        let found: Vec<StopIdx> = self.idx.stops_of_ref_ci(tt, &own).collect();
        if found.is_empty() && own != r && is_registry_id(r) {
            return self.idx.stops_of_ref_ci(tt, r).collect();
        }
        found
    }

    /// The station a stop reference of feed `feed`'s live data belongs to: a boarding point's or a stop's
    /// registry id (SLOID, DHID, IFOPT), the feed's own stop or station id, a station registry key (first 3
    /// DHID/IFOPT fields), a station alias id, or, in the feed that has Switzerland's stations, a DiDok number /
    /// `…:ScheduledStopPoint:<didok>`.
    pub fn station_of_ref(&self, tt: &Timetable, feed: FeedIdx, r: &str) -> Option<StationIdx> {
        self.scoped_station(tt, Scope::of(tt, feed)?, r)
    }

    fn scoped_station(&self, tt: &Timetable, sc: Scope, r: &str) -> Option<StationIdx> {
        if r.is_empty() {
            return None;
        }
        if let Some(&s) = self.scoped_stops(tt, sc, r).first() {
            return Some(tt.stops[s as usize].station);
        }
        if let Some(st) = self.idx.find_station_key(tt, r) {
            return Some(st);
        }
        let (key, _) = kante_core::station_key_of(r, 0);
        if !key.is_empty() && key != r {
            if let Some(st) = self.idx.find_station_key(tt, &key) {
                return Some(st);
            }
        }
        if let Some(st) = self.idx.find_station(tt, &sc.local(r)) {
            return Some(st);
        }
        if let Some(n) = sloid_number(r) {
            // The service-point number of a Swiss SLOID is the DiDok number
            // without the country prefix 85.
            return self.idx.station_by_sloid_num(n).or_else(|| self.idx.station_by_didok(8_500_000 + n));
        }
        if !sc.didok || is_foreign_registry_id(r) {
            return None;
        }
        let n = trailing_number(r)?;
        self.idx.station_by_didok(n)
    }

    /// Trips of feed `feed` carrying this Swiss journey id.
    pub fn trips_of_journey<'a>(&'a self, tt: &'a Timetable, feed: FeedIdx, journey_ref: &'a str) -> impl Iterator<Item = TripIdx> + 'a {
        self.idx.find_sjyid_ci(tt, journey_ref).filter(move |&t| tt.trip_feed(t) == feed)
    }

    /// The trip of feed `feed` that the feed's own id `raw` names (not one of another feed: that is reached
    /// through an alias, [`kante_core::TripAlias`]).
    pub fn trip_of_id(&self, tt: &Timetable, feed: FeedIdx, raw: &str) -> Option<TripIdx> {
        let sc = Scope::of(tt, feed)?;
        self.idx.find_trip_ci(tt, &sc.local(raw)).filter(|&t| tt.trip_feed(t) == feed)
    }

    /// Align the calls to the stop positions of `trip` running on `date`.
    ///
    /// Pass 1 takes, in order, every call whose station and aimed time equal a
    /// later stop position (feeds without aimed times: the station alone).
    /// Pass 2 places the remaining calls between their aligned neighbours at a
    /// position of the right station whose time is merely close: the plan of
    /// the day can differ from the annual timetable by a few minutes.
    fn align(&self, tt: &Timetable, trip: TripIdx, date: Date, calls: &[CallInfo]) -> Candidate {
        let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
        self.align_range(tt, trip, date, calls, 0, n)
    }

    /// Align `calls` to stop positions `lo_pos .. hi_pos` of `trip` running on `date`.
    fn align_range(&self, tt: &Timetable, trip: TripIdx, date: Date, calls: &[CallInfo], lo_pos: usize, hi_pos: usize) -> Candidate {
        let pattern = tt.trips[trip as usize].pattern;
        let stops = tt.pattern_stops(pattern);
        let times = tt.trip_times(trip);
        let base = time::service_day_start_unix(date);
        let n = stops.len();
        let lo_pos = lo_pos.min(n);
        let hi_pos = hi_pos.min(n).max(lo_pos);
        let station = |p: usize| tt.stops[stops[p] as usize].station;
        let diff = |p: usize, c: &CallInfo| (base + times.get(2 * p + c.aimed_is_dep as usize) as i64 - c.aimed).abs();
        let mut call_pos = vec![u32::MAX; calls.len()];
        let mut score = Score::default();

        let mut cursor = lo_pos;
        for (ci, c) in calls.iter().enumerate() {
            // A call flagged "extra" is extra relative to the operating-day
            // plan; diverted runs flag stops the timetable does have. Such a
            // call is taken for a scheduled stop only if its time says so.
            if c.station == NONE || (c.extra && c.aimed == 0) {
                continue;
            }
            let fits = |p: &usize| station(*p) == c.station && (c.aimed == 0 || diff(*p, c) <= self.options.time_tolerance);
            if let Some(p) = (cursor..hi_pos).find(fits) {
                call_pos[ci] = p as u32;
                cursor = p + 1;
                score.aligned += 1;
                score.on_schedule += (c.aimed != 0) as u32;
            }
        }

        if (score.aligned as usize) < calls.len() {
            // Position of the next aligned call after each call.
            let mut next = vec![hi_pos; calls.len()];
            let mut hi = hi_pos;
            for ci in (0..calls.len()).rev() {
                next[ci] = hi;
                if call_pos[ci] != u32::MAX {
                    hi = call_pos[ci] as usize;
                }
            }
            let mut lo = lo_pos;
            for (ci, c) in calls.iter().enumerate() {
                if call_pos[ci] != u32::MAX {
                    lo = call_pos[ci] as usize + 1;
                    continue;
                }
                if c.station == NONE || c.extra || c.aimed == 0 {
                    continue;
                }
                let best = (lo..next[ci]).filter(|&p| station(p) == c.station).map(|p| (diff(p, c), p)).min();
                if let Some((d, p)) = best {
                    if d <= self.options.max_time_offset {
                        call_pos[ci] = p as u32;
                        lo = p + 1;
                        score.aligned += 1;
                    }
                }
            }
        }

        let mut pos_call = vec![u32::MAX; n];
        for (ci, &p) in call_pos.iter().enumerate() {
            if p != u32::MAX {
                pos_call[p as usize] = ci as u32;
            }
        }
        Candidate { trip, date, score, pos_call }
    }

    fn call_infos(&self, tt: &Timetable, sc: Scope, rt_calls: &[RtCall]) -> Vec<CallInfo> {
        rt_calls
            .iter()
            .map(|c| {
                let station = self.scoped_station(tt, sc, &c.stop_ref).unwrap_or(NONE);
                let (aimed, aimed_is_dep) = match (c.aimed_dep, c.aimed_arr) {
                    (Some(t), _) => (t, true),
                    (None, Some(t)) => (t, false),
                    (None, None) => (0, true),
                };
                CallInfo { station, aimed, aimed_is_dep, extra: c.extra_call }
            })
            .collect()
    }

    /// Trips of feed `feed` that call at the station of call `anchor` at its aimed time.
    fn fallback_candidates(&self, tt: &Timetable, feed: FeedIdx, calls: &[CallInfo], anchor: usize, out: &mut Vec<(TripIdx, Date)>) {
        let c = &calls[anchor];
        let (day, _) = time::from_unix(c.aimed);
        let tol = self.options.time_tolerance as i32;
        // The same instant is "00:25 today" and "24:25 yesterday".
        for date in [day, day - 1] {
            if date < tt.start_date || date > tt.end_date() {
                continue;
            }
            let secs = (c.aimed - time::service_day_start_unix(date)) as i32;
            for &stop in tt.station_stops(c.station) {
                for sp in tt.stop_patterns(stop) {
                    let (pat, pos) = (sp.pattern, sp.pos);
                    let p = &tt.patterns[pat as usize];
                    // (a pattern's trips are of one feed)
                    if p.n_trips == 0 || tt.trip_feed(p.trips_off) != feed {
                        continue;
                    }
                    let col = 2 * pos as usize + c.aimed_is_dep as usize;
                    // Trips of a pattern do not overtake: the column is sorted.
                    let at = |k: usize| tt.trip_times(p.trips_off + k as u32).get(col);
                    let (mut lo, mut hi) = (0usize, p.n_trips as usize);
                    while lo < hi {
                        let mid = (lo + hi) / 2;
                        if at(mid) < secs - tol {
                            lo = mid + 1;
                        } else {
                            hi = mid;
                        }
                    }
                    let mut k = lo;
                    while k < p.n_trips as usize && at(k) <= secs + tol {
                        let t = p.trips_off + k as u32;
                        if tt.trip_active(t, date) {
                            out.push((t, date));
                        }
                        k += 1;
                    }
                }
            }
        }
    }

    /// Match one journey that a live source of timetable feed `feed` reports, and append its overlays to `out`.
    ///
    /// Ids and stop references are that feed's own, scoped as the import scoped them
    /// ([`Timetable::feed_scoped_id`]); another feed's trip is reached only through an alias the join wrote
    /// ([`kante_core::TripAlias`]). In this order, the first that finds something:
    ///
    /// 1. the trip id: the feed's trip with that id, and the trips the join kept for it (a stretch of another feed's
    ///    trip, a piece of the cut trip), each on its own service date: an overlay each;
    /// 2. the Swiss journey id: the feed's trip with that id that fits the calls best (± 1 day);
    /// 3. the stops and aimed times: the feed's trip that fits them.
    pub fn match_journey(&self, tt: &Timetable, feed: FeedIdx, j: &RtJourney, out: &mut Vec<MatchedTrip>) -> Result<(), Unmatched> {
        let sc = Scope::of(tt, feed).ok_or(Unmatched::NotFound)?;
        let day = time::parse_date(&j.operating_day).ok_or(Unmatched::BadDay)?;
        if day < tt.start_date - 1 || day > tt.end_date() + 1 {
            return Err(Unmatched::BadDay);
        }
        let merged = merge_split_calls(&j.calls);
        let rt_calls: &[RtCall] = merged.as_deref().unwrap_or(&j.calls);
        let calls = self.call_infos(tt, sc, rt_calls);
        let n_calls = calls.len() as u32;
        let n_known = calls.iter().filter(|c| !c.extra && c.station != NONE).count() as u32;
        let has_times = calls.iter().any(|c| c.aimed != 0);

        // 1. Static trip id (GTFS-RT), and the trips that stand for it.
        if !j.trip_id.is_empty() {
            let before = out.len();
            if let Some(t) = self.trip_of_id(tt, feed, &j.trip_id) {
                if tt.trip_active(t, day) {
                    let cand = self.align(tt, t, day, &calls);
                    if n_calls == 0 || cand.score.aligned > 0 {
                        out.push(self.overlay(tt, sc, j, rt_calls, &cand, MatchMethod::TripId, n_calls));
                    }
                }
            }
            for alias in self.idx.find_trip_aliases(tt, feed, &j.trip_id) {
                if alias.feed != feed {
                    continue;
                }
                // the kept trip's service date: the day the feed names, plus the days it counts the run later
                let date = day + alias.days as Date;
                if alias.service != NONE && !tt.service_active(alias.service, date) {
                    continue;
                }
                if !tt.trip_active(alias.trip, date) {
                    continue;
                }
                let n = tt.pattern_stops(tt.trips[alias.trip as usize].pattern).len();
                let lo = (alias.from as usize).min(n);
                let hi = ((alias.to as usize) + 1).min(n);
                if lo >= hi {
                    continue;
                }
                let cand = self.align_range(tt, alias.trip, date, &calls, lo, hi);
                if n_calls == 0 || cand.score.aligned > 0 {
                    let mut m = self.overlay(tt, sc, j, rt_calls, &cand, MatchMethod::TripId, n_calls);
                    // On a partial stretch, scope cancellation to the aliased stretch only.
                    if j.cancelled && (lo > 0 || hi < n) {
                        m.live.cancelled = false;
                        if m.live.skipped.is_empty() {
                            m.live.skipped = vec![false; n];
                        }
                        for p in lo..hi {
                            m.live.skipped[p] = true;
                            m.reported[p] |= REPORTED_SKIP;
                        }
                    }
                    out.push(m);
                }
            }
            if out.len() > before {
                return Ok(());
            }
        }

        // 2. Journey id + operating day.
        let mut id_known = false;
        if !j.journey_ref.is_empty() && (has_times || !j.extra) {
            let mut best: Option<Candidate> = None;
            let mut on_day = (0u32, NONE);
            for t in self.trips_of_journey(tt, feed, &j.journey_ref) {
                id_known = true;
                for date in [day, day - 1, day + 1] {
                    if !tt.trip_active(t, date) {
                        continue;
                    }
                    if date == day {
                        on_day = (on_day.0 + 1, t);
                    }
                    let cand = self.align(tt, t, date, &calls);
                    // Earlier candidates win ties: the stated day before its neighbours.
                    if best.as_ref().is_none_or(|b| cand.score > b.score) {
                        best = Some(cand);
                    }
                }
            }
            if let Some(b) = best {
                let fits = if has_times { b.score.on_schedule > 0 } else { b.score.aligned > 0 };
                if fits {
                    out.push(self.overlay(tt, sc, j, rt_calls, &b, MatchMethod::JourneyId, n_calls));
                    return Ok(());
                }
                // A journey without usable calls (typically a cancellation
                // without stop list): unambiguous when exactly one trip with
                // this id runs that day.
                if n_known == 0 && on_day.0 == 1 {
                    let cand = self.align(tt, on_day.1, day, &calls);
                    out.push(self.overlay(tt, sc, j, rt_calls, &cand, MatchMethod::JourneyId, n_calls));
                    return Ok(());
                }
            }
        }

        // 3. Stop sequence and aimed times.
        if j.extra {
            return Err(Unmatched::Extra);
        }
        if n_known == 0 && n_calls > 0 && !id_known {
            return Err(Unmatched::NoStops);
        }
        if has_times && n_known >= 2 {
            let usable = |c: &CallInfo| !c.extra && c.station != NONE && c.aimed != 0;
            // Anchors: where the run starts, where it ends, and one stop in
            // between for runs whose ends the timetable does not have.
            let idx: Vec<usize> = (0..calls.len()).filter(|&i| usable(&calls[i])).collect();
            let anchors = [idx.first().copied(), idx.last().copied(), idx.get(idx.len() / 2).copied()];
            let line = norm_line(&j.line_name);
            let need = ((n_known as f32 * self.options.fallback_min_share).ceil() as u32).max(2);
            let mut pairs: Vec<(TripIdx, Date)> = Vec::new();
            for anchor in anchors.into_iter().flatten() {
                pairs.clear();
                self.fallback_candidates(tt, feed, &calls, anchor, &mut pairs);
                pairs.sort_unstable();
                pairs.dedup();
                let mut best: Option<(bool, Candidate)> = None;
                for &(t, date) in &pairs {
                    let cand = self.align(tt, t, date, &calls);
                    if cand.score.on_schedule < need {
                        continue;
                    }
                    let same_line = !line.is_empty() && norm_line(tt.line_name(tt.trip_line_idx(t))) == line;
                    // Without the line name as a second witness the whole run must fit.
                    let n_stops = tt.patterns[tt.trips[t as usize].pattern as usize].n_stops as u32;
                    if !same_line && !(cand.score.on_schedule >= n_known && n_stops == cand.score.on_schedule) {
                        continue;
                    }
                    if best.as_ref().is_none_or(|(l, b)| (same_line, cand.score) > (*l, b.score)) {
                        best = Some((same_line, cand));
                    }
                }
                if let Some((_, b)) = best {
                    out.push(self.overlay(tt, sc, j, rt_calls, &b, MatchMethod::Fallback, n_calls));
                    return Ok(());
                }
            }
        }
        Err(if id_known { Unmatched::IdDoesNotFit } else { Unmatched::NotFound })
    }

    /// A journey that is not in the timetable (`ExtraJourney`, or one whose id
    /// and stops fit no trip) as an [`ExtraTrip`], with its calls at known
    /// stops. `None` without a journey reference, an operating day or at least
    /// two calls at known stops.
    pub fn extra_trip(&self, tt: &Timetable, feed: FeedIdx, j: &RtJourney) -> Option<ExtraTrip> {
        if j.journey_ref.is_empty() {
            return None;
        }
        let sc = Scope::of(tt, feed)?;
        let date = time::parse_date(&j.operating_day)?;
        let merged = merge_split_calls(&j.calls);
        let rt_calls: &[RtCall] = merged.as_deref().unwrap_or(&j.calls);
        let mut calls = Vec::new();
        let (mut observed_pos, mut observed_kind) = (-1i16, 0u8);
        for c in rt_calls {
            let Some(station) = self.scoped_station(tt, sc, &c.stop_ref) else { continue };
            let first = *tt.station_stops(station).first()?;
            let named = if c.quay_ref.is_empty() { None } else { self.scoped_stops(tt, sc, &c.quay_ref).first().copied() };
            let stop = named
                .or_else(|| self.scoped_stops(tt, sc, &c.stop_ref).first().copied())
                .or_else(|| (!c.platform.is_empty()).then(|| self.stop_by_label(tt, station, first, &c.platform)).flatten())
                .filter(|&s| tt.stops[s as usize].station == station)
                .unwrap_or(first);
            // as for a trip of the timetable (overlay()): far earlier than aimed is not this run
            let max_early = self.options.max_early_vs_plan as i64;
            let fits = |t: Option<i64>, aimed: Option<i64>| t.filter(|&t| aimed.is_none_or(|a| t - a >= -max_early));
            let (actual_arr, actual_dep) = (fits(c.actual_arr, c.aimed_arr), fits(c.actual_dep, c.aimed_dep));
            let kind = if actual_arr.is_some() { kante_core::OBSERVED_ARR } else { 0 } | if actual_dep.is_some() { kante_core::OBSERVED_DEP } else { 0 };
            if kind != 0 && !c.cancelled {
                observed_pos = calls.len() as i16;
                observed_kind = kind;
            }
            calls.push(ExtraCall {
                station,
                stop,
                platform: c.platform.clone(),
                aimed_arr: c.aimed_arr,
                aimed_dep: c.aimed_dep,
                arr: actual_arr.or(fits(c.expected_arr, c.aimed_arr)).or(c.aimed_arr),
                dep: actual_dep.or(fits(c.expected_dep, c.aimed_dep)).or(c.aimed_dep),
                skipped: c.cancelled,
            });
        }
        if calls.len() < 2 {
            return None;
        }
        // no time before the one before it
        let mut prev = i64::MIN;
        for c in &mut calls {
            for t in [&mut c.arr, &mut c.dep].into_iter().flatten() {
                *t = (*t).max(prev);
                prev = *t;
            }
        }
        let headsign = if !j.destination.is_empty() {
            j.destination.clone()
        } else {
            tt.station_name(calls.last()?.station).to_string()
        };
        Some(ExtraTrip {
            id: format!("extra:{}", j.journey_ref),
            date,
            line: j.line_name.clone(),
            mode: siri_mode(&j.mode),
            headsign,
            cancelled: j.cancelled,
            calls,
            observed_pos,
            observed_kind,
            updated_at: j.recorded_at,
            // (the source's bit: whoever reads its documents knows it)
            sources: 0,
            inaccurate: j.prediction_inaccurate,
            congestion: j.in_congestion,
        })
    }

    /// Boarding point of `station` that the platform name `name` refers to.
    fn stop_by_label(&self, tt: &Timetable, station: StationIdx, planned: StopIdx, name: &str) -> Option<StopIdx> {
        let (label, sectors) = split_platform(name);
        let modes = tt.stops[planned as usize].modes;
        let mut best: Option<(u32, StopIdx)> = None;
        for &s in tt.station_stops(station) {
            let st = &tt.stops[s as usize];
            let slabel = tt.stop_label(s);
            let ssectors = tt.stop_sectors(s);
            if slabel.is_empty() {
                continue;
            }
            let whole = same_platform(slabel, name) && ssectors.is_empty();
            let split = same_platform(slabel, label);
            if !whole && !split {
                continue;
            }
            // Prefer: the label itself rather than a double platform containing
            // it, the same sectors, a point served by the same kind of
            // vehicle, a boarding point with its own coordinate.
            let mut rank = 0;
            if norm_label(slabel) == norm_label(name) || norm_label(slabel) == norm_label(label) {
                rank += 8;
            }
            if whole || eq_label(ssectors, sectors) {
                rank += 4;
            }
            if modes == 0 || st.modes & modes != 0 {
                rank += 2;
            }
            if st.precision == Precision::Edge {
                rank += 1;
            }
            if best.is_none_or(|(r, _)| rank > r) {
                best = Some((rank, s));
            }
        }
        best.map(|(_, s)| s)
    }

    /// Where the live data says the vehicle stops, if not at `planned`.
    /// Returns `(resolved stop or NONE, planned text, current text)`.
    ///
    /// The stop reference decides about the *place*: a reference to the planned
    /// boarding point confirms it even if the feed uses another name for it
    /// (operators' letters and the registry's do not always agree), and a
    /// reference to another boarding point of the station is a change. Only
    /// where the reference is at stop level (all of rail) does the platform
    /// name decide, looked up among the labels of the station.
    fn platform_change(&self, tt: &Timetable, sc: Scope, planned: StopIdx, c: &RtCall) -> Option<(StopIdx, String, String)> {
        let ps = &tt.stops[planned as usize];
        let plabel = tt.stop_label(planned);
        let psectors = tt.stop_sectors(planned);
        let name = c.platform.trim();
        let r = if c.quay_ref.is_empty() { c.stop_ref.as_str() } else { c.quay_ref.as_str() };
        let mut confirmed = false;
        let mut other = None;
        for s in self.scoped_stops(tt, sc, r) {
            let st = &tt.stops[s as usize];
            // A stop-level reference says nothing about the boarding point.
            if st.precision == Precision::Station || st.station != ps.station {
                continue;
            }
            if s == planned {
                confirmed = true;
            } else if other.is_none() {
                other = Some(s);
            }
        }
        if confirmed {
            // Same place. If the plan has no sign text, pass on the feed's.
            return (plabel.is_empty() && !name.is_empty()).then(|| (NONE, String::new(), name.to_string()));
        }
        // An unnamed edge-to-edge difference is the doubtful case.
        let doubtful = name.is_empty() && ps.precision != Precision::Station;
        if let Some(s) = other.filter(|_| self.options.trust_stop_refs || !doubtful) {
            // Same sign, another registry entry (sector variants of one track): not a change.
            if !plabel.is_empty() && same_platform(tt.stop_label(s), plabel) && eq_label(tt.stop_sectors(s), psectors) {
                return None;
            }
            let current = if name.is_empty() { planned_text(tt, s) } else { name.to_string() };
            return Some((s, planned_text(tt, planned), current));
        }
        if name.is_empty() {
            return None;
        }
        let (label, sectors) = split_platform(name);
        let same_track = !plabel.is_empty() && (same_platform(plabel, name) || same_platform(plabel, label));
        let same_sectors = sectors.is_empty() || psectors.is_empty() || eq_label(psectors, sectors) || same_platform(plabel, name);
        if same_track && same_sectors {
            return None;
        }
        let found = self.stop_by_label(tt, ps.station, planned, name).filter(|&s| s != planned);
        if same_track {
            // Only the sectors differ: a change only if that exact variant exists.
            let s = found.filter(|&s| eq_label(tt.stop_sectors(s), sectors))?;
            return Some((s, planned_text(tt, planned), name.to_string()));
        }
        Some((found.unwrap_or(NONE), planned_text(tt, planned), name.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    fn overlay(&self, tt: &Timetable, sc: Scope, j: &RtJourney, rt_calls: &[RtCall], cand: &Candidate, method: MatchMethod, n_calls: u32) -> MatchedTrip {
        let trip = cand.trip;
        let stops = tt.pattern_stops(tt.trips[trip as usize].pattern);
        let times = tt.trip_times(trip);
        let base = time::service_day_start_unix(cand.date);
        let n = stops.len();
        let mut live = TripLive {
            cancelled: j.cancelled,
            arr_delay: vec![0; n],
            dep_delay: vec![0; n],
            skipped: Vec::new(),
            quay: Vec::new(),
            observed_pos: -1,
            observed_kind: 0,
            first_live: -1,
            updated_at: j.recorded_at,
            sources: 0,
            inaccurate: j.prediction_inaccurate,
            congestion: j.in_congestion,
        };
        let mut changes = Vec::new();
        let mut implausible = 0u16;
        let plausible = -self.options.max_early..=self.options.max_delay;
        let max_early_vs_plan = self.options.max_early_vs_plan as i64;
        let sched = |p: usize, k: usize| base + times.get(2 * p + k) as i64;
        // What the feed reports at each position, arrival and departure: the live time, whether it was measured,
        // and the time it was planned for (the feed's aimed time, else the timetable's).
        let mut rep: Vec<[Option<Reported>; 2]> = vec![[None, None]; n];
        for p in 0..n {
            if cand.pos_call[p] == u32::MAX {
                continue;
            }
            let c = &rt_calls[cand.pos_call[p] as usize];
            if c.cancelled {
                if live.skipped.is_empty() {
                    live.skipped = vec![false; n];
                }
                live.skipped[p] = true;
            } else if !c.no_data {
                let mut take = |actual: Option<i64>, expected: Option<i64>, rel: Option<i32>, aimed: Option<i64>, sched: i64| {
                    let (t, measured) = match (actual, expected, rel) {
                        (Some(t), _, _) => (t, true),
                        (None, Some(t), _) => (t, false),
                        (None, None, Some(r)) => (sched + r as i64, false),
                        (None, None, None) => return None,
                    };
                    let d = (t - sched).clamp(-1_000_000, 1_000_000) as i32;
                    let plan = aimed.unwrap_or(sched);
                    // Far earlier than planned is not this run: a vehicle logged onto a later run reports the run
                    // before it (seen at VBZ, 15 to 60 minutes early), a frozen clock the moment it froze.
                    if plausible.contains(&d) && t - plan >= -max_early_vs_plan {
                        Some(Reported { t, measured, plan })
                    } else {
                        implausible += 1;
                        None
                    }
                };
                rep[p] = [
                    take(c.actual_arr, c.expected_arr, c.arr_delay, c.aimed_arr, sched(p, 0)),
                    take(c.actual_dep, c.expected_dep, c.dep_delay, c.aimed_dep, sched(p, 1)),
                ];
            }
        }
        implausible += drop_frozen(&mut rep);

        let mut carry: Option<i32> = None;
        let mut first_reported = u16::MAX;
        let mut reported = vec![0u8; n];
        // The live time of every event, arrival and departure at each position in turn
        let mut at = vec![0i64; 2 * n];
        let mut fixed = vec![false; 2 * n];
        for p in 0..n {
            let [arr, dep] = rep[p];
            if arr.is_some() || dep.is_some() {
                if first_reported == u16::MAX {
                    first_reported = p as u16;
                }
                let kind = if arr.is_some_and(|r| r.measured) { kante_core::OBSERVED_ARR } else { 0 }
                    | if dep.is_some_and(|r| r.measured) { kante_core::OBSERVED_DEP } else { 0 };
                if kind != 0 {
                    live.observed_pos = p as i16;
                    live.observed_kind = kind;
                }
            }
            // Arrival: reported, else as late as the vehicle was last known to be.
            at[2 * p] = match arr {
                Some(r) => r.t,
                None => sched(p, 0) + carry.unwrap_or(0) as i64,
            };
            if let Some(r) = arr {
                carry = Some((r.t - sched(p, 0)) as i32);
            }
            // Departure: reported, else the carried delay, but never early on a guess.
            at[2 * p + 1] = match dep {
                Some(r) => r.t,
                None => sched(p, 1) + carry.map(|c| c.max(0)).unwrap_or(0) as i64,
            };
            if let Some(r) = dep {
                carry = Some((r.t - sched(p, 1)) as i32);
            }
            fixed[2 * p] = arr.is_some();
            fixed[2 * p + 1] = dep.is_some();
            if arr.is_some() {
                reported[p] |= REPORTED_ARR;
            }
            if dep.is_some() {
                reported[p] |= REPORTED_DEP;
            }
        }
        // No time travel, ever: the router boards and leaves by these times. A guess is never later than the next
        // time the feed reports (a vehicle that left early on its way was early before it, too); then every time is
        // at least the one before it, reported ones included (two reports that contradict each other: the later
        // event cannot have happened before the earlier one).
        let mut next = i64::MAX;
        for e in (0..2 * n).rev() {
            if fixed[e] {
                next = at[e];
            } else if at[e] > next {
                at[e] = next;
            }
        }
        for e in 1..2 * n {
            at[e] = at[e].max(at[e - 1]);
        }
        for p in 0..n {
            live.arr_delay[p] = (at[2 * p] - sched(p, 0)) as i32;
            live.dep_delay[p] = (at[2 * p + 1] - sched(p, 1)) as i32;
            if live.skipped.get(p).copied().unwrap_or(false) {
                reported[p] |= REPORTED_SKIP;
            }
        }
        // Where the times before the first report moved to fit it, they are live from there on (the answers show
        // a time as live only from `first_live`, and must show what the router uses).
        let moved = (0..first_reported.min(n as u16) as usize).find(|&p| (p > 0 && live.arr_delay[p] != 0) || (p + 1 < n && live.dep_delay[p] != 0));
        live.first_live = match (moved, first_reported) {
            (Some(p), _) => p as i16,
            (None, u16::MAX) => -1,
            (None, f) => f as i16,
        };

        for p in 0..n {
            if cand.pos_call[p] != u32::MAX {
                let c = &rt_calls[cand.pos_call[p] as usize];
                if !c.cancelled && !j.cancelled {
                    if let Some((stop, planned, current)) = self.platform_change(tt, sc, stops[p], c) {
                        if stop != NONE {
                            if live.quay.is_empty() {
                                live.quay = vec![NONE; n];
                            }
                            live.quay[p] = stop;
                        }
                        if !same_platform(&planned, &current) {
                            changes.push((p as u16, planned, current));
                        }
                    }
                }
            }
        }
        MatchedTrip {
            date: cand.date,
            trip,
            live,
            platform_changes: changes,
            method,
            calls: n_calls.min(u16::MAX as u32) as u16,
            aligned: cand.score.aligned.min(u16::MAX as u32) as u16,
            on_schedule: cand.score.on_schedule.min(u16::MAX as u32) as u16,
            implausible,
            own_timestamp: j.recorded_at_own,
            first_reported,
            reported,
        }
    }
}

/// SIRI `VehicleMode` → timetable mode.
fn siri_mode(m: &str) -> Option<Mode> {
    Some(match m.to_ascii_lowercase().as_str() {
        "rail" | "intercityrail" | "urbanrail" | "railway" => Mode::Rail,
        "tram" => Mode::Tram,
        "bus" | "coach" | "trolleybus" => Mode::Bus,
        "metro" | "underground" => Mode::Metro,
        "water" | "ferry" | "ship" => Mode::Boat,
        "funicular" => Mode::Funicular,
        "cableway" | "telecabin" | "aerial" | "air" => Mode::Cableway,
        "" => return None,
        _ => Mode::Other,
    })
}

#[cfg(test)]
pub(crate) mod testkit {
    //! A hand-built timetable around Bern for the matcher and snapshot tests.
    use kante_core::time::{parse_date, parse_hms};
    use kante_core::*;

    pub struct Tb {
        pub tt: Timetable,
    }

    pub fn day(s: &str) -> time::Date {
        parse_date(s).unwrap()
    }

    impl Tb {
        pub fn new() -> Self {
            let mut tt = Timetable { feed_version: "test".into(), start_date: day("2026-11-01"), n_days: 60, service_words: 1, ..Default::default() };
            tt.feeds = vec![Feed { id: "ch".into(), name: "CH".into(), countries: vec!["ch".into(), "li".into()], ..Default::default() }];
            tt.strings.push(String::new());
            let ag = tt.push_meta_str("11");
            let an = tt.push_meta_str("SBB");
            tt.agencies.push(Agency { gtfs_id: ag, name: an });
            Tb { tt }
        }
        pub fn station(&mut self, name: &str, didok: u32) -> StationIdx {
            let gi = self.tt.push_meta_str(&format!("Parent{didok}"));
            let nm = self.tt.push_meta_str(name);
            self.tt.stations.push(Station {
                gtfs_id: gi,
                name: nm,
                pos: Default::default(),
                didok,
                weight: 1,
                modes: 0,
                pad: 0,
            });
            self.tt.stations.len() as u32 - 1
        }
        pub fn stop(&mut self, station: StationIdx, sloid: &str, label: &str, sectors: &str, precision: Precision) -> StopIdx {
            let i = self.tt.stops.len() as u32;
            let gtfs_id = if sectors.is_empty() { sloid.to_string() } else { format!("{sloid}_gen:{sloid}_pf:{label}{sectors}") };
            let gi = self.tt.push_meta_str(&gtfs_id);
            let sl = self.tt.push_meta_str(sloid);
            let lb = self.tt.push_meta_str(label);
            let sc = self.tt.push_meta_str(sectors);
            self.tt.stops.push(Stop {
                gtfs_id: gi,
                sloid: sl,
                station,
                pos: Default::default(),
                label: lb,
                sectors: sc,
                precision,
                compass: -1,
                access: QuayAccess::Unknown,
                modes: 0,
                pad: [0; 2],
            });
            i
        }
        pub fn line(&mut self, name: &str, mode: Mode) -> LineIdx {
            let r = self.tt.push_meta_str(name);
            let n = self.tt.push_meta_str(name);
            let c = self.tt.push_meta_str("");
            self.tt.lines.push(Line { gtfs_route_id: r, name: n, category: c, agency: 0, route_type: 0, mode, pad: 0 });
            self.tt.lines.len() as u32 - 1
        }
        /// A calendar running on the given days.
        pub fn service(&mut self, days: &[&str]) -> ServiceIdx {
            let mut w = 0u64;
            for d in days {
                w |= 1 << (day(d) - self.tt.start_date);
            }
            self.tt.service_bits.push(w);
            self.tt.service_bits.len() as u32 - 1
        }
        fn intern(&mut self, s: &str) -> StrIdx {
            self.tt.strings.push(s);
            self.tt.strings.len() as u32 - 1
        }
        /// One pattern with its trips: `(gtfs id, sjyid, service, "arr dep" per stop)`.
        /// Trips must be given in time order.
        pub fn pattern(&mut self, line: LineIdx, stops: &[StopIdx], trips: &[(&str, &str, ServiceIdx, &[&str])]) -> TripIdx {
            let pat = self.tt.patterns.len() as u32;
            let first = self.tt.trips.len() as u32;
            self.tt.patterns.push(Pattern {
                line,
                stops_off: self.tt.pattern_stops.len() as u32,
                trips_off: first,
                n_trips: trips.len() as u32,
                n_stops: stops.len() as u16,
                marks: 0,
            });
            let mode_bit = self.tt.lines[line as usize].mode.bit();
            for &s in stops {
                self.tt.pattern_stops.push(s);
                self.tt.pattern_flags.push(0);
                self.tt.stops.to_mut()[s as usize].modes |= mode_bit;
            }
            for (gtfs_id, sjyid, service, times) in trips {
                assert_eq!(times.len(), stops.len());
                let (g, s) = (self.intern(gtfs_id), self.intern(sjyid));
                self.tt.trips.push(Trip { pattern: pat, service: *service, headsign: 0, short_name: 0, gtfs_id: g, sjyid: s, flags: 0, headway_s: 0, feed: 0 });
                for t in times.iter() {
                    let (a, d) = t.split_once(' ').unwrap_or((t, t));
                    self.tt.times.push(parse_hms(&format!("{a}:00")).unwrap());
                    self.tt.times.push(parse_hms(&format!("{d}:00")).unwrap());
                }
            }
            first
        }
        pub fn finish(mut self) -> Timetable {
            self.tt.rebuild_station_stops();
            let mut per_stop: Vec<Vec<StopPattern>> = vec![vec![]; self.tt.stops.len()];
            for (p, pat) in self.tt.patterns.iter().enumerate() {
                for k in 0..pat.n_stops as usize {
                    per_stop[self.tt.pattern_stops[pat.stops_off as usize + k] as usize].push(StopPattern { pattern: p as u32, pos: k as u16, pad: 0 });
                }
            }
            for v in per_stop {
                self.tt.stop_pattern_off.push(self.tt.stop_patterns.len() as u32);
                for sp in v {
                    self.tt.stop_patterns.push(sp);
                }
            }
            self.tt.stop_pattern_off.push(self.tt.stop_patterns.len() as u32);
            // (the trips' times, one after the other, as set_times takes them)
            let all = std::mem::take(&mut self.tt.times).to_vec();
            self.tt.set_times(&all);
            self.tt
        }
    }

    pub struct Ids {
        pub ic: TripIdx,
        pub ic_sat: TripIdx,
        pub bus: TripIdx,
        pub night: TripIdx,
        pub bern7: StopIdx,
        pub bern5: StopIdx,
        pub bern12ac: StopIdx,
        pub bern12df: StopIdx,
        pub bay_a: StopIdx,
        pub bay_c: StopIdx,
    }

    /// Fri 2026-11-20 and Sat 2026-11-21.
    ///
    /// - IC 1 Genève → Lausanne → Bern (track 7) → Zürich HB, sjyid shared by a
    ///   weekday and a Saturday variant with different times.
    /// - Bus 101 Bern Bahnhof (bay A) → Brückfeld → Hinterkappelen, three runs,
    ///   static ids unrelated to the live ids.
    /// - Night bus M1 leaving Bern at 24:25 on the Friday service day.
    pub fn bern() -> (Timetable, Ids) {
        let mut b = Tb::new();
        let (fri, sat) = (b.service(&["2026-11-20"]), b.service(&["2026-11-21"]));
        let both = b.service(&["2026-11-20", "2026-11-21"]);
        let geneve = b.station("Genève", 8501008);
        let lausanne = b.station("Lausanne", 8501120);
        let bern = b.station("Bern", 8507000);
        let zurich = b.station("Zürich HB", 8503000);
        let ge4 = b.stop(geneve, "ch:1:sloid:1008:3:4", "4", "", Precision::Edge);
        let ls5 = b.stop(lausanne, "ch:1:sloid:1120:3:5", "5", "", Precision::Edge);
        let bern7 = b.stop(bern, "ch:1:sloid:7000:4:7", "7", "", Precision::Edge);
        let bern5 = b.stop(bern, "ch:1:sloid:7000:3:5", "5", "", Precision::Edge);
        let bern12ac = b.stop(bern, "ch:1:sloid:7000:7:12", "12", "A-C", Precision::Edge);
        let bern12df = b.stop(bern, "ch:1:sloid:7000:7:12", "12", "D-F", Precision::Edge);
        let zh33 = b.stop(zurich, "ch:1:sloid:3000:501:33", "33", "", Precision::Edge);
        let bbf = b.station("Bern, Bahnhof", 8576646);
        let bruck = b.station("Bern, Brückfeld", 8590002);
        let hint = b.station("Hinterkappelen, Post", 8590003);
        let bay_a = b.stop(bbf, "ch:1:sloid:76646:0:1", "A", "", Precision::Edge);
        let bay_c = b.stop(bbf, "ch:1:sloid:76646:0:3", "C", "", Precision::Edge);
        let bruck0 = b.stop(bruck, "ch:1:sloid:90002", "", "", Precision::Station);
        let hint0 = b.stop(hint, "8590003", "", "", Precision::Station);

        let ic1 = b.line("IC 1", Mode::Rail);
        let ic = b.pattern(
            ic1,
            &[ge4, ls5, bern7, zh33],
            &[
                ("ic733.sat", "ch:1:sjyid:100001:733-001", sat, &["21:10", "21:46 21:48", "22:56 23:02", "23:58"]),
                ("ic733.fri", "CH:1:sjyid:100001:733-001", fri, &["21:42", "22:18 22:20", "23:26 23:32", "24:28"]),
            ],
        );
        let l101 = b.line("101", Mode::Bus);
        let bus = b.pattern(
            l101,
            &[bay_a, bruck0, hint0],
            &[
                ("bus101.1", "ch:1:sjyid:100602:plan:aaa", both, &["22:30", "22:34", "22:45"]),
                ("bus101.2", "ch:1:sjyid:100602:plan:bbb", both, &["23:00", "23:04", "23:15"]),
                ("bus101.3", "ch:1:sjyid:100602:plan:ccc", both, &["23:30", "23:34", "23:45"]),
            ],
        );
        let m1 = b.line("M1", Mode::Bus);
        let night = b.pattern(m1, &[bay_c, bruck0], &[("m1.night", "ch:1:sjyid:100602:plan:night", fri, &["24:25", "24:31"])]);
        (b.finish(), Ids { ic_sat: ic, ic: ic + 1, bus, night, bern7, bern5, bern12ac, bern12df, bay_a, bay_c })
    }
}

#[cfg(test)]
mod tests {
    use super::testkit::*;
    use super::*;
    use crate::siri::parse_time;
    use kante_core::{Feed, TripAlias};

    /// The first overlay of a journey of the Swiss feed (feed 0).
    fn first(m: &Matcher, tt: &Timetable, j: &RtJourney) -> Result<MatchedTrip, Unmatched> {
        let mut out = Vec::new();
        m.match_journey(tt, 0, j, &mut out)?;
        Ok(out.remove(0))
    }

    fn t(s: &str) -> Option<i64> {
        // Local wall-clock time in Zurich (CET in November).
        Some(parse_time(format!("{s}+01:00").as_bytes()).unwrap())
    }

    fn call(stop: &str, aimed_arr: &str, aimed_dep: &str) -> RtCall {
        let p = |s: &str| if s.is_empty() { None } else { t(s) };
        RtCall { stop_ref: stop.into(), aimed_arr: p(aimed_arr), aimed_dep: p(aimed_dep), ..Default::default() }
    }

    fn ic733() -> RtJourney {
        let mut calls = vec![
            call("ch:1:sloid:1008", "", "2026-11-20T21:42:00"),
            call("ch:1:sloid:1120", "2026-11-20T22:18:00", "2026-11-20T22:20:00"),
            call("ch:1:sloid:7000", "2026-11-20T23:26:00", "2026-11-20T23:32:00"),
            call("ch:1:sloid:3000", "2026-11-21T00:28:00", ""),
        ];
        calls[0].recorded = true;
        calls[0].actual_dep = t("2026-11-20T21:43:12");
        calls[0].platform = "4".into();
        calls[1].recorded = true;
        calls[1].actual_arr = t("2026-11-20T22:21:00");
        calls[1].actual_dep = t("2026-11-20T22:24:30");
        calls[2].expected_arr = t("2026-11-20T23:29:00");
        calls[2].expected_dep = t("2026-11-20T23:33:00");
        calls[2].platform = "7".into();
        RtJourney {
            journey_ref: "ch:1:sjyid:100001:733-001".into(),
            operating_day: "2026-11-20".into(),
            line_name: "IC 1".into(),
            monitored: true,
            recorded_at: 1_795_211_640,
            calls,
            ..Default::default()
        }
    }

    /// A Swiss trip `T1` Bern → Zürich and a DELFI trip `T2` Basel Bad Bf → Freiburg, both on Friday 2026-11-20. DELFI
    /// gives Basel Bad Bf a bare number for an id, the one that is Bern's DiDok number.
    fn two_feeds() -> (Timetable, TripIdx, TripIdx, StationIdx, StationIdx) {
        let mut b = Tb::new();
        let fri = b.service(&["2026-11-20"]);
        let bern = b.station("Bern", 8507000);
        let zurich = b.station("Zürich HB", 8503000);
        let bern7 = b.stop(bern, "ch:1:sloid:7000:4:7", "7", "", Precision::Edge);
        let zh33 = b.stop(zurich, "ch:1:sloid:3000:501:33", "33", "", Precision::Edge);
        let bad = b.station("Basel Bad Bf", 0);
        let freiburg = b.station("Freiburg (Breisgau) Hbf", 0);
        let bad0 = b.stop(bad, "delfi:8507000", "", "", Precision::Station);
        let fr1 = b.stop(freiburg, "de:08311:6508:0:1", "1", "", Precision::Edge);
        let ic = b.line("IC 1", Mode::Rail);
        let re = b.line("RE 7", Mode::Rail);
        let t_ch = b.pattern(ic, &[bern7, zh33], &[("T1", "", fri, &["10:00", "11:00"])]);
        let t_de = b.pattern(re, &[bad0, fr1], &[("delfi:T2", "", fri, &["10:00", "10:45"])]);
        let mut tt = b.finish();
        tt.feeds.push(Feed { id: "delfi".into(), name: "DELFI".into(), countries: vec!["de".into()], ..Default::default() });
        tt.trips.to_mut()[t_de as usize].feed = 1;
        (tt, t_ch, t_de, bern, bad)
    }

    #[test]
    fn another_feeds_trip_id_does_not_reach_this_feeds_trip() {
        let (tt, t_ch, _, _, _) = two_feeds();
        let m = Matcher::new(&tt);
        // DELFI cancels a trip of its own named T1, without calls: the Swiss T1 is not it
        let j = RtJourney { trip_id: "T1".into(), operating_day: "2026-11-20".into(), cancelled: true, ..Default::default() };
        let mut out = Vec::new();
        assert_eq!(m.match_journey(&tt, 1, &j, &mut out), Err(Unmatched::NotFound));
        assert!(out.is_empty());
        // the Swiss feed's report of it is
        m.match_journey(&tt, 0, &j, &mut out).unwrap();
        assert_eq!((out.len(), out[0].trip, out[0].live.cancelled), (1, t_ch, true));
        // and the Swiss feed does not reach DELFI's trip by DELFI's id either
        let de = RtJourney { trip_id: "T2".into(), ..j.clone() };
        assert!(m.match_journey(&tt, 0, &de, &mut Vec::new()).is_err());
        assert_eq!(m.trip_of_id(&tt, 1, "T2"), Some(1));
        assert_eq!(m.trip_of_id(&tt, 1, "T1"), None);
    }

    #[test]
    fn a_number_is_the_feeds_own_stop() {
        let (tt, _, t_de, bern, bad) = two_feeds();
        let m = Matcher::new(&tt);
        // DELFI's number is its own stop's id (the import wrote it `delfi:8507000`), not a DiDok number
        assert_eq!(m.station_of_ref(&tt, 1, "8507000"), Some(bad));
        assert_eq!(m.station_of_ref(&tt, 0, "8507000"), Some(bern));
        assert_eq!(m.station_of_ref(&tt, 1, "ch:1:sloid:7000"), Some(bern), "a registry id is every feed's");
        // a DELFI journey known only by its stops and times finds DELFI's trip
        let j = RtJourney {
            operating_day: "2026-11-20".into(),
            line_name: "RE 7".into(),
            calls: vec![call("8507000", "", "2026-11-20T10:00:00"), call("de:08311:6508:0:1", "2026-11-20T10:45:00", "")],
            ..Default::default()
        };
        let mut out = Vec::new();
        m.match_journey(&tt, 1, &j, &mut out).unwrap();
        assert_eq!((out[0].trip, out[0].method, out[0].aligned), (t_de, MatchMethod::Fallback, 2));
    }

    #[test]
    fn an_alias_on_the_kept_trips_day() {
        let (mut tt, t_ch, _, _, _) = two_feeds();
        // DELFI counts the run to Thursday, the Swiss feed to Friday
        tt.strings.push("D480");
        let id = tt.strings.len() as u32 - 1;
        tt.trip_aliases = vec![TripAlias { id, trip: t_ch, service: NONE, from: 0, to: TripAlias::WHOLE, feed: 1, days: 1, pad: [0; 2] }].into();
        let m = Matcher::new(&tt);
        let mut bern = call("ch:1:sloid:7000:4:7", "", "2026-11-20T10:00:00");
        bern.expected_dep = t("2026-11-20T10:05:00");
        let j = RtJourney { trip_id: "D480".into(), operating_day: "2026-11-19".into(), calls: vec![bern], ..Default::default() };
        let mut out = Vec::new();
        m.match_journey(&tt, 1, &j, &mut out).unwrap();
        assert_eq!((out.len(), out[0].trip, out[0].date, out[0].live.dep_delay[0]), (1, t_ch, day("2026-11-20"), 300));
        // the day the feed names is not the kept trip's
        let wrong = RtJourney { operating_day: "2026-11-20".into(), ..j };
        out.clear();
        assert!(m.match_journey(&tt, 1, &wrong, &mut out).is_err());
    }

    #[test]
    fn journey_id_picks_the_variant_of_the_day() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let got = first(&m, &tt, &ic733()).unwrap();
        // Two static trips share the id (and one is spelled `CH:`): Friday's runs today.
        assert_eq!((got.trip, got.date, got.method), (ids.ic, day("2026-11-20"), MatchMethod::JourneyId));
        assert_eq!((got.calls, got.aligned, got.on_schedule), (4, 4, 4));
        let l = &got.live;
        assert!(!l.cancelled && l.skipped.is_empty() && l.quay.is_empty());
        // Actual where recorded, expected otherwise; the last stop has no
        // forecast and inherits the delay of the departure before it.
        assert_eq!(l.dep_delay, vec![72, 270, 60, 60]);
        assert_eq!(l.arr_delay, vec![0, 180, 180, 60]);
        assert_eq!(l.observed_pos, 1);
        assert_eq!(l.observed_kind, kante_core::OBSERVED_ARR | kante_core::OBSERVED_DEP);
        assert_eq!(l.updated_at, 1_795_211_640);
        assert!(got.platform_changes.is_empty());
    }

    #[test]
    fn platform_change_by_name_resolves_to_the_stop() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        j.calls[2].platform = "5".into();
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.live.quay, vec![NONE, NONE, ids.bern5, NONE]);
        assert_eq!(got.platform_changes, vec![(2, "7".to_string(), "5".to_string())]);

        // A name the station does not have stays textual.
        j.calls[2].platform = "49".into();
        let got = first(&m, &tt, &j).ok().unwrap();
        assert!(got.live.quay.is_empty());
        assert_eq!(got.platform_changes, vec![(2, "7".to_string(), "49".to_string())]);

        // Track and sectors: "12D-F" picks that sector variant, not 12A-C.
        j.calls[2].platform = "12D-F".into();
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.live.quay[2], ids.bern12df);
        assert_eq!(got.platform_changes, vec![(2, "7".to_string(), "12D-F".to_string())]);
        j.calls[2].platform = "12".into();
        assert_eq!(first(&m, &tt, &j).ok().unwrap().live.quay[2], ids.bern12ac);

        // Same track with sectors appended is no change.
        j.calls[2].platform = "7A".into();
        let got = first(&m, &tt, &j).ok().unwrap();
        assert!(got.live.quay.is_empty() && got.platform_changes.is_empty());
    }

    #[test]
    fn the_stop_reference_decides_about_the_place() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let bus = |stop_ref: &str, platform: &str| {
            let mut j = RtJourney {
                journey_ref: "ch:1:sjyid:100602:plan:bbb".into(),
                operating_day: "2026-11-20".into(),
                calls: vec![call(stop_ref, "", "2026-11-20T23:00:00"), call("ch:1:sloid:90002", "2026-11-20T23:04:00", "2026-11-20T23:04:00")],
                ..Default::default()
            };
            j.calls[0].platform = platform.into();
            first(&m, &tt, &j).ok().unwrap()
        };
        // The planned bay by reference: confirmed, even if the operator calls it "1".
        let got = bus("ch:1:sloid:76646:0:1", "1");
        assert!(got.live.quay.is_empty() && got.platform_changes.is_empty());
        // Another bay by reference, without and with a name.
        let got = bus("ch:1:sloid:76646:0:3", "");
        assert_eq!(got.live.quay, vec![ids.bay_c, NONE, NONE]);
        assert_eq!(got.platform_changes, vec![(0, "A".to_string(), "C".to_string())]);
        let got = bus("ch:1:sloid:76646:0:3", "Kante C");
        assert_eq!(got.live.quay[0], ids.bay_c);
        assert_eq!(got.platform_changes, vec![(0, "A".to_string(), "Kante C".to_string())]);
        let cautious = Matcher::with_options(&tt, MatchOptions { trust_stop_refs: false, ..Default::default() });
        let mut j = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:bbb".into(),
            operating_day: "2026-11-20".into(),
            calls: vec![call("ch:1:sloid:76646:0:3", "", "2026-11-20T23:00:00")],
            ..Default::default()
        };
        assert!(first(&cautious, &tt, &j).ok().unwrap().live.quay.is_empty());
        j.calls[0].platform = "C".into();
        assert_eq!(first(&cautious, &tt, &j).ok().unwrap().live.quay[0], ids.bay_c);
        // Stop-level reference: the name decides.
        let got = bus("ch:1:sloid:76646", "C");
        assert_eq!(got.live.quay[0], ids.bay_c);
        let got = bus("ch:1:sloid:76646", "Kante A");
        assert!(got.live.quay.is_empty() && got.platform_changes.is_empty());

        // A stop without a label in the plan: the feed's name is passed on as text.
        let mut j = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:bbb".into(),
            operating_day: "2026-11-20".into(),
            calls: vec![call("ch:1:sloid:76646:0:1", "", "2026-11-20T23:00:00"), call("ch:1:sloid:90002", "2026-11-20T23:04:00", "2026-11-20T23:04:00")],
            ..Default::default()
        };
        j.calls[1].platform = "B".into();
        let got = first(&m, &tt, &j).ok().unwrap();
        assert!(got.live.quay.is_empty());
        assert_eq!(got.platform_changes, vec![(1, String::new(), "B".to_string())]);

        assert!(same_platform("41/42", "42") && same_platform("43", "43/44") && !same_platform("41/42", "43"));
        assert!(same_platform("Kante B", "b") && same_platform("6 Süd", "6Süd") && same_platform("Gleis 7", "7"));
        assert!(!same_platform("", "7") && !same_platform("7", "") && same_platform("", ""));
        assert!(!same_platform("B", "A") && !same_platform("12", "1"));
    }

    #[test]
    fn cancellation_extra_call_and_missing_times() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        // Lausanne is cancelled, an extra call at an unknown stop is inserted,
        // and Bern has no forecast at all.
        j.calls[1].cancelled = true;
        j.calls[1].actual_arr = None;
        j.calls[1].actual_dep = None;
        j.calls[1].recorded = false;
        let mut extra = call("ch:1:sloid:4242", "2026-11-20T22:50:00", "2026-11-20T22:51:00");
        extra.extra_call = true;
        extra.expected_dep = t("2026-11-20T22:59:00");
        j.calls.insert(2, extra);
        j.calls[3].expected_arr = None;
        j.calls[3].expected_dep = None;
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.trip, ids.ic);
        assert_eq!((got.calls, got.aligned), (5, 4));
        let l = &got.live;
        assert_eq!(l.skipped, vec![false, true, false, false]);
        assert!(l.is_skipped(1) && !l.is_skipped(2));
        // 72 s late leaving Genève, carried all the way.
        assert_eq!(l.dep_delay, vec![72, 72, 72, 72]);
        assert_eq!(l.arr_delay, vec![0, 72, 72, 72]);
        assert_eq!(l.observed_pos, 0);

        // Whole journey cancelled.
        let mut j = ic733();
        j.cancelled = true;
        let got = first(&m, &tt, &j).ok().unwrap();
        assert!(got.live.cancelled && got.live.is_skipped(0));

        // Cancelled with no stop list at all: still unambiguous on that day.
        j.calls.clear();
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!((got.trip, got.live.cancelled, got.calls), (ids.ic, true, 0));
        assert_eq!(got.live.dep_delay, vec![0; 4]);
    }

    #[test]
    fn early_running_and_monotonic_times() {
        let (tt, _) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        // Reported 90 s early into Bern with no departure forecast: the
        // departure is not assumed to be early.
        j.calls[1].actual_arr = t("2026-11-20T22:18:00");
        j.calls[1].actual_dep = t("2026-11-20T22:20:00");
        j.calls[2].expected_arr = t("2026-11-20T23:24:30");
        j.calls[2].expected_dep = None;
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.live.arr_delay[2], -90);
        assert_eq!(got.live.dep_delay[2], 0);
        assert_eq!(got.live.arr_delay[3], -90);

        // A forecast that would arrive before the previous departure is no forecast: the delay measured is carried.
        j.calls[1].actual_dep = t("2026-11-20T23:22:00");
        j.calls[2].expected_arr = t("2026-11-20T23:20:00");
        let got = first(&m, &tt, &j).ok().unwrap();
        // Lausanne left at 23:22 → Bern (66 minutes on) cannot be reached at 23:20.
        assert_eq!(got.live.dep_delay[1], 62 * 60);
        assert_eq!(got.live.arr_delay[2], 62 * 60);
        assert_eq!(got.live.dep_delay[2], 62 * 60);
        assert_eq!(got.implausible, 1);
    }

    /// Every live time of a trip is at least the one before it: the router boards and leaves by them.
    fn assert_no_time_travel(tt: &Timetable, got: &MatchedTrip) {
        let times = tt.trip_times(got.trip);
        let mut prev = i64::MIN;
        for p in 0..got.live.arr_delay.len() {
            for (k, d) in [(0, got.live.arr_delay[p]), (1, got.live.dep_delay[p])] {
                let at = times.get(2 * p + k) as i64 + d as i64;
                assert!(at >= prev, "position {p} ({}) at {at} before {prev}: {:?}", ["arr", "dep"][k], got.live);
                prev = at;
            }
        }
    }

    #[test]
    fn a_run_reported_far_earlier_than_planned_is_not_this_run() {
        // Seen at VBZ: a tram logged onto the run half an hour after the one it drives. Its measured times are those
        // of the run before; taken as they are, the planner rode it back in time.
        let (tt, _) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        j.calls[1].actual_arr = t("2026-11-20T21:48:00");
        j.calls[1].actual_dep = t("2026-11-20T21:50:00");
        j.calls[2].expected_arr = t("2026-11-20T22:56:00");
        j.calls[2].expected_dep = t("2026-11-20T23:02:00");
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.implausible, 4);
        // Only Genève's departure is left, carried on.
        assert_eq!(got.live.dep_delay, vec![72, 72, 72, 72]);
        assert_eq!(got.live.observed_pos, 0);
        assert_no_time_travel(&tt, &got);

        // Early by the aimed time of the feed, not by the timetable: a plan of the day 20 minutes earlier, kept to
        // the minute, is no early running.
        let mut j = ic733();
        for c in &mut j.calls[1..3] {
            c.aimed_arr = c.aimed_arr.map(|x| x - 1200);
            c.aimed_dep = c.aimed_dep.map(|x| x - 1200);
        }
        j.calls[1].actual_arr = t("2026-11-20T21:58:00");
        j.calls[1].actual_dep = t("2026-11-20T22:00:00");
        j.calls[2].expected_arr = t("2026-11-20T23:06:00");
        j.calls[2].expected_dep = t("2026-11-20T23:12:00");
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.implausible, 0);
        assert_eq!(&got.live.dep_delay[..3], &[72, -1200, -1200]);
        assert_no_time_travel(&tt, &got);
    }

    #[test]
    fn a_frozen_clock_is_not_data() {
        // Seen at VBZ (bus 31): every stop the bus had passed was recorded at the moment it left the first one.
        let (tt, _) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        j.calls[1].actual_arr = t("2026-11-20T21:43:12");
        j.calls[1].actual_dep = t("2026-11-20T21:43:12");
        j.calls[2].recorded = true;
        j.calls[2].expected_arr = t("2026-11-20T21:43:13");
        j.calls[2].expected_dep = t("2026-11-20T21:43:13");
        j.calls[3].expected_arr = t("2026-11-21T00:30:00");
        let got = first(&m, &tt, &j).ok().unwrap();
        // Lausanne's and Bern's times are early beyond belief, or frozen; Zürich's forecast stands.
        assert_eq!(got.implausible, 4);
        assert_eq!(got.live.arr_delay[3], 120);
        assert_eq!(got.live.observed_pos, 0);
        assert_no_time_travel(&tt, &got);

        // Frozen: seconds apart in the feed, half an hour apart in the plan.
        let mut rep = vec![[None, None]; 4];
        let r = |at: &str, plan: &str| Some(Reported { t: t(at).unwrap(), measured: false, plan: t(plan).unwrap() });
        rep[0][1] = r("2026-11-20T21:42:00", "2026-11-20T21:42:00");
        rep[1][0] = r("2026-11-20T21:42:03", "2026-11-20T22:18:00");
        rep[1][1] = r("2026-11-20T21:42:05", "2026-11-20T22:20:00");
        rep[2][0] = r("2026-11-20T23:26:00", "2026-11-20T23:26:00");
        assert_eq!(drop_frozen(&mut rep), 2);
        assert!(rep[1][0].is_none() && rep[1][1].is_none() && rep[2][0].is_some());
        // Short hops, each under a minute, that add up to more: standing still all the same.
        let mut rep = vec![[None, None]; 6];
        for (p, slot) in rep.iter_mut().enumerate() {
            let plan = t("2026-11-20T21:42:00").unwrap() + 30 * p as i64;
            slot[0] = Some(Reported { t: t("2026-11-20T21:42:00").unwrap(), measured: true, plan });
        }
        assert_eq!(drop_frozen(&mut rep), 4, "the stops from a minute on");
        assert!(rep[0][0].is_some() && rep[1][0].is_some() && rep[2..].iter().all(|r| r[0].is_none()));
        // A time back (a short hop reported before the stop before) does not set the clock back for the next.
        let mut rep = vec![[None, None]; 3];
        rep[0][1] = r("2026-11-20T10:05:00", "2026-11-20T10:00:00");
        rep[1][0] = r("2026-11-20T10:00:00", "2026-11-20T10:00:30");
        rep[2][0] = r("2026-11-20T10:00:15", "2026-11-20T10:01:30");
        assert_eq!(drop_frozen(&mut rep), 1);
        assert!(rep[2][0].is_none());
        // A short city hop made quickly is a hop: a minute planned, 14 seconds measured.
        let mut rep = vec![[None, None]; 2];
        rep[0][1] = r("2026-11-20T21:42:00", "2026-11-20T21:42:00");
        rep[1][0] = r("2026-11-20T21:42:14", "2026-11-20T21:43:00");
        assert_eq!(drop_frozen(&mut rep), 0);
        // A dwell cut short is no frozen clock.
        let mut rep = vec![[None, None]; 2];
        rep[0][1] = r("2026-11-20T21:42:00", "2026-11-20T21:42:00");
        rep[1][0] = r("2026-11-20T22:28:00", "2026-11-20T22:18:00");
        rep[1][1] = r("2026-11-20T22:28:30", "2026-11-20T22:30:00");
        assert_eq!(drop_frozen(&mut rep), 0);
    }

    #[test]
    fn live_times_never_run_backwards() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        // Two measured times that contradict each other (left Lausanne before arriving there): the later event
        // is not before the earlier one.
        let mut j = ic733();
        j.calls[1].actual_arr = t("2026-11-20T22:25:00");
        j.calls[1].actual_dep = t("2026-11-20T22:24:00");
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_no_time_travel(&tt, &got);
        assert_eq!((got.live.arr_delay[1], got.live.dep_delay[1]), (420, 300));

        // A departure guessed later than the next time the feed reports is pulled down to it (the tram that
        // "left" Rentenanstalt at 21:17 and reached Bürkliplatz at 20:48), and the answers show it as live.
        let j = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:aaa".into(),
            operating_day: "2026-11-20".into(),
            calls: vec![call("ch:1:sloid:76646:0:1", "", "2026-11-20T22:30:00"), {
                let mut c = call("ch:1:sloid:90002", "2026-11-20T22:34:00", "2026-11-20T22:34:00");
                c.recorded = true;
                c.actual_arr = t("2026-11-20T22:29:00");
                c
            }],
            ..Default::default()
        };
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.trip, ids.bus);
        assert_no_time_travel(&tt, &got);
        assert_eq!(got.live.dep_delay[0], -60);
        assert_eq!(got.live.arr_delay[1], -300);
        assert_eq!(got.live.dep_delay[1], 0, "never early on a guess");
        assert_eq!(got.live.first_live, 0);
        assert_eq!(got.first_reported, 1);
    }

    #[test]
    fn fallback_by_stops_and_times() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        // PostAuto-style id that the timetable does not know; stop-level
        // references; aimed times with seconds.
        let mut j = RtJourney {
            journey_ref: "ch:1:ServiceJourney:801:24125-3541".into(),
            operating_day: "2026-11-20".into(),
            line_name: "101".into(),
            operator_ref: "ch:1:sboid:100602".into(),
            calls: vec![
                call("ch:1:sloid:76646", "", "2026-11-20T23:00:30"),
                call("ch:1:sloid:90002", "2026-11-20T23:03:40", "2026-11-20T23:04:10"),
                call("ch:1:ScheduledStopPoint:8590003", "2026-11-20T23:15:20", ""),
            ],
            ..Default::default()
        };
        j.calls[0].expected_dep = t("2026-11-20T23:02:30");
        j.calls[0].platform = "C".into();
        let got = first(&m, &tt, &j).unwrap();
        assert_eq!((got.trip, got.method), (ids.bus + 1, MatchMethod::Fallback));
        assert_eq!((got.aligned, got.on_schedule), (3, 3));
        assert_eq!(got.live.dep_delay, vec![150, 150, 150]);
        // The bay changed from A to C.
        assert_eq!(got.live.quay, vec![ids.bay_c, NONE, NONE]);
        assert_eq!(got.platform_changes, vec![(0, "A".to_string(), "C".to_string())]);

        // Another line name with only part of the run fitting is not accepted …
        let mut other = j.clone();
        other.line_name = "102".into();
        other.calls.pop();
        assert_eq!(first(&m, &tt, &other).unwrap_err(), Unmatched::NotFound);
        // … nor are times that belong to no run of the line …
        let mut off = j.clone();
        for c in &mut off.calls {
            c.aimed_dep = c.aimed_dep.map(|x| x + 600);
            c.aimed_arr = c.aimed_arr.map(|x| x + 600);
        }
        assert_eq!(first(&m, &tt, &off).unwrap_err(), Unmatched::NotFound);
        // … nor extra journeys or journeys at unknown stops.
        let mut extra = j.clone();
        extra.extra = true;
        assert_eq!(first(&m, &tt, &extra).unwrap_err(), Unmatched::Extra);
        let mut nowhere = j.clone();
        for c in &mut nowhere.calls {
            c.stop_ref = "ch:1:sloid:999999".into();
        }
        assert_eq!(first(&m, &tt, &nowhere).unwrap_err(), Unmatched::NoStops);
        let mut noday = j.clone();
        noday.operating_day.clear();
        assert_eq!(first(&m, &tt, &noday).unwrap_err(), Unmatched::BadDay);
    }

    #[test]
    fn diverted_run_flags_scheduled_stops_as_extra() {
        // Seen at TL Lausanne: on a diversion every remaining stop is sent as
        // ExtraCall although the timetable has it, and the skipped stops are
        // sent cancelled.
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        for c in &mut j.calls {
            c.extra_call = true;
        }
        let mut gone = call("ch:1:sloid:4242", "2026-11-20T22:50:00", "2026-11-20T22:51:00");
        gone.cancelled = true;
        j.calls.insert(2, gone);
        let got = first(&m, &tt, &j).unwrap();
        assert_eq!((got.trip, got.method), (ids.ic, MatchMethod::JourneyId));
        assert_eq!((got.calls, got.aligned, got.on_schedule), (5, 4, 4));
        assert_eq!(got.live.dep_delay, vec![72, 270, 60, 60]);

        // A real extra call at a station the trip also serves later, at
        // another time, is not mistaken for the scheduled stop.
        let mut j = ic733();
        let mut extra = call("ch:1:sloid:3000", "2026-11-20T22:00:00", "2026-11-20T22:01:00");
        extra.extra_call = true;
        extra.expected_dep = t("2026-11-20T22:31:00");
        j.calls.insert(1, extra);
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!((got.calls, got.aligned), (5, 4));
        assert_eq!(got.live.dep_delay, vec![72, 270, 60, 60]);
    }

    #[test]
    fn implausible_times_are_dropped() {
        let (tt, _) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        // A forecast a day early and a stale "8 h late" one.
        j.calls[2].expected_arr = t("2026-11-19T23:26:00");
        j.calls[2].expected_dep = t("2026-11-21T07:32:00");
        j.calls[1].actual_dep = None;
        j.calls[1].actual_arr = t("2026-11-20T15:00:00");
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.implausible, 3);
        // Only Genève's measured departure is left; it is carried forward.
        assert_eq!(got.live.dep_delay, vec![72, 72, 72, 72]);
        assert_eq!(got.live.arr_delay, vec![0, 72, 72, 72]);
        assert_eq!(got.live.observed_pos, 0);

        // 2.5 h late is rare but real.
        j.calls[2].expected_dep = t("2026-11-21T02:02:00");
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.live.dep_delay[2], 9000);
    }

    #[test]
    fn fallback_when_the_run_starts_before_the_timetable_does() {
        // Seen at TPG: the live run starts at a stop across the border that
        // the static trip does not have.
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let j = RtJourney {
            journey_ref: "ch:1:ServiceJourney:881:1".into(),
            operating_day: "2026-11-20".into(),
            line_name: "101".into(),
            calls: vec![
                call("ch:1:sloid:76646:0:3", "", "2026-11-20T22:20:00"),
                call("ch:1:sloid:7000", "2026-11-20T22:25:00", "2026-11-20T22:25:00"),
                call("ch:1:sloid:76646", "2026-11-20T22:30:00", "2026-11-20T22:30:00"),
                call("ch:1:sloid:90002", "2026-11-20T22:34:00", "2026-11-20T22:34:00"),
                call("8590003", "2026-11-20T22:45:00", "2026-11-20T22:45:30"),
                call("ch:1:sloid:999999", "2026-11-20T22:50:00", ""),
            ],
            ..Default::default()
        };
        // 3 of the 5 known calls fit: below the 80 % bar.
        assert_eq!(first(&m, &tt, &j).unwrap_err(), Unmatched::NotFound);
        let lenient = Matcher::with_options(&tt, MatchOptions { fallback_min_share: 0.6, ..Default::default() });
        let got = first(&lenient, &tt, &j).unwrap();
        assert_eq!((got.trip, got.method, got.on_schedule), (ids.bus, MatchMethod::Fallback, 3));
    }

    #[test]
    fn a_measured_time_is_never_moved() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        // Left Genève 30 s early: earlier than the (timetable) arrival there.
        j.calls[0].actual_dep = t("2026-11-20T21:41:30");
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!(got.trip, ids.ic);
        assert_eq!(got.live.dep_delay[0], -30, "kept as measured, not raised to the timetable");
        assert_eq!(got.reported[0] & REPORTED_DEP, REPORTED_DEP);
        assert_eq!(got.live.first_live, 0);
    }

    #[test]
    fn vehicle_at_a_stop_is_reported_twice() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        // Lausanne: arrival recorded, departure still estimated, same visit number.
        for (i, c) in j.calls.iter_mut().enumerate() {
            c.order = i as u16 + 1;
        }
        let mut est = j.calls[1].clone();
        j.calls[1].actual_dep = None;
        est.recorded = false;
        est.actual_arr = None;
        est.actual_dep = None;
        est.expected_dep = t("2026-11-20T22:23:00");
        est.platform = "6".into();
        j.calls.insert(2, est);
        let got = first(&m, &tt, &j).ok().unwrap();
        assert_eq!((got.trip, got.calls, got.aligned), (ids.ic, 4, 4));
        assert_eq!(got.live.arr_delay[1], 180);
        assert_eq!(got.live.dep_delay[1], 180);
        assert_eq!(got.live.observed_pos, 1);
        assert_eq!(got.live.observed_kind, kante_core::OBSERVED_ARR, "arrived, not yet left");
        assert_eq!(got.platform_changes, vec![(1, "5".to_string(), "6".to_string())]);
        assert!(merge_split_calls(&ic733().calls).is_none());
    }

    #[test]
    fn overnight_operating_day() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        // 00:25 on Saturday's calendar, operating day Friday (24:25).
        let mut j = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:night".into(),
            operating_day: "2026-11-20".into(),
            line_name: "M1".into(),
            calls: vec![call("ch:1:sloid:76646:0:3", "", "2026-11-21T00:25:00"), call("ch:1:sloid:90002", "2026-11-21T00:31:00", "")],
            ..Default::default()
        };
        j.calls[1].expected_arr = t("2026-11-21T00:33:00");
        let got = first(&m, &tt, &j).unwrap();
        assert_eq!((got.trip, got.date, got.method), (ids.night, day("2026-11-20"), MatchMethod::JourneyId));
        assert_eq!(got.live.arr_delay, vec![0, 120]);

        // A feed that stamps the calendar date instead still lands on Friday's trip.
        j.operating_day = "2026-11-21".into();
        let got = first(&m, &tt, &j).unwrap();
        assert_eq!((got.trip, got.date), (ids.night, day("2026-11-20")));

        // And so does the fallback when the id is unknown.
        j.journey_ref = "ch:1:ServiceJourney:801:1-2".into();
        let got = first(&m, &tt, &j).unwrap();
        assert_eq!((got.trip, got.date, got.method), (ids.night, day("2026-11-20"), MatchMethod::Fallback));
    }

    #[test]
    fn gtfs_rt_delays_skips_and_changed_stop() {
        use crate::gtfsrt::enc::*;
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut feed = header(1_795_211_721, "test");
        feed.extend(entity(
            "e1",
            &[s(1, "ic733.fri"), s(2, "21:42:00"), s(3, "20261120"), i(4, 0), s(8, "ch:1:sjyid:100001:733-001")],
            &[
                stu(1, "ch:1:sloid:1008:3:4", None, Some(66), 0),
                stu(2, "ch:1:sloid:1120:3:5", Some(-30), Some(72), 1),
                // Track 5 instead of 7, reported as another stop id; sequence numbers have a gap.
                stu(5, "ch:1:sloid:7000:3:5", Some(120), Some(180), 0),
                stu(6, "ch:1:sloid:3000:501:33", Some(96), None, 0),
            ],
        ));
        feed.extend(entity("e2", &[s(1, "bus101.2"), s(3, "20261120"), i(4, 3)], &[]));
        feed.extend(entity("e3", &[s(1, "ojp:added:1"), s(3, "20261120"), i(4, 1)], &[stu(1, "ch:1:sloid:7000:3:5", None, Some(0), 0)]));
        feed.extend(entity("e4", &[s(1, "bus101.1"), s(3, "20261122"), i(4, 0)], &[stu(1, "ch:1:sloid:76646:0:1", None, Some(60), 0)]));
        let mut js = Vec::new();
        crate::parse_gtfs_rt(&feed, |j| js.push(j)).unwrap();

        let got = first(&m, &tt, &js[0]).unwrap();
        assert_eq!((got.trip, got.date, got.method), (ids.ic, day("2026-11-20"), MatchMethod::TripId));
        let l = &got.live;
        assert_eq!(l.skipped, vec![false, true, false, false]);
        // Zürich reports only its arrival (96 s); that is the newest knowledge there.
        assert_eq!(l.dep_delay, vec![66, 66, 180, 96]);
        assert_eq!(l.arr_delay, vec![0, 66, 120, 96]);
        assert_eq!(l.quay, vec![NONE, NONE, ids.bern5, NONE]);
        assert_eq!(got.platform_changes, vec![(2, "7".to_string(), "5".to_string())]);
        assert_eq!((l.observed_pos, l.updated_at), (-1, 1_795_211_721));

        let got = first(&m, &tt, &js[1]).unwrap();
        assert_eq!((got.trip, got.live.cancelled), (ids.bus + 1, true));
        assert_eq!(first(&m, &tt, &js[2]).unwrap_err(), Unmatched::Extra);
        // Known trip id, but the trip does not run on the stated day.
        assert!(first(&m, &tt, &js[3]).ok().is_none());
    }

    #[test]
    fn reference_resolution() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let bern = tt.stops[ids.bern7 as usize].station;
        for r in ["ch:1:sloid:7000:4:7", "ch:1:sloid:7000", "CH:1:SLOID:7000:99:99", "8507000", "ch:1:ScheduledStopPoint:8507000", "ch:1:sloid:7000:7:12_gen:ch:1:sloid:7000:7:12_pf:12A-C"] {
            assert_eq!(m.station_of_ref(&tt, 0, r), Some(bern), "{r}");
        }
        assert_eq!(m.station_of_ref(&tt, 0, "ch:1:sloid:76646::9"), Some(tt.stops[ids.bay_a as usize].station));
        for r in ["", "ch:1:sloid:", "ch:1:sloid:123456", "Bern", "ch:1:Line:11:IC1x"] {
            assert_eq!(m.station_of_ref(&tt, 0, r), None, "{r}");
        }
        assert_eq!(m.stops_of_ref(&tt, 0, "ch:1:sloid:7000:7:12"), vec![ids.bern12ac, ids.bern12df]);
        let mut sj_got: Vec<_> = m.trips_of_journey(&tt, 0, "ch:1:sjyid:100001:733-001").collect();
        sj_got.sort_unstable();
        assert_eq!(sj_got, vec![ids.ic_sat, ids.ic]);
        assert_eq!(m.trip_of_id(&tt, 0, "m1.night"), Some(ids.night));
        assert_eq!(split_platform("12A-C"), ("12", "A-C"));
        assert_eq!(split_platform("2CD"), ("2", "CD"));
        assert_eq!(split_platform("41/42"), ("41/42", ""));
        assert_eq!(split_platform("B2"), ("B2", ""));
        assert_eq!(split_platform(" 7 "), ("7", ""));
    }

    #[test]
    fn an_extra_journey_keeps_to_the_order_of_time() {
        let (tt, _) = bern();
        let m = Matcher::new(&tt);
        let mut j = ic733();
        j.journey_ref = "ch:1:sjyid:100001:extra-1".into();
        j.extra = true;
        // Lausanne measured 35 minutes before its aimed time (another run), Bern forecast before Lausanne left
        j.calls[1].actual_arr = t("2026-11-20T21:43:00");
        j.calls[1].actual_dep = t("2026-11-20T22:21:00");
        j.calls[2].expected_arr = t("2026-11-20T22:15:00");
        let e = m.extra_trip(&tt, 0, &j).unwrap();
        assert_eq!(e.calls[1].arr, t("2026-11-20T22:18:00"), "the aimed time, not another run's");
        assert_eq!((e.observed_pos, e.observed_kind), (1, kante_core::OBSERVED_DEP), "measured: the departure, not the arrival");
        let times: Vec<i64> = e.calls.iter().flat_map(|c| [c.arr, c.dep]).flatten().collect();
        assert!(times.windows(2).all(|w| w[0] <= w[1]), "{times:?}");
    }
}
