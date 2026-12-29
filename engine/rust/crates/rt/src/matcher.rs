//! Joining live journeys to the static timetable (`Matcher`) and building immutable query-time overlays (`snapshot`).

use crate::model::{RtCall, RtJourney};
use kante_core::time::{self, Date};
use kante_core::util::Fnv;
use kante_core::{ExtraCall, ExtraTrip, Mode, Precision, StationIdx, StopIdx, Timetable, TripIdx, TripLive, NONE};
use std::collections::HashMap;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum MatchMethod {
    TripId,
    JourneyId,
    Fallback,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Unmatched {
    BadDay,
    Extra,
    NoStops,
    IdDoesNotFit,
    NotFound,
}
#[derive(Clone, Debug)]
pub struct MatchedTrip {
    pub date: Date,
    pub trip: TripIdx,
    pub live: TripLive,
    pub platform_changes: Vec<(u16, String, String)>,
    pub method: MatchMethod,
    pub calls: u16,
    pub aligned: u16,
    pub on_schedule: u16,
    pub implausible: u16,
    pub own_timestamp: bool,
    pub first_reported: u16,
    pub reported: Vec<u8>,
}
impl MatchedTrip {
    /// Every time it reported was dropped as implausible and it says nothing else: no live data, not a trip on time.
    pub fn all_dropped(&self) -> bool {
        self.implausible > 0
            && !self.live.cancelled
            && self.reported.iter().all(|&r| r == 0)
            && !self.live.has_quay_changes()
    }
}
pub const REPORTED_ARR: u8 = 1;
pub const REPORTED_DEP: u8 = 2;
pub const REPORTED_SKIP: u8 = 4;
#[derive(Clone, Copy, Debug)]
pub struct MatchOptions {
    pub time_tolerance: i64,
    pub max_time_offset: i64,
    pub fallback_min_share: f32,
    pub max_delay: i32,
    pub max_early: i32,
    pub max_early_vs_plan: i32,
    pub trust_stop_refs: bool,
}
impl Default for MatchOptions {
    fn default() -> Self {
        Self {
            time_tolerance: 90,
            max_time_offset: 1800,
            fallback_min_share: 0.8,
            max_delay: 3 * 3600,
            max_early: kante_core::live::MAX_EARLY,
            max_early_vs_plan: 600,
            trust_stop_refs: true,
        }
    }
}
#[inline]
fn hash32(s: &str) -> u32 {
    let h = Fnv::bytes_ci(s);
    (h ^ (h >> 32)) as u32
}
#[derive(Default)]
struct StrIndex(Vec<(u32, u32)>);
impl StrIndex {
    fn build(mut entries: Vec<(u32, u32)>) -> Self {
        entries.sort_unstable();
        entries.dedup();
        StrIndex(entries)
    }
    #[inline]
    fn candidates(&self, key: &str) -> impl Iterator<Item = u32> + '_ {
        let h = hash32(key);
        let lo = self.0.partition_point(|e| e.0 < h);
        self.0[lo..].iter().take_while(move |e| e.0 == h).map(|e| e.1)
    }
}
fn parse_u32_len(s: &str) -> Option<u32> {
    ((1..=9).contains(&s.len()) && s.bytes().all(|c| c.is_ascii_digit())).then(|| s.parse().ok()).flatten()
}
fn sloid_number(s: &str) -> Option<u32> {
    const P: &[u8] = b"ch:1:sloid:";
    let b = s.as_bytes();
    if b.len() <= P.len() || !b[..P.len()].eq_ignore_ascii_case(P) {
        return None;
    }
    let d = &s[P.len()..];
    parse_u32_len(&d[..d.bytes().position(|c| !c.is_ascii_digit()).unwrap_or(d.len())])
}
fn trailing_number(s: &str) -> Option<u32> {
    parse_u32_len(s.rsplit(':').next()?)
}
#[inline]
fn eq_label(a: &str, b: &str) -> bool {
    a.trim().eq_ignore_ascii_case(b.trim())
}
fn norm_line(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_lowercase).collect()
}
fn norm_label(s: &str) -> String {
    let n = norm_line(s);
    ["kante", "gleis", "steig", "perron", "quai", "voie", "binario", "platform"]
        .into_iter()
        .find_map(|w| n.strip_prefix(w).filter(|r| !r.is_empty()).map(str::to_string))
        .unwrap_or(n)
}
fn same_platform(a: &str, b: &str) -> bool {
    let (a, b) = (norm_label(a), norm_label(b));
    a == b || (!a.is_empty() && !b.is_empty() && (a.split('/').any(|p| p == b) || b.split('/').any(|p| p == a)))
}
fn split_platform(name: &str) -> (&str, &str) {
    let name = name.trim();
    let d = name.bytes().take_while(u8::is_ascii_digit).count();
    let rest = &name[d..];
    if d > 0 && !rest.is_empty() && rest.bytes().all(|c| c.is_ascii_uppercase() || c == b'-') {
        (&name[..d], rest)
    } else {
        (name, "")
    }
}
fn planned_text(tt: &Timetable, s: StopIdx) -> String {
    format!("{}{}", tt.stops[s as usize].label, tt.stops[s as usize].sectors)
}
fn merge_split_calls(calls: &[RtCall]) -> Option<Vec<RtCall>> {
    let split = |a: &RtCall, b: &RtCall| a.recorded && !b.recorded && a.order == b.order && a.stop_ref == b.stop_ref;
    if !calls.windows(2).any(|w| split(&w[0], &w[1])) {
        return None;
    }
    let mut out = Vec::with_capacity(calls.len());
    for c in calls {
        match out.last_mut() {
            Some(p) if split(p, c) => {
                (p.aimed_arr, p.expected_arr, p.actual_arr) =
                    (p.aimed_arr.or(c.aimed_arr), p.expected_arr.or(c.expected_arr), p.actual_arr.or(c.actual_arr));
                (p.aimed_dep, p.expected_dep, p.actual_dep) =
                    (p.aimed_dep.or(c.aimed_dep), p.expected_dep.or(c.expected_dep), p.actual_dep.or(c.actual_dep));
                if !c.platform.is_empty() {
                    p.platform = c.platform.clone();
                }
                if p.arr_platform.is_empty() {
                    p.arr_platform = c.arr_platform.clone();
                }
                if !c.quay_ref.is_empty() {
                    p.quay_ref = c.quay_ref.clone();
                }
                (p.cancelled, p.extra_call) = (p.cancelled | c.cancelled, p.extra_call | c.extra_call);
            }
            _ => out.push(c.clone()),
        }
    }
    Some(out)
}
#[derive(Clone, Copy)]
struct CallInfo {
    station: StationIdx,
    aimed: i64,
    aimed_is_dep: bool,
    extra: bool,
}
#[derive(Clone, Copy, Debug)]
struct Reported {
    t: i64,
    measured: bool,
    plan: i64,
}
const FROZEN_MIN_HOP_S: i64 = 60;
const FROZEN_MAX_S: i64 = 10;
fn drop_frozen(rep: &mut [[Option<Reported>; 2]]) -> u16 {
    let (mut dropped, mut last) = (0, None::<(Reported, usize)>);
    for (p, slot) in rep.iter_mut().enumerate() {
        for k in 0..2 {
            let Some(r) = slot[k] else { continue };
            if let Some((l, lp)) = last {
                if lp < p
                    && (k == 0 || slot[0].is_none())
                    && r.plan - l.plan >= FROZEN_MIN_HOP_S
                    && r.t - l.t < FROZEN_MAX_S
                {
                    (slot[k], dropped) = (None, dropped + 1);
                    continue;
                }
                if r.t - l.t < FROZEN_MAX_S {
                    continue;
                }
            }
            last = Some((r, p));
        }
    }
    dropped
}
#[derive(Clone, Copy, Default, PartialEq, PartialOrd)]
struct Score {
    on_schedule: u32,
    aligned: u32,
}
struct Candidate {
    trip: TripIdx,
    date: Date,
    score: Score,
    pos_call: Vec<u32>,
}
pub struct Matcher {
    sjyid: StrIndex,
    trip_id: StrIndex,
    stop_ref: StrIndex,
    sloid_station: HashMap<u32, StationIdx>,
    didok_station: HashMap<u32, StationIdx>,
    pub options: MatchOptions,
}
impl Matcher {
    pub fn new(tt: &Timetable) -> Self {
        Self::with_options(tt, MatchOptions::default())
    }
    pub fn with_options(tt: &Timetable, options: MatchOptions) -> Self {
        let (mut sj, mut ti) = (Vec::with_capacity(tt.trips.len()), Vec::with_capacity(tt.trips.len()));
        for (i, t) in tt.trips.iter().enumerate() {
            let (s, g) = (tt.str(t.sjyid), tt.str(t.gtfs_id));
            if !s.is_empty() {
                sj.push((hash32(s), i as u32));
            }
            if !g.is_empty() {
                ti.push((hash32(g), i as u32));
            }
        }
        let (mut sr, mut sloid_station, mut didok_station) =
            (Vec::with_capacity(tt.stops.len() * 2), HashMap::new(), HashMap::new());
        for (i, st) in tt.stations.iter().enumerate().filter(|(_, st)| st.didok != 0) {
            didok_station.entry(st.didok).or_insert(i as StationIdx);
        }
        for (i, s) in tt.stops.iter().enumerate() {
            if !s.sloid.is_empty() {
                sr.push((hash32(&s.sloid), i as u32));
                if let Some(n) = sloid_number(&s.sloid) {
                    sloid_station.entry(n).or_insert(s.station);
                } else if let Some(n) = trailing_number(&s.sloid) {
                    didok_station.entry(n).or_insert(s.station);
                }
            }
            if !s.gtfs_id.is_empty() && s.gtfs_id != s.sloid {
                sr.push((hash32(&s.gtfs_id), i as u32));
            }
        }
        Matcher {
            sjyid: StrIndex::build(sj),
            trip_id: StrIndex::build(ti),
            stop_ref: StrIndex::build(sr),
            sloid_station,
            didok_station,
            options,
        }
    }
    pub fn stops_of_ref<'a>(&'a self, tt: &'a Timetable, r: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        self.stop_ref.candidates(r).filter(move |&s| {
            tt.stops[s as usize].sloid.eq_ignore_ascii_case(r) || tt.stops[s as usize].gtfs_id.eq_ignore_ascii_case(r)
        })
    }
    pub fn station_of_ref(&self, tt: &Timetable, r: &str) -> Option<StationIdx> {
        if r.is_empty() {
            return None;
        }
        if let Some(s) = self.stops_of_ref(tt, r).next() {
            return Some(tt.stops[s as usize].station);
        }
        if let Some(n) = sloid_number(r) {
            return self.sloid_station.get(&n).or_else(|| self.didok_station.get(&(8_500_000 + n))).copied();
        }
        self.didok_station.get(&trailing_number(r)?).copied()
    }
    pub fn trips_of_journey<'a>(
        &'a self,
        tt: &'a Timetable,
        journey_ref: &'a str,
    ) -> impl Iterator<Item = TripIdx> + 'a {
        self.sjyid
            .candidates(journey_ref)
            .filter(move |&t| tt.str(tt.trips[t as usize].sjyid).eq_ignore_ascii_case(journey_ref))
    }
    pub fn trip_of_gtfs_id(&self, tt: &Timetable, trip_id: &str) -> Option<TripIdx> {
        self.trip_id.candidates(trip_id).find(|&t| tt.trip_gtfs_id(t).eq_ignore_ascii_case(trip_id))
    }
    fn align(&self, tt: &Timetable, trip: TripIdx, date: Date, calls: &[CallInfo]) -> Candidate {
        let stops = tt.pattern_stops(tt.trips[trip as usize].pattern);
        let (times, base, n) = (tt.trip_times(trip), time::service_day_start_unix(date), stops.len());
        let station = |p: usize| tt.stops[stops[p] as usize].station;
        let diff = |p: usize, c: &CallInfo| (base + times.get(2 * p + c.aimed_is_dep as usize) as i64 - c.aimed).abs();
        let (mut call_pos, mut score, mut cursor) = (vec![u32::MAX; calls.len()], Score::default(), 0usize);
        for (ci, c) in calls.iter().enumerate() {
            if c.station != NONE && !(c.extra && c.aimed == 0) {
                if let Some(p) = (cursor..n)
                    .find(|&p| station(p) == c.station && (c.aimed == 0 || diff(p, c) <= self.options.time_tolerance))
                {
                    (call_pos[ci], cursor, score.aligned, score.on_schedule) =
                        (p as u32, p + 1, score.aligned + 1, score.on_schedule + (c.aimed != 0) as u32);
                }
            }
        }
        if (score.aligned as usize) < calls.len() {
            let (mut next, mut hi, mut lo) = (vec![n; calls.len()], n, 0usize);
            for ci in (0..calls.len()).rev() {
                next[ci] = hi;
                if call_pos[ci] != u32::MAX {
                    hi = call_pos[ci] as usize;
                }
            }
            for (ci, c) in calls.iter().enumerate() {
                if call_pos[ci] != u32::MAX {
                    lo = call_pos[ci] as usize + 1;
                } else if c.station != NONE && !c.extra && c.aimed != 0 {
                    if let Some((_, p)) = (lo..next[ci])
                        .filter(|&p| station(p) == c.station)
                        .map(|p| (diff(p, c), p))
                        .min()
                        .filter(|&(d, _)| d <= self.options.max_time_offset)
                    {
                        (call_pos[ci], lo, score.aligned) = (p as u32, p + 1, score.aligned + 1);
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
    fn call_infos(&self, tt: &Timetable, rt_calls: &[RtCall]) -> Vec<CallInfo> {
        rt_calls
            .iter()
            .map(|c| {
                let (aimed, aimed_is_dep) = match (c.aimed_dep, c.aimed_arr) {
                    (Some(t), _) => (t, true),
                    (None, Some(t)) => (t, false),
                    _ => (0, true),
                };
                CallInfo {
                    station: self.station_of_ref(tt, &c.stop_ref).unwrap_or(NONE),
                    aimed,
                    aimed_is_dep,
                    extra: c.extra_call,
                }
            })
            .collect()
    }
    fn fallback_candidates(&self, tt: &Timetable, calls: &[CallInfo], anchor: usize, out: &mut Vec<(TripIdx, Date)>) {
        let (c, tol, day) =
            (&calls[anchor], self.options.time_tolerance as i32, time::from_unix(calls[anchor].aimed).0);
        for date in [day, day - 1].into_iter().filter(|&d| d >= tt.start_date && d <= tt.end_date()) {
            let secs = (c.aimed - time::service_day_start_unix(date)) as i32;
            for &(pat, pos) in tt.stations[c.station as usize].stops.iter().flat_map(|&s| tt.stop_patterns(s)) {
                let (p, col) = (&tt.patterns[pat as usize], 2 * pos as usize + c.aimed_is_dep as usize);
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
                for k in (lo..p.n_trips as usize).take_while(|&k| at(k) <= secs + tol) {
                    let t = p.trips_off + k as u32;
                    if tt.trip_active(t, date) {
                        out.push((t, date));
                    }
                }
            }
        }
    }
    pub fn apply(&self, tt: &Timetable, j: &RtJourney) -> Option<MatchedTrip> {
        self.explain(tt, j).ok()
    }
    pub fn explain(&self, tt: &Timetable, j: &RtJourney) -> Result<MatchedTrip, Unmatched> {
        let day = time::parse_date(&j.operating_day)
            .filter(|&d| d >= tt.start_date - 1 && d <= tt.end_date() + 1)
            .ok_or(Unmatched::BadDay)?;
        let merged = merge_split_calls(&j.calls);
        let rt_calls: &[RtCall] = merged.as_deref().unwrap_or(&j.calls);
        let calls = self.call_infos(tt, rt_calls);
        let (n_calls, n_known, has_times) = (
            calls.len() as u32,
            calls.iter().filter(|c| !c.extra && c.station != NONE).count() as u32,
            calls.iter().any(|c| c.aimed != 0),
        );
        let done = |cand: &Candidate, method| Ok(self.overlay(tt, j, rt_calls, cand, method, n_calls));
        if !j.trip_id.is_empty() {
            if let Some(t) = self.trip_of_gtfs_id(tt, &j.trip_id).filter(|&t| tt.trip_active(t, day)) {
                let cand = self.align(tt, t, day, &calls);
                if n_calls == 0 || cand.score.aligned > 0 {
                    return done(&cand, MatchMethod::TripId);
                }
            }
        }
        let mut id_known = false;
        if !j.journey_ref.is_empty() && (has_times || !j.extra) {
            let (mut best, mut on_day) = (None::<Candidate>, (0u32, NONE));
            for t in self.trips_of_journey(tt, &j.journey_ref) {
                id_known = true;
                for date in [day, day - 1, day + 1].into_iter().filter(|&d| tt.trip_active(t, d)) {
                    if date == day {
                        on_day = (on_day.0 + 1, t);
                    }
                    let cand = self.align(tt, t, date, &calls);
                    if best.as_ref().is_none_or(|b| cand.score > b.score) {
                        best = Some(cand);
                    }
                }
            }
            if let Some(b) = best {
                if if has_times { b.score.on_schedule > 0 } else { b.score.aligned > 0 } {
                    return done(&b, MatchMethod::JourneyId);
                }
                if n_known == 0 && on_day.0 == 1 {
                    return done(&self.align(tt, on_day.1, day, &calls), MatchMethod::JourneyId);
                }
            }
        }
        if j.extra {
            return Err(Unmatched::Extra);
        }
        if n_known == 0 && n_calls > 0 && !id_known {
            return Err(Unmatched::NoStops);
        }
        if has_times && n_known >= 2 {
            let idx: Vec<_> = (0..calls.len())
                .filter(|&i| !calls[i].extra && calls[i].station != NONE && calls[i].aimed != 0)
                .collect();
            let (line, need, mut pairs) = (
                norm_line(&j.line_name),
                ((n_known as f32 * self.options.fallback_min_share).ceil() as u32).max(2),
                Vec::new(),
            );
            for anchor in
                [idx.first().copied(), idx.last().copied(), idx.get(idx.len() / 2).copied()].into_iter().flatten()
            {
                pairs.clear();
                self.fallback_candidates(tt, &calls, anchor, &mut pairs);
                pairs.sort_unstable();
                pairs.dedup();
                let mut best: Option<(bool, Candidate)> = None;
                for &(t, date) in &pairs {
                    let cand = self.align(tt, t, date, &calls);
                    let same_line = !line.is_empty() && norm_line(&tt.trip_line(t).name) == line;
                    let n_stops = tt.patterns[tt.trips[t as usize].pattern as usize].n_stops as u32;
                    if cand.score.on_schedule >= need
                        && (same_line || (cand.score.on_schedule >= n_known && n_stops == cand.score.on_schedule))
                        && best.as_ref().is_none_or(|(l, b)| (same_line, cand.score) > (*l, b.score))
                    {
                        best = Some((same_line, cand));
                    }
                }
                if let Some((_, b)) = best {
                    return done(&b, MatchMethod::Fallback);
                }
            }
        }
        Err(if id_known { Unmatched::IdDoesNotFit } else { Unmatched::NotFound })
    }
    pub fn extra_trip(&self, tt: &Timetable, j: &RtJourney) -> Option<ExtraTrip> {
        if j.journey_ref.is_empty() {
            return None;
        }
        let (date, merged) = (time::parse_date(&j.operating_day)?, merge_split_calls(&j.calls));
        let (mut calls, mut observed_pos, mut observed_kind, max_early) =
            (Vec::new(), -1i16, 0u8, self.options.max_early_vs_plan as i64);
        for c in merged.as_deref().unwrap_or(&j.calls) {
            let Some(station) = self.station_of_ref(tt, &c.stop_ref) else { continue };
            let first = *tt.stations[station as usize].stops.first()?;
            let stop = (!c.quay_ref.is_empty())
                .then(|| self.stops_of_ref(tt, &c.quay_ref).next())
                .flatten()
                .or_else(|| self.stops_of_ref(tt, &c.stop_ref).next())
                .or_else(|| {
                    (!c.platform.is_empty()).then(|| self.stop_by_label(tt, station, first, &c.platform)).flatten()
                })
                .filter(|&s| tt.stops[s as usize].station == station)
                .unwrap_or(first);
            let fits = |t: Option<i64>, aimed: Option<i64>| t.filter(|&t| aimed.is_none_or(|a| t - a >= -max_early));
            let (actual_arr, actual_dep) = (fits(c.actual_arr, c.aimed_arr), fits(c.actual_dep, c.aimed_dep));
            let kind = (actual_arr.is_some() as u8 * kante_core::OBSERVED_ARR)
                | (actual_dep.is_some() as u8 * kante_core::OBSERVED_DEP);
            if kind != 0 && !c.cancelled {
                (observed_pos, observed_kind) = (calls.len() as i16, kind);
            }
            calls.push(ExtraCall {
                station,
                stop,
                platform: c.platform.clone(),
                aimed_arr: c.aimed_arr,
                aimed_dep: c.aimed_dep,
                skipped: c.cancelled,
                arr: actual_arr.or(fits(c.expected_arr, c.aimed_arr)).or(c.aimed_arr),
                dep: actual_dep.or(fits(c.expected_dep, c.aimed_dep)).or(c.aimed_dep),
            });
        }
        if calls.len() < 2 {
            return None;
        }
        let mut prev = i64::MIN;
        for t in calls.iter_mut().flat_map(|c| [&mut c.arr, &mut c.dep]).flatten() {
            *t = (*t).max(prev);
            prev = *t;
        }
        let headsign = if !j.destination.is_empty() {
            j.destination.clone()
        } else {
            tt.stations[calls.last()?.station as usize].name.clone()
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
            inaccurate: j.prediction_inaccurate,
            congestion: j.in_congestion,
        })
    }
    fn stop_by_label(&self, tt: &Timetable, station: StationIdx, planned: StopIdx, name: &str) -> Option<StopIdx> {
        let ((label, sectors), modes, mut best) =
            (split_platform(name), tt.stops[planned as usize].modes, None::<(u32, StopIdx)>);
        for &s in &tt.stations[station as usize].stops {
            let st = &tt.stops[s as usize];
            if st.label.is_empty() {
                continue;
            }
            let (whole, split) =
                (same_platform(&st.label, name) && st.sectors.is_empty(), same_platform(&st.label, label));
            if !whole && !split {
                continue;
            }
            let rank =
                ((norm_label(&st.label) == norm_label(name) || norm_label(&st.label) == norm_label(label)) as u32 * 8)
                    + ((whole || eq_label(&st.sectors, sectors)) as u32 * 4)
                    + ((modes == 0 || st.modes & modes != 0) as u32 * 2)
                    + (st.precision == Precision::Edge) as u32;
            if best.is_none_or(|(r, _)| rank > r) {
                best = Some((rank, s));
            }
        }
        best.map(|(_, s)| s)
    }
    fn platform_change(&self, tt: &Timetable, planned: StopIdx, c: &RtCall) -> Option<(StopIdx, String, String)> {
        let (ps, name, r) = (
            &tt.stops[planned as usize],
            c.platform.trim(),
            if c.quay_ref.is_empty() { c.stop_ref.as_str() } else { c.quay_ref.as_str() },
        );
        let (mut confirmed, mut other) = (false, None);
        for s in self.stops_of_ref(tt, r) {
            let st = &tt.stops[s as usize];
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
            return (ps.label.is_empty() && !name.is_empty()).then(|| (NONE, String::new(), name.into()));
        }
        if let Some(s) =
            other.filter(|_| self.options.trust_stop_refs || !(name.is_empty() && ps.precision != Precision::Station))
        {
            let st = &tt.stops[s as usize];
            if !ps.label.is_empty() && same_platform(&st.label, &ps.label) && eq_label(&st.sectors, &ps.sectors) {
                return None;
            }
            return Some((
                s,
                planned_text(tt, planned),
                if name.is_empty() { planned_text(tt, s) } else { name.into() },
            ));
        }
        if name.is_empty() {
            return None;
        }
        let (label, sectors) = split_platform(name);
        let same_track = !ps.label.is_empty() && (same_platform(&ps.label, name) || same_platform(&ps.label, label));
        if same_track
            && (sectors.is_empty()
                || ps.sectors.is_empty()
                || eq_label(&ps.sectors, sectors)
                || same_platform(&ps.label, name))
        {
            return None;
        }
        let found = self.stop_by_label(tt, ps.station, planned, name).filter(|&s| s != planned);
        if same_track {
            return Some((
                found.filter(|&s| eq_label(&tt.stops[s as usize].sectors, sectors))?,
                planned_text(tt, planned),
                name.into(),
            ));
        }
        Some((found.unwrap_or(NONE), planned_text(tt, planned), name.into()))
    }
    fn overlay(
        &self,
        tt: &Timetable,
        j: &RtJourney,
        rt_calls: &[RtCall],
        cand: &Candidate,
        method: MatchMethod,
        n_calls: u32,
    ) -> MatchedTrip {
        let (trip, stops, times, base) = (
            cand.trip,
            tt.pattern_stops(tt.trips[cand.trip as usize].pattern),
            tt.trip_times(cand.trip),
            time::service_day_start_unix(cand.date),
        );
        let n = stops.len();
        let mut live = TripLive::with_stops(n);
        (live.cancelled, live.updated_at, live.inaccurate, live.congestion) =
            (j.cancelled, j.recorded_at, j.prediction_inaccurate, j.in_congestion);
        let (mut changes, mut implausible, plausible, max_early) =
            (Vec::new(), 0u16, -self.options.max_early..=self.options.max_delay, self.options.max_early_vs_plan as i64);
        let sched = |p: usize, k: usize| base + times.get(2 * p + k) as i64;
        let mut rep = vec![[None::<Reported>; 2]; n];
        for (p, &ci) in cand.pos_call.iter().enumerate() {
            if ci == u32::MAX {
                continue;
            }
            let c = &rt_calls[ci as usize];
            if c.cancelled {
                live.set_skipped(p, true);
            } else if !c.no_data {
                let mut take = |actual, expected, rel: Option<i32>, aimed: Option<i64>, sc: i64| {
                    let (t, measured) = match (actual, expected, rel) {
                        (Some(t), _, _) => (t, true),
                        (None, Some(t), _) => (t, false),
                        (None, None, Some(r)) => (sc + r as i64, false),
                        _ => return None,
                    };
                    let (d, plan) = ((t - sc).clamp(-1_000_000, 1_000_000) as i32, aimed.unwrap_or(sc));
                    if plausible.contains(&d) && t - plan >= -max_early {
                        Some(Reported { t, measured, plan })
                    } else {
                        (implausible += 1, None).1
                    }
                };
                rep[p] = [
                    take(c.actual_arr, c.expected_arr, c.arr_delay, c.aimed_arr, sched(p, 0)),
                    take(c.actual_dep, c.expected_dep, c.dep_delay, c.aimed_dep, sched(p, 1)),
                ];
            }
        }
        implausible += drop_frozen(&mut rep);
        let (mut carry, mut first_reported, mut reported, mut at, mut fixed) =
            (None::<i32>, u16::MAX, vec![0u8; n], vec![0i64; 2 * n], vec![false; 2 * n]);
        for (p, &[arr, dep]) in rep.iter().enumerate() {
            if arr.is_some() || dep.is_some() {
                if first_reported == u16::MAX {
                    first_reported = p as u16;
                }
                let kind = (arr.is_some_and(|r| r.measured) as u8 * kante_core::OBSERVED_ARR)
                    | (dep.is_some_and(|r| r.measured) as u8 * kante_core::OBSERVED_DEP);
                if kind != 0 {
                    (live.observed_pos, live.observed_kind) = (p as i16, kind);
                }
            }
            for (k, r) in [arr, dep].into_iter().enumerate() {
                let c = carry.map_or(0, |c| if k == 1 { c.max(0) } else { c }) as i64;
                at[2 * p + k] = r.map_or(sched(p, k) + c, |x| x.t);
                if let Some(x) = r {
                    carry = Some((x.t - sched(p, k)) as i32);
                }
                fixed[2 * p + k] = r.is_some();
            }
            reported[p] |= (arr.is_some() as u8 * REPORTED_ARR) | (dep.is_some() as u8 * REPORTED_DEP);
        }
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
            live.set_arr_delay(p, (at[2 * p] - sched(p, 0)) as i32);
            live.set_dep_delay(p, (at[2 * p + 1] - sched(p, 1)) as i32);
            if live.is_stop_skipped(p) {
                reported[p] |= REPORTED_SKIP;
            }
        }
        let moved = (0..first_reported.min(n as u16) as usize)
            .find(|&p| (p > 0 && live.arr_delay_at(p) != 0) || (p + 1 < n && live.dep_delay_at(p) != 0));
        live.first_live = match (moved, first_reported) {
            (Some(p), _) => p as i16,
            (None, u16::MAX) => -1,
            (None, f) => f as i16,
        };
        for (p, &ci) in cand.pos_call.iter().enumerate() {
            if ci != u32::MAX && !rt_calls[ci as usize].cancelled && !j.cancelled {
                if let Some((stop, planned, current)) = self.platform_change(tt, stops[p], &rt_calls[ci as usize]) {
                    if stop != NONE {
                        live.set_quay(p, stop);
                    }
                    if !same_platform(&planned, &current) {
                        changes.push((p as u16, planned, current));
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

/// Immutable live overlay queried by the router.
pub mod snapshot {
    use super::{MatchMethod, MatchedTrip, Matcher, REPORTED_ARR, REPORTED_DEP, REPORTED_SKIP};
    use crate::model::{FeedMeta, RtJourney};
    use anyhow::Result;
    use kante_core::time::{self, Date, Secs};
    use kante_core::{
        DelayBounds, DelayIndex, DerivedSlot, ExtraTrip, LiveView, Timetable, TripIdx, TripLive, NONE, OBSERVED_DEP,
        SOURCE_GTFS_RT, SOURCE_SIRI_ET,
    };
    use std::collections::HashMap;
    use std::hash::{BuildHasherDefault, Hasher};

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
            self.write_u32(v as u32);
        }
        #[inline]
        fn finish(&self) -> u64 {
            self.0 ^ (self.0 >> 29)
        }
    }
    type Key = (Date, TripIdx);
    type Map<V> = HashMap<Key, V, BuildHasherDefault<KeyHasher>>;
    pub const LATE_THRESHOLD: Secs = 900;
    #[derive(Default)]
    pub struct LiveSnapshot {
        trips: Map<TripLive>,
        changes: Map<Vec<(u16, String, String)>>,
        max_delay: Secs,
        late: Vec<(Date, TripIdx, Secs)>,
        common_max_delay: Secs,
        bounds: DelayIndex,
        extras: Vec<ExtraTrip>,
        extra_ids: HashMap<String, usize>,
        pub feeds: Vec<FeedMeta>,
        derived: DerivedSlot,
    }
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
        pub fn platform_changes(&self, date: Date, trip: TripIdx) -> &[(u16, String, String)] {
            self.changes.get(&(date, trip)).map_or(&[], Vec::as_slice)
        }
        pub fn late_trips(&self) -> &[(Date, TripIdx, Secs)] {
            &self.late
        }
        pub fn common_max_delay(&self) -> Secs {
            self.common_max_delay
        }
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
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum Merge {
        Added,
        Merged,
        Kept,
    }
    #[derive(Clone, Debug, Default, PartialEq, Eq)]
    pub struct MatchCounts {
        pub journeys: usize,
        pub by_trip_id: usize,
        pub by_journey_id: usize,
        pub by_fallback: usize,
        pub unmatched: usize,
        pub extras: usize,
    }
    impl MatchCounts {
        pub fn matched(&self) -> usize {
            self.by_trip_id + self.by_journey_id + self.by_fallback
        }
    }
    #[derive(Default)]
    pub struct LiveSnapshotBuilder {
        pub(crate) snap: LiveSnapshot,
        pub duplicates: usize,
        /// SIRI-ET is out of date and GTFS-RT is not: GTFS-RT's trips replace all but the measured stops and the platforms.
        pub gtfs_wins: bool,
    }
    fn delay_at(l: &TripLive, p: usize, k: usize) -> i32 {
        if k == 0 {
            l.arr_delay_at(p)
        } else {
            l.dep_delay_at(p)
        }
    }
    fn set_delay_at(l: &mut TripLive, p: usize, k: usize, v: i32) {
        if k == 0 {
            l.set_arr_delay(p, v);
        } else {
            l.set_dep_delay(p, v);
        }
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
        pub fn feed(&mut self, meta: FeedMeta) {
            self.snap.feeds.push(meta);
        }
        pub fn len(&self) -> usize {
            self.snap.trips.len()
        }
        pub fn is_empty(&self) -> bool {
            self.snap.trips.is_empty()
        }
        pub fn build(self) -> LiveSnapshot {
            self.finish(None)
        }
        pub fn build_indexed(self, tt: &Timetable) -> LiveSnapshot {
            self.finish(Some(tt))
        }
        fn insert_new(&mut self, key: Key, m: MatchedTrip) {
            if !m.platform_changes.is_empty() {
                self.snap.changes.insert(key, m.platform_changes);
            }
            self.snap.trips.insert(key, m.live);
        }
        pub fn push(&mut self, m: MatchedTrip) {
            if m.all_dropped() {
                return;
            }
            let key = (m.date, m.trip);
            if m.platform_changes.is_empty() {
                self.snap.changes.remove(&key);
            } else {
                self.snap.changes.insert(key, m.platform_changes);
            }
            self.duplicates += self.snap.trips.insert(key, m.live).is_some() as usize;
        }
        pub fn push_if_absent(&mut self, m: MatchedTrip) -> bool {
            if m.all_dropped() {
                return false;
            }
            let key = (m.date, m.trip);
            if self.snap.trips.contains_key(&key) {
                (self.duplicates += 1, false).1
            } else {
                (self.insert_new(key, m), true).1
            }
        }
        pub fn merge_forecasts(&mut self, tt: &Timetable, m: MatchedTrip) -> Merge {
            if m.all_dropped() {
                return Merge::Kept;
            }
            let wins = self.gtfs_wins;
            let key = (m.date, m.trip);
            let Some(old) = self.snap.trips.get_mut(&key) else { return (self.insert_new(key, m), Merge::Added).1 };
            self.duplicates += 1;
            let (new, n) = (&m.live, old.len());
            if (!wins && (!m.own_timestamp || new.updated_at <= old.updated_at))
                || new.len() != n
                || m.reported.len() != n
            {
                return Merge::Kept;
            }
            let revived = old.cancelled && !new.cancelled;
            if new.cancelled != old.cancelled {
                (old.cancelled, old.updated_at, old.sources) =
                    (new.cancelled, new.updated_at, old.sources | SOURCE_GTFS_RT);
                if !(wins && revived) {
                    return Merge::Merged;
                }
            }
            if old.cancelled {
                (old.updated_at, old.sources) = (new.updated_at, old.sources | SOURCE_GTFS_RT);
                return Merge::Kept;
            }
            if m.reported.iter().all(|&r| r == 0) {
                return if revived { Merge::Merged } else { Merge::Kept };
            }
            (old.updated_at, old.sources) = (new.updated_at, old.sources | SOURCE_GTFS_RT);
            let first_arr = (old.observed_pos + 1).max(0) as usize;
            let first_dep = if old.observed_pos >= 0 && old.observed_kind & OBSERVED_DEP == 0 {
                old.observed_pos as usize
            } else {
                first_arr
            };
            let (times, mut prev, mut changed) = (tt.trip_times(m.trip), None::<i64>, revived);
            // the first time the winning feed reports: its own times from there on, and none of the old forecasts before it later than it
            let f = m.first_reported as usize;
            let (own, cap) = if wins && f < n {
                let k = (m.reported[f] & REPORTED_ARR == 0) as usize;
                (2 * f + k, times.get(2 * f + k) as i64 + delay_at(new, f, k) as i64)
            } else {
                (usize::MAX, i64::MAX / 2)
            };
            for (p, &r) in m.reported.iter().enumerate().take(n) {
                for (k, first, bit) in [(0, first_arr, REPORTED_ARR), (1, first_dep, REPORTED_DEP)] {
                    let (sc, mut cur) = (times.get(2 * p + k) as i64, delay_at(old, p, k));
                    if p >= first {
                        let want = if r & bit != 0 || 2 * p + k >= own {
                            delay_at(new, p, k) as i64
                        } else {
                            (cur as i64).min(cap - sc)
                        };
                        let v = prev.map_or(want, |t| want.max(t - sc)) as i32;
                        if v != cur {
                            set_delay_at(old, p, k, v);
                            (cur, changed) = (v, true);
                        }
                    }
                    prev = Some(prev.map_or(sc + cur as i64, |t| t.max(sc + cur as i64)));
                }
                if p >= first_arr && r & REPORTED_SKIP != 0 {
                    changed |= !old.is_stop_skipped(p);
                    old.set_skipped(p, true);
                } else if wins && p >= first_arr && p >= f && old.is_stop_skipped(p) {
                    old.set_skipped(p, false);
                    changed = true;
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
        pub fn push_extra(&mut self, e: ExtraTrip) {
            if let Some(&i) = self.snap.extra_ids.get(&e.id) {
                self.snap.extras[i] = e;
            } else {
                self.snap.extra_ids.insert(e.id.clone(), self.snap.extras.len());
                self.snap.extras.push(e);
            }
        }
        fn carry_on(&mut self, tt: &Timetable) {
            let mut work: Vec<Key> =
                self.snap.trips.keys().copied().filter(|&(_, t)| !tt.continuations_from(t).is_empty()).collect();
            let mut dates: HashMap<TripIdx, Vec<Date>> = HashMap::new();
            for &(d, t) in self.snap.trips.keys() {
                dates.entry(t).or_default().push(d);
            }
            for c in &tt.continuations {
                for &db in dates.get(&c.to).map_or(&[][..], Vec::as_slice) {
                    for dd in [0, 1, -1] {
                        if !self.snap.trips.contains_key(&(db - dd, c.from)) {
                            work.push((db - dd, c.from));
                        }
                    }
                }
            }
            let mut budget = 16 * (work.len() + 1024);
            while let Some((date, a)) = work.pop().filter(|_| budget > 0) {
                budget -= 1;
                let (ta, n) = (tt.trip_times(a), tt.trip_times(a).len() / 2);
                if n == 0 {
                    continue;
                }
                let (delay, sources, updated_at, inaccurate) = match self.snap.trips.get(&(date, a)) {
                    Some(la) if la.cancelled || la.len() != n || la.is_skipped(n - 1) => continue,
                    Some(la) => (la.arr_delay_at(n - 1), la.sources, la.updated_at, la.inaccurate),
                    None if tt.trip_active(a, date) => (0, 0, 0, false),
                    None => continue,
                };
                let (sched_arr, start_a) = (ta.get(2 * (n - 1)) as i64, time::service_day_start_unix(date));
                let arrives = sched_arr + delay as i64;
                for c in
                    tt.continuations_from(a).iter().filter(|c| c.service == NONE || tt.service_active(c.service, date))
                {
                    let (b, tb) = (c.to, tt.trip_times(c.to));
                    if tb.len() < 4 {
                        continue;
                    }
                    let dep0 = tb.get(1) as i64;
                    let Some((db, shift)) = [0, 1, -1]
                        .into_iter()
                        .map(|dd| (date + dd, time::service_day_start_unix(date + dd) - start_a))
                        .find(|&(db, shift)| {
                            tt.trip_active(b, db) && (0..=3 * 3600).contains(&(dep0 + shift - sched_arr))
                        })
                    else {
                        continue;
                    };
                    let (key, floor) = ((db, b), arrives - shift);
                    let changed = match self.snap.trips.get_mut(&key) {
                        Some(lb)
                            if lb.cancelled
                                || lb.is_skipped(0)
                                || lb.observed_pos > 0
                                || (lb.observed_pos == 0 && lb.observed_kind & OBSERVED_DEP != 0) =>
                        {
                            false
                        }
                        Some(lb) => {
                            let mut first_moved = None;
                            for p in 0..lb.len().min(tb.len() / 2) {
                                for k in 0..2 {
                                    let sc = tb.get(2 * p + k) as i64;
                                    if !(p == 0 && k == 0 && lb.observed_pos == 0)
                                        && sc + (delay_at(lb, p, k) as i64) < floor
                                    {
                                        set_delay_at(lb, p, k, (floor - sc) as i32);
                                        first_moved.get_or_insert(p as i16);
                                    }
                                }
                            }
                            if let Some(p) = first_moved.filter(|&p| lb.first_live < 0 || p < lb.first_live) {
                                lb.first_live = p;
                            }
                            first_moved.is_some()
                        }
                        None => {
                            let lag = (floor - dep0).max(0) as i32;
                            if lag > 0 {
                                let mut carried = TripLive::uniform(tb.len() / 2, lag);
                                (carried.first_live, carried.updated_at, carried.sources, carried.inaccurate) =
                                    (0, updated_at, sources, inaccurate);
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
            let (mut max, mut common, mut late) = (0, 0, Vec::new());
            for (&(date, trip), l) in self.snap.trips.iter().filter(|(_, l)| !l.cancelled) {
                let worst = l
                    .dep_delays()
                    .enumerate()
                    .filter(|&(p, _)| !l.is_stop_skipped(p))
                    .map(|(_, d)| d)
                    .max()
                    .unwrap_or(0)
                    .max(0);
                max = max.max(worst);
                if worst >= LATE_THRESHOLD {
                    late.push((date, trip, worst));
                } else {
                    common = common.max(worst);
                }
            }
            late.sort_unstable_by_key(|&(d, t, w)| (-w, d, t));
            (self.snap.max_delay, self.snap.common_max_delay, self.snap.late) = (max, common, late);
            self.snap.bounds = DelayIndex::build(tt, self.snap.trips.iter().map(|(&(d, t), l)| (d, t, l)));
            self.snap
        }
        pub fn add_journey(
            &mut self,
            tt: &Timetable,
            matcher: &Matcher,
            j: &RtJourney,
            primary: bool,
            counts: &mut MatchCounts,
        ) {
            counts.journeys += 1;
            if let Some(mut m) = matcher.apply(tt, j) {
                m.live.sources = if primary { SOURCE_SIRI_ET } else { SOURCE_GTFS_RT };
                *match m.method {
                    MatchMethod::TripId => &mut counts.by_trip_id,
                    MatchMethod::JourneyId => &mut counts.by_journey_id,
                    MatchMethod::Fallback => &mut counts.by_fallback,
                } += 1;
                if primary {
                    self.push(m);
                } else {
                    self.merge_forecasts(tt, m);
                }
            } else {
                counts.unmatched += 1;
                if let Some(e) = (primary && j.extra).then(|| matcher.extra_trip(tt, j)).flatten() {
                    counts.extras += 1;
                    self.push_extra(e);
                }
            }
        }
        fn add_feed(
            &mut self,
            parse: impl FnOnce(&mut dyn FnMut(RtJourney)) -> Result<FeedMeta>,
            tt: &Timetable,
            m: &Matcher,
            pri: bool,
        ) -> Result<MatchCounts> {
            let mut counts = MatchCounts::default();
            let meta = parse(&mut |j| self.add_journey(tt, m, &j, pri, &mut counts))?;
            self.feed(meta);
            Ok(counts)
        }
        pub fn add_siri_et<R: std::io::BufRead>(&mut self, tt: &Timetable, m: &Matcher, r: R) -> Result<MatchCounts> {
            self.add_feed(|sink| crate::siri::parse_siri_et_auto(r, sink), tt, m, true)
        }
        pub fn add_gtfs_rt(&mut self, tt: &Timetable, m: &Matcher, bytes: &[u8]) -> Result<MatchCounts> {
            self.add_feed(|sink| crate::gtfsrt::parse_gtfs_rt(bytes, sink), tt, m, false)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{snapshot::*, *};
    use crate::{gtfsrt::enc::*, siri::parse_time};
    use kante_core::{
        time::{parse_date, parse_hms},
        *,
    };

    type JMut = fn(&mut RtJourney);
    struct ContIn<'a>(TripIdx, i32, &'a [bool], i16, u8, i16);
    const IC: &str = "ch:1:sjyid:100001:733-001";
    const D20: &str = "2026-11-20";
    fn sl(s: &str) -> String {
        format!("ch:1:sloid:{s}")
    }
    fn day(s: &str) -> Date {
        parse_date(s).unwrap()
    }
    fn t(s: &str) -> Option<i64> {
        Some(parse_time(format!("{s}+01:00").as_bytes()).unwrap())
    }
    fn t20(hms: &str) -> Option<i64> {
        t(&format!("{D20}T{hms}"))
    }
    fn dd(l: &TripLive) -> Vec<i32> {
        l.dep_delays().collect()
    }
    fn ad(l: &TripLive) -> Vec<i32> {
        l.arr_delays().collect()
    }
    fn call(stop: &str, a: &str, d: &str) -> RtCall {
        let p = |s: &str| (!s.is_empty()).then(|| t(s).unwrap());
        RtCall { stop_ref: stop.into(), aimed_arr: p(a), aimed_dep: p(d), ..Default::default() }
    }
    fn c20(stop: &str, a: &str, d: &str) -> RtCall {
        let f = |s: &str| if s.is_empty() { String::new() } else { format!("{D20}T{s}") };
        call(stop, &f(a), &f(d))
    }
    fn j20(jref: &str, line: &str, calls: Vec<RtCall>) -> RtJourney {
        RtJourney {
            journey_ref: jref.into(),
            operating_day: D20.into(),
            line_name: line.into(),
            calls,
            ..Default::default()
        }
    }
    fn ic_run(m: &Matcher, tt: &Timetable, f: impl FnOnce(&mut RtJourney)) -> MatchedTrip {
        let mut j = ic733();
        f(&mut j);
        let g = m.explain(tt, &j).unwrap();
        assert_monotonic(tt, g.trip, &g.live);
        g
    }

    struct Tb(Timetable);
    impl Tb {
        fn new() -> Self {
            let mut tt = Timetable {
                feed_version: "test".into(),
                start_date: day("2026-11-01"),
                n_days: 60,
                service_words: 1,
                ..Default::default()
            };
            tt.strings.push(String::new());
            tt.agencies.push(Agency { gtfs_id: "11".into(), name: "SBB".into() });
            Tb(tt)
        }
        fn station(&mut self, name: &str, didok: u32) -> StationIdx {
            self.0.stations.push(Station {
                gtfs_id: format!("Parent{didok}"),
                name: name.into(),
                pos: Default::default(),
                didok,
                stops: vec![],
                weight: 1,
                modes: 0,
            });
            self.0.stations.len() as u32 - 1
        }
        fn stop(
            &mut self,
            station: StationIdx,
            sloid: &str,
            label: &str,
            sectors: &str,
            precision: Precision,
        ) -> StopIdx {
            let (i, gtfs_id) = (
                self.0.stops.len() as u32,
                if sectors.is_empty() { sloid.into() } else { format!("{sloid}_gen:{sloid}_pf:{label}{sectors}") },
            );
            self.0.stops.push(Stop {
                gtfs_id,
                sloid: sloid.into(),
                station,
                pos: Default::default(),
                label: label.into(),
                sectors: sectors.into(),
                precision,
                compass: -1,
                access: QuayAccess::Unknown,
                modes: 0,
            });
            self.0.stations[station as usize].stops.push(i);
            i
        }
        fn line(&mut self, name: &str, mode: Mode) -> LineIdx {
            self.0.lines.push(Line {
                gtfs_route_id: name.into(),
                name: name.into(),
                category: String::new(),
                mode,
                route_type: 0,
                agency: 0,
            });
            self.0.lines.len() as u32 - 1
        }
        fn service(&mut self, days: &[&str]) -> ServiceIdx {
            self.0.service_bits.push(days.iter().fold(0u64, |w, d| w | (1 << (day(d) - self.0.start_date))));
            self.0.service_bits.len() as u32 - 1
        }
        fn pattern(
            &mut self,
            line: LineIdx,
            stops: &[StopIdx],
            trips: &[(&str, &str, ServiceIdx, &[&str])],
        ) -> TripIdx {
            let (pat, first, mode_bit) =
                (self.0.patterns.len() as u32, self.0.trips.len() as u32, self.0.lines[line as usize].mode.bit());
            self.0.patterns.push(Pattern {
                line,
                stops_off: self.0.pattern_stops.len() as u32,
                n_stops: stops.len() as u16,
                trips_off: first,
                n_trips: trips.len() as u32,
            });
            for &s in stops {
                self.0.pattern_stops.push(s);
                self.0.pattern_flags.push(0);
                self.0.stops[s as usize].modes |= mode_bit;
            }
            for (gtfs_id, sjyid, service, times) in trips {
                for s in [*gtfs_id, *sjyid] {
                    self.0.strings.push(s);
                }
                let n = self.0.strings.len() as u32;
                self.0.trips.push(Trip {
                    pattern: pat,
                    service: *service,
                    headsign: 0,
                    short_name: 0,
                    gtfs_id: n - 2,
                    sjyid: n - 1,
                    flags: 0,
                    headway_s: 0,
                    pad: 0,
                });
                for (a, d) in times.iter().map(|t| t.split_once(' ').unwrap_or((t, t))) {
                    for x in [a, d] {
                        self.0.times.push(parse_hms(&format!("{x}:00")).unwrap());
                    }
                }
            }
            first
        }
        fn finish(mut self) -> Timetable {
            let mut per_stop = vec![Vec::<(PatternIdx, u16)>::new(); self.0.stops.len()];
            for (p, pat) in self.0.patterns.iter().enumerate() {
                for k in 0..pat.n_stops as usize {
                    per_stop[self.0.pattern_stops[pat.stops_off as usize + k] as usize].push((p as u32, k as u16));
                }
            }
            for v in per_stop {
                self.0.stop_pattern_off.push(self.0.stop_patterns.len() as u32);
                self.0.stop_patterns.extend(v);
            }
            self.0.stop_pattern_off.push(self.0.stop_patterns.len() as u32);
            let all = std::mem::take(&mut self.0.times).to_vec();
            self.0.set_times(&all);
            self.0
        }
    }
    struct Ids {
        ic: TripIdx,
        ic_sat: TripIdx,
        bus: TripIdx,
        night: TripIdx,
        bern7: StopIdx,
        bern5: StopIdx,
        bern12ac: StopIdx,
        bern12df: StopIdx,
        bay_a: StopIdx,
        bay_c: StopIdx,
    }
    fn bern() -> (Timetable, Ids) {
        let mut b = Tb::new();
        let [fri, sat, both] = [&[D20][..], &["2026-11-21"], &[D20, "2026-11-21"]].map(|d| b.service(d));
        let [ge, ls, be, zh, bbf, bruck, hint] = [
            ("Genève", 8501008),
            ("Lausanne", 8501120),
            ("Bern", 8507000),
            ("Zürich HB", 8503000),
            ("Bern, Bahnhof", 8576646),
            ("Bern, Brückfeld", 8590002),
            ("Hinterkappelen, Post", 8590003),
        ]
        .map(|(n, d)| b.station(n, d));
        let [ge4, ls5, bern7, bern5, bern12ac, bern12df, zh33, bay_a, bay_c, bruck0, hint0] = [
            (ge, "ch:1:sloid:1008:3:4", "4", "", Precision::Edge),
            (ls, "ch:1:sloid:1120:3:5", "5", "", Precision::Edge),
            (be, "ch:1:sloid:7000:4:7", "7", "", Precision::Edge),
            (be, "ch:1:sloid:7000:3:5", "5", "", Precision::Edge),
            (be, "ch:1:sloid:7000:7:12", "12", "A-C", Precision::Edge),
            (be, "ch:1:sloid:7000:7:12", "12", "D-F", Precision::Edge),
            (zh, "ch:1:sloid:3000:501:33", "33", "", Precision::Edge),
            (bbf, "ch:1:sloid:76646:0:1", "A", "", Precision::Edge),
            (bbf, "ch:1:sloid:76646:0:3", "C", "", Precision::Edge),
            (bruck, "ch:1:sloid:90002", "", "", Precision::Station),
            (hint, "8590003", "", "", Precision::Station),
        ]
        .map(|(st, s, l, sec, pr)| b.stop(st, s, l, sec, pr));
        let [ic1, l101, m1] = [("IC 1", Mode::Rail), ("101", Mode::Bus), ("M1", Mode::Bus)].map(|(n, m)| b.line(n, m));
        let ic = b.pattern(
            ic1,
            &[ge4, ls5, bern7, zh33],
            &[
                ("ic733.sat", IC, sat, &["21:10", "21:46 21:48", "22:56 23:02", "23:58"]),
                ("ic733.fri", "CH:1:sjyid:100001:733-001", fri, &["21:42", "22:18 22:20", "23:26 23:32", "24:28"]),
            ],
        );
        let bus = b.pattern(
            l101,
            &[bay_a, bruck0, hint0],
            &[
                ("bus101.1", "ch:1:sjyid:100602:plan:aaa", both, &["22:30", "22:34", "22:45"]),
                ("bus101.2", "ch:1:sjyid:100602:plan:bbb", both, &["23:00", "23:04", "23:15"]),
                ("bus101.3", "ch:1:sjyid:100602:plan:ccc", both, &["23:30", "23:34", "23:45"]),
            ],
        );
        let night =
            b.pattern(m1, &[bay_c, bruck0], &[("m1.night", "ch:1:sjyid:100602:plan:night", fri, &["24:25", "24:31"])]);
        (b.finish(), Ids { ic_sat: ic, ic: ic + 1, bus, night, bern7, bern5, bern12ac, bern12df, bay_a, bay_c })
    }
    fn ic733() -> RtJourney {
        let mut calls = vec![
            c20(&sl("1008"), "", "21:42:00"),
            c20(&sl("1120"), "22:18:00", "22:20:00"),
            c20(&sl("7000"), "23:26:00", "23:32:00"),
            call(&sl("3000"), "2026-11-21T00:28:00", ""),
        ];
        (calls[0].recorded, calls[0].actual_dep, calls[0].platform) = (true, t20("21:43:12"), "4".into());
        (calls[1].recorded, calls[1].actual_arr, calls[1].actual_dep) = (true, t20("22:21:00"), t20("22:24:30"));
        (calls[2].expected_arr, calls[2].expected_dep, calls[2].platform) =
            (t20("23:29:00"), t20("23:33:00"), "7".into());
        RtJourney { monitored: true, recorded_at: 1_795_211_640, ..j20(IC, "IC 1", calls) }
    }
    fn assert_monotonic(tt: &Timetable, trip: TripIdx, live: &TripLive) {
        let (times, mut prev) = (tt.trip_times(trip), i64::MIN);
        for e in 0..2 * live.len() {
            let at = times.get(e) as i64
                + if e.is_multiple_of(2) { live.arr_delay_at(e / 2) } else { live.dep_delay_at(e / 2) } as i64;
            assert!(at >= prev, "ev {e} at {at} < {prev}");
            prev = at;
        }
    }
    fn mk_matched(date: Date, trip: TripIdx, live: TripLive, reported: Vec<u8>) -> MatchedTrip {
        let n = live.len() as u16;
        MatchedTrip {
            date,
            trip,
            live,
            platform_changes: vec![],
            method: MatchMethod::TripId,
            calls: n,
            aligned: n,
            on_schedule: n,
            implausible: 0,
            own_timestamp: true,
            first_reported: 0,
            reported,
        }
    }
    fn siri_wrap(body: &str) -> String {
        format!("<Siri><ServiceDelivery><ResponseTimestamp>{D20}T21:55:05Z</ResponseTimestamp><EstimatedTimetableDelivery>\
            <EstimatedJourneyVersionFrame>{body}</EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>")
    }
    fn siri_j(jref: &str, head: &str, calls: &str) -> String {
        format!("<EstimatedVehicleJourney>{head}<FramedVehicleJourneyRef><DataFrameRef>{D20}</DataFrameRef>\
            <DatedVehicleJourneyRef>{jref}</DatedVehicleJourneyRef></FramedVehicleJourneyRef>{calls}</EstimatedVehicleJourney>")
    }
    fn xcall(tag: &str, stop: &str, body: &str) -> String {
        format!("<{tag}><StopPointRef>{stop}</StopPointRef>{body}</{tag}>")
    }
    fn ts_tag(tag: &str, hms: &str) -> String {
        format!("<{tag}>{D20}T{hms}Z</{tag}>")
    }
    fn siri_snap() -> String {
        let c1 = format!(
            "<RecordedCalls>{}</RecordedCalls><EstimatedCalls>{}</EstimatedCalls>",
            xcall(
                "RecordedCall",
                &sl("1008"),
                &(ts_tag("AimedDepartureTime", "20:42:00") + &ts_tag("ActualDepartureTime", "20:47:00"))
            ),
            xcall(
                "EstimatedCall",
                &sl("7000"),
                &[
                    ts_tag("AimedArrivalTime", "22:26:00"),
                    ts_tag("ExpectedArrivalTime", "22:30:00"),
                    ts_tag("AimedDepartureTime", "22:32:00"),
                    ts_tag("ExpectedDepartureTime", "22:34:00"),
                    "<DeparturePlatformName>5</DeparturePlatformName>".into(),
                ]
                .concat()
            )
        );
        let c2 = format!(
            "<EstimatedCalls>{}{}{}</EstimatedCalls>",
            xcall(
                "EstimatedCall",
                &sl("76646:0:1"),
                &(ts_tag("AimedDepartureTime", "21:30:00") + &ts_tag("ExpectedDepartureTime", "23:30:00"))
            ),
            xcall(
                "EstimatedCall",
                &sl("90002"),
                &(ts_tag("AimedArrivalTime", "21:34:00") + &ts_tag("AimedDepartureTime", "21:34:00"))
            ),
            xcall("EstimatedCall", "8590003", &ts_tag("AimedArrivalTime", "21:45:00"))
        );
        siri_wrap(&[
            siri_j(IC, "<RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime><PublishedLineName>IC 1</PublishedLineName><Monitored>true</Monitored>", &c1),
            siri_j("ch:1:ServiceJourney:801:1", "<PublishedLineName>101</PublishedLineName><Cancellation>true</Cancellation>", &c2),
            siri_j("ch:1:sjyid:100001:extra", "<ExtraJourney>true</ExtraJourney>", ""),
        ].concat())
    }
    #[test]
    fn matching_refs_and_platforms() {
        let ((tt, ids), m) = (bern(), Matcher::new(&bern().0));
        let got = m.explain(&tt, &ic733()).unwrap();
        let l = &got.live;
        assert_eq!(
            (got.trip, got.date, got.method, got.calls, got.aligned, got.on_schedule),
            (ids.ic, day(D20), MatchMethod::JourneyId, 4, 4, 4)
        );
        assert!(!l.cancelled && !l.has_skipped() && !l.has_quay_changes() && got.platform_changes.is_empty());
        assert_eq!(
            (dd(l), ad(l), l.observed_pos, l.observed_kind, l.updated_at),
            (vec![72, 270, 60, 60], vec![0, 180, 180, 60], 1, OBSERVED_ARR | OBSERVED_DEP, 1_795_211_640)
        );
        let mut j = ic733();
        for (pf, quay, change) in [
            ("5", Some(ids.bern5), Some(("7", "5"))),
            ("49", None, Some(("7", "49"))),
            ("12D-F", Some(ids.bern12df), Some(("7", "12D-F"))),
            ("12", Some(ids.bern12ac), Some(("7", "12"))),
            ("7A", None, None),
        ] {
            j.calls[2].platform = pf.into();
            let got = m.apply(&tt, &j).unwrap();
            assert_eq!(
                (got.live.quay_at(2), got.platform_changes),
                (quay.unwrap_or(NONE), change.map(|(a, b)| vec![(2, a.into(), b.into())]).unwrap_or_default()),
                "{pf}"
            );
        }
        let cautious = Matcher::with_options(&tt, MatchOptions { trust_stop_refs: false, ..Default::default() });
        for (mt, sref, pf, epf, quay, changes) in [
            (&m, "76646:0:1", "1", None, NONE, vec![]),
            (&m, "76646:0:3", "", None, ids.bay_c, vec![(0, "A", "C")]),
            (&m, "76646:0:3", "Kante C", None, ids.bay_c, vec![(0, "A", "Kante C")]),
            (&cautious, "76646:0:3", "", None, NONE, vec![]),
            (&cautious, "76646:0:3", "C", None, ids.bay_c, vec![(0, "A", "C")]),
            (&m, "76646", "C", None, ids.bay_c, vec![(0, "A", "C")]),
            (&m, "76646", "Kante A", None, NONE, vec![]),
            (&m, "76646:0:1", "", Some("B"), NONE, vec![(1, "", "B")]),
        ] {
            let mut j = j20(
                "ch:1:sjyid:100602:plan:bbb",
                "",
                vec![c20(&sl(sref), "", "23:00:00"), c20(&sl("90002"), "23:04:00", "23:04:00")],
            );
            j.calls[0].platform = pf.into();
            if let Some(p1) = epf {
                j.calls[1].platform = p1.into();
            }
            let g = mt.apply(&tt, &j).unwrap();
            assert_eq!(
                (g.live.quay_at(0), g.platform_changes),
                (quay, changes.into_iter().map(|(p, a, b)| (p, a.into(), b.into())).collect())
            );
        }
        for (a, b, ok) in [
            ("41/42", "42", true),
            ("43", "43/44", true),
            ("41/42", "43", false),
            ("Kante B", "b", true),
            ("6 Süd", "6Süd", true),
            ("Gleis 7", "7", true),
            ("", "7", false),
            ("7", "", false),
            ("", "", true),
            ("B", "A", false),
            ("12", "1", false),
        ] {
            assert_eq!(same_platform(a, b), ok, "{a:?} vs {b:?}");
        }
        let bern_st = tt.stops[ids.bern7 as usize].station;
        for (r, want) in [
            ("ch:1:sloid:7000:4:7", Some(bern_st)),
            ("ch:1:sloid:7000", Some(bern_st)),
            ("CH:1:SLOID:7000:99:99", Some(bern_st)),
            ("8507000", Some(bern_st)),
            ("ch:1:ScheduledStopPoint:8507000", Some(bern_st)),
            ("ch:1:sloid:7000:7:12_gen:ch:1:sloid:7000:7:12_pf:12A-C", Some(bern_st)),
            ("ch:1:sloid:76646::9", Some(tt.stops[ids.bay_a as usize].station)),
            ("", None),
            ("ch:1:sloid:", None),
            ("ch:1:sloid:123456", None),
            ("Bern", None),
            ("ch:1:Line:11:IC1x", None),
        ] {
            assert_eq!(m.station_of_ref(&tt, r), want, "{r}");
        }
        assert_eq!(
            (
                m.stops_of_ref(&tt, &sl("7000:7:12")).collect::<Vec<_>>(),
                m.trips_of_journey(&tt, IC).collect::<Vec<_>>(),
                m.trip_of_gtfs_id(&tt, "m1.night")
            ),
            (vec![ids.bern12ac, ids.bern12df], vec![ids.ic_sat, ids.ic], Some(ids.night))
        );
        for (a, b) in [
            ("12A-C", ("12", "A-C")),
            ("2CD", ("2", "CD")),
            ("41/42", ("41/42", "")),
            ("B2", ("B2", "")),
            (" 7 ", ("7", "")),
        ] {
            assert_eq!(split_platform(a), b);
        }
    }
    #[test]
    fn cancellations_extras_splits_and_fallback() {
        let ((tt, ids), m) = (bern(), Matcher::new(&bern().0));
        let got = ic_run(&m, &tt, |j| {
            (j.calls[1].cancelled, j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[1].recorded) =
                (true, None, None, false);
            j.calls.insert(
                2,
                RtCall { extra_call: true, expected_dep: t20("22:59:00"), ..c20(&sl("4242"), "22:50:00", "22:51:00") },
            );
            (j.calls[3].expected_arr, j.calls[3].expected_dep) = (None, None);
        });
        assert_eq!(
            (got.trip, got.calls, got.aligned, got.live.observed_pos, dd(&got.live), ad(&got.live)),
            (ids.ic, 5, 4, 0, vec![72; 4], vec![0, 72, 72, 72])
        );
        assert_eq!((0..4).map(|p| got.live.is_stop_skipped(p)).collect::<Vec<_>>(), [false, true, false, false]);
        assert!(ic_run(&m, &tt, |j| j.cancelled = true).live.is_skipped(0));
        let got = ic_run(&m, &tt, |j| {
            j.cancelled = true;
            j.calls.clear();
        });
        assert_eq!((got.trip, got.live.cancelled, got.calls, dd(&got.live)), (ids.ic, true, 0, vec![0; 4]));
        for f in [
            (|j: &mut RtJourney| {
                for c in &mut j.calls {
                    c.extra_call = true;
                }
                j.calls.insert(2, RtCall { cancelled: true, ..c20(&sl("4242"), "22:50:00", "22:51:00") });
            }) as JMut,
            |j| {
                j.calls.insert(
                    1,
                    RtCall {
                        extra_call: true,
                        expected_dep: t20("22:31:00"),
                        ..c20(&sl("3000"), "22:00:00", "22:01:00")
                    },
                )
            },
        ] {
            let g = ic_run(&m, &tt, f);
            assert_eq!(
                (g.trip, g.method, g.calls, g.aligned, g.on_schedule, dd(&g.live)),
                (ids.ic, MatchMethod::JourneyId, 5, 4, 4, vec![72, 270, 60, 60])
            );
        }
        let got = ic_run(&m, &tt, |j| {
            for (i, c) in j.calls.iter_mut().enumerate() {
                c.order = i as u16 + 1;
            }
            let est = RtCall {
                recorded: false,
                actual_arr: None,
                actual_dep: None,
                expected_dep: t20("22:23:00"),
                platform: "6".into(),
                ..j.calls[1].clone()
            };
            j.calls[1].actual_dep = None;
            j.calls.insert(2, est);
        });
        assert_eq!(
            (
                got.trip,
                got.calls,
                got.aligned,
                got.live.arr_delay_at(1),
                got.live.dep_delay_at(1),
                got.live.observed_pos,
                got.live.observed_kind
            ),
            (ids.ic, 4, 4, 180, 180, 1, OBSERVED_ARR)
        );
        assert!(got.platform_changes == [(1, "5".into(), "6".into())] && merge_split_calls(&ic733().calls).is_none());
        let mut j = j20(
            "ch:1:ServiceJourney:801:24125-3541",
            "101",
            vec![
                c20(&sl("76646"), "", "23:00:30"),
                c20(&sl("90002"), "23:03:40", "23:04:10"),
                c20("ch:1:ScheduledStopPoint:8590003", "23:15:20", ""),
            ],
        );
        (j.operator_ref, j.calls[0].expected_dep, j.calls[0].platform) =
            ("ch:1:sboid:100602".into(), t20("23:02:30"), "C".into());
        let got = m.explain(&tt, &j).unwrap();
        assert_eq!(
            (got.trip, got.method, got.aligned, got.on_schedule, dd(&got.live)),
            (ids.bus + 1, MatchMethod::Fallback, 3, 3, vec![150; 3])
        );
        assert_eq!(
            (got.live.quay_changes(), got.platform_changes),
            (&[(0, ids.bay_c)][..], vec![(0, "A".into(), "C".into())])
        );
        for (f, err) in [
            (
                (|c: &mut RtJourney| {
                    c.line_name = "102".into();
                    c.calls.pop();
                }) as JMut,
                Unmatched::NotFound,
            ),
            (
                |c| {
                    for x in &mut c.calls {
                        (x.aimed_dep, x.aimed_arr) = (x.aimed_dep.map(|v| v + 600), x.aimed_arr.map(|v| v + 600));
                    }
                },
                Unmatched::NotFound,
            ),
            (|c| c.extra = true, Unmatched::Extra),
            (
                |c| {
                    for x in &mut c.calls {
                        x.stop_ref = sl("999999");
                    }
                },
                Unmatched::NoStops,
            ),
            (|c| c.operating_day.clear(), Unmatched::BadDay),
        ] {
            let mut c = j.clone();
            f(&mut c);
            assert_eq!(m.explain(&tt, &c).unwrap_err(), err);
        }
        let j_early = j20(
            "ch:1:ServiceJourney:881:1",
            "101",
            vec![
                c20(&sl("76646:0:3"), "", "22:20:00"),
                c20(&sl("7000"), "22:25:00", "22:25:00"),
                c20(&sl("76646"), "22:30:00", "22:30:00"),
                c20(&sl("90002"), "22:34:00", "22:34:00"),
                c20("8590003", "22:45:00", "22:45:30"),
                c20(&sl("999999"), "22:50:00", ""),
            ],
        );
        assert_eq!(m.explain(&tt, &j_early).unwrap_err(), Unmatched::NotFound);
        let got = Matcher::with_options(&tt, MatchOptions { fallback_min_share: 0.6, ..Default::default() })
            .explain(&tt, &j_early)
            .unwrap();
        assert_eq!((got.trip, got.method, got.on_schedule), (ids.bus, MatchMethod::Fallback, 3));
        let mut jn = j20(
            "ch:1:sjyid:100602:plan:night",
            "M1",
            vec![call(&sl("76646:0:3"), "", "2026-11-21T00:25:00"), call(&sl("90002"), "2026-11-21T00:31:00", "")],
        );
        jn.calls[1].expected_arr = t("2026-11-21T00:33:00");
        let got = m.explain(&tt, &jn).unwrap();
        assert_eq!(
            (got.trip, got.date, got.method, ad(&got.live)),
            (ids.night, day(D20), MatchMethod::JourneyId, vec![0, 120])
        );
        jn.operating_day = "2026-11-21".into();
        let g2 = m.explain(&tt, &jn).unwrap();
        jn.journey_ref = "ch:1:ServiceJourney:801:1-2".into();
        let g3 = m.explain(&tt, &jn).unwrap();
        assert_eq!(
            (g2.trip, g2.date, g3.trip, g3.date, g3.method),
            (ids.night, day(D20), ids.night, day(D20), MatchMethod::Fallback)
        );
    }
    #[test]
    fn plausibility_monotonicity_and_frozen_clocks() {
        let ((tt, ids), m) = (bern(), Matcher::new(&bern().0));
        let set_c12 = |a1, d1, a2, d2| {
            ic_run(&m, &tt, |j| {
                (j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].expected_arr, j.calls[2].expected_dep) =
                    (a1, d1, a2, d2)
            })
        };
        let g = set_c12(t20("22:18:00"), t20("22:20:00"), t20("23:24:30"), None);
        assert_eq!((g.live.arr_delay_at(2), g.live.dep_delay_at(2), g.live.arr_delay_at(3)), (-90, 0, -90));
        let g = set_c12(t20("22:18:00"), t20("23:22:00"), t20("23:20:00"), None);
        assert_eq!(
            (g.live.dep_delay_at(1), g.live.arr_delay_at(2), g.live.dep_delay_at(2), g.implausible),
            (3720, 3720, 3720, 1)
        );
        let g = set_c12(t20("21:48:00"), t20("21:50:00"), t20("22:56:00"), t20("23:02:00"));
        assert_eq!((g.implausible, g.live.observed_pos, dd(&g.live)), (4, 0, vec![72; 4]));
        let g = ic_run(&m, &tt, |j| {
            for c in &mut j.calls[1..3] {
                (c.aimed_arr, c.aimed_dep) = (c.aimed_arr.map(|x| x - 1200), c.aimed_dep.map(|x| x - 1200));
            }
            (j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].expected_arr, j.calls[2].expected_dep) =
                (t20("21:58:00"), t20("22:00:00"), t20("23:06:00"), t20("23:12:00"));
        });
        assert_eq!((g.implausible, &dd(&g.live)[..3]), (0, &[72, -1200, -1200][..]));
        let g = set_c12(t20("15:00:00"), None, t("2026-11-19T23:26:00"), t("2026-11-21T07:32:00"));
        assert_eq!(
            (g.implausible, g.live.observed_pos, dd(&g.live), ad(&g.live)),
            (3, 0, vec![72; 4], vec![0, 72, 72, 72])
        );
        assert_eq!(
            set_c12(t20("15:00:00"), None, t("2026-11-19T23:26:00"), t("2026-11-21T02:02:00")).live.dep_delay_at(2),
            9000
        );
        let four_hours_late = |f: JMut| {
            let g = ic_run(&m, &tt, |j| {
                for c in &mut j.calls {
                    (c.actual_arr, c.actual_dep) = (None, None);
                    (c.expected_arr, c.expected_dep) =
                        (c.aimed_arr.map(|x| x + 14_400), c.aimed_dep.map(|x| x + 14_400));
                }
                f(j);
            });
            let mut b = [LiveSnapshotBuilder::new(), LiveSnapshotBuilder::new(), LiveSnapshotBuilder::new()];
            b[0].push(g.clone());
            b[1].push_if_absent(g.clone());
            b[2].merge_forecasts(&tt, g.clone());
            let shown = b.map(|b| b.build().trip(g.date, g.trip).is_some());
            assert!(shown.iter().all(|&s| s == shown[0]));
            shown[0]
        };
        assert!(!four_hours_late(|_| {}));
        let mut j = j20(
            "ch:1:sjyid:100602:plan:bbb",
            "",
            vec![c20(&sl("76646:0:1"), "", "23:00:00"), c20(&sl("90002"), "23:04:00", "23:04:00")],
        );
        for c in &mut j.calls {
            c.expected_dep = c.aimed_dep.map(|x| x + 14_400);
        }
        j.calls[1].platform = "B".into();
        let g = m.apply(&tt, &j).unwrap();
        assert!(
            g.all_dropped() && g.platform_changes == [(1, "".into(), "B".into())],
            "a label for a stop without one is no change of platform"
        );
        for f in [
            (|j: &mut RtJourney| j.cancelled = true) as JMut,
            |j| j.calls[1].cancelled = true,
            |j| j.calls[2].platform = "5".into(),
            |j| j.calls[3].expected_arr = j.calls[3].aimed_arr.map(|x| x + 9000),
        ] {
            assert!(four_hours_late(f));
        }
        let g = ic_run(&m, &tt, |j| {
            (
                j.calls[1].actual_arr,
                j.calls[1].actual_dep,
                j.calls[2].recorded,
                j.calls[2].expected_arr,
                j.calls[2].expected_dep,
                j.calls[3].expected_arr,
            ) = (t20("21:43:12"), t20("21:43:12"), true, t20("21:43:13"), t20("21:43:13"), t("2026-11-21T00:30:00"));
        });
        assert_eq!((g.implausible, g.live.arr_delay_at(3), g.live.observed_pos), (4, 120, 0));
        let r =
            |at: &str, plan: &str| Some(Reported { t: t20(at).unwrap(), measured: false, plan: t20(plan).unwrap() });
        let mut rep = [
            [None, r("21:42:00", "21:42:00")],
            [r("21:42:03", "22:18:00"), r("21:42:05", "22:20:00")],
            [r("23:26:00", "23:26:00"), None],
            [None, None],
        ];
        assert!(drop_frozen(&mut rep) == 2 && rep[1][0].is_none() && rep[1][1].is_none() && rep[2][0].is_some());
        let mut rep: Vec<_> = (0..6)
            .map(|p| {
                [
                    Some(Reported {
                        t: t20("21:42:00").unwrap(),
                        measured: true,
                        plan: t20("21:42:00").unwrap() + 30 * p,
                    }),
                    None,
                ]
            })
            .collect();
        assert!(
            drop_frozen(&mut rep) == 4
                && rep[0][0].is_some()
                && rep[1][0].is_some()
                && rep[2..].iter().all(|r| r[0].is_none())
        );
        let mut rep =
            [[None, r("10:05:00", "10:00:00")], [r("10:00:00", "10:00:30"), None], [r("10:00:15", "10:01:30"), None]];
        assert_eq!(
            (
                drop_frozen(&mut rep),
                rep[2][0].is_none(),
                drop_frozen(&mut [[None, r("21:42:00", "21:42:00")], [r("21:42:14", "21:43:00"), None]]),
                drop_frozen(&mut [
                    [None, r("21:42:00", "21:42:00")],
                    [r("22:28:00", "22:18:00"), r("22:28:30", "22:30:00")]
                ])
            ),
            (1, true, 0, 0)
        );
        let g =
            ic_run(&m, &tt, |j| (j.calls[1].actual_arr, j.calls[1].actual_dep) = (t20("22:25:00"), t20("22:24:00")));
        assert_eq!((g.live.arr_delay_at(1), g.live.dep_delay_at(1)), (420, 300));
        let c1 = RtCall { recorded: true, actual_arr: t20("22:29:00"), ..c20(&sl("90002"), "22:34:00", "22:34:00") };
        let g = m
            .apply(&tt, &j20("ch:1:sjyid:100602:plan:aaa", "", vec![c20(&sl("76646:0:1"), "", "22:30:00"), c1]))
            .unwrap();
        assert_monotonic(&tt, g.trip, &g.live);
        assert_eq!(
            (
                g.trip,
                g.live.dep_delay_at(0),
                g.live.arr_delay_at(1),
                g.live.dep_delay_at(1),
                g.live.first_live,
                g.first_reported
            ),
            (ids.bus, -60, -300, 0, 0, 1)
        );
        let g = ic_run(&m, &tt, |j| j.calls[0].actual_dep = t20("21:41:30"));
        assert_eq!(
            (g.trip, g.live.dep_delay_at(0), g.reported[0] & REPORTED_DEP, g.live.first_live),
            (ids.ic, -30, REPORTED_DEP, 0)
        );
        let mut j = ic733();
        (j.journey_ref, j.extra) = ("ch:1:sjyid:100001:extra-1".into(), true);
        (j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].expected_arr) =
            (t20("21:43:00"), t20("22:21:00"), t20("22:15:00"));
        let e = m.extra_trip(&tt, &j).unwrap();
        assert_eq!((e.calls[1].arr, e.observed_pos, e.observed_kind), (t20("22:18:00"), 1, OBSERVED_DEP));
        assert!(e
            .calls
            .iter()
            .flat_map(|c| [c.arr, c.dep])
            .flatten()
            .collect::<Vec<_>>()
            .windows(2)
            .all(|w| w[0] <= w[1]));
    }
    #[test]
    fn gtfs_rt_snapshots_extras_and_bounds() {
        let ((tt, ids), fri) = (bern(), day(D20));
        let m = Matcher::new(&tt);
        let feed = [
            header(1_795_211_721, "test"),
            entity(
                "e1",
                &[s(1, "ic733.fri"), s(2, "21:42:00"), s(3, "20261120"), i(4, 0), s(8, IC)],
                &[
                    stu(1, &sl("1008:3:4"), None, Some(66), 0),
                    stu(2, &sl("1120:3:5"), Some(-30), Some(72), 1),
                    stu(5, &sl("7000:3:5"), Some(120), Some(180), 0),
                    stu(6, &sl("3000:501:33"), Some(96), None, 0),
                ],
            ),
            entity("e2", &[s(1, "bus101.2"), s(3, "20261120"), i(4, 3)], &[]),
            entity(
                "e3",
                &[s(1, "ojp:added:1"), s(3, "20261120"), i(4, 1)],
                &[stu(1, &sl("7000:3:5"), None, Some(0), 0)],
            ),
            entity(
                "e4",
                &[s(1, "bus101.1"), s(3, "20261122"), i(4, 0)],
                &[stu(1, &sl("76646:0:1"), None, Some(60), 0)],
            ),
        ]
        .concat();
        let mut js = Vec::new();
        crate::parse_gtfs_rt(&feed, |j| js.push(j)).unwrap();
        let got = m.explain(&tt, &js[0]).unwrap();
        assert_eq!(
            (got.trip, got.date, got.method, got.live.observed_pos, got.live.updated_at),
            (ids.ic, fri, MatchMethod::TripId, -1, 1_795_211_721)
        );
        assert_eq!((0..4).map(|p| got.live.is_stop_skipped(p)).collect::<Vec<_>>(), [false, true, false, false]);
        assert_eq!(
            (dd(&got.live), ad(&got.live), got.live.quay_changes(), got.platform_changes),
            (vec![66, 66, 180, 96], vec![0, 66, 120, 96], &[(2, ids.bern5)][..], vec![(2, "7".into(), "5".into())])
        );
        let g1 = m.explain(&tt, &js[1]).unwrap();
        assert_eq!(
            (g1.trip, g1.live.cancelled, m.explain(&tt, &js[2]).unwrap_err(), m.apply(&tt, &js[3]).is_none()),
            (ids.bus + 1, true, Unmatched::Extra, true)
        );
        let mut b = LiveSnapshotBuilder::new();
        assert_eq!(
            b.add_siri_et(&tt, &m, siri_snap().as_bytes()).unwrap(),
            MatchCounts { journeys: 3, by_trip_id: 0, by_journey_id: 1, by_fallback: 1, unmatched: 1, extras: 0 }
        );
        let f2 = [
            header(1_795_211_721, "test"),
            entity(
                "e1",
                &[s(1, "ic733.fri"), s(3, "20261120"), i(4, 0)],
                &[stu(3, &sl("7000:4:7"), Some(0), Some(0), 0)],
            ),
            entity(
                "e2",
                &[s(1, "bus101.3"), s(3, "20261120"), i(4, 0)],
                &[stu(1, &sl("76646:0:1"), None, Some(240), 0)],
            ),
        ]
        .concat();
        let c = b.add_gtfs_rt(&tt, &m, &f2).unwrap();
        assert_eq!((c.journeys, c.by_trip_id, c.unmatched, b.len(), b.duplicates), (2, 2, 0, 3, 1));
        let snap = b.build();
        assert_eq!(
            (snap.len(), snap.feeds.len(), snap.timestamp(), snap.max_delay(), snap.common_max_delay()),
            (3, 2, 1_795_211_721, 300, 300)
        );
        let (ic, bus) = (snap.trip(fri, ids.ic).unwrap(), snap.trip(fri, ids.bus).unwrap());
        assert_eq!(
            (dd(ic), ad(ic), ic.quay_changes(), ic.observed_pos),
            (vec![300, 300, 120, 120], vec![0, 300, 240, 120], &[(2, ids.bern5)][..], 0)
        );
        assert_eq!(
            (snap.platform_changes(fri, ids.ic), snap.platform_changes(fri, ids.bus).is_empty()),
            (&[(2, "7".into(), "5".into())][..], true)
        );
        assert!(
            snap.trip(fri + 1, ids.ic).is_none()
                && snap.trip(fri, ids.ic_sat).is_none()
                && snap.trip(fri, ids.night).is_none()
                && snap.late_trips().is_empty()
        );
        assert!(bus.cancelled && bus.dep_delay_at(0) == 7200 && dd(snap.trip(fri, ids.bus + 2).unwrap()) == [240; 3]);
        assert_eq!((&snap as &dyn LiveView).trip(fri, ids.ic).unwrap().dep_delay_at(0), 300);
        let extra_calls = format!(
            "<RecordedCalls>{}</RecordedCalls><EstimatedCalls>{}{}</EstimatedCalls>",
            xcall(
                "RecordedCall",
                &sl("1008"),
                &(ts_tag("AimedDepartureTime", "21:40:00") + &ts_tag("ActualDepartureTime", "21:42:00"))
            ),
            xcall("EstimatedCall", &sl("99999999"), &ts_tag("AimedArrivalTime", "22:00:00")),
            xcall(
                "EstimatedCall",
                &sl("7000"),
                &(ts_tag("AimedArrivalTime", "22:20:00") + &ts_tag("ExpectedArrivalTime", "22:23:00"))
            )
        );
        let extra_doc = siri_wrap(&siri_j("ch:1:sjyid:100001:ev-1",
            "<RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime><ExtraJourney>true</ExtraJourney><VehicleMode>bus</VehicleMode><PublishedLineName>EV</PublishedLineName>",
            &extra_calls));
        let mut b = LiveSnapshotBuilder::new();
        let c = b.add_siri_et(&tt, &m, extra_doc.as_bytes()).unwrap();
        let snap = b.build();
        let e = snap.extra("extra:ch:1:sjyid:100001:ev-1").unwrap();
        assert_eq!(
            (
                c.unmatched,
                c.extras,
                snap.extras().len(),
                e.line.as_str(),
                e.mode,
                e.calls.len(),
                e.observed_pos,
                e.observed_kind,
                e.calls[1].arr,
                &e.headsign
            ),
            (
                1,
                1,
                1,
                "EV",
                Some(Mode::Bus),
                2,
                0,
                OBSERVED_DEP,
                Some(1_795_213_380),
                &tt.stations[e.calls[1].station as usize].name
            )
        );
        let mk = |trip: TripIdx, delay, cancelled, changes| {
            let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
            let mut l = TripLive::uniform(n, delay);
            l.cancelled = cancelled;
            MatchedTrip { platform_changes: changes, ..mk_matched(fri, trip, l, vec![3; n]) }
        };
        let mut b = LiveSnapshotBuilder::with_capacity(4);
        b.push(mk(ids.bus, 60, false, vec![(0, "A".into(), "C".into())]));
        assert!(!b.push_if_absent(mk(ids.bus, 600, false, vec![])));
        for (tr, d) in [(ids.bus, -30), (ids.ic, 9000), (ids.night, 1200), (ids.bus + 1, 240)] {
            b.push(mk(tr, d, false, vec![]));
        }
        let (snap, empty) = (b.build(), LiveSnapshotBuilder::new().build());
        assert_eq!(
            (
                snap.max_delay(),
                snap.late_trips(),
                snap.common_max_delay(),
                snap.trip(fri, ids.bus).unwrap().dep_delay_at(1),
                snap.platform_changes(fri, ids.bus).is_empty()
            ),
            (9000, &[(fri, ids.ic, 9000), (fri, ids.night, 1200)][..], 240, -30, true)
        );
        assert!(empty.is_empty() && empty.max_delay() == 0 && empty.timestamp() == 0 && empty.trip(fri, 0).is_none());
        let fill = || {
            let mut b = LiveSnapshotBuilder::new();
            for (tr, d, canc) in [(ids.ic, 9000, false), (ids.bus, -30, false), (ids.night, 1200, true)] {
                b.push(mk(tr, d, canc, vec![]));
            }
            b
        };
        let (snap, delays) = (fill().build_indexed(&tt), [(ids.ic, 9000), (ids.bus, 0), (ids.night, 1200)]);
        let bd = snap.delay_bounds(fri);
        assert!(bd.any() && bd.max == 9000 && !snap.delay_bounds(fri + 1).any());
        for p in 0..tt.patterns.len() as PatternIdx {
            assert_eq!(bd.pattern(p), delays.iter().filter(|d| tt.trips[d.0 as usize].pattern == p).map(|d| d.1).max());
        }
        for s in 0..tt.stops.len() as StopIdx {
            assert_eq!(
                bd.stop(s),
                delays
                    .iter()
                    .filter(|d| tt.pattern_stops(tt.trips[d.0 as usize].pattern).contains(&s))
                    .map(|d| d.1)
                    .max()
            );
        }
        let snap = fill().build();
        assert_eq!(
            (snap.delay_bounds(fri).pattern(0), snap.delay_bounds(fri).stop(0), snap.delay_bounds(fri - 1).any()),
            (Some(9000), Some(9000), false)
        );
    }
    #[test]
    fn forecast_merging_and_continuation_carry_on() {
        let ((mut tt, ids), fri) = (bern(), day(D20));
        let (m, snap_xml) = (Matcher::new(&tt), siri_snap());
        let run_merge = |ts: i64| {
            let feed = [
                header(1_795_211_721, "test"),
                entity(
                    "e1",
                    &[s(1, "ic733.fri"), s(3, "20261120"), i(4, 0)],
                    &[stu(3, &sl("7000:4:7"), Some(420), Some(360), 0), i(4, ts)],
                ),
            ]
            .concat();
            let mut b = LiveSnapshotBuilder::new();
            b.add_siri_et(&tt, &m, snap_xml.as_bytes()).unwrap();
            b.add_gtfs_rt(&tt, &m, &feed).unwrap();
            b.build()
        };
        let snap = run_merge(1_795_211_700);
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!((&dd(ic)[..3], &ad(ic)[..3]), (&[300, 300, 360][..], &[0, 300, 420][..]));
        assert_monotonic(&tt, ids.ic, ic);
        assert_eq!(
            (
                ic.observed_pos,
                ic.observed_kind,
                ic.quay_changes(),
                ic.sources,
                ic.updated_at,
                snap.platform_changes(fri, ids.ic)
            ),
            (
                0,
                OBSERVED_DEP,
                &[(2, ids.bern5)][..],
                SOURCE_SIRI_ET | SOURCE_GTFS_RT,
                1_795_211_700,
                &[(2, "7".into(), "5".into())][..]
            )
        );
        let ic = run_merge(1_795_211_600).trip(fri, ids.ic).unwrap().clone();
        assert_eq!((dd(&ic), ic.sources), (vec![300, 300, 120, 120], SOURCE_SIRI_ET));
        let mk_ic = |arr: &[i32], dep: &[i32], rep: Vec<u8>, at: i64, cancelled: bool| {
            let mut l = TripLive::from_delays(arr, dep);
            (l.first_live, l.updated_at, l.cancelled) = (0, at, cancelled);
            mk_matched(fri, ids.ic, l, rep)
        };
        let (mut b, mut first) =
            (LiveSnapshotBuilder::new(), mk_ic(&[0, 600, 600, 600], &[600; 4], vec![3; 4], 100, false));
        (first.live.observed_pos, first.live.observed_kind) = (1, OBSERVED_ARR);
        b.push(first);
        assert_eq!(b.merge_forecasts(&tt, mk_ic(&[0; 4], &[0, -60_000, 0, 0], vec![3; 4], 200, false)), Merge::Merged);
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(ic.arr_delay_at(1), 600);
        assert_monotonic(&tt, ids.ic, ic);
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk_ic(&[120; 4], &[120; 4], vec![3; 4], 100, false));
        assert_eq!(
            b.merge_forecasts(
                &tt,
                mk_ic(&[0; 4], &[300, 300, 0, 0], vec![REPORTED_DEP, REPORTED_DEP, 0, 0], 200, false)
            ),
            Merge::Merged
        );
        let ic = b.snap.trip(fri, ids.ic).unwrap().clone();
        assert_eq!((ic.dep_delay_at(0), ic.arr_delay_at(1), ic.dep_delay_at(2)), (300, 120, 120));
        assert_monotonic(&tt, ids.ic, &ic);
        assert!(
            b.merge_forecasts(&tt, mk_ic(&[0; 4], &[0; 4], vec![0; 4], 150, true)) == Merge::Kept
                && !b.snap.trip(fri, ids.ic).unwrap().cancelled
        );
        assert!(
            b.merge_forecasts(&tt, mk_ic(&[0; 4], &[0; 4], vec![0; 4], 300, true)) == Merge::Merged
                && b.snap.trip(fri, ids.ic).unwrap().cancelled
                && b.snap.trip(fri, ids.ic).unwrap().dep_delay_at(0) == 300
        );
        let wins = |old: MatchedTrip, new: MatchedTrip| {
            let mut b = LiveSnapshotBuilder { gtfs_wins: true, ..Default::default() };
            b.push(old);
            assert_eq!(b.merge_forecasts(&tt, MatchedTrip { own_timestamp: false, ..new }), Merge::Merged);
            let ic = b.snap.trip(fri, ids.ic).unwrap().clone();
            assert_monotonic(&tt, ids.ic, &ic);
            assert_eq!(ic.sources & SOURCE_GTFS_RT, SOURCE_GTFS_RT);
            ic
        };
        let mut old = mk_ic(&[0, 600, 600, 600], &[600; 4], vec![3; 4], 900, false);
        (old.live.observed_pos, old.live.observed_kind) = (0, OBSERVED_DEP);
        old.live.set_skipped(2, true);
        old.live.set_quay(2, ids.bern5);
        let ic = wins(old.clone(), mk_ic(&[0, 60, 60, 60], &[60; 4], vec![0, 0, 3, 0], 200, false));
        assert_eq!((dd(&ic), ad(&ic)), (vec![600, 60, 60, 60], vec![0, 60, 60, 60]));
        assert!(ic.observed_pos == 0 && !ic.is_stop_skipped(2) && ic.quay_at(2) == ids.bern5 && ic.updated_at == 200);
        let new =
            MatchedTrip { first_reported: 2, ..mk_ic(&[0, 0, 60, 60], &[0, 0, 60, 60], vec![0, 0, 3, 0], 200, false) };
        assert_eq!(dd(&wins(old.clone(), new)), [600, 600, 60, 60]);
        assert!(wins(old.clone(), mk_ic(&[0; 4], &[0; 4], vec![0; 4], 200, true)).cancelled);
        // the bus's stops are 4 and 11 min apart: 10 min late before, on time again at the last stop but one
        let bus = |delay: i32, observed: i16, first: u16, reported: Vec<u8>| {
            let mut l = TripLive::uniform(3, delay);
            (l.observed_pos, l.observed_kind, l.updated_at) =
                (observed, if observed < 0 { 0 } else { OBSERVED_DEP }, 100);
            MatchedTrip { first_reported: first, own_timestamp: false, ..mk_matched(fri, ids.bus, l, reported) }
        };
        for (observed, want) in [(-1, vec![240, 0, 0]), (0, vec![600, 360, 0])] {
            let mut b = LiveSnapshotBuilder { gtfs_wins: true, ..Default::default() };
            b.push(bus(600, observed, 0, vec![3; 3]));
            b.merge_forecasts(&tt, bus(0, -1, 1, vec![0, 3, 3]));
            let l = b.snap.trip(fri, ids.bus).unwrap();
            assert_eq!(dd(l), want, "measured at {observed}");
            assert_monotonic(&tt, ids.bus, l);
        }
        let new = |r2| MatchedTrip {
            first_reported: 1,
            ..mk_ic(&[0, 60, 60, 60], &[0, 60, 60, 60], vec![0, 3, r2, 0], 200, false)
        };
        assert!(
            !wins(old.clone(), new(0)).is_stop_skipped(2) && wins(old.clone(), new(REPORTED_SKIP)).is_stop_skipped(2)
        );
        old.live.cancelled = true;
        let mut b = LiveSnapshotBuilder { gtfs_wins: true, ..Default::default() };
        b.push(old.clone());
        b.merge_forecasts(&tt, MatchedTrip { own_timestamp: false, ..mk_ic(&[0; 4], &[0; 4], vec![0; 4], 200, true) });
        let ic = b.snap.trip(fri, ids.ic).unwrap();
        assert!(ic.cancelled && ic.updated_at == 200 && ic.sources & SOURCE_GTFS_RT != 0);
        let ic = wins(old, mk_ic(&[0, 60, 60, 60], &[60; 4], vec![3; 4], 200, false));
        assert!(!ic.cancelled && dd(&ic) == [600, 60, 60, 60]);
        tt.continuations = vec![
            Continuation { from: ids.bus, to: ids.bus + 1, service: NONE },
            Continuation { from: ids.bus + 1, to: ids.bus + 2, service: NONE },
        ]
        .into();
        let run_cont = |entries: &[ContIn]| {
            let mut b = LiveSnapshotBuilder::new();
            for &ContIn(tr, d, sk, op, ok, fl) in entries {
                let mut l = TripLive::uniform(3, d).with_skipped(sk);
                (l.observed_pos, l.observed_kind, l.first_live, l.sources) = (op, ok, fl, SOURCE_SIRI_ET);
                b.push(mk_matched(fri, tr, l, vec![3; 3]));
            }
            b.build_indexed(&tt)
        };
        let c = |tr, d| ContIn(tr, d, &[], -1, 0, 0);
        let s1 = run_cont(&[c(ids.bus, 1200)]);
        let n1 = s1.trip(fri, ids.bus + 1).unwrap();
        assert_eq!(
            (dd(n1), ad(n1), n1.first_live, n1.observed_pos, s1.trip(fri, ids.bus + 2).is_none()),
            (vec![300; 3], vec![300; 3], 0, -1, true)
        );
        let n2 = run_cont(&[c(ids.bus, 1200), c(ids.bus + 1, 60)]).trip(fri, ids.bus + 1).unwrap().clone();
        assert_eq!((dd(&n2), ad(&n2)), (vec![300, 60, 60], vec![300, 60, 60]));
        assert!(run_cont(&[c(ids.bus, 0)]).trip(fri, ids.bus + 1).is_none());
        let s4 = run_cont(&[c(ids.bus, 3000)]);
        assert_eq!(
            (dd(s4.trip(fri, ids.bus + 1).unwrap()), dd(s4.trip(fri, ids.bus + 2).unwrap())),
            (vec![2100; 3], vec![1200; 3])
        );
        assert_eq!(run_cont(&[c(ids.bus + 1, -1200)]).trip(fri, ids.bus + 1).unwrap().dep_delay_at(0), -900);
        for (sk, op, ok) in [(&[true, false, false][..], -1, 0), (&[][..], 0, OBSERVED_DEP)] {
            assert_eq!(
                dd(run_cont(&[c(ids.bus, 1200), ContIn(ids.bus + 1, 60, sk, op, ok, 0)])
                    .trip(fri, ids.bus + 1)
                    .unwrap()),
                [60; 3]
            );
        }
        let n8 = run_cont(&[c(ids.bus, 1200), ContIn(ids.bus + 1, 60, &[], 0, OBSERVED_ARR, 1)])
            .trip(fri, ids.bus + 1)
            .unwrap()
            .clone();
        assert_eq!((n8.arr_delay_at(0), n8.dep_delay_at(0), n8.dep_delay_at(1), n8.first_live), (60, 300, 60, 0));

        let mut b = Tb::new();
        let (every, st, st2) = (b.service(&[D20]), b.station("A", 8590010), b.station("B", 8590011));
        let (a, z, line) = (
            b.stop(st, &sl("90010"), "", "", Precision::Station),
            b.stop(st2, &sl("90011"), "", "", Precision::Station),
            b.line("7", Mode::Bus),
        );
        let times: Vec<_> = (0..6)
            .map(|k| {
                [format!("{}:{:02}", 10 + k / 2, (k % 2) * 30), format!("{}:{:02}", 10 + k / 2, (k % 2) * 30 + 15)]
            })
            .collect();
        let tts: Vec<_> = times.iter().map(|t| [t[0].as_str(), t[1].as_str()]).collect();
        let first = b.pattern(line, &[a, z], &(0..6).map(|k| ("r", "r", every, &tts[k][..])).collect::<Vec<_>>());
        let mut tt2 = b.finish();
        tt2.continuations =
            (0..5).map(|k| Continuation { from: first + k, to: first + k + 1, service: NONE }).collect();
        let (mut sb, mut live) = (LiveSnapshotBuilder::new(), TripLive::uniform(2, 7200));
        live.first_live = 0;
        sb.push(mk_matched(fri, first, live, vec![3; 2]));
        let snap = sb.build_indexed(&tt2);
        for k in 1..6u32 {
            assert_eq!(snap.trip(fri, first + k).unwrap().dep_delay_at(0), 7200 - 900 * k as i32);
        }
    }
}
