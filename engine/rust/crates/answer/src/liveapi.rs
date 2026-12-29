//! Live helpers: `Run`, route shape geometry, `Vehicles`, and extra-trip departures.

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

pub fn position(app: &App, run: &Run, now: i64) -> Option<pb::Position> {
    let (mut p, way) = position_on(app, run, now, &served_at(app, run, now).0)?;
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
    let (mut served, mut moved) = (run.served(), Vec::new());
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

pub fn station_of(app: &App, id: &str) -> Option<StationIdx> {
    if let Some(s) = id.strip_prefix("st:") {
        return app.station_by_id(s);
    }
    let n: u32 = id.trim().parse().ok()?;
    let mut keys = vec![n.to_string(), format!("Parent{n}")];
    if (8_500_000..8_600_000).contains(&n) {
        keys.insert(0, format!("Parentch:1:sloid:{}", n - 8_500_000));
        keys.insert(1, format!("ch:1:sloid:{}", n - 8_500_000));
    }
    keys.iter().find_map(|k| app.station_by_id(k))
}

// ------------------------------------------------------------------ Vehicles & StreamVehicles

#[allow(clippy::too_many_arguments)]
fn vehicle_of(
    app: &App,
    run: &Run,
    line: pb::Line,
    headsign: String,
    live: pb::LiveState,
    ages: FeedAges,
    t: i64,
    bbox: &BBox,
    near: bool,
) -> Option<pb::Vehicle> {
    let (served, moved) = served_at(app, run, t);
    let forecast = |i: usize| moved.iter().find(|m| m.0 == i).map(|m| wire::ts(m.1));
    let (p, way) = position_on(app, run, t, &served)?;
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
            let Some(v) = vehicle_of(app, &run, extra_badge(x), x.headsign.clone(), st, ages, t, bbox, false) else {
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
}
