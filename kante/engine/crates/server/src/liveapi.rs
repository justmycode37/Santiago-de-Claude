//! Live endpoints: vehicle positions, `Due`, `Match`, `Vehicles`, `StreamVehicles`, and `Run` helpers.

use crate::moment::now_unix;
use crate::state::App;
use crate::{pb, wire};
use kante_core::geo::{polyline, BBox, LatLon};
use kante_core::time::{self, Date};
use kante_core::*;
use std::sync::Arc;

pub const VEHICLE_WAY_PAD_M: f32 = 1500.0;
pub const STALE_S: i64 = 300;
const DEPARTURE_SCAN: usize = 600;
const PROFILE_MARGIN_S: i64 = 600;
const MAX_SNAPSHOTS: i64 = 60;
pub const MAX_STREAMS: usize = 200;

pub struct RunCall {
    pub stop: StopIdx,
    pub arr: Option<i64>,
    pub dep: Option<i64>,
    pub skipped: bool,
    pub planned: Option<StopIdx>,
    pub live: bool,
    pub pickup: bool,
    pub dropoff: bool,
    pub aimed_arr: Option<i64>,
    pub aimed_dep: Option<i64>,
}

#[derive(Clone, Copy, Default)]
pub struct LiveFacts {
    pub live: bool,
    pub observed_pos: i16,
    pub observed_kind: u8,
    pub updated_at: i64,
    pub sources: u8,
    pub inaccurate: bool,
    pub congestion: bool,
}

impl LiveFacts {
    pub fn of(tl: Option<&TripLive>) -> Self {
        match tl {
            Some(l) => Self { live: true, observed_pos: l.observed_pos, observed_kind: l.observed_kind, updated_at: l.updated_at, sources: l.sources, inaccurate: l.inaccurate, congestion: l.congestion },
            None => Self { observed_pos: -1, ..Default::default() },
        }
    }
    pub fn of_extra(e: &ExtraTrip) -> Self {
        Self { live: true, observed_pos: e.observed_pos, observed_kind: e.observed_kind, updated_at: e.updated_at, sources: SOURCE_SIRI_ET, inaccurate: e.inaccurate, congestion: e.congestion }
    }
}

pub struct Run {
    pub mode: Option<Mode>,
    pub pattern: Option<PatternIdx>,
    pub line: String,
    pub category: String,
    pub id: String,
    pub date: Date,
    pub calls: Vec<RunCall>,
    pub facts: LiveFacts,
    pub cancelled: bool,
    pub extra: bool,
}

impl Run {
    pub fn of_trip(app: &App, trip: TripIdx, date: Date, tl: Option<&TripLive>) -> Run {
        let tt = &app.tt;
        let pat = tt.trips[trip as usize].pattern;
        let (stops, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
        let n = stops.len();
        let calls = (0..n)
            .map(|p| {
                let changed = tl.map(|l| l.quay_at(p)).filter(|&q| q != NONE && q != stops[p]);
                RunCall {
                    stop: changed.unwrap_or(stops[p]),
                    arr: (p > 0).then(|| time::to_unix(date, tt.arr(trip, p) + tl.map_or(0, |l| l.arr_delay_at(p)))),
                    dep: (p + 1 < n).then(|| time::to_unix(date, tt.dep(trip, p) + tl.map_or(0, |l| l.dep_delay_at(p)))),
                    skipped: tl.is_some_and(|l| l.is_skipped(p)),
                    planned: changed.map(|_| stops[p]),
                    live: tl.is_some_and(|l| l.is_live_at(p)),
                    aimed_arr: (p > 0).then(|| time::to_unix(date, tt.arr(trip, p))),
                    aimed_dep: (p + 1 < n).then(|| time::to_unix(date, tt.dep(trip, p))),
                    pickup: p + 1 < n && flags.get(p).is_none_or(|f| f & FLAG_NO_PICKUP == 0),
                    dropoff: p > 0 && flags.get(p).is_none_or(|f| f & FLAG_NO_DROPOFF == 0),
                }
            })
            .collect();
        let line = tt.trip_line(trip);
        Run { mode: Some(line.mode), pattern: Some(pat), line: line.name.clone(), category: line.category.clone(), id: tt.trip_gtfs_id(trip).to_string(), date, calls, facts: LiveFacts::of(tl), cancelled: tl.is_some_and(|l| l.cancelled), extra: false }
    }

    pub fn of_extra(e: &ExtraTrip) -> Run {
        let n = e.calls.len();
        let calls = e
            .calls
            .iter()
            .enumerate()
            .map(|(i, c)| RunCall {
                stop: c.stop,
                arr: (i > 0).then(|| c.arr.or(c.dep)).flatten(),
                dep: (i + 1 < n).then(|| c.dep.or(c.arr)).flatten(),
                skipped: c.skipped,
                planned: None,
                live: true,
                pickup: i + 1 < n,
                dropoff: i > 0,
                aimed_arr: (i > 0).then(|| c.aimed_arr.or(c.aimed_dep)).flatten(),
                aimed_dep: (i + 1 < n).then(|| c.aimed_dep.or(c.aimed_arr)).flatten(),
            })
            .collect();
        Run { mode: e.mode, pattern: None, line: e.line.clone(), category: e.line.chars().take_while(|c| c.is_ascii_alphabetic()).collect(), id: e.id.clone(), date: e.date, calls, facts: LiveFacts::of_extra(e), cancelled: e.cancelled, extra: true }
    }

    fn served(&self) -> Vec<(usize, i64, i64)> {
        self.calls
            .iter()
            .enumerate()
            .filter(|(_, c)| !c.skipped)
            .filter_map(|(i, c)| {
                let a = c.arr.or(c.dep)?;
                Some((i, a, c.dep.unwrap_or(a).max(a)))
            })
            .collect()
    }
}

#[derive(Clone, Copy, Default)]
pub struct FeedAges {
    pub siri: Option<i64>,
    pub gtfs: Option<i64>,
}

pub fn feed_age(app: &App) -> FeedAges {
    let now = now_unix();
    let live = app.live.read();
    let age = |feed: pb::Feed| live.meta.feeds.iter().find(|f| f.name() == feed).and_then(|f| f.polled_at).map(|t| now - i64::from(t));
    FeedAges { siri: age(pb::Feed::SiriEt), gtfs: age(pb::Feed::GtfsRt) }
}

pub fn live_info(f: &LiveFacts, ages: FeedAges, now: i64) -> pb::LiveInfo {
    let fresh = |a: Option<i64>| a.is_some_and(|a| a <= STALE_S);
    let stale = f.live && !((f.sources & SOURCE_SIRI_ET != 0 && fresh(ages.siri)) || (f.sources & SOURCE_GTFS_RT != 0 && fresh(ages.gtfs)));
    let state = if !f.live {
        pb::LiveState::Timetable
    } else if stale {
        pb::LiveState::Stale
    } else if f.observed_pos >= 0 {
        pb::LiveState::Observed
    } else {
        pb::LiveState::Predicted
    };
    let source = if !f.live {
        pb::LiveSource::Unspecified
    } else if f.sources & SOURCE_SIRI_ET != 0 && f.sources & SOURCE_GTFS_RT != 0 {
        pb::LiveSource::SiriEtAndGtfsRt
    } else if f.sources & SOURCE_GTFS_RT != 0 {
        pb::LiveSource::GtfsRt
    } else {
        pb::LiveSource::SiriEt
    };
    let observed_kind = if f.observed_pos < 0 {
        pb::ObservedKind::Unspecified
    } else if f.observed_kind & OBSERVED_ARR != 0 && f.observed_kind & OBSERVED_DEP != 0 {
        pb::ObservedKind::ArrAndDep
    } else if f.observed_kind & OBSERVED_DEP != 0 {
        pb::ObservedKind::Dep
    } else {
        pb::ObservedKind::Arr
    };
    pb::LiveInfo {
        state: state as i32,
        source: source as i32,
        observed_seq: (f.observed_pos >= 0).then_some(f.observed_pos as u32),
        observed_kind: observed_kind as i32,
        updated_at: (f.live && f.updated_at > 0).then(|| wire::ts(f.updated_at)),
        age_s: (f.live && f.updated_at > 0).then(|| wire::secs((now - f.updated_at).max(0))),
        inaccurate: f.inaccurate,
        congestion: f.congestion,
    }
}

fn served_with_profiles_applied(app: &App, run: &Run) -> (Vec<(usize, i64, i64)>, bool) {
    let mut served = run.served();
    let f = &run.facts;
    if f.observed_pos < 0 {
        return (served, false);
    }
    let Some(k) = served.iter().position(|s| s.0 == f.observed_pos as usize) else { return (served, false) };
    if k + 1 >= served.len() {
        return (served, false);
    }
    let mut applied = false;
    let st = |i: usize| app.tt.stops[run.calls[i].stop as usize].station;
    let (a, b) = (st(served[k].0), st(served[k + 1].0));
    let call = &run.calls[served[k].0];
    let prof = app.profiles.read();
    let mut left_measured = f.observed_kind & OBSERVED_DEP != 0;
    if !left_measured && f.observed_kind & OBSERVED_ARR != 0 && !matches!(run.mode, Some(Mode::Rail | Mode::RackRail)) {
        if let Some(d) = prof.dwell(a, b, run.date, call.aimed_arr) {
            served[k].2 = (served[k].1 + d).max(served[k].2);
            left_measured = true;
            applied = true;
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
        let before = served[m - 1].2;
        served[m].1 = served[m].1.max(before);
        served[m].2 = served[m].2.max(served[m].1);
    }
    (served, applied)
}

pub fn hop_way(app: &App, run: &Run, i: usize, j: usize) -> Option<(Vec<LatLon>, bool)> {
    let sh = app.shapes.as_ref()?;
    if i >= j || j >= run.calls.len() {
        return None;
    }
    let changed = run.calls[i..=j].iter().any(|c| c.planned.is_some());
    let own = || run.pattern.and_then(|p| sh.piece(p, i, j)).map(|w| (w.pts, w.straight));
    if !changed {
        if let Some(w) = own() {
            return Some(w);
        }
    }
    let mut pts: Vec<LatLon> = Vec::new();
    for k in i..j {
        let Some(w) = sh.borrow(&app.tt, run.mode, &run.line, run.calls[k].stop, run.calls[k + 1].stop).and_then(|(p, pos)| sh.piece(p, pos, pos + 1)) else {
            return own();
        };
        let skip = usize::from(pts.last() == w.pts.first());
        pts.extend_from_slice(&w.pts[skip..]);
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
        if flat {
            straight.push((k - from) as u32);
        }
        if pts.is_empty() {
            at.push(0);
        }
        let skip = usize::from(!pts.is_empty() && pts.last() == w.first());
        pts.extend_from_slice(&w[skip..]);
        at.push(pts.len() as u32 - 1);
    }
    any.then(|| (wire::path_ll(&pts), at, straight))
}

pub fn anchor(app: &App, run: &Run, i: usize) -> Option<LatLon> {
    let sh = app.shapes.as_ref()?;
    let c = run.calls.get(i)?;
    if c.planned.is_none() {
        if let Some(a) = run.pattern.and_then(|p| sh.anchor(p, i)) {
            return Some(a);
        }
    }
    let borrow = |a: StopIdx, b: StopIdx| sh.borrow(&app.tt, run.mode, &run.line, a, b);
    let next = (i + 1 < run.calls.len()).then(|| borrow(c.stop, run.calls[i + 1].stop)).flatten();
    let prev = (i > 0).then(|| borrow(run.calls[i - 1].stop, c.stop)).flatten().map(|(p, pos)| (p, pos + 1));
    next.or(prev).and_then(|(p, pos)| sh.anchor(p, pos))
}

pub fn along(pts: &[LatLon], f: f32) -> (LatLon, Option<f32>) {
    let cum = polyline::cum_m(pts);
    let total = cum.last().copied().unwrap_or(0.0);
    if pts.len() < 2 || total <= 0.0 {
        return (pts.first().copied().unwrap_or(LatLon::NONE), None);
    }
    let (k, t) = polyline::locate(&cum, total * f.clamp(0.0, 1.0));
    (pts[k].lerp(&pts[k + 1], t), Some(pts[k].bearing_deg(&pts[k + 1]).round()))
}

pub fn position(app: &App, run: &Run, now: i64) -> Option<pb::Position> {
    let (mut p, way) = position_on(app, run, now, &served_at(app, run, now))?;
    if let Some(w) = way {
        let encoded = kante_shapes::encode(w);
        match &mut p.way {
            Some(hw) => hw.path = Some(encoded),
            None => p.way = Some(pb::HopWay { path: Some(encoded), ..Default::default() }),
        }
    }
    Some(p)
}

pub fn clip_way(pts: &[LatLon], bbox: &BBox, pad: f32) -> (Vec<LatLon>, Option<[f32; 2]>) {
    let n = pts.len();
    if n < 3 {
        return (pts.to_vec(), None);
    }
    let mut grown = *bbox;
    grown.extend(&BBox::around(bbox.min, pad).min);
    grown.extend(&BBox::around(bbox.max, pad).max);
    let inside: Vec<bool> = pts.iter().map(|q| grown.contains(q)).collect();
    let hit = |k: usize| {
        inside[k]
            || inside[k + 1]
            || {
                let mut s = BBox::empty();
                s.extend(&pts[k]);
                s.extend(&pts[k + 1]);
                s.intersects(&grown)
            }
    };
    let (Some(first), Some(last)) = ((0..n - 1).find(|&k| hit(k)), (0..n - 1).rev().find(|&k| hit(k))) else {
        return (pts.to_vec(), None);
    };
    let (a, b) = (first, last + 1);
    if a == 0 && b == n - 1 {
        return (pts.to_vec(), None);
    }
    let cum = polyline::cum_m(pts);
    let total = cum[n - 1].max(0.01);
    (pts[a..=b].to_vec(), Some([cum[a] / total, cum[b] / total]))
}

fn hop_len(app: &App, run: &Run, i: usize, j: usize) -> f32 {
    if let (Some(sh), Some(p)) = (app.shapes.as_ref(), run.pattern) {
        if !run.calls[i..=j].iter().any(|c| c.planned.is_some()) {
            if let Some(m) = sh.piece_len(p, i, j) {
                return m;
            }
        }
    }
    match hop_way(app, run, i, j) {
        Some((pts, false)) => polyline::length_m(&pts),
        _ => app.tt.stops[run.calls[i].stop as usize].pos.dist_m(&app.tt.stops[run.calls[j].stop as usize].pos) * 1.2,
    }
}

fn served_at(app: &App, run: &Run, now: i64) -> Vec<(usize, i64, i64)> {
    let mut served = served_with_profiles_applied(app, run).0;
    if let Some(m) = crate::motion::of(run.mode, &run.category) {
        let f = &run.facts;
        let measured = |i: usize, kind: u8| f.observed_pos >= 0 && ((f.observed_pos as usize) > i || (f.observed_pos as usize == i && f.observed_kind & kind != 0));
        let idx: Vec<usize> = served.iter().map(|s| s.0).collect();
        let whole = run.pattern.is_some() && app.shapes.is_some() && run.calls.iter().all(|c| c.planned.is_none());
        let (from, until) = if whole { (i64::MIN, i64::MAX) } else { (now - 900, now + 900) };
        crate::motion::fit(&mut served, &m, from, until, |k| Some(hop_len(app, run, idx[k], idx[k + 1])), |k| measured(idx[k], OBSERVED_DEP), |k| measured(idx[k], OBSERVED_ARR));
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
    let (first, last) = (*served.first()?, *served.last()?);
    let f = &run.facts;
    let measured = |i: usize, kind: u8| f.observed_pos >= 0 && ((f.observed_pos as usize) > i || (f.observed_pos as usize == i && f.observed_kind & kind != 0));
    let at = |k: usize, state: pb::PositionState, basis: pb::Basis| {
        let (i, a, d) = served[k];
        pb::Position {
            state: state as i32,
            seq: i as u32,
            from: Some(pos(i)),
            to: Some(pos(i)),
            frac: 0.0,
            basis: basis as i32,
            t: wire::ts(now),
            next_seq: None,
            dep: Some(wire::ts(d)),
            arr: Some(wire::ts(a)),
            way: None,
            point: anchor(app, run, i).map(wire::ll_of),
            heading: None,
        }
    };
    let basis_at = |i: usize| if !f.live { pb::Basis::Timetable } else if measured(i, OBSERVED_ARR) { pb::Basis::ObservedStop } else { pb::Basis::Forecast };
    let n = served.len();
    if now < first.2 {
        let state = if now < first.1 { pb::PositionState::BeforeStart } else { pb::PositionState::At };
        return Some((at(0, state, basis_at(first.0)), None));
    }
    if now >= last.1 {
        return Some((at(n - 1, pb::PositionState::Ended, basis_at(last.0)), None));
    }
    for (k, w) in served.windows(2).enumerate() {
        let ((i, a_i, d_i), (j, a_j, _)) = (w[0], w[1]);
        if now >= a_i && now < d_i {
            return Some((at(k, pb::PositionState::At, basis_at(i)), None));
        }
        if now >= d_i && now < a_j {
            let span = (a_j - d_i).max(1);
            let frac = ((now - d_i) as f32 / span as f32).clamp(0.0, 1.0);
            let basis = if !f.live { pb::Basis::Timetable } else if measured(i, OBSERVED_DEP) { pb::Basis::ObservedStop } else { pb::Basis::Forecast };
            let way = hop_way(app, run, i, j);
            let len = match &way {
                Some((pts, false)) => polyline::length_m(pts),
                _ => hop_len(app, run, i, j),
            };
            let (motion, share) = hop_motion(run, len, span as f32, (now - d_i) as f32);
            let (point, heading) = match &way {
                Some((pts, _)) => {
                    let (p, h) = along(pts, share);
                    (Some(wire::ll_of(p)), h)
                }
                None => (None, None),
            };
            let hop_straight = way.as_ref().is_some_and(|w| w.1);
            return Some((
                pb::Position {
                    state: pb::PositionState::Between as i32,
                    seq: i as u32,
                    from: Some(pos(i)),
                    to: Some(pos(j)),
                    frac,
                    basis: basis as i32,
                    t: wire::ts(now),
                    next_seq: Some(j as u32),
                    dep: Some(wire::ts(d_i)),
                    arr: Some(wire::ts(a_j)),
                    way: wire::hop_way(None, hop_straight, None, motion, motion.map(|_| len.round())),
                    point,
                    heading,
                },
                way.map(|w| w.0),
            ));
        }
    }
    Some((at(n - 1, pb::PositionState::At, basis_at(last.0)), None))
}

pub fn extra_badge(e: &ExtraTrip) -> pb::Line {
    let category: String = e.line.chars().take_while(|c| c.is_ascii_alphabetic()).collect();
    pb::Line { name: e.line.clone(), category, mode: wire::mode(e.mode.map_or("other", |m| m.as_str())) as i32, operator: String::new() }
}

fn vias(app: &App, stops: impl Iterator<Item = StopIdx>, own: StationIdx, n: usize) -> Vec<String> {
    let tt = &app.tt;
    let mut out: Vec<String> = Vec::new();
    for s in stops {
        let st = tt.stops[s as usize].station;
        let name = &tt.stations[st as usize].name;
        if st != own && out.last() != Some(name) {
            out.push(name.clone());
        }
        if out.len() >= n {
            break;
        }
    }
    out
}

// ------------------------------------------------------------------ Due

pub struct DueQuery {
    pub stops: Vec<StopIdx>,
    pub t: i64,
    pub before: i64,
    pub after: i64,
    pub limit: usize,
    pub to: Option<StationIdx>,
}

fn feeds_fresh(app: &App) -> bool {
    let now = now_unix();
    let live = app.live.read();
    all_fresh(live.meta.feeds.iter().map(|f| (f.polled_at.map(i64::from), f.updated_at.map(i64::from))), now)
}

fn all_fresh(feeds: impl Iterator<Item = (Option<i64>, Option<i64>)>, now: i64) -> bool {
    let mut any = false;
    for (polled, updated) in feeds {
        any = true;
        if !polled.is_some_and(|t| now - t <= STALE_S) || !updated.is_some_and(|t| now - t <= STALE_S) {
            return false;
        }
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
    let &(_, a, d) = profiled.iter().find(|s| s.0 == i)?;
    let &(_, pa, pd) = plain.iter().find(|s| s.0 == i)?;
    ((a, d) != (pa, pd)).then_some((Some(a), dep.map(|_| d)))
}

pub fn due(app: &App, q: &DueQuery) -> pb::DueResponse {
    due_in(app, app.live_view().as_deref(), q)
}

pub fn due_in(app: &App, live: Option<&dyn LiveView>, q: &DueQuery) -> pb::DueResponse {
    let tt = &app.tt;
    let ages = feed_age(app);
    let (date, secs) = time::from_unix(q.t - q.before);
    let mut out: Vec<pb::Due> = Vec::new();
    let mut seen: std::collections::HashSet<(String, Date, usize)> = Default::default();
    let in_set = |s: StopIdx| q.stops.contains(&s);
    let trip_item = |run: &Run, trip: TripIdx, pos: usize, delay: Option<i32>| {
        let t = &tt.trips[trip as usize];
        let number = tt.str(t.short_name);
        due_item(app, run, pos, app.line_badge(trip), tt.str(t.headsign).to_string(), (!number.is_empty()).then(|| number.to_string()), ages, q.t, delay, q.to)
    };
    let mut all: Vec<StopIdx> = q.stops.iter().flat_map(|&s| tt.stations[tt.stops[s as usize].station as usize].stops.iter().copied()).collect();
    all.sort_unstable();
    all.dedup();
    let events = app.router.departures(&all, date, secs, DEPARTURE_SCAN, live);
    let mut capped = events.len() >= DEPARTURE_SCAN;
    for e in events {
        if time::to_unix(date, e.live_dep) > q.t + q.after + PROFILE_MARGIN_S {
            capped = false;
            break;
        }
        let tl = live.and_then(|l| l.trip(e.date, e.trip));
        let run = Run::of_trip(app, e.trip, e.date, tl);
        let pos = e.pos as usize;
        if !in_set(run.calls[pos].stop) || !seen.insert((run.id.clone(), e.date, pos)) {
            continue;
        }
        out.push(trip_item(&run, e.trip, pos, Some(e.live_dep - e.dep)));
    }
    let mut area = BBox::empty();
    let mut sparse = false;
    for &s in &q.stops {
        area.extend(&tt.stops[s as usize].pos);
    }
    if !q.stops.is_empty() {
        let c = area.min.lerp(&area.max, 0.5);
        let mut under_way = Vec::new();
        let moments = snapshot_moments(q.t - q.before, q.t + q.after);
        sparse = moments.windows(2).any(|w| w[1] - w[0] > 120);
        for moment in moments {
            let (d, s) = time::from_unix(moment);
            under_way.extend(app.router.vehicles(&BBox::around(c, 4000.0), d, s, live));
        }
        under_way.sort_unstable_by_key(|v| (v.trip, v.date, v.pos));
        under_way.dedup_by_key(|v| (v.trip, v.date));
        for v in under_way {
            let tl = live.and_then(|l| l.trip(v.date, v.trip));
            let run = Run::of_trip(app, v.trip, v.date, tl);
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
                    let run = Run::of_extra(x);
                    let delay = c.dep.zip(c.aimed_dep).or(c.arr.zip(c.aimed_arr)).map(|(t, a)| (t - a) as i32);
                    out.push(due_item(app, &run, i, extra_badge(x), x.headsign.clone(), None, ages, q.t, delay, q.to));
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
fn due_item(app: &App, run: &Run, i: usize, line: pb::Line, headsign: String, number: Option<String>, ages: FeedAges, now: i64, delay: Option<i32>, to: Option<StationIdx>) -> pb::Due {
    let tt = &app.tt;
    let c = &run.calls[i];
    let here = &tt.stops[c.stop as usize];
    let (mut arr, mut dep) = (c.arr.or(c.dep), c.dep);
    let forecast = (arr, dep);
    let mut profiled = false;
    if run.facts.observed_pos >= 0 && !c.skipped {
        let (with, applied) = served_with_profiles_applied(app, run);
        if let Some((a, d)) = profiled_times(&with, &run.served(), i, dep).filter(|_| applied) {
            (arr, dep, profiled) = (a, d, true);
        }
    }
    let station = |k: usize| tt.stops[run.calls[k].stop as usize].station;
    let serves_to = to.map(|to| calls_after((i + 1..run.calls.len()).map(|k| (station(k), run.calls[k].skipped, run.calls[k].dropoff)), to));
    let at = |k: usize| wire::ll_of(tt.stops[run.calls[k].stop as usize].pos);
    let served = |k: &usize| !run.calls[*k].skipped;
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
        trip_id: run.id.clone(),
        service_date: time::fmt_date(run.date),
        seq: i as u32,
        line: Some(line),
        headsign,
        number,
        vias: vias(app, run.calls[i + 1..].iter().filter(|c| !c.skipped).map(|c| c.stop), here.station, 3),
        quay_id: here.gtfs_id.clone(),
        quay_label: here.label.clone(),
        planned_label: c.planned.map(|p| tt.stops[p as usize].label.clone()),
        arr: arr.map(wire::ts),
        dep: dep.map(wire::ts),
        delay_s: delay.filter(|_| run.calls[i].live),
        cancelled: run.cancelled || c.skipped,
        approach_bearing: (i > 0).then(|| bearing(i - 1, i)).flatten(),
        depart_bearing: (i + 1 < run.calls.len()).then(|| bearing(i, i + 1)).flatten(),
        state: state as i32,
        eta_s: wire::secs(arr.map_or(0, |a| a - now)),
        live_info: Some(live_info(&run.facts, ages, now)),
        extra: run.extra,
        profiled,
        forecast_arr: profiled.then_some(forecast.0).flatten().map(wire::ts),
        forecast_dep: profiled.then_some(forecast.1).flatten().map(wire::ts),
        aimed_arr: c.aimed_arr.or(c.aimed_dep).map(wire::ts),
        aimed_dep: c.aimed_dep.map(wire::ts),
        pickup: c.pickup && !c.skipped,
        serves_to,
        prev_stop: (0..i).rev().find(served).map(at),
        next_stop: (i + 1..run.calls.len()).find(served).map(at),
    }
}

// ------------------------------------------------------------------ Match

pub struct MatchQuery<'a> {
    pub from: StationIdx,
    pub dep: i64,
    pub to: Option<StationIdx>,
    pub arr: Option<i64>,
    pub line: &'a str,
    pub number: &'a str,
}

fn norm(s: &str) -> String {
    s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect()
}

pub fn match_trip(app: &App, q: &MatchQuery) -> pb::MatchResponse {
    const TOL: i64 = 60;
    let tt = &app.tt;
    let stops = &tt.stations[q.from as usize].stops;
    let (date, secs) = time::from_unix(q.dep - TOL);
    let (line, number) = (norm(q.line), norm(q.number));
    let digits: String = line.chars().filter(|c| c.is_ascii_digit()).collect::<String>().trim_start_matches('0').to_string();
    let mut found: Vec<Found> = Vec::new();
    for e in app.router.departures(stops, date, secs, 200, None) {
        let dep = time::to_unix(date, e.dep);
        if dep > q.dep + TOL {
            break;
        }
        if (dep - q.dep).abs() > TOL || found.iter().any(|f| f.trip == e.trip && f.date == e.date) {
            continue;
        }
        let (to_pos, then) = match q.to {
            Some(to) => match reach(app, e.trip, e.date, e.pos as usize + 1, to, q.arr, TOL) {
                Some(r) => r,
                None => continue,
            },
            None => (None, Vec::new()),
        };
        let l = tt.trip_line(e.trip);
        let line_fits = line.is_empty() || norm(&l.name) == line || norm(&format!("{}{}", l.category, l.name)) == line || norm(&l.category) == line;
        let short = norm(tt.str(tt.trips[e.trip as usize].short_name));
        let number_fits = (!number.is_empty() && short.trim_start_matches('0') == number.trim_start_matches('0')) || (!digits.is_empty() && short.trim_start_matches('0') == digits);
        found.push(Found { trip: e.trip, date: e.date, from: e.pos, to: to_pos, line_fits, number_fits, then });
    }
    let mut pool: Vec<&Found> = found.iter().collect();
    for keep in [|f: &&Found| f.number_fits, |f: &&Found| f.line_fits] {
        let narrowed: Vec<&Found> = pool.iter().copied().filter(keep).collect();
        if !narrowed.is_empty() {
            pool = narrowed;
        }
    }
    if !line.is_empty() && !pool.iter().any(|f| f.line_fits || f.number_fits) {
        pool.clear();
    }
    match pool.as_slice() {
        [f] => pb::MatchResponse {
            r#match: Some(pb::MatchRef {
                trip_id: tt.trip_gtfs_id(f.trip).to_string(),
                service_date: time::fmt_date(f.date),
                from_seq: f.from.into(),
                to_seq: f.to.map(u32::from),
                then: f.then.clone(),
            }),
            candidates: 1,
            reason: pb::MatchReason::Unique as i32,
        },
        [] => pb::MatchResponse { r#match: None, candidates: 0, reason: pb::MatchReason::None as i32 },
        many => pb::MatchResponse { r#match: None, candidates: many.len() as u32, reason: pb::MatchReason::Ambiguous as i32 },
    }
}

struct Found {
    trip: TripIdx,
    date: Date,
    from: u16,
    to: Option<u16>,
    line_fits: bool,
    number_fits: bool,
    then: Vec<pb::MatchNext>,
}

fn reach(app: &App, trip: TripIdx, date: Date, start: usize, to: StationIdx, arr: Option<i64>, tol: i64) -> Option<(Option<u16>, Vec<pb::MatchNext>)> {
    let tt = &app.tt;
    let find = |t: TripIdx, d: Date, from: usize| {
        let pat = tt.pattern_stops(tt.trips[t as usize].pattern);
        (from..pat.len()).find(|&p| tt.stops[pat[p] as usize].station == to && arr.is_none_or(|a| (time::to_unix(d, tt.arr(t, p)) - a).abs() <= tol))
    };
    if let Some(p) = find(trip, date, start) {
        return Some((Some(p as u16), Vec::new()));
    }
    let mut chain = Vec::new();
    let (mut cur, mut d) = (trip, date);
    for _ in 0..3 {
        let pat = tt.pattern_stops(tt.trips[cur as usize].pattern);
        let last = pat.len() - 1;
        let end = time::to_unix(d, tt.arr(cur, last));
        let day_of = |t: TripIdx| [d, d + 1, d - 1].into_iter().find(|&dd| tt.trip_active(t, dd) && (end - 120..=end + 3 * 3600).contains(&time::to_unix(dd, tt.dep(t, 0))));
        let linked: Vec<(TripIdx, Date)> = tt
            .continuations_from(cur)
            .iter()
            .filter(|c| c.service == NONE || tt.service_active(c.service, d))
            .filter_map(|c| day_of(c.to).map(|dd| (c.to, dd)))
            .collect();
        let pick = |cands: &[(TripIdx, Date)]| -> Option<(TripIdx, Date, Option<usize>)> {
            let hits: Vec<_> = cands.iter().filter_map(|&(t, dd)| find(t, dd, 1).map(|p| (t, dd, Some(p)))).collect();
            (hits.len() == 1).then(|| hits[0])
        };
        let step = pick(&linked).or_else(|| {
            let me = &tt.trips[cur as usize];
            if arr.is_none() || !matches!(tt.trip_line(cur).mode, Mode::Rail | Mode::RackRail) {
                return None;
            }
            let parts = divided_parts(tt.str(me.headsign));
            if parts.len() < 2 {
                return None;
            }
            let here = &tt.stops[pat[last] as usize];
            let track = |s: &kante_core::Stop| s.label.trim_end_matches(|c: char| c.is_ascii_alphabetic() || c == '-').to_string();
            let mine = track(here);
            if mine.is_empty() {
                return None;
            }
            let (qd, qs) = time::from_unix(end);
            let onward: Vec<(TripIdx, Date)> = app
                .router
                .departures(&tt.stations[here.station as usize].stops, qd, qs, 400, None)
                .into_iter()
                .filter(|e| e.pos == 0 && e.trip != cur && (0..=600).contains(&(time::to_unix(qd, e.dep) - end)))
                .filter(|e| track(&tt.stops[e.stop as usize]) == mine && is_part(&parts, tt.str(tt.trips[e.trip as usize].headsign)))
                .map(|e| (e.trip, e.date))
                .collect();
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

pub fn divided_parts(headsign: &str) -> Vec<String> {
    headsign.split('|').map(norm).filter(|p| !p.is_empty()).collect()
}

pub fn is_part(parts: &[String], headsign: &str) -> bool {
    let h = norm(headsign);
    !h.is_empty() && parts.contains(&h)
}

pub async fn run_heavy<T: Send + 'static>(heavy: &Arc<tokio::sync::Semaphore>, work: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    let permit = heavy.clone().acquire_owned().await.ok()?;
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        work()
    })
    .await
    .ok()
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
    let tt = &app.tt;
    let served = served_at(app, run, t);
    let (p, way) = position_on(app, run, t, &served)?;
    if matches!(p.state(), pb::PositionState::BeforeStart | pb::PositionState::Ended) || (near && !point_near(p.point, bbox)) {
        return None;
    }
    let clip_encode = |w: &[LatLon]| {
        let (part, span) = clip_way(w, bbox, VEHICLE_WAY_PAD_M);
        (Some(kante_shapes::encode(part)), span)
    };
    let (hop_path, hop_span) = way.as_deref().map_or((None, None), clip_encode);
    let mut hw = p.way;
    if hop_path.is_some() || hop_span.is_some() {
        let w = hw.get_or_insert_with(Default::default);
        w.path = hop_path;
        w.span = hop_span.map(|[start, end]| pb::Span { start, end });
    }
    let next = p.next_seq.unwrap_or(p.seq) as usize;
    let behind = served.iter().position(|s| s.0 == p.seq as usize).filter(|&k| k > 0).and_then(|k| {
        let (w, _) = hop_way(app, run, served[k - 1].0, served[k].0)?;
        let (path, span) = clip_encode(&w);
        Some(pb::HopWay { path, straight: false, span: span.map(|[start, end]| pb::Span { start, end }), motion: None })
    });
    let onward = served.iter().position(|s| s.0 == next).and_then(|k| {
        let (&(_, _, dep), &(nj, arr, _)) = (served.get(k)?, served.get(k + 1)?);
        let way = hop_way(app, run, next, nj);
        let (path, span) = way.as_ref().map_or((None, None), |(w, _)| clip_encode(w));
        let len = match &way {
            Some((w, false)) => polyline::length_m(w),
            _ => hop_len(app, run, next, nj),
        };
        let (motion, _) = hop_motion(run, len, (arr - dep) as f32, 0.0);
        Some(pb::Onward {
            next_seq: nj as u32,
            to: Some(wire::ll_of(tt.stops[run.calls[nj].stop as usize].pos)),
            dep: wire::ts(dep),
            arr: wire::ts(arr),
            way: wire::hop_way(path, way.is_some_and(|w| w.1), span, motion, motion.map(|_| len.round())),
        })
    });
    Some(pb::Vehicle {
        trip_id: run.id.clone(),
        service_date: time::fmt_date(run.date),
        line: Some(line),
        headsign,
        from: p.from,
        to: p.to,
        dep: p.dep.unwrap_or_else(|| wire::ts(t)),
        arr: p.arr.unwrap_or_else(|| wire::ts(t)),
        next_stop: tt.stations[tt.stops[run.calls[next].stop as usize].station as usize].name.clone(),
        next_seq: next as u32,
        live: live as i32,
        frac: p.frac,
        basis: p.basis,
        live_info: Some(live_info(&run.facts, ages, t)),
        extra: run.extra,
        way: hw,
        point: p.point,
        heading: p.heading,
        onward,
        behind,
    })
}

fn point_near(point: Option<pb::Coord>, bbox: &BBox) -> bool {
    let Some(p) = point else { return true };
    let mut grown = *bbox;
    grown.extend(&BBox::around(bbox.min, VEHICLE_WAY_PAD_M).min);
    grown.extend(&BBox::around(bbox.max, VEHICLE_WAY_PAD_M).max);
    grown.contains(&p.lat_lon())
}

pub fn vehicles(app: &App, bbox: &BBox, t: i64) -> pb::VehiclesResponse {
    vehicles_in(app, app.live_view().as_deref(), bbox, t)
}

pub fn vehicles_in(app: &App, live: Option<&dyn LiveView>, bbox: &BBox, t: i64) -> pb::VehiclesResponse {
    const MAX: usize = 1500;
    let (date, secs) = time::from_unix(t);
    let (tt, ages) = (&app.tt, feed_age(app));
    let mut out = Vec::new();
    for v in app.router.vehicles(bbox, date, secs, live) {
        if out.len() >= MAX {
            break;
        }
        let tl = live.and_then(|l| l.trip(v.date, v.trip));
        if tl.is_some_and(|l| l.cancelled) {
            continue;
        }
        let run = Run::of_trip(app, v.trip, v.date, tl);
        let tr = &tt.trips[v.trip as usize];
        out.extend(vehicle_of(app, &run, app.line_badge(v.trip), tt.str(tr.headsign).to_string(), App::live_state_pb(tl), ages, t, bbox, true));
    }
    if let Some(l) = live {
        for x in l.extras() {
            if x.cancelled || out.len() >= MAX {
                continue;
            }
            let run = Run::of_extra(x);
            let st = if run.facts.observed_pos >= 0 { pb::LiveState::Observed } else { pb::LiveState::Predicted };
            let Some(v) = vehicle_of(app, &run, extra_badge(x), x.headsign.clone(), st, ages, t, bbox, false) else { continue };
            let in_box = |c: Option<pb::Coord>| c.is_some_and(|p| bbox.contains(&p.lat_lon()));
            if in_box(v.from) || in_box(v.to) || in_box(v.point) {
                out.push(v);
            }
        }
    }
    pb::VehiclesResponse { t: wire::ts(t), vehicles: out }
}

pub fn extra_departures(app: &App, live: &dyn LiveView, stops: &[StopIdx], from: i64, until: i64) -> Vec<pb::Departure> {
    let tt = &app.tt;
    let mut out = Vec::new();
    for x in live.extras() {
        let n = x.calls.len();
        for (i, c) in x.calls.iter().enumerate() {
            let Some(dep) = c.dep.filter(|_| i + 1 < n) else { continue };
            if !stops.contains(&c.stop) || dep < from || dep > until {
                continue;
            }
            let next = x.calls.get(i + 1);
            let here = &tt.stops[c.stop as usize];
            out.push(pb::Departure {
                line: Some(extra_badge(x)),
                headsign: x.headsign.clone(),
                number: None,
                trip_id: x.id.clone(),
                service_date: time::fmt_date(x.date),
                seq: i as u32,
                dep: wire::ts(dep),
                aimed_dep: c.aimed_dep.map(wire::ts),
                live: true,
                cancelled: x.cancelled || c.skipped,
                quay_id: here.gtfs_id.clone(),
                planned_label: None,
                towards: next.map(|n| tt.stations[n.station as usize].name.clone()),
                bearing: next.map(|n| here.pos.bearing_deg(&tt.stops[n.stop as usize].pos).round()),
                headway_s: None,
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
    fn drop(&mut self) {
        self.0.streams.fetch_sub(1, std::sync::atomic::Ordering::SeqCst);
    }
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
    fn board_completeness_snapshots_calls_profiles_and_dividing() {
        let ok = (Some(1000), Some(995));
        assert!(all_fresh([ok, (Some(990), Some(980))].into_iter(), 1000 + STALE_S - 25));
        assert!(!all_fresh([ok, (Some(500), Some(500))].into_iter(), 1000));
        assert!(!all_fresh([ok, (None, None)].into_iter(), 1000));
        assert!(!all_fresh([ok, (Some(1000), Some(100))].into_iter(), 1000));
        assert!(!all_fresh(std::iter::empty(), 1000));

        assert_eq!(snapshot_moments(1000, 1300), vec![1000, 1120, 1240, 1300]);
        assert_eq!(snapshot_moments(1000, 1000), vec![1000]);
        assert!(snapshot_moments(0, 1200).windows(2).all(|w| w[1] - w[0] <= 120));
        let wide = snapshot_moments(0, 10_800);
        assert!(wide.len() as i64 <= MAX_SNAPSHOTS + 1 && (wide[0], *wide.last().unwrap()) == (0, 10_800) && wide.windows(2).all(|w| w[1] - w[0] <= 180));
        let two_h = snapshot_moments(0, 7200);
        assert!(two_h.len() == 61 && two_h.windows(2).all(|w| w[1] - w[0] <= 120));
        assert!(snapshot_moments(0, 7201).windows(2).any(|w| w[1] - w[0] > 120));

        let calls = [(3, false, true), (7, true, true), (9, false, true), (11, false, false)];
        assert!(calls_after(calls.into_iter(), 9) && !calls_after(calls.into_iter(), 7) && !calls_after(calls.into_iter(), 4) && !calls_after(calls.into_iter(), 11));
        assert!(calls_after([(11, false, false), (11, false, true)].into_iter(), 11));

        let (profiled, plain) = ([(2, 100, 120), (3, 190, 200), (4, 260, 260)], [(2, 100, 120), (3, 210, 220), (4, 300, 300)]);
        assert_eq!(profiled_times(&profiled, &plain, 3, Some(220)), Some((Some(190), Some(200))));
        assert_eq!(profiled_times(&profiled, &profiled, 3, Some(200)), None);
        assert_eq!(profiled_times(&profiled, &plain, 4, None), Some((Some(260), None)));
        assert_eq!(profiled_times(&profiled, &plain, 5, None), None);
        assert_eq!(profiled_times(&profiled, &profiled, 2, Some(110)), None);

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
            })
            .await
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
