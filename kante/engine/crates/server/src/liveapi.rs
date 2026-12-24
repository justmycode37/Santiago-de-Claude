//! Live endpoints: vehicle positions, `Due`, `Match`, `Vehicles`, `StreamVehicles`, and `Run` helpers.

use crate::moment::now_unix;
use crate::state::App;
use crate::{pb, wire};
use kante_core::geo::{polyline, BBox, LatLon};
use kante_core::{time::{self, Date}, *};
use rayon::prelude::*;
use std::sync::Arc;

pub const VEHICLE_WAY_PAD_M: f32 = 1500.0;
pub const STALE_S: i64 = 300;
const DEPARTURE_SCAN: usize = 600;
const PROFILE_MARGIN_S: i64 = 600;
const MAX_SNAPSHOTS: i64 = 60;
pub const MAX_STREAMS: usize = 200;

pub struct RunCall {
    pub stop: StopIdx, pub arr: Option<i64>, pub dep: Option<i64>, pub skipped: bool, pub planned: Option<StopIdx>,
    pub live: bool, pub pickup: bool, pub dropoff: bool, pub aimed_arr: Option<i64>, pub aimed_dep: Option<i64>,
}

#[derive(Clone, Copy, Default)]
pub struct LiveFacts {
    pub live: bool, pub observed_pos: i16, pub observed_kind: u8, pub updated_at: i64,
    pub sources: u8, pub inaccurate: bool, pub congestion: bool,
}
impl LiveFacts {
    pub fn of(tl: Option<&TripLive>) -> Self {
        match tl {
            Some(l) => Self {
                live: true, observed_pos: l.observed_pos, observed_kind: l.observed_kind,
                updated_at: l.updated_at, sources: l.sources, inaccurate: l.inaccurate, congestion: l.congestion,
            },
            None => Self { observed_pos: -1, ..Default::default() },
        }
    }
    pub fn of_extra(e: &ExtraTrip) -> Self {
        Self {
            live: true, observed_pos: e.observed_pos, observed_kind: e.observed_kind,
            updated_at: e.updated_at, sources: SOURCE_SIRI_ET, inaccurate: e.inaccurate, congestion: e.congestion,
        }
    }
    fn measured(&self, i: usize, kind: u8) -> bool {
        self.observed_pos >= 0 && ((self.observed_pos as usize) > i || (self.observed_pos as usize == i && self.observed_kind & kind != 0))
    }
}

pub struct Run {
    pub mode: Option<Mode>, pub pattern: Option<PatternIdx>, pub line: String, pub category: String, pub id: String,
    pub date: Date, pub calls: Vec<RunCall>, pub facts: LiveFacts, pub cancelled: bool, pub extra: bool,
}
impl Run {
    pub fn of_trip(app: &App, trip: TripIdx, date: Date, tl: Option<&TripLive>) -> Run {
        let (tt, pat) = (&app.tt, app.tt.trips[trip as usize].pattern);
        let (stops, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
        let (n, day) = (stops.len(), time::to_unix(date, 0));
        let at = |secs: time::Secs| day + i64::from(secs);
        let calls = (0..n).map(|p| {
            let changed = tl.map(|l| l.quay_at(p)).filter(|&q| q != NONE && q != stops[p]);
            RunCall {
                stop: changed.unwrap_or(stops[p]),
                arr: (p > 0).then(|| at(tt.arr(trip, p) + tl.map_or(0, |l| l.arr_delay_at(p)))),
                dep: (p + 1 < n).then(|| at(tt.dep(trip, p) + tl.map_or(0, |l| l.dep_delay_at(p)))),
                skipped: tl.is_some_and(|l| l.is_skipped(p)), planned: changed.map(|_| stops[p]), live: tl.is_some_and(|l| l.is_live_at(p)),
                aimed_arr: (p > 0).then(|| at(tt.arr(trip, p))),
                aimed_dep: (p + 1 < n).then(|| at(tt.dep(trip, p))),
                pickup: p + 1 < n && flags.get(p).is_none_or(|f| f & FLAG_NO_PICKUP == 0),
                dropoff: p > 0 && flags.get(p).is_none_or(|f| f & FLAG_NO_DROPOFF == 0),
            }
        }).collect();
        let line = tt.trip_line(trip);
        Run {
            mode: Some(line.mode), pattern: Some(pat), line: line.name.clone(), category: line.category.clone(),
            id: tt.trip_gtfs_id(trip).to_string(), date, calls, facts: LiveFacts::of(tl),
            cancelled: tl.is_some_and(|l| l.cancelled), extra: false,
        }
    }
    pub fn of_extra(e: &ExtraTrip) -> Run {
        let n = e.calls.len();
        let calls = e.calls.iter().enumerate().map(|(i, c)| RunCall {
            stop: c.stop, arr: (i > 0).then(|| c.arr.or(c.dep)).flatten(), dep: (i + 1 < n).then(|| c.dep.or(c.arr)).flatten(),
            skipped: c.skipped, planned: None, live: true, pickup: i + 1 < n, dropoff: i > 0,
            aimed_arr: (i > 0).then(|| c.aimed_arr.or(c.aimed_dep)).flatten(), aimed_dep: (i + 1 < n).then(|| c.aimed_dep.or(c.aimed_arr)).flatten(),
        }).collect();
        Run {
            mode: e.mode, pattern: None, line: e.line.clone(), category: e.line.chars().take_while(|c| c.is_ascii_alphabetic()).collect(),
            id: e.id.clone(), date: e.date, calls, facts: LiveFacts::of_extra(e), cancelled: e.cancelled, extra: true,
        }
    }
    fn served(&self) -> Vec<(usize, i64, i64)> {
        self.calls.iter().enumerate().filter(|(_, c)| !c.skipped).filter_map(|(i, c)| {
            let a = c.arr.or(c.dep)?;
            Some((i, a, c.dep.unwrap_or(a).max(a)))
        }).collect()
    }
}

#[derive(Clone, Copy, Default)]
pub struct FeedAges { pub siri: Option<i64>, pub gtfs: Option<i64> }

pub fn feed_age(app: &App) -> FeedAges {
    let (now, live) = (now_unix(), app.live.read());
    FeedAges { siri: live.siri_at.map(|t| now - t), gtfs: live.gtfs_at.map(|t| now - t) }
}

pub fn live_info(f: &LiveFacts, ages: FeedAges, now: i64) -> pb::LiveInfo {
    let fresh = |a: Option<i64>| a.is_some_and(|a| a <= STALE_S);
    let (has_siri, has_gtfs) = (f.sources & SOURCE_SIRI_ET != 0, f.sources & SOURCE_GTFS_RT != 0);
    let stale = f.live && !((has_siri && fresh(ages.siri)) || (has_gtfs && fresh(ages.gtfs)));
    let state = match (f.live, stale, f.observed_pos >= 0) {
        (false, _, _) => pb::LiveState::Timetable, (true, true, _) => pb::LiveState::Stale,
        (true, false, true) => pb::LiveState::Observed, (true, false, false) => pb::LiveState::Predicted,
    };
    let source = match (f.live, has_siri, has_gtfs) {
        (false, _, _) => pb::LiveSource::Unspecified, (true, true, true) => pb::LiveSource::SiriEtAndGtfsRt,
        (true, false, true) => pb::LiveSource::GtfsRt, (true, _, false) => pb::LiveSource::SiriEt,
    };
    let observed_kind = match (f.observed_pos >= 0, f.observed_kind & OBSERVED_ARR != 0, f.observed_kind & OBSERVED_DEP != 0) {
        (false, _, _) => pb::ObservedKind::Unspecified, (true, true, true) => pb::ObservedKind::ArrAndDep,
        (true, false, true) => pb::ObservedKind::Dep, (true, _, false) => pb::ObservedKind::Arr,
    };
    pb::LiveInfo {
        state: state as i32, source: source as i32, observed_seq: (f.observed_pos >= 0).then_some(f.observed_pos as u32),
        observed_kind: observed_kind as i32, updated_at: (f.live && f.updated_at > 0).then(|| wire::ts(f.updated_at)),
        age_s: (f.live && f.updated_at > 0).then(|| wire::secs((now - f.updated_at).max(0))), inaccurate: f.inaccurate, congestion: f.congestion,
    }
}

fn served_with_profiles_applied(app: &App, run: &Run) -> (Vec<(usize, i64, i64)>, bool) {
    let (mut served, f) = (run.served(), &run.facts);
    let Some(k) = (f.observed_pos >= 0).then(|| served.iter().position(|s| s.0 == f.observed_pos as usize)).flatten().filter(|&k| k + 1 < served.len()) else {
        return (served, false);
    };
    let (mut applied, a, b) = (false, app.stop_station(run.calls[served[k].0].stop), app.stop_station(run.calls[served[k + 1].0].stop));
    let (call, prof, mut left_measured) = (&run.calls[served[k].0], app.profiles.read(), f.observed_kind & OBSERVED_DEP != 0);
    if !left_measured && f.observed_kind & OBSERVED_ARR != 0 && !matches!(run.mode, Some(Mode::Rail | Mode::RackRail)) {
        if let Some(d) = prof.dwell(a, b, run.date, call.aimed_arr) {
            served[k].2 = (served[k].1 + d).max(served[k].2);
            (left_measured, applied) = (true, true);
        }
    }
    if left_measured {
        if let Some(h) = prof.hop(a, b, run.date, call.aimed_dep) {
            let left = served[k].2;
            let next = &mut served[k + 1];
            next.1 = left + h;
            next.2 = next.2.max(next.1);
            applied = true;
        }
    }
    for m in k + 1..served.len() {
        served[m].1 = served[m].1.max(served[m - 1].2);
        served[m].2 = served[m].2.max(served[m].1);
    }
    (served, applied)
}

pub fn hop_way(app: &App, run: &Run, i: usize, j: usize) -> Option<(Vec<LatLon>, bool)> {
    let sh = app.shapes.as_ref()?;
    if i >= j || j >= run.calls.len() { return None; }
    let own = || run.pattern.and_then(|p| sh.piece(p, i, j)).map(|w| (w.pts, w.straight));
    if !run.calls[i..=j].iter().any(|c| c.planned.is_some()) {
        if let Some(w) = own() { return Some(w); }
    }
    let mut pts = Vec::new();
    for k in i..j {
        let Some(w) = sh.borrow(&app.tt, run.mode, &run.line, run.calls[k].stop, run.calls[k + 1].stop).and_then(|(p, pos)| sh.piece(p, pos, pos + 1)) else { return own(); };
        pts.extend_from_slice(&w.pts[usize::from(pts.last() == w.pts.first())..]);
    }
    Some((pts, false))
}

pub type RunPath = (String, Vec<u32>, Vec<u32>);

pub fn run_path(app: &App, run: &Run, from: usize, to: usize) -> Option<RunPath> {
    app.shapes.as_ref()?;
    let (mut pts, mut at, mut straight, mut any) = (Vec::new(), Vec::with_capacity(to + 1 - from), Vec::new(), false);
    let stand = |i: usize| anchor(app, run, i).unwrap_or(app.tt.stops[run.calls[i].stop as usize].pos);
    for k in from..to {
        let (w, flat) = match hop_way(app, run, k, k + 1) {
            Some((w, s)) => {
                any = true;
                (w, s)
            }
            None => (vec![stand(k), stand(k + 1)], true),
        };
        if flat { straight.push((k - from) as u32); }
        if pts.is_empty() { at.push(0); }
        pts.extend_from_slice(&w[usize::from(!pts.is_empty() && pts.last() == w.first())..]);
        at.push(pts.len() as u32 - 1);
    }
    any.then(|| (wire::path_ll(&pts), at, straight))
}

pub fn anchor(app: &App, run: &Run, i: usize) -> Option<LatLon> {
    let (sh, c) = (app.shapes.as_ref()?, run.calls.get(i)?);
    if c.planned.is_none() {
        if let Some(a) = run.pattern.and_then(|p| sh.anchor(p, i)) { return Some(a); }
    }
    let borrow = |a: StopIdx, b: StopIdx| sh.borrow(&app.tt, run.mode, &run.line, a, b);
    let next = (i + 1 < run.calls.len()).then(|| borrow(c.stop, run.calls[i + 1].stop)).flatten();
    let prev = (i > 0).then(|| borrow(run.calls[i - 1].stop, c.stop)).flatten().map(|(p, pos)| (p, pos + 1));
    next.or(prev).and_then(|(p, pos)| sh.anchor(p, pos))
}

pub fn along(pts: &[LatLon], f: f32) -> (LatLon, Option<f32>) {
    let cum = polyline::cum_m(pts);
    let total = cum.last().copied().unwrap_or(0.0);
    if pts.len() < 2 || total <= 0.0 { return (pts.first().copied().unwrap_or(LatLon::NONE), None); }
    let (k, t) = polyline::locate(&cum, total * f.clamp(0.0, 1.0));
    (pts[k].lerp(&pts[k + 1], t), Some(pts[k].bearing_deg(&pts[k + 1]).round()))
}

pub fn position(app: &App, run: &Run, now: i64) -> Option<pb::Position> {
    let (mut p, way) = position_on(app, run, now, &served_at(app, run, now))?;
    if let Some(w) = way { p.way.get_or_insert_with(Default::default).path = Some(kante_shapes::encode(w)); }
    Some(p)
}

fn grow_bbox(bbox: &BBox, pad: f32) -> BBox {
    let mut grown = *bbox;
    grown.extend(&BBox::around(bbox.min, pad).min);
    grown.extend(&BBox::around(bbox.max, pad).max);
    grown
}

pub fn clip_way(pts: &[LatLon], bbox: &BBox, pad: f32) -> (Vec<LatLon>, Option<[f32; 2]>) {
    let n = pts.len();
    if n < 3 { return (pts.to_vec(), None); }
    let grown = grow_bbox(bbox, pad);
    let inside: Vec<bool> = pts.iter().map(|q| grown.contains(q)).collect();
    let hit = |k: usize| {
        inside[k] || inside[k + 1] || {
            let mut s = BBox::empty();
            s.extend(&pts[k]);
            s.extend(&pts[k + 1]);
            s.intersects(&grown)
        }
    };
    let (Some(first), Some(last)) = ((0..n - 1).find(|&k| hit(k)), (0..n - 1).rev().find(|&k| hit(k))) else { return (pts.to_vec(), None) };
    let (a, b) = (first, last + 1);
    if a == 0 && b == n - 1 { return (pts.to_vec(), None); }
    let cum = polyline::cum_m(pts);
    let total = cum[n - 1].max(0.01);
    (pts[a..=b].to_vec(), Some([cum[a] / total, cum[b] / total]))
}

fn hop_len(app: &App, run: &Run, i: usize, j: usize) -> f32 {
    if let (Some(sh), Some(p)) = (app.shapes.as_ref(), run.pattern) {
        if !run.calls[i..=j].iter().any(|c| c.planned.is_some()) {
            if let Some(m) = sh.piece_len(p, i, j) { return m; }
        }
    }
    match hop_way(app, run, i, j) {
        Some((pts, false)) => polyline::length_m(&pts),
        _ => app.tt.stops[run.calls[i].stop as usize].pos.dist_m(&app.tt.stops[run.calls[j].stop as usize].pos) * 1.2,
    }
}

fn way_len(app: &App, run: &Run, i: usize, j: usize, way: &Option<(Vec<LatLon>, bool)>) -> f32 {
    match way { Some((pts, false)) => polyline::length_m(pts), _ => hop_len(app, run, i, j) }
}

fn served_at(app: &App, run: &Run, now: i64) -> Vec<(usize, i64, i64)> {
    let mut served = served_with_profiles_applied(app, run).0;
    if let Some(m) = crate::motion::of(run.mode, &run.category) {
        let idx: Vec<usize> = served.iter().map(|s| s.0).collect();
        let whole = run.pattern.is_some() && app.shapes.is_some() && run.calls.iter().all(|c| c.planned.is_none());
        let (from, until) = if whole { (i64::MIN, i64::MAX) } else { (now - 900, now + 900) };
        crate::motion::fit(
            &mut served, &m, from, until, |k| Some(hop_len(app, run, idx[k], idx[k + 1])),
            |k| run.facts.measured(idx[k], OBSERVED_DEP), |k| run.facts.measured(idx[k], OBSERVED_ARR),
        );
    }
    served
}

fn hop_motion(run: &Run, len: f32, t: f32, tau: f32) -> (Option<[f32; 3]>, f32) {
    let uniform = if t > 0.0 { (tau / t).clamp(0.0, 1.0) } else { 1.0 };
    match crate::motion::of(run.mode, &run.category).and_then(|m| m.profile(len, t)) {
        Some([a, b, v]) => (Some([a, b, v]), crate::motion::share_at(a, b, v, len, t, tau.clamp(0.0, t))),
        None => (None, uniform),
    }
}

fn position_on(app: &App, run: &Run, now: i64, served: &[(usize, i64, i64)]) -> Option<(pb::Position, Option<Vec<LatLon>>)> {
    let pos = |i: usize| wire::ll_of(app.tt.stops[run.calls[i].stop as usize].pos);
    let (first, last, f, n) = (*served.first()?, *served.last()?, &run.facts, served.len());
    let basis = |i: usize, kind: u8| if !f.live { pb::Basis::Timetable } else if f.measured(i, kind) { pb::Basis::ObservedStop } else { pb::Basis::Forecast };
    let at = |k: usize, state: pb::PositionState, b: pb::Basis| {
        let (i, a, d) = served[k];
        pb::Position {
            state: state as i32, seq: i as u32, from: Some(pos(i)), to: Some(pos(i)), frac: 0.0, basis: b as i32,
            t: wire::ts(now), next_seq: None, dep: Some(wire::ts(d)), arr: Some(wire::ts(a)), way: None,
            point: anchor(app, run, i).map(wire::ll_of), heading: None,
        }
    };
    if now < first.2 { return Some((at(0, if now < first.1 { pb::PositionState::BeforeStart } else { pb::PositionState::At }, basis(first.0, OBSERVED_ARR)), None)); }
    if now >= last.1 { return Some((at(n - 1, pb::PositionState::Ended, basis(last.0, OBSERVED_ARR)), None)); }
    for (k, w) in served.windows(2).enumerate() {
        let ((i, a_i, d_i), (j, a_j, _)) = (w[0], w[1]);
        if now >= a_i && now < d_i { return Some((at(k, pb::PositionState::At, basis(i, OBSERVED_ARR)), None)); }
        if now >= d_i && now < a_j {
            let span = (a_j - d_i).max(1);
            let (frac, way) = (((now - d_i) as f32 / span as f32).clamp(0.0, 1.0), hop_way(app, run, i, j));
            let len = way_len(app, run, i, j, &way);
            let (motion, share) = hop_motion(run, len, span as f32, (now - d_i) as f32);
            let (point, heading) = way.as_ref().map_or((None, None), |(pts, _)| {
                let (p, h) = along(pts, share);
                (Some(wire::ll_of(p)), h)
            });
            let straight = way.as_ref().is_some_and(|w| w.1);
            return Some((
                pb::Position {
                    state: pb::PositionState::Between as i32, seq: i as u32, from: Some(pos(i)), to: Some(pos(j)),
                    frac, basis: basis(i, OBSERVED_DEP) as i32, t: wire::ts(now), next_seq: Some(j as u32),
                    dep: Some(wire::ts(d_i)), arr: Some(wire::ts(a_j)),
                    way: wire::hop_way(None, straight, None, motion, motion.map(|_| len.round())), point, heading,
                },
                way.map(|w| w.0),
            ));
        }
    }
    Some((at(n - 1, pb::PositionState::At, basis(last.0, OBSERVED_ARR)), None))
}

pub fn extra_badge(e: &ExtraTrip) -> pb::Line {
    pb::Line {
        name: e.line.clone(), category: e.line.chars().take_while(|c| c.is_ascii_alphabetic()).collect(),
        mode: wire::mode(e.mode.map_or("other", |m| m.as_str())) as i32, operator: String::new(),
    }
}

fn vias(app: &App, stops: impl Iterator<Item = StopIdx>, own: StationIdx, n: usize) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for s in stops {
        let (st, name) = (app.stop_station(s), app.stop_name(s));
        if st != own && out.last().map(String::as_str) != Some(name) { out.push(name.to_string()); }
        if out.len() >= n { break; }
    }
    out
}

// ------------------------------------------------------------------ Due

pub struct DueQuery { pub stops: Vec<StopIdx>, pub t: i64, pub before: i64, pub after: i64, pub limit: usize, pub to: Option<StationIdx> }

pub(crate) fn feeds_fresh(app: &App) -> bool {
    let (now, live) = (now_unix(), app.live.read());
    all_fresh(live.meta.feeds.iter().map(|f| if f.name() == pb::Feed::SiriEt { live.siri_at } else { live.gtfs_at }), now)
}
fn all_fresh(as_of: impl Iterator<Item = Option<i64>>, now: i64) -> bool {
    let mut any = false;
    for at in as_of {
        any = true;
        if !at.is_some_and(|t| now - t <= STALE_S) { return false; }
    }
    any
}
fn calls_after(calls: impl Iterator<Item = (StationIdx, bool, bool)>, to: StationIdx) -> bool {
    calls.into_iter().any(|(st, skipped, dropoff)| st == to && !skipped && dropoff)
}
fn snapshot_moments(from: i64, to: i64) -> Vec<i64> {
    let step = 120.max(((to - from).max(0) + MAX_SNAPSHOTS - 1) / MAX_SNAPSHOTS);
    let mut m: Vec<i64> = (0..).map(|k| from + step * k).take_while(|&t| t < to).collect();
    m.push(to);
    m
}
fn profiled_times(profiled: &[(usize, i64, i64)], plain: &[(usize, i64, i64)], i: usize, dep: Option<i64>) -> Option<(Option<i64>, Option<i64>)> {
    let (&(_, a, d), &(_, pa, pd)) = (profiled.iter().find(|s| s.0 == i)?, plain.iter().find(|s| s.0 == i)?);
    ((a, d) != (pa, pd)).then_some((Some(a), dep.map(|_| d)))
}

pub fn due(app: &App, q: &DueQuery) -> pb::DueResponse { due_in(app, app.live_view().as_deref(), q) }

pub fn due_in(app: &App, live: Option<&dyn LiveView>, q: &DueQuery) -> pb::DueResponse {
    let (tt, ages, (date, secs)) = (&app.tt, feed_age(app), time::from_unix(q.t - q.before));
    let (mut out, mut seen): (Vec<pb::Due>, std::collections::HashSet<(String, Date, usize)>) = Default::default();
    let in_set = |s: StopIdx| q.stops.contains(&s);
    let trip_item = |run: &Run, trip: TripIdx, pos: usize, delay: Option<i32>| {
        let t = &tt.trips[trip as usize];
        let number = tt.str(t.short_name);
        due_item(app, run, pos, app.line_badge(trip), tt.str(t.headsign).to_string(), (!number.is_empty()).then(|| number.to_string()), ages, q.t, delay, q.to)
    };
    let mut all: Vec<StopIdx> = q.stops.iter().flat_map(|&s| tt.stations[app.stop_station(s) as usize].stops.iter().copied()).collect();
    all.sort_unstable();
    all.dedup();
    let events = app.router.departures(&all, date, secs, DEPARTURE_SCAN, live);
    let (mut capped, day) = (events.len() >= DEPARTURE_SCAN, time::to_unix(date, 0));
    for e in events {
        if day + i64::from(e.live_dep) > q.t + q.after + PROFILE_MARGIN_S {
            capped = false;
            break;
        }
        let (run, pos) = (Run::of_trip(app, e.trip, e.date, live.and_then(|l| l.trip(e.date, e.trip))), e.pos as usize);
        if in_set(run.calls[pos].stop) && seen.insert((run.id.clone(), e.date, pos)) {
            out.push(trip_item(&run, e.trip, pos, Some(e.live_dep - e.dep)));
        }
    }
    let (mut area, mut sparse) = (BBox::empty(), false);
    for &s in &q.stops {
        area.extend(&tt.stops[s as usize].pos);
    }
    if !q.stops.is_empty() {
        let (c, moments) = (area.min.lerp(&area.max, 0.5), snapshot_moments(q.t - q.before, q.t + q.after));
        sparse = moments.windows(2).any(|w| w[1] - w[0] > 120);
        let mut under_way: Vec<_> = moments.into_iter().flat_map(|m| {
            let (d, s) = time::from_unix(m);
            app.router.vehicles(&BBox::around(c, 4000.0), d, s, live)
        }).collect();
        under_way.sort_unstable_by_key(|v| (v.trip, v.date, v.pos));
        under_way.dedup_by_key(|v| (v.trip, v.date));
        for v in under_way {
            let run = Run::of_trip(app, v.trip, v.date, live.and_then(|l| l.trip(v.date, v.trip)));
            for k in v.pos as usize..run.calls.len() {
                let c = &run.calls[k];
                let Some(a) = c.arr else { continue };
                if a > q.t + q.after + PROFILE_MARGIN_S {
                    break;
                }
                if in_set(c.stop) && a >= q.t - q.before && seen.insert((run.id.clone(), v.date, k)) {
                    out.push(trip_item(&run, v.trip, k, None));
                }
            }
        }
    }
    if let Some(l) = live {
        for x in l.extras().iter().filter(|x| !x.cancelled) {
            for (i, c) in x.calls.iter().enumerate() {
                let (Some(at), Some(leaves)) = (c.at(), c.leaves()) else { continue };
                if in_set(c.stop) && leaves >= q.t - q.before && at <= q.t + q.after + PROFILE_MARGIN_S {
                    let delay = c.dep.zip(c.aimed_dep).or(c.arr.zip(c.aimed_arr)).map(|(t, a)| (t - a) as i32);
                    out.push(due_item(app, &Run::of_extra(x), i, extra_badge(x), x.headsign.clone(), None, ages, q.t, delay, q.to));
                }
            }
        }
    }
    out.retain(|d| d.arr.or(d.dep).is_none_or(|a| i64::from(a) <= q.t + q.after));
    out.sort_by_key(|d| d.arr.or(d.dep).unwrap_or(u32::MAX));
    let truncated = out.len() > q.limit || capped;
    out.truncate(q.limit);
    pb::DueResponse { t: wire::ts(q.t), complete: !truncated && !sparse && live.is_some() && feeds_fresh(app), truncated, due: out }
}

#[allow(clippy::too_many_arguments)]
fn due_item(
    app: &App, run: &Run, i: usize, line: pb::Line, headsign: String, number: Option<String>,
    ages: FeedAges, now: i64, delay: Option<i32>, to: Option<StationIdx>,
) -> pb::Due {
    let (tt, c) = (&app.tt, &run.calls[i]);
    let here = &tt.stops[c.stop as usize];
    let (mut arr, mut dep, mut profiled) = (c.arr.or(c.dep), c.dep, false);
    let forecast = (arr, dep);
    if run.facts.observed_pos >= 0 && !c.skipped {
        let (with, applied) = served_with_profiles_applied(app, run);
        if let Some((a, d)) = profiled_times(&with, &run.served(), i, dep).filter(|_| applied) {
            (arr, dep, profiled) = (a, d, true);
        }
    }
    let serves_to = to.map(|to| calls_after((i + 1..run.calls.len()).map(|k| (app.stop_station(run.calls[k].stop), run.calls[k].skipped, run.calls[k].dropoff)), to));
    let (at, served) = (|k: usize| wire::ll_of(tt.stops[run.calls[k].stop as usize].pos), |k: &usize| !run.calls[*k].skipped);
    let state = match (arr, dep) {
        (Some(a), _) if now < a => pb::DueState::Approaching,
        (_, Some(d)) if now <= d => pb::DueState::AtStop,
        (Some(a), None) if now <= a + 60 => pb::DueState::AtStop,
        _ => pb::DueState::Departed,
    };
    let bearing = |a: usize, b: usize| {
        let (pa, pb) = (&tt.stops[run.calls[a].stop as usize].pos, &tt.stops[run.calls[b].stop as usize].pos);
        (pa.dist_m(pb) > 5.0).then(|| pa.bearing_deg(pb).round())
    };
    pb::Due {
        trip_id: run.id.clone(), service_date: time::fmt_date(run.date), seq: i as u32, line: Some(line), headsign, number,
        vias: vias(app, run.calls[i + 1..].iter().filter(|c| !c.skipped).map(|c| c.stop), here.station, 3),
        quay_id: here.gtfs_id.clone(), quay_label: here.label.clone(),
        planned_label: c.planned.map(|p| tt.stops[p as usize].label.clone()),
        arr: arr.map(wire::ts), dep: dep.map(wire::ts), delay_s: delay.filter(|_| run.calls[i].live),
        cancelled: run.cancelled || c.skipped,
        approach_bearing: (i > 0).then(|| bearing(i - 1, i)).flatten(),
        depart_bearing: (i + 1 < run.calls.len()).then(|| bearing(i, i + 1)).flatten(),
        state: state as i32, eta_s: wire::secs(arr.map_or(0, |a| a - now)),
        live_info: Some(live_info(&run.facts, ages, now)), extra: run.extra, profiled,
        forecast_arr: profiled.then_some(forecast.0).flatten().map(wire::ts),
        forecast_dep: profiled.then_some(forecast.1).flatten().map(wire::ts),
        aimed_arr: c.aimed_arr.or(c.aimed_dep).map(wire::ts), aimed_dep: c.aimed_dep.map(wire::ts),
        pickup: c.pickup && !c.skipped, serves_to,
        prev_stop: (0..i).rev().find(served).map(at), next_stop: (i + 1..run.calls.len()).find(served).map(at),
    }
}

// ------------------------------------------------------------------ Match

pub struct MatchQuery<'a> { pub from: StationIdx, pub dep: i64, pub to: Option<StationIdx>, pub arr: Option<i64>, pub line: &'a str, pub number: &'a str }

pub(crate) fn norm(s: &str) -> String { s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect() }

struct Found { trip: TripIdx, date: Date, from: u16, to: Option<u16>, line_fits: bool, number_fits: bool, then: Vec<pb::MatchNext> }

pub fn match_trip(app: &App, q: &MatchQuery) -> pb::MatchResponse {
    const TOL: i64 = 60;
    let (tt, (date, secs), line, number) = (&app.tt, time::from_unix(q.dep - TOL), norm(q.line), norm(q.number));
    let digits: String = line.chars().filter(|c| c.is_ascii_digit()).collect::<String>().trim_start_matches('0').to_string();
    let mut found: Vec<Found> = Vec::new();
    for e in app.router.departures(&tt.stations[q.from as usize].stops, date, secs, 200, None) {
        let dep = time::to_unix(date, e.dep);
        if dep > q.dep + TOL { break; }
        if (dep - q.dep).abs() > TOL || found.iter().any(|f| f.trip == e.trip && f.date == e.date) { continue; }
        let (to_pos, then) = match q.to {
            Some(to) => match reach(app, e.trip, e.date, e.pos as usize + 1, to, q.arr, TOL) { Some(r) => r, None => continue },
            None => (None, Vec::new()),
        };
        let l = tt.trip_line(e.trip);
        let line_fits = line.is_empty() || norm(&l.name) == line || norm(&format!("{}{}", l.category, l.name)) == line || norm(&l.category) == line;
        let short = norm(tt.str(tt.trips[e.trip as usize].short_name));
        let number_fits = (!number.is_empty() && short.trim_start_matches('0') == number.trim_start_matches('0'))
            || (!digits.is_empty() && short.trim_start_matches('0') == digits);
        found.push(Found { trip: e.trip, date: e.date, from: e.pos, to: to_pos, line_fits, number_fits, then });
    }
    let mut pool: Vec<&Found> = found.iter().collect();
    for keep in [|f: &&Found| f.number_fits, |f: &&Found| f.line_fits] {
        let narrowed: Vec<&Found> = pool.iter().copied().filter(keep).collect();
        if !narrowed.is_empty() { pool = narrowed; }
    }
    if !line.is_empty() && !pool.iter().any(|f| f.line_fits || f.number_fits) { pool.clear(); }
    match pool.as_slice() {
        [f] => pb::MatchResponse {
            r#match: Some(pb::MatchRef {
                trip_id: tt.trip_gtfs_id(f.trip).to_string(), service_date: time::fmt_date(f.date),
                from_seq: f.from.into(), to_seq: f.to.map(u32::from), then: f.then.clone(),
            }),
            candidates: 1, reason: pb::MatchReason::Unique as i32,
        },
        [] => pb::MatchResponse { r#match: None, candidates: 0, reason: pb::MatchReason::None as i32 },
        many => pb::MatchResponse { r#match: None, candidates: many.len() as u32, reason: pb::MatchReason::Ambiguous as i32 },
    }
}

fn reach(app: &App, trip: TripIdx, date: Date, start: usize, to: StationIdx, arr: Option<i64>, tol: i64) -> Option<(Option<u16>, Vec<pb::MatchNext>)> {
    let tt = &app.tt;
    let find = |t: TripIdx, d: Date, from: usize| {
        let pat = app.trip_stops(t);
        (from..pat.len()).find(|&p| app.stop_station(pat[p]) == to && arr.is_none_or(|a| (time::to_unix(d, tt.arr(t, p)) - a).abs() <= tol))
    };
    if let Some(p) = find(trip, date, start) { return Some((Some(p as u16), Vec::new())); }
    let (mut chain, mut cur, mut d) = (Vec::new(), trip, date);
    for _ in 0..3 {
        let pat = app.trip_stops(cur);
        let (last, end) = (pat.len() - 1, time::to_unix(d, tt.arr(cur, pat.len() - 1)));
        let day_of = |t: TripIdx| [d, d + 1, d - 1].into_iter().find(|&dd| tt.trip_active(t, dd) && (end - 120..=end + 3 * 3600).contains(&time::to_unix(dd, tt.dep(t, 0))));
        let linked: Vec<(TripIdx, Date)> = tt.continuations_from(cur).iter()
            .filter(|c| c.service == NONE || tt.service_active(c.service, d)).filter_map(|c| day_of(c.to).map(|dd| (c.to, dd))).collect();
        let pick = |cands: &[(TripIdx, Date)]| -> Option<(TripIdx, Date, Option<usize>)> {
            let hits: Vec<_> = cands.iter().filter_map(|&(t, dd)| find(t, dd, 1).map(|p| (t, dd, Some(p)))).collect();
            (hits.len() == 1).then(|| hits[0])
        };
        let step = pick(&linked).or_else(|| {
            if arr.is_none() || !matches!(tt.trip_line(cur).mode, Mode::Rail | Mode::RackRail) { return None; }
            let (parts, here) = (divided_parts(tt.str(tt.trips[cur as usize].headsign)), &tt.stops[pat[last] as usize]);
            fn track(s: &Stop) -> &str { s.label.trim_end_matches(|c: char| c.is_ascii_alphabetic() || c == '-') }
            let mine = track(here);
            if parts.len() < 2 || mine.is_empty() { return None; }
            let (qd, qs) = time::from_unix(end);
            let onward: Vec<(TripIdx, Date)> = app.router.departures(&tt.stations[here.station as usize].stops, qd, qs, 400, None).into_iter()
                .filter(|e| e.pos == 0 && e.trip != cur && (0..=600).contains(&(time::to_unix(qd, e.dep) - end)))
                .filter(|e| track(&tt.stops[e.stop as usize]) == mine && is_part(&parts, tt.str(tt.trips[e.trip as usize].headsign)))
                .map(|e| (e.trip, e.date)).collect();
            pick(&onward)
        });
        match step {
            Some((t, dd, hit)) => {
                chain.push(pb::MatchNext { trip_id: tt.trip_gtfs_id(t).to_string(), service_date: time::fmt_date(dd), to_seq: hit.map(|p| p as u32) });
                return Some((None, chain));
            }
            None => {
                let [(t, dd)] = linked.as_slice() else { return None };
                chain.push(pb::MatchNext { trip_id: tt.trip_gtfs_id(*t).to_string(), service_date: time::fmt_date(*dd), to_seq: None });
                (cur, d) = (*t, *dd);
            }
        }
    }
    None
}

pub fn divided_parts(headsign: &str) -> Vec<String> { headsign.split('|').map(norm).filter(|p| !p.is_empty()).collect() }
pub fn is_part(parts: &[String], headsign: &str) -> bool {
    let h = norm(headsign);
    !h.is_empty() && parts.contains(&h)
}
pub async fn run_heavy<T: Send + 'static>(heavy: &Arc<tokio::sync::Semaphore>, work: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    let permit = heavy.clone().acquire_owned().await.ok()?;
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        work()
    }).await.ok()
}
pub fn station_of(app: &App, id: &str) -> Option<StationIdx> {
    if let Some(s) = id.strip_prefix("st:") {
        return app.station_ids.get(s).copied();
    }
    let n: u32 = id.trim().parse().ok()?;
    let mut keys = vec![n.to_string(), format!("Parent{n}")];
    if (8_500_000..8_600_000).contains(&n) {
        keys.insert(0, format!("Parentch:1:sloid:{}", n - 8_500_000));
        keys.insert(1, format!("ch:1:sloid:{}", n - 8_500_000));
    }
    keys.iter().find_map(|k| app.station_ids.get(k.as_str()).copied())
}

// ------------------------------------------------------------------ Vehicles & StreamVehicles

#[allow(clippy::too_many_arguments)]
fn vehicle_of(app: &App, run: &Run, line: pb::Line, headsign: String, live: pb::LiveState, ages: FeedAges, t: i64, bbox: &BBox, near: bool) -> Option<pb::Vehicle> {
    let served = served_at(app, run, t);
    let (p, way) = position_on(app, run, t, &served)?;
    let outside = near && !p.point.is_none_or(|c| grow_bbox(bbox, VEHICLE_WAY_PAD_M).contains(&c.lat_lon()));
    if matches!(p.state(), pb::PositionState::BeforeStart | pb::PositionState::Ended) || outside { return None; }
    let clip_encode = |w: &[LatLon]| {
        let (part, span) = clip_way(w, bbox, VEHICLE_WAY_PAD_M);
        (Some(kante_shapes::encode(part)), span)
    };
    let ((hop_path, hop_span), mut hw) = (way.as_deref().map_or((None, None), clip_encode), p.way);
    if hop_path.is_some() || hop_span.is_some() {
        let w = hw.get_or_insert_with(Default::default);
        (w.path, w.span) = (hop_path, hop_span.map(|[start, end]| pb::Span { start, end }));
    }
    let next = p.next_seq.unwrap_or(p.seq) as usize;
    let behind = served.iter().position(|s| s.0 == p.seq as usize).filter(|&k| k > 0).and_then(|k| {
        let (path, span) = clip_encode(&hop_way(app, run, served[k - 1].0, served[k].0)?.0);
        wire::hop_way(path, false, span, None, None)
    });
    let onward = served.iter().position(|s| s.0 == next).and_then(|k| {
        let (&(_, _, dep), &(nj, arr, _)) = (served.get(k)?, served.get(k + 1)?);
        let way = hop_way(app, run, next, nj);
        let ((path, span), len) = (way.as_ref().map_or((None, None), |(w, _)| clip_encode(w)), way_len(app, run, next, nj, &way));
        let (motion, _) = hop_motion(run, len, (arr - dep) as f32, 0.0);
        Some(pb::Onward {
            next_seq: nj as u32, to: Some(wire::ll_of(app.tt.stops[run.calls[nj].stop as usize].pos)), dep: wire::ts(dep), arr: wire::ts(arr),
            way: wire::hop_way(path, way.is_some_and(|w| w.1), span, motion, motion.map(|_| len.round())),
        })
    });
    Some(pb::Vehicle {
        trip_id: run.id.clone(), service_date: time::fmt_date(run.date), line: Some(line), headsign,
        from: p.from, to: p.to, dep: p.dep.unwrap_or_else(|| wire::ts(t)), arr: p.arr.unwrap_or_else(|| wire::ts(t)),
        next_stop: app.stop_name(run.calls[next].stop).to_string(), next_seq: next as u32, live: live as i32,
        frac: p.frac, basis: p.basis, live_info: Some(live_info(&run.facts, ages, t)), extra: run.extra,
        way: hw, point: p.point, heading: p.heading, onward, behind,
    })
}

pub fn vehicles(app: &App, bbox: &BBox, t: i64) -> pb::VehiclesResponse { vehicles_in(app, app.live_view().as_deref(), bbox, t) }

/// Orders vehicles by a hash of their trip: trips are numbered line by line, so a cut in their own order would keep whole lines and lose others.
fn spread(v: &mut [kante_raptor::VehicleSeg]) { v.sort_unstable_by_key(|v| (v.trip.wrapping_mul(0x9E37_79B1), v.date)); }

pub fn vehicles_in(app: &App, live: Option<&dyn LiveView>, bbox: &BBox, t: i64) -> pb::VehiclesResponse {
    const MAX: usize = 1500;
    let ((date, secs), tt, ages, mut out) = (time::from_unix(t), &app.tt, feed_age(app), Vec::new());
    let mut under_way = app.router.vehicles(bbox, date, secs, live);
    if under_way.len() > MAX { spread(&mut under_way); }
    for part in under_way.chunks(MAX) {
        if out.len() >= MAX { break; }
        out.par_extend(part.par_iter().filter_map(|v| {
            let tl = live.and_then(|l| l.trip(v.date, v.trip));
            if tl.is_some_and(|l| l.cancelled) { return None; }
            let head = tt.str(tt.trips[v.trip as usize].headsign).to_string();
            vehicle_of(app, &Run::of_trip(app, v.trip, v.date, tl), app.line_badge(v.trip), head, App::live_state_pb(tl), ages, t, bbox, true)
        }));
    }
    out.truncate(MAX);
    if let Some(l) = live {
        for x in l.extras().iter().filter(|x| !x.cancelled) {
            if out.len() >= MAX { break; }
            let run = Run::of_extra(x);
            let st = if run.facts.observed_pos >= 0 { pb::LiveState::Observed } else { pb::LiveState::Predicted };
            let Some(v) = vehicle_of(app, &run, extra_badge(x), x.headsign.clone(), st, ages, t, bbox, false) else { continue };
            if [v.from, v.to, v.point].into_iter().any(|c| c.is_some_and(|p| bbox.contains(&p.lat_lon()))) { out.push(v); }
        }
    }
    pb::VehiclesResponse { t: wire::ts(t), vehicles: out }
}

pub fn extra_departures(app: &App, live: &dyn LiveView, stops: &[StopIdx], from: i64, until: i64) -> Vec<pb::Departure> {
    let (tt, mut out) = (&app.tt, Vec::new());
    for x in live.extras() {
        for (i, c) in x.calls.iter().enumerate() {
            let Some(dep) = c.dep.filter(|_| i + 1 < x.calls.len()) else { continue };
            if !stops.contains(&c.stop) || dep < from || dep > until {
                continue;
            }
            let (next, here) = (x.calls.get(i + 1), &tt.stops[c.stop as usize]);
            out.push(pb::Departure {
                line: Some(extra_badge(x)), headsign: x.headsign.clone(), number: None, trip_id: x.id.clone(),
                service_date: time::fmt_date(x.date), seq: i as u32, dep: wire::ts(dep), aimed_dep: c.aimed_dep.map(wire::ts),
                live: true, cancelled: x.cancelled || c.skipped, quay_id: here.gtfs_id.clone(), planned_label: None,
                towards: next.map(|n| tt.stations[n.station as usize].name.clone()),
                bearing: next.map(|n| here.pos.bearing_deg(&tt.stops[n.stop as usize].pos).round()), headway_s: None,
            });
        }
    }
    out
}

pub struct StreamSlot(Arc<App>);
impl StreamSlot {
    pub fn take(app: &Arc<App>) -> Option<StreamSlot> {
        use std::sync::atomic::Ordering;
        if app.streams.fetch_add(1, Ordering::SeqCst) >= MAX_STREAMS {
            app.streams.fetch_sub(1, Ordering::SeqCst);
            return None;
        }
        Some(StreamSlot(app.clone()))
    }
}
impl Drop for StreamSlot {
    fn drop(&mut self) { self.0.streams.fetch_sub(1, std::sync::atomic::Ordering::SeqCst); }
}

pub fn stream(app: Arc<App>, bbox: BBox, slot: StreamSlot) -> impl futures_util::Stream<Item = pb::VehiclesResponse> {
    let (rx, stop) = (app.live_tx.subscribe(), app.shutdown.subscribe());
    futures_util::stream::unfold((app, rx, stop, true, slot), move |(app, mut rx, mut stop, first, slot)| async move {
        if *stop.borrow() {
            return None;
        }
        if !first {
            let tick = tokio::time::sleep(std::time::Duration::from_secs(15));
            tokio::select! {
                r = rx.changed() => { r.ok()?; }
                _ = stop.changed() => return None,
                _ = tick => {}
            }
        }
        let (now, a) = (now_unix(), app.clone());
        let body = run_heavy(&app.heavy, move || vehicles(&a, &bbox, now)).await?;
        Some((body, (app, rx, stop, false, slot)))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_cut_keeps_some_of_every_line() {
        let seg = |trip| kante_raptor::VehicleSeg { trip, date: 1, pos: 0, dwell: false, dep: 0, arr: 0 };
        let (mut a, mut b): (Vec<_>, Vec<_>) = ((0..3000).map(seg).collect(), (0..3000).rev().map(seg).collect());
        spread(&mut a);
        spread(&mut b);
        assert_eq!(a, b);
        for line in 0..30 {
            let kept = a[..1500].iter().filter(|v| v.trip / 100 == line).count();
            assert!((40..=60).contains(&kept), "line {line}: {kept} of 100");
        }
    }

    #[test]
    fn board_completeness_snapshots_calls_profiles_and_dividing() {
        let ok = Some(995);
        assert!(all_fresh([ok, Some(980)].into_iter(), 1000 + STALE_S - 25));
        for stale in [vec![ok, Some(500)], vec![ok, None], vec![]] {
            assert!(!all_fresh(stale.into_iter(), 1000));
        }
        assert_eq!((snapshot_moments(1000, 1300), snapshot_moments(1000, 1000)), (vec![1000, 1120, 1240, 1300], vec![1000]));
        assert!(snapshot_moments(0, 1200).windows(2).all(|w| w[1] - w[0] <= 120));
        let (wide, two_h) = (snapshot_moments(0, 10_800), snapshot_moments(0, 7200));
        assert!(wide.len() as i64 <= MAX_SNAPSHOTS + 1 && (wide[0], *wide.last().unwrap()) == (0, 10_800) && wide.windows(2).all(|w| w[1] - w[0] <= 180));
        assert!(two_h.len() == 61 && two_h.windows(2).all(|w| w[1] - w[0] <= 120) && snapshot_moments(0, 7201).windows(2).any(|w| w[1] - w[0] > 120));

        let calls = [(3, false, true), (7, true, true), (9, false, true), (11, false, false)];
        assert!(calls_after(calls.into_iter(), 9) && !calls_after(calls.into_iter(), 7) && !calls_after(calls.into_iter(), 4) && !calls_after(calls.into_iter(), 11));
        assert!(calls_after([(11, false, false), (11, false, true)].into_iter(), 11));

        let (profiled, plain) = ([(2, 100, 120), (3, 190, 200), (4, 260, 260)], [(2, 100, 120), (3, 210, 220), (4, 300, 300)]);
        assert_eq!(profiled_times(&profiled, &plain, 3, Some(220)), Some((Some(190), Some(200))));
        assert_eq!((profiled_times(&profiled, &profiled, 3, Some(200)), profiled_times(&profiled, &plain, 4, None)), (None, Some((Some(260), None))));
        assert_eq!((profiled_times(&profiled, &plain, 5, None), profiled_times(&profiled, &profiled, 2, Some(110))), (None, None));

        let parts = divided_parts("St. Moritz | Davos Platz");
        assert!(parts.len() == 2 && is_part(&parts, "St. Moritz") && is_part(&parts, "Davos Platz") && !is_part(&parts, "Landquart"));
        assert!(divided_parts("Bern").len() == 1 && divided_parts("").is_empty());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_cancelled_request_keeps_its_permit_until_the_work_ends() {
        let heavy = Arc::new(tokio::sync::Semaphore::new(1));
        let ((release, wait), (done_tx, done_rx)) = (std::sync::mpsc::channel::<()>(), std::sync::mpsc::channel::<()>());
        let h = heavy.clone();
        let req = tokio::spawn(async move {
            run_heavy(&h, move || {
                wait.recv().ok();
                done_tx.send(()).ok();
            }).await
        });
        while heavy.available_permits() > 0 {
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
        }
        req.abort();
        let _ = req.await;
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        assert_eq!(heavy.available_permits(), 0);
        release.send(()).unwrap();
        done_rx.recv().unwrap();
        for _ in 0..100 {
            if heavy.available_permits() == 1 {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
        }
        panic!("the permit was not given back after the work ended");
    }
}

// ------------------------------------------------------------------ train formations

pub mod formation {
    use crate::pb;
    use crate::state::App;
    use axum::http::StatusCode;
    use kante_core::{time::Date, ExtraTrip, Mode, ServiceIdx, Timetable};
    use parking_lot::Mutex;
    use std::collections::{HashMap, VecDeque};
    use std::path::Path;
    use std::sync::{Arc, OnceLock};
    use std::time::{Duration, Instant};

    const URL: &str = "https://api.opentransportdata.swiss/formation/v2/formations_full";
    const URL_STOPS: &str = "https://api.opentransportdata.swiss/formation/v2/formations_stop_based";
    const KEEP: Duration = Duration::from_secs(600);
    const STALE: Duration = Duration::from_secs(2 * 3600);
    const BACK_OFF: Duration = Duration::from_secs(30);
    const KEEP_NONE: Duration = Duration::from_secs(600);
    const KEEP_FAILED: Duration = Duration::from_secs(180);
    const PER_MINUTE: usize = 45;
    const SLOT_WAIT: Duration = Duration::from_secs(4);
    const PER_DAY: usize = 18_000;
    const MAX_KEPT: usize = 4000;
    const EVUS: &[&str] = &["BLSP", "SBBP", "MBC", "OeBB", "RhB", "SOB", "THURBO", "TPF", "TRN", "VDBB", "ZB", "SZU"];

    #[derive(Clone)]
    pub struct Kept { at: Instant, pub status: StatusCode, pub formation: Option<Arc<pb::Formation>> }
    #[derive(Clone)]
    enum Outcome { Kept(Kept), Failed(StatusCode, &'static str) }
    #[derive(Clone, Copy)]
    struct Failed { at: Instant, status: StatusCode, msg: &'static str, spent: bool }

    #[derive(Default)]
    struct Cache {
        kept: HashMap<String, Kept>, asking: HashMap<String, tokio::sync::watch::Receiver<Option<Outcome>>>,
        failed: HashMap<String, Failed>, sent: VecDeque<Instant>, day: Option<(u64, usize)>,
    }

    fn without_a_call(kept: Option<&Kept>, failed: Option<&Failed>) -> Option<Result<Kept, (StatusCode, &'static str)>> {
        if let Some(k) = kept.filter(|k| k.at.elapsed() < if k.status == StatusCode::OK { KEEP } else { KEEP_NONE }) { return Some(Ok(k.clone())); }
        let f = failed?;
        let stand_in = kept.filter(|k| k.status == StatusCode::OK && k.at.elapsed() < STALE);
        ((f.at.elapsed() < BACK_OFF && stand_in.is_some()) || (f.spent && f.at.elapsed() < KEEP_FAILED)).then(|| stand_in.cloned().ok_or((f.status, f.msg)))
    }
    fn cache() -> &'static Mutex<Cache> {
        static C: OnceLock<Mutex<Cache>> = OnceLock::new();
        C.get_or_init(|| Mutex::new(Cache::default()))
    }
    fn agent() -> &'static ureq::Agent {
        static A: OnceLock<ureq::Agent> = OnceLock::new();
        A.get_or_init(|| ureq::Agent::new_with_config(
            ureq::Agent::config_builder()
                .user_agent(kante_rt::fetch::USER_AGENT).http_status_as_error(false)
                .redirect_auth_headers(ureq::config::RedirectAuthHeaders::SameHost)
                .timeout_connect(Some(Duration::from_secs(8))).timeout_global(Some(Duration::from_secs(20))).build(),
        ))
    }
    fn day_number(s: &str) -> Option<i64> {
        let b = s.as_bytes();
        let ok = b.len() == 10 && b[4] == b'-' && b[7] == b'-' && b.iter().enumerate().all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit());
        ok.then(|| kante_core::time::parse_date(s).map(i64::from)).flatten()
    }
    fn in_window(day: i64) -> bool {
        let today = crate::moment::now_unix() / 86_400;
        (today - 1..=today + 4).contains(&day)
    }

    fn on_rails(m: Mode) -> bool { matches!(m, Mode::Rail | Mode::RackRail) }

    /// The numbers of the timetable's rail trips with the services they run on, sorted.
    pub struct TrainNumbers(Vec<(u32, ServiceIdx)>);
    impl TrainNumbers {
        pub fn new(tt: &Timetable) -> Self {
            let mut all: Vec<_> = tt.patterns.iter().filter(|p| on_rails(tt.lines[p.line as usize].mode))
                .flat_map(|p| &tt.trips[p.trips_off as usize..(p.trips_off + p.n_trips) as usize])
                .filter_map(|t| Some((tt.str(t.short_name).trim().parse().ok()?, t.service))).collect();
            all.sort_unstable();
            all.dedup();
            all.shrink_to_fit();
            TrainNumbers(all)
        }
        fn runs(&self, tt: &Timetable, train: u32, date: Date) -> bool {
            self.0[self.0.partition_point(|x| x.0 < train)..].iter().take_while(|x| x.0 == train).any(|x| tt.service_active(x.1, date))
        }
    }
    /// Whether a train added live has this number: it is in its reference only ("ch:1:sjyid:100001:24125-001").
    fn is_extra(x: &ExtraTrip, train: u32, date: Date) -> bool {
        let number = x.id.rsplit(':').next().and_then(|s| s.split('-').next());
        x.date == date && x.mode.is_none_or(on_rails) && number.and_then(|n| n.parse().ok()) == Some(train)
    }
    /// Whether a train of this number runs that day, by the timetable or added live. Asked before any call goes out:
    /// a made-up number would cost two of the few there are for everyone.
    fn runs(app: &App, train: u32, date: Date) -> bool {
        app.train_numbers.get_or_init(|| TrainNumbers::new(&app.tt)).runs(&app.tt, train, date)
            || app.live_view().is_some_and(|l| l.extras().iter().any(|x| is_extra(x, train, date)))
    }

    pub async fn fetch(app: Arc<App>, evu: &str, date: &str, train: &str) -> Result<Kept, (StatusCode, &'static str)> {
        let evu = EVUS.iter().find(|e| e.eq_ignore_ascii_case(evu.trim())).ok_or((StatusCode::BAD_REQUEST, "unknown evu"))?;
        let train = train.trim().trim_start_matches('0');
        if train.is_empty() || train.len() > 6 || !train.bytes().all(|c| c.is_ascii_digit()) { return Err((StatusCode::BAD_REQUEST, "train: a train number")); }
        let day = day_number(date.trim()).ok_or((StatusCode::BAD_REQUEST, "date: YYYY-MM-DD"))?;
        if !in_window(day) { return Err((StatusCode::NOT_FOUND, "no formation for this day")); }
        let (date, id) = (date.trim().to_string(), format!("{evu}/{}/{train}", date.trim()));
        let known = train.parse().is_ok_and(|n| runs(&app, n, day as Date));
        let job = {
            let mut c = cache().lock();
            if let Some(r) = without_a_call(c.kept.get(&id), c.failed.get(&id)) { return r; }
            match c.asking.get(&id) {
                Some(job) => job.clone(),
                None if !known => return Err((StatusCode::NOT_FOUND, "no such train runs that day")),
                None => {
                    let ((evu, train, key), (tx, rx)) = ((evu.to_string(), train.to_string(), id.clone()), tokio::sync::watch::channel(None));
                    tokio::spawn(async move {
                        let (got, spent) = ask(app, evu, date, train).await;
                        let mut c = cache().lock();
                        c.asking.remove(&key);
                        match &got {
                            Outcome::Failed(status, msg) => {
                                if c.failed.len() >= MAX_KEPT { c.failed.retain(|_, f| f.at.elapsed() < BACK_OFF.max(KEEP_FAILED)); }
                                c.failed.insert(key, Failed { at: Instant::now(), status: *status, msg, spent });
                            }
                            Outcome::Kept(k) => {
                                c.failed.remove(&key);
                                if c.kept.len() >= MAX_KEPT { evict(&mut c.kept); }
                                c.kept.insert(key, k.clone());
                            }
                        }
                        tx.send_replace(Some(got));
                    });
                    c.asking.insert(id.clone(), rx.clone());
                    rx
                }
            }
        };
        let got = match job.clone().wait_for(Option::is_some).await.map(|v| v.clone()) {
            Ok(v) => v,
            Err(_) => {
                let mut c = cache().lock();
                if c.asking.get(&id).is_some_and(|x| x.same_channel(&job)) { c.asking.remove(&id); }
                None
            }
        };
        match got.unwrap_or(Outcome::Failed(StatusCode::INTERNAL_SERVER_ERROR, "the formation request failed")) {
            Outcome::Kept(k) => Ok(k),
            Outcome::Failed(status, msg) => cache().lock().kept.get(&id)
                .filter(|k| k.status == StatusCode::OK && k.at.elapsed() < STALE).cloned().ok_or((status, msg)),
        }
    }

    fn evict(kept: &mut HashMap<String, Kept>) {
        kept.retain(|_, k| k.at.elapsed() < if k.status == StatusCode::OK { STALE } else { KEEP_NONE });
        while kept.len() >= MAX_KEPT {
            let Some(oldest) = kept.iter().min_by_key(|(_, k)| k.at).map(|(id, _)| id.clone()) else { break };
            kept.remove(&oldest);
        }
    }

    pub fn parse(body: &[u8]) -> Option<pb::Formation> {
        use serde_json::Value;
        let v: Value = serde_json::from_slice(body).ok()?;
        fn list<'a>(v: &'a Value, k: &str) -> &'a [Value] { v.get(k).and_then(Value::as_array).map_or(&[], Vec::as_slice) }
        fn at<'a>(v: &'a Value, path: &[&str]) -> &'a Value { path.iter().try_fold(v, |v, k| v.get(*k)).unwrap_or(&Value::Null) }
        let num = |v: &Value| v.as_f64().or_else(|| v.as_str().and_then(|s| s.trim().parse().ok())).unwrap_or(0.0);
        let (uint, flag) = (|v: &Value| num(v).max(0.0) as u32, |v: &Value| v.as_bool().unwrap_or(false));
        let text = |v: &Value| match v { Value::String(s) => s.clone(), Value::Number(n) => n.to_string(), _ => String::new() };
        let at_stops = list(&v, "formationsAtScheduledStops");
        let mut stops: Vec<pb::FormationStop> = at_stops.iter().map(|f| pb::FormationStop {
            uic: text(at(f, &["scheduledStop", "stopPoint", "uic"])),
            goals: list(at(f, &["formationShort"]), "vehicleGoals").iter().map(|g| pb::FormationGoal {
                from_position: uint(at(g, &["fromVehicleAtPosition"])), to_position: uint(at(g, &["toVehicleAtPosition"])),
                destination: text(at(g, &["destinationStopPoint", "name"])),
            }).collect(),
        }).collect();
        let mut vehicles: Vec<pb::FormationVehicle> = list(&v, "formations").iter().flat_map(|f| list(f, "formationVehicles")).map(|x| {
            let p = at(x, &["vehicleProperties"]);
            let picto = |k: &str| flag(at(p, &["pictoProperties", k]));
            pb::FormationVehicle {
                position: uint(at(x, &["position"])), number: Some(uint(at(x, &["number"]))).filter(|&n| n > 0),
                type_code: text(at(x, &["vehicleIdentifier", "typeCodeName"])), evn: text(at(x, &["vehicleIdentifier", "evn"])),
                stops: list(x, "formationVehicleAtScheduledStops").iter()
                    .map(|a| pb::FormationVehicleAt { uic: text(at(a, &["stopPoint", "uic"])), sectors: text(at(a, &["sectors"])) }).collect(),
                from_uic: text(at(p, &["fromStop", "uic"])), to_uic: text(at(p, &["toStop", "uic"])),
                length_m: num(at(p, &["length"])) as f32,
                seats_first: uint(at(p, &["number1class"])), seats_second: uint(at(p, &["number2class"])),
                restaurant_places: uint(at(p, &["numberRestaurantSpace"])), beds: uint(at(p, &["numberBeds"])),
                bike_platform: flag(at(p, &["bikePlatform"])), bike_hooks: uint(at(p, &["numberBikeHooks"])),
                low_floor: flag(at(p, &["lowFloorTrolley"])), closed: flag(at(p, &["closed"])),
                status: text(at(p, &["trolleyStatus"])), wheelchair_spaces: uint(at(p, &["accessibilityProperties", "numberWheelchairSpaces"])),
                wheelchair: picto("wheelchairPicto"), bike: picto("bikePicto"), stroller: picto("strollerPicto"),
                family: picto("familyZonePicto"), business: picto("businessZonePicto"), short_kind: String::new(),
            }
        }).collect();
        if vehicles.is_empty() {
            let strings: Vec<Option<&str>> = at_stops.iter().map(|f| at(f, &["formationShort", "formationShortString"]).as_str()).collect();
            vehicles = short_vehicles(&mut stops, &strings);
        }
        Some(pb::Formation { stops, vehicles })
    }

    fn read_day(path: &Path, now: u64) -> Option<(u64, usize)> {
        let text = std::fs::read_to_string(path).ok()?;
        let mut it = text.split_whitespace();
        let (start, n): (u64, usize) = (it.next()?.parse().ok()?, it.next()?.parse().ok()?);
        (start <= now && now - start < 86_400).then_some((start, n))
    }
    fn write_day(path: &Path, (start, n): (u64, usize)) {
        let tmp = path.with_extension("part");
        let wrote = std::fs::create_dir_all(path.parent().unwrap_or(Path::new(".")))
            .and_then(|_| std::fs::write(&tmp, format!("{start} {n}\n")))
            .and_then(|_| std::fs::rename(&tmp, path));
        if let Err(e) = wrote { eprintln!("formation: cannot keep the day's count in {}: {e}", path.display()); }
    }

    async fn slot(started: Instant, count: &Path) -> Result<(), Outcome> {
        loop {
            let wait = {
                let mut c = cache().lock();
                let (now, unix) = (Instant::now(), crate::moment::now_unix().max(0) as u64);
                while c.sent.front().is_some_and(|t| now.duration_since(*t) > Duration::from_secs(60)) { c.sent.pop_front(); }
                if c.day.is_none() { c.day = read_day(count, unix); }
                if c.day.is_none_or(|(start, _)| unix.saturating_sub(start) >= 86_400) { c.day = Some((unix, 0)); }
                if c.day.is_some_and(|(_, n)| n >= PER_DAY) {
                    return Err(Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "the formation requests of the day are used up"));
                }
                if c.sent.len() < PER_MINUTE {
                    c.sent.push_back(now);
                    if let Some((start, n)) = c.day.as_mut() {
                        *n += 1;
                        write_day(count, (*start, *n));
                    }
                    return Ok(());
                }
                c.sent.front().map(|t| (*t + Duration::from_secs(60)).saturating_duration_since(now) + Duration::from_millis(20))
            };
            match wait {
                Some(w) if started.elapsed() + w <= SLOT_WAIT => tokio::time::sleep(w).await,
                _ => return Err(Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "too many formation requests this minute")),
            }
        }
    }

    async fn get(url: &'static str, key: &str, evu: &str, date: &str, train: &str) -> Result<(u16, Vec<u8>), Outcome> {
        let (key, evu, date, train) = (key.trim().to_string(), evu.to_string(), date.to_string(), train.to_string());
        let got = tokio::task::spawn_blocking(move || -> Result<(u16, Vec<u8>), String> {
            let resp = agent().get(url).query("evu", &evu).query("operationDate", &date).query("trainNumber", &train)
                .header("Authorization", format!("Bearer {key}")).header("Accept", "application/json")
                .call().map_err(|e| e.to_string())?;
            let status = resp.status().as_u16();
            let body = resp.into_body().into_with_config().limit(16 << 20).read_to_vec().map_err(|e| e.to_string())?;
            Ok((status, body))
        }).await;
        match got {
            Ok(Ok(x)) => Ok(x),
            Ok(Err(e)) => {
                eprintln!("formation: {e}");
                Err(Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service could not be reached"))
            }
            Err(_) => Err(Outcome::Failed(StatusCode::INTERNAL_SERVER_ERROR, "the formation request failed")),
        }
    }

    fn failure(status: u16) -> Outcome {
        match status {
            401 | 403 => {
                eprintln!("formation: HTTP {status}: the key was refused (is it subscribed to the Train Formation Service?)");
                Outcome::Failed(StatusCode::SERVICE_UNAVAILABLE, "the server's key for the Train Formation Service was refused")
            }
            429 => Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "the Train Formation Service's quota is used up"),
            s => {
                eprintln!("formation: HTTP {s}");
                Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service answered with an error")
            }
        }
    }
    fn stops_day(day: i64) -> bool {
        let (today, secs) = kante_core::time::from_unix(crate::moment::now_unix());
        day == today as i64 || (day == today as i64 - 1 && secs < 5 * 3600)
    }
    async fn ask(app: Arc<App>, evu: String, date: String, train: String) -> (Outcome, bool) {
        let Some(key) = crate::live::secret(&app, "KANTE_OTD_FORMATION_KEY", "formation") else {
            return (Outcome::Failed(StatusCode::SERVICE_UNAVAILABLE, "no key for the Train Formation Service on this server"), false);
        };
        let count = app.data_dir.join("state").join("formation-calls");
        if let Err(o) = slot(Instant::now(), &count).await { return (o, false); }
        (ask_with(&key, &count, &evu, &date, &train).await, true)
    }
    fn interpret(status: u16, body: &[u8]) -> Option<Outcome> {
        match status {
            200 if !body.is_empty() => match parse(body) {
                Some(f) if !f.vehicles.is_empty() => Some(Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::OK, formation: Some(Arc::new(f)) })),
                Some(_) => None,
                None => Some(Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service's answer is not JSON")),
            },
            200 | 204 | 400 | 404 => None,
            s => Some(failure(s)),
        }
    }
    async fn ask_with(key: &str, count: &Path, evu: &str, date: &str, train: &str) -> Outcome {
        let none = || Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::NOT_FOUND, formation: None });
        let (status, body) = match get(URL, key, evu, date, train).await { Ok(x) => x, Err(o) => return o };
        if let Some(o) = interpret(status, &body) { return o; }
        if !day_number(date).is_some_and(stops_day) { return none(); }
        if let Err(o) = slot(Instant::now(), count).await { return o; }
        let (status2, body2) = match get(URL_STOPS, key, evu, date, train).await { Ok(x) => x, Err(o) => return o };
        if let Some(o) = interpret(status2, &body2) { return o; }
        if status == 400 {
            eprintln!("formation: HTTP 400 for {evu}/{date}/{train}: {}", String::from_utf8_lossy(&body[..body.len().min(300)]));
        }
        none()
    }

    #[derive(Debug, Clone, PartialEq)]
    struct ShortCoach { kind: String, number: Option<u32>, sector: String, offers: Vec<String>, closed: bool }

    fn short_coaches(text: &str) -> Option<Vec<ShortCoach>> {
        let bracketed = text.contains('[');
        let (mut inside, mut sector, mut out, mut rest) = (!bracketed, String::new(), Vec::new(), text);
        while !rest.is_empty() {
            if let Some(r) = rest.strip_prefix('@') {
                let c = r.chars().next().filter(char::is_ascii_uppercase)?;
                (sector, rest) = (c.to_string(), &r[c.len_utf8()..]);
                continue;
            }
            if let Some(r) = rest.strip_prefix(',') {
                rest = r;
                continue;
            }
            let end = rest.find([',', '@']).unwrap_or(rest.len());
            let part = rest[..end].trim();
            rest = &rest[end..];
            if part.is_empty() { continue; }
            let (before, p) = part.split_at(part.find(|c: char| !"[]()-=>%".contains(c)).unwrap_or(part.len()));
            let kind_len = p.find(|c: char| !(c.is_ascii_digit() || c.is_ascii_uppercase())).unwrap_or(p.len());
            if kind_len == 0 || kind_len > 3 { return None; }
            let (kind, mut p) = p.split_at(kind_len);
            let mut after = String::new();
            let closers = |p: &mut &str, after: &mut String| {
                let n = p.find(|c: char| c != ']' && c != ')').unwrap_or(p.len());
                after.push_str(&p[..n]);
                *p = &p[n..];
            };
            closers(&mut p, &mut after);
            let mut number = None;
            if let Some(r) = p.strip_prefix(':') {
                let n = r.find(|c: char| !c.is_ascii_digit()).unwrap_or(r.len());
                if n == 0 || n > 4 { return None; }
                (number, p) = (r[..n].parse::<u32>().ok().filter(|&n| n > 0), &r[n..]);
                closers(&mut p, &mut after);
            }
            let mut offers = Vec::new();
            if let Some(r) = p.strip_prefix('#') {
                let n = r.find(|c: char| !(c.is_ascii_uppercase() || c == ';')).unwrap_or(r.len());
                (offers, p) = (r[..n].split(';').filter(|o| !o.is_empty()).map(str::to_string).collect(), &r[n..]);
                closers(&mut p, &mut after);
            }
            if !p.is_empty() { return None; }
            inside |= before.contains('[');
            if inside && kind != "F" && kind != "X" {
                out.push(ShortCoach { kind: kind.to_string(), number, sector: sector.clone(), offers, closed: before.contains('-') });
            }
            if bracketed && after.contains(']') { inside = false; }
        }
        (!(bracketed && inside)).then_some(out)
    }

    type CoachSig = Vec<(String, Option<u32>)>;

    fn short_vehicles(stops: &mut [pb::FormationStop], strings: &[Option<&str>]) -> Vec<pb::FormationVehicle> {
        let (mut vehicles, mut part): (Vec<pb::FormationVehicle>, Option<(Vec<usize>, CoachSig)>) = (Vec::new(), None);
        for (stop, text) in stops.iter_mut().zip(strings) {
            let Some(coaches) = text.and_then(short_coaches).filter(|c| !c.is_empty()) else { continue };
            let sig: CoachSig = coaches.iter().map(|c| (c.kind.clone(), c.number)).collect();
            let mut reversed = sig.clone();
            reversed.reverse();
            let (ids, turned) = match &part {
                Some((ids, s)) if *s == sig => (ids.clone(), false),
                Some((ids, s)) if *s == reversed => (ids.clone(), true),
                _ => {
                    if let Some((ids, _)) = &part {
                        for &i in ids { vehicles[i].to_uic = stop.uic.clone(); }
                    }
                    let ids: Vec<usize> = (vehicles.len()..vehicles.len() + coaches.len()).collect();
                    for (i, c) in coaches.iter().enumerate() {
                        let has = |o: &str| c.offers.iter().any(|x| x == o);
                        vehicles.push(pb::FormationVehicle {
                            position: i as u32 + 1, number: c.number, short_kind: c.kind.clone(), from_uic: stop.uic.clone(),
                            closed: c.closed, low_floor: has("NF"), wheelchair: has("BHP"), bike: has("VH") || has("VR"),
                            stroller: has("KW"), family: has("FZ") || c.kind == "FA", business: has("BZ"), ..Default::default()
                        });
                    }
                    part = Some((ids.clone(), sig));
                    (ids, false)
                }
            };
            let at = |i: usize| ids[if turned { ids.len() - 1 - i } else { i }];
            for (i, c) in coaches.iter().enumerate() {
                let v = &mut vehicles[at(i)];
                v.stops.push(pb::FormationVehicleAt { uic: stop.uic.clone(), sectors: c.sector.clone() });
                v.closed |= c.closed;
            }
            for g in &mut stop.goals {
                let places: Vec<u32> = (g.from_position.max(1)..=g.to_position.min(coaches.len() as u32)).map(|p| vehicles[at(p as usize - 1)].position).collect();
                if let (Some(&lo), Some(&hi)) = (places.iter().min(), places.iter().max()) { (g.from_position, g.to_position) = (lo, hi); }
            }
        }
        if let (Some((ids, _)), Some(last)) = (&part, stops.last()) {
            for &i in ids { vehicles[i].to_uic = last.uic.clone(); }
        }
        vehicles
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        const STOP_BASED: &[u8] = concat!(
            r#"{"trainMetaInformation":{"trainNumber":616,"toCode":"11"},"formationsAtScheduledStops":["#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507000,"name":"Bern"}},"formationShort":{"formationShortString":"@A,[(LK,1:11@B,2:12#BHP;NF,2:13)]@C,F","#,
            r#""vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":2,"destinationStopPoint":{"uic":8507492,"name":"Spiez"}},"#,
            r#"{"fromVehicleAtPosition":3,"toVehicleAtPosition":4,"destinationStopPoint":{"uic":8507492,"name":"Interlaken Ost"}}]}},"#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507100,"name":"Thun"}},"formationShort":{"formationShortString":"@D,[(2:13,2:12#BHP;NF@E,1:11,LK)]","#,
            r#""vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":2,"destinationStopPoint":{"uic":8507492,"name":"Interlaken Ost"}},"#,
            r#"{"fromVehicleAtPosition":3,"toVehicleAtPosition":4,"destinationStopPoint":{"uic":8507492,"name":"Spiez"}}]}},"#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507483,"name":"Spiez"}},"formationShort":{"formationShortString":"@A,[2:13,-2:12#BHP;NF]","vehicleGoals":[]}},"#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507492,"name":"Interlaken Ost"}},"formationShort":{"vehicleGoals":[]}}]}"#,
        ).as_bytes();

        #[test]
        fn day_count_backoff_and_dates() {
            let dir = std::env::temp_dir().join(format!("kante-formation-{}", std::process::id()));
            let path = dir.join("state").join("formation-calls");
            assert_eq!(read_day(&path, 1_000_000), None);
            write_day(&path, (1_000_000, 17_321));
            assert_eq!(read_day(&path, 1_000_000 + 3600), Some((1_000_000, 17_321)));
            assert_eq!((read_day(&path, 1_000_000 + 86_400), read_day(&path, 999_000)), (None, None));
            std::fs::write(&path, "garbage").unwrap();
            assert_eq!(read_day(&path, 1_000_000), None);
            std::fs::remove_dir_all(&dir).ok();

            let ago = |s: u64| Instant::now().checked_sub(Duration::from_secs(s)).unwrap();
            let failed = |s: u64, spent: bool| Failed { at: ago(s), status: StatusCode::TOO_MANY_REQUESTS, msg: "no slot", spent };
            let ok = |s: u64| Kept { at: ago(s), status: StatusCode::OK, formation: None };
            let asks = |k: Option<&Kept>, f: Option<&Failed>| without_a_call(k, f).is_none();
            assert!(asks(None, None) && asks(None, Some(&failed(KEEP_FAILED.as_secs() + 1, true))));
            assert!(asks(None, Some(&failed(5, false))) && asks(Some(&ok(900)), Some(&failed(60, false))));
            assert!(matches!(without_a_call(Some(&ok(60)), None), Some(Ok(_))));
            assert!(matches!(without_a_call(None, Some(&failed(60, true))), Some(Err((StatusCode::TOO_MANY_REQUESTS, _)))));
            assert!(matches!(without_a_call(Some(&ok(900)), Some(&failed(60, true))), Some(Ok(_))));
            assert!(matches!(without_a_call(Some(&ok(900)), Some(&failed(5, false))), Some(Ok(_))));

            for (s, ok_d) in [
                ("2026-11-24", true), ("2026-1-24", false), ("2026/11/24", false),
                ("today", false), ("2026-99-99", false), ("2026-02-29", false), ("2028-02-29", true),
            ] {
                assert_eq!(day_number(s).is_some(), ok_d, "{s}");
            }
            assert_eq!((day_number("1970-01-01"), day_number("2026-11-24")), (Some(0), Some(20_781)));
            assert!(!in_window(day_number("2020-01-01").unwrap()));
            let (today, secs) = kante_core::time::from_unix(crate::moment::now_unix());
            assert!(stops_day(today as i64) && !stops_day(today as i64 + 1) && stops_day(today as i64 - 1) == (secs < 5 * 3600));
        }

        /// Two days (today and tomorrow) of an IC 616 and a bus 777, today only.
        fn timetable(today: Date) -> Timetable {
            use kante_core::{geo::LatLon, *};
            let line = |name: &str, mode| Line { gtfs_route_id: name.into(), name: name.into(), category: String::new(), mode, route_type: 0, agency: 0 };
            let trip = |pattern, short_name| Trip { pattern, service: 0, headsign: 0, short_name, gtfs_id: 0, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            let mut tt = Timetable { start_date: today, n_days: 2, service_words: 1, service_bits: vec![0b01].into(), ..Default::default() };
            for s in ["", "616", "777"] { tt.strings.push(s); }
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![line("IC", Mode::Rail), line("B", Mode::Bus)];
            tt.patterns = (0..2).map(|i| Pattern { line: i, stops_off: 0, n_stops: 1, trips_off: i, n_trips: 1 }).collect();
            let pos = LatLon::from_deg(46.949, 7.439);
            tt.stations = vec![Station { gtfs_id: "st".into(), name: "Bern".into(), pos, didok: 0, stops: vec![0], weight: 1, modes: 0 }];
            tt.stops = vec![Stop {
                gtfs_id: "q".into(), sloid: String::new(), station: 0, pos, label: String::new(), sectors: String::new(),
                precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0,
            }];
            (tt.pattern_stops, tt.stop_pattern_off) = (vec![0].into(), vec![0, 0].into());
            tt.trips = vec![trip(0, 1), trip(1, 2)].into();
            tt.set_times(&[0; 4]);
            tt
        }
        struct Added(Vec<ExtraTrip>);
        impl kante_core::LiveView for Added {
            fn trip(&self, _: Date, _: kante_core::TripIdx) -> Option<&kante_core::TripLive> { None }
            fn max_delay(&self) -> i32 { 0 }
            fn extras(&self) -> &[ExtraTrip] { &self.0 }
        }

        #[tokio::test]
        async fn only_trains_that_run_are_asked_for() {
            let today = kante_core::time::from_unix(crate::moment::now_unix()).0;
            let (date, tomorrow) = (kante_core::time::fmt_date(today), kante_core::time::fmt_date(today + 1));
            let app = Arc::new(App::bare(timetable(today)));
            let extra = |id: &str, mode| ExtraTrip { id: format!("extra:{id}"), date: today, mode, ..Default::default() };
            app.live.write().view = Some(Arc::new(Added(vec![
                extra("ch:1:sjyid:100001:30616-001", Some(Mode::Rail)), extra("ch:1:sjyid:100602:888-001", Some(Mode::Bus)),
            ])));
            // (trains that run get as far as the budget, which another test or a key would spend: told by `runs`)
            for (train, day, want) in [
                (616, today, true), (616, today + 1, false), (616, today - 1, false), (777, today, false), (999_999, today, false),
                (30_616, today, true), (30_616, today + 1, false), (888, today, false), (1, today, false), (100_001, today, false),
            ] {
                assert_eq!(runs(&app, train, day), want, "{train} on day {}", day - today);
            }
            let sent = cache().lock().sent.len();
            for (train, date) in [("999999", &date), ("0777", &date), ("616", &tomorrow), ("888", &date)] {
                let got = fetch(app.clone(), "SBBP", date, train).await;
                assert_eq!(got.err().map(|e| e.0), Some(StatusCode::NOT_FOUND), "{train}");
                let (c, id) = (cache().lock(), format!("SBBP/{date}/{}", train.trim_start_matches('0')));
                assert!(!c.asking.contains_key(&id) && !c.failed.contains_key(&id) && !c.kept.contains_key(&id), "{train}: nothing asked for");
            }
            assert_eq!(cache().lock().sent.len(), sent, "no call counted");
            // an answer already here is given, whatever the timetable says now
            let kept = Kept { at: Instant::now(), status: StatusCode::OK, formation: Some(Arc::default()) };
            cache().lock().kept.insert(format!("SBBP/{date}/4242"), kept);
            assert!(fetch(app, "SBBP", &date, "4242").await.is_ok());
        }

        #[test]
        fn full_and_stop_based_parsing() {
            let body = concat!(
                r#"{"formationsAtScheduledStops":[{"scheduledStop":{"stopPoint":{"uic":8507000}},"#,
                r#""formationShort":{"vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":4,"destinationStopPoint":{"name":"Brig"}}]}}],"#,
                r#""formations":[{"formationVehicles":[{"position":2,"number":11,"vehicleIdentifier":{"typeCodeName":"B","evn":"508520"},"#,
                r#""formationVehicleAtScheduledStops":[{"stopPoint":{"uic":8507000},"sectors":"CD"}],"#,
                r#""vehicleProperties":{"fromStop":{"uic":8507000},"toStop":{"uic":"8501609"},"length":26.8,"number2class":60,"trolleyStatus":"Deklassiert","#,
                r#""pictoProperties":{"bikePicto":true},"accessibilityProperties":{"numberWheelchairSpaces":2}}},{"position":1,"number":0}]}]}"#,
            ).as_bytes();
            let f = parse(body).unwrap();
            assert_eq!((f.stops[0].uic.as_str(), f.stops[0].goals[0].destination.as_str()), ("8507000", "Brig"));
            let v = &f.vehicles[0];
            assert_eq!((v.position, v.number, v.evn.as_str(), v.to_uic.as_str()), (2, Some(11), "508520", "8501609"));
            assert_eq!((v.stops[0].uic.as_str(), v.stops[0].sectors.as_str()), ("8507000", "CD"));
            assert!(v.bike && !v.wheelchair && v.wheelchair_spaces == 2 && v.seats_second == 60 && v.status == "Deklassiert" && (v.length_m - 26.8).abs() < 1e-4);
            assert!(f.vehicles[1].number.is_none() && parse(b"not json").is_none());

            let c = short_coaches("@A,F,F@B,[(1:11#NF,W2:12@C,2:13)#VH],F").unwrap();
            let got: Vec<_> = c.iter().map(|c| (c.kind.as_str(), c.number, c.sector.as_str(), c.offers.join(";"))).collect();
            assert_eq!(got, [("1", Some(11), "B", "NF".into()), ("W2", Some(12), "B", String::new()), ("2", Some(13), "C", "VH".into())]);
            let c = short_coaches("@A,X,X,[LK,-2:5#BHP;KW;NF,>12:6@B,2,%WR:7]").unwrap();
            assert_eq!((c.len(), c[0].kind.as_str(), c[0].number), (5, "LK", None));
            assert!(c[1].closed && c[1].offers == ["BHP", "KW", "NF"] && !c[2].closed);
            assert_eq!((c[3].kind.as_str(), c[3].number, c[3].sector.as_str()), ("2", None, "B"));
            assert!(short_coaches("[1:1,2:2]").unwrap().iter().all(|c| c.sector.is_empty()));
            for bad in ["@A,[1:1,2:2", "@A,[1:1,2:2?]", "@A,[1:12345]"] { assert!(short_coaches(bad).is_none(), "{bad}"); }

            let f = parse(STOP_BASED).unwrap();
            assert_eq!((f.stops.len(), f.vehicles.len()), (4, 6));
            let v = |i: usize| &f.vehicles[i];
            assert_eq!((v(0).short_kind.as_str(), v(0).position, v(0).number, v(0).from_uic.as_str(), v(0).to_uic.as_str()), ("LK", 1, None, "8507000", "8507483"));
            assert_eq!((v(1).short_kind.as_str(), v(1).position, v(1).number), ("1", 2, Some(11)));
            let at: Vec<_> = v(1).stops.iter().map(|s| (s.uic.as_str(), s.sectors.as_str())).collect();
            assert_eq!(at, [("8507000", "A"), ("8507100", "E")]);
            assert!(v(2).wheelchair && v(2).low_floor && !v(2).closed);
            let g: Vec<_> = f.stops[1].goals.iter().map(|g| (g.from_position, g.to_position, g.destination.as_str())).collect();
            assert_eq!(g, [(3, 4, "Interlaken Ost"), (1, 2, "Spiez")]);
            assert_eq!((v(4).position, v(4).number, v(4).from_uic.as_str(), v(4).to_uic.as_str()), (1, Some(13), "8507483", "8507492"));
            assert!(v(5).closed && v(5).stops[0].sectors == "A");
            assert!(parse(br#"{"formations":[{"formationVehicles":[{"position":1}]}]}"#).unwrap().vehicles[0].short_kind.is_empty());
            assert!(parse(br#"{"formationsAtScheduledStops":[{"scheduledStop":{"stopPoint":{"uic":1}}}]}"#).unwrap().vehicles.is_empty());
        }
    }
}
