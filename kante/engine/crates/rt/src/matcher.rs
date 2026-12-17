//! Joining live journeys to the static timetable (`Matcher`) and building
//! immutable query-time overlays (`snapshot`).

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
        MatchOptions { time_tolerance: 90, max_time_offset: 1800, fallback_min_share: 0.8, max_delay: 3 * 3600, max_early: 1800, max_early_vs_plan: 600, trust_stop_refs: true }
    }
}

#[inline]
fn hash32(s: &str) -> u32 {
    let h = Fnv::bytes_ci(s);
    (h ^ (h >> 32)) as u32
}

#[derive(Default)]
struct StrIndex {
    entries: Vec<(u32, u32)>,
}

impl StrIndex {
    fn build(mut entries: Vec<(u32, u32)>) -> Self {
        entries.sort_unstable();
        entries.dedup();
        StrIndex { entries }
    }
    #[inline]
    fn candidates(&self, key: &str) -> impl Iterator<Item = u32> + '_ {
        let h = hash32(key);
        let lo = self.entries.partition_point(|e| e.0 < h);
        self.entries[lo..].iter().take_while(move |e| e.0 == h).map(|e| e.1)
    }
}

fn sloid_number(s: &str) -> Option<u32> {
    const P: &[u8] = b"ch:1:sloid:";
    let b = s.as_bytes();
    if b.len() <= P.len() || !b[..P.len()].eq_ignore_ascii_case(P) {
        return None;
    }
    let digits = &s[P.len()..];
    let end = digits.bytes().position(|c| !c.is_ascii_digit()).unwrap_or(digits.len());
    (1..=9).contains(&end).then(|| digits[..end].parse().ok()).flatten()
}

fn trailing_number(s: &str) -> Option<u32> {
    let tail = s.rsplit(':').next()?;
    ((1..=9).contains(&tail.len()) && tail.bytes().all(|c| c.is_ascii_digit())).then(|| tail.parse().ok()).flatten()
}

#[inline]
fn eq_label(a: &str, b: &str) -> bool { a.trim().eq_ignore_ascii_case(b.trim()) }

fn norm_label(s: &str) -> String {
    let n: String = s.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_lowercase).collect();
    for word in ["kante", "gleis", "steig", "perron", "quai", "voie", "binario", "platform"] {
        if let Some(rest) = n.strip_prefix(word).filter(|r| !r.is_empty()) {
            return rest.to_string();
        }
    }
    n
}

fn same_platform(a: &str, b: &str) -> bool {
    let (a, b) = (norm_label(a), norm_label(b));
    a == b || (!a.is_empty() && !b.is_empty() && (a.split('/').any(|p| p == b) || b.split('/').any(|p| p == a)))
}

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

fn planned_text(tt: &Timetable, s: StopIdx) -> String {
    let st = &tt.stops[s as usize];
    format!("{}{}", st.label, st.sectors)
}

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
                if !c.platform.is_empty() { prev.platform = c.platform.clone(); }
                if prev.arr_platform.is_empty() { prev.arr_platform = c.arr_platform.clone(); }
                if !c.quay_ref.is_empty() { prev.quay_ref = c.quay_ref.clone(); }
                prev.cancelled |= c.cancelled;
                prev.extra_call |= c.extra_call;
            }
            _ => out.push(c.clone()),
        }
    }
    Some(out)
}

#[derive(Clone, Copy)]
struct CallInfo { station: StationIdx, aimed: i64, aimed_is_dep: bool, extra: bool }

#[derive(Clone, Copy, Debug)]
struct Reported { t: i64, measured: bool, plan: i64 }

const FROZEN_MIN_HOP_S: i64 = 60;
const FROZEN_MAX_S: i64 = 10;

fn drop_frozen(rep: &mut [[Option<Reported>; 2]]) -> u16 {
    let (mut dropped, mut last) = (0, None::<(Reported, usize)>);
    for (p, slot) in rep.iter_mut().enumerate() {
        for k in 0..2 {
            let Some(r) = slot[k] else { continue };
            if let Some((l, lp)) = last {
                let hop = lp < p && (k == 0 || slot[0].is_none());
                if hop && r.plan - l.plan >= FROZEN_MIN_HOP_S && r.t - l.t < FROZEN_MAX_S {
                    slot[k] = None;
                    dropped += 1;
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
struct Score { on_schedule: u32, aligned: u32 }

struct Candidate { trip: TripIdx, date: Date, score: Score, pos_call: Vec<u32> }

pub struct Matcher {
    sjyid: StrIndex,
    trip_id: StrIndex,
    stop_ref: StrIndex,
    sloid_station: HashMap<u32, StationIdx>,
    didok_station: HashMap<u32, StationIdx>,
    pub options: MatchOptions,
}

impl Matcher {
    pub fn new(tt: &Timetable) -> Self { Self::with_options(tt, MatchOptions::default()) }

    pub fn with_options(tt: &Timetable, options: MatchOptions) -> Self {
        let (mut sj, mut ti) = (Vec::with_capacity(tt.trips.len()), Vec::with_capacity(tt.trips.len()));
        for (i, t) in tt.trips.iter().enumerate() {
            let (s, g) = (tt.str(t.sjyid), tt.str(t.gtfs_id));
            if !s.is_empty() { sj.push((hash32(s), i as u32)); }
            if !g.is_empty() { ti.push((hash32(g), i as u32)); }
        }
        let (mut sr, mut sloid_station, mut didok_station) = (Vec::with_capacity(tt.stops.len() * 2), HashMap::new(), HashMap::new());
        for (i, st) in tt.stations.iter().enumerate() {
            if st.didok != 0 { didok_station.entry(st.didok).or_insert(i as StationIdx); }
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
        Matcher { sjyid: StrIndex::build(sj), trip_id: StrIndex::build(ti), stop_ref: StrIndex::build(sr), sloid_station, didok_station, options }
    }

    pub fn stops_of_ref<'a>(&'a self, tt: &'a Timetable, r: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        self.stop_ref.candidates(r).filter(move |&s| {
            let st = &tt.stops[s as usize];
            st.sloid.eq_ignore_ascii_case(r) || st.gtfs_id.eq_ignore_ascii_case(r)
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

    pub fn trips_of_journey<'a>(&'a self, tt: &'a Timetable, journey_ref: &'a str) -> impl Iterator<Item = TripIdx> + 'a {
        self.sjyid.candidates(journey_ref).filter(move |&t| tt.str(tt.trips[t as usize].sjyid).eq_ignore_ascii_case(journey_ref))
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
            if c.station == NONE || (c.extra && c.aimed == 0) {
                continue;
            }
            if let Some(p) = (cursor..n).find(|&p| station(p) == c.station && (c.aimed == 0 || diff(p, c) <= self.options.time_tolerance)) {
                (call_pos[ci], cursor) = (p as u32, p + 1);
                score.aligned += 1;
                score.on_schedule += (c.aimed != 0) as u32;
            }
        }
        if (score.aligned as usize) < calls.len() {
            let (mut next, mut hi, mut lo) = (vec![n; calls.len()], n, 0usize);
            for ci in (0..calls.len()).rev() {
                next[ci] = hi;
                if call_pos[ci] != u32::MAX { hi = call_pos[ci] as usize; }
            }
            for (ci, c) in calls.iter().enumerate() {
                if call_pos[ci] != u32::MAX {
                    lo = call_pos[ci] as usize + 1;
                } else if c.station != NONE && !c.extra && c.aimed != 0 {
                    if let Some((d, p)) = (lo..next[ci]).filter(|&p| station(p) == c.station).map(|p| (diff(p, c), p)).min() {
                        if d <= self.options.max_time_offset {
                            (call_pos[ci], lo) = (p as u32, p + 1);
                            score.aligned += 1;
                        }
                    }
                }
            }
        }
        let mut pos_call = vec![u32::MAX; n];
        for (ci, &p) in call_pos.iter().enumerate() {
            if p != u32::MAX { pos_call[p as usize] = ci as u32; }
        }
        Candidate { trip, date, score, pos_call }
    }

    fn call_infos(&self, tt: &Timetable, rt_calls: &[RtCall]) -> Vec<CallInfo> {
        rt_calls
            .iter()
            .map(|c| {
                let station = self.station_of_ref(tt, &c.stop_ref).unwrap_or(NONE);
                let (aimed, aimed_is_dep) = match (c.aimed_dep, c.aimed_arr) {
                    (Some(t), _) => (t, true),
                    (None, Some(t)) => (t, false),
                    (None, None) => (0, true),
                };
                CallInfo { station, aimed, aimed_is_dep, extra: c.extra_call }
            })
            .collect()
    }

    fn fallback_candidates(&self, tt: &Timetable, calls: &[CallInfo], anchor: usize, out: &mut Vec<(TripIdx, Date)>) {
        let c = &calls[anchor];
        let (day, tol) = (time::from_unix(c.aimed).0, self.options.time_tolerance as i32);
        for date in [day, day - 1] {
            if date < tt.start_date || date > tt.end_date() {
                continue;
            }
            let secs = (c.aimed - time::service_day_start_unix(date)) as i32;
            for &stop in &tt.stations[c.station as usize].stops {
                for &(pat, pos) in tt.stop_patterns(stop) {
                    let (p, col) = (&tt.patterns[pat as usize], 2 * pos as usize + c.aimed_is_dep as usize);
                    let at = |k: usize| tt.trip_times(p.trips_off + k as u32).get(col);
                    let (mut lo, mut hi) = (0usize, p.n_trips as usize);
                    while lo < hi {
                        let mid = (lo + hi) / 2;
                        if at(mid) < secs - tol { lo = mid + 1; } else { hi = mid; }
                    }
                    let mut k = lo;
                    while k < p.n_trips as usize && at(k) <= secs + tol {
                        let t = p.trips_off + k as u32;
                        if tt.trip_active(t, date) { out.push((t, date)); }
                        k += 1;
                    }
                }
            }
        }
    }

    pub fn apply(&self, tt: &Timetable, j: &RtJourney) -> Option<MatchedTrip> { self.explain(tt, j).ok() }

    pub fn explain(&self, tt: &Timetable, j: &RtJourney) -> Result<MatchedTrip, Unmatched> {
        let day = time::parse_date(&j.operating_day).ok_or(Unmatched::BadDay)?;
        if day < tt.start_date - 1 || day > tt.end_date() + 1 {
            return Err(Unmatched::BadDay);
        }
        let merged = merge_split_calls(&j.calls);
        let rt_calls: &[RtCall] = merged.as_deref().unwrap_or(&j.calls);
        let calls = self.call_infos(tt, rt_calls);
        let (n_calls, n_known, has_times) = (calls.len() as u32, calls.iter().filter(|c| !c.extra && c.station != NONE).count() as u32, calls.iter().any(|c| c.aimed != 0));
        if !j.trip_id.is_empty() {
            if let Some(t) = self.trip_of_gtfs_id(tt, &j.trip_id).filter(|&t| tt.trip_active(t, day)) {
                let cand = self.align(tt, t, day, &calls);
                if n_calls == 0 || cand.score.aligned > 0 {
                    return Ok(self.overlay(tt, j, rt_calls, &cand, MatchMethod::TripId, n_calls));
                }
            }
        }
        let mut id_known = false;
        if !j.journey_ref.is_empty() && (has_times || !j.extra) {
            let (mut best, mut on_day) = (None::<Candidate>, (0u32, NONE));
            for t in self.trips_of_journey(tt, &j.journey_ref) {
                id_known = true;
                for date in [day, day - 1, day + 1] {
                    if !tt.trip_active(t, date) { continue; }
                    if date == day { on_day = (on_day.0 + 1, t); }
                    let cand = self.align(tt, t, date, &calls);
                    if best.as_ref().is_none_or(|b| cand.score > b.score) { best = Some(cand); }
                }
            }
            if let Some(b) = best {
                if if has_times { b.score.on_schedule > 0 } else { b.score.aligned > 0 } {
                    return Ok(self.overlay(tt, j, rt_calls, &b, MatchMethod::JourneyId, n_calls));
                }
                if n_known == 0 && on_day.0 == 1 {
                    let cand = self.align(tt, on_day.1, day, &calls);
                    return Ok(self.overlay(tt, j, rt_calls, &cand, MatchMethod::JourneyId, n_calls));
                }
            }
        }
        if j.extra { return Err(Unmatched::Extra); }
        if n_known == 0 && n_calls > 0 && !id_known { return Err(Unmatched::NoStops); }
        if has_times && n_known >= 2 {
            let idx: Vec<usize> = (0..calls.len()).filter(|&i| !calls[i].extra && calls[i].station != NONE && calls[i].aimed != 0).collect();
            let (line, need, mut pairs) = (norm_line(&j.line_name), ((n_known as f32 * self.options.fallback_min_share).ceil() as u32).max(2), Vec::new());
            for anchor in [idx.first().copied(), idx.last().copied(), idx.get(idx.len() / 2).copied()].into_iter().flatten() {
                pairs.clear();
                self.fallback_candidates(tt, &calls, anchor, &mut pairs);
                pairs.sort_unstable();
                pairs.dedup();
                let mut best: Option<(bool, Candidate)> = None;
                for &(t, date) in &pairs {
                    let cand = self.align(tt, t, date, &calls);
                    if cand.score.on_schedule < need { continue; }
                    let same_line = !line.is_empty() && norm_line(&tt.trip_line(t).name) == line;
                    let n_stops = tt.patterns[tt.trips[t as usize].pattern as usize].n_stops as u32;
                    if !same_line && !(cand.score.on_schedule >= n_known && n_stops == cand.score.on_schedule) { continue; }
                    if best.as_ref().is_none_or(|(l, b)| (same_line, cand.score) > (*l, b.score)) { best = Some((same_line, cand)); }
                }
                if let Some((_, b)) = best {
                    return Ok(self.overlay(tt, j, rt_calls, &b, MatchMethod::Fallback, n_calls));
                }
            }
        }
        Err(if id_known { Unmatched::IdDoesNotFit } else { Unmatched::NotFound })
    }

    pub fn extra_trip(&self, tt: &Timetable, j: &RtJourney) -> Option<ExtraTrip> {
        if j.journey_ref.is_empty() { return None; }
        let date = time::parse_date(&j.operating_day)?;
        let merged = merge_split_calls(&j.calls);
        let rt_calls: &[RtCall] = merged.as_deref().unwrap_or(&j.calls);
        let (mut calls, mut observed_pos, mut observed_kind, max_early) = (Vec::new(), -1i16, 0u8, self.options.max_early_vs_plan as i64);
        for c in rt_calls {
            let Some(station) = self.station_of_ref(tt, &c.stop_ref) else { continue };
            let first = *tt.stations[station as usize].stops.first()?;
            let stop = (!c.quay_ref.is_empty()).then(|| self.stops_of_ref(tt, &c.quay_ref).next()).flatten()
                .or_else(|| self.stops_of_ref(tt, &c.stop_ref).next())
                .or_else(|| (!c.platform.is_empty()).then(|| self.stop_by_label(tt, station, first, &c.platform)).flatten())
                .filter(|&s| tt.stops[s as usize].station == station)
                .unwrap_or(first);
            let fits = |t: Option<i64>, aimed: Option<i64>| t.filter(|&t| aimed.is_none_or(|a| t - a >= -max_early));
            let (actual_arr, actual_dep) = (fits(c.actual_arr, c.aimed_arr), fits(c.actual_dep, c.aimed_dep));
            let kind = if actual_arr.is_some() { kante_core::OBSERVED_ARR } else { 0 } | if actual_dep.is_some() { kante_core::OBSERVED_DEP } else { 0 };
            if kind != 0 && !c.cancelled {
                (observed_pos, observed_kind) = (calls.len() as i16, kind);
            }
            calls.push(ExtraCall {
                station, stop, platform: c.platform.clone(), aimed_arr: c.aimed_arr, aimed_dep: c.aimed_dep,
                arr: actual_arr.or(fits(c.expected_arr, c.aimed_arr)).or(c.aimed_arr),
                dep: actual_dep.or(fits(c.expected_dep, c.aimed_dep)).or(c.aimed_dep),
                skipped: c.cancelled,
            });
        }
        if calls.len() < 2 { return None; }
        let mut prev = i64::MIN;
        for c in &mut calls {
            for t in [&mut c.arr, &mut c.dep].into_iter().flatten() {
                *t = (*t).max(prev);
                prev = *t;
            }
        }
        let headsign = if !j.destination.is_empty() { j.destination.clone() } else { tt.stations[calls.last()?.station as usize].name.clone() };
        Some(ExtraTrip {
            id: format!("extra:{}", j.journey_ref), date, line: j.line_name.clone(), mode: siri_mode(&j.mode), headsign,
            cancelled: j.cancelled, calls, observed_pos, observed_kind, updated_at: j.recorded_at,
            inaccurate: j.prediction_inaccurate, congestion: j.in_congestion,
        })
    }

    fn stop_by_label(&self, tt: &Timetable, station: StationIdx, planned: StopIdx, name: &str) -> Option<StopIdx> {
        let ((label, sectors), modes, mut best) = (split_platform(name), tt.stops[planned as usize].modes, None::<(u32, StopIdx)>);
        for &s in &tt.stations[station as usize].stops {
            let st = &tt.stops[s as usize];
            if st.label.is_empty() { continue; }
            let (whole, split) = (same_platform(&st.label, name) && st.sectors.is_empty(), same_platform(&st.label, label));
            if !whole && !split { continue; }
            let rank = ((norm_label(&st.label) == norm_label(name) || norm_label(&st.label) == norm_label(label)) as u32 * 8)
                + ((whole || eq_label(&st.sectors, sectors)) as u32 * 4)
                + ((modes == 0 || st.modes & modes != 0) as u32 * 2)
                + (st.precision == Precision::Edge) as u32;
            if best.is_none_or(|(r, _)| rank > r) { best = Some((rank, s)); }
        }
        best.map(|(_, s)| s)
    }

    fn platform_change(&self, tt: &Timetable, planned: StopIdx, c: &RtCall) -> Option<(StopIdx, String, String)> {
        let (ps, name, r) = (&tt.stops[planned as usize], c.platform.trim(), if c.quay_ref.is_empty() { c.stop_ref.as_str() } else { c.quay_ref.as_str() });
        let (mut confirmed, mut other) = (false, None);
        for s in self.stops_of_ref(tt, r) {
            let st = &tt.stops[s as usize];
            if st.precision == Precision::Station || st.station != ps.station { continue; }
            if s == planned { confirmed = true; } else if other.is_none() { other = Some(s); }
        }
        if confirmed {
            return (ps.label.is_empty() && !name.is_empty()).then(|| (NONE, String::new(), name.to_string()));
        }
        let doubtful = name.is_empty() && ps.precision != Precision::Station;
        if let Some(s) = other.filter(|_| self.options.trust_stop_refs || !doubtful) {
            let st = &tt.stops[s as usize];
            if !ps.label.is_empty() && same_platform(&st.label, &ps.label) && eq_label(&st.sectors, &ps.sectors) {
                return None;
            }
            return Some((s, planned_text(tt, planned), if name.is_empty() { planned_text(tt, s) } else { name.to_string() }));
        }
        if name.is_empty() { return None; }
        let (label, sectors) = split_platform(name);
        let same_track = !ps.label.is_empty() && (same_platform(&ps.label, name) || same_platform(&ps.label, label));
        let same_sectors = sectors.is_empty() || ps.sectors.is_empty() || eq_label(&ps.sectors, sectors) || same_platform(&ps.label, name);
        if same_track && same_sectors { return None; }
        let found = self.stop_by_label(tt, ps.station, planned, name).filter(|&s| s != planned);
        if same_track {
            let s = found.filter(|&s| eq_label(&tt.stops[s as usize].sectors, sectors))?;
            return Some((s, planned_text(tt, planned), name.to_string()));
        }
        Some((found.unwrap_or(NONE), planned_text(tt, planned), name.to_string()))
    }

    fn overlay(&self, tt: &Timetable, j: &RtJourney, rt_calls: &[RtCall], cand: &Candidate, method: MatchMethod, n_calls: u32) -> MatchedTrip {
        let (trip, stops, times, base) = (cand.trip, tt.pattern_stops(tt.trips[cand.trip as usize].pattern), tt.trip_times(cand.trip), time::service_day_start_unix(cand.date));
        let n = stops.len();
        let mut live = TripLive::with_stops(n);
        (live.cancelled, live.updated_at, live.inaccurate, live.congestion) = (j.cancelled, j.recorded_at, j.prediction_inaccurate, j.in_congestion);
        let (mut changes, mut implausible, plausible, max_early_vs_plan) = (Vec::new(), 0u16, -self.options.max_early..=self.options.max_delay, self.options.max_early_vs_plan as i64);
        let sched = |p: usize, k: usize| base + times.get(2 * p + k) as i64;
        let mut rep: Vec<[Option<Reported>; 2]> = vec![[None, None]; n];
        for (p, &ci) in cand.pos_call.iter().enumerate() {
            if ci == u32::MAX { continue; }
            let c = &rt_calls[ci as usize];
            if c.cancelled {
                live.set_skipped(p, true);
            } else if !c.no_data {
                let mut take = |actual: Option<i64>, expected: Option<i64>, rel: Option<i32>, aimed: Option<i64>, sc: i64| {
                    let (t, measured) = match (actual, expected, rel) {
                        (Some(t), _, _) => (t, true),
                        (None, Some(t), _) => (t, false),
                        (None, None, Some(r)) => (sc + r as i64, false),
                        _ => return None,
                    };
                    let d = (t - sc).clamp(-1_000_000, 1_000_000) as i32;
                    let plan = aimed.unwrap_or(sc);
                    if plausible.contains(&d) && t - plan >= -max_early_vs_plan {
                        Some(Reported { t, measured, plan })
                    } else {
                        implausible += 1;
                        None
                    }
                };
                rep[p] = [take(c.actual_arr, c.expected_arr, c.arr_delay, c.aimed_arr, sched(p, 0)), take(c.actual_dep, c.expected_dep, c.dep_delay, c.aimed_dep, sched(p, 1))];
            }
        }
        implausible += drop_frozen(&mut rep);
        let (mut carry, mut first_reported, mut reported, mut at, mut fixed) = (None::<i32>, u16::MAX, vec![0u8; n], vec![0i64; 2 * n], vec![false; 2 * n]);
        for (p, &[arr, dep]) in rep.iter().enumerate() {
            if arr.is_some() || dep.is_some() {
                if first_reported == u16::MAX { first_reported = p as u16; }
                let kind = if arr.is_some_and(|r| r.measured) { kante_core::OBSERVED_ARR } else { 0 } | if dep.is_some_and(|r| r.measured) { kante_core::OBSERVED_DEP } else { 0 };
                if kind != 0 { (live.observed_pos, live.observed_kind) = (p as i16, kind); }
            }
            at[2 * p] = arr.map_or(sched(p, 0) + carry.unwrap_or(0) as i64, |r| r.t);
            if let Some(r) = arr { carry = Some((r.t - sched(p, 0)) as i32); }
            at[2 * p + 1] = dep.map_or(sched(p, 1) + carry.map_or(0, |c| c.max(0)) as i64, |r| r.t);
            if let Some(r) = dep { carry = Some((r.t - sched(p, 1)) as i32); }
            (fixed[2 * p], fixed[2 * p + 1]) = (arr.is_some(), dep.is_some());
            reported[p] |= (arr.is_some() as u8 * REPORTED_ARR) | (dep.is_some() as u8 * REPORTED_DEP);
        }
        let mut next = i64::MAX;
        for e in (0..2 * n).rev() {
            if fixed[e] { next = at[e]; } else if at[e] > next { at[e] = next; }
        }
        for e in 1..2 * n { at[e] = at[e].max(at[e - 1]); }
        for p in 0..n {
            live.set_arr_delay(p, (at[2 * p] - sched(p, 0)) as i32);
            live.set_dep_delay(p, (at[2 * p + 1] - sched(p, 1)) as i32);
            if live.is_stop_skipped(p) { reported[p] |= REPORTED_SKIP; }
        }
        let moved = (0..first_reported.min(n as u16) as usize).find(|&p| (p > 0 && live.arr_delay_at(p) != 0) || (p + 1 < n && live.dep_delay_at(p) != 0));
        live.first_live = match (moved, first_reported) { (Some(p), _) => p as i16, (None, u16::MAX) => -1, (None, f) => f as i16 };
        for (p, &ci) in cand.pos_call.iter().enumerate() {
            if ci != u32::MAX && !rt_calls[ci as usize].cancelled && !j.cancelled {
                if let Some((stop, planned, current)) = self.platform_change(tt, stops[p], &rt_calls[ci as usize]) {
                    if stop != NONE { live.set_quay(p, stop); }
                    if !same_platform(&planned, &current) { changes.push((p as u16, planned, current)); }
                }
            }
        }
        MatchedTrip {
            date: cand.date, trip, live, platform_changes: changes, method,
            calls: n_calls.min(u16::MAX as u32) as u16,
            aligned: cand.score.aligned.min(u16::MAX as u32) as u16,
            on_schedule: cand.score.on_schedule.min(u16::MAX as u32) as u16,
            implausible, own_timestamp: j.recorded_at_own, first_reported, reported,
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
    use kante_core::time::{self, Date, Secs};
    use kante_core::{DelayBounds, DelayIndex, DerivedSlot, ExtraTrip, LiveView, Timetable, TripIdx, TripLive, NONE, OBSERVED_DEP, SOURCE_GTFS_RT, SOURCE_SIRI_ET};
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
        fn write_u32(&mut self, v: u32) { self.0 = (self.0.rotate_left(32) ^ v as u64).wrapping_mul(0x9e37_79b9_7f4a_7c15); }
        #[inline]
        fn write_i32(&mut self, v: i32) { self.write_u32(v as u32); }
        #[inline]
        fn finish(&self) -> u64 { self.0 ^ (self.0 >> 29) }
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
        pub fn len(&self) -> usize { self.trips.len() }
        pub fn is_empty(&self) -> bool { self.trips.is_empty() }
        pub fn iter(&self) -> impl Iterator<Item = (Date, TripIdx, &TripLive)> { self.trips.iter().map(|(&(d, t), l)| (d, t, l)) }
        pub fn platform_changes(&self, date: Date, trip: TripIdx) -> &[(u16, String, String)] { self.changes.get(&(date, trip)).map(Vec::as_slice).unwrap_or(&[]) }
        pub fn late_trips(&self) -> &[(Date, TripIdx, Secs)] { &self.late }
        pub fn common_max_delay(&self) -> Secs { self.common_max_delay }
        pub fn timestamp(&self) -> i64 { self.feeds.iter().map(|f| f.timestamp).max().unwrap_or(0) }
    }

    impl LiveView for LiveSnapshot {
        #[inline]
        fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> { self.trips.get(&(date, trip)) }
        #[inline]
        fn max_delay(&self) -> Secs { self.max_delay }
        fn delay_bounds(&self, date: Date) -> DelayBounds<'_> { self.bounds.get(date) }
        fn extras(&self) -> &[ExtraTrip] { &self.extras }
        fn extra(&self, id: &str) -> Option<&ExtraTrip> { self.extra_ids.get(id).map(|&i| &self.extras[i]) }
        fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
            for (&(d, t), l) in &self.trips { f(d, t, l); }
            true
        }
        fn derived(&self) -> Option<&DerivedSlot> { Some(&self.derived) }
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum Merge { Added, Merged, Kept }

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
        pub fn matched(&self) -> usize { self.by_trip_id + self.by_journey_id + self.by_fallback }
    }

    #[derive(Default)]
    pub struct LiveSnapshotBuilder {
        pub(crate) snap: LiveSnapshot,
        pub duplicates: usize,
    }

    impl LiveSnapshotBuilder {
        pub fn new() -> Self { Self::default() }
        pub fn with_capacity(n: usize) -> Self {
            let mut b = Self::default();
            b.snap.trips.reserve(n);
            b
        }
        pub fn feed(&mut self, meta: FeedMeta) { self.snap.feeds.push(meta); }
        pub fn len(&self) -> usize { self.snap.trips.len() }
        pub fn is_empty(&self) -> bool { self.snap.trips.is_empty() }
        pub fn build(self) -> LiveSnapshot { self.finish(None) }
        pub fn build_indexed(self, tt: &Timetable) -> LiveSnapshot { self.finish(Some(tt)) }

        pub fn push(&mut self, m: MatchedTrip) {
            let key = (m.date, m.trip);
            if m.platform_changes.is_empty() { self.snap.changes.remove(&key); } else { self.snap.changes.insert(key, m.platform_changes); }
            if self.snap.trips.insert(key, m.live).is_some() { self.duplicates += 1; }
        }

        pub fn push_if_absent(&mut self, m: MatchedTrip) -> bool {
            let key = (m.date, m.trip);
            if self.snap.trips.contains_key(&key) {
                self.duplicates += 1;
                return false;
            }
            if !m.platform_changes.is_empty() { self.snap.changes.insert(key, m.platform_changes); }
            self.snap.trips.insert(key, m.live);
            true
        }

        pub fn merge_forecasts(&mut self, tt: &Timetable, m: MatchedTrip) -> Merge {
            let key = (m.date, m.trip);
            let Some(old) = self.snap.trips.get_mut(&key) else {
                if !m.platform_changes.is_empty() { self.snap.changes.insert(key, m.platform_changes); }
                self.snap.trips.insert(key, m.live);
                return Merge::Added;
            };
            self.duplicates += 1;
            let (new, n) = (&m.live, old.len());
            if !m.own_timestamp || new.updated_at <= old.updated_at || new.len() != n || m.reported.len() != n {
                return Merge::Kept;
            }
            if new.cancelled != old.cancelled {
                (old.cancelled, old.updated_at, old.sources) = (new.cancelled, new.updated_at, old.sources | SOURCE_GTFS_RT);
                return Merge::Merged;
            }
            if old.cancelled || m.reported.iter().all(|&r| r == 0) {
                return Merge::Kept;
            }
            (old.updated_at, old.sources) = (new.updated_at, old.sources | SOURCE_GTFS_RT);
            let obs = old.observed_pos;
            let first_arr = (obs + 1).max(0) as usize;
            let first_dep = if obs >= 0 && old.observed_kind & OBSERVED_DEP == 0 { obs as usize } else { first_arr };
            let (times, mut prev, mut changed) = (tt.trip_times(m.trip), None::<i64>, false);
            for (p, &r) in m.reported.iter().enumerate().take(n) {
                let (sa, sd) = (times.get(2 * p) as i64, times.get(2 * p + 1) as i64);
                let mut oa = old.arr_delay_at(p);
                if p >= first_arr {
                    let want = if r & REPORTED_ARR != 0 { new.arr_delay_at(p) } else { oa } as i64;
                    let a = prev.map_or(want, |t| want.max(t - sa)) as i32;
                    if a != oa {
                        old.set_arr_delay(p, a);
                        oa = a;
                        changed = true;
                    }
                }
                prev = Some(prev.map_or(sa + oa as i64, |t| t.max(sa + oa as i64)));
                let mut od = old.dep_delay_at(p);
                if p >= first_dep {
                    let want = if r & REPORTED_DEP != 0 { new.dep_delay_at(p) } else { od } as i64;
                    let d = prev.map_or(want, |t| want.max(t - sd)) as i32;
                    if d != od {
                        old.set_dep_delay(p, d);
                        od = d;
                        changed = true;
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
            if changed { Merge::Merged } else { Merge::Kept }
        }

        pub fn push_extra(&mut self, e: ExtraTrip) {
            match self.snap.extra_ids.get(&e.id) {
                Some(&i) => self.snap.extras[i] = e,
                None => {
                    self.snap.extra_ids.insert(e.id.clone(), self.snap.extras.len());
                    self.snap.extras.push(e);
                }
            }
        }

        fn carry_on(&mut self, tt: &Timetable) {
            let mut work: Vec<Key> = self.snap.trips.keys().copied().filter(|&(_, t)| !tt.continuations_from(t).is_empty()).collect();
            let mut dates: HashMap<TripIdx, Vec<Date>> = HashMap::new();
            for &(d, t) in self.snap.trips.keys() { dates.entry(t).or_default().push(d); }
            for c in &tt.continuations {
                for &db in dates.get(&c.to).map(Vec::as_slice).unwrap_or(&[]) {
                    for dd in [0, 1, -1] {
                        if !self.snap.trips.contains_key(&(db - dd, c.from)) { work.push((db - dd, c.from)); }
                    }
                }
            }
            let mut budget = 16 * (work.len() + 1024);
            while let Some((date, a)) = work.pop() {
                if budget == 0 { break; }
                budget -= 1;
                let (ta, n) = (tt.trip_times(a), tt.trip_times(a).len() / 2);
                if n == 0 { continue; }
                let (delay, sources, updated_at, inaccurate) = match self.snap.trips.get(&(date, a)) {
                    Some(la) if la.cancelled || la.len() != n || la.is_skipped(n - 1) => continue,
                    Some(la) => (la.arr_delay_at(n - 1), la.sources, la.updated_at, la.inaccurate),
                    None if tt.trip_active(a, date) => (0, 0, 0, false),
                    None => continue,
                };
                let (sched_arr, start_a) = (ta.get(2 * (n - 1)) as i64, time::service_day_start_unix(date));
                let arrives = sched_arr + delay as i64;
                for c in tt.continuations_from(a) {
                    if c.service != NONE && !tt.service_active(c.service, date) { continue; }
                    let (b, tb) = (c.to, tt.trip_times(c.to));
                    if tb.len() < 4 { continue; }
                    let dep0 = tb.get(1) as i64;
                    let Some((db, shift)) = [0, 1, -1].into_iter()
                        .map(|dd| (date + dd, time::service_day_start_unix(date + dd) - start_a))
                        .find(|&(db, shift)| tt.trip_active(b, db) && (0..=3 * 3600).contains(&(dep0 + shift - sched_arr)))
                    else { continue };
                    let (key, floor) = ((db, b), arrives - shift);
                    let changed = match self.snap.trips.get_mut(&key) {
                        Some(lb) if lb.cancelled || lb.is_skipped(0) || lb.observed_pos > 0 || (lb.observed_pos == 0 && lb.observed_kind & OBSERVED_DEP != 0) => false,
                        Some(lb) => {
                            let (m, mut first_moved) = (lb.len().min(tb.len() / 2), None);
                            for p in 0..m {
                                for k in 0..2 {
                                    if p == 0 && k == 0 && lb.observed_pos == 0 { continue; }
                                    let d = if k == 0 { lb.arr_delay_at(p) } else { lb.dep_delay_at(p) };
                                    if (tb.get(2 * p + k) as i64 + d as i64) < floor {
                                        let nd = (floor - tb.get(2 * p + k) as i64) as i32;
                                        if k == 0 { lb.set_arr_delay(p, nd); } else { lb.set_dep_delay(p, nd); }
                                        first_moved.get_or_insert(p as i16);
                                    }
                                }
                            }
                            if let Some(p) = first_moved {
                                if lb.first_live < 0 || p < lb.first_live { lb.first_live = p; }
                            }
                            first_moved.is_some()
                        }
                        None => {
                            let lag = (floor - dep0).max(0) as i32;
                            if lag > 0 {
                                let mut carried = TripLive::uniform(tb.len() / 2, lag);
                                (carried.first_live, carried.updated_at, carried.sources, carried.inaccurate) = (0, updated_at, sources, inaccurate);
                                self.snap.trips.insert(key, carried);
                            }
                            lag > 0
                        }
                    };
                    if changed && !tt.continuations_from(b).is_empty() { work.push(key); }
                }
            }
        }

        fn finish(mut self, tt: Option<&Timetable>) -> LiveSnapshot {
            if let Some(tt) = tt { self.carry_on(tt); }
            let (mut max, mut common, mut late) = (0, 0, Vec::new());
            for (&(date, trip), l) in &self.snap.trips {
                if l.cancelled { continue; }
                let worst = l.dep_delays().enumerate().filter(|&(p, _)| !l.is_stop_skipped(p)).map(|(_, d)| d).max().unwrap_or(0).max(0);
                max = max.max(worst);
                if worst >= LATE_THRESHOLD { late.push((date, trip, worst)); } else { common = common.max(worst); }
            }
            late.sort_unstable_by_key(|&(d, t, w)| (-w, d, t));
            (self.snap.max_delay, self.snap.common_max_delay, self.snap.late) = (max, common, late);
            self.snap.bounds = DelayIndex::build(tt, self.snap.trips.iter().map(|(&(d, t), l)| (d, t, l)));
            self.snap
        }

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
                    if primary { self.push(m); } else { self.merge_forecasts(tt, m); }
                }
                None => {
                    counts.unmatched += 1;
                    if primary && j.extra {
                        if let Some(e) = matcher.extra_trip(tt, j) {
                            counts.extras += 1;
                            self.push_extra(e);
                        }
                    }
                }
            }
        }

        pub fn add_siri_et<R: std::io::BufRead>(&mut self, tt: &Timetable, matcher: &Matcher, r: R) -> anyhow::Result<MatchCounts> {
            let mut counts = MatchCounts::default();
            let meta = crate::siri::parse_siri_et_auto(r, |j| self.add_journey(tt, matcher, &j, true, &mut counts))?;
            self.feed(meta);
            Ok(counts)
        }

        pub fn add_gtfs_rt(&mut self, tt: &Timetable, matcher: &Matcher, bytes: &[u8]) -> anyhow::Result<MatchCounts> {
            let mut counts = MatchCounts::default();
            let meta = crate::gtfsrt::parse_gtfs_rt(bytes, |j| self.add_journey(tt, matcher, &j, false, &mut counts))?;
            self.feed(meta);
            Ok(counts)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::snapshot::*;
    use super::*;
    use crate::gtfsrt::enc::*;
    use crate::siri::parse_time;
    use kante_core::time::{parse_date, parse_hms};
    use kante_core::*;

    fn day(s: &str) -> Date { parse_date(s).unwrap() }
    fn t(s: &str) -> Option<i64> { Some(parse_time(format!("{s}+01:00").as_bytes()).unwrap()) }
    fn call(stop: &str, aimed_arr: &str, aimed_dep: &str) -> RtCall {
        let p = |s: &str| (!s.is_empty()).then(|| t(s).unwrap());
        RtCall { stop_ref: stop.into(), aimed_arr: p(aimed_arr), aimed_dep: p(aimed_dep), ..Default::default() }
    }

    struct Tb { tt: Timetable }
    impl Tb {
        fn new() -> Self {
            let mut tt = Timetable { feed_version: "test".into(), start_date: day("2026-11-01"), n_days: 60, service_words: 1, ..Default::default() };
            tt.strings.push(String::new());
            tt.agencies.push(Agency { gtfs_id: "11".into(), name: "SBB".into() });
            Tb { tt }
        }
        fn station(&mut self, name: &str, didok: u32) -> StationIdx {
            self.tt.stations.push(Station { gtfs_id: format!("Parent{didok}"), name: name.into(), pos: Default::default(), didok, stops: vec![], weight: 1, modes: 0 });
            self.tt.stations.len() as u32 - 1
        }
        fn stop(&mut self, station: StationIdx, sloid: &str, label: &str, sectors: &str, precision: Precision) -> StopIdx {
            let i = self.tt.stops.len() as u32;
            self.tt.stops.push(Stop {
                gtfs_id: if sectors.is_empty() { sloid.to_string() } else { format!("{sloid}_gen:{sloid}_pf:{label}{sectors}") },
                sloid: sloid.into(), station, pos: Default::default(), label: label.into(), sectors: sectors.into(), precision, compass: -1, access: QuayAccess::Unknown, modes: 0,
            });
            self.tt.stations[station as usize].stops.push(i);
            i
        }
        fn line(&mut self, name: &str, mode: Mode) -> LineIdx {
            self.tt.lines.push(Line { gtfs_route_id: name.into(), name: name.into(), category: String::new(), mode, route_type: 0, agency: 0 });
            self.tt.lines.len() as u32 - 1
        }
        fn service(&mut self, days: &[&str]) -> ServiceIdx {
            self.tt.service_bits.push(days.iter().fold(0u64, |w, d| w | (1 << (day(d) - self.tt.start_date))));
            self.tt.service_bits.len() as u32 - 1
        }
        fn intern(&mut self, s: &str) -> StrIdx {
            self.tt.strings.push(s);
            self.tt.strings.len() as u32 - 1
        }
        fn pattern(&mut self, line: LineIdx, stops: &[StopIdx], trips: &[(&str, &str, ServiceIdx, &[&str])]) -> TripIdx {
            let (pat, first, mode_bit) = (self.tt.patterns.len() as u32, self.tt.trips.len() as u32, self.tt.lines[line as usize].mode.bit());
            self.tt.patterns.push(Pattern { line, stops_off: self.tt.pattern_stops.len() as u32, n_stops: stops.len() as u16, trips_off: first, n_trips: trips.len() as u32 });
            for &s in stops {
                self.tt.pattern_stops.push(s);
                self.tt.pattern_flags.push(0);
                self.tt.stops[s as usize].modes |= mode_bit;
            }
            for (gtfs_id, sjyid, service, times) in trips {
                let (g, s) = (self.intern(gtfs_id), self.intern(sjyid));
                self.tt.trips.push(Trip { pattern: pat, service: *service, headsign: 0, short_name: 0, gtfs_id: g, sjyid: s, flags: 0, headway_s: 0, pad: 0 });
                for t in *times {
                    let (a, d) = t.split_once(' ').unwrap_or((t, t));
                    self.tt.times.push(parse_hms(&format!("{a}:00")).unwrap());
                    self.tt.times.push(parse_hms(&format!("{d}:00")).unwrap());
                }
            }
            first
        }
        fn finish(mut self) -> Timetable {
            let mut per_stop: Vec<Vec<(PatternIdx, u16)>> = vec![vec![]; self.tt.stops.len()];
            for (p, pat) in self.tt.patterns.iter().enumerate() {
                for k in 0..pat.n_stops as usize { per_stop[self.tt.pattern_stops[pat.stops_off as usize + k] as usize].push((p as u32, k as u16)); }
            }
            for v in per_stop {
                self.tt.stop_pattern_off.push(self.tt.stop_patterns.len() as u32);
                self.tt.stop_patterns.extend(v);
            }
            self.tt.stop_pattern_off.push(self.tt.stop_patterns.len() as u32);
            let all = std::mem::take(&mut self.tt.times).to_vec();
            self.tt.set_times(&all);
            self.tt
        }
    }

    struct Ids { ic: TripIdx, ic_sat: TripIdx, bus: TripIdx, night: TripIdx, bern7: StopIdx, bern5: StopIdx, bern12ac: StopIdx, bern12df: StopIdx, bay_a: StopIdx, bay_c: StopIdx }

    fn bern() -> (Timetable, Ids) {
        let mut b = Tb::new();
        let (fri, sat, both) = (b.service(&["2026-11-20"]), b.service(&["2026-11-21"]), b.service(&["2026-11-20", "2026-11-21"]));
        let (geneve, lausanne, bern, zurich) = (b.station("Genève", 8501008), b.station("Lausanne", 8501120), b.station("Bern", 8507000), b.station("Zürich HB", 8503000));
        let (ge4, ls5, bern7, bern5, bern12ac, bern12df, zh33) = (
            b.stop(geneve, "ch:1:sloid:1008:3:4", "4", "", Precision::Edge), b.stop(lausanne, "ch:1:sloid:1120:3:5", "5", "", Precision::Edge),
            b.stop(bern, "ch:1:sloid:7000:4:7", "7", "", Precision::Edge), b.stop(bern, "ch:1:sloid:7000:3:5", "5", "", Precision::Edge),
            b.stop(bern, "ch:1:sloid:7000:7:12", "12", "A-C", Precision::Edge), b.stop(bern, "ch:1:sloid:7000:7:12", "12", "D-F", Precision::Edge),
            b.stop(zurich, "ch:1:sloid:3000:501:33", "33", "", Precision::Edge),
        );
        let (bbf, bruck, hint) = (b.station("Bern, Bahnhof", 8576646), b.station("Bern, Brückfeld", 8590002), b.station("Hinterkappelen, Post", 8590003));
        let (bay_a, bay_c, bruck0, hint0) = (
            b.stop(bbf, "ch:1:sloid:76646:0:1", "A", "", Precision::Edge), b.stop(bbf, "ch:1:sloid:76646:0:3", "C", "", Precision::Edge),
            b.stop(bruck, "ch:1:sloid:90002", "", "", Precision::Station), b.stop(hint, "8590003", "", "", Precision::Station),
        );
        let (ic1, l101, m1) = (b.line("IC 1", Mode::Rail), b.line("101", Mode::Bus), b.line("M1", Mode::Bus));
        let ic = b.pattern(ic1, &[ge4, ls5, bern7, zh33], &[
            ("ic733.sat", "ch:1:sjyid:100001:733-001", sat, &["21:10", "21:46 21:48", "22:56 23:02", "23:58"]),
            ("ic733.fri", "CH:1:sjyid:100001:733-001", fri, &["21:42", "22:18 22:20", "23:26 23:32", "24:28"]),
        ]);
        let bus = b.pattern(l101, &[bay_a, bruck0, hint0], &[
            ("bus101.1", "ch:1:sjyid:100602:plan:aaa", both, &["22:30", "22:34", "22:45"]),
            ("bus101.2", "ch:1:sjyid:100602:plan:bbb", both, &["23:00", "23:04", "23:15"]),
            ("bus101.3", "ch:1:sjyid:100602:plan:ccc", both, &["23:30", "23:34", "23:45"]),
        ]);
        let night = b.pattern(m1, &[bay_c, bruck0], &[("m1.night", "ch:1:sjyid:100602:plan:night", fri, &["24:25", "24:31"])]);
        (b.finish(), Ids { ic_sat: ic, ic: ic + 1, bus, night, bern7, bern5, bern12ac, bern12df, bay_a, bay_c })
    }

    fn ic733() -> RtJourney {
        let mut calls = vec![
            call("ch:1:sloid:1008", "", "2026-11-20T21:42:00"),
            call("ch:1:sloid:1120", "2026-11-20T22:18:00", "2026-11-20T22:20:00"),
            call("ch:1:sloid:7000", "2026-11-20T23:26:00", "2026-11-20T23:32:00"),
            call("ch:1:sloid:3000", "2026-11-21T00:28:00", ""),
        ];
        (calls[0].recorded, calls[0].actual_dep, calls[0].platform) = (true, t("2026-11-20T21:43:12"), "4".into());
        (calls[1].recorded, calls[1].actual_arr, calls[1].actual_dep) = (true, t("2026-11-20T22:21:00"), t("2026-11-20T22:24:30"));
        (calls[2].expected_arr, calls[2].expected_dep, calls[2].platform) = (t("2026-11-20T23:29:00"), t("2026-11-20T23:33:00"), "7".into());
        RtJourney {
            journey_ref: "ch:1:sjyid:100001:733-001".into(), operating_day: "2026-11-20".into(),
            line_name: "IC 1".into(), monitored: true, recorded_at: 1_795_211_640, calls, ..Default::default()
        }
    }

    fn assert_no_time_travel(tt: &Timetable, got: &MatchedTrip) {
        let (times, mut prev) = (tt.trip_times(got.trip), i64::MIN);
        for p in 0..got.live.len() {
            for (k, d) in [(0, got.live.arr_delay_at(p)), (1, got.live.dep_delay_at(p))] {
                let at = times.get(2 * p + k) as i64 + d as i64;
                assert!(at >= prev, "pos {p} ({k}) at {at} < {prev}");
                prev = at;
            }
        }
    }

    fn mk_matched(date: Date, trip: TripIdx, live: TripLive, reported: Vec<u8>) -> MatchedTrip {
        let n = live.len() as u16;
        MatchedTrip { date, trip, live, platform_changes: vec![], method: MatchMethod::TripId, calls: n, aligned: n, on_schedule: n, implausible: 0, own_timestamp: true, first_reported: 0, reported }
    }

    #[test]
    fn journey_id_picks_the_variant_of_the_day() {
        let (tt, ids) = bern();
        let got = Matcher::new(&tt).explain(&tt, &ic733()).unwrap();
        assert_eq!((got.trip, got.date, got.method, got.calls, got.aligned, got.on_schedule), (ids.ic, day("2026-11-20"), MatchMethod::JourneyId, 4, 4, 4));
        let l = &got.live;
        assert!(!l.cancelled && !l.has_skipped() && !l.has_quay_changes() && got.platform_changes.is_empty());
        assert_eq!((l.dep_delays().collect::<Vec<_>>(), l.arr_delays().collect::<Vec<_>>()), (vec![72, 270, 60, 60], vec![0, 180, 180, 60]));
        assert_eq!((l.observed_pos, l.observed_kind, l.updated_at), (1, OBSERVED_ARR | OBSERVED_DEP, 1_795_211_640));
    }

    #[test]
    fn platform_change_by_name_resolves_to_the_stop() {
        let (tt, ids) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        for (pf, quay, change) in [
            ("5", Some(ids.bern5), Some(("7", "5"))),
            ("49", None, Some(("7", "49"))),
            ("12D-F", Some(ids.bern12df), Some(("7", "12D-F"))),
            ("12", Some(ids.bern12ac), Some(("7", "12"))),
            ("7A", None, None),
        ] {
            j.calls[2].platform = pf.into();
            let got = m.apply(&tt, &j).unwrap();
            assert_eq!(got.live.quay_at(2), quay.unwrap_or(NONE), "{pf}");
            assert_eq!(got.platform_changes, change.map(|(a, b)| vec![(2, a.into(), b.into())]).unwrap_or_default(), "{pf}");
        }
    }

    #[test]
    fn the_stop_reference_decides_about_the_place() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let bus = |stop_ref: &str, platform: &str| {
            let mut j = RtJourney {
                journey_ref: "ch:1:sjyid:100602:plan:bbb".into(), operating_day: "2026-11-20".into(),
                calls: vec![call(stop_ref, "", "2026-11-20T23:00:00"), call("ch:1:sloid:90002", "2026-11-20T23:04:00", "2026-11-20T23:04:00")], ..Default::default()
            };
            j.calls[0].platform = platform.into();
            m.apply(&tt, &j).unwrap()
        };
        assert!(!bus("ch:1:sloid:76646:0:1", "1").live.has_quay_changes());
        let g = bus("ch:1:sloid:76646:0:3", "");
        assert_eq!((g.live.quay_changes(), g.platform_changes), (&[(0, ids.bay_c)][..], vec![(0, "A".into(), "C".into())]));
        let g = bus("ch:1:sloid:76646:0:3", "Kante C");
        assert_eq!((g.live.quay_at(0), g.platform_changes), (ids.bay_c, vec![(0, "A".into(), "Kante C".into())]));
        let cautious = Matcher::with_options(&tt, MatchOptions { trust_stop_refs: false, ..Default::default() });
        let mut j = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:bbb".into(), operating_day: "2026-11-20".into(),
            calls: vec![call("ch:1:sloid:76646:0:3", "", "2026-11-20T23:00:00")], ..Default::default()
        };
        assert!(!cautious.apply(&tt, &j).unwrap().live.has_quay_changes());
        j.calls[0].platform = "C".into();
        assert_eq!(cautious.apply(&tt, &j).unwrap().live.quay_at(0), ids.bay_c);
        assert_eq!(bus("ch:1:sloid:76646", "C").live.quay_at(0), ids.bay_c);
        assert!(!bus("ch:1:sloid:76646", "Kante A").live.has_quay_changes());
        let mut j2 = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:bbb".into(), operating_day: "2026-11-20".into(),
            calls: vec![call("ch:1:sloid:76646:0:1", "", "2026-11-20T23:00:00"), call("ch:1:sloid:90002", "2026-11-20T23:04:00", "2026-11-20T23:04:00")], ..Default::default()
        };
        j2.calls[1].platform = "B".into();
        let g = m.apply(&tt, &j2).unwrap();
        assert!(!g.live.has_quay_changes() && g.platform_changes == vec![(1, String::new(), "B".into())]);
        assert!(
            same_platform("41/42", "42") && same_platform("43", "43/44") && !same_platform("41/42", "43")
                && same_platform("Kante B", "b") && same_platform("6 Süd", "6Süd") && same_platform("Gleis 7", "7")
        );
        assert!(!same_platform("", "7") && !same_platform("7", "") && same_platform("", "") && !same_platform("B", "A") && !same_platform("12", "1"));
    }

    #[test]
    fn cancellation_extra_call_and_missing_times() {
        let (tt, ids) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        (j.calls[1].cancelled, j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[1].recorded) = (true, None, None, false);
        let mut extra = call("ch:1:sloid:4242", "2026-11-20T22:50:00", "2026-11-20T22:51:00");
        (extra.extra_call, extra.expected_dep) = (true, t("2026-11-20T22:59:00"));
        j.calls.insert(2, extra);
        (j.calls[3].expected_arr, j.calls[3].expected_dep) = (None, None);
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.trip, got.calls, got.aligned, got.live.observed_pos), (ids.ic, 5, 4, 0));
        assert_eq!((0..4).map(|p| got.live.is_stop_skipped(p)).collect::<Vec<_>>(), vec![false, true, false, false]);
        assert_eq!((got.live.dep_delays().collect::<Vec<_>>(), got.live.arr_delays().collect::<Vec<_>>()), (vec![72, 72, 72, 72], vec![0, 72, 72, 72]));
        let mut j = ic733();
        j.cancelled = true;
        assert!(m.apply(&tt, &j).unwrap().live.is_skipped(0));
        j.calls.clear();
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.trip, got.live.cancelled, got.calls, got.live.dep_delays().collect::<Vec<_>>()), (ids.ic, true, 0, vec![0; 4]));
    }

    #[test]
    fn early_running_and_monotonic_times() {
        let (tt, _) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        (j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].expected_arr, j.calls[2].expected_dep) = (t("2026-11-20T22:18:00"), t("2026-11-20T22:20:00"), t("2026-11-20T23:24:30"), None);
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.live.arr_delay_at(2), got.live.dep_delay_at(2), got.live.arr_delay_at(3)), (-90, 0, -90));
        (j.calls[1].actual_dep, j.calls[2].expected_arr) = (t("2026-11-20T23:22:00"), t("2026-11-20T23:20:00"));
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.live.dep_delay_at(1), got.live.arr_delay_at(2), got.live.dep_delay_at(2), got.implausible), (3720, 3720, 3720, 1));
    }

    #[test]
    fn a_run_reported_far_earlier_than_planned_is_not_this_run() {
        let (tt, _) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        (j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].expected_arr, j.calls[2].expected_dep) =
            (t("2026-11-20T21:48:00"), t("2026-11-20T21:50:00"), t("2026-11-20T22:56:00"), t("2026-11-20T23:02:00"));
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.implausible, got.live.observed_pos, got.live.dep_delays().collect::<Vec<_>>()), (4, 0, vec![72, 72, 72, 72]));
        assert_no_time_travel(&tt, &got);
        let mut j = ic733();
        for c in &mut j.calls[1..3] { (c.aimed_arr, c.aimed_dep) = (c.aimed_arr.map(|x| x - 1200), c.aimed_dep.map(|x| x - 1200)); }
        (j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].expected_arr, j.calls[2].expected_dep) =
            (t("2026-11-20T21:58:00"), t("2026-11-20T22:00:00"), t("2026-11-20T23:06:00"), t("2026-11-20T23:12:00"));
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.implausible, got.live.dep_delays().take(3).collect::<Vec<_>>()), (0, vec![72, -1200, -1200]));
        assert_no_time_travel(&tt, &got);
    }

    #[test]
    fn a_frozen_clock_is_not_data() {
        let (tt, _) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        (j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].recorded, j.calls[2].expected_arr, j.calls[2].expected_dep, j.calls[3].expected_arr) =
            (t("2026-11-20T21:43:12"), t("2026-11-20T21:43:12"), true, t("2026-11-20T21:43:13"), t("2026-11-20T21:43:13"), t("2026-11-21T00:30:00"));
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.implausible, got.live.arr_delay_at(3), got.live.observed_pos), (4, 120, 0));
        assert_no_time_travel(&tt, &got);
        let r = |at: &str, plan: &str| Some(Reported { t: t(at).unwrap(), measured: false, plan: t(plan).unwrap() });
        let mut rep = vec![
            [None, r("2026-11-20T21:42:00", "2026-11-20T21:42:00")],
            [r("2026-11-20T21:42:03", "2026-11-20T22:18:00"), r("2026-11-20T21:42:05", "2026-11-20T22:20:00")],
            [r("2026-11-20T23:26:00", "2026-11-20T23:26:00"), None],
            [None, None],
        ];
        assert_eq!(drop_frozen(&mut rep), 2);
        assert!(rep[1][0].is_none() && rep[1][1].is_none() && rep[2][0].is_some());
        let mut rep: Vec<_> = (0..6).map(|p| [Some(Reported { t: t("2026-11-20T21:42:00").unwrap(), measured: true, plan: t("2026-11-20T21:42:00").unwrap() + 30 * p }), None]).collect();
        assert_eq!(drop_frozen(&mut rep), 4);
        assert!(rep[0][0].is_some() && rep[1][0].is_some() && rep[2..].iter().all(|r| r[0].is_none()));
        let mut rep = vec![[None, r("2026-11-20T10:05:00", "2026-11-20T10:00:00")], [r("2026-11-20T10:00:00", "2026-11-20T10:00:30"), None], [r("2026-11-20T10:00:15", "2026-11-20T10:01:30"), None]];
        assert_eq!((drop_frozen(&mut rep), rep[2][0].is_none()), (1, true));
        assert_eq!(drop_frozen(&mut [[None, r("2026-11-20T21:42:00", "2026-11-20T21:42:00")], [r("2026-11-20T21:42:14", "2026-11-20T21:43:00"), None]]), 0);
        assert_eq!(drop_frozen(&mut [[None, r("2026-11-20T21:42:00", "2026-11-20T21:42:00")], [r("2026-11-20T22:28:00", "2026-11-20T22:18:00"), r("2026-11-20T22:28:30", "2026-11-20T22:30:00")]]), 0);
    }

    #[test]
    fn live_times_never_run_backwards() {
        let (tt, ids) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        (j.calls[1].actual_arr, j.calls[1].actual_dep) = (t("2026-11-20T22:25:00"), t("2026-11-20T22:24:00"));
        let got = m.apply(&tt, &j).unwrap();
        assert_no_time_travel(&tt, &got);
        assert_eq!((got.live.arr_delay_at(1), got.live.dep_delay_at(1)), (420, 300));
        let mut c1 = call("ch:1:sloid:90002", "2026-11-20T22:34:00", "2026-11-20T22:34:00");
        (c1.recorded, c1.actual_arr) = (true, t("2026-11-20T22:29:00"));
        let j = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:aaa".into(), operating_day: "2026-11-20".into(),
            calls: vec![call("ch:1:sloid:76646:0:1", "", "2026-11-20T22:30:00"), c1], ..Default::default()
        };
        let got = m.apply(&tt, &j).unwrap();
        assert_no_time_travel(&tt, &got);
        assert_eq!((got.trip, got.live.dep_delay_at(0), got.live.arr_delay_at(1), got.live.dep_delay_at(1), got.live.first_live, got.first_reported), (ids.bus, -60, -300, 0, 0, 1));
    }

    #[test]
    fn fallback_by_stops_and_times() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut j = RtJourney {
            journey_ref: "ch:1:ServiceJourney:801:24125-3541".into(), operating_day: "2026-11-20".into(), line_name: "101".into(), operator_ref: "ch:1:sboid:100602".into(),
            calls: vec![
                call("ch:1:sloid:76646", "", "2026-11-20T23:00:30"),
                call("ch:1:sloid:90002", "2026-11-20T23:03:40", "2026-11-20T23:04:10"),
                call("ch:1:ScheduledStopPoint:8590003", "2026-11-20T23:15:20", ""),
            ],
            ..Default::default()
        };
        (j.calls[0].expected_dep, j.calls[0].platform) = (t("2026-11-20T23:02:30"), "C".into());
        let got = m.explain(&tt, &j).unwrap();
        assert_eq!((got.trip, got.method, got.aligned, got.on_schedule, got.live.dep_delays().collect::<Vec<_>>()), (ids.bus + 1, MatchMethod::Fallback, 3, 3, vec![150, 150, 150]));
        assert_eq!((got.live.quay_changes(), got.platform_changes), (&[(0, ids.bay_c)][..], vec![(0, "A".into(), "C".into())]));
        let mut other = j.clone();
        other.line_name = "102".into();
        other.calls.pop();
        let mut off = j.clone();
        for c in &mut off.calls {
            (c.aimed_dep, c.aimed_arr) = (c.aimed_dep.map(|x| x + 600), c.aimed_arr.map(|x| x + 600));
        }
        let mut extra = j.clone();
        extra.extra = true;
        let mut nowhere = j.clone();
        for c in &mut nowhere.calls {
            c.stop_ref = "ch:1:sloid:999999".into();
        }
        let mut noday = j.clone();
        noday.operating_day.clear();
        for (cand, err) in [(other, Unmatched::NotFound), (off, Unmatched::NotFound), (extra, Unmatched::Extra), (nowhere, Unmatched::NoStops), (noday, Unmatched::BadDay)] {
            assert_eq!(m.explain(&tt, &cand).unwrap_err(), err);
        }
    }

    #[test]
    fn diverted_run_flags_scheduled_stops_as_extra() {
        let (tt, ids) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        for c in &mut j.calls { c.extra_call = true; }
        let mut gone = call("ch:1:sloid:4242", "2026-11-20T22:50:00", "2026-11-20T22:51:00");
        gone.cancelled = true;
        j.calls.insert(2, gone);
        let got = m.explain(&tt, &j).unwrap();
        assert_eq!((got.trip, got.method, got.calls, got.aligned, got.on_schedule, got.live.dep_delays().collect::<Vec<_>>()), (ids.ic, MatchMethod::JourneyId, 5, 4, 4, vec![72, 270, 60, 60]));
        let mut j = ic733();
        let mut extra = call("ch:1:sloid:3000", "2026-11-20T22:00:00", "2026-11-20T22:01:00");
        (extra.extra_call, extra.expected_dep) = (true, t("2026-11-20T22:31:00"));
        j.calls.insert(1, extra);
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.calls, got.aligned, got.live.dep_delays().collect::<Vec<_>>()), (5, 4, vec![72, 270, 60, 60]));
    }

    #[test]
    fn implausible_times_are_dropped() {
        let (tt, _) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        (j.calls[2].expected_arr, j.calls[2].expected_dep, j.calls[1].actual_dep, j.calls[1].actual_arr) = (t("2026-11-19T23:26:00"), t("2026-11-21T07:32:00"), None, t("2026-11-20T15:00:00"));
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.implausible, got.live.observed_pos, got.live.dep_delays().collect::<Vec<_>>(), got.live.arr_delays().collect::<Vec<_>>()), (3, 0, vec![72; 4], vec![0, 72, 72, 72]));
        j.calls[2].expected_dep = t("2026-11-21T02:02:00");
        assert_eq!(m.apply(&tt, &j).unwrap().live.dep_delay_at(2), 9000);
    }

    #[test]
    fn fallback_when_the_run_starts_before_the_timetable_does() {
        let (tt, ids) = bern();
        let j = RtJourney {
            journey_ref: "ch:1:ServiceJourney:881:1".into(), operating_day: "2026-11-20".into(), line_name: "101".into(),
            calls: vec![
                call("ch:1:sloid:76646:0:3", "", "2026-11-20T22:20:00"), call("ch:1:sloid:7000", "2026-11-20T22:25:00", "2026-11-20T22:25:00"),
                call("ch:1:sloid:76646", "2026-11-20T22:30:00", "2026-11-20T22:30:00"), call("ch:1:sloid:90002", "2026-11-20T22:34:00", "2026-11-20T22:34:00"),
                call("8590003", "2026-11-20T22:45:00", "2026-11-20T22:45:30"), call("ch:1:sloid:999999", "2026-11-20T22:50:00", ""),
            ],
            ..Default::default()
        };
        assert_eq!(Matcher::new(&tt).explain(&tt, &j).unwrap_err(), Unmatched::NotFound);
        let got = Matcher::with_options(&tt, MatchOptions { fallback_min_share: 0.6, ..Default::default() }).explain(&tt, &j).unwrap();
        assert_eq!((got.trip, got.method, got.on_schedule), (ids.bus, MatchMethod::Fallback, 3));
    }

    #[test]
    fn a_measured_time_is_never_moved() {
        let (tt, ids) = bern();
        let mut j = ic733();
        j.calls[0].actual_dep = t("2026-11-20T21:41:30");
        let got = Matcher::new(&tt).apply(&tt, &j).unwrap();
        assert_eq!((got.trip, got.live.dep_delay_at(0), got.reported[0] & REPORTED_DEP, got.live.first_live), (ids.ic, -30, REPORTED_DEP, 0));
    }

    #[test]
    fn vehicle_at_a_stop_is_reported_twice() {
        let (tt, ids) = bern();
        let (m, mut j) = (Matcher::new(&tt), ic733());
        for (i, c) in j.calls.iter_mut().enumerate() { c.order = i as u16 + 1; }
        let mut est = j.calls[1].clone();
        j.calls[1].actual_dep = None;
        (est.recorded, est.actual_arr, est.actual_dep, est.expected_dep, est.platform) = (false, None, None, t("2026-11-20T22:23:00"), "6".into());
        j.calls.insert(2, est);
        let got = m.apply(&tt, &j).unwrap();
        assert_eq!((got.trip, got.calls, got.aligned, got.live.arr_delay_at(1), got.live.dep_delay_at(1), got.live.observed_pos, got.live.observed_kind), (ids.ic, 4, 4, 180, 180, 1, OBSERVED_ARR));
        assert_eq!(got.platform_changes, vec![(1, "5".into(), "6".into())]);
        assert!(merge_split_calls(&ic733().calls).is_none());
    }

    #[test]
    fn overnight_operating_day() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut j = RtJourney {
            journey_ref: "ch:1:sjyid:100602:plan:night".into(), operating_day: "2026-11-20".into(), line_name: "M1".into(),
            calls: vec![call("ch:1:sloid:76646:0:3", "", "2026-11-21T00:25:00"), call("ch:1:sloid:90002", "2026-11-21T00:31:00", "")], ..Default::default()
        };
        j.calls[1].expected_arr = t("2026-11-21T00:33:00");
        let got = m.explain(&tt, &j).unwrap();
        assert_eq!((got.trip, got.date, got.method, got.live.arr_delays().collect::<Vec<_>>()), (ids.night, day("2026-11-20"), MatchMethod::JourneyId, vec![0, 120]));
        j.operating_day = "2026-11-21".into();
        let got = m.explain(&tt, &j).unwrap();
        assert_eq!((got.trip, got.date), (ids.night, day("2026-11-20")));
        j.journey_ref = "ch:1:ServiceJourney:801:1-2".into();
        let got = m.explain(&tt, &j).unwrap();
        assert_eq!((got.trip, got.date, got.method), (ids.night, day("2026-11-20"), MatchMethod::Fallback));
    }

    #[test]
    fn gtfs_rt_delays_skips_and_changed_stop() {
        let (tt, ids) = bern();
        let m = Matcher::new(&tt);
        let mut feed = header(1_795_211_721, "test");
        feed.extend(entity("e1", &[s(1, "ic733.fri"), s(2, "21:42:00"), s(3, "20261120"), i(4, 0), s(8, "ch:1:sjyid:100001:733-001")], &[
            stu(1, "ch:1:sloid:1008:3:4", None, Some(66), 0), stu(2, "ch:1:sloid:1120:3:5", Some(-30), Some(72), 1),
            stu(5, "ch:1:sloid:7000:3:5", Some(120), Some(180), 0), stu(6, "ch:1:sloid:3000:501:33", Some(96), None, 0),
        ]));
        feed.extend(entity("e2", &[s(1, "bus101.2"), s(3, "20261120"), i(4, 3)], &[]));
        feed.extend(entity("e3", &[s(1, "ojp:added:1"), s(3, "20261120"), i(4, 1)], &[stu(1, "ch:1:sloid:7000:3:5", None, Some(0), 0)]));
        feed.extend(entity("e4", &[s(1, "bus101.1"), s(3, "20261122"), i(4, 0)], &[stu(1, "ch:1:sloid:76646:0:1", None, Some(60), 0)]));
        let mut js = Vec::new();
        crate::parse_gtfs_rt(&feed, |j| js.push(j)).unwrap();
        let got = m.explain(&tt, &js[0]).unwrap();
        assert_eq!((got.trip, got.date, got.method, got.live.observed_pos, got.live.updated_at), (ids.ic, day("2026-11-20"), MatchMethod::TripId, -1, 1_795_211_721));
        assert_eq!((0..4).map(|p| got.live.is_stop_skipped(p)).collect::<Vec<_>>(), vec![false, true, false, false]);
        assert_eq!((got.live.dep_delays().collect::<Vec<_>>(), got.live.arr_delays().collect::<Vec<_>>()), (vec![66, 66, 180, 96], vec![0, 66, 120, 96]));
        assert_eq!((got.live.quay_changes(), got.platform_changes), (&[(2, ids.bern5)][..], vec![(2, "7".into(), "5".into())]));
        let g1 = m.explain(&tt, &js[1]).unwrap();
        assert_eq!((g1.trip, g1.live.cancelled, m.explain(&tt, &js[2]).unwrap_err(), m.apply(&tt, &js[3]).is_none()), (ids.bus + 1, true, Unmatched::Extra, true));
    }

    #[test]
    fn reference_resolution() {
        let (tt, ids) = bern();
        let (m, bern_st) = (Matcher::new(&tt), tt.stops[ids.bern7 as usize].station);
        for r in ["ch:1:sloid:7000:4:7", "ch:1:sloid:7000", "CH:1:SLOID:7000:99:99", "8507000", "ch:1:ScheduledStopPoint:8507000", "ch:1:sloid:7000:7:12_gen:ch:1:sloid:7000:7:12_pf:12A-C"] {
            assert_eq!(m.station_of_ref(&tt, r), Some(bern_st), "{r}");
        }
        assert_eq!(m.station_of_ref(&tt, "ch:1:sloid:76646::9"), Some(tt.stops[ids.bay_a as usize].station));
        for r in ["", "ch:1:sloid:", "ch:1:sloid:123456", "Bern", "ch:1:Line:11:IC1x"] { assert_eq!(m.station_of_ref(&tt, r), None, "{r}"); }
        assert_eq!(
            (m.stops_of_ref(&tt, "ch:1:sloid:7000:7:12").collect::<Vec<_>>(), m.trips_of_journey(&tt, "ch:1:sjyid:100001:733-001").collect::<Vec<_>>(), m.trip_of_gtfs_id(&tt, "m1.night")),
            (vec![ids.bern12ac, ids.bern12df], vec![ids.ic_sat, ids.ic], Some(ids.night))
        );
        for (a, b) in [("12A-C", ("12", "A-C")), ("2CD", ("2", "CD")), ("41/42", ("41/42", "")), ("B2", ("B2", "")), (" 7 ", ("7", ""))] {
            assert_eq!(split_platform(a), b);
        }
    }

    #[test]
    fn an_extra_journey_keeps_to_the_order_of_time() {
        let (tt, _) = bern();
        let mut j = ic733();
        (j.journey_ref, j.extra, j.calls[1].actual_arr, j.calls[1].actual_dep, j.calls[2].expected_arr) =
            ("ch:1:sjyid:100001:extra-1".into(), true, t("2026-11-20T21:43:00"), t("2026-11-20T22:21:00"), t("2026-11-20T22:15:00"));
        let e = Matcher::new(&tt).extra_trip(&tt, &j).unwrap();
        assert_eq!((e.calls[1].arr, e.observed_pos, e.observed_kind), (t("2026-11-20T22:18:00"), 1, OBSERVED_DEP));
        let times: Vec<i64> = e.calls.iter().flat_map(|c| [c.arr, c.dep]).flatten().collect();
        assert!(times.windows(2).all(|w| w[0] <= w[1]));
    }

    // ───────────────────────── snapshot tests ─────────────────────────

    const SIRI_SNAP: &str = r#"<Siri><ServiceDelivery><ResponseTimestamp>2026-11-20T21:55:05Z</ResponseTimestamp>
<EstimatedTimetableDelivery><EstimatedJourneyVersionFrame>
<EstimatedVehicleJourney><RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime>
 <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:sjyid:100001:733-001</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
 <PublishedLineName>IC 1</PublishedLineName><Monitored>true</Monitored>
 <RecordedCalls><RecordedCall><StopPointRef>ch:1:sloid:1008</StopPointRef>
  <AimedDepartureTime>2026-11-20T20:42:00Z</AimedDepartureTime><ActualDepartureTime>2026-11-20T20:47:00Z</ActualDepartureTime></RecordedCall></RecordedCalls>
 <EstimatedCalls><EstimatedCall><StopPointRef>ch:1:sloid:7000</StopPointRef><AimedArrivalTime>2026-11-20T22:26:00Z</AimedArrivalTime><ExpectedArrivalTime>2026-11-20T22:30:00Z</ExpectedArrivalTime>
  <AimedDepartureTime>2026-11-20T22:32:00Z</AimedDepartureTime><ExpectedDepartureTime>2026-11-20T22:34:00Z</ExpectedDepartureTime>
  <DeparturePlatformName>5</DeparturePlatformName></EstimatedCall></EstimatedCalls>
</EstimatedVehicleJourney>
<EstimatedVehicleJourney>
 <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:ServiceJourney:801:1</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
 <PublishedLineName>101</PublishedLineName><Cancellation>true</Cancellation>
 <EstimatedCalls>
  <EstimatedCall><StopPointRef>ch:1:sloid:76646:0:1</StopPointRef>
   <AimedDepartureTime>2026-11-20T21:30:00Z</AimedDepartureTime><ExpectedDepartureTime>2026-11-20T23:30:00Z</ExpectedDepartureTime></EstimatedCall>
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
        let ((tt, ids), fri) = (bern(), day("2026-11-20"));
        let (m, mut b) = (Matcher::new(&tt), LiveSnapshotBuilder::new());
        assert_eq!(b.add_siri_et(&tt, &m, SIRI_SNAP.as_bytes()).unwrap(), MatchCounts { journeys: 3, by_trip_id: 0, by_journey_id: 1, by_fallback: 1, unmatched: 1, extras: 0 });
        let mut feed = header(1_795_211_721, "test");
        feed.extend(entity("e1", &[s(1, "ic733.fri"), s(3, "20261120"), i(4, 0)], &[stu(3, "ch:1:sloid:7000:4:7", Some(0), Some(0), 0)]));
        feed.extend(entity("e2", &[s(1, "bus101.3"), s(3, "20261120"), i(4, 0)], &[stu(1, "ch:1:sloid:76646:0:1", None, Some(240), 0)]));
        let c = b.add_gtfs_rt(&tt, &m, &feed).unwrap();
        assert_eq!((c.journeys, c.by_trip_id, c.unmatched, b.len(), b.duplicates), (2, 2, 0, 3, 1));
        let snap = b.build();
        assert_eq!((snap.len(), snap.feeds.len(), snap.timestamp(), snap.max_delay(), snap.common_max_delay()), (3, 2, 1_795_211_721, 300, 300));
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!(
            (ic.dep_delays().collect::<Vec<_>>(), ic.arr_delays().collect::<Vec<_>>(), ic.quay_changes(), ic.observed_pos),
            (vec![300, 300, 120, 120], vec![0, 300, 240, 120], &[(2, ids.bern5)][..], 0)
        );
        assert_eq!((snap.platform_changes(fri, ids.ic), snap.platform_changes(fri, ids.bus).is_empty()), (&[(2, "7".into(), "5".into())][..], true));
        assert!(snap.trip(fri + 1, ids.ic).is_none() && snap.trip(fri, ids.ic_sat).is_none() && snap.trip(fri, ids.night).is_none() && snap.late_trips().is_empty());
        let bus = snap.trip(fri, ids.bus).unwrap();
        assert!(bus.cancelled && bus.dep_delay_at(0) == 7200 && snap.trip(fri, ids.bus + 2).unwrap().dep_delays().collect::<Vec<_>>() == vec![240; 3]);
        assert_eq!((&snap as &dyn LiveView).trip(fri, ids.ic).unwrap().dep_delay_at(0), 300);
    }

    #[test]
    fn extra_journeys_are_kept() {
        let doc = r#"<Siri><ServiceDelivery><ResponseTimestamp>2026-11-20T21:55:05Z</ResponseTimestamp><EstimatedTimetableDelivery><EstimatedJourneyVersionFrame>
<EstimatedVehicleJourney><RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime><ExtraJourney>true</ExtraJourney><VehicleMode>bus</VehicleMode><PublishedLineName>EV</PublishedLineName>
 <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:sjyid:100001:ev-1</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
 <RecordedCalls><RecordedCall><StopPointRef>ch:1:sloid:1008</StopPointRef>
  <AimedDepartureTime>2026-11-20T21:40:00Z</AimedDepartureTime><ActualDepartureTime>2026-11-20T21:42:00Z</ActualDepartureTime></RecordedCall></RecordedCalls>
 <EstimatedCalls><EstimatedCall><StopPointRef>ch:1:sloid:99999999</StopPointRef><AimedArrivalTime>2026-11-20T22:00:00Z</AimedArrivalTime></EstimatedCall>
  <EstimatedCall><StopPointRef>ch:1:sloid:7000</StopPointRef>
   <AimedArrivalTime>2026-11-20T22:20:00Z</AimedArrivalTime><ExpectedArrivalTime>2026-11-20T22:23:00Z</ExpectedArrivalTime></EstimatedCall></EstimatedCalls>
</EstimatedVehicleJourney></EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>"#;
        let ((tt, _), mut b) = (bern(), LiveSnapshotBuilder::new());
        let c = b.add_siri_et(&tt, &Matcher::new(&tt), doc.as_bytes()).unwrap();
        assert_eq!((c.unmatched, c.extras), (1, 1));
        let snap = b.build();
        let e = snap.extra("extra:ch:1:sjyid:100001:ev-1").unwrap();
        assert_eq!((snap.extras().len(), e.line.as_str(), e.mode, e.calls.len(), e.observed_pos, e.observed_kind, e.calls[1].arr), (1, "EV", Some(Mode::Bus), 2, 0, OBSERVED_DEP, Some(1_795_213_380)));
        assert_eq!(e.headsign, tt.stations[e.calls[1].station as usize].name);
    }

    #[test]
    fn gtfs_rt_merges_newer_forecasts_stop_by_stop() {
        let ((tt, ids), fri) = (bern(), day("2026-11-20"));
        let m = Matcher::new(&tt);
        let ic_report = |ts: i64| {
            let mut feed = header(1_795_211_721, "test");
            feed.extend(entity("e1", &[s(1, "ic733.fri"), s(3, "20261120"), i(4, 0)], &[stu(3, "ch:1:sloid:7000:4:7", Some(420), Some(360), 0), i(4, ts)]));
            feed
        };
        let mut b = LiveSnapshotBuilder::new();
        b.add_siri_et(&tt, &m, SIRI_SNAP.as_bytes()).unwrap();
        b.add_gtfs_rt(&tt, &m, &ic_report(1_795_211_700)).unwrap();
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!((ic.dep_delays().take(3).collect::<Vec<_>>(), ic.arr_delays().take(3).collect::<Vec<_>>()), (vec![300, 300, 360], vec![0, 300, 420]));
        let times = tt.trip_times(ids.ic);
        assert!(times.get(6) as i64 + ic.arr_delay_at(3) as i64 >= times.get(5) as i64 + 360);
        assert_eq!((ic.observed_pos, ic.observed_kind, ic.quay_changes(), ic.sources, ic.updated_at), (0, OBSERVED_DEP, &[(2, ids.bern5)][..], SOURCE_SIRI_ET | SOURCE_GTFS_RT, 1_795_211_700));
        assert_eq!(snap.platform_changes(fri, ids.ic), &[(2, "7".into(), "5".into())]);
        let mut b = LiveSnapshotBuilder::new();
        b.add_siri_et(&tt, &m, SIRI_SNAP.as_bytes()).unwrap();
        b.add_gtfs_rt(&tt, &m, &ic_report(1_795_211_600)).unwrap();
        let snap = b.build();
        let ic = snap.trip(fri, ids.ic).unwrap();
        assert_eq!((ic.dep_delays().collect::<Vec<_>>(), ic.sources), (vec![300, 300, 120, 120], SOURCE_SIRI_ET));
    }

    #[test]
    fn merged_forecast_never_goes_back_in_time() {
        let ((tt, ids), fri) = (bern(), day("2026-11-20"));
        let n = tt.pattern_stops(tt.trips[ids.ic as usize].pattern).len();
        let mk = |arr: &[i32], dep: &[i32], at: i64| {
            let mut l = TripLive::from_delays(arr, dep);
            l.updated_at = at;
            mk_matched(fri, ids.ic, l, vec![REPORTED_ARR | REPORTED_DEP; n])
        };
        let (mut b, mut first) = (LiveSnapshotBuilder::new(), mk(&[0, 600, 600, 600], &[600; 4], 100));
        (first.live.observed_pos, first.live.observed_kind) = (1, OBSERVED_ARR);
        b.push(first);
        assert_eq!(b.merge_forecasts(&tt, mk(&[0; 4], &[0, -60_000, 0, 0], 200)), Merge::Merged);
        let snap = b.build();
        let (ic, times) = (snap.trip(fri, ids.ic).unwrap(), tt.trip_times(ids.ic));
        assert_eq!(ic.arr_delay_at(1), 600);
        assert!(times.get(3) as i64 + ic.dep_delay_at(1) as i64 >= times.get(2) as i64 + 600);
        for p in 1..n { assert!(times.get(2 * p) as i64 + ic.arr_delay_at(p) as i64 >= times.get(2 * p - 1) as i64 + ic.dep_delay_at(p - 1) as i64); }
    }

    #[test]
    fn merge_takes_only_reported_events_and_newer_cancellations() {
        let ((tt, ids), fri) = (bern(), day("2026-11-20"));
        let n = tt.pattern_stops(tt.trips[ids.ic as usize].pattern).len();
        let mk = |arr: &[i32], dep: &[i32], rep: Vec<u8>, at: i64, cancelled: bool| {
            let mut l = TripLive::from_delays(arr, dep);
            (l.first_live, l.updated_at, l.cancelled) = (0, at, cancelled);
            mk_matched(fri, ids.ic, l, rep)
        };
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(&[120; 4], &[120; 4], vec![3; n], 100, false));
        assert_eq!(b.merge_forecasts(&tt, mk(&[0; 4], &[300, 300, 0, 0], vec![REPORTED_DEP, REPORTED_DEP, 0, 0], 200, false)), Merge::Merged);
        let ic = b.snap.trip(fri, ids.ic).unwrap().clone();
        assert_eq!((ic.dep_delay_at(0), ic.arr_delay_at(1), ic.dep_delay_at(2)), (300, 120, 120));
        let times = tt.trip_times(ids.ic);
        for p in 1..n { assert!(times.get(2 * p) as i64 + ic.arr_delay_at(p) as i64 >= times.get(2 * p - 1) as i64 + ic.dep_delay_at(p - 1) as i64); }
        assert_eq!(b.merge_forecasts(&tt, mk(&[0; 4], &[0; 4], vec![0; n], 150, true)), Merge::Kept);
        assert!(!b.snap.trip(fri, ids.ic).unwrap().cancelled);
        assert_eq!(b.merge_forecasts(&tt, mk(&[0; 4], &[0; 4], vec![0; n], 300, true)), Merge::Merged);
        let ic = b.snap.trip(fri, ids.ic).unwrap();
        assert!(ic.cancelled && ic.dep_delay_at(0) == 300);
    }

    #[test]
    fn push_replaces_and_empty_snapshot() {
        let ((tt, ids), fri) = (bern(), day("2026-11-20"));
        let n = tt.pattern_stops(tt.trips[ids.bus as usize].pattern).len();
        let mk = |trip, delay, changes| {
            let mut m = mk_matched(fri, trip, TripLive::uniform(n, delay), vec![3; n]);
            m.platform_changes = changes;
            m
        };
        let mut b = LiveSnapshotBuilder::with_capacity(4);
        b.push(mk(ids.bus, 60, vec![(0, "A".into(), "C".into())]));
        assert!(!b.push_if_absent(mk(ids.bus, 600, vec![])));
        b.push(mk(ids.bus, -30, vec![]));
        b.push(mk(ids.ic, 9000, vec![]));
        b.push(mk(ids.night, 1200, vec![]));
        b.push(mk(ids.bus + 1, 240, vec![]));
        let snap = b.build();
        assert_eq!(
            (snap.max_delay(), snap.late_trips(), snap.common_max_delay(), snap.trip(fri, ids.bus).unwrap().dep_delay_at(1)),
            (9000, &[(fri, ids.ic, 9000), (fri, ids.night, 1200)][..], 240, -30)
        );
        assert!(snap.platform_changes(fri, ids.bus).is_empty());
        let empty = LiveSnapshotBuilder::new().build();
        assert!(empty.is_empty() && empty.max_delay() == 0 && empty.timestamp() == 0 && empty.trip(fri, 0).is_none());
    }

    #[test]
    fn delay_bounds_per_pattern_and_stop() {
        let ((tt, ids), fri) = (bern(), day("2026-11-20"));
        let mk = |trip: TripIdx, delay, cancelled| {
            let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
            let mut l = TripLive::uniform(n, delay);
            l.cancelled = cancelled;
            mk_matched(fri, trip, l, vec![3; n])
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
        assert!(b.any() && b.max == 9000 && !snap.delay_bounds(fri + 1).any());
        let delays = [(ids.ic, 9000), (ids.bus, 0), (ids.night, 1200)];
        for p in 0..tt.patterns.len() as PatternIdx { assert_eq!(b.pattern(p), delays.iter().filter(|d| tt.trips[d.0 as usize].pattern == p).map(|d| d.1).max()); }
        for s in 0..tt.stops.len() as StopIdx { assert_eq!(b.stop(s), delays.iter().filter(|d| tt.pattern_stops(tt.trips[d.0 as usize].pattern).contains(&s)).map(|d| d.1).max()); }
        let snap = fill().build();
        assert_eq!((snap.delay_bounds(fri).pattern(0), snap.delay_bounds(fri).stop(0), snap.delay_bounds(fri - 1).any()), (Some(9000), Some(9000), false));
    }

    #[test]
    fn a_vehicle_going_on_as_another_trip_takes_its_lateness_along() {
        let ((mut tt, ids), fri) = (bern(), day("2026-11-20"));
        tt.continuations = vec![Continuation { from: ids.bus, to: ids.bus + 1, service: NONE }, Continuation { from: ids.bus + 1, to: ids.bus + 2, service: NONE }].into();
        let mk = |trip, d| {
            let mut l = TripLive::uniform(3, d);
            (l.first_live, l.sources) = (0, SOURCE_SIRI_ET);
            mk_matched(fri, trip, l, vec![3; 3])
        };
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).unwrap();
        assert_eq!(
            (next.dep_delays().collect::<Vec<_>>(), next.arr_delays().collect::<Vec<_>>(), next.first_live, next.observed_pos, snap.trip(fri, ids.bus + 2).is_none()),
            (vec![300; 3], vec![300; 3], 0, -1, true)
        );
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200));
        b.push(mk(ids.bus + 1, 60));
        let snap = b.build_indexed(&tt);
        let next = snap.trip(fri, ids.bus + 1).unwrap();
        assert_eq!((next.dep_delays().collect::<Vec<_>>(), next.arr_delays().collect::<Vec<_>>()), (vec![300, 60, 60], vec![300, 60, 60]));
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 0));
        assert!(b.build_indexed(&tt).trip(fri, ids.bus + 1).is_none());
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 3000));
        let snap = b.build_indexed(&tt);
        assert_eq!((snap.trip(fri, ids.bus + 1).unwrap().dep_delays().collect::<Vec<_>>(), snap.trip(fri, ids.bus + 2).unwrap().dep_delays().collect::<Vec<_>>()), (vec![2100; 3], vec![1200; 3]));
    }

    #[test]
    fn carrying_lateness_on_keeps_to_what_the_router_rides() {
        let ((mut tt, ids), fri) = (bern(), day("2026-11-20"));
        tt.continuations = vec![Continuation { from: ids.bus, to: ids.bus + 1, service: NONE }, Continuation { from: ids.bus + 1, to: ids.bus + 2, service: NONE }].into();
        let mk = |trip, delay, skipped: &[bool], obs_pos, obs_kind, first_live| {
            let mut l = TripLive::uniform(3, delay).with_skipped(skipped);
            (l.observed_pos, l.observed_kind, l.first_live) = (obs_pos, obs_kind, first_live);
            mk_matched(fri, trip, l, vec![3; 3])
        };
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus + 1, -1200, &[], -1, 0, 0));
        assert_eq!(b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().dep_delay_at(0), -900);
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, &[], -1, 0, 0));
        b.push(mk(ids.bus + 1, 60, &[true, false, false], -1, 0, 0));
        assert_eq!(b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().dep_delays().collect::<Vec<_>>(), vec![60; 3]);
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, &[], -1, 0, 0));
        b.push(mk(ids.bus + 1, 60, &[], 0, OBSERVED_DEP, 0));
        assert_eq!(b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().dep_delays().collect::<Vec<_>>(), vec![60; 3]);
        let mut b = LiveSnapshotBuilder::new();
        b.push(mk(ids.bus, 1200, &[], -1, 0, 0));
        b.push(mk(ids.bus + 1, 60, &[], 0, OBSERVED_ARR, 1));
        let next = b.build_indexed(&tt).trip(fri, ids.bus + 1).unwrap().clone();
        assert_eq!((next.arr_delay_at(0), next.dep_delay_at(0), next.dep_delay_at(1), next.first_live), (60, 300, 60, 0));
    }

    #[test]
    fn a_long_chain_is_carried_to_its_end() {
        let mut b = Tb::new();
        let (every, st, st2) = (b.service(&["2026-11-20"]), b.station("A", 8590010), b.station("B", 8590011));
        let (a, z, line) = (b.stop(st, "ch:1:sloid:90010", "", "", Precision::Station), b.stop(st2, "ch:1:sloid:90011", "", "", Precision::Station), b.line("7", Mode::Bus));
        let names: Vec<String> = (0..6).map(|k| format!("r{k}")).collect();
        let times: Vec<[String; 2]> = (0..6).map(|k| [format!("{}:{:02}", 10 + k / 2, (k % 2) * 30), format!("{}:{:02}", 10 + k / 2, (k % 2) * 30 + 15)]).collect();
        let tts: Vec<[&str; 2]> = times.iter().map(|t| [t[0].as_str(), t[1].as_str()]).collect();
        let trips: Vec<_> = (0..6).map(|k| (names[k].as_str(), names[k].as_str(), every, &tts[k][..])).collect();
        let first = b.pattern(line, &[a, z], &trips);
        let mut tt = b.finish();
        tt.continuations = (0..5).map(|k| Continuation { from: first + k, to: first + k + 1, service: NONE }).collect();
        let (fri, mut sb, mut live) = (day("2026-11-20"), LiveSnapshotBuilder::new(), TripLive::uniform(2, 7200));
        live.first_live = 0;
        sb.push(mk_matched(fri, first, live, vec![3; 2]));
        let snap = sb.build_indexed(&tt);
        for k in 1..6u32 { assert_eq!(snap.trip(fri, first + k).unwrap().dep_delay_at(0), 7200 - 900 * k as i32); }
    }
}
