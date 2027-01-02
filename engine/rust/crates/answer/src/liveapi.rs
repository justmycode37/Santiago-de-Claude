//! Live endpoints: vehicle positions, `Due`, `Match`, `Vehicles`, and `Run` helpers.

use crate::moment::now_unix;
use crate::state::App;
use crate::{pb, wire};
use kante_core::geo::{polyline, BBox, LatLon};
use kante_core::{
    time::{self, Date},
    *,
};

pub const VEHICLE_WAY_PAD_M: f32 = 1500.0;
pub const STALE_S: i64 = 300;
const DEPARTURE_SCAN: usize = 600;
const PROFILE_MARGIN_S: i64 = 600;
const MAX_SNAPSHOTS: i64 = 60;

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
            Some(l) => Self {
                live: true,
                observed_pos: l.observed_pos,
                observed_kind: l.observed_kind,
                updated_at: l.updated_at,
                sources: l.sources,
                inaccurate: l.inaccurate,
                congestion: l.congestion,
            },
            None => Self { observed_pos: -1, ..Default::default() },
        }
    }
    pub fn of_extra(e: &ExtraTrip) -> Self {
        Self {
            live: true,
            observed_pos: e.observed_pos,
            observed_kind: e.observed_kind,
            updated_at: e.updated_at,
            sources: SOURCE_SIRI_ET,
            inaccurate: e.inaccurate,
            congestion: e.congestion,
        }
    }
    fn measured(&self, i: usize, kind: u8) -> bool {
        self.observed_pos >= 0
            && ((self.observed_pos as usize) > i || (self.observed_pos as usize == i && self.observed_kind & kind != 0))
    }
}

pub struct Run {
    pub trip: Option<TripIdx>,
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
        let (tt, pat) = (&app.tt, app.tt.trips[trip as usize].pattern);
        let (stops, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
        let n = stops.len();
        let calls = (0..n)
            .map(|p| {
                let changed = tl.map(|l| l.quay_at(p)).filter(|&q| q != NONE && q != stops[p]);
                RunCall {
                    stop: changed.unwrap_or(stops[p]),
                    arr: (p > 0).then(|| time::to_unix(date, tt.arr(trip, p) + tl.map_or(0, |l| l.arr_delay_at(p)))),
                    dep: (p + 1 < n)
                        .then(|| time::to_unix(date, tt.dep(trip, p) + tl.map_or(0, |l| l.dep_delay_at(p)))),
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
        Run {
            trip: Some(trip),
            mode: Some(line.mode),
            pattern: Some(pat),
            line: line.name.clone(),
            category: line.category.clone(),
            id: tt.trip_gtfs_id(trip).to_string(),
            date,
            calls,
            facts: LiveFacts::of(tl),
            cancelled: tl.is_some_and(|l| l.cancelled),
            extra: false,
        }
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
        Run {
            trip: None,
            mode: e.mode,
            pattern: None,
            line: e.line.clone(),
            category: e.line.chars().take_while(|c| c.is_ascii_alphabetic()).collect(),
            id: e.id.clone(),
            date: e.date,
            calls,
            facts: LiveFacts::of_extra(e),
            cancelled: e.cancelled,
            extra: true,
        }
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
    let (now, live) = (now_unix(), app.live.read());
    FeedAges { siri: live.siri_at.map(|t| now - t), gtfs: live.gtfs_at.map(|t| now - t) }
}

pub fn live_info(f: &LiveFacts, ages: FeedAges, now: i64) -> pb::LiveInfo {
    let fresh = |a: Option<i64>| a.is_some_and(|a| a <= STALE_S);
    let (has_siri, has_gtfs) = (f.sources & SOURCE_SIRI_ET != 0, f.sources & SOURCE_GTFS_RT != 0);
    let stale = f.live && !((has_siri && fresh(ages.siri)) || (has_gtfs && fresh(ages.gtfs)));
    let state = match (f.live, stale, f.observed_pos >= 0) {
        (false, _, _) => pb::LiveState::Timetable,
        (true, true, _) => pb::LiveState::Stale,
        (true, false, true) => pb::LiveState::Observed,
        (true, false, false) => pb::LiveState::Predicted,
    };
    let source = match (f.live, has_siri, has_gtfs) {
        (false, _, _) => pb::LiveSource::Unspecified,
        (true, true, true) => pb::LiveSource::SiriEtAndGtfsRt,
        (true, false, true) => pb::LiveSource::GtfsRt,
        (true, _, false) => pb::LiveSource::SiriEt,
    };
    let observed_kind =
        match (f.observed_pos >= 0, f.observed_kind & OBSERVED_ARR != 0, f.observed_kind & OBSERVED_DEP != 0) {
            (false, _, _) => pb::ObservedKind::Unspecified,
            (true, true, true) => pb::ObservedKind::ArrAndDep,
            (true, false, true) => pb::ObservedKind::Dep,
            (true, _, false) => pb::ObservedKind::Arr,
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
    let (mut served, f) = (run.served(), &run.facts);
    let Some(k) = (f.observed_pos >= 0)
        .then(|| served.iter().position(|s| s.0 == f.observed_pos as usize))
        .flatten()
        .filter(|&k| k + 1 < served.len())
    else {
        return (served, false);
    };
    let (mut applied, a, b) =
        (false, app.stop_station(run.calls[served[k].0].stop), app.stop_station(run.calls[served[k + 1].0].stop));
    let (call, prof, mut left_measured) =
        (&run.calls[served[k].0], app.profiles.read(), f.observed_kind & OBSERVED_DEP != 0);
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
    if i >= j || j >= run.calls.len() {
        return None;
    }
    let own = || run.pattern.and_then(|p| sh.piece(p, i, j)).map(|w| (w.pts, w.straight));
    if !run.calls[i..=j].iter().any(|c| c.planned.is_some()) {
        if let Some(w) = own() {
            return Some(w);
        }
    }
    let mut pts = Vec::new();
    for k in i..j {
        let Some(w) = sh
            .borrow(&app.tt, run.mode, &run.line, run.calls[k].stop, run.calls[k + 1].stop)
            .and_then(|(p, pos)| sh.piece(p, pos, pos + 1))
        else {
            return own();
        };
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
        if flat {
            straight.push((k - from) as u32);
        }
        if pts.is_empty() {
            at.push(0);
        }
        pts.extend_from_slice(&w[usize::from(!pts.is_empty() && pts.last() == w.first())..]);
        at.push(pts.len() as u32 - 1);
    }
    any.then(|| (wire::path_ll(&pts), at, straight))
}

pub fn anchor(app: &App, run: &Run, i: usize) -> Option<LatLon> {
    let (sh, c) = (app.shapes.as_ref()?, run.calls.get(i)?);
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

fn continuation_until(app: &App, run: &Run, last_arr: i64, live: Option<&dyn LiveView>) -> Option<i64> {
    let trip = run.trip?;
    let arr_secs = (last_arr - time::service_day_start_unix(run.date)) as time::Secs;
    kante_raptor::continuation_until(&app.tt, trip, run.date, arr_secs, live).map(|d| time::to_unix(run.date, d))
}

pub fn position(app: &App, run: &Run, now: i64) -> Option<pb::Position> {
    let served = served_at(app, run, now).0;
    let until = served.last().and_then(|l| continuation_until(app, run, l.1, app.live_view().as_deref()));
    let (mut p, way) = position_on(app, run, now, &served, until)?;
    if let Some(w) = way {
        p.way.get_or_insert_with(Default::default).path = Some(kante_shapes::encode(w));
    }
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
    if n < 3 {
        return (pts.to_vec(), None);
    }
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

fn way_len(app: &App, run: &Run, i: usize, j: usize, way: &Option<(Vec<LatLon>, bool)>) -> f32 {
    match way {
        Some((pts, false)) => polyline::length_m(pts),
        _ => hop_len(app, run, i, j),
    }
}

/// The times positions are worked out from, and of the departures that were put later (`motion::leave`) the forecasts.
#[allow(clippy::type_complexity)]
fn served_at(app: &App, run: &Run, now: i64) -> (Vec<(usize, i64, i64)>, Vec<(usize, i64)>) {
    let (mut served, mut moved) = (served_with_profiles_applied(app, run).0, Vec::new());
    if let Some(m) = crate::motion::of(run.mode, &run.category) {
        let idx: Vec<usize> = served.iter().map(|s| s.0).collect();
        let whole = run.pattern.is_some() && app.shapes.is_some() && run.calls.iter().all(|c| c.planned.is_none());
        let (from, until) = if whole { (i64::MIN, i64::MAX) } else { (now - 900, now + 900) };
        moved = crate::motion::leave(
            &mut served,
            crate::motion::earliest(run.mode, &m),
            |k| run.calls[idx[k]].aimed_dep,
            |k| run.facts.measured(idx[k], OBSERVED_DEP),
        );
        crate::motion::fit(
            &mut served,
            &m,
            from,
            until,
            |k| Some(hop_len(app, run, idx[k], idx[k + 1])),
            |k| run.facts.measured(idx[k], OBSERVED_DEP),
            |k| run.facts.measured(idx[k], OBSERVED_ARR),
        );
    }
    (served, moved)
}

fn hop_motion(run: &Run, len: f32, t: f32, tau: f32) -> (Option<[f32; 3]>, f32) {
    let uniform = if t > 0.0 { (tau / t).clamp(0.0, 1.0) } else { 1.0 };
    match crate::motion::of(run.mode, &run.category).and_then(|m| m.profile(len, t)) {
        Some([a, b, v]) => (Some([a, b, v]), crate::motion::share_at(a, b, v, len, t, tau.clamp(0.0, t))),
        None => (None, uniform),
    }
}

fn position_on(
    app: &App,
    run: &Run,
    now: i64,
    served: &[(usize, i64, i64)],
    until: Option<i64>,
) -> Option<(pb::Position, Option<Vec<LatLon>>)> {
    let pos = |i: usize| wire::ll_of(app.tt.stops[run.calls[i].stop as usize].pos);
    let (first, last, f, n) = (*served.first()?, *served.last()?, &run.facts, served.len());
    let basis = |i: usize, kind: u8| {
        if !f.live {
            pb::Basis::Timetable
        } else if f.measured(i, kind) {
            pb::Basis::ObservedStop
        } else {
            pb::Basis::Forecast
        }
    };
    let at = |k: usize, state: pb::PositionState, b: pb::Basis| {
        let (i, a, d) = served[k];
        pb::Position {
            state: state as i32,
            seq: i as u32,
            from: Some(pos(i)),
            to: Some(pos(i)),
            frac: 0.0,
            basis: b as i32,
            t: wire::ts(now),
            next_seq: None,
            dep: Some(wire::ts(d)),
            arr: Some(wire::ts(a)),
            way: None,
            point: anchor(app, run, i).map(wire::ll_of),
            heading: None,
        }
    };
    if now < first.2 {
        return Some((
            at(
                0,
                if now < first.1 { pb::PositionState::BeforeStart } else { pb::PositionState::At },
                basis(first.0, OBSERVED_ARR),
            ),
            None,
        ));
    }
    if now >= last.1 {
        if let Some(dep) = until.filter(|&d| now < d) {
            let mut p = at(n - 1, pb::PositionState::At, basis(last.0, OBSERVED_ARR));
            p.dep = Some(wire::ts(dep));
            return Some((p, None));
        }
        return Some((at(n - 1, pb::PositionState::Ended, basis(last.0, OBSERVED_ARR)), None));
    }
    for (k, w) in served.windows(2).enumerate() {
        let ((i, a_i, d_i), (j, a_j, _)) = (w[0], w[1]);
        if now >= a_i && now < d_i {
            return Some((at(k, pb::PositionState::At, basis(i, OBSERVED_ARR)), None));
        }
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
                    state: pb::PositionState::Between as i32,
                    seq: i as u32,
                    from: Some(pos(i)),
                    to: Some(pos(j)),
                    frac,
                    basis: basis(i, OBSERVED_DEP) as i32,
                    t: wire::ts(now),
                    next_seq: Some(j as u32),
                    dep: Some(wire::ts(d_i)),
                    arr: Some(wire::ts(a_j)),
                    way: wire::hop_way(None, straight, None, motion, motion.map(|_| len.round())),
                    point,
                    heading,
                },
                way.map(|w| w.0),
            ));
        }
    }
    Some((at(n - 1, pb::PositionState::At, basis(last.0, OBSERVED_ARR)), None))
}

pub fn extra_badge(e: &ExtraTrip) -> pb::Line {
    pb::Line {
        name: e.line.clone(),
        category: e.line.chars().take_while(|c| c.is_ascii_alphabetic()).collect(),
        mode: wire::mode(e.mode.map_or("other", |m| m.as_str())) as i32,
        operator: String::new(),
    }
}

fn vias(app: &App, stops: impl Iterator<Item = StopIdx>, own: StationIdx, n: usize) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for s in stops {
        let (st, name) = (app.stop_station(s), app.stop_name(s));
        if st != own && out.last().map(String::as_str) != Some(name) {
            out.push(name.to_string());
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

pub fn feeds_fresh(app: &App) -> bool {
    let (now, live) = (now_unix(), app.live.read());
    all_fresh(
        live.meta.feeds.iter().map(|f| if f.name() == pb::Feed::SiriEt { live.siri_at } else { live.gtfs_at }),
        now,
    )
}
fn all_fresh(as_of: impl Iterator<Item = Option<i64>>, now: i64) -> bool {
    let mut any = false;
    for at in as_of {
        any = true;
        if !at.is_some_and(|t| now - t <= STALE_S) {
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
fn profiled_times(
    profiled: &[(usize, i64, i64)],
    plain: &[(usize, i64, i64)],
    i: usize,
    dep: Option<i64>,
) -> Option<(Option<i64>, Option<i64>)> {
    let (&(_, a, d), &(_, pa, pd)) = (profiled.iter().find(|s| s.0 == i)?, plain.iter().find(|s| s.0 == i)?);
    ((a, d) != (pa, pd)).then_some((Some(a), dep.map(|_| d)))
}

pub fn due(app: &App, q: &DueQuery) -> pb::DueResponse {
    due_in(app, app.live_view().as_deref(), q)
}

pub fn due_in(app: &App, live: Option<&dyn LiveView>, q: &DueQuery) -> pb::DueResponse {
    let (tt, ages, (date, secs)) = (&app.tt, feed_age(app), time::from_unix(q.t - q.before));
    let (mut out, mut seen): (Vec<pb::Due>, std::collections::HashSet<(String, Date, usize)>) = Default::default();
    let in_set = |s: StopIdx| q.stops.contains(&s);
    let trip_item = |run: &Run, trip: TripIdx, pos: usize, delay: Option<i32>| {
        let t = &tt.trips[trip as usize];
        let number = tt.str(t.short_name);
        due_item(
            app,
            run,
            pos,
            app.line_badge(trip),
            tt.str(t.headsign).to_string(),
            (!number.is_empty()).then(|| number.to_string()),
            ages,
            q.t,
            delay,
            q.to,
        )
    };
    let mut all: Vec<StopIdx> =
        q.stops.iter().flat_map(|&s| tt.stations[app.stop_station(s) as usize].stops.iter().copied()).collect();
    all.sort_unstable();
    all.dedup();
    let events = app.router.departures(&all, date, secs, DEPARTURE_SCAN, live);
    let mut capped = events.len() >= DEPARTURE_SCAN;
    for e in events {
        if time::to_unix(date, e.live_dep) > q.t + q.after + PROFILE_MARGIN_S {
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
        let mut under_way: Vec<_> = moments
            .into_iter()
            .flat_map(|m| {
                let (d, s) = time::from_unix(m);
                app.router.vehicles(&BBox::around(c, 4000.0), d, s, live)
            })
            .collect();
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
                    out.push(due_item(
                        app,
                        &Run::of_extra(x),
                        i,
                        extra_badge(x),
                        x.headsign.clone(),
                        None,
                        ages,
                        q.t,
                        delay,
                        q.to,
                    ));
                }
            }
        }
    }
    out.retain(|d| d.arr.or(d.dep).is_none_or(|a| i64::from(a) <= q.t + q.after));
    out.sort_by_key(|d| d.arr.or(d.dep).unwrap_or(u32::MAX));
    let truncated = out.len() > q.limit || capped;
    out.truncate(q.limit);
    pb::DueResponse {
        t: wire::ts(q.t),
        complete: !truncated && !sparse && live.is_some() && feeds_fresh(app),
        truncated,
        due: out,
    }
}

#[allow(clippy::too_many_arguments)]
fn due_item(
    app: &App,
    run: &Run,
    i: usize,
    line: pb::Line,
    headsign: String,
    number: Option<String>,
    ages: FeedAges,
    now: i64,
    delay: Option<i32>,
    to: Option<StationIdx>,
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
    let serves_to = to.map(|to| {
        calls_after(
            (i + 1..run.calls.len())
                .map(|k| (app.stop_station(run.calls[k].stop), run.calls[k].skipped, run.calls[k].dropoff)),
            to,
        )
    });
    let (at, served) =
        (|k: usize| wire::ll_of(tt.stops[run.calls[k].stop as usize].pos), |k: &usize| !run.calls[*k].skipped);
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

pub(crate) fn norm(s: &str) -> String {
    s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect()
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

pub fn match_trip(app: &App, q: &MatchQuery) -> pb::MatchResponse {
    const TOL: i64 = 60;
    let (tt, (date, secs), line, number) = (&app.tt, time::from_unix(q.dep - TOL), norm(q.line), norm(q.number));
    let digits: String =
        line.chars().filter(|c| c.is_ascii_digit()).collect::<String>().trim_start_matches('0').to_string();
    let mut found: Vec<Found> = Vec::new();
    for e in app.router.departures(&tt.stations[q.from as usize].stops, date, secs, 200, None) {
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
        let line_fits = line.is_empty()
            || norm(&l.name) == line
            || norm(&format!("{}{}", l.category, l.name)) == line
            || norm(&l.category) == line;
        let short = norm(tt.str(tt.trips[e.trip as usize].short_name));
        let number_fits = (!number.is_empty() && short.trim_start_matches('0') == number.trim_start_matches('0'))
            || (!digits.is_empty() && short.trim_start_matches('0') == digits);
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
        many => pb::MatchResponse {
            r#match: None,
            candidates: many.len() as u32,
            reason: pb::MatchReason::Ambiguous as i32,
        },
    }
}

fn reach(
    app: &App,
    trip: TripIdx,
    date: Date,
    start: usize,
    to: StationIdx,
    arr: Option<i64>,
    tol: i64,
) -> Option<(Option<u16>, Vec<pb::MatchNext>)> {
    let tt = &app.tt;
    let find = |t: TripIdx, d: Date, from: usize| {
        let pat = app.trip_stops(t);
        (from..pat.len()).find(|&p| {
            app.stop_station(pat[p]) == to && arr.is_none_or(|a| (time::to_unix(d, tt.arr(t, p)) - a).abs() <= tol)
        })
    };
    if let Some(p) = find(trip, date, start) {
        return Some((Some(p as u16), Vec::new()));
    }
    let (mut chain, mut cur, mut d) = (Vec::new(), trip, date);
    for _ in 0..3 {
        let pat = app.trip_stops(cur);
        let (last, end) = (pat.len() - 1, time::to_unix(d, tt.arr(cur, pat.len() - 1)));
        let day_of = |t: TripIdx| {
            [d, d + 1, d - 1].into_iter().find(|&dd| {
                tt.trip_active(t, dd) && (end - 120..=end + 3 * 3600).contains(&time::to_unix(dd, tt.dep(t, 0)))
            })
        };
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
            if arr.is_none() || !matches!(tt.trip_line(cur).mode, Mode::Rail | Mode::RackRail) {
                return None;
            }
            let (parts, here) = (divided_parts(tt.str(tt.trips[cur as usize].headsign)), &tt.stops[pat[last] as usize]);
            fn track(s: &Stop) -> &str {
                s.label.trim_end_matches(|c: char| c.is_ascii_alphabetic() || c == '-')
            }
            let mine = track(here);
            if parts.len() < 2 || mine.is_empty() {
                return None;
            }
            let (qd, qs) = time::from_unix(end);
            let onward: Vec<(TripIdx, Date)> = app
                .router
                .departures(&tt.stations[here.station as usize].stops, qd, qs, 400, None)
                .into_iter()
                .filter(|e| e.pos == 0 && e.trip != cur && (0..=600).contains(&(time::to_unix(qd, e.dep) - end)))
                .filter(|e| {
                    track(&tt.stops[e.stop as usize]) == mine
                        && is_part(&parts, tt.str(tt.trips[e.trip as usize].headsign))
                })
                .map(|e| (e.trip, e.date))
                .collect();
            pick(&onward)
        });
        match step {
            Some((t, dd, hit)) => {
                chain.push(pb::MatchNext {
                    trip_id: tt.trip_gtfs_id(t).to_string(),
                    service_date: time::fmt_date(dd),
                    to_seq: hit.map(|p| p as u32),
                });
                return Some((None, chain));
            }
            None => {
                let [(t, dd)] = linked.as_slice() else { return None };
                chain.push(pb::MatchNext {
                    trip_id: tt.trip_gtfs_id(*t).to_string(),
                    service_date: time::fmt_date(*dd),
                    to_seq: None,
                });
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
pub fn station_of(app: &App, id: &str) -> Option<StationIdx> {
    if let Some(s) = id.strip_prefix("st:") {
        return app.station_by_id(s);
    }
    let n: u32 = id.trim().parse().ok()?;
    let uic = n.to_string();
    kante_ways::identity::station_ids(&uic)
        .iter()
        .find_map(|key| app.station_by_id(key.strip_prefix("st:")?))
        .or_else(|| app.station_by_id(&uic))
        .or_else(|| app.station_by_id(&format!("Parent{n}")))
}

// ------------------------------------------------------------------ Vehicles

#[allow(clippy::too_many_arguments)]
fn vehicle_of(
    app: &App,
    run: &Run,
    line: pb::Line,
    headsign: String,
    live: pb::LiveState,
    live_view: Option<&dyn LiveView>,
    ages: FeedAges,
    t: i64,
    bbox: &BBox,
    near: bool,
) -> Option<pb::Vehicle> {
    let (served, moved) = served_at(app, run, t);
    let forecast = |i: usize| moved.iter().find(|m| m.0 == i).map(|m| wire::ts(m.1));
    let until = served.last().and_then(|l| continuation_until(app, run, l.1, live_view));
    let (p, way) = position_on(app, run, t, &served, until)?;
    let outside = near && !p.point.is_none_or(|c| grow_bbox(bbox, VEHICLE_WAY_PAD_M).contains(&c.lat_lon()));
    if matches!(p.state(), pb::PositionState::BeforeStart | pb::PositionState::Ended) || outside {
        return None;
    }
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
        let ((path, span), len) =
            (way.as_ref().map_or((None, None), |(w, _)| clip_encode(w)), way_len(app, run, next, nj, &way));
        let (motion, _) = hop_motion(run, len, (arr - dep) as f32, 0.0);
        Some(pb::Onward {
            next_seq: nj as u32,
            to: Some(wire::ll_of(app.tt.stops[run.calls[nj].stop as usize].pos)),
            dep: wire::ts(dep),
            arr: wire::ts(arr),
            way: wire::hop_way(path, way.is_some_and(|w| w.1), span, motion, motion.map(|_| len.round())),
            forecast_dep: forecast(next),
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
        next_stop: app.stop_name(run.calls[next].stop).to_string(),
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
        forecast_dep: forecast(p.seq as usize),
    })
}

pub fn vehicles(app: &App, bbox: &BBox, t: i64) -> pb::VehiclesResponse {
    vehicles_in(app, app.live_view().as_deref(), bbox, t)
}

/// Orders vehicles by a hash of their trip: trips are numbered line by line, so a cut in their own order would keep whole lines and lose others.
fn spread(v: &mut [kante_raptor::VehicleSeg]) {
    v.sort_unstable_by_key(|v| (v.trip.wrapping_mul(0x9E37_79B1), v.date));
}

pub fn vehicles_in(app: &App, live: Option<&dyn LiveView>, bbox: &BBox, t: i64) -> pb::VehiclesResponse {
    const MAX: usize = 1500;
    let ((date, secs), tt, ages, mut out) = (time::from_unix(t), &app.tt, feed_age(app), Vec::new());
    let mut under_way = app.router.vehicles(bbox, date, secs, live);
    if under_way.len() > MAX {
        spread(&mut under_way);
    }
    for v in under_way {
        if out.len() >= MAX {
            break;
        }
        let tl = live.and_then(|l| l.trip(v.date, v.trip));
        if tl.is_some_and(|l| l.cancelled) {
            continue;
        }
        let head = tt.str(tt.trips[v.trip as usize].headsign).to_string();
        out.extend(vehicle_of(
            app,
            &Run::of_trip(app, v.trip, v.date, tl),
            app.line_badge(v.trip),
            head,
            App::live_state_pb(tl),
            live,
            ages,
            t,
            bbox,
            true,
        ));
    }
    if let Some(l) = live {
        for x in l.extras().iter().filter(|x| !x.cancelled) {
            if out.len() >= MAX {
                break;
            }
            let run = Run::of_extra(x);
            let st = if run.facts.observed_pos >= 0 { pb::LiveState::Observed } else { pb::LiveState::Predicted };
            let Some(v) = vehicle_of(app, &run, extra_badge(x), x.headsign.clone(), st, live, ages, t, bbox, false)
            else {
                continue;
            };
            if [v.from, v.to, v.point].into_iter().any(|c| c.is_some_and(|p| bbox.contains(&p.lat_lon()))) {
                out.push(v);
            }
        }
    }
    pb::VehiclesResponse { t: wire::ts(t), vehicles: out }
}

pub fn extra_departures(
    app: &App,
    live: &dyn LiveView,
    stops: &[StopIdx],
    from: i64,
    until: i64,
) -> Vec<pb::Departure> {
    let (tt, mut out) = (&app.tt, Vec::new());
    for x in live.extras() {
        for (i, c) in x.calls.iter().enumerate() {
            let Some(dep) = c.dep.filter(|_| i + 1 < x.calls.len()) else { continue };
            if !stops.contains(&c.stop) || dep < from || dep > until {
                continue;
            }
            let (next, here) = (x.calls.get(i + 1), &tt.stops[c.stop as usize]);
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
        assert_eq!(
            (snapshot_moments(1000, 1300), snapshot_moments(1000, 1000)),
            (vec![1000, 1120, 1240, 1300], vec![1000])
        );
        assert!(snapshot_moments(0, 1200).windows(2).all(|w| w[1] - w[0] <= 120));
        let (wide, two_h) = (snapshot_moments(0, 10_800), snapshot_moments(0, 7200));
        assert!(
            wide.len() as i64 <= MAX_SNAPSHOTS + 1
                && (wide[0], *wide.last().unwrap()) == (0, 10_800)
                && wide.windows(2).all(|w| w[1] - w[0] <= 180)
        );
        assert!(
            two_h.len() == 61
                && two_h.windows(2).all(|w| w[1] - w[0] <= 120)
                && snapshot_moments(0, 7201).windows(2).any(|w| w[1] - w[0] > 120)
        );

        let calls = [(3, false, true), (7, true, true), (9, false, true), (11, false, false)];
        assert!(
            calls_after(calls.into_iter(), 9)
                && !calls_after(calls.into_iter(), 7)
                && !calls_after(calls.into_iter(), 4)
                && !calls_after(calls.into_iter(), 11)
        );
        assert!(calls_after([(11, false, false), (11, false, true)].into_iter(), 11));

        let (profiled, plain) =
            ([(2, 100, 120), (3, 190, 200), (4, 260, 260)], [(2, 100, 120), (3, 210, 220), (4, 300, 300)]);
        assert_eq!(profiled_times(&profiled, &plain, 3, Some(220)), Some((Some(190), Some(200))));
        assert_eq!(
            (profiled_times(&profiled, &profiled, 3, Some(200)), profiled_times(&profiled, &plain, 4, None)),
            (None, Some((Some(260), None)))
        );
        assert_eq!(
            (profiled_times(&profiled, &plain, 5, None), profiled_times(&profiled, &profiled, 2, Some(110))),
            (None, None)
        );

        let parts = divided_parts("St. Moritz | Davos Platz");
        assert!(
            parts.len() == 2
                && is_part(&parts, "St. Moritz")
                && is_part(&parts, "Davos Platz")
                && !is_part(&parts, "Landquart")
        );
        assert!(divided_parts("Bern").len() == 1 && divided_parts("").is_empty());
    }

    #[test]
    fn through_train_stays_at_platform_until_continuation_leaves() {
        let mut tt = Timetable {
            start_date: 20_820,
            n_days: 1,
            service_words: 1,
            agencies: vec![Agency { gtfs_id: "sbb".into(), name: "SBB".into() }],
            lines: vec![Line {
                gtfs_route_id: "ic6".into(),
                name: "IC6".into(),
                category: "IC".into(),
                mode: Mode::Rail,
                route_type: 2,
                agency: 0,
            }],
            patterns: vec![
                Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 2 },
                Pattern { line: 0, stops_off: 2, n_stops: 2, trips_off: 2, n_trips: 3 },
            ],
            pattern_stops: vec![0, 1, 1, 2].into(),
            pattern_flags: vec![0; 4].into(),
            strings: ["", "a", "a_long", "b1", "b2", "b_long"].into_iter().collect(),
            service_bits: vec![0b1].into(),
            stop_pattern_off: vec![0, 1, 3, 4].into(),
            stop_patterns: vec![(0, 0), (0, 1), (1, 0), (1, 1)],
            continuations: vec![
                // Splitting through-train: a (10:00-10:25) -> b1 (10:28) and b2 (10:30).
                Continuation { from: 0, to: 2, service: NONE },
                Continuation { from: 0, to: 3, service: NONE },
                // Long 2 h layover: a_long (10:00-10:25) -> b_long (12:25).
                Continuation { from: 1, to: 4, service: NONE },
            ]
            .into(),
            ..Timetable::default()
        };
        for (i, (name, pos)) in [
            ("Bern", LatLon::from_deg(46.949, 7.439)),
            ("Spiez", LatLon::from_deg(46.686, 7.680)),
            ("Brig", LatLon::from_deg(46.319, 7.988)),
        ]
        .into_iter()
        .enumerate()
        {
            tt.stations.push(Station {
                gtfs_id: format!("st_{i}"),
                name: name.into(),
                pos,
                didok: 0,
                stops: vec![i as u32],
                weight: 1,
                modes: Mode::Rail.bit(),
            });
            tt.stops.push(Stop {
                gtfs_id: format!("q_{i}"),
                sloid: String::new(),
                station: i as u32,
                pos,
                label: String::new(),
                sectors: String::new(),
                precision: Precision::Edge,
                compass: -1,
                access: QuayAccess::Unknown,
                modes: 0,
            });
        }
        let mk_trip = |pattern, gtfs_id| Trip {
            pattern,
            service: 0,
            headsign: 0,
            short_name: 0,
            gtfs_id,
            sjyid: 0,
            flags: 0,
            headway_s: 0,
            pad: 0,
        };
        tt.trips = vec![mk_trip(0, 1), mk_trip(0, 2), mk_trip(1, 3), mk_trip(1, 4), mk_trip(1, 5)].into();
        let hm = |h, m| h * 3600 + m * 60;
        tt.set_times(&[
            // 0: a (10:00 -> 10:25)
            hm(10, 0),
            hm(10, 0),
            hm(10, 25),
            hm(10, 25),
            // 1: a_long (10:00 -> 10:25)
            hm(10, 0),
            hm(10, 0),
            hm(10, 25),
            hm(10, 25),
            // 2: b1 (10:28 -> 10:50)
            hm(10, 28),
            hm(10, 28),
            hm(10, 50),
            hm(10, 50),
            // 3: b2 (10:30 -> 10:52)
            hm(10, 30),
            hm(10, 30),
            hm(10, 52),
            hm(10, 52),
            // 4: b_long (12:25 -> 12:50)
            hm(12, 25),
            hm(12, 25),
            hm(12, 50),
            hm(12, 50),
        ]);
        let app = App::bare(tt);
        let d = app.tt.start_date;
        let bbox = BBox::from_deg(46.0, 7.0, 47.5, 8.5);

        // At 10:26 (during 3 min dwell at Spiez): only `a` stands (not `a_long`, not `b1`, not `b2`).
        let at_1026 = vehicles_in(&app, None, &bbox, time::to_unix(d, hm(10, 26)));
        let ids_1026: Vec<_> = at_1026.vehicles.iter().map(|v| v.trip_id.as_str()).collect();
        assert_eq!(ids_1026, vec!["a"], "only the continuing train must stand at Spiez during dwell");
        assert_eq!(at_1026.vehicles[0].from, at_1026.vehicles[0].to);
        assert_eq!(at_1026.vehicles[0].dep, wire::ts(time::to_unix(d, hm(10, 28))));

        // Its position is At (not Ended), and its last StopCall has no departure time (boards untouched).
        let run_a = Run::of_trip(&app, 0, d, None);
        assert_eq!(position(&app, &run_a, time::to_unix(d, hm(10, 26))).unwrap().state(), pb::PositionState::At);
        assert_eq!(app.stop_call(0, d, 1, None).dep, None);

        // At 10:28: `a` ends and `b1` leaves — never both at once.
        let at_1028 = vehicles_in(&app, None, &bbox, time::to_unix(d, hm(10, 28)));
        let ids_1028: Vec<_> = at_1028.vehicles.iter().map(|v| v.trip_id.as_str()).collect();
        assert_eq!(ids_1028, vec!["b1"], "a must end the moment b1 departs");
        assert_eq!(position(&app, &run_a, time::to_unix(d, hm(10, 28))).unwrap().state(), pb::PositionState::Ended);

        // If b1 and b2 are cancelled in live data, `a` does not stay standing at Spiez.
        struct CancelBoth(Date);
        impl LiveView for CancelBoth {
            fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
                static CANCELLED: std::sync::LazyLock<TripLive> = std::sync::LazyLock::new(|| {
                    let mut l = TripLive::with_stops(2);
                    l.cancelled = true;
                    l
                });
                (date == self.0 && matches!(trip, 2 | 3)).then_some(&*CANCELLED)
            }
            fn max_delay(&self) -> time::Secs {
                0
            }
        }
        assert!(vehicles_in(&app, Some(&CancelBoth(d)), &bbox, time::to_unix(d, hm(10, 26))).vehicles.is_empty());
    }
}
